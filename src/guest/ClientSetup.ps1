# Windows PowerShell 5.1. Client role only. Main.ps1 supplies the registry,
# protected work directory and SQL isolation checks, Setup.ps1 verifies media.
# https://learn.microsoft.com/powershell/high-performance-computing/manage-hpc-pack-certificates?view=hpc19-ps
function Assert-ClientSettings {
    # Never repair a failed client install by overwriting its validation settings.
    # https://github.com/Azure/hpcpack/blob/25374c26eadcbc6a206c5db89bee4aa3271a596b/CHANGELOG.md#L61-L65
    Confirm-GuestCertificateValidation
    foreach ($view in 'Registry64','Registry32') {
        $key = Open-GuestHpcKey -View $view -Writable $false
        try {
            # Client MSI may leave InstalledRole absent. Reject mixed roles too.
            foreach ($value in $key.GetValue('InstalledRole')) {
                if ($value -notin 'Client','ClientUtils','CL','CU') { throw 'Unexpected HPC server role.' }
            }
            foreach ($name in 'SSLThumbprint','TrustedClusterCertThumbprints','ClusterConnectionString') {
                if ($key.GetValue($name)) { throw 'Unexpected HPC server binding on the client.' }
            }
        } finally { $key.Dispose() }
    }
    foreach ($scope in 'Machine','User','Process') {
        foreach ($name in 'CCP_CONFIG_SSLThumbprint','CCP_CONFIG_TrustedClusterCertThumbprints',
                 'CCP_CONFIG_ClusterConnectionString','CCP_USERNAME','CCP_PASSWORD') {
            if ($null -ne [Environment]::GetEnvironmentVariable($name,$scope)) {
                throw 'Unexpected client environment override.'
            }
        }
        foreach ($name in 'CCP_CONNECTIONSTRING','CCP_SCHEDULER') {
            $value = [Environment]::GetEnvironmentVariable($name,$scope)
            if ($value -and $value -ne 'HN01') { throw 'Unexpected client scheduler.' }
        }
    }
    foreach ($scope in 'LocalMachine','CurrentUser') {
        foreach ($store in 'My','Root','TrustedPeople') {
            $path = "Cert:\$scope\$store"
            if ($store -eq 'TrustedPeople' -and !(Test-Path -LiteralPath $path -ErrorAction Stop)) { continue }
            foreach ($cert in Get-ChildItem -LiteralPath $path -ErrorAction Stop) {
                if ($cert.Subject -eq 'CN=HN01' -and ($cert.HasPrivateKey -or $store -ne 'My')) {
                    throw 'Private or directly trusted HPC leaf on CL01.'
                }
                if ($cert.Subject -like 'CN=HPC8364-*' -and $cert.HasPrivateKey) {
                    throw 'Private lab CA key on CL01.'
                }
            }
        }
    }
    foreach ($name in 'HN01','HN01.hpc.test') {
        $addresses = @(Get-GuestAddress $name)
        if ($addresses.Count -ne 1 -or $addresses[0] -ne '10.77.0.10') { throw 'Unexpected head address.' }
    }
}

# Digests measured in the full 8364 setup\HpcClient_x64.msi payload.
# https://www.microsoft.com/en-us/download/details.aspx?id=108895
function Get-ClientBinaryHashes {
    @{
        'job.exe'                     = '1dcb568173e0c043bbfb7d43727629957e1b17b1a62b2f4559ecedce22ed36a8'
        'ccppsh.dll'                  = '89bc954dae67031c5ec4f5edddb6ef262d12090e34660e160debf28e584873db'
        'Microsoft.Hpc.Scheduler.dll' = '40070f4f969978d963a9955576c779f1ceffe6b9d9205d1f316879a8aecbd850'
        'HpcJobManager.exe'           = '397a458147c36c9ced78e87702bc21f1c69bbc270066499f6781e7adec0c4378'
    }
}

