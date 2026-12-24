#requires -Version 5.1
# Guest adapter. Load only on the assigned machine under a preselected identity.
# Only the fixed phase and its allowlisted non-secret fields reach Initialize-Site.
. "$PSScriptRoot/../../site/Site.Common.ps1"
. "$PSScriptRoot/../../site/Site.Sql.ps1"

function Get-AgentSiteParameters {
    param($Request,[string]$Computer,[string]$Identity)
    $phase = $Request.Action
    $payload = $Request.Payload
    $extended = $payload.PSObject.Properties['Run10'] -and $payload.Run10 -is [bool] -and $payload.Run10
    if ($phase -isnot [string] -or $Request.Node -isnot [string] -or
        $Request.Node -cne $Computer -or ($Computer -cnotin 'CM01','SQL01','HN01','CN01','CN02' -and !($extended -and $Computer -cin 'CL01','OPS01'))) {
        throw 'Incorrect site machine.'
    }
    Assert-SiteTarget $phase $Computer $Identity -Run10:$extended
    if ($phase -in 'Client','PinSqlTls' -and $Identity -ine 'NT AUTHORITY\SYSTEM') {
        throw 'Client staging requires LocalSystem.'
    }
    $options = @{Phase=$phase}
    if ($extended) { $options.Run10=$true }
    if ($phase -in 'Sql','Prerequisites','Site','Client') {
        if ($payload.AcceptLicenseTerms -isnot [bool] -or !$payload.AcceptLicenseTerms -or
            $payload.MediaSha256 -isnot [string] -or $payload.MediaSha256 -notmatch '\A[a-f0-9]{64}\z') {
            throw 'Missing approval or trusted installation digest.'
        }
        $options.AcceptLicenseTerms = $true
        $options.MediaSha256 = $payload.MediaSha256
    }
    if ($phase -eq 'Sql' -and $Computer -eq 'SQL01' -and
        ($payload.ModuleSha256 -isnot [string] -or $payload.ModuleSha256 -notmatch '\A[a-f0-9]{64}\z')) {
        throw 'Missing SQL module digest.'
    }
    if ($phase -eq 'EnableSqlInit') {
        if ($payload.ApproveTemporarySqlAdmin -isnot [bool] -or !$payload.ApproveTemporarySqlAdmin) {
            throw 'Missing temporary SQL permission approval.'
        }
        $options.ApproveTemporarySqlAdmin = $true
    }
    if ($phase -eq 'PinSqlTls') { $options.SqlCertificateSha256 = $payload.sha256 }
    return $options
}

function Assert-AgentSqlPin {
    param([string]$Certificate,[string]$Sha256)
    if ($Sha256 -notmatch '\A[a-f0-9]{64}\z' -or $Certificate.Length -gt 2600 -or
        $Certificate -cnotmatch '\A[A-Za-z0-9+/]+={0,2}\z') { throw 'Malformed public SQL certificate.' }
    $bytes = [Convert]::FromBase64String($Certificate)
    $hash = [Security.Cryptography.SHA256]::Create()
    try { $actual = [BitConverter]::ToString($hash.ComputeHash($bytes)).Replace('-','') }
    finally { $hash.Dispose() }
    if ($actual -ne $Sha256 -or
        [Security.Cryptography.X509Certificates.X509Certificate2]::GetCertContentType($bytes) -ne 'Cert') {
        throw 'Incorrect SQL certificate or pin.'
    }
    $leaf = [Security.Cryptography.X509Certificates.X509Certificate2]::new($bytes)
    try {
        if ($leaf.HasPrivateKey -or $leaf.Subject -ne $leaf.Issuer -or
            [Convert]::ToBase64String($leaf.RawData) -cne $Certificate) { throw 'Expected one public leaf in DER.' }
        Assert-SqlLeaf $leaf
    } finally { $leaf.Dispose() }
}

