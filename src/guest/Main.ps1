# Windows PowerShell 5.1. Functions are included in a Managed Run Command script.
function Get-GuestWorkPath {
    $path = Join-Path $env:ProgramData 'Hpc8364Lab'
    if (!(Test-Path -LiteralPath $path)) { $null = New-Item $path -ItemType Directory }
    $item = Get-Item -LiteralPath $path -Force
    if (!$item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Invalid working directory.'
    }
    $acl = [Security.AccessControl.DirectorySecurity]::new()
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($sid in 'S-1-5-18','S-1-5-32-544') {
        $id = [Security.Principal.SecurityIdentifier]::new($sid)
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            $id,'FullControl','ContainerInherit,ObjectInherit','None','Allow'))
    }
    $acl.SetOwner([Security.Principal.SecurityIdentifier]::new('S-1-5-32-544'))
    Set-Acl -LiteralPath $path -AclObject $acl
    return $path
}

function Initialize-Guest {
    param($Config)
    # Managed Run Command requires Secondary Logon for explicit RunAsUser.
    # https://learn.microsoft.com/azure/virtual-machines/windows/run-command-managed
    Set-Service seclogon -StartupType Automatic
    Start-Service seclogon
    $null = Get-GuestWorkPath
    $os = Get-CimInstance Win32_OperatingSystem
    $machine = Get-CimInstance Win32_ComputerSystem
    if ($os.OSLanguage -ne 1033 -or $os.Caption -notmatch 'Windows Server 2025' -or
        ($machine.PartOfDomain -and $machine.Domain -ne $Config.domain_fqdn)) {
        throw 'Wrong Windows image or foreign domain.'
    }
    # AD DNS must work without hosts-file overrides.
    foreach ($line in Get-Content -LiteralPath "$env:windir\System32\drivers\etc\hosts") {
        $names = $line.Split('#')[0].Trim() -split '\s+'
        if ($names -match '^(DC01|HN01|CN01|CN02|CL01)(\.hpc\.test)?\.?$') { throw 'Unexpected hosts override.' }
    }
    [pscustomobject]@{ os=$os.Version; ready=$true }
}

