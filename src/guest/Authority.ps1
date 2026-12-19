# Windows PowerShell 5.1, SYSTEM on the assigned CA host. A dedicated disposable standalone CA.
# Keep the issuer private key in the Windows KSP. Return public DER only.
function Get-AuthorityPlan {
    param($Config)
    if ($Config.lab_id -cnotmatch '^[a-z][a-z0-9]{1,14}-[a-f0-9]{8}$' -or
        $Config.node -notin 'DC01','CA01' -or $Config.domain_fqdn -ne 'hpc.test' -or
        $Config.domain_netbios -ne 'HPCLAB') { throw 'Unexpected authority target.' }
    $name = "HPC8364-$($Config.lab_id)"
    $dir = 'C:\ProgramData\Hpc8364Lab\authority'
    $publish = 'C:\Windows\System32\CertSrv\CertEnroll'
    $cdp = "file:///C:/ProgramData/Hpc8364Lab/pki/$name.crl"
    # Windows SDK CertSrv.h, CSURL_SERVERPUBLISH (1) vs CSURL_ADDTOCERTCDP (2).
    # https://github.com/microsoft/win32metadata/blob/main/generation/WinSDK/RecompiledIdlHeaders/um/CertSrv.h
    [pscustomobject]@{
        Name=$name; ConfigString="$($Config.node)\$name"; Directory=$dir
        Receipt="$dir\authority.json"; RootPath="$dir\root.cer"
        CrlPath="$publish\$name.crl"; Cdp=$cdp
        CaSettings=@{
            CRLPublicationURLs=[string[]]@("1:$publish\$name.crl","2:$cdp")
            CACertPublicationURLs=[string[]]@("1:$publish\$name.crt")
            CRLPeriod='Days'; CRLPeriodUnits=7; CRLDeltaPeriodUnits=0
            ValidityPeriod='Days'; ValidityPeriodUnits=59
        }
        PolicySettings=@{
            # REQDISP_PENDINGFIRST | REQDISP_ISSUE. Only a separate local approval releases a request.
            RequestDisposition=0x101
            EnableRequestExtensionList=[string[]]@('2.5.29.14','2.5.29.15','2.5.29.17','2.5.29.19','2.5.29.37')
            EnableEnrolleeRequestExtensionList=[string[]]@('2.5.29.14','2.5.29.15','2.5.29.17','2.5.29.19','2.5.29.37')
        }
    }
}

# A standalone CA has no need for AD trust or web enrollment. Stop on any
# publication in this disposable forest. Never remove an existing trust object.
# https://learn.microsoft.com/windows-server/identity/ad-cs/monitor-ad-cs-health-enterprise-pki
function Assert-WorkgroupCa($Machine,$Address) {
    if ($Address -ne '10.77.0.5' -or $Machine.Name -ne 'CA01' -or
        $Machine.PartOfDomain -ne $false -or $Machine.DomainRole -ne 2) {
        throw 'Expected CA01 to be a standalone workgroup server.'
    }
}

function Assert-AuthorityHost {
    param($Config,[string]$Stage='check')
    if ($env:COMPUTERNAME -ne $Config.node -or $Config.node -notin 'CA01','DC01' -or $env:windir -ne 'C:\Windows' -or
        $env:ProgramData -ne 'C:\ProgramData' -or ![Security.Principal.WindowsIdentity]::GetCurrent().IsSystem) {
        throw 'Local SYSTEM on the assigned host required.'
    }
    if ($Config.node -eq 'CA01') {
        Assert-WorkgroupCa (Get-CimInstance Win32_ComputerSystem) $Config.private_ips.CA01
        if (Get-WindowsFeature -Name 'ADCS-*','AD-Domain-Services','Web-Server' | Where-Object {
            $_.Installed -and $_.Name -ne 'ADCS-Cert-Authority'
        }) { throw 'Unexpected CA host roles.' }
        return
    }
    $domain = Get-ADDomain -Server 'DC01.hpc.test'
    $record = Get-Content -Raw -LiteralPath 'C:\ProgramData\Hpc8364Lab\forest.json' | ConvertFrom-Json
    if ($record.lab -ne $Config.lab_id -or $record.completed -ne $true -or
        $domain.DNSRoot -ne 'hpc.test' -or $domain.Forest -ne 'hpc.test' -or
        $domain.NetBIOSName -ne 'HPCLAB' -or $domain.PDCEmulator -ne 'DC01.hpc.test') {
        throw 'Forest receipt or DC mismatch.'
    }
    $base = 'CN=Public Key Services,CN=Services,CN=Configuration,DC=hpc,DC=test'
    $filter = '(|(cACertificate=*)(certificateRevocationList=*)(objectClass=pKIEnrollmentService))'
    $objects = @(Get-ADObject -Server 'DC01.hpc.test' -SearchBase $base -LDAPFilter $filter -ErrorAction Stop)
    if ($objects.Count) {
        throw "Unexpected AD PKI publication. Stage=$Stage Count=$($objects.Count)"
    }
    if (Get-WindowsFeature -Name 'ADCS-*','Web-Server' | Where-Object {
        $_.Installed -and $_.Name -ne 'ADCS-Cert-Authority'
    }) { throw 'Unexpected web or additional certificate service role.' }
}

