#requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root = Split-Path -Parent $PSScriptRoot
. "$root/Common.ps1"
function Reject([scriptblock]$Action) {
    try { $null = & $Action } catch { return }
    throw "Invalid profile was accepted: $Action"
}
$temp=[IO.Directory]::CreateTempSubdirectory('hpc-release-')
try {
    foreach ($profileName in 'Cluster','Cluster-8') {
        $path = Join-Path $root "examples/$profileName.json"
        $status = & "$root/Build.ps1" -ClusterPath $path -CheckOnly
        if (($status.Packages -join '/') -ne 'Operations/Setup/Management' -or $status.MediaChecked) {
            throw 'Unexpected release package list.'
        }
        foreach ($mutation in @(
            { $c | Add-Member NoteProperty Password 'forbidden' },
            { $c.Recipients | Add-Member NoteProperty Unknown ('f'*64) },
            { $c.Head=$c.Computes[0] },
            { $c.Computes=@($c.Computes[0]) },
            { $c.Addresses.HN01=$c.SqlAddress },
            { $c.SetupUser=$c.JobUser },
            { $c.Recipients.HN01=$c.OrderSignerSha256 },
            { $c.SqlPort=70000 },
            { $c.SqlPort='1433' },
            { $c.MinDays=0 },
            { $c.Exchange='D:\Orders' },
            { $c.Name=@('HPC8364') },
            { $c.RootSha256=@('secret') }
        )) {
            $c=Read-HpcJson $path
            & $mutation
            $fixture=Join-Path $temp.FullName ([guid]::NewGuid().ToString('N')+'.json')
            Write-HpcOnce $fixture $c
            Reject { & "$root/Build.ps1" -ClusterPath $fixture -CheckOnly }
            Reject { Write-HpcOnce $fixture $c }
        }
        Reject { & "$root/Build.ps1" -ClusterPath $path -MediaPath $fixture -CheckOnly }
        Reject { & "$root/Build.ps1" -ClusterPath $path }
    }
    'PASS public release inputs for both profiles, invalid configuration, media, missing signer and overwrite protection.'
} finally { $temp.Delete($true) }
