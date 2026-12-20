# https://learn.microsoft.com/en-us/intune/configmgr/core/plan-design/configs/site-and-site-system-prerequisites
function Install-SitePrerequisites {
    param([string]$MediaHash)
    $source = 'C:\Hpc08Media\Prerequisites'
    Assert-SiteMedia $source $MediaHash
    $os = Get-ItemPropertyValue 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' InstallationType
    if ($os -ne 'Server' -or (Get-Volume -DriveLetter C).SizeRemaining -lt 100GB) {
        throw 'CM01 needs Desktop Experience and 100 GiB free on C: after staging.'
    }
    $features = @('RDC','BITS','BITS-IIS-Ext','Web-Server','Web-Windows-Auth','Web-ISAPI-Ext',
        'Web-ISAPI-Filter','Web-Metabase','Web-WMI','Web-Mgmt-Console','Web-Scripting-Tools','Web-Asp-Net45',
        'NET-Framework-45-Core','NET-WCF-HTTP-Activation45')
    $result = Install-WindowsFeature -Name $features -IncludeManagementTools
    if (!$result.Success -or $result.RestartNeeded -ne 'No') { throw 'Inspect role status, reboot and repeat prerequisites.' }
    if ((Get-ItemPropertyValue 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full' Release) -lt 528040) {
        throw 'Install .NET Framework 4.8 or newer and reboot.'
    }

    # Use the approved baseline-specific offline layouts. No automatic download.
    # https://learn.microsoft.com/en-us/windows-hardware/get-started/adk-offline-install
    $kits = "${env:ProgramFiles(x86)}\Windows Kits\10\Assessment and Deployment Kit"
    if (!(Test-Path "$kits\Deployment Tools\DandISetEnv.bat") -or
        !(Test-Path "$kits\User State Migration Tool\amd64\scanstate.exe")) {
        Invoke-SiteInstaller "$source\ADK\adksetup.exe" @('/quiet','/norestart','/ceip','off','/features',
            'OptionId.DeploymentTools','OptionId.UserStateMigrationTool')
    }
    if (!(Test-Path "$kits\Windows Preinstallation Environment\copype.cmd")) {
        Invoke-SiteInstaller "$source\WinPE\adkwinpesetup.exe" @('/quiet','/norestart','/ceip','off',
            '/features','OptionId.WindowsPreinstallationEnvironment')
    }
    # https://learn.microsoft.com/en-us/intune/configmgr/core/servers/deploy/install/list-of-prerequisite-checks
    # Validated across both intended baselines. Do not silently downgrade other releases.
    $odbc = 'HKLM:\SOFTWARE\Microsoft\MSODBCSQL18'
    if (!(Test-Path $odbc) -or [version](Get-ItemPropertyValue $odbc InstalledVersion) -lt [version]'18.6.2.1') {
        Invoke-SiteInstaller "$source\msodbcsql.msi" @('/qn','/norestart','IACCEPTMSODBCSQLLICENSETERMS=YES')
    }
    if ([version](Get-ItemPropertyValue $odbc InstalledVersion) -ne [version]'18.6.2.1') {
        throw 'Review the installed ODBC version against the chosen baseline.'
    }
}

# https://learn.microsoft.com/en-us/intune/configmgr/core/servers/deploy/install/command-line-options-for-setup
function Install-SitePrimary {
    param([string]$MediaHash)
    Assert-SiteSqlEngine
    $siteKey = 'HKLM:\SOFTWARE\Microsoft\SMS\Identification'
    if (!(Test-Path $siteKey)) {
        if (Get-Service -Name SMS_EXECUTIVE -ErrorAction SilentlyContinue) { throw 'Partial site detected.' }
        Assert-SiteMedia 'C:\Hpc08Media\Site' $MediaHash
        # The 2509 evaluation baseline does not support compatibility 160.
        # https://learn.microsoft.com/en-us/intune/configmgr/core/plan-design/configs/support-for-sql-server-versions
        $null = Invoke-SiteAdminSql @'
IF EXISTS (SELECT 1 FROM sys.databases WHERE database_id > 4)
 THROW 51000, 'Site setup requires a fresh dedicated CM01 instance', 1;
ALTER DATABASE [model] SET COMPATIBILITY_LEVEL = 150;
'@
        $ini = 'C:\ProgramData\Hpc08Site\setup.ini'
        (Get-SiteAnswerFile) -split '\r?\n' | Set-Content -LiteralPath $ini -Encoding Ascii
        Invoke-SiteInstaller 'C:\Hpc08Media\Site\SMSSETUP\BIN\X64\setup.exe' @('/SCRIPT',$ini,'/HIDDEN')
    }
    $level = Invoke-SiteAdminSql "SELECT compatibility_level FROM sys.databases WHERE name = N'CM_H08'"
    if ($level -ne 150 -or (Get-ItemPropertyValue $siteKey 'Site Code') -ne 'H08' -or
        (Get-Service SMS_EXECUTIVE).Status -ne 'Running') {
        throw 'Expected a running H08 Primary Site. Check ConfigMgrSetup.log.'
    }
}

function Initialize-SiteBoundary {
    # https://learn.microsoft.com/en-us/intune/configmgr/core/plan-design/hierarchy/enhanced-http
    # https://learn.microsoft.com/en-us/powershell/module/configurationmanager/set-cmsite
    Set-CMSite -SiteCode H08 -UseSmsGeneratedCert $true -RequireSigning $true -RequireSha256 $true

    $groupName = 'H08 lab clients'
    $boundaryName = 'H08 SQL and HPC'
    $range = '10.77.0.7-10.77.0.12'
    $boundary = Get-CMBoundary -BoundaryName $boundaryName
    if (!$boundary) {
        $null = New-CMBoundary -DisplayName $boundaryName -BoundaryType IPRange -Value $range
        $boundary = Get-CMBoundary -BoundaryName $boundaryName
    }
    if (@($boundary).Count -ne 1 -or $boundary.Value -ne $range -or $boundary.BoundaryType -ne 3) {
        throw 'Unexpected boundary.'
    }
    $group = Get-CMBoundaryGroup -Name $groupName
    if (!$group) {
        $null = New-CMBoundaryGroup -Name $groupName -DefaultSiteCode H08 -AddSiteSystemServerName CM01.hpc.test
        $group = Get-CMBoundaryGroup -Name $groupName
    }
    if (@($group).Count -ne 1 -or $group.DefaultSiteCode -ne 'H08') { throw 'Unexpected boundary group.' }
    $existing = @(Get-CMBoundary -BoundaryGroupName $groupName)
    if (!$existing.Count) {
        Add-CMBoundaryToGroup -BoundaryGroupId $group.GroupID -BoundaryId $boundary.BoundaryID
        $existing = @(Get-CMBoundary -BoundaryGroupName $groupName)
    }
    $servers = @(Get-CMBoundaryGroupSiteSystem -GroupName $groupName)
    if ($existing.Count -ne 1 -or $existing[0].BoundaryID -ne $boundary.BoundaryID -or
        $servers.Count -ne 1 -or $servers[0].ServerNALPath -notmatch '\\\\CM01(\.hpc\.test)?\\') {
        throw 'Boundary assignment or site system missing or ambiguous.'
    }
}

function Export-SiteClientKey {
    # https://learn.microsoft.com/en-us/intune/configmgr/core/plan-design/security/configure-security
    $base = 'C:\Program Files\Microsoft Configuration Manager'
    $keys = @(Get-Content "$base\bin\x64\mobileclient.tcf" | Where-Object { $_ -match '^\s*SMSPublicRootKey\s*=' })
    if ($keys.Count -ne 1) { throw 'Site public key missing or ambiguous.' }
    $key = ($keys[0] -split '=',2)[1].Trim()
    if (!$key) { throw 'Empty site public key.' }
    [IO.File]::WriteAllText('C:\ProgramData\Hpc08Site\client-root.txt',$key,[Text.Encoding]::ASCII)
    if (!(Get-NetFirewallRule -Name 'H08-MCM' -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -Name H08-MCM -DisplayName 'H08 site from managed clients' -Direction Inbound `
            -Profile Domain -Action Allow -Protocol TCP -LocalPort 80,443,445,10123 `
            -RemoteAddress 10.77.0.7,10.77.0.10,10.77.0.11,10.77.0.12 | Out-Null
    }
    Assert-SiteFirewall H08-MCM
}

function Invoke-SiteConfiguration {
    param([string]$Phase)
    if ($Phase -eq 'Validate') { Assert-SiteFirewall H08-MCM }
    Import-Module "${env:SMS_ADMIN_UI_PATH}\..\ConfigurationManager.psd1" -ErrorAction Stop
    if (!(Get-PSDrive -Name H08 -ErrorAction SilentlyContinue)) {
        $null = New-PSDrive -Name H08 -PSProvider CMSite -Root CM01.hpc.test
    }
    $drive = Get-PSDrive H08
    if ($drive.Provider.Name -ne 'CMSite' -or $drive.Root -notin 'CM01.hpc.test','CM01') { throw 'Unexpected site drive.' }
    Push-Location 'H08:\'
    try {
        $site = @(Get-CMSite -SiteCode H08)
        if ($site.Count -ne 1 -or $site[0].ServerName -notin 'CM01','CM01.hpc.test' -or
            @(Get-CMManagementPoint -SiteSystemServerName CM01.hpc.test -SiteCode H08).Count -ne 1 -or
            @(Get-CMDistributionPoint -SiteSystemServerName CM01.hpc.test -SiteCode H08).Count -ne 1) {
            throw 'Check Primary Site, management point and distribution point readiness on CM01.'
        }
        if ($Phase -eq 'Boundary') {
            Initialize-SiteBoundary
        } else {
            foreach ($target in 'SQL01','HN01','CN01','CN02') {
                $device = @(Get-CMDevice -Name $target)
                if ($device.Count -ne 1 -or !$device[0].IsClient -or [int]$device[0].IsApproved -ne 1 -or
                    $device[0].IsBlocked -or !$device[0].ClientVersion -or [int]$device[0].ResourceID -le 0) {
                    throw "Missing, duplicate, blocked or unapproved client $target."
                }
                $device[0] | Select-Object Name,ResourceID,ClientVersion
            }
        }
    } finally { Pop-Location }

    if ($Phase -eq 'Boundary') {
        Export-SiteClientKey
        # The MP can need up to 30 minutes after enabling Enhanced HTTP.
        $binding = @(Get-WebBinding -Name 'Default Web Site' -Protocol https -Port 443)
        if ($binding.Count -ne 1 -or !$binding[0].certificateHash) {
            throw 'Wait for Enhanced HTTP and rerun Boundary. Check mpcontrol.log.'
        }
        $cert = Get-Item "Cert:\LocalMachine\My\$($binding[0].certificateHash)"
        if ($cert.FriendlyName -ne 'SMS Role SSL Certificate' -or $cert.Issuer -notmatch 'SMS Issuing' -or
            $cert.NotAfter -le (Get-Date) -or !$cert.HasPrivateKey) {
            throw 'Expected the SMS Role SSL Certificate on IIS.'
        }
    }
}

function Install-SiteClient {
    param([string]$MediaHash)
    Assert-SiteMedia 'C:\Hpc08Media\Client' $MediaHash
    $key = [IO.File]::ReadAllText('C:\Hpc08Media\Client\client-root.txt').Trim()
    if (!$key) { throw 'Missing trusted root.' }
    if (!(Get-Service CcmExec -ErrorAction SilentlyContinue)) {
        Invoke-SiteInstaller 'C:\Hpc08Media\Client\ccmsetup.exe' (Get-SiteClientArguments)
    }
    $assigned = Invoke-CimMethod -Namespace root\ccm -ClassName SMS_Client -MethodName GetAssignedSite
    $trusted = @(Get-CimInstance -Namespace root\ccm\LocationServices -ClassName TrustedRootKey)
    if ($assigned.ReturnValue -ne 0 -or $assigned.sSiteCode -ne 'H08' -or $trusted.Count -ne 1 -or
        $trusted[0].TrustedRootKey -cne $key -or (Get-Service CcmExec).Status -ne 'Running') {
        throw 'Expected running H08 client with the approved trusted root. Inspect LocationServices.log.'
    }
    $poll = Invoke-CimMethod -Namespace root\ccm -ClassName SMS_Client -MethodName RequestMachinePolicy -Arguments @{uFlags=[uint32]0}
    if ($poll.ReturnValue -ne 0) { throw 'Policy request failed.' }
}
