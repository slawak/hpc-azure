#requires -Version 7.4
# Synthetic archives only. Use production plan compilation, JSON writing, receipt
# validation, and the offline command. No assignment, provider or share access.
param([scriptblock]$TestSnapshot)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../ConfigMgr/Rollout.ps1"
$confirm = "$PSScriptRoot/Confirm-Run10.ps1"

function New-TestGeneration($Source,$Trust) {
    $id = [guid]::NewGuid().ToString('N')
    [pscustomobject]@{
        Name=$script:cluster.Name; Id=$id; Source=$Source; Trust=$Trust
        Thumbprint=($id+$id).Substring(0,40); LeafSha256=$id+$id
    }
}

function New-ReceiptJobs($Step) {
    $action = $Step.Action
    if ($action -eq 'Job') {
        foreach ($node in $Step.Computes) {
            $script:nextJob++
            $task = @{Node=$node; ExitCode=0; Identity=$Step.JobUser; Input=$null; Result=$null}
            [pscustomobject]@{Id=$script:nextJob; Tasks=@($task)}
        }
    } elseif ($action -in 'Automatic','Multi','Sweep') {
        $script:nextJob++
        $size = @{Automatic=1; Multi=8; Sweep=32}[$action]
        $tasks = @(foreach ($i in 1..$size) {
            @{
                Node=$Step.Computes[$i%$Step.Computes.Count]; ExitCode=0
                Identity=$Step.JobUser; Input=$i; Result=$i*$i
            }
        })
        [pscustomobject]@{Id=$script:nextJob; Tasks=$tasks}
    }
}

function Get-TestDigest($Receipt) {
    $scratchFile = Join-Path $script:root 'receipt.json'
    Write-HpcOnce $scratchFile $Receipt
    try { Get-HpcDigest $scratchFile } finally { [IO.File]::Delete($scratchFile) }
}

function Add-TestPlan($Mode,$Active,$Previous=$null) {
    $plan = New-HpcPlan $script:cluster $script:release $Mode $Active $Previous
    # Intentionally expired. Audit a completed historical run with no new dispatch.
    $when = [datetime]::UtcNow.AddDays(-3).AddMinutes($script:inputs.PlanPaths.Count)
    $plan.Issued = ([datetimeoffset]$when).ToUnixTimeSeconds()
    $plan.Expires = $plan.Issued+3600
    $dir = [IO.Directory]::CreateDirectory((Join-Path $script:root $plan.Id)).FullName
    $jobIds = @()
    foreach ($step in $plan.Steps) {
        $step | Add-Member NoteProperty OrderSha256 ($step.Id+$step.Id)
        $script:nextOp++
        $seq = 'CM1{0:D5}' -f $script:nextOp
        $dep = 'CM1{0:D5}' -f (20000+$script:nextOp)
        $stem = Join-Path $dir $step.Id
        if ($Mode -eq 'Install' -and $step.Action -in 'Stage','Setup') {
            Write-HpcOnce "$stem.intent" @{Sequence=$seq; Node=$step.Node; Id=$step.Id}
            Write-HpcOnce "$stem.assignment" @{Sequence=$seq; Deployment=$dep}
        }
        if ($step.Action -ne 'Setup') {
            $seq = 'Direct'
            $dep = $step.Id
            Write-HpcOnce "$stem.command" @{Id=$step.Id; Node=$step.Node; Revision=$step.Revision; OrderSha256=$step.OrderSha256}
        }
        $jobs = @(New-ReceiptJobs $step)
        foreach ($job in $jobs) { $jobIds += $job.Id }
        $receipt = [ordered]@{
            Id=$step.Id; Node=$step.Node; Action=$step.Action; Revision=$step.Revision
            GenerationId=$step.Generation.Id; Thumbprint=$step.Generation.Thumbprint
            LeafSha256=$step.Generation.LeafSha256; SequenceId=$seq; DeploymentId=$dep
            Code=0; BeforeBoot=$when.Ticks; Boot=$when.Ticks; Jobs=$jobs; Databases=0
            Machine=($step.Action -in 'Stage','Test','SqlMachine'); Version='6.3.8364.0'
        }
        if ($step.Reboot) { $receipt.Boot++ }
        if ($step.Action -eq 'SqlMachine') { $receipt.Databases=7 }
        if ($step.Action -in 'Stage','Test') { $receipt.Version='' }
        Write-HpcOnce "$stem.done" @{Hash=(Get-TestDigest $receipt); Receipt=$receipt}
    }
    $file = "$dir.json"
    Write-HpcOnce $file $plan
    $digest = Get-HpcDigest $file
    Write-HpcOnce "$dir/accepted.json" ([pscustomobject]@{
        Plan=$plan.Id; Hash=$digest; Mode=$Mode; Confirmed=$plan.Steps.Count; Complete=$true
        Generation=$plan.Generation; JobIds=$jobIds; Checked=$when.ToString('o')
    })
    $script:inputs.PlanPaths += $file
    $script:inputs.PlanSha256 += $digest
}