# The transport creates C:\Hpc08Media under an admin/SYSTEM ACL on all five members.
# Use a separate, private journal. Add computer read rights only on the client subtree.
function Initialize-AgentSiteFolder {
    param([string]$Path,[string[]]$Readers=@())
    $acl = [Security.AccessControl.DirectorySecurity]::new()
    $acl.SetAccessRuleProtection($true,$false)
    $acl.SetOwner([Security.Principal.SecurityIdentifier]::new('S-1-5-32-544'))
    foreach ($sid in 'S-1-5-18','S-1-5-32-544') {
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            [Security.Principal.SecurityIdentifier]::new($sid),'FullControl','ContainerInherit,ObjectInherit','None','Allow'))
    }
    foreach ($account in $Readers) {
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            $account,'ReadAndExecute','ContainerInherit,ObjectInherit','None','Allow'))
    }
    if (!(Test-Path -LiteralPath $Path)) { $null = [IO.Directory]::CreateDirectory($Path,$acl) }
    $dir = Get-Item -LiteralPath $Path -Force
    $parts = [Security.AccessControl.AccessControlSections]'Access,Owner'
    if (!$dir.PSIsContainer -or ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        (Get-Acl -LiteralPath $Path).GetSecurityDescriptorSddlForm($parts) -cne $acl.GetSecurityDescriptorSddlForm($parts)) {
        throw 'Unexpected site folder, owner or rights.'
    }
}

# Copy only. Never invoke code from the share. Verify before renaming the local staging tree.
function Copy-AgentSiteTree {
    param([string]$Source,[string]$Target,[string]$Hash)
    if (!(Test-Path -LiteralPath $Target)) {
        $temp = "$Target.$([guid]::NewGuid().ToString('N'))"
        try {
            Assert-SiteMedia $Source $Hash
            Copy-Item -LiteralPath $Source -Destination $temp -Recurse -Force -ErrorAction Stop
            Assert-SiteMedia $temp $Hash
            [IO.Directory]::Move($temp,$Target)
        } finally {
            if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Recurse -Force }
        }
    }
    Assert-SiteMedia $Target $Hash
}

function Install-AgentSqlModule {
    param([string]$Hash)
    $source = 'C:\Hpc08Media\SqlModule'
    $target = 'C:\Program Files\WindowsPowerShell\Modules\SqlServer'
    Assert-SiteMedia $source $Hash
    $versions = @(Get-ChildItem -LiteralPath $source -Force)
    if ($versions.Count -ne 1 -or !$versions[0].PSIsContainer -or
        $versions[0].Name -notmatch '\A22\.\d+\.\d+(\.\d+)?\z') { throw 'Expect one approved SqlServer 22.x directory.' }
    Copy-AgentSiteTree $source $target $Hash
    $manifest = Join-Path $target "$($versions[0].Name)\SqlServer.psd1"
    $module = Test-ModuleManifest -Path $manifest -ErrorAction Stop
    if ($module.Name -ne 'SqlServer' -or $module.Version -ne [version]$versions[0].Name -or
        !$module.ExportedCommands.ContainsKey('Invoke-Sqlcmd')) { throw 'Review SqlServer version and exports.' }
}

