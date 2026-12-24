#requires -Version 7.4
# Actual handoff files and a separate operator process. Only the fixture hardware,
# readonly WSL mount and Azure calls are simulated.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if (!$IsLinux) { 'SKIP WSL observer test outside Linux.';return }
. "$PSScriptRoot/../mcm/tests/Fixtures.ps1"
. "$PSScriptRoot/../mcm/agent/sandbox/Sandbox.ps1"
. "$PSScriptRoot/../mcm/agent/access/Agent.ps1"
. "$PSScriptRoot/../mcm/agent/Workflow.ps1"
. "$PSScriptRoot/../run10/Controller.ps1"
. "$PSScriptRoot/Run10PackageFixture.ps1"
function Assert-McmReadOnlyFile($Path) { Assert-OperatorPrivate $Path }
$dir=[IO.Directory]::CreateTempSubdirectory('hpc10-evidence').FullName
$root="$dir/.local/state/hpc-azure-mcm"
$op="$root-operator"
$run=[guid]::NewGuid().ToString('N')
$archive="$op/evidence-$run"
$results="$root/work/results-10"
$now=[datetimeoffset]::UtcNow.ToUnixTimeSeconds()
$m=@{run10=$true;expiresUnix=$now+172800;expiresUtc=$now+171900;mediaUntil=$now+36000
    imageVersion='26100.1234.250101';timerGrant=$null;runId=$run;profile='McmStandard24';authentication='LocalCertificate'
    location='swedencentral';mediaSha256='1'*64;certificateSha256='2'*64}