function Assert-TestReject($Params,[string]$Expected) {
    try { $null = & $script:confirm @Params } catch {
        if ($_.Exception.Message -notmatch $Expected) { throw }
        $script:negative++
        return
    }
    throw "Accepted an invalid archive. Expected $Expected"
}

function Test-ChangedEvidence($File,[scriptblock]$Change,$Expected) {
    $original = [IO.File]::ReadAllBytes($File)
    try {
        $record = Read-HpcJson $File
        & $Change $record
        [IO.File]::Delete($File)
        Write-HpcOnce $File $record
        Assert-TestReject $script:inputs $Expected
    } finally { [IO.File]::WriteAllBytes($File,$original) }
}

function Test-StandardFailures {
    $bad = $script:inputs.Clone()
    $bad.PlanSha256 = @($bad.PlanSha256)
    $bad.PlanSha256[0] = '0'*64
    Assert-TestReject $bad 'approved plan hash'
    $bad = $script:inputs.Clone()
    $bad.PlanPaths = $bad.PlanPaths[0..6]
    Assert-TestReject $bad 'ordered plans'
    $bad = $script:inputs.Clone()
    $bad.PlanPaths = $bad.PlanPaths[1,0,2,3,4,5,6,7]
    $bad.PlanSha256 = $bad.PlanSha256[1,0,2,3,4,5,6,7]
    Assert-TestReject $bad 'unexpected plan'
    # Individually approved and internally consistent plans can still violate
    # the cross-plan route or replace the original rollback target.
    foreach ($case in @(
        @{Index=0; Plan=(New-HpcPlan $cluster $release Install $c); Reason='unexpected source'}
        @{Index=3; Plan=(New-HpcPlan $cluster $release Rollback $c $b); Reason='unexpected certificate'}
    )) {
        $bad = $script:inputs.Clone()
        $bad.PlanPaths = @($bad.PlanPaths)
        $bad.PlanSha256 = @($bad.PlanSha256)
        foreach ($step in $case.Plan.Steps) { $step | Add-Member NoteProperty OrderSha256 ($step.Id+$step.Id) }
        $alternative = Join-Path $script:root "$($case.Plan.Id).json"
        Write-HpcOnce $alternative $case.Plan
        $bad.PlanPaths[$case.Index] = $alternative
        $bad.PlanSha256[$case.Index] = Get-HpcDigest $alternative
        Assert-TestReject $bad $case.Reason
    }
    $first = Read-HpcJson $script:inputs.PlanPaths[0]
    $dir = Join-Path $script:root $first.Id
    $stem = Join-Path $dir $first.Steps[0].Id
    Test-ChangedEvidence "$dir/accepted.json" { param($r) $r.Complete=$false } 'entire approved plan'
    Test-ChangedEvidence "$dir/accepted.json" { param($r) $r.Generation.Id='a'*32 } 'unexpected certificate'
    Test-ChangedEvidence "$dir/accepted.json" { param($r) $r.JobIds=@() } 'accepted job IDs'
    Test-ChangedEvidence "$stem.command" { param($r) $r.OrderSha256='f'*64 } 'mismatched command'
    Test-ChangedEvidence "$stem.intent" { param($r) $r.Node='unknown' } 'mismatched dispatch'
    Test-ChangedEvidence "$stem.assignment" { param($r) $r.Sequence='CM1FFFFF' } 'mismatched dispatch'
    Test-ChangedEvidence "$stem.done" { param($r) $r.Hash='1'*64 } 'receipt hash'
    Test-ChangedEvidence "$stem.done" {
        param($r)
        $r.Receipt.Code=1
        $r.Hash = Get-TestDigest $r.Receipt
    } 'return code'
    # Valid receipt within its own plan, duplicate job ID across plans.
    $rotate = Read-HpcJson $script:inputs.PlanPaths[2]
    $target = $rotate.Steps | Where-Object Action -eq Job
    $file = [IO.Path]::Combine($script:root,$rotate.Id,"$($target.Id).done")
    Test-ChangedEvidence $file {
        param($r)
        $r.Receipt.Jobs[0].Id=101
        $r.Hash = Get-TestDigest $r.Receipt
    } 'reused job ID'
}

