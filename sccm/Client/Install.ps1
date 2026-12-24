# Windows PowerShell 5.1 x64. Load Common.ps1, Client/Profile.ps1 and Media.ps1 for setup.
# https://github.com/slawak/hpc-azure/blob/fdf0097f2dd1716642852295bc6e8ed489f76986/src/guest/ClientSetup.ps1
# No HPC service keys, role registration, SQL logins or credentials on a submission host.
function Get-HpcClientBoot {
    (Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime.ToUniversalTime().Ticks
}

function Assert-HpcClientMachine($Profile) {
    Assert-HpcClientProfile $Profile
    $pc = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
    if (![Environment]::Is64BitProcess -or $env:COMPUTERNAME -ne $Profile.Client -or
        $pc.Name -ne $Profile.Client -or !$pc.PartOfDomain -or $pc.Domain -ne $Profile.Domain -or
        $pc.DomainRole -notin 1,3 -or $pc.Name -eq $Profile.Head) { throw 'Unexpected client machine or domain.' }
    $services = @(Get-CimInstance Win32_Service -ErrorAction Stop)
    if (!$services.Count -or @($services | Where-Object {
        $_.Name -like 'Hpc*' -or $_.Name -eq 'MSSQLSERVER' -or $_.Name -like 'MSSQL$*'
    }).Count) { throw 'Unexpected HPC server or SQL service on the client.' }
    foreach ($scope in 'Machine','User','Process') {
        foreach ($name in 'CCP_CONFIG_CertificateValidationType','CCP_CONFIG_SSLThumbprint',
            'CCP_CONFIG_TrustedClusterCertThumbprints','CCP_CONFIG_ClusterConnectionString','CCP_USERNAME','CCP_PASSWORD') {
            if ($null -ne [Environment]::GetEnvironmentVariable($name,$scope)) {
                throw "Unexpected client override $name."
            }
        }
        foreach ($name in 'CCP_CONNECTIONSTRING','CCP_SCHEDULER') {
            $value = [Environment]::GetEnvironmentVariable($name,$scope)
            if ($value -and $value -ne $Profile.Head) { throw 'Unexpected scheduler override.' }
        }
    }
}

# Leave trust distribution to the PKI. Never add, remove or explicitly trust a leaf.
function Assert-HpcClientKeyIsolation($Profile) {
    $heads = @($Profile.Head,"$($Profile.Head).$($Profile.Domain)")
    foreach ($scope in 'LocalMachine','CurrentUser') {
        foreach ($store in 'My','Root','TrustedPeople') {
            $path = "Cert:\$scope\$store"
            if ($store -eq 'TrustedPeople' -and !(Test-Path -LiteralPath $path -ErrorAction Stop)) { continue }
            foreach ($cert in Get-ChildItem -LiteralPath $path -ErrorAction Stop) {
                if ($cert.HasPrivateKey -or $store -ne 'My') {
                    # Check all DNS SANs. An external certificate may have a different subject.
                    # https://learn.microsoft.com/powershell/module/microsoft.powershell.security/about/about_certificate_provider?view=powershell-5.1
                    $names = @($cert.GetNameInfo('SimpleName',$false))
                    foreach ($dns in $cert.DnsNameList) { $names += $dns.Unicode.TrimEnd('.') }
                    if (@($names | Where-Object { $_ -in $heads }).Count) {
                        throw 'Unexpected private or directly trusted HPC certificate.'
                    }
                }
                if ($cert.HasPrivateKey) {
                    $sha = [Security.Cryptography.SHA256]::Create()
                    try { $pin = [BitConverter]::ToString($sha.ComputeHash($cert.RawData)).Replace('-','') }
                    finally { $sha.Dispose() }
                    if ($pin -in $Profile.RootSha256) { throw 'Private CA key on client.' }
                }
            }
        }
    }
}

function Open-HpcClientRegistry($View) {
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine',$View)
    try { $base.OpenSubKey('SOFTWARE\Microsoft\HPC',$false) } finally { $base.Dispose() }
}

# The client MSI can leave InstalledRole absent. Reject mixed roles and missing
# CheckCACN settings. Never "fix" detection by writing to the registry.
function Assert-HpcClientRegistry([switch]$Fresh) {
    foreach ($view in 'Registry64','Registry32') {
        $key = Open-HpcClientRegistry $view
        try {
            if ($Fresh) {
                if ($key) { throw 'Existing HPC installation. Reinstallation blocked.' }
                continue
            }
            if (!$key -or $key.GetValue('CertificateValidationType') -ne 2 -or
                $key.GetValueKind('CertificateValidationType') -ne 'DWord') {
                throw "Missing strict CA and name validation in $view."
            }
            foreach ($role in $key.GetValue('InstalledRole')) {
                if ($role -notin 'Client','ClientUtils','CL','CU') { throw 'Unexpected HPC server role.' }
            }
            foreach ($field in 'SSLThumbprint','TrustedClusterCertThumbprints','ClusterConnectionString') {
                if ($key.GetValue($field)) { throw 'Unexpected HPC server binding on client.' }
            }
        } finally { if ($key) { $key.Dispose() } }
    }
}

function Get-HpcClientBin {
    $root = [Environment]::GetFolderPath('ProgramFiles')
    $paths = @((Join-Path $root 'Microsoft HPC Pack 2019'),(Join-Path $root 'Microsoft (R) HPC Pack 2019'))
    $dir = [Environment]::GetEnvironmentVariable('CCP_HOME','Machine')
    if (!$dir -or $dir.TrimEnd('\') -notin $paths) { throw 'Unknown client installation path.' }
    $dir = $dir.TrimEnd('\')
    foreach ($scope in 'User','Process') {
        $override = [Environment]::GetEnvironmentVariable('CCP_HOME',$scope)
        if ($override -and $override.TrimEnd('\') -ne $dir) { throw 'Client path override.' }
    }
    $bin = Join-Path $dir 'Bin'
    foreach ($path in $dir,$bin) {
        $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
        if (!$item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Invalid client installation directory.'
        }
    }
    return $bin
}

# The three build markers alone do not identify a complete installation.
# https://github.com/slawak/hpc-azure/blob/fdf0097f2dd1716642852295bc6e8ed489f76986/src/guest/Main.ps1
function Get-HpcClientFileHashes {
    @{
        'HpcClientVersion.dll'                = 'e3d88a43fad21fa5f293bf077ebb1a5230efdc8bc9b8f0c319b6a82a6d981809'
        'HpcCommon.dll'                       = '500f3d9e1f7222a7c4446c36d582ad27ec408a621c083516714949700f42d157'
        'Microsoft.Hpc.Scheduler.Session.dll' = '069421af41b2c769a2ecb45553afa79c63afca29af621e48d90bedbc71f04825'
        'job.exe'                             = '1dcb568173e0c043bbfb7d43727629957e1b17b1a62b2f4559ecedce22ed36a8'
        'ccppsh.dll'                          = '89bc954dae67031c5ec4f5edddb6ef262d12090e34660e160debf28e584873db'
        'Microsoft.Hpc.Scheduler.dll'         = '40070f4f969978d963a9955576c779f1ceffe6b9d9205d1f316879a8aecbd850'
        'HpcJobManager.exe'                   = '397a458147c36c9ced78e87702bc21f1c69bbc270066499f6781e7adec0c4378'
    }
}

# Read-only detection. Recheck under the actual submitting user, not just SYSTEM.
function Assert-HpcClientInstalled {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Profile)
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    Assert-HpcClientMachine $Profile
    Assert-HpcClientKeyIsolation $Profile
    Assert-HpcClientRegistry
    $bin = Get-HpcClientBin
    $pins = Get-HpcClientFileHashes
    foreach ($name in $pins.Keys) {
        $path = Join-Path $bin $name
        $file = Get-Item -LiteralPath $path -Force
        $v = $file.VersionInfo
        $version = '{0}.{1}.{2}.{3}' -f $v.FileMajorPart,$v.FileMinorPart,$v.FileBuildPart,$v.FilePrivatePart
        if (($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $version -cne '6.3.8364.0' -or
            (Get-HpcDigest $path) -ne $pins[$name]) { throw "Unexpected client binary $name." }
        $signature = Get-AuthenticodeSignature -LiteralPath $path
        if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(^|, )CN=Microsoft Corporation(,|$)') {
            throw "Invalid Microsoft signature for $name."
        }
    }
    $module = Join-Path $bin 'ccppsh.dll'
    Import-Module -Name $module -Global
    foreach ($name in 'New-HpcJob','Add-HpcTask','Submit-HpcJob','Get-HpcJob','Get-HpcTask') {
        $command = Get-Command -Name $name
        if ($command.CommandType -ne 'Cmdlet' -or $command.ImplementingType.Assembly.Location -ne $module) {
            throw "Unexpected implementation of $name."
        }
    }
}

# No installer side effects. A positive code here still requires boot and live
# client checks in the caller, including at Verify after a native MCM reboot.
function Read-HpcClientInstall {
    param($Profile,[string]$StateRoot,[ValidatePattern('\A[0-9a-f]{64}\z')][string]$Revision)
    Set-StrictMode -Version Latest
    $prior = Read-HpcJson (Join-Path $StateRoot 'client-install.json')
    if ($prior -isnot [pscustomobject] -or @($prior.PSObject.Properties).Count -ne 6 -or
        $prior.Cluster -isnot [string] -or $prior.Cluster -cne $Profile.Name -or
        $prior.Node -isnot [string] -or $prior.Node -cne $Profile.Client -or
        $prior.Revision -isnot [string] -or $prior.Revision -cne $Revision -or
        $prior.Build -isnot [string] -or $prior.Build -cne '6.3.8364.0' -or
        ($prior.Code -isnot [int] -and $prior.Code -isnot [long]) -or $prior.Code -notin 0,3010 -or
        ($prior.Boot -isnot [int] -and $prior.Boot -isnot [long]) -or
        $prior.Boot -le 0 -or $prior.Boot -gt (Get-HpcClientBoot)) {
        throw 'Missing, foreign or incomplete client setup receipt.'
    }
    [pscustomobject]@{Code=[int]$prior.Code; Reused=$true; Boot=[long]$prior.Boot}
}

function Assert-HpcClientInstallerContext {
    if ($PSVersionTable.PSEdition -ne 'Desktop' -or ![Security.Principal.WindowsIdentity]::GetCurrent().IsSystem) {
        throw 'Install client utilities only under Windows PowerShell SYSTEM.'
    }
}

# Exact command observed in the client-only trial. No automatic repair,
# credentials, binding changes or reboots. Configuration Manager owns reboot.
function Invoke-HpcClientInstall {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Profile,
        [Parameter(Mandatory)][string]$MediaPath,
        [Parameter(Mandatory)][string]$StateRoot,
        [Parameter(Mandatory)][ValidatePattern('\A[0-9a-f]{64}\z')][string]$Revision
    )
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    Assert-HpcClientInstallerContext
    Assert-HpcClientMachine $Profile
    Assert-HpcClientKeyIsolation $Profile
    if (![IO.Path]::IsPathRooted($StateRoot) -or $StateRoot.StartsWith('\\')) {
        throw 'Expected a local client state path.'
    }
    Initialize-HpcPrivateDirectory $StateRoot
    $path = Join-Path $StateRoot 'client-install.json'
    if (Test-Path -LiteralPath $path) {
        $prior = Read-HpcClientInstall $Profile $StateRoot $Revision
        if ($prior.Code -eq 0 -or (Get-HpcClientBoot) -gt $prior.Boot) { Assert-HpcClientInstalled $Profile }
        return $prior
    }
    Assert-HpcClientRegistry -Fresh
    if ([Environment]::GetEnvironmentVariable('CCP_HOME','Machine')) { throw 'Existing HPC home.' }
    $work = Join-Path $StateRoot ([guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $work
    try {
        $setup = Expand-HpcFullMedia $MediaPath $work
        $record = [ordered]@{
            Cluster=$Profile.Name; Node=$Profile.Client; Revision=$Revision
            Build='6.3.8364.0'; Boot=Get-HpcClientBoot; Code=-1
        }
        Write-HpcOnce $path $record
        $process = Start-Process -FilePath $setup -WorkingDirectory (Split-Path -Parent $setup) `
            -ArgumentList '-Unattend -Client -CertificateValidation:CheckCACN' -PassThru -Wait
        if ($process.ExitCode -isnot [int] -or $process.ExitCode -notin 0,3010) {
            throw 'Client setup failed. Inspect the installer logs and reconcile before continuing.'
        }
        if ($record.Boot -ne (Get-HpcClientBoot)) { throw 'Unexpected restart during client setup.' }
        $record.Code = [int]$process.ExitCode
        if ($record.Code -eq 0) { Assert-HpcClientInstalled $Profile }
        $complete = Join-Path $work 'complete.json'
        Write-HpcOnce $complete $record
        [IO.File]::Replace($complete,$path,(Join-Path $work 'claim.json'))
        [pscustomobject]@{Code=$record.Code; Reused=$false; Boot=$record.Boot}
    } finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Stop }
}
