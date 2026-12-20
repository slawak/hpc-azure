#requires -Version 7.4
param([string]$MediaPath)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/Fixtures.ps1"
. "$PSScriptRoot/../common/Content.ps1"
. "$PSScriptRoot/../common/Plan.ps1"
. "$PSScriptRoot/../guest/Runtime.ps1"
. "$PSScriptRoot/../orchestration/Checks.ps1"

$tf = New-TestInventory
$run = [guid]::NewGuid().ToString('N')
$lab = $tf.lab.value
Assert-McmInventory $lab
$binding = Get-McmDomainBinding $lab $run
if ($binding.Split(',').Count -ne 10) { throw 'Incorrect inventory binding.' }
$old = $lab.vm_ids.CM01
$lab.vm_ids.CM01 = [guid]::NewGuid().ToString()
if ((Get-McmDomainBinding $lab $run) -ceq $binding) { throw 'Machine replacement invisible.' }
$lab.vm_ids.CM01 = $lab.vm_ids.SQL01
Assert-Blocked { Assert-McmInventory $lab } 'Unexpected'
$lab.vm_ids.CM01 = $old
$lab.vm_sizes.HN01='Standard_D4s_v5'
Assert-Blocked { Assert-McmInventory $lab } 'Unexpected HN01'
$lab.vm_sizes.HN01='Standard_D4as_v7'
$steps = @(New-McmSteps)
if ($steps.Count -ne 39 -or ($steps.Nodes).Count -ne 64 -or
    ($steps.Where({$_.PauseAfter}).Id -join ',') -cne '01-preflight,02-probe,04-stage,05-sql' -or
    ($steps.Where({$_.Reboot}).Nodes -join ',') -cne 'HN01,CN01,CN02,CN01,CN02,HN01') {
    throw 'Review changes to the deployment sequence.'
}
$ids=@{HN01=1;CN01=2;CN02=3;SQL01=4}
$dummy=[pscustomobject]@{
    Schema=1; RunId=$run; LabId=$lab.lab_id; SiteCode='H08'; Steps=$steps
    Revision='a'*64; Target=[pscustomobject]@{domain_fqdn='hpc.test'}; Signed=$true
}
Assert-Run08Plan $dummy $ids $dummy.Revision '39-machine-sql'
foreach ($step in $steps) {
    foreach ($node in $step.Nodes) {
        $context=Get-McmContext $dummy $step.Id Execute $node test
        if ($context.node -cne $node -or $context.action -cne $step.Action) { throw 'Context mismatch.' }
        if (!$step.Reboot) { Assert-Blocked { Get-McmContext $dummy $step.Id Verify $node test } 'does not match' }
    }
    Assert-Blocked { Get-McmContext $dummy $step.Id Execute DC01 test } 'does not match'
}
Assert-Blocked { Get-McmContext $dummy 05-sql Execute HN01 test } 'does not match'
$dummy.Steps[4].Nodes=@('HN01')
Assert-Blocked { Assert-Run08Plan $dummy $ids $dummy.Revision '39-machine-sql' } 'trusted site sequence'
Write-Host 'PASS 24-vCPU inventory, VM replacement, 39 barriers, 64 device assignments and negative role gates'

$dir = [IO.Directory]::CreateTempSubdirectory('hpc08-build-').FullName
try {
    $tf | ConvertTo-Json -Depth 7 | Set-Content -LiteralPath "$dir/inventory.json"
    $build = @{
        InventoryPath="$dir/inventory.json"; RunId=$run; OutputDirectory=$dir
        AllowUnsignedLabScripts=$true; MediaPath="$dir/inventory.json"
    }
    $builder = "$PSScriptRoot/../New-McmPackage.ps1"
    Assert-Blocked { & $builder @build } 'license'
    Assert-Blocked { & $builder @build -AcceptHpcLicense } 'digest'
    if (!$MediaPath) { Write-Host 'SKIP physical package build. Supply the official v8364 ZIP with -MediaPath.'; return }
    $build.MediaPath=$MediaPath
    $proof = & $builder @build -AcceptHpcLicense
    $path = $proof.SourcePath
    foreach ($script in Get-ChildItem -LiteralPath $path -File -Recurse -Filter '*.ps1') {
        $bytes = [IO.File]::ReadAllBytes($script.FullName)
        if ($bytes[0] -ne 0xff -or $bytes[1] -ne 0xfe) { throw 'Expected a UTF-16LE script with BOM.' }
        $null = [scriptblock]::Create([IO.File]::ReadAllText($script.FullName))
    }
    if ($proof.LastStep -ne '39-machine-sql' -or $proof.Pauses.Count -ne 4) { throw 'Incorrect package.' }
    $opts = @{SourcePath=$path;ExpectedRevision=$proof.Revision}
    $s = Get-Content -LiteralPath "$path/Plan.json" -Raw
    if ($s -match 'password|subscription_id|credentials|tokens') { throw 'Unexpected inventory disclosure.' }
    $preview = @( & "$PSScriptRoot/../orchestration/Invoke-McmRollout.ps1" @opts -ResourceId $ids -AllowUnsignedLabScripts -ThroughStepId 39-machine-sql )
    if ($preview.Count -ne 39) { throw 'Published content cannot be read in preview mode.' }
    [IO.File]::WriteAllText("$path/Plan.json",$s.Replace('05-sql','05-bad'))
    Assert-Blocked { Test-McmContent @opts } 'Plan does not belong'
    [IO.File]::WriteAllText("$path/Plan.json",$s)
    [IO.File]::WriteAllText("$path/extra.txt",'not-allowed')
    Assert-Blocked { Test-McmContent @opts } 'allowlist'
    Remove-Item -LiteralPath "$path/extra.txt"
    Add-Content -LiteralPath "$path/Invoke-Step.ps1" -Value '# change'
    Assert-Blocked { Test-McmContent @opts } 'Corrupt content'
    Write-Host 'PASS real full-media MCM build, preview, fixed revision, tampered script/plan and extra-file rejection'
} finally { Remove-Item -Force -Recurse -LiteralPath $dir }