function Assert-Totals($Summary,[int]$Size,[switch]$Extended) {
    $profile = if ($Extended) { 'Extended' } else { 'Standard' }
    $rounds = if ($Extended) { 9 } else { 6 }
    $nodes = $Size+1
    $counts = if ($Extended) { @(13,5,(35*$nodes+59),(7*$nodes)) } else { @(8,3,(22*$nodes+40),(5*$nodes)) }
    if ($Summary -is [array] -or $Summary.Profile -cne $profile -or
        $Summary.Plans -ne $counts[0] -or $Summary.Evidence.Count -ne $counts[0] -or
        $Summary.Generations -ne $counts[1] -or $Summary.Receipts -ne $counts[2] -or
        $Summary.InstallationAssignments -ne 2*$nodes -or $Summary.DirectCommands -ne ($counts[2]-$nodes) -or
        $Summary.Reboots -ne $counts[3] -or $Summary.Jobs -ne ($rounds*($Size+3)) -or
        $Summary.Tasks -ne ($rounds*($Size+41)) -or $Summary.SqlChecks -ne $rounds) {
        throw "Unexpected $profile totals."
    }
    "PASS 1+$Size $profile synthetic journal: $($Summary.Receipts) receipts, $($Summary.Jobs) jobs, $($Summary.Tasks) tasks."
}

$negative = 0
foreach ($size in 2,8) {
    $root = [IO.Directory]::CreateTempSubdirectory('HpcJournal').FullName
    try {
        $cluster = Read-HpcJson "$PSScriptRoot/../examples/Cluster.json"
        $cluster.IssuerSha256 = @($cluster.RootSha256[0])
        for ($number=3; $number -le $size; $number++) {
            $hostName = 'CN{0:D2}' -f $number
            $cluster.Computes += $hostName
            $cluster.Addresses | Add-Member NoteProperty $hostName "10.77.0.$(10+$number)"
            $cluster.Recipients | Add-Member NoteProperty $hostName ('{0:x64}' -f $number)
        }
        $release = [pscustomobject]@{
            Id=[guid]::NewGuid().ToString('N'); Cluster=$cluster.Name; Build='6.3.8364.0'
            Management=@{Revision='a'*64}; Operations=@{Revision='b'*64}; Setup=@{Revision='c'*64}
        }
        $inputs = @{
            ClusterPath="$root/Cluster.json"; ReleasePath="$root/Release.json"
            JournalRoot=$root; PlanPaths=@(); PlanSha256=@()
        }
        Write-HpcOnce $inputs.ClusterPath $cluster
        Write-HpcOnce $inputs.ReleasePath $release
        $nextOp = 0
        $nextJob = 100
        $a = New-TestGeneration SelfSigned SelfSigned
        $b = New-TestGeneration LabCA CA
        $c = New-TestGeneration LabPfx CA
        $d = New-TestGeneration LabCSR CA
        $e = New-TestGeneration ExistingStore CA
        Add-TestPlan Install $a
        Add-TestPlan Stage $b
        Add-TestPlan Rotate $b $a
        Add-TestPlan Rollback $a $b
        Add-TestPlan Rotate $b $a
        Add-TestPlan Stage $c
        Add-TestPlan Rotate $c $b
        Add-TestPlan Validate $c
        $summary = & $confirm @inputs
        Assert-Totals $summary $size
        if ($summary.FinalGeneration.Id -cne $c.Id) { throw 'Expected final generation C.' }
        if ($size -eq 2) { Test-StandardFailures }
        Add-TestPlan Stage $d
        Add-TestPlan Rotate $d $c
        Add-TestPlan Stage $e
        Add-TestPlan Rotate $e $d
        Add-TestPlan Retire $e $a
        $summary = & $confirm @inputs -Extended
        Assert-Totals $summary $size -Extended
        if ($summary.FinalGeneration.Id -cne $e.Id) { throw 'Expected final generation E.' }
        if ($size -eq 2 -and $TestSnapshot) { & $TestSnapshot $inputs }
    } finally { [IO.Directory]::Delete($root,$true) }
}
"PASS $negative rejected archive changes. No live execution."
