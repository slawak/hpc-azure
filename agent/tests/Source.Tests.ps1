#requires -Version 7.4
[CmdletBinding()]
param([string]$LabZip)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot/../access/Operator.Common.ps1"
. "$PSScriptRoot/../access/Lab.Source.ps1"
$repo = (Resolve-Path "$PSScriptRoot/../..").Path
$files = Read-LabSource $repo
if ($files.Count -ne 26) { throw 'Unexpected inventory size.' }
foreach ($path in '.gitignore','Invoke-Lab.ps1','src/Workflow.ps1','src/Azure.ps1','src/guest/Main.ps1',
    'infra/main.tf','infra/versions.tf','infra/outputs.tf','infra/.terraform.lock.hcl') {
    if (!$files[$path]) { throw "Missing $path" }
}
if ($LabZip) {
    $fromArchive = Read-LabSource $LabZip
    foreach ($path in $files.Keys) {
        if ($files[$path] -cne $fromArchive[$path]) { throw "Original source mismatch at $path" }
    }
    Write-Host 'PASS verified original ZIP plus pinned Windows import patch match all 26 runtime files.'
}

# Match the VM operations used by src/Azure.ps1. The instanceView endpoint
# after restart is distinct from the run command's expanded result.
# https://learn.microsoft.com/azure/role-based-access-control/permissions/compute
$expected = @('read','instanceView/read','restart/action','runCommands/read','runCommands/write','runCommands/delete') |
    ForEach-Object { "Microsoft.Compute/virtualMachines/$_" }
$actual = Get-Content -Raw "$PSScriptRoot/../access/Operate.actions.json" | ConvertFrom-Json
if ((Compare-Object -ReferenceObject $expected -DifferenceObject $actual -CaseSensitive) -or
    $files['src/Azure.ps1'] -notmatch '/instanceView\?api-version=') {
    throw 'Reconcile the controller and the Operate permission set.'
}
Write-Host 'PASS integrated runtime inventory and exact six-action Operate role.'
