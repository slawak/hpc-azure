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
    if ($os.OSLanguage -ne 1033 -or $os.Caption -notmatch 'Windows Server 2025' -or
        (Get-CimInstance Win32_ComputerSystem).PartOfDomain) { throw 'Wrong Windows image or domain mode.' }
    # Short names, not Azure resource names, identify HPC nodes. Fail on conflicts.
    $hostsPath = "$env:windir\System32\drivers\etc\hosts"
    foreach ($name in 'HN01','CN01','CN02') {
        $ip = $Config.private_ips.$name
        if ($ip -notmatch '^10\.77\.0\.1[012]$') { throw 'Unexpected node network.' }
        $records = @(foreach ($entry in Get-Content -LiteralPath $hostsPath) {
            $parts = ($entry.Split('#')[0].Trim() -split '\s+')
            if ($parts -contains $name) { $parts[0] }
        })
        if ($records.Count -gt 1 -or ($records.Count -and $records[0] -ne $ip)) { throw 'Conflicting hosts record.' }
        if (!$records.Count) { Add-Content -LiteralPath $hostsPath -Encoding Ascii -Value ("`r`n$ip $name # HPC8364 lab") }
    }
    Clear-DnsClientCache
    foreach ($name in 'HN01','CN01','CN02') {
        if (@([Net.Dns]::GetHostAddresses($name) | ForEach-Object IPAddressToString) -notcontains $Config.private_ips.$name) {
            throw 'Unexpected cluster name resolution.'
        }
    }
    [pscustomobject]@{ os=$os.Version; ready=$true }
}

function Get-GuestTransport {
    param($Config)
    $subject = "CN=HpcTransport-$($Config.lab_id)-$env:COMPUTERNAME"
    $certs = @(Get-ChildItem Cert:\LocalMachine\My | Where-Object { $_.Subject -eq $subject })
    if (!$certs.Count) {
        $certs = @(New-SelfSignedCertificate -Subject $subject -Type DocumentEncryptionCertLegacyCsp `
            -KeyExportPolicy NonExportable -CertStoreLocation Cert:\LocalMachine\My -NotAfter (Get-Date).AddDays(100))
    }
    if ($certs.Count -ne 1 -or !$certs[0].HasPrivateKey) { throw 'Ambiguous VM transport certificate.' }
    [pscustomobject]@{ der=[Convert]::ToBase64String($certs[0].RawData) }
}

function Read-GuestEnvelope {
    param([string]$Envelope, [string]$Thumb)
    if (!$Envelope) { return [pscustomobject]@{} }
    if ($Thumb -notmatch '^[a-f0-9]{40}$') { throw 'Invalid recipient.' }
    Add-Type -AssemblyName System.Security
    $certificate = Get-Item "Cert:\LocalMachine\My\$Thumb"
    $store = [Security.Cryptography.X509Certificates.X509Certificate2Collection]::new()
    $null = $store.Add($certificate)
    $cms = [Security.Cryptography.Pkcs.EnvelopedCms]::new()
    $cms.Decode([Convert]::FromBase64String($Envelope))
    $cms.Decrypt($store)
    [Text.Encoding]::UTF8.GetString($cms.ContentInfo.Content) | ConvertFrom-Json
}

function New-GuestJobUser {
    param($Secrets)
    $existing = Get-LocalUser -Name hpcjob -ErrorAction SilentlyContinue
    if (!$existing) {
        $pw = ConvertTo-SecureString $Secrets.job_password -AsPlainText -Force
        $existing = New-LocalUser -Name hpcjob -Password $pw -Description 'HPC8364 lab jobs'
    }
    $admins = Get-LocalGroupMember -SID 'S-1-5-32-544'
    if ($existing.Description -ne 'HPC8364 lab jobs' -or !$existing.Enabled -or
        @($admins | ForEach-Object { $_.SID.Value }) -contains $existing.SID.Value) { throw 'Invalid or privileged job account.' }
    $users = Get-LocalGroup -SID 'S-1-5-32-545'
    if (@(Get-LocalGroupMember -Group $users | ForEach-Object { $_.SID.Value }) -notcontains $existing.SID.Value) {
        Add-LocalGroupMember -Group $users -Member $existing
    }
    [pscustomobject]@{ job_user=$existing.Name }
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

function Get-GuestHealth {
    param($Config)
    $os = Get-CimInstance Win32_OperatingSystem
    $key = 'HKLM:\SOFTWARE\Microsoft\HPC'
    $head = $env:COMPUTERNAME -eq 'HN01'
    $service = if ($head) { 'HpcScheduler' } else { 'HpcNodeManager' }
    $role = if ($head) { 'HN' } else { 'CN' }
    $hpc = Get-ItemProperty $key
    if ($hpc.InstalledRole -notcontains $role -or [int]$hpc.NonDomainRole -ne 1 -or
        $hpc.SSLThumbprint -ne $Config.thumbprint) { throw 'Unexpected HPC role, domain mode or certificate.' }
    if (!$head -and $hpc.ClusterConnectionString -ne 'HN01') { throw 'Wrong cluster.' }
    $homeDir = [Environment]::GetEnvironmentVariable('CCP_HOME','Machine')
    $binary = Get-Item (Join-Path $homeDir "Bin\$service.exe")
    # MSI ProductVersion can still read 6.3.8328.0. Inspect the actual role binary.
    $v = $binary.VersionInfo
    $version = '{0}.{1}.{2}.{3}' -f $v.FileMajorPart,$v.FileMinorPart,$v.FileBuildPart,$v.FilePrivatePart
    if ($version -ne '6.3.8364.0') { throw 'Wrong HPC binary version.' }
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
    [pscustomobject]@{ version=$version; role=$role; sql_tcp=$sql; validation=2; firewall=$true
        thumbprint=$hpc.SSLThumbprint; boot=$os.LastBootUpTime.ToUniversalTime().Ticks.ToString() }
}

function Invoke-GuestPhase {
    param($Config, $Secrets)
    $action = $Config.action
    if ($action -in 'Prepare','Verify','Configure','Join','Job','Resume','Drain','User' -and
        $env:COMPUTERNAME -ne 'HN01') { throw 'Head-only action.' }
    switch ($action) {
        'Bootstrap' { return Initialize-Guest $Config }
        'Transport' { return Get-GuestTransport $Config }
        'User' { return New-GuestJobUser $Secrets }
        'Health' { return Get-GuestHealth $Config }
        'Boot' { return [pscustomobject]@{ boot=(Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().Ticks.ToString() } }
        'Setup' {
            $receipt = Install-GuestHpc $Config
            if ($receipt.code -notin 0,3010) { throw 'Expected a successful HPC setup receipt.' }
            Confirm-GuestCertificateValidation -Initialize
            return $receipt
        }
        { $_ -in 'Prepare','Verify' } { return Invoke-LabDatabase -Action $action -Config $Config -Secrets $Secrets }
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
        $secrets = Read-GuestEnvelope $Envelope $Config.recipient
        $data = Invoke-GuestPhase -Config $Config -Secrets $secrets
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
        if ($err.Exception.Message -match '^HPC setup exit code ([0-9-]+)$') { $detail += " setup=$($Matches[1])" }
        if ($err.Exception.Message -match '^Azure SQL (HPC[a-zA-Z]+) / (Guard|Provision|Probe|Readback) failed \(([-0-9]+|no-result)\)\.') {
            $detail += " sql=$($Matches[1]).$($Matches[2]).$($Matches[3])"
        }
        Write-Output "LAB_ERROR:$detail"
        exit 1
    }
}