# https://learn.microsoft.com/powershell/module/smbshare/new-smbshare
function Set-AgentClientShare {
    param([string]$Folder,[string[]]$Readers,[switch]$Close)
    $name = 'Hpc08Client$'
    $share = Get-SmbShare -Name $name -ErrorAction SilentlyContinue
    if (!$share) {
        if ($Close) { return }
        $null = New-SmbShare -Name $name -Path $Folder -ReadAccess $Readers -EncryptData $true `
            -CachingMode None -FolderEnumerationMode AccessBased -ErrorAction Stop
        $share = Get-SmbShare -Name $name -ErrorAction Stop
    }
    if (@($share).Count -ne 1 -or $share.Path -ine $Folder -or !$share.EncryptData -or $share.CachingMode -ne 'None' -or
        !(Get-SmbServerConfiguration).RejectUnencryptedAccess) { throw 'Unexpected client share or encryption policy.' }
    $actual = @(Get-SmbShareAccess -Name $name | ForEach-Object {
        "$($_.AccountName)|$($_.AccessRight)|$($_.AccessControlType)"
    })
    $expected = @($Readers | ForEach-Object { "$_|Read|Allow" })
    if ($actual.Count -ne $expected.Count -or (Compare-Object $actual $expected)) { throw 'Unexpected client share ACL.' }
    if ($Close) { Remove-SmbShare -Name $name -Confirm:$false -Force -ErrorAction Stop }
}

function Publish-AgentClient {
    param([string]$Root,[switch]$Close,[switch]$Run10)
    $readers = @('HPCLAB\SQL01$','HPCLAB\HN01$','HPCLAB\CN01$','HPCLAB\CN02$')
    if ($Run10) { $readers+=@('HPCLAB\CL01$','HPCLAB\OPS01$') }
    $folder = Join-Path $Root 'Client'
    if ($Close) { Set-AgentClientShare $folder $readers -Close; return }
    $source = 'C:\Program Files\Microsoft Configuration Manager\Client'
    $key = 'C:\ProgramData\Hpc08Site\client-root.txt'
    if (!(Test-Path -LiteralPath "$source\ccmsetup.exe") -or (Test-Path -LiteralPath "$source\client-root.txt") -or
        (Get-Item -LiteralPath $key -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw 'Unexpected client source or public site key.'
    }
    $temp = Join-Path $Root ([guid]::NewGuid().ToString('N'))
    try {
        # Reject reparse points, copy the approved complete client tree and bind its public site key.
        $digest = Get-SiteMediaHash $source
        Initialize-AgentSiteFolder $temp $readers
        foreach ($item in Get-ChildItem -LiteralPath $source -Force) {
            Copy-Item -LiteralPath $item.FullName -Destination $temp -Recurse -Force -ErrorAction Stop
        }
        Assert-SiteMedia $temp $digest
        Copy-Item -LiteralPath $key -Destination $temp -ErrorAction Stop
        $clientHash = Get-SiteMediaHash $temp
        if (!(Test-Path -LiteralPath $folder)) { [IO.Directory]::Move($temp,$folder) }
        Initialize-AgentSiteFolder $folder $readers
        Assert-SiteMedia $folder $clientHash
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Recurse -Force }
    }
    Set-AgentClientShare $folder $readers
    return $clientHash
}
# No external file, password, selected instance, or caller-supplied SQL. A new
# non-pooled connection checks the result even if the primary revocation ran.
function Get-AgentSqlRevokeCommand {
    $scriptText = @'
$ErrorActionPreference = 'Stop'
if ($env:COMPUTERNAME -ne 'SQL01' -or ![Security.Principal.WindowsIdentity]::GetCurrent().IsSystem) { exit 1 }
$cs = 'Server=lpc:SQL01;Integrated Security=SSPI;Database=master;Pooling=False;Encrypt=True;TrustServerCertificate=False;Connect Timeout=10'
$guard = 'IF SERVERPROPERTY(''MachineName'') <> N''SQL01'' OR @@SERVICENAME <> N''MSSQLSERVER'' OR ISNULL(CONVERT(nvarchar(40),CONNECTIONPROPERTY(''net_transport'')),N'''') <> N''Shared memory'' OR ISNULL(SUSER_SNAME(),N'''') <> N''NT AUTHORITY\SYSTEM'' OR ISNULL(ORIGINAL_LOGIN(),N'''') NOT IN (N''NT AUTHORITY\SYSTEM'',N''HPCLAB\SQL01$'') THROW 51120, ''Unexpected instance or user'', 1; '
foreach ($phase in 'remove','check') {
    $connection = [Data.SqlClient.SqlConnection]::new($cs)
    try {
        $connection.Open()
        $command = $connection.CreateCommand()
        try {
            if ($phase -eq 'remove') {
                $command.CommandText = $guard + 'IF IS_SRVROLEMEMBER(''sysadmin'')=1 ALTER SERVER ROLE [sysadmin] DROP MEMBER [NT AUTHORITY\SYSTEM];'
                $null = $command.ExecuteNonQuery()
            } else {
                $command.CommandText = $guard + 'SELECT ISNULL(IS_SRVROLEMEMBER(''sysadmin''),-1);'
                if ($command.ExecuteScalar() -ne 0) { exit 1 }
            }
        } finally { $command.Dispose() }
    } finally { $connection.Dispose() }
}
exit 0
'@
    return '-NoLogo -NoProfile -NonInteractive -Command "' + $scriptText.Replace("`r","") + '"'
}

# https://learn.microsoft.com/powershell/module/scheduledtasks/new-scheduledtasksettingsset
# The task is independent of the WSL controller, but still requires a working guest.
function Set-AgentSqlFailsafe {
    param([switch]$Disarm)
    if ($env:COMPUTERNAME -ne 'SQL01') { throw 'SQL safety timer belongs on SQL01 only.' }
    $name = 'Hpc08-RevokeSqlInit'
    $exe = 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe'
    $arguments = Get-AgentSqlRevokeCommand
    $existing = @(Get-ScheduledTask -TaskPath '\' -ErrorAction Stop | Where-Object TaskName -eq $name)
    if (!$Disarm) {
        if ($existing.Count) { throw 'Reconcile the previous SQL authorization first.' }
        $role = Invoke-SiteAdminSql "SELECT ISNULL(IS_SRVROLEMEMBER('sysadmin',N'NT AUTHORITY\SYSTEM'),0)"
        if ($role -ne 0) { throw 'Revoke the previous SQL authorization before continuing.' }
        $action = New-ScheduledTaskAction -Execute $exe -Argument $arguments
        $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(65)
        $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 3) `
            -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 2)
        $null = Register-ScheduledTask -TaskName $name -TaskPath '\' -Action $action -Trigger $trigger `
            -Settings $settings -User SYSTEM -RunLevel Highest -ErrorAction Stop
        $existing = @(Get-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction Stop)
    } elseif (!$existing.Count) { return }
    if ($existing.Count -ne 1 -or $existing[0].Principal.UserId -notin 'SYSTEM','NT AUTHORITY\SYSTEM','S-1-5-18' -or
        @($existing[0].Actions).Count -ne 1 -or $existing[0].Actions[0].Execute -ine $exe -or
        $existing[0].Actions[0].Arguments.Replace("`r","") -cne $arguments) { throw 'Unexpected SQL safety task.' }
    if ($Disarm) {
        Unregister-ScheduledTask -TaskPath '\' -TaskName $name -Confirm:$false -ErrorAction Stop
        if (Get-ScheduledTask -TaskPath '\' -ErrorAction Stop | Where-Object TaskName -eq $name) {
            throw 'Unexpected SQL safety task after removal.'
        }
        return
    }
    $minutes = ((Get-ScheduledTaskInfo -TaskPath '\' -TaskName $name).NextRunTime - (Get-Date)).TotalMinutes
    if ($minutes -lt 63 -or $minutes -gt 66 -or !$existing[0].Settings.StartWhenAvailable -or
        $existing[0].State -ne 'Ready' -or @($existing[0].Triggers).Count -ne 1) {
        throw 'Unconfirmed SQL safety task. No temporary authorization.'
    }
}

# Classify only documented reboot requests. Other installer failures are terminal.
# https://learn.microsoft.com/intune/configmgr/core/clients/deploy/about-client-installation-properties
function Test-AgentSiteReboot {
    param([string]$Phase,[string]$Message)
    if ($Message -eq 'Installer requires a restart. Reboot, verify and resume the phase.') { return $true }
    if ($Phase -eq 'Client' -and
        $Message -eq 'C:\Hpc08Media\Client\ccmsetup.exe failed with exit code 7. Check local setup log.') { return $true }
    if ($Phase -eq 'Prerequisites' -and $Message -eq 'Inspect role status, reboot and repeat prerequisites.') {
        return Test-AgentSitePending
    }
    return $false
}

function Test-AgentSitePending {
    return ((Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or
        (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'))
}

function Test-AgentComponent {
    param([string]$Phase)
    switch ($Phase) {
        Sql { return [bool](Get-Service -Name MSSQLSERVER -ErrorAction SilentlyContinue) }
        Site { return (Test-Path 'HKLM:\SOFTWARE\Microsoft\SMS\Identification') }
        Client { return [bool](Get-Service -Name CcmExec -ErrorAction SilentlyContinue) }
        default { throw 'Unexpected installation phase.' }
    }
}

function Assert-AgentComponentState {
    param([string]$Phase,[string]$Status,[string]$PreviousBoot,[string]$Boot)
    if ($Phase -eq 'Site' -and $Status -eq 'runtimeRestart') {
        if (!$PreviousBoot -or $PreviousBoot -eq $Boot) { throw 'Restart has not occurred.' }
        if (Test-AgentComponent Site) { throw 'Unexpected site before runtime restart.' }
        return
    }
    if ($Status -notin 'new','restart','complete') { throw 'Unresolved previous installer intent.' }
    if ($Status -eq 'restart' -and (!$PreviousBoot -or $PreviousBoot -eq $Boot)) { throw 'Restart has not occurred.' }
    # Prerequisites includes multiple independently detectable Windows roles and installers.
    if ($Phase -ne 'Prerequisites' -and (Test-AgentComponent $Phase) -ne ($Status -ne 'new')) {
        throw 'Unexpected or missing installed component. Inspect the guest logs before recovery.'
    }
}

function Save-AgentSiteRecord {
    param([string]$Path,[string]$Binding,[string]$Status,[string]$Boot)
    $text = @{binding=$Binding;status=$Status;boot=$Boot} | ConvertTo-Json -Compress
    [IO.File]::WriteAllText("$Path.tmp",$text)
    if ([IO.File]::Exists($Path)) { [IO.File]::Replace("$Path.tmp",$Path,[Management.Automation.Language.NullString]::Value) }
    else { [IO.File]::Move("$Path.tmp",$Path) }
}

function Invoke-AgentSiteScript {
    param($Options)
    & "$PSScriptRoot/../../site/Initialize-Site.ps1" @Options
}

# Waiting never re-runs an installer whose completion is unknown. A client
# waiting on policy can retry verification only while CcmExec is installed.
function Invoke-AgentSiteWithWait {
    param($Options)
    $phase = $Options.Phase
    $minutes = switch ($phase) { Boundary { 38 } Validate { 15 } Client { 8 } Site { 5 } default { 0 } }
    $limit = [datetime]::UtcNow.AddMinutes($minutes)
    do {
        try {
            $result = @(Invoke-AgentSiteScript $Options)
            return $result
        } catch {
            $message = $_.Exception.Message
            # switch binds $_ to the phase name, hiding the caught error.
            $isCimError = $_.Exception.GetType().Name -eq 'CimException'
            $retry = switch ($phase) {
                Boundary {
                    $message -in 'Wait for Enhanced HTTP and rerun Boundary. Check mpcontrol.log.',
                        'Waiting for mobileclient.tcf.',
                        'Check Primary Site, management point and distribution point readiness on CM01.'
                }
                Validate { $message -like 'Missing, duplicate, blocked or unapproved client *' }
                Client {
                    ($message -like 'Expected running H08 client with the approved trusted root.*' -or
                        $isCimError) -and (Test-AgentComponent Client)
                }
                Site {
                    $message -eq 'Expected a running H08 Primary Site. Check ConfigMgrSetup.log.' -and
                        (Test-AgentComponent Site)
                }
                default { $false }
            }
            if (!$retry -or [datetime]::UtcNow -ge $limit) { throw }
            Start-Sleep -Seconds 20
        }
    } while ($true)
}
function Get-AgentSiteDevices {
    param([object[]]$Results,[switch]$Run10)
    $names=@('SQL01','HN01','CN01','CN02')
    if ($Run10) { $names+=@('CL01','OPS01') }
    $ids = @{}
    foreach ($row in $Results) {
        if (!$row.PSObject.Properties['ResourceID']) { continue }
        if ($row.Name -notin $names -or $row.ResourceID -notmatch '\A[1-9][0-9]{0,9}\z' -or
            $ids.ContainsKey($row.Name) -or [int]$row.ResourceID -in $ids.Values) { throw 'Duplicate or foreign MCM resource.' }
        $ids[$row.Name.ToUpperInvariant()] = [int]$row.ResourceID
    }
    if ($ids.Count -ne $names.Count) { throw 'Missing validated clients.' }
    return $ids
}

function Invoke-AgentSiteInstall {
    param($Request,$Options,[string]$Root,[string]$Boot)
    $phase = $Options.Phase
    $statePath = Join-Path $Root "$phase.json"
    $binding = "$($Request.Node)/$phase/$($Options.MediaSha256)"
    if ($phase -eq 'Sql' -and $Request.Node -eq 'SQL01') { $binding += "/$($Request.Payload.ModuleSha256)" }
    if (Test-Path -LiteralPath "$statePath.tmp") { throw 'Incomplete installation journal.' }
    if (Test-Path -LiteralPath $statePath) {
        $prior = Get-Content -Raw -LiteralPath $statePath | ConvertFrom-Json
        if ($prior.binding -ine $binding) { throw 'Changed installer inputs.' }
        Assert-AgentComponentState $phase $prior.status $prior.boot $Boot
    } else { Assert-AgentComponentState $phase new '' $Boot }

    $restart = [pscustomobject]@{ready=$false;reboot=$true;boot=$Boot}
    if (Test-AgentSitePending) { return $restart }
    if ($phase -eq 'Sql' -and $Request.Node -eq 'SQL01') {
        Install-AgentSqlModule $Request.Payload.ModuleSha256
    }
    if ($phase -eq 'Client') {
        Copy-AgentSiteTree '\\CM01.hpc.test\Hpc08Client$' 'C:\Hpc08Media\Client' $Options.MediaSha256
    }
    Save-AgentSiteRecord $statePath $binding starting $Boot
    try { $null = Invoke-AgentSiteWithWait $Options }
    catch {
        if ($phase -eq 'Site' -and $_.Exception.Message -eq 'Visual C++ restart required before site setup.') {
            Save-AgentSiteRecord $statePath $binding runtimeRestart $Boot
            return $restart
        }
        if (!(Test-AgentSiteReboot $phase $_.Exception.Message)) { throw }
        Save-AgentSiteRecord $statePath $binding restart $Boot
        return $restart
    }
    Save-AgentSiteRecord $statePath $binding complete $Boot
    if (Test-AgentSitePending) { return $restart }
    return [pscustomobject]@{ready=$true;reboot=$false}
}

function Invoke-AgentSiteAction {
    param($Request,$Options,[string]$Root)
    $phase = $Options.Phase
    if ($phase -in 'Sql','Prerequisites','Site','Client') {
        $boot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().Ticks.ToString()
        return Invoke-AgentSiteInstall $Request $Options $Root $boot
    }
    if ($phase -in 'Boundary','Validate') {
        # The Azure guest agent may still have the environment from before site installation.
        $ui = [Environment]::GetEnvironmentVariable('SMS_ADMIN_UI_PATH','Machine')
        if (!$ui) { throw 'Missing local Configuration Manager console.' }
        $env:SMS_ADMIN_UI_PATH = $ui
    }
    if ($phase -eq 'PinSqlTls') {
        $pin = $Request.Payload
        Assert-AgentSqlPin $pin.certificate $pin.sha256
        $file = 'C:\Hpc08Media\SQL01.cer'
        if (!(Test-Path -LiteralPath $file)) {
            [IO.File]::WriteAllBytes($file,[Convert]::FromBase64String($pin.certificate))
        }
        if ((Get-Item -LiteralPath $file -Force).Attributes -band [IO.FileAttributes]::ReparsePoint -or
            (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -ne $pin.sha256) { throw 'Changed SQL01 pin.' }
    }
    if ($phase -eq 'EnableSqlInit') { Set-AgentSqlFailsafe }
    $rows = @(Invoke-AgentSiteWithWait $Options)
    $response = @{ready=$true;reboot=$false}
    switch ($phase) {
        SqlTls {
            $file = 'C:\ProgramData\Hpc08Site\SQL01.cer'
            $response.certificate = [Convert]::ToBase64String([IO.File]::ReadAllBytes($file))
            $response.sha256 = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
            Assert-AgentSqlPin $response.certificate $response.sha256
        }
        Boundary { $response.clientHash = Publish-AgentClient $Root -Run10:([bool]$Options['Run10']) }
        Validate {
            $response.resourceIds = Get-AgentSiteDevices $rows -Run10:([bool]$Options['Run10'])
            Publish-AgentClient $Root -Run10:([bool]$Options['Run10']) -Close
        }
        RevokeSqlInit {
            # Initialize-Site verifies the effective membership with a fresh connection.
            Set-AgentSqlFailsafe -Disarm
        }
    }
    return [pscustomobject]$response
}

function Invoke-McmSitePhase {
    param($Request)
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    if ($PSVersionTable.PSEdition -ne 'Desktop' -or ![Environment]::Is64BitProcess) {
        throw 'Use 64-bit Windows PowerShell 5.1.'
    }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if (!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Missing elevated guest token.'
    }
    $options = Get-AgentSiteParameters $Request $env:COMPUTERNAME $identity.Name
    $root = 'C:\ProgramData\Hpc08AgentSite'
    try {
        Initialize-AgentSiteFolder $root
        $lock = [IO.File]::Open("$root\site.lock",'OpenOrCreate','ReadWrite','None')
    } catch {
        if ($options.Phase -eq 'RevokeSqlInit') {
            # Do revoke on lock contention, but leave the independent timer armed.
            # A concurrent unfinished authorization must not lose its fallback.
            $null = Invoke-AgentSiteScript $options
        }
        throw
    }
    try { return Invoke-AgentSiteAction $Request $options $root }
    finally { $lock.Dispose() }
}