# Keep the SDK extension-list behavior. Reject SAN/CA/EKU/date request attributes,
# unrestricted request extensions, legacy KU and default CA:TRUE processing.
# https://learn.microsoft.com/en-us/defender-for-identity/security-assessment-edit-misconfigured-enrollment-agent
# https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-wcce/f1bcc8fb-2336-4247-9d8f-57ef472a7bd5
function Get-AuthorityEditMask {
    param([int]$Flags)
    $reject = 0x40000 -bor 0x8000 -bor 0x200 -bor 0x80 -bor 0x20 -bor 0x8 -bor 0x1
    # EDITF_REQUESTEXTENSIONLIST, DISABLEEXTENSIONLIST, BASICCONSTRAINTSCRITICAL, ENABLEAKIKEYID
    return (($Flags -band (-bnot $reject)) -bor 0x146)
}

function Confirm-AuthorityConfiguration {
    param($Key,[hashtable]$Settings,[switch]$Initialize)
    foreach ($pair in $Settings.GetEnumerator()) {
        $kind = if ($pair.Value -is [string[]]) { 'MultiString' }
                elseif ($pair.Value -is [int]) { 'DWord' } else { 'String' }
        if ($Initialize) { $Key.SetValue($pair.Key,$pair.Value,[Microsoft.Win32.RegistryValueKind]$kind) }
        $actual = $Key.GetValue($pair.Key)
        if ($null -eq $actual -or $Key.GetValueKind($pair.Key) -ne $kind -or
            ($actual -join '|') -cne ($pair.Value -join '|')) { throw "CA setting mismatch: $($pair.Key)." }
    }
}

function Confirm-AuthorityPolicy {
    param($Plan,[switch]$Initialize)
    $path = 'SYSTEM\CurrentControlSet\Services\CertSvc\Configuration'
    $active = Get-ItemPropertyValue "HKLM:\$path" -Name Active
    $policy = 'CertificateAuthority_MicrosoftDefault.Policy'
    if ($active -ne $Plan.Name -or
        (Get-ItemPropertyValue "HKLM:\$path\$active\PolicyModules" -Name Active) -ne $policy) {
        throw 'Wrong CA or policy module.'
    }
    $ca = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey("$path\$active",[bool]$Initialize)
    try {
        $exitName = 'CertificateAuthority_MicrosoftDefault.Exit'
        $exitModules = $ca.OpenSubKey('ExitModules')
        if (!$exitModules) { throw 'Missing CA exit module settings.' }
        try { $enabled = $exitModules.GetValue('Active') }
        finally { $exitModules.Dispose() }
        if ($enabled -isnot [string[]] -or $enabled.Count -ne 1 -or $enabled[0] -ne $exitName) {
            throw 'Unexpected CA exit module.'
        }
        $exitKey = $ca.OpenSubKey("ExitModules\$exitName",[bool]$Initialize)
        try {
            # No certificate publication by exit module, in particular no EXITPUB_ACTIVEDIRECTORY.
            Confirm-AuthorityConfiguration -Key $exitKey -Settings @{PublishCertFlags=0} -Initialize:$Initialize
        } finally { if ($exitKey) { $exitKey.Dispose() } }
        $module = $ca.OpenSubKey("PolicyModules\$policy",[bool]$Initialize)
        try {
            if ($ca.GetValue('CAType') -ne 3) { throw 'Expected a standalone root CA.' }
            # IF_NOREMOTEICERTREQUEST, IF_NOREMOTEICERTADMIN, IF_NOREMOTEICERTADMINBACKUP.
            $Plan.CaSettings.InterfaceFlags = [int]$ca.GetValue('InterfaceFlags') -bor 0x52
            $Plan.PolicySettings.EditFlags = Get-AuthorityEditMask $module.GetValue('EditFlags')
            Confirm-AuthorityConfiguration -Key $ca -Settings $Plan.CaSettings -Initialize:$Initialize
            Confirm-AuthorityConfiguration -Key $module -Settings $Plan.PolicySettings -Initialize:$Initialize
            $blocked = @($module.GetValue('DisableExtensionList'))
            foreach ($oid in $Plan.PolicySettings.EnableRequestExtensionList) {
                if ($blocked -contains $oid) { throw 'An explicit policy blocks a required CSR extension.' }
            }
            $hashes = @($ca.GetValue('CACertHash'))
            if ($hashes.Count -ne 1 -or ($hashes[0] -replace '\s','') -notmatch '^[a-f0-9]{40}$') {
                throw 'Expected one active CA certificate.'
            }
            return ($hashes[0] -replace '\s','').ToUpperInvariant()
        } finally { if ($module) { $module.Dispose() } }
    } finally { $ca.Dispose() }
}