function Get-ClientHome([string]$ProgramFiles,[string]$MachinePath) {
    # Program.Main in the chainer and the MSI Directory table use different
    # display names. Accept only these two exact roots under 64-bit Program Files.
    $paths = foreach ($name in 'Microsoft HPC Pack 2019','Microsoft (R) HPC Pack 2019') {
        Join-Path $ProgramFiles $name
    }
    $expected = $MachinePath.TrimEnd('\')
    if ($expected -notin $paths) { throw 'Unexpected HPC installation path.' }
    $expected
}

function Get-ClientBin {
    $expected = Get-ClientHome ([Environment]::GetFolderPath('ProgramFiles')) ([Environment]::GetEnvironmentVariable('CCP_HOME','Machine'))
    foreach ($scope in 'User','Process') {
        $value = [Environment]::GetEnvironmentVariable('CCP_HOME',$scope)
        if ($value -and $value.TrimEnd('\') -ne $expected) {
            throw 'Unexpected HPC installation path.'
        }
    }
    $bin = Join-Path $expected 'Bin'
    foreach ($path in $expected,$bin) {
        $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
        if (!$item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Invalid client directory.'
        }
    }
    $bin
}

# Safe to run without elevation. Recheck inside every process before an HPC call.
function Assert-ClientUtilities {
    if ($env:COMPUTERNAME -ne 'CL01' -or ![Environment]::Is64BitProcess) { throw 'Expected x64 CL01.' }
    Assert-ClientSettings
    $bin = Get-ClientBin
    $hashes = Get-ClientBinaryHashes
    foreach ($name in $hashes.Keys) {
        $path = Join-Path $bin $name
        $file = Get-Item -LiteralPath $path -Force -ErrorAction Stop
        $v = $file.VersionInfo
        $version = '{0}.{1}.{2}.{3}' -f $v.FileMajorPart,$v.FileMinorPart,$v.FileBuildPart,$v.FilePrivatePart
        if (($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $version -ne '6.3.8364.0' -or
            (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $hashes[$name]) {
            throw "Unexpected client binary $name."
        }
        $signature = Get-AuthenticodeSignature -FilePath $path
        if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(^|, )CN=Microsoft Corporation(,|$)') {
            throw "Client Authenticode failed for $name."
        }
    }
    $module = Join-Path $bin 'ccppsh.dll'
    Import-Module -Name $module -Global -ErrorAction Stop
    foreach ($name in 'New-HpcJob','Add-HpcTask','Submit-HpcJob','Get-HpcJob','Get-HpcTask') {
        $command = Get-Command -Name $name -ErrorAction Stop
        if ($command.CommandType -ne 'Cmdlet' -or $command.ImplementingType.Assembly.Location -ne $module) {
            throw "Unexpected implementation of $name."
        }
    }
}

function Assert-ClientServices {
    # HpcClient_x64.msi has no ServiceInstall table. Hpc* services belong
    # to HpcServer_x64.msi and HpcCompute_x64.msi. Include stopped services.
    $services = @(Get-CimInstance Win32_Service -ErrorAction Stop)
    if (!$services.Count -or @($services | Where-Object {
        $_.Name -like 'Hpc*' -or $_.Name -eq 'MSSQLSERVER' -or $_.Name -like 'MSSQL$*'
    }).Count) { throw 'Unexpected local HPC server or SQL service.' }
}

# A boot change alone does not mean the service used by RunAs is ready.
# ClientJoin configured automatic startup. Observe it as SYSTEM without
# starting a second setup, changing policy or retrying any user request.
# https://learn.microsoft.com/azure/virtual-machines/windows/run-command-managed
function Wait-ClientSecondaryLogon {
    for ($attempt=0; $attempt -le 30; $attempt++) {
        $service = @(Get-CimInstance Win32_Service -Filter "Name='seclogon'" -ErrorAction Stop)
        if ($service.Count -ne 1 -or $service[0].Name -ne 'seclogon' -or
            $service[0].StartMode -ne 'Auto') { throw 'Secondary Logon configuration invalid.' }
        if ($service[0].State -eq 'Running') { return }
        if ($attempt -lt 30) { Start-Sleep -Seconds 10 }
    }
    throw 'Secondary Logon readiness timeout.'
}

function Install-ClientUtilities($Config) {
    $work = Get-GuestWorkPath
    $receipt = Join-Path $work 'client-install.json'
    $boot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().Ticks.ToString()
    if (!(Test-Path -LiteralPath $receipt)) {
        if ($Config.action -ne 'ClientSetup') { throw 'Missing client installation receipt.' }
        Assert-ClientServices
        if ([Environment]::GetEnvironmentVariable('CCP_HOME','Machine') -or
            (Test-Path -LiteralPath 'HKLM:\SOFTWARE\Microsoft\HPC') -or
            (Test-Path -LiteralPath 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\HPC')) {
            throw 'Existing HPC installation. No automatic reinstallation.'
        }
        # As in Run 07, verify the full ZIP, setup.exe, chainer and signed MSIs.
        $setup = Get-HpcSetupMedia $work
        $media = Split-Path $setup
        $pins = @{
            'HpcClient_x64.msi'   = '2af4c4f61fb79e1caac37eb7aa9ee82e9e7956b1a7439ebec02f4b7567d9ec1c'
            'HpcSetupChainer.exe' = '8302c5f9b53e24820c7b2049847f8d2a17ed2d659256d98ed292c5f9820c781b'
        }
        foreach ($file in $pins.Keys) {
            $path = Join-Path $media "setup\$file"
            if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $pins[$file]) { throw 'Unexpected client media.' }
        }
        # Reserve once, even on parallel retries or interruption. A partial
        # receipt requires review. This is the client syntax in the 8364 help.
        $record = [ordered]@{lab=$Config.lab_id;boot=$boot;code=-1}
        $stream = [IO.File]::Open($receipt,'CreateNew','Write','None')
        try {
            $bytes = [Text.Encoding]::ASCII.GetBytes(($record | ConvertTo-Json -Compress))
            $stream.Write($bytes,0,$bytes.Length)
        } finally { $stream.Dispose() }
        $start = @{
            FilePath=$setup; WorkingDirectory=$media; PassThru=$true; Wait=$true
            ArgumentList='-Unattend -Client -CertificateValidation:CheckCACN'
        }
        $process = Start-Process @start
        if ($process.ExitCode -isnot [int]) { throw 'Missing client setup result.' }
        $record.code = [int]$process.ExitCode
        $record | ConvertTo-Json -Compress | Set-Content -LiteralPath $receipt -Encoding Ascii
        if ($record.code -notin 0,3010) { throw "HPC setup exit code $($record.code)" }
    }
    $prior = Get-Content -LiteralPath $receipt -Raw | ConvertFrom-Json
    if ($prior -isnot [pscustomobject] -or $prior.lab -cne $Config.lab_id -or
        $prior.boot -isnot [string] -or $prior.boot -notmatch '^\d{18}\z' -or [long]$prior.boot -gt [long]$boot -or
        ($prior.code -isnot [int] -and $prior.code -isnot [long]) -or $prior.code -notin 0,3010) {
        throw 'Review the client installation receipt and setup logs.'
    }
    $pending = $prior.code -eq 3010 -and $prior.boot -eq $boot
    if (!$pending) {
        Assert-ClientServices
        Assert-ClientUtilities
    }
    [pscustomobject]@{ready=(!$pending);code=[int]$prior.code;reboot=$pending;boot=$prior.boot}
}

# Probe only the candidate ports in infra/security.tf. A reachable listener
# alone does not establish which port the scheduler used during submission.
function Get-ClientHeadPorts {
    foreach ($port in 443,5800,5801,5802,5969,5999) {
        $client = [Net.Sockets.TcpClient]::new()
        try {
            $attempt = $client.BeginConnect([Net.IPAddress]::Parse('10.77.0.10'),$port,$null,$null)
            if (!$attempt.AsyncWaitHandle.WaitOne(2500)) { continue }
            $client.EndConnect($attempt)
            $port
        } catch [Net.Sockets.SocketException] {
            if ($_.Exception.SocketErrorCode -notin 'ConnectionRefused','TimedOut') { throw }
        } finally { $client.Dispose() }
    }
}

# Only a specific untrusted-root failure constitutes a negative result.
# https://learn.microsoft.com/windows/win32/secauthn/common-hresult-values
function Test-ClientUntrustedRoot([Exception]$Failure) {
    for ($ex=$Failure; $null -ne $ex; $ex=$ex.InnerException) {
        if ($ex.HResult -in 0x800B0109,0x80090325 -or
            $ex.Message -match '\b(UntrustedRoot|CERT_E_UNTRUSTEDROOT|SEC_E_UNTRUSTED_ROOT|0x800B0109|0x80090325)\b' -or
            $ex.Message -match 'certificate chain was issued by an authority that is not trusted|terminated in a root certificate which is not trusted') {
            return $true
        }
    }
    return $false
}

function Invoke-ClientTrustQuery($Config) {
    if ((Get-GuestIdentity) -ne 'HPCLAB\hpcsubmit09' -or $Config.ca_thumbprint -isnot [string] -or
        $Config.ca_thumbprint -notmatch '^[a-f0-9]{40}\z') {
        throw 'Unexpected client identity or CA.'
    }
    Assert-ClientUtilities
    $before = $Config.action -eq 'ClientTrustDenied'
    $machine = Test-Path -LiteralPath "Cert:\LocalMachine\Root\$($Config.ca_thumbprint)"
    $user = Test-Path -LiteralPath "Cert:\CurrentUser\Root\$($Config.ca_thumbprint)"
    if (($before -and ($machine -or $user)) -or (!$before -and !$machine)) {
        throw 'Unexpected trust store state on CL01.'
    }
    try {
        $null = Get-HpcJob -Scheduler HN01 -Owner 'HPCLAB\hpcsubmit09' -State All -ErrorAction Stop
    } catch {
        if (!$before -or !(Test-ClientUntrustedRoot $_.Exception)) { throw }
        return [pscustomobject]@{ready=$true;trust='Denied'}
    }
    if ($before) { throw 'HPC query unexpectedly succeeded before CA trust.' }
    [pscustomobject]@{ready=$true;trust='Accepted'}
}

function Invoke-ClientSetup($Config) {
    if ($env:COMPUTERNAME -ne 'CL01' -or $Config.node -ne 'CL01' -or ![Environment]::Is64BitProcess -or
        $Config.private_ips.CL01 -ne '10.77.0.20' -or $Config.private_ips.HN01 -ne '10.77.0.10') {
        throw 'Unexpected client setup target.'
    }
    if ($Config.action -in 'ClientTrustDenied','ClientTrustOk') { return Invoke-ClientTrustQuery $Config }
    if ($Config.action -notin 'ClientSetup','ClientCheck' -or (Get-GuestIdentity) -ne 'NT AUTHORITY\SYSTEM') {
        throw 'Client installation and health require SYSTEM.'
    }
    $machine = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
    if (!$machine.PartOfDomain -or $machine.DomainRole -ne 3 -or $machine.Domain -ne 'hpc.test' -or
        $machine.Name -ne 'CL01' -or $Config.lab_id -cnotmatch '^[a-z0-9-]{3,48}\z') {
        throw 'Expected a lab domain member on CL01.'
    }
    $install = Install-ClientUtilities $Config
    if ($Config.action -eq 'ClientSetup') { return $install }
    if (!$install.ready) { throw 'Client restart required.' }
    Wait-ClientSecondaryLogon
    $profiles = @(Get-NetFirewallProfile -PolicyStore ActiveStore -ErrorAction Stop)
    if ($profiles.Count -ne 3 -or ($profiles.Name | Sort-Object) -join ',' -ne 'Domain,Private,Public' -or
        @($profiles | Where-Object {
        $_.Enabled -ne 'True' -or @($_.DisabledInterfaceAliases | Where-Object { $_ -and $_ -ne 'NotConfigured' }).Count
    }).Count) { throw 'Client firewall disabled or interface excluded.' }
    if (Get-NetTCPConnection -State Listen -ErrorAction Stop | Where-Object {
        $_.LocalPort -in 5800,5801,5802,5969,5999,9093
    }) { throw 'Unexpected HPC listener on CL01.' }
    $ports = @(Get-ClientHeadPorts)
    if (!$ports.Count) { throw 'No reachable client endpoint on HN01.' }
    $sql = Test-GuestSqlIsolation $Config.sql_private_ip
    [pscustomobject]@{
        ready=$true;role='Client';version='6.3.8364.0';validation=2;firewall=$true;ports=$ports;sql_tcp=$sql
        boot=$install.boot
    }
}
