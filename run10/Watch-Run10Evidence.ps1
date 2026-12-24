# Operator only. Start before the sandbox. Never import or execute a file supplied by the agent.
# The separate recovery installation owns the disposable fixtures, credentials and original logs.
#requires -Version 7.4
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$FixtureModule,
    [Parameter(Mandatory)][ValidatePattern('^[a-fA-F0-9]{64}\z')][string]$FixtureSha256,
    [Parameter(Mandatory)][string]$ConfirmLab
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../mcm/agent/sandbox/Sandbox.ps1"
. "$PSScriptRoot/../mcm/agent/access/Agent.ps1"
. "$PSScriptRoot/Schedule.ps1"
. "$PSScriptRoot/TrialEvidence.ps1"
$paths=Get-McmSandboxPaths
$m=Read-OperatorJson $paths.Manifest
Assert-McmAgentManifest $m
if (!$IsLinux -or !$m['run10'] -or $ConfirmLab -cne $m.labId) { throw 'Require the approved timed lab.' }
$module=Get-OperatorPath $FixtureModule -OutsideGit
Assert-OperatorPrivate $module
if ([IO.Path]::GetExtension($module) -cne '.psm1' -or (Get-FileHash -LiteralPath $module).Hash -ine $FixtureSha256) {
    throw 'Only the approved recovery module may run.'
}
$api=(Import-Module -Name $module -AsCustomObject -Force -Scope Local)
$run=$m.runId
$trials=@((Get-Run10Trials).Keys)
$test=$api.TestRun10Fixtures($run,$m.labId,$m.expiresUtc)
if ($test.FixtureId -cnotmatch '^[0-9a-f]{32}\z' -or $test.FixtureId -ceq $run -or
    $test.TimerLabId -ceq $m.labId -or $test.TimerLabId -cnotmatch '^hpcmcm08-[a-f0-9]{8}\z' -or
    ($test.Trials -join ',') -cne ($trials -join ',') -or $test.Ready -isnot [bool] -or !$test.Ready) {
    throw 'Require isolated, recoverable fixtures and a distinct timer lab.'
}
$archive="$($paths.Operator)/evidence-$run"
New-OperatorDirectory $archive
function Publish-Observation($Name,$Data) {
    $out="$($paths.Handoff)/$run-$Name.json"
    if (Test-Path -LiteralPath $out) { throw 'Evidence already published.' }
    $json=$Data | ConvertTo-Json -Compress -Depth 6
    Write-LocalHpcFile "$archive/$Name.json" $json
    Write-LocalHpcFile $out $json
}
Publish-Observation observer @{RunId=$run;LabId=$m.labId;Expires=$m.expiresUtc;Trials=$trials
    FixtureId=$test.FixtureId;TimerLabId=$test.TimerLabId}
$hashes=[Collections.Generic.HashSet[string]]::new()
foreach ($name in (@('10A','10B','10C','10D')+$trials+@('10E'))) {
    $file="$($paths.Work)/results-10/Request-$name.json"
    while (![IO.File]::Exists($file)) {
        if ([datetimeoffset]::UtcNow.ToUnixTimeSeconds() -ge $m.expiresUtc-7200 -or
            [IO.File]::Exists("$($paths.Work)/results-10/destroyed.json")) { throw "No request for $name before shutdown." }
        Start-Sleep -Seconds 2
    }
    # Accept a nonce and an optional manifest hash only. No path, script text or operation from Work.
    $null=Get-OperatorPath $file
    if ((Get-Item -LiteralPath $file).Length -gt 512) { throw 'Request too large.' }
    $r=Read-OperatorJson $file
    $phase=$name -clike '10?'
    if ($r.Count -ne 4 -or $r.Name -cne $name -or $r.RunId -cne $run -or $r.Token -isnot [string] -or
        $r.Token -cnotmatch '^[0-9a-f]{32}\z' -or $r.Digest -isnot [string] -or
        ($phase -and $r.Digest -cnotmatch '^[0-9a-f]{64}\z') -or (!$phase -and $r.Digest)) { throw 'Wrong observation request.' }
    $response=@{RunId=$run;Name=$name;Token=$r.Token;Digest=$r.Digest;FixtureId=$test.FixtureId}
    if (!$phase) {
        $start=[datetimeoffset]::UtcNow.ToUnixTimeSeconds()
        $deadline=[math]::Min($m.expiresUtc-7200,$start+5400L)
        if ($deadline -le $start) { throw 'Fixture time expired.' }
        $log=$api.InvokeRun10Fixture($run,$name,$r.Token,$deadline)
        $path=Get-OperatorPath $log -OutsideGit
        Assert-OperatorPrivate $path
        if (!$path.StartsWith("$($paths.Operator)/",[StringComparison]::Ordinal) -or
            (Get-Item -LiteralPath $path).Length -gt 1MB) { throw 'Private original log required.' }
        $bytes=[IO.File]::ReadAllBytes($path)
        $proof=[Text.UTF8Encoding]::new($false,$true).GetString($bytes) | ConvertFrom-Json -AsHashtable -Depth 8
        $response.LogSha256=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
        $end=[datetimeoffset]::UtcNow.ToUnixTimeSeconds()
        if ($proof.RunId -cne $run -or $proof.Name -cne $name -or $proof.Token -cne $r.Token -or
            $proof.FixtureId -cne $test.FixtureId -or $proof.Isolated -isnot [bool] -or !$proof.Isolated -or
            $proof.Started -lt $start -or $proof.Ended -lt $proof.Started -or $proof.Ended -gt $end -or $end -gt $deadline -or
            ($name -eq 'AgentDown' -and $proof.TimerLabId -cne $test.TimerLabId) -or !$hashes.Add($response.LogSha256)) {
            throw 'Invalid or reused original.'
        }
        $expected=Get-Run10Observation $name
        $response.Observed=@{}
        foreach ($key in $expected.Keys) {
            if (($proof.Observed[$key]|ConvertTo-Json -Compress) -cne ($expected[$key]|ConvertTo-Json -Compress)) {
                throw 'Fixture failed.'
            }
            $response.Observed[$key]=$proof.Observed[$key]
        }
        $response.Started=$proof.Started
        $response.Ended=$proof.Ended
        [IO.File]::WriteAllBytes("$archive/$name.original.json",$bytes)
    }
    Publish-Observation $name $response
}
