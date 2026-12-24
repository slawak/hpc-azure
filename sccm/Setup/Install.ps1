# Windows PowerShell 5.1 x64. Load Common.ps1 and Operations/Health.ps1 first.
# Fresh Windows Server installations only. No download, no SQL provisioning and no reboot here.
# https://www.microsoft.com/en-us/download/details.aspx?id=108895
function Get-HpcInstallArguments {
    param($Cluster,$Generation)
    $thumb = [string]$Generation.Thumbprint
    if ($thumb -notmatch '\A[a-f0-9]{40}\z') { throw 'Invalid HPC thumbprint.' }
    $arguments = @('-Unattend','-Quiet')
    if ((Get-HpcLocalRole $Cluster) -eq 'HN') {
        $arguments += '-HeadNode'
        $plan = @(Get-HpcCatalogPlan)
        if (($plan.Flag -join ',') -cne 'Mgmt,Schd,Rpt,Diag,Mon,HAStorage,HAWitness') { throw 'Unexpected SQL parameters.' }
        foreach ($db in $plan) {
            $arguments += '-{0}DbConStr:"{1}"' -f $db.Flag,(Get-HpcCatalogConnection $Cluster $db.Name)
        }
    } else {
        $arguments += '-ComputeNode:"{0}"' -f $Cluster.Head
    }
    $arguments += "-SSLThumbprint:$thumb"
    $arguments
}

function Expand-HpcFullMedia {
    param([string]$MediaPath,[string]$Workspace)
    # Copy to the protected local directory before verifying. Only this copy may be extracted.
    # https://github.com/slawak/hpc-azure/blob/4a2803e5d56b68637cb98c2aa9d1be0e1fcc36d8/research/medium.md
    $source = Get-Item -LiteralPath $MediaPath -Force -ErrorAction Stop
    if ($source.PSIsContainer -or $source.Name -ne 'v8364.zip' -or
        $source.FullName.StartsWith('\\') -or ($source.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        $source.Length -ne 1302621666) { throw 'Expected the local full v8364 ZIP.' }
    $zip = Join-Path $Workspace 'v8364.zip'
    [IO.File]::Copy($source.FullName,$zip)
    if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne
        '30d5949c3994812d93aeff7dd518f5fb421e9baf1a375f0cdd901831b32fe04f') {
        throw 'Full media digest mismatch.'
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $directory = Join-Path $Workspace 'media'
    [IO.Compression.ZipFile]::ExtractToDirectory($zip,$directory)
    $files = @{
        'setup.exe'                 = '92b9fb2714f4ff914957e237178511c01fc7dbb93d4b864f7599efd7db9bcc98'
        'setup/HpcSetupChainer.exe' = '8302c5f9b53e24820c7b2049847f8d2a17ed2d659256d98ed292c5f9820c781b'
        'setup/HpcServer_x64.msi'   = '8241cf0f63d9fee90b55064b6d9d1fb00e65693ab2e70f6b19df174d44c55a1e'
        'setup/HpcCompute_x64.msi'  = 'be17a4d319ac749c7ace57f7e4c57017682afeb6a88fa944b7b759c346419023'
        'setup/HpcClient_x64.msi'   = '2af4c4f61fb79e1caac37eb7aa9ee82e9e7956b1a7439ebec02f4b7567d9ec1c'
    }
    foreach ($name in $files.Keys) {
        $path = Join-Path $directory $name
        if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $files[$name]) {
            throw "Unexpected setup component $name."
        }
        $signature = Get-AuthenticodeSignature -LiteralPath $path
        if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(^|, )CN=Microsoft Corporation(,|$)') {
            throw "Invalid Microsoft signature for $name."
        }
    }
    Join-Path $directory 'setup.exe'
}

function Assert-HpcFreshHost {
    $key = 'HKLM:\SOFTWARE\Microsoft\HPC'
    if (Test-Path -LiteralPath $key -ErrorAction Stop) {
        $current = Get-ItemProperty -LiteralPath $key -ErrorAction Stop
        if ($current.PSObject.Properties['InstalledRole'] -or $current.PSObject.Properties['SSLThumbprint']) {
            throw 'Unexpected HPC installation. Review the existing state.'
        }
    }
    if (Get-Service -ErrorAction Stop | Where-Object { $_.Name -in 'HpcScheduler','HpcManagement','HpcNodeManager','MSSQL$COMPUTECLUSTER' }) {
        throw 'Unexpected HPC or local compute database service.'
    }
}