function Get-GuestTransport {
    param($Config)
    $subject = "CN=$($Config.action)-$($Config.lab_id)-$env:COMPUTERNAME"
    $certs = @(Get-ChildItem Cert:\LocalMachine\My | Where-Object { $_.Subject -eq $subject })
    if (!$certs.Count) {
        $certs = @(New-SelfSignedCertificate -Subject $subject -Type DocumentEncryptionCertLegacyCsp `
            -KeyExportPolicy NonExportable -CertStoreLocation Cert:\LocalMachine\My -NotAfter (Get-Date).AddDays(100))
    }
    if ($certs.Count -ne 1 -or !$certs[0].HasPrivateKey) { throw 'Ambiguous VM transport certificate.' }
    [pscustomobject]@{ der=[Convert]::ToBase64String($certs[0].RawData) }
}

# Convert AD passwords once, immediately after decrypting the envelope.
# JSON decoding creates temporary strings. Do not retain them in the guest request.
function ConvertFrom-GuestPayload {
    param([byte[]]$Bytes)
    try {
        $fields = [Text.Encoding]::UTF8.GetString($Bytes) | ConvertFrom-Json
        foreach ($field in $fields.PSObject.Properties) {
            if ($field.Name -notin 'dsrm_password','join_password','setup_password','job_password','admin_password','client_join_password','submit_password','deny_password') {
                continue
            }
            if ($field.Value -isnot [string] -or $field.Value.Length -lt 20) { throw 'Invalid account password.' }
            $protected = [securestring]::new()
            for ($i=0; $i -lt $field.Value.Length; $i++) { $protected.AppendChar($field.Value[$i]) }
            $protected.MakeReadOnly()
            $field.Value = $protected
        }
        return $fields
    } finally { [Array]::Clear($Bytes,0,$Bytes.Length) }
}

function Read-GuestEnvelope {
    param([string]$Envelope, [string]$Thumb, [switch]$CurrentUser)
    if (!$Envelope) { return [pscustomobject]@{} }
    if ($Thumb -notmatch '^[a-f0-9]{40}$') { throw 'Invalid recipient.' }
    Add-Type -AssemblyName System.Security
    $scope = if ($CurrentUser) { 'CurrentUser' } else { 'LocalMachine' }
    $certificate = Get-Item -LiteralPath "Cert:\$scope\My\$Thumb" -ErrorAction Stop
    $store = [Security.Cryptography.X509Certificates.X509Certificate2Collection]::new()
    $null = $store.Add($certificate)
    $cms = [Security.Cryptography.Pkcs.EnvelopedCms]::new()
    $cms.Decode([Convert]::FromBase64String($Envelope))
    if ($CurrentUser) {
        # Decrypt(extraStore) can consult other local certificates as well.
        # Require the sole recipient to identify the pinned user key first.
        # https://learn.microsoft.com/dotnet/api/system.security.cryptography.pkcs.envelopedcms.decrypt
        if (!$certificate.HasPrivateKey -or $certificate.Thumbprint -ne $Thumb -or
            $cms.ContentEncryptionAlgorithm.Oid.Value -ne '2.16.840.1.101.3.4.1.42' -or
            $cms.RecipientInfos.Count -ne 1) { throw 'Unexpected client CMS recipient or encryption algorithm.' }
        $recipient = $cms.RecipientInfos[0].RecipientIdentifier
        if ([string]$recipient.Type -ne 'IssuerAndSerialNumber' -or
            $recipient.Value.IssuerName -cne $certificate.Issuer -or
            $recipient.Value.SerialNumber -ne $certificate.SerialNumber) { throw 'Unexpected client CMS recipient.' }
        $cms.Decrypt($cms.RecipientInfos[0],$store)
    } else { $cms.Decrypt($store) }
    ConvertFrom-GuestPayload -Bytes $cms.ContentInfo.Content
}

# AD authentication and DNS must work under the exact identity used by setup.
# https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.management/test-computersecurechannel?view=powershell-5.1
function Get-GuestAddress {
    param([string]$Name)
    [Net.Dns]::GetHostAddresses($Name) | ForEach-Object IPAddressToString
}

function Get-GuestIdentity {
    [Security.Principal.WindowsIdentity]::GetCurrent().Name
}

function Confirm-GuestDomain {
    param($Config)
    $machine = Get-CimInstance Win32_ComputerSystem
    $identity = Get-GuestIdentity
    if (!$machine.PartOfDomain -or $machine.DomainRole -ne 3 -or
        $machine.Domain -ne 'hpc.test' -or $identity -ne 'HPCLAB\hpcsetup') {
        throw 'A member server with the HPCLAB setup identity is required.'
    }
    if (!(Test-ComputerSecureChannel -Server 'DC01.hpc.test' -ErrorAction Stop)) {
        throw 'Broken AD member secure channel.'
    }
    foreach ($name in 'DC01','HN01','CN01','CN02') {
        $addresses = @(Resolve-DnsName "$name.hpc.test" -Server $Config.private_ips.DC01 -Type A -DnsOnly -NoHostsFile |
            Where-Object Type -eq 'A' | ForEach-Object IPAddress)
        if ($addresses.Count -ne 1 -or $addresses[0] -ne $Config.private_ips.$name) {
            throw 'Unexpected AD DNS result.'
        }
        if (@(Get-GuestAddress $name) -notcontains $Config.private_ips.$name) {
            throw 'Unexpected short-name resolution.'
        }
    }
    $sql = @(Get-GuestAddress $Config.sql_fqdn)
    if ($sql.Count -ne 1 -or $sql[0] -ne $Config.sql_private_ip) { throw 'Private SQL DNS forwarding is required.' }
    [pscustomobject]@{ ready=$true; domain=$machine.Domain; identity=$identity; secure_channel=$true; sql_ip=$sql[0] }
}

# Select the real registry view, independently of the caller's bitness.
# https://learn.microsoft.com/dotnet/api/microsoft.win32.registrykey.openbasekey
function Open-GuestHpcKey {
    param([Microsoft.Win32.RegistryView]$View, [bool]$Writable)
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine', $View)
    try {
        $path = 'SOFTWARE\Microsoft\HPC'
        if ($Writable -and $View -eq 'Registry32') {
            # Some feature combinations omit the 32-bit client key.
            return $base.CreateSubKey($path)
        }
        return $base.OpenSubKey($path, $Writable)
    } finally { $base.Dispose() }
}

# On the 8364 media, CheckCACN = 2. See research/validation.md for MSI defaults.
# https://github.com/Azure/hpcpack/blob/25374c26eadcbc6a206c5db89bee4aa3271a596b/CHANGELOG.md#L190-L203
function Confirm-GuestCertificateValidation {
    param([switch]$Initialize)
    $name = 'CertificateValidationType'
    foreach ($scope in 'Machine','User','Process') {
        if ($null -ne [Environment]::GetEnvironmentVariable("CCP_CONFIG_$name", $scope)) {
            throw 'Unexpected certificate validation override.'
        }
    }
    foreach ($view in 'Registry64','Registry32') {
        $key = Open-GuestHpcKey -View $view -Writable ([bool]$Initialize)
        if ($null -eq $key) { throw "Missing HPC key in $view." }
        try {
            if ($Initialize) { $key.SetValue($name, 2, [Microsoft.Win32.RegistryValueKind]::DWord) }
            if ($key.GetValue($name) -ne 2 -or $key.GetValueKind($name) -ne 'DWord') {
                throw "Expected strict CA and name validation in $view."
            }
        } finally { $key.Dispose() }
    }
}

# Negative reachability check from each compute. HN01 performs a positive TLS
# and identity test against the same endpoint in Database.ps1.
function Test-GuestSqlIsolation {
    param([string]$Address)
    if ($Address -ne '10.77.1.10') { throw 'Unexpected SQL private endpoint.' }
    $client = [Net.Sockets.TcpClient]::new()
    try {
        $attempt = $client.BeginConnect([Net.IPAddress]::Parse($Address),1433,$null,$null)
        if (!$attempt.AsyncWaitHandle.WaitOne(5000)) { return 'timeout' }
        try { $client.EndConnect($attempt) }
        catch [Net.Sockets.SocketException] {
            if ($_.Exception.SocketErrorCode -in 'ConnectionRefused','TimedOut') { return 'refused-or-timeout' }
            throw
        }
        throw 'Compute has unexpected TCP connectivity to the private SQL endpoint.'
    } finally { $client.Dispose() }
}

# File hashes measured under Bin in Microsoft's x64 media. These DLLs also
# match KB5134825 byte for byte. MSI ProductVersion stays at 6.3.8328.0.
# https://www.microsoft.com/en-us/download/details.aspx?id=108895
# See research/versions-8363-8364.md for MSI features and patch boundaries.
function Get-HpcBuildHashes {
    param([Parameter(Mandatory)][ValidateSet('HN','CN','Client')][string]$Role)
    switch ($Role) {
        'HN' { @{
            'HpcSchedulerCore.dll' = '4816be2ec8cba6934b7af784fc21fe31952b48126ee2c482fe80a355a0e8fda2'
            'HpcSessionCore.dll'   = 'd1d1c82c03e014ba83af79c75c53bed0dc555bee9d0d288f2a0a9359a5b7dea2'
        } }
        'CN' { @{
            'HpcServerVersion.dll'  = '2170148312d51e08a28e208f16d82bd7707fb76b37011e2b81ab5e18c12aa982'
            'HpcManagementCore.dll' = 'ba339483a2c486bac7ff48d60c95a3bcfd1947d06dd991f824f300151d315f05'
        } }
        'Client' { @{
            'HpcClientVersion.dll'                = 'e3d88a43fad21fa5f293bf077ebb1a5230efdc8bc9b8f0c319b6a82a6d981809'
            'HpcCommon.dll'                       = '500f3d9e1f7222a7c4446c36d582ad27ec408a621c083516714949700f42d157'
            'Microsoft.Hpc.Scheduler.Session.dll' = '069421af41b2c769a2ecb45553afa79c63afca29af621e48d90bedbc71f04825'
        } }
    }
}

# The patch does not replace these files. All current setups use full media.
# Never infer the application of a Windows Installer patch from file versions.
function Get-HpcFullInstallHashes {
    param([Parameter(Mandatory)][string]$Role)
    $hashes = Get-HpcBuildHashes $Role
    switch ($Role) {
        'HN' { $hashes['HpcScheduler.exe'] = 'e64795ce4d6ff1d2573b3d62602b6d79f634c0c5173d84eda9b6ddae3da08df9' }
        'CN' { $hashes['HpcNodeManager.exe'] = '2cd0b032783e3fe54ce8ae33b225777f1a5069281cfe7dc6e3694b9c9e743778' }
        'Client' { $hashes += @{
            'job.exe'                     = '1dcb568173e0c043bbfb7d43727629957e1b17b1a62b2f4559ecedce22ed36a8'
            'ccppsh.dll'                  = '89bc954dae67031c5ec4f5edddb6ef262d12090e34660e160debf28e584873db'
            'Microsoft.Hpc.Scheduler.dll' = '40070f4f969978d963a9955576c779f1ceffe6b9d9205d1f316879a8aecbd850'
            'HpcJobManager.exe'           = '397a458147c36c9ced78e87702bc21f1c69bbc270066499f6781e7adec0c4378'
        } }
    }
    return $hashes
}

function Confirm-HpcFullInstall {
    param([Parameter(Mandatory)][string]$Role,[Parameter(Mandatory)][string]$Bin)
    $hashes = Get-HpcFullInstallHashes $Role
    $files = @($hashes.Keys | Sort-Object)
    foreach ($name in $files) {
        $path = Join-Path $Bin $name
        $file = Get-Item -LiteralPath $path -Force -ErrorAction Stop
        $v = $file.VersionInfo
        $version = '{0}.{1}.{2}.{3}' -f $v.FileMajorPart,$v.FileMinorPart,$v.FileBuildPart,$v.FilePrivatePart
        if (($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $version -cne '6.3.8364.0' -or
            (Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash -ne $hashes[$name]) {
            throw "Unexpected $Role binary $name for the full 8364 installation."
        }
        $signature = Get-AuthenticodeSignature -LiteralPath $path -ErrorAction Stop
        if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(^|, )CN=Microsoft Corporation(,|$)') {
            throw "HPC Authenticode failed for $name."
        }
    }
    # Every file must report the same exact build before evidence is returned.
    [pscustomobject]@{version=$version;files=$files}
}

function Get-GuestHealth {
    param($Config)
    $os = Get-CimInstance Win32_OperatingSystem
    $domain = Confirm-GuestDomain $Config
    $key = 'HKLM:\SOFTWARE\Microsoft\HPC'
    $head = $env:COMPUTERNAME -eq 'HN01'
    $service = if ($head) { 'HpcScheduler' } else { 'HpcNodeManager' }
    $role = if ($head) { 'HN' } else { 'CN' }
    $hpc = Get-ItemProperty $key
    if ($hpc.InstalledRole -notcontains $role -or $hpc.NonDomainRole -isnot [int] -or $hpc.NonDomainRole -ne 0 -or
        $hpc.SSLThumbprint -ne $Config.thumbprint) { throw 'Unexpected HPC role, domain mode or certificate.' }
    if (!$head -and $hpc.ClusterConnectionString -ne 'HN01') { throw 'Wrong cluster.' }
    $homeDir = [Environment]::GetEnvironmentVariable('CCP_HOME','Machine')
    $build = Confirm-HpcFullInstall -Role $role -Bin (Join-Path $homeDir 'Bin')
    if (Get-Service -Name 'MSSQL$COMPUTECLUSTER' -ErrorAction SilentlyContinue) { throw 'Unexpected local SQL instance.' }
    $profiles = @(Get-NetFirewallProfile -PolicyStore ActiveStore -ErrorAction Stop)
    if ($profiles.Count -ne 3 -or @($profiles | Where-Object {
        $_.Enabled -ne 'True' -or @($_.DisabledInterfaceAliases | Where-Object { $_ -and $_ -ne 'NotConfigured' }).Count
    }).Count) { throw 'Firewall disabled or interface excluded.' }
    Confirm-GuestCertificateValidation
    if (Get-NetTCPConnection -State Listen -ErrorAction Stop | Where-Object { $_.LocalPort -eq 9093 }) { throw 'Unexpected 9093 listener.' }
    foreach ($name in @($service) + $(if ($head) { 'HpcManagement' })) {
        if ($name) { (Get-Service $name).WaitForStatus('Running',[timespan]::FromMinutes(4)) }
    }
    $sql = if ($head) { 'see Verify' } else { Test-GuestSqlIsolation $Config.sql_private_ip }
    [pscustomobject]@{ version=$build.version; verified_files=$build.files; role=$role; domain=$domain.domain; sql_tcp=$sql; validation=2; firewall=$true
        thumbprint=$hpc.SSLThumbprint; boot=$os.LastBootUpTime.ToUniversalTime().Ticks.ToString() }
}

function Invoke-GuestPhase {
    param($Config, $Secrets)
    $action = $Config.action
    $forest = @('Promote','Directory','DirectoryCheck','Seal')
    $dcOnly = $forest + 'PkiAudit'
    if ($action -in 'CaInstall','CaCheck','CaCrl','CaIssue','CaRevoke') {
        $issuer = if ($Config.private_ips.PSObject.Properties['CA01']) { 'CA01' } else { 'DC01' }
        if ($env:COMPUTERNAME -ne $issuer) { throw 'Incorrect CA target.' }
    } elseif ($env:COMPUTERNAME -eq 'CA01' -or ($env:COMPUTERNAME -eq 'DC01' -and $action -notin ($dcOnly + 'Transport' + 'Boot')) -or
        ($env:COMPUTERNAME -ne 'DC01' -and $action -in $dcOnly)) { throw 'Incorrect DC action.' }
    if ($action -in 'SqlSessions','SqlProbe','Prepare','Verify','Configure','Join','Job','Resume','Drain' -and
        $env:COMPUTERNAME -ne 'HN01') { throw 'Head-only action.' }
    switch ($action) {
        'PkiAudit' {
            Assert-AuthorityHost $Config
            return [pscustomobject]@{publications=0}
        }
        'Bootstrap' { return Initialize-Guest $Config }
        { $_ -in 'Transport','HpcTransport' } { return Get-GuestTransport $Config }
        { $_ -in 'CaInstall','CaCheck','CaCrl' } { return Invoke-LabAuthority -Action $action -Config $Config }
        { $_ -in 'CaIssue','CaRevoke' } { return Invoke-LabIssue -Action $action -Config $Config }
        { $_ -in 'TrustCa','CheckIssued','CheckRevoked' } { return Invoke-LabTrust -Action $action -Config $Config }
        { $_ -in $forest } { return Invoke-LabForest -Action $action -Config $Config -Secrets $Secrets }
        { $_ -in 'DomainJoin','Member' } { return Invoke-LabMember -Action $action -Config $Config -Secrets $Secrets }
        'DomainCheck' { return Confirm-GuestDomain $Config }
        'Health' { return Get-GuestHealth $Config }
        'Boot' { return [pscustomobject]@{ boot=(Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().Ticks.ToString() } }
        'Setup' {
            $receipt = Install-GuestHpc $Config
            if ($receipt.code -notin 0,3010) { throw 'Expected a successful HPC setup receipt.' }
            Confirm-GuestCertificateValidation -Initialize
            return $receipt
        }
        'SqlIsolation' {
            if ($env:COMPUTERNAME -notin 'CN01','CN02') { throw 'Expected a compute node.' }
            return [pscustomobject]@{isolation=Test-GuestSqlIsolation $Config.sql_private_ip}
        }
        { $_ -in 'SqlSessions','SqlProbe','Prepare','Verify' } { return Invoke-LabDatabase -Action $action -Config $Config -Secrets $Secrets }
        { $_ -in 'Stage','Check','Switch','Retire' } { return Invoke-LabCertificate -Action $action -Config $Config -Secrets $Secrets }
        { $_ -in 'Configure','Join','Job','Drain','Resume' } { return Invoke-LabCluster -Action $action -Config $Config -Secrets $Secrets }
        default { throw 'Unknown guest action.' }
    }
}

function Start-GuestRequest {
    param($Config,[string]$Envelope)
    try {
        $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
        if (!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) -or
            ![Environment]::Is64BitProcess -or $Config.node -ne $env:COMPUTERNAME) {
            throw 'A matching x64 VM and elevated local token are required.'
        }
        if ($Config.domain_fqdn -ne 'hpc.test' -or $Config.domain_netbios -ne 'HPCLAB') {
            throw 'Unexpected domain configuration.'
        }
        $pkiActions = @('PkiAudit','CaInstall','CaCheck','CaCrl','CaIssue','CaRevoke','TrustCa','CheckIssued','CheckRevoked')
        $systemActions = @('Bootstrap','Transport','Boot','Promote','Directory','Seal','DirectoryCheck','DomainJoin','Member') + $pkiActions
        if ($Config.action -in $systemActions) {
            if (!$principal.Identity.IsSystem) { throw 'SYSTEM required for AD provisioning.' }
        } elseif ($principal.Identity.Name -ne 'HPCLAB\hpcsetup') {
            throw 'Elevated HPCLAB setup account required.'
        }
        if ($Config.action -eq 'Setup') { $null = Confirm-GuestDomain $Config }
        if ($Envelope -and $Config.action -in $pkiActions) {
            throw 'Unexpected PKI envelope.'
        }
        $secrets = Read-GuestEnvelope $Envelope $Config.recipient
        try { $data = Invoke-GuestPhase -Config $Config -Secrets $secrets }
        finally {
            foreach ($field in $secrets.PSObject.Properties) {
                if ($field.Value -is [securestring]) { $field.Value.Dispose() }
            }
            $secrets = $null
        }
        if ($null -eq $data -or $data -is [array]) { throw 'Unexpected guest result cardinality.' }
        if ($Config.action -eq 'Switch') {
            $boot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().Ticks.ToString()
            $data | Add-Member -NotePropertyName boot -NotePropertyValue $boot
        }
        $result = @{node=$env:COMPUTERNAME; action=$Config.action; data=$data} | ConvertTo-Json -Depth 7 -Compress
        $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($result))
        if ($encoded.Length -gt 3700) { throw 'Response would exceed Run Command capacity.' }
        Write-Output "LAB_RESULT:$encoded"
    } catch {
        # No raw exception or error stream: SQL and setup exceptions can carry sensitive values.
        $err = $_
        $detail = '{0} line={1} type={2} hresult={3}' -f $Config.action,$err.InvocationInfo.ScriptLineNumber,
            $err.Exception.GetType().Name,$err.Exception.HResult
        if ($Config.action -eq 'CaIssue' -and $err.Exception.Message -cmatch '^Unexpected leaf (pin|issuer|subject|privatekey|missingBC|constraints|publickey|receipt|database)\.$') {
            $detail += " leaf=$($Matches[1])"
        }
        if ($err.Exception.Message -match '^HPC setup exit code ([0-9-]+)$') { $detail += " setup=$($Matches[1])" }
        if ($err.Exception.Message -cmatch '^Unexpected AD PKI publication\. Stage=(baseline|feature|setup|policy|restart|crl|check) Count=(\d+)$') {
            $detail += " publication=$($Matches[1]).$($Matches[2])"
        }
        if ($err.Exception.Message -match '^Azure SQL (HPC[a-zA-Z]+) / (Guard|Provision|Probe|Readback) failed \(([-0-9]+|no-result)\)\.') {
            $detail += " sql=$($Matches[1]).$($Matches[2]).$($Matches[3])"
        }
        Write-Output "LAB_ERROR:$detail"
        exit 1
    }
}
