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

. "$PSScriptRoot/../Media.ps1"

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
        [Parameter(Mandatory)][string]$StateRoot,
        [switch]$Reinstall
    )
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    if (Test-HpcRunAsSystem $Cluster) { throw 'Setup requires the elevated domain setup account.' }
    $role = Get-HpcLocalRole $Cluster
    Assert-HpcServerContext $Cluster
    $arguments = @(Get-HpcInstallArguments $Cluster $Generation)
    if ($Reinstall) {
        if ($Generation.Source -cne 'ExistingStore' -or $Cluster.Domain -ine 'hpc.test') { throw 'Wrong recovery target.' }
        if ($role -eq 'HN') { $arguments += '-KeepData' }
    }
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
        if ($role -eq 'HN' -and $Reinstall) {
            # No local HPC registry yet. Verify all seven existing schemas as the
            # unprivileged setup identity before allowing the data-preserving path.
            Assert-HpcSqlDns $Cluster
            foreach ($db in Get-HpcCatalogPlan) {
                $sql="SELECT CASE WHEN OBJECT_ID(N'dbo.$($db.Table)',N'U') IS NULL THEN 0 ELSE 1 END;"
                if ((Invoke-HpcSqlProbe $Cluster $db.Name $sql $false) -ne 1) { throw 'Recovery database absent.' }
            }
        }
        elseif ($role -eq 'HN') { Confirm-HpcCatalogs $Cluster -Empty }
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
