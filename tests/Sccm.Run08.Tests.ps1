#requires -Version 7.4
# Repository-level regression. Keep the deployable sccm/ tree independent of lab data.
# The public CSV has no credentials, original deployment IDs or signed receipts.
# Only compare observable outcomes, never synthesize an accepted rollout.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = "$PSScriptRoot/.."
$archive = "$root/docs/experiment-logs/20261221-08"
. "$root/sccm/Operations/Cluster.ps1"
. "$root/sccm/ConfigMgr/Rollout.ps1"

$summary = Read-HpcJson "$archive/summary.json"
$rows = @(Import-Csv -LiteralPath "$archive/jobs.csv")
$boots = @(Import-Csv -LiteralPath "$archive/reboots.csv")
if ($summary.profile -cne 'McmStandard24' -or $summary.steps -ne 39 -or $summary.deployments -ne 64 -or
    $summary.rollback -ne $false -or $summary.retired -ne $false -or
    $rows.Count -ne 90 -or $summary.tasks -ne $rows.Count -or
    $boots.Count -ne 6 -or $summary.reboots -ne $boots.Count) {
    throw 'Wrong Run 08 baseline or incomplete export.'
}

# Compile both package plans for the lab topology. IDs stand in for the two
# non-public generations. Only the order and targets of the reboots are compared.
$cluster = Read-HpcJson "$root/sccm/examples/Cluster.json"
$release = [pscustomobject]@{
    Cluster=$cluster.Name; Id='f'*32; Build='6.3.8364.0'
    Setup=@{Revision='1'*64}; Operations=@{Revision='2'*64}; Management=@{Revision='3'*64}
}
function New-TestGeneration([string]$Digit) {
    [pscustomobject]@{
        Name=$cluster.Name; Id=$Digit*32; Source='EnterpriseCA'; Trust='CA'
        Thumbprint=$Digit*40; LeafSha256=$Digit*64
    }
}
$v1 = New-TestGeneration 'a'
$v2 = New-TestGeneration 'b'
$plans = @{
    v1 = New-HpcPlan $cluster $release Install $v1
    v2 = New-HpcPlan $cluster $release Rotate $v2 $v1
}

# One lab generation includes two rounds of pinned jobs. Each package plan
# includes one round. Check both lab rounds against the same placement rules.
$jobIds = @{}
$bootIndex = 0
$jobNumber = 0
$counts = @{Pinned=1; Automatic=1; Multi=8; Sweep=32}
$cluster.JobUser = 'verified job account' # Sanitized label, not a live identity check.
foreach ($generation in 'v1','v2') {
    $plan = $plans[$generation]
    foreach ($step in $plan.Steps | Where-Object Reboot) {
        $b = $boots[$bootIndex++]
        if ($b.generation -cne $generation -or $b.node -cne $step.Node -or $b.action -cne $step.Action -or
            $b.version -cne $release.Build -or $b.exit_code -cne '0' -or $b.boot_changed -cne 'True') {
            throw "Unexpected reboot $bootIndex ($generation)."
        }
    }
    foreach ($action in 'Job','Job','Automatic','Multi','Sweep') {
        $steps = @($plan.Steps | Where-Object Action -eq $action)
        if ($steps.Count -ne 1) { throw "Expected a single $action step." }
        $step = $steps[0].PSObject.Copy()
        $step.JobUser = $cluster.JobUser
        $scenario = if ($action -eq 'Job') { 'Pinned' } else { $action }
        $targets = if ($action -eq 'Job') { $cluster.Computes } else { '' }
        $batch = @(foreach ($target in $targets) {
            $jobNumber++
            $group = @($rows | Where-Object job_id -CEQ ([string]$jobNumber))
            $tasks = @(foreach ($row in $group) {
                if ($row.generation -cne $generation -or $row.scenario -cne $scenario -or
                    $row.requested_node -cne $target -or ($target -and ($row.input -or $row.square))) {
                    throw "Wrong scenario or target for job $jobNumber."
                }
                $lines = @($row.hostname,$row.identity)
                if (!$target) { $lines += @($row.input,$row.square) }
                [pscustomobject]@{
                    State=$row.state; ExitCode=$row.exit_code; AllocatedNodes=$row.allocated_node
                    Output=$lines -join [Environment]::NewLine
                }
            })
            $checked = @(Confirm-HpcTaskRows $cluster $tasks $counts[$scenario] $target)
            [pscustomobject]@{Id=$jobNumber; Tasks=$checked}
        })
        Assert-HpcReceiptJobs ([pscustomobject]@{Jobs=$batch}) $step $jobIds
    }
}
if ($jobIds.Count -ne 14 -or $summary.jobs -ne $jobIds.Count -or $bootIndex -ne $boots.Count) {
    throw 'Export totals disagree with accepted jobs or planned reboots.'
}
foreach ($node in $cluster.Computes) {
    if (@($rows | Where-Object hostname -CEQ $node).Count -ne $summary.$node) { throw "Wrong total on $node." }
}
'PASS Run 08 export through standalone HPC task and job checks: 14 jobs, 90 tasks, 6 matching reboots. No site or private receipt validation.'