foreach ($key in 'subscriptionId','tenantId','principalId','clientId','lease','grant') {
    $m[$key]=[guid]::NewGuid().ToString()
}
$m.labId="hpcmcm08-$($m.lease.Substring(0,8))"
$m.resourceGroup=$m.resourceGroupName="rg-$($m.labId)"
$m.accessResourceIds=@(Get-McmAccessIds $m)
Assert-McmAgentManifest $m
$paths=@{Handoff="$root/handoff";Work="$root/work";Source=(Get-Item "$PSScriptRoot/..").FullName}
$p=$null
try {
    foreach ($d in $paths.Handoff,$results,$op,"$root/tools") { New-OperatorDirectory $d }
    Publish-McmSandboxSource "$root/tools/source"
    Write-LocalHpcFile "$root/handoff/agent.json" ($m|ConvertTo-Json)
    $driver="$op/Fixture.psm1"
    $names=@((Get-Run10Trials).Keys)
    $fixture=[guid]::NewGuid().ToString('N')
    Write-LocalHpcFile $driver (@'
. 'REPO/run10/Schedule.ps1'
. 'REPO/run10/TrialEvidence.ps1'
. 'REPO/agent/access/LocalHpc.Common.ps1'
function TestRun10Fixtures($Run,$Lab,$End) {
    @{Ready=$true;FixtureId='FIXTURE';Trials=@((Get-Run10Trials).Keys)}
}
function SaveRun10Baseline { $true }
function SaveRun10Packages { $true }
function RestoreRun10Packages { $true }
function TestRun10Baseline { $true }
function InvokeRun10Fixture($Run,$Name,$Token,$Deadline) {
    $log="$PSScriptRoot/log-$Name.json"
    $time=[datetimeoffset]::UtcNow.ToUnixTimeSeconds()
    $data=@{RunId=$Run;Name=$Name;Token=$Token;FixtureId='FIXTURE';Started=$time
        Ended=$time;Isolated=$true;Observed=Get-Run10Observation $Name}
    Write-LocalHpcFile $log ($data|ConvertTo-Json)
    $log
}
'@.Replace('REPO',$paths.Source.Replace("'","''")).Replace('FIXTURE',$fixture))
    $info=[Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
    $info.UseShellExecute=$false
    $info.Environment['HOME']=$dir
    $info.RedirectStandardError=$false
    foreach ($arg in '-NoProfile','-File',"$($paths.Source)/run10/Watch-Run10Evidence.ps1",'-ConfirmLab',$m.labId,
        '-FixtureModule',$driver,'-FixtureSha256',(Get-FileHash $driver).Hash) { $info.ArgumentList.Add($arg) }
    $p=[Diagnostics.Process]::Start($info)
    for ($i=0;$i -lt 100 -and !(Test-Path "$archive/observer.json");$i++) {
        if ($p.HasExited) { throw 'Observer startup failed.' }
        Start-Sleep -Milliseconds 100
    }
    if (!(Test-Path "$archive/observer.json")) { throw 'No observer.' }
    $ctx=@{Manifest=$m;Paths=$paths;Results=$results;FixtureId=$fixture;Record="$root/work/workflow.json"
        State=@{Site=@{Ids=@{HN01=1;CN01=2;CN02=3;CL01=4;OPS01=5;SQL01=6}};Binding='lab';SqlOpen=$false
            Finished=@('10A');Run10Deadline=$m.expiresUtc};Approval='d'*64;ClusterSha256='3'*64;ReleaseSha256='4'*64
        LabRoot='5'*64;Plans=[Collections.Generic.List[object]]::new();Leaves=@{};Clients='';ClientTasks=0
        Jobs=[Collections.Generic.HashSet[int]]::new()}
    Write-LocalHpcFile "$results/LabPki.json" (@{RunId=$run;RootSha256=$ctx.LabRoot}|ConvertTo-Json)
    Save-Run10Snapshot $ctx 10A
    Save-Run10Cursor $ctx
    $ctx.Manifest.mediaUntil=$now-1
    Restore-Run10Cursor $ctx
    $ctx.Manifest.mediaUntil=$now+36000
    $ctx.State.Site.Ids.CN02=99
    Save-Run10Cursor $ctx
    Assert-Blocked { Restore-Run10Cursor $ctx } 'identity drift'
    $ctx.State.Site.Ids.CN02=3
    $validated=& "$PSScriptRoot/../run10/Confirm-Run10Evidence.ps1" -Results $results -Archive $archive -RunId $run -Through 10A
    if ($validated.Phase -cne '10A') { throw 'Missing phase.' }
    foreach ($phase in '10B','10C','10D') {
        New-OperatorDirectory "$results/$phase"
        Write-LocalHpcFile "$results/$phase/Summary.json" (@{RunId=$run;Phase=$phase}|ConvertTo-Json)
        $proof=@{runId=$run;phase=$phase;files=Get-Run10Files "$results/$phase"}
        Write-LocalHpcFile "$results/Accepted-$phase.json" ($proof|ConvertTo-Json)
        $null=Wait-Run10Observer $ctx $phase (Get-FileHash "$results/Accepted-$phase.json").Hash.ToLowerInvariant()
    }
    foreach ($barrier in 'SavePackages','RestorePackages','CheckBaseline') { $null=Wait-Run10Observer $ctx $barrier }
    foreach ($action in 'Update','Uninstall','Restore','VerifyRestore') {
        Save-Run10Record $ctx "Package-$action" (New-TestRun10PackageReply $run $action)
    }
    $file="$root/handoff/Run10.psm1"
    Copy-Item "$PSScriptRoot/../run10/LabIntegration.ps1" $file
    $api=Import-Module $file -PassThru
    # The copied adapter sources a private test substitute for the bind mount.
    $paths.Source="$dir/source"
    foreach ($sub in 'run10','mcm/agent/sandbox') { New-OperatorDirectory "$dir/source/$sub" }
    Copy-Item "$PSScriptRoot/../run10/Schedule.ps1","$PSScriptRoot/../run10/TrialEvidence.ps1" "$dir/source/run10"
    $base=$PSScriptRoot.Replace("'","''")
    Write-LocalHpcFile "$dir/source/mcm/agent/sandbox/Sandbox.ps1" (@'
. 'REPO/../mcm/agent/sandbox/Sandbox.ps1'
function Assert-McmReadOnlyFile($Path) { Assert-OperatorPrivate $Path }
'@.Replace('REPO',$base))
    foreach ($name in $names) {
        $evidence=& $api.ExportedFunctions['Invoke-Run10Trial'] $ctx $name
        Confirm-Run10Trial $ctx $name $evidence
    }
    Save-Run10Snapshot $ctx 10E
    if (!$p.WaitForExit(5000) -or $p.ExitCode) { throw 'Observer failed.' }
    $digest=(Read-OperatorJson "$archive/10E.json").Digest
    $null=Assert-Run10Snapshot $results 10E $run $digest
    if (@(Get-ChildItem "$results/10E").Count -ne 41) { throw 'Incomplete evidence set.' }
    Remove-Item "$results/10E/Proof-*.json","$results/10E/Trial-*.json"
    Assert-Blocked { Assert-Run10Snapshot $results 10E $run $digest } 'evidence set'
    $null=Assert-Run10Snapshot "$archive/phases" 10E $run $digest
    Write-Host 'PASS independent observer, replay after media expiry, VM drift, 12 logs and 24 missing trial files.'
} finally {
    if ($p) {
        if (!$p.HasExited) { $p.Kill($true);$p.WaitForExit() }
        if ($p.ExitCode) { Write-Warning 'Observer exited early.' }
        $p.Dispose()
    }
    [IO.Directory]::Delete($dir,$true)
}