function Assert-HpcSetupLeaf {
    param($Generation)
    $leaf = Get-Item -LiteralPath "Cert:\LocalMachine\My\$($Generation.Thumbprint)" -ErrorAction Stop
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $pin = [BitConverter]::ToString($sha.ComputeHash($leaf.RawData)).Replace('-','')
        if (!$leaf.HasPrivateKey -or $pin -ne $Generation.LeafSha256 -or $leaf.Thumbprint -ne $Generation.Thumbprint) {
            throw 'Missing or mismatched staged HPC key.'
        }
    } finally { $sha.Dispose(); $leaf.Dispose() }
}

function Invoke-HpcSetup {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Cluster,
        [Parameter(Mandatory)]$Generation,
        [Parameter(Mandatory)][string]$MediaPath,
        [Parameter(Mandatory)][string]$StateRoot
    )
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    if (Test-HpcRunAsSystem $Cluster) { throw 'Setup requires the elevated domain setup account.' }
    $role = Get-HpcLocalRole $Cluster
    Assert-HpcServerContext $Cluster
    $arguments = @(Get-HpcInstallArguments $Cluster $Generation)
    Assert-HpcSetupLeaf $Generation
    $root = Get-Item -LiteralPath $StateRoot -Force
    if (!$root.PSIsContainer -or $root.FullName.StartsWith('\\') -or ($root.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Expected a protected local state directory.'
    }
    $path = Join-Path $root.FullName 'installation.json'
    $boot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().Ticks.ToString()
    $record = [ordered]@{
        Cluster=$Cluster.Name; Node=$env:COMPUTERNAME; Role=$role
        Generation=$Generation.Id; Thumbprint=$Generation.Thumbprint; LeafSha256=$Generation.LeafSha256
        Build='6.3.8364.0'; Boot=$boot; Code=-1
    }
    if (Test-Path -LiteralPath $path) {
        $prior = Read-HpcJson $path
        # Test the JSON types before PowerShell can coerce false or "" to exit code 0.
        if (($prior.Code -isnot [int] -and $prior.Code -isnot [long]) -or $prior.Boot -isnot [string]) {
            throw 'Invalid installation receipt. Review before proceeding.'
        }
        foreach ($key in 'Cluster','Node','Role','Generation','Thumbprint','LeafSha256','Build') {
            if ($prior.$key -isnot [string] -or $prior.$key -ne $record[$key]) {
                throw 'Different installation receipt. Reinstallation blocked.'
            }
        }
        if ($prior.Code -notin 0,3010 -or $prior.Boot -notmatch '\A[1-9][0-9]+\z' -or [long]$boot -le [long]$prior.Boot) {
            throw 'Previous setup or reboot incomplete. Review before proceeding.'
        }
        # The marker alone never proves success. Check the actual role, build and binding.
        $health = Invoke-HpcHealth -Cluster $Cluster -VerifySql:($role -eq 'HN')
        if ($health.Thumbprint -ne $Generation.Thumbprint) { throw 'Active certificate drift.' }
        return [pscustomobject]@{Code=0; Reused=$true}
    }

    Assert-HpcFreshHost
    $work = Join-Path $root.FullName ([guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $work
    try {
        $setup = Expand-HpcFullMedia $MediaPath $work
        if ($role -eq 'HN') { Confirm-HpcCatalogs $Cluster -Empty }
        else { Assert-HpcComputeIsolation $Cluster }
        # Claim this host atomically, before launching the installer. On failure
        # Code=-1 keeps the gate closed even if SQL schemas were partially loaded.
        Write-HpcOnce $path $record
        $process = Start-Process -FilePath $setup -WorkingDirectory (Split-Path -Parent $setup) `
            -ArgumentList ($arguments -join ' ') -PassThru -Wait
        if ($null -eq $process.ExitCode -or $process.ExitCode -notin 0,3010) {
            throw "HPC setup failed ($($process.ExitCode)). Review installer logs and all database schemas."
        }
        Confirm-HpcValidationLevel -Initialize
        $record.Code = [int]$process.ExitCode
        $record | ConvertTo-Json -Compress | Set-Content -LiteralPath $path -Encoding UTF8
        [pscustomobject]@{Code=$record.Code; Reused=$false}
    } finally { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Stop }
}
