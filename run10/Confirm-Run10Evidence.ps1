#requires -Version 7.4
# Operator verification after cleanup. The expected digests are outside the agent's writable tree.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Results,
    [Parameter(Mandatory)][string]$Archive,
    [Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{32}\z')][string]$RunId,
    [ValidateSet('10A','10B','10C','10D','10E')][string]$Through='10E'
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../agent/access/Operator.Common.ps1"
. "$PSScriptRoot/Schedule.ps1"
. "$PSScriptRoot/TrialEvidence.ps1"
. "$PSScriptRoot/Checkpoint.ps1"
$root=Get-OperatorPath $Results -OutsideGit
$trusted=Get-OperatorPath $Archive -OutsideGit
Assert-OperatorPrivate $trusted
if ($trusted.StartsWith("$root/",[StringComparison]::Ordinal) -or $root -ceq $trusted) { throw 'Independent evidence archive required.' }
$observer=Read-OperatorJson "$trusted/observer.json"
if ($observer.RunId -cne $RunId) { throw 'Wrong observer run.' }
$logs=[Collections.Generic.HashSet[string]]::new()
foreach ($phase in '10A','10B','10C','10D','10E') {
    $record=Read-OperatorJson "$trusted/$phase.json"
    if ($record.Name -cne $phase -or $record.RunId -cne $RunId -or $record.FixtureId -cne $observer.FixtureId) {
        throw 'Foreign observer record.'
    }
    $summary=Assert-Run10Snapshot $root $phase $RunId $record.Digest
    if ($phase -eq '10D') {
        $base="$root/$phase"
        $options=@{ClusterPath="$base/Cluster.json";ReleasePath="$base/Release.json";JournalRoot="$base/State"
            PlanPaths=[string[]]@($summary.Plans|ForEach-Object { "$base/Plans/$($_.Id).json" })
            PlanSha256=[string[]]@($summary.Plans|ForEach-Object { $_.Hash });Extended=$true}
        $check=& "$PSScriptRoot/../sccm/tests/Confirm-Run10.ps1" @options
        $c=@{Jobs=[Collections.Generic.HashSet[int]]::new([int[]]$summary.Jobs);Leaves=@{};Manifest=@{runId=$RunId}}
        foreach ($rule in Get-Run10Schedule) {
            if ($rule.Source) { $c.Leaves[$rule.Target]=$summary.Plans[$rule.Number-1].Leaf }
        }
        Assert-Run10JobSet $c $check $base
    }
    if ($phase -eq '10E') {
        foreach ($name in (Get-Run10Trials).Keys) {
            $log=Get-OperatorPath "$trusted/$name.original.json"
            $hash=(Get-FileHash -LiteralPath $log).Hash.ToLowerInvariant()
            $event=Read-OperatorJson $log
            $proof=Read-OperatorJson "$root/10E/Proof-$name.json"
            $trial=Read-OperatorJson "$root/10E/Trial-$name.json"
            $observed=Read-OperatorJson "$trusted/$name.json"
            if (!$logs.Add($hash) -or $hash -cne $trial.log -or $hash -cne $proof.LogSha256 -or $hash -cne $observed.LogSha256 -or
                $event.RunId -cne $RunId -or $event.Name -cne $name -or $event.Token -cne $observed.Token -or
                $event.FixtureId -cne $observer.FixtureId -or $trial.outcome -cne (Get-Run10Trials)[$name] -or
                (Get-FileHash -LiteralPath "$root/10E/Proof-$name.json").Hash -ine $trial.hash) { throw "Unbound log for $name." }
            $expected=Get-Run10Observation $name
            foreach ($key in $expected.Keys) {
                foreach ($entry in $proof,$observed,$event) {
                    if (($entry.Observed[$key]|ConvertTo-Json -Compress) -cne ($expected[$key]|ConvertTo-Json -Compress)) {
                        throw 'Incorrect trial observation.'
                    }
                }
            }
        }
    }
    [pscustomobject]@{RunId=$RunId;Phase=$phase;Digest=$record.Digest;Plans=$summary.Plans.Count;OriginalLogs=$logs.Count}
    if ($phase -ceq $Through) { break }
}
