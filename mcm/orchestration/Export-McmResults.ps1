#requires -Version 5.1
# Offline audit. Only the private CM01 ledger is authoritative, never a client share.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$LedgerPath,
    [Parameter(Mandatory)][string]$SourcePath,
    [Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{64}\z')][string]$ExpectedRevision,
    [Parameter(Mandatory)][string]$OutputDirectory
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../common/Content.ps1"
. "$PSScriptRoot/../common/Plan.ps1"
. "$PSScriptRoot/Checks.ps1"
. "$PSScriptRoot/Rollout.ps1"

function Assert-UniqueJob($Record) {
    $id = $Record.job_id
    if (($id -isnot [int] -and $id -isnot [long]) -or $id -le 0 -or $id -gt [int]::MaxValue -or
        $jobIds.ContainsKey([int]$id) -or $Record.state -cne 'Finished' -or
        $Record.identity -ine 'HPCLAB\hpcjob') { throw 'Duplicate or invalid job.' }
    $jobIds[[int]$id] = $true
}

function Add-TaskRow($Node,$JobId,$InputNumber,$Square) {
    if ($Node -isnot [string] -or $Node -notin 'CN01','CN02') { throw 'Wrong task host.' }
    $machine = $Node.ToUpperInvariant()
    $pinned = $step.Action -eq 'Job'
    $tasks.Add([pscustomobject][ordered]@{
        utc=$utc; generation=$step.Generation; job_id=[int]$JobId
        scenario=if ($pinned) { 'Pinned' } else { $step.Action }
        requested_node=if ($pinned) { $machine } else { '' }
        allocated_node=$machine; hostname=$machine; identity='verified job account'
        state='Finished'; exit_code=0; input=$InputNumber; square=$Square
    })
}

function Add-VerifiedTasks($Result) {
    if ($step.Action -eq 'Job') {
        if (@($Result.jobs).Count -ne 2) { throw 'Incomplete targeted job pair.' }
        foreach ($target in 'CN01','CN02') {
            $matchesTarget = @($Result.jobs | Where-Object { $_.target -eq $target })
            if ($matchesTarget.Count -ne 1) { throw 'Expected both compute targets.' }
            $job = $matchesTarget[0]
            Assert-UniqueJob $job
            if ($job.allocated_nodes -ne $target -or $job.hostname -ne $target -or
                $null -eq $job.exit_code -or $job.exit_code -ne 0) { throw 'Targeted job mismatch.' }
            Add-TaskRow $target $job.job_id '' ''
        }
        return
    }
    Assert-UniqueJob $Result
    $count = @{Automatic=1;Multi=8;Sweep=32}[$step.Action]
    if ($Result.mode -cne $step.Action -or $Result.scheduler -cne 'HN01' -or
        $Result.head_state -ne 'Offline' -or $Result.head_role -ne 'None' -or
        $Result.services.HpcScheduler -ne 'Running' -or $Result.services.HpcManagement -ne 'Running' -or
        @($Result.results).Count -ne $count -or @($Result.computes).Count -ne 2) { throw 'Bad workload.' }
    foreach ($target in 'CN01','CN02') {
        if (@($Result.computes | Where-Object {
            $_.name -eq $target -and $_.state -eq 'Online' -and $_.health -eq 'OK'
        }).Count -ne 1) { throw 'Unhealthy compute.' }
    }
    $seen = @{}
    $hosts = @{}
    foreach ($task in $Result.results) {
        $index = $task.input
        if (($index -isnot [int] -and $index -isnot [long]) -or $index -lt 1 -or $index -gt $count -or
            $seen[[int]$index] -or $task.square -ne ($index * $index) -or
            $null -eq $task.exit -or $task.exit -ne 0) { throw 'Invalid result or duplicate input.' }
        Add-TaskRow $task.node $Result.job_id ([int]$index) ([int]$task.square)
        $seen[[int]$index]=$true
        $hosts[$task.node]=$true
    }
    if ($count -gt 1 -and $hosts.Count -ne 2) { throw 'Work did not span both nodes.' }
}

function Assert-VerifiedHealth($Health) {
    $role = if ($node -eq 'HN01') { 'HN' } else { 'CN' }
    if ($Health.role -cne $role -or $Health.version -cne '6.3.8364.0' -or $Health.validation -ne 2 -or
        $Health.firewall -isnot [bool] -or !$Health.firewall -or $Health.domain -ine 'hpc.test' -or
        $Health.thumbprint -ine $generations[$step.Generation] -or
        ($role -eq 'CN' -and $Health.sql_tcp -notin 'timeout','refused-or-timeout')) { throw 'Health mismatch.' }
}

$phase='source'
try {
    $ledger=Get-Item -LiteralPath $LedgerPath -Force
    if (!$ledger.PSIsContainer -or $ledger.Name -ine 'Ledger' -or
        ($ledger.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Invalid ledger.' }
    $root=$ledger.Parent.FullName
    $manifestPath=Join-Path $SourcePath 'Manifest.json'
    if ((Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash -ne $ExpectedRevision) { throw 'Wrong manifest.' }
    $manifest=Read-Run08Record $manifestPath
    $planPath=Join-Path $SourcePath 'Plan.json'
    $plan=Read-Run08Record $planPath
    if ([IO.File]::ReadAllText($planPath) -cne (Get-McmPlanText $manifest.Body $ExpectedRevision)) {
        throw 'Plan does not belong to approved revision.'
    }
    $site=Read-Run08Record "$root/Ledger/site.json"
    if ($site.Revision -cne $ExpectedRevision -or [int]$site.SourceVersion -lt 1) { throw 'Wrong site.' }
    Assert-Run08Id $site.PackageId
    $devices=@{}
    foreach ($field in $site.ResourceId.PSObject.Properties) { $devices[$field.Name]=$field.Value }
    Assert-Run08Plan $plan $devices $ExpectedRevision $plan.Steps[-1].Id
    $collections=@{}
    foreach ($name in $devices.Keys) {
        $collection=$site.Collections.$name
        Assert-Run08Id $collection
        if ($collections[$collection]) { throw 'Shared collection.' }
        $collections[$collection]=$true
    }
    $tasks=[Collections.Generic.List[object]]::new()
    $reboots=[Collections.Generic.List[object]]::new()
    $jobIds=@{}; $sequences=@{}; $deployments=@{}; $generations=@{}; $lastBoot=@{}
    $expected=@{'site.json'=$true}
    foreach ($step in $plan.Steps) {
        $phase=$step.Id
        $expected["$phase-complete.json"]=$true
        $complete=Read-Run08Record "$root/Ledger/$phase-complete.json"
        if (@($complete.PSObject.Properties.Name).Count -ne $step.Nodes.Count) { throw 'Unexpected node count.' }
        $results=@{}
        foreach ($node in $step.Nodes) {
            $prefix="$phase-$node"
            $expected["$prefix-intent.json"]=$true
            $expected["$prefix-assigned.json"]=$true
            $assignment=Read-Run08Record "$root/Ledger/$prefix-intent.json"
            $advert=(Read-Run08Record "$root/Ledger/$prefix-assigned.json").DeploymentId
            Assert-Run08Id $assignment.TaskSequenceId
            Assert-Run08Id $advert
            if ($sequences[$assignment.TaskSequenceId] -or $deployments[$advert] -or
                $assignment.Node -cne $node -or $assignment.CollectionId -cne $site.Collections.$node -or
                $assignment.ResourceId -ne $devices[$node] -or $assignment.StepId -cne $phase -or
                $assignment.RunId -cne $plan.RunId -or $assignment.Revision -cne $ExpectedRevision -or
                [datetimeoffset]$assignment.StartedUtc -ge [datetimeoffset]$assignment.ExpiresUtc) {
                throw 'Mismatched or reused deployment.'
            }
            $assignment | Add-Member -NotePropertyName DeploymentId -NotePropertyValue $advert
            $sequences[$assignment.TaskSequenceId]=$true
            $deployments[$advert]=$true
            $results[$node]=$complete.$node
            Assert-Run08Receipt $results[$node] $plan $step $assignment
        }
        Assert-Run08Results $plan $step $results $root
        foreach ($node in $step.Nodes) {
            $receipt=$results[$node]
            $utc=([datetimeoffset]$receipt.CompletedUtc).UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ')
            $r=$receipt.Result
            if ($step.Action -eq 'Stage') { $generations[$step.Generation]=$r.thumbprint }
            if ($step.Action -in 'Job','Automatic','Multi','Sweep') { Add-VerifiedTasks $r }
            if ($step.Action -eq 'Health') {
                Assert-VerifiedHealth $r
                if ([long]$r.boot -lt $lastBoot[$node]) { throw 'Replayed health report.' }
            }
            if ($step.Action -in 'Configure','Join','Drain','Resume' -and
                ($r.action -cne $step.Action -or $r.head -cne 'HN01')) { throw 'Unexpected head result.' }
            if ($step.Action -in 'Check','Retire' -and
                ($r.action -cne $step.Action -or $r.computer -cne $node -or
                $r.thumbprint -cne $generations[$step.Generation])) { throw 'Unexpected active certificate.' }
            if ($step.Reboot) {
                Assert-VerifiedHealth $r.health
                if ($r.action -cne $step.Action -or [long]$r.previousBoot -le 0 -or
                    [long]$r.health.boot -ne [long]$r.boot -or
                    ($lastBoot[$node] -and [long]$r.previousBoot -lt $lastBoot[$node]) -or
                    ($step.Action -eq 'Switch' -and $r.code -ne 0) -or
                    $r.reused -isnot [bool] -or $r.reused) { throw 'Stale or mismatched reboot.' }
                $lastBoot[$node]=[long]$r.boot
                $reboots.Add([pscustomobject][ordered]@{
                    utc=$utc; node=$node; action=$step.Action; generation=$step.Generation
                    exit_code=[int]$r.code; version='6.3.8364.0'; boot_changed=$true
                })
            }
        }
    }
    $phase='inventory'
    foreach ($file in Get-ChildItem -LiteralPath $ledger.FullName -Force) {
        if ($file.Name -ne 'site.lock' -and !$expected[$file.Name]) { throw 'Unexpected ledger entry.' }
    }
    $summary=[pscustomobject][ordered]@{
        profile='McmStandard24'; steps=$plan.Steps.Count; deployments=$deployments.Count
        jobs=$jobIds.Count; tasks=$tasks.Count; reboots=$reboots.Count
        CN01=@($tasks | Where-Object allocated_node -eq 'CN01').Count
        CN02=@($tasks | Where-Object allocated_node -eq 'CN02').Count
        rollback=(@($plan.Steps | Where-Object { $_.Action -eq 'Switch' -and $_.Generation -eq 'v1' }).Count -gt 0)
        retired=(@($plan.Steps | Where-Object Action -eq 'Retire').Count -gt 0)
    }
} catch {
    # Never include raw input, file contents or sensitive identifiers in diagnostics.
    throw "Run 08 audit failed at $phase. No public results written."
}

# Publish only allowlisted fields, only after full validation, in a new directory.
$dest=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
if (Test-Path -LiteralPath $dest) { throw 'Output already exists.' }
$temp=$dest+'.'+[guid]::NewGuid().ToString('N')
$null=New-Item -Path $temp -ItemType Directory -ErrorAction Stop
try {
    $tasks | Export-Csv -LiteralPath "$temp/jobs.csv" -NoTypeInformation -Encoding UTF8
    $reboots | Export-Csv -LiteralPath "$temp/reboots.csv" -NoTypeInformation -Encoding UTF8
    Save-Run08Record "$temp/summary.json" $summary
    [IO.Directory]::Move($temp,$dest)
} finally {
    if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Recurse -Force }
}
$summary