function Get-AuthorityCertificate {
    param($Plan,[string]$Thumbprint)
    $cert = Get-Item -LiteralPath "Cert:\LocalMachine\My\$Thumbprint"
    try {
        $rsa = [Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPublicKey($cert)
        try { $modulusLength = $rsa.ExportParameters($false).Modulus.Length }
        finally { if ($rsa) { $rsa.Dispose() } }
        if (!$cert.HasPrivateKey -or $cert.Thumbprint -ne $Thumbprint -or
            $cert.GetNameInfo('SimpleName',$false) -ne $Plan.Name -or $cert.Subject -ne $cert.Issuer -or
            $cert.SignatureAlgorithm.Value -ne '1.2.840.113549.1.1.11' -or
            $cert.PublicKey.Oid.Value -ne '1.2.840.113549.1.1.1' -or $modulusLength -ne 384 -or
            ([int]$cert.Extensions['2.5.29.15'].KeyUsages -band 6) -ne 6 -or
            !$cert.Extensions['2.5.29.19'].CertificateAuthority -or $cert.Extensions['2.5.29.31'] -or
            $cert.Extensions['1.3.6.1.5.5.7.1.1'] -or $cert.NotBefore -gt (Get-Date) -or
            $cert.NotAfter -le (Get-Date) -or ($cert.NotAfter - $cert.NotBefore).TotalDays -gt 732) {
            throw 'Unexpected root certificate profile or lifetime.'
        }
        return [Convert]::ToBase64String($cert.RawData)
    } finally { $cert.Dispose() }
}

function Get-LabCaInfo {
    param($Config,[switch]$Bootstrap)
    $plan = Get-AuthorityPlan $Config
    Assert-AuthorityHost $Config
    $dir = Get-Item -LiteralPath $plan.Directory -Force
    if (!$dir.PSIsContainer -or ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Invalid authority directory.'
    }
    $record = Get-Content -LiteralPath $plan.Receipt -Raw | ConvertFrom-Json
    if ($record.lab -cne $Config.lab_id -or $record.completed -ne $true -or $record.name -cne $plan.Name -or
        $record.thumbprint -notmatch '^[A-F0-9]{40}$' -or
        ((!$Bootstrap -or $Config.ca_thumbprint) -and $Config.ca_thumbprint -ne $record.thumbprint)) {
        throw 'Foreign or incomplete CA receipt or changed pin.'
    }
    if ((Get-Service CertSvc).Status -ne 'Running') { throw 'CA service offline.' }
    $thumb = Confirm-AuthorityPolicy -Plan $plan
    if ($thumb -ne $record.thumbprint) { throw 'CA key change.' }
    $der = Get-AuthorityCertificate -Plan $plan -Thumbprint $thumb
    if ($der -cne [Convert]::ToBase64String([IO.File]::ReadAllBytes($plan.RootPath))) {
        throw 'Public CA file changed.'
    }
    $plan | Add-Member -NotePropertyName PublicDer -NotePropertyValue $der
    $plan | Add-Member -NotePropertyName Thumbprint -NotePropertyValue $thumb
    return $plan
}

# https://learn.microsoft.com/windows-server/administration/windows-commands/certutil
function Test-AuthorityCrl {
    param($Info)
    if (!(Test-Path -LiteralPath $Info.CrlPath -PathType Leaf)) { return $false }
    $file = Get-Item -LiteralPath $Info.CrlPath
    if ($file.LastWriteTimeUtc -lt [datetime]::UtcNow.AddDays(-5) -or
        ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return $false }
    $null = & "$env:windir\System32\certutil.exe" -verify $Info.CrlPath $Info.RootPath
    return $LASTEXITCODE -eq 0
}

function Publish-LabCaCrl {
    param($Info)
    $before = if (Test-Path -LiteralPath $Info.CrlPath) { (Get-FileHash -LiteralPath $Info.CrlPath).Hash }
    $null = & "$env:windir\System32\certutil.exe" -config $Info.ConfigString -crl
    if ($LASTEXITCODE) { throw 'CA CRL publication failed.' }
    for ($i=0; $i -lt 12; $i++) {
        if ((Test-Path -LiteralPath $Info.CrlPath) -and (Get-FileHash -LiteralPath $Info.CrlPath).Hash -ne $before -and
            (Test-AuthorityCrl $Info)) { return }
        Start-Sleep -Seconds 2
    }
    throw 'Missing, unchanged or invalid signed CRL.'
}

# https://learn.microsoft.com/en-us/powershell/module/adcsdeployment/install-adcscertificationauthority?view=windowsserver2025-ps
# https://learn.microsoft.com/windows-server/networking/core-network-guide/cncg/server-certs/prepare-the-capolicy-inf-file
function Install-AuthorityRoot {
    param($Config,$Plan)
    $inf = 'C:\Windows\CAPolicy.inf'
    if ($Config.ca_thumbprint -or (Test-Path -LiteralPath $Plan.Directory) -or
        (Test-Path -LiteralPath $inf) -or (Get-WindowsFeature ADCS-Cert-Authority).Installed -or
        (Test-Path 'HKLM:\SYSTEM\CurrentControlSet\Services\CertSvc\Configuration') -or
        (Get-ChildItem Cert:\LocalMachine\My | Where-Object { $_.GetNameInfo('SimpleName',$false) -eq $Plan.Name })) {
        throw 'Only a fresh DC without an existing CA can be initialized.'
    }
    $null = Get-GuestWorkPath
    $null = New-Item -ItemType Directory -Path $Plan.Directory
    $receipt = @{lab=$Config.lab_id;name=$Plan.Name;completed=$false;thumbprint=''}
    $receipt | ConvertTo-Json | Set-Content -LiteralPath $Plan.Receipt -Encoding ASCII
    $contents = @(
        '[Version]','Signature="$Windows NT$"','[Certsrv_Server]','LoadDefaultTemplates=0',
        'AlternateSignatureAlgorithm=0','CRLDeltaPeriodUnits=0','[CRLDistributionPoint]','[AuthorityInformationAccess]'
    )
    $contents | Out-File -LiteralPath $inf -Encoding ascii -NoClobber
    $role = Install-WindowsFeature -Name ADCS-Cert-Authority -IncludeManagementTools
    if (!$role.Success -or $role.RestartNeeded -eq 'Yes') { throw 'Check AD CS role installation.' }
    Assert-AuthorityHost $Config 'feature'
    Import-Module ADCSDeployment
    $params = @{
        CAType='StandaloneRootCA'; CACommonName=$Plan.Name
        CryptoProviderName='RSA#Microsoft Software Key Storage Provider'
        KeyLength=3072; HashAlgorithmName='SHA256'; ValidityPeriod='Years'; ValidityPeriodUnits=2
        Force=$true
    }
    try {
        $null = Install-AdcsCertificationAuthority @params -ErrorAction Stop
        Stop-Service -Name CertSvc -Confirm:$false
        Assert-AuthorityHost $Config 'setup'
        $thumb = Confirm-AuthorityPolicy -Plan $Plan -Initialize
        Assert-AuthorityHost $Config 'policy'
        $der = Get-AuthorityCertificate -Plan $Plan -Thumbprint $thumb
        [IO.File]::WriteAllBytes($Plan.RootPath,[Convert]::FromBase64String($der))
        Start-Service -Name CertSvc
        (Get-Service CertSvc).WaitForStatus('Running',[timespan]::FromMinutes(2))
        if ((Confirm-AuthorityPolicy -Plan $Plan) -ne $thumb) { throw 'CA changed on restart.' }
        Assert-AuthorityHost $Config 'restart'
        Publish-LabCaCrl -Info $Plan
        Assert-AuthorityHost $Config 'crl'
        $receipt.thumbprint=$thumb
        $receipt.completed=$true
        $receipt | ConvertTo-Json | Set-Content -LiteralPath $Plan.Receipt -Encoding ASCII
    } catch {
        if (Get-Service CertSvc -ErrorAction SilentlyContinue) { Stop-Service CertSvc -Confirm:$false }
        throw
    }
}

function Invoke-LabAuthority {
    param([ValidateSet('CaInstall','CaCheck','CaCrl')]$Action,$Config)
    $plan = Get-AuthorityPlan $Config
    if ($Action -eq 'CaInstall' -and !(Test-Path -LiteralPath $plan.Receipt)) {
        Assert-AuthorityHost $Config 'baseline'
        Install-AuthorityRoot -Config $Config -Plan $plan
    }
    $info = Get-LabCaInfo -Config $Config -Bootstrap:($Action -eq 'CaInstall')
    $der = $info.PublicDer
    if ($Action -eq 'CaCrl') {
        if (!(Test-AuthorityCrl $info)) { Publish-LabCaCrl -Info $info }
        $der = [Convert]::ToBase64String([IO.File]::ReadAllBytes($info.CrlPath))
    }
    if (!$der -or $der.Length -gt 2500) { throw 'CA result exceeds single response budget.' }
    [pscustomobject]@{thumbprint=$info.Thumbprint;der=$der}
}
