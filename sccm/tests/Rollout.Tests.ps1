#requires -Version 7.4
# Real planner, dispatch, journal, restart markers and receipt validation.
# The CM site, Windows ACLs, HPC jobs, clock at boot and UNC transport are simulated.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../ConfigMgr/Rollout.ps1"
. "$PSScriptRoot/../Operations/Runtime.ps1"

$script:checks = 0
function Check-Rollout([bool]$Condition, [string]$Label) {
    if (!$Condition) { throw "Failed: $Label" }
    $script:checks++
}
function Reject-Rollout([scriptblock]$Action, [string]$Reason, [switch]$FileError) {
    try { $null = & $Action }
    catch {
        if ($FileError) {
            if ($_.Exception.GetBaseException() -isnot [IO.IOException]) { throw }
        } elseif ($_.Exception.Message -notlike "*$Reason*") { throw }
        $script:checks++
        return
    }
    throw "Expected a rejection: $Reason"
}

$script:profileValidator = (Get-Command Assert-HpcProfile).ScriptBlock
function Assert-HpcProfile($Cluster) {
    if ($Cluster.Exchange -cne $script:temp.FullName) { throw 'Unexpected test exchange.' }
    $copy = $Cluster.PSObject.Copy()
    $copy.Exchange = $script:share
    & $script:profileValidator $copy
}
function Initialize-HpcPrivateDirectory($Path) {
    if (![IO.Path]::GetFullPath($Path).StartsWith($script:temp.FullName)) { throw 'Unexpected journal path.' }
    $null = [IO.Directory]::CreateDirectory($Path)
}
function Assert-HpcPublishJournal($Journal) { Initialize-HpcPrivateDirectory ([IO.Path]::GetDirectoryName($Journal)) }
function Connect-HpcSite($Site) { Assert-HpcProviderConfig $Site }
function Push-Location($Path) { $script:depth++ }
function Pop-Location { $script:depth-- }
function Start-Sleep { param($Seconds,$Milliseconds) if ($Milliseconds) { return }; throw 'Unexpected wait.' }
function Assert-HpcTarget($Site,$Node) {
    if ($script:depth -ne 1 -or $Node -notin $Site.Devices.PSObject.Properties.Name) { throw 'Bad site or device.' }
}
function Test-HpcDistribution($Site,$Package) {
    Assert-HpcSiteId $Site $Package.Id
    return $true
}
function New-HpcSequence($Site,$Name,$Steps) {
    Assert-HpcSequenceSteps $Site $Steps
    $opId = $Name.Substring(4)
    $step = $script:operations[$opId]
    if ($Name -cne "HPC-$($step.Id)" -or $Steps[0].PackageId -ne $script:packages.($step.Kind).Id) {
        throw 'Task sequence not bound to approved operation and package.'
    }
    $phases = if ($step.Action -eq 'Stage') { 'Install tools' }
              elseif ($step.Reboot) { 'Execute,Restart Windows,Verify' }
              else { 'Execute' }
    if (($Steps.Name -join ',') -cne $phases) { throw 'Incorrect task sequence phases.' }
    $script:created++
    if ($script:fault -eq 'BadSequence') { return 'BAD00001' }
    $id = '{0}{1:D5}' -f $Site.SiteCode,$script:created
    $script:sequences[$id]=$step
    return $id
}
function Start-HpcAssignment($Site,$Node,$SequenceId,$Deadline) {
    if ($script:ads.ContainsKey($SequenceId) -or $Deadline -le [datetime]::UtcNow -or
        $script:sequences[$SequenceId].Node -cne $Node) { throw 'Duplicate or misdirected assignment.' }
    $script:sent++
    $script:ads[$SequenceId]='{0}{1:D5}' -f $Site.SiteCode,(20000+$script:sent)
    if ($script:fault -eq 'Disconnect') { throw 'Simulated lost provider response.' }
}
function Get-HpcAssignment($Site,$Node,$SequenceId) {
    Assert-HpcSiteId $Site $SequenceId
    if (!$script:ads.ContainsKey($SequenceId)) { throw 'Missing deployment.' }
    return $script:ads[$SequenceId]
}

# Run the actual local state machine. Only the OS and HPC actions are doubles.
function Get-HpcBoot { return $script:clock }
function Invoke-HpcSystemAction($Cluster,$Order,$Root) {
    $db = if ($Order.Action -eq 'SqlMachine') { 7 } else { 0 }
    [pscustomobject]@{ Code=0; Machine=$true; Jobs=@(); Databases=$db }
}
function Invoke-HpcWorker($Cluster,$Order,$Phase,$Content,$Operations,$Root) {
    $result = [pscustomobject]@{ Code=0; Machine=$false; Jobs=@(); Databases=0 }
    if ($Order.Action -eq 'Setup' -and $Phase -eq 'Execute') { $result.Code = 3010 }
    if ($Order.Action -eq 'Job') {
        foreach ($target in $Cluster.Computes) {
            $task = @{ Node=$target; Identity=$Cluster.JobUser; ExitCode=0; Input=$null; Result=$null }
            $script:jobCount++
            $result.Jobs += @{ Id=$script:jobCount; Tasks=@($task) }
        }
    }
    if ($Order.Action -in 'Automatic','Multi','Sweep') {
        $size = @{ Automatic=1; Multi=8; Sweep=32 }[$Order.Action]
        $tasks = @(foreach ($i in 1..$size) {
            @{ Node=$Cluster.Computes[$i%$Cluster.Computes.Count]; Identity=$Cluster.JobUser
               ExitCode=0; Input=$i; Result=$i*$i }
        })
        $script:jobCount++
        $result.Jobs = @(@{ Id=$script:jobCount; Tasks=$tasks })
    }
    $result
}
function Invoke-CMClientAction($DeviceId,$NotificationType) {
    if (!$DeviceId -or $NotificationType -ne 'RequestMachinePolicyNow') { throw 'Unexpected policy request.' }
    $script:notified++
}
function Get-HpcAssignmentState($Site,$Node,$SequenceId,$DeploymentId) {
    $step = $script:sequences[$SequenceId]
    if ($DeploymentId -cne $script:ads[$SequenceId] -or $Node -cne $step.Node) { throw 'Wrong task target.' }
    if ($script:fault -eq 'Failure') { throw 'Simulated device failure.' }
    if ($script:fault -eq 'Pending') { return 'Unknown' }
    if ($script:fault -eq 'MissingReceipt') { return 'Success' }
    if (!$script:executed.ContainsKey($SequenceId)) {
        if ($step.Action -eq 'Stage') { $script:executed[$SequenceId]=$true; return 'Success' }
        $script:executed[$SequenceId]=$true
        $local = [IO.Path]::Combine($script:temp.FullName,'Client',$Node)
        Invoke-HpcOperation $script:cluster $step $local content ops $SequenceId $DeploymentId Execute
        if ($step.Reboot) {
            $script:clock += [timespan]::TicksPerMinute
            Invoke-HpcOperation $script:cluster $step $local content ops $SequenceId $DeploymentId Verify
        }
    }
    return 'Success'
}

# Exercise the real mailbox, state machine, channel separation and post-boot
# verification. Replace only CMS decryption, Windows host checks and reboot.
$script:publishCommand = (Get-Command Send-HpcCommand).ScriptBlock
$script:directCount = 0
function Read-HpcOrder($Cluster,$OperationId) {
    $item = $script:operations[$OperationId].PSObject.Copy()
    $item | Add-Member NoteProperty Cluster $Cluster.Name
    $item | Add-Member NoteProperty Issued ([datetimeoffset]::UtcNow.ToUnixTimeSeconds())
    $item | Add-Member NoteProperty Expires ([datetimeoffset]::UtcNow.AddHours(1).ToUnixTimeSeconds())
    $item | Add-Member NoteProperty SetupPassword $(if ($item.Action -in 'Stage','Test','SqlMachine') { '' } else { 'fixture' })
    $item | Add-Member NoteProperty JobPassword $(if ($item.Action -in 'Job','Automatic','Multi','Sweep') { 'fixture' } else { '' })
    foreach ($field in 'Pfx','PfxPassword') {
        $item | Add-Member NoteProperty $field $(if ($item.Action -eq 'Stage' -and $item.Generation.Source -ne 'ExistingStore') { 'fixture' } else { '' })
    }
    $item
}
function Restart-Computer { [CmdletBinding()]param([switch]$Force) $script:clock += [timespan]::TicksPerMinute }
function Assert-HpcServerContext($Cluster) { }
function Send-HpcCommand($Path,$Command) {
    & $script:publishCommand $Path $Command
    if ($script:fault -eq 'MissingReceipt') { return }
    $target = $Command.Node
    $local = [IO.Path]::Combine($script:temp.FullName,'Client',$target)
    $env:COMPUTERNAME=$target
    try {
        $step = $script:operations[$Command.Id]
        $script:directCount++
        Invoke-HpcMailbox $script:cluster $Command.Revision $local ops
        if ($step.Reboot) { Invoke-HpcMailbox $script:cluster $Command.Revision $local ops }
        # Repeated polling never replays a completed command.
        Invoke-HpcMailbox $script:cluster $Command.Revision $local ops
        if ($script:fault -eq 'LostReply') { throw 'Lost direct reply' }
    } finally { $env:COMPUTERNAME=$script:cluster.Management }
}

function New-ApprovedFixture([string]$Mode,$Target,$Previous=$null) {
    $plan = New-HpcPlan $script:cluster $script:release $Mode $Target $Previous
    foreach ($step in $plan.Steps) {
        # The real CMS engine is tested separately in Orders.Tests.ps1.
        $path = [IO.Path]::Combine($script:temp.FullName,"$($step.Id).cms")
        [IO.File]::WriteAllText($path,"fixture-$($step.Id)")
        $step | Add-Member NoteProperty OrderSha256 (Get-HpcDigest $path)
        $script:operations[$step.Id]=$step
    }
    $file = [IO.Path]::Combine($script:temp.FullName,"$($plan.Id).json")
    Write-HpcOnce $file $plan
    @{
        Site=$script:site; Cluster=$script:cluster; Release=$script:release; Packages=$script:packages
        PlanPath=$file; PlanSha256=(Get-HpcDigest $file); JournalRoot=$script:ledger
    }
}

function Reject-ModifiedPlan($Inputs,[scriptblock]$Change,[string]$Message) {
    $copy = Read-HpcJson $Inputs.PlanPath
    & $Change $copy
    $path = [IO.Path]::Combine($script:temp.FullName,([guid]::NewGuid().ToString('N')+'.json'))
    Write-HpcOnce $path $copy
    Reject-Rollout { Read-HpcApprovedPlan $Inputs.Cluster $Inputs.Release $path (Get-HpcDigest $path) } $Message
}

$originalNode = $env:COMPUTERNAME
$script:temp = [IO.Directory]::CreateDirectory([IO.Path]::Combine([IO.Path]::GetTempPath(), [guid]::NewGuid().ToString('N')))
$script:operations = @{}
$script:sequences = @{}
$script:ads = @{}
$script:executed = @{}
$script:clock = [datetime]::UtcNow.AddDays(-1).Ticks
$script:sent = $script:created = $script:depth = $script:jobCount = $script:notified = 0
$script:fault = ''
try {
    $script:ledger = [IO.Path]::Combine($temp.FullName,'Journal')
    $script:site = Read-HpcJson "$PSScriptRoot/../examples/Site.json"
    $script:cluster = Read-HpcJson "$PSScriptRoot/../examples/Cluster.json"
    $cluster.IssuerSha256 = @($cluster.RootSha256[0])
    $clusterPath = [IO.Path]::Combine($temp.FullName,'Cluster.json')
    Write-HpcOnce $clusterPath $cluster
    $script:share = $cluster.Exchange
    $cluster.Exchange = $temp.FullName
    $env:COMPUTERNAME = $cluster.Management
    $script:release = [pscustomobject]@{
        Id='f'*32; Cluster=$cluster.Name; Build='6.3.8364.0'
        Management=@{Revision='a'*64}; Operations=@{Revision='b'*64}; Setup=@{Revision='c'*64}
    }
    $script:packages = [pscustomobject]@{
        Operations=[pscustomobject]@{ Id='H1000111'; Revision=$release.Operations.Revision; SourceVersion=1; SourcePath='Operations' }
        Setup=[pscustomobject]@{ Id='H1000112'; Revision=$release.Setup.Revision; SourceVersion=1; SourcePath='Setup' }
        Management=[pscustomobject]@{ Id='H1000113'; Revision=$release.Management.Revision; SourceVersion=1; SourcePath='Management' }
    }
    $sources = 'SelfSigned','LabCA','LabPfx','LabCSR','ExistingStore'
    $generations = @(for ($n=1; $n -le $sources.Count; $n++) {
        [pscustomobject]@{
            Id="$n"*32; Name=$cluster.Name; Source=$sources[$n-1]
            Trust=if ($n -eq 1) { 'SelfSigned' } else { 'CA' }
            Thumbprint="$n"*40; LeafSha256="$n"*64
        }
    })
    $a,$b,$c,$d,$e = $generations
    foreach ($node in (@($cluster.Head) + $cluster.Computes)) {
        foreach ($area in 'Client','Evidence','Orders') {
            $null = [IO.Directory]::CreateDirectory([IO.Path]::Combine($temp.FullName,$area,$node))
        }
    }
    $run = New-ApprovedFixture Install $a
    $plan = Read-HpcApprovedPlan $cluster $release $run.PlanPath $run.PlanSha256
    $first = $plan.Steps[0]
    $journal = [IO.Path]::Combine($ledger,$plan.Id)
    $stem = [IO.Path]::Combine($journal,$first.Id)
    $evidence = [IO.Path]::Combine($temp.FullName,'Evidence',$first.Node,"$($first.Id).json")
    $order = [IO.Path]::Combine($temp.FullName,"$($first.Id).cms")

    Reject-Rollout { Read-HpcApprovedPlan $cluster $release $run.PlanPath ('0'*64) } 'independently approved'
    Reject-ModifiedPlan $run { param($p) $p.ReleaseId='0'*32 } 'header'
    Reject-ModifiedPlan $run { param($p) $p.Issued=[string]$p.Issued } 'header'
    Reject-ModifiedPlan $run { param($p) $p.Expires=$p.Issued+86401 } 'header'
    Reject-ModifiedPlan $run { param($p) $p.Steps[1].Id=$p.Steps[0].Id } 'operation identity'
    Reject-ModifiedPlan $run { param($p) $p.Steps[0].OrderSha256='not-a-hash' } 'operation identity'
    Reject-ModifiedPlan $run { param($p) $p.Steps[0].Node='CN01' } 'compiled sequence'
    Reject-ModifiedPlan $run { param($p) $p.Steps[0].Reboot=$true } 'compiled sequence'
    Reject-ModifiedPlan $run { param($p) $p.Steps=$p.Steps[0..1] } 'Incomplete'
    Reject-Rollout { Assert-HpcPlanTime ([pscustomobject]@{Issued=1;Expires=2}) } 'time window'
    Reject-Rollout { Invoke-HpcRollout @run -Through 99 } 'outside plan'
    $env:COMPUTERNAME='OTHER'
    Reject-Rollout { Invoke-HpcRollout @run } 'management station'
    $env:COMPUTERNAME=$cluster.Management
    $packages.Operations.Revision='d'*64
    Reject-Rollout { Invoke-HpcRollout @run } 'Package release changed'
    Reject-Rollout { Get-HpcSequenceSteps $first $packages } 'Package drift'
    $packages.Operations.Revision=$release.Operations.Revision
    Check-Rollout ($script:created -eq 0) 'no assignment for an unauthorized plan'

    # Tampered order and unsolicited proof must stop before any site mutation.
    [IO.File]::AppendAllText($order,'!')
    Reject-Rollout { Invoke-HpcRollout @run -Through 1 } 'order changed'
    [IO.File]::WriteAllText($order,"fixture-$($first.Id)")
    Write-HpcOnce $evidence @{Unexpected=$true}
    Reject-Rollout { Invoke-HpcRollout @run -Through 1 } 'previous execution'
    [IO.File]::Delete($evidence)
    $script:fault='Disconnect'
    Reject-Rollout { Invoke-HpcRollout @run -Through 1 } 'lost provider response'
    Check-Rollout ([IO.File]::Exists("$stem.intent") -and ![IO.File]::Exists("$stem.assignment")) 'durable intent before assignment'
    $seq = (Read-HpcJson "$stem.intent").Sequence
    $ad = $script:ads[$seq]
    $reservation = [IO.File]::ReadAllBytes("$stem.reserved")
    [IO.File]::WriteAllText("$stem.reserved",'{"Node":"HN01","Plan":"wrong"}')
    Reject-Rollout { Invoke-HpcRollout @run -Through 1 } 'Wrong reservation'
    [IO.File]::WriteAllBytes("$stem.reserved",$reservation)
    $intent = [IO.File]::ReadAllText("$stem.intent")
    [IO.File]::WriteAllText("$stem.intent",$intent.Replace($seq,'BAD00001'))
    Reject-Rollout { Invoke-HpcRollout @run -Through 1 } 'foreign'
    [IO.File]::WriteAllText("$stem.intent",$intent)
    $exclusive = [IO.File]::Open([IO.Path]::Combine($ledger,'rollout.lock'),'Open','Write','None')
    try { Reject-Rollout { Invoke-HpcRollout @run -Through 1 } 'exclusive lock' -FileError }
    finally { $exclusive.Dispose() }
    $site.Devices.HN01.ResourceId++
    Reject-Rollout { Invoke-HpcRollout @run -Through 1 } 'Unfinished or changed'
    $site.Devices.HN01.ResourceId--
    $script:fault='Failure'
    Reject-Rollout { Invoke-HpcRollout @run -Through 1 } 'device failure'
    $script:ads[$seq]='H1029999'
    Reject-Rollout { Invoke-HpcRollout @run -Through 1 } 'Assignment changed'
    $script:ads[$seq]=$ad
    $script:fault='Pending'
    Reject-Rollout { Invoke-HpcRollout @run -Through 1 -RequestPolicy } 'Unexpected wait'
    Check-Rollout ($script:notified -eq 1) 'one policy request is never success'
    $script:fault='MissingReceipt'
    Reject-Rollout { Invoke-HpcRollout @run -Through 1 } 'Unexpected wait'
    Check-Rollout (![IO.File]::Exists("$stem.done")) 'status alone never accepted'
    $script:fault=''
    Reject-Rollout { Invoke-HpcRollout @run -Through 4 -StagePhase Assignment } 'installation stage'
    Reject-Rollout { Get-HpcStepDeadline $plan 65 ([datetime]::UtcNow.AddMinutes(-1)) } 'window exhausted'
    $before=$script:directCount
    $pending=Invoke-HpcRollout @run -Through 1 -StagePhase Assignment
    Check-Rollout ($pending.Confirmed -eq 0 -and !$pending.Complete -and $before -eq $script:directCount) 'first VM request ends at assignment'
    $script:fault='LostReply'
    Reject-Rollout { Invoke-HpcRollout @run -Through 1 -StagePhase Command } 'Lost direct reply'
    $script:fault=''
    $prefix = Invoke-HpcRollout @run -Through 1 -StagePhase Command
    $future = $plan.Steps[1]
    $unreleased = [IO.Path]::Combine($temp.FullName,'Orders',$future.Node,"$($future.Id).cms")
    Check-Rollout (![IO.File]::Exists($unreleased)) 'no future CMS on share'
    Check-Rollout ($script:directCount -eq 1) 'direct controller resume without duplicate operation'
    Check-Rollout (!$prefix.Complete -and $prefix.Confirmed -eq 1) 'observed original deployment'
    Check-Rollout ($script:created -eq 1 -and $script:sent -eq 1) 'no additional deployment or task sequence'
    $script:fault='Pending'
    Reject-Rollout { Invoke-HpcRollout @run -Through 2 -RequestPolicy } 'no longer reports success'
    Check-Rollout ($script:notified -eq 1 -and $script:sent -eq 1) 'no policy request or next assignment after losing accepted status'
    $script:fault=''
    $bytes = [IO.File]::ReadAllBytes($evidence)
    $wrong = Read-HpcJson $evidence
    $wrong.SequenceId='H1000999'
    [IO.File]::WriteAllText($evidence,(ConvertTo-Json -InputObject $wrong -Depth 10))
    Reject-Rollout { Invoke-HpcRollout @run -Through 2 } 'digest mismatch'
    [IO.File]::WriteAllBytes($evidence,$bytes)
    [IO.File]::AppendAllText($evidence,' ')
    Reject-Rollout { Invoke-HpcRollout @run -Through 2 } 'digest mismatch'
    [IO.File]::WriteAllBytes($evidence,$bytes)
    Check-Rollout ($script:sent -eq 1) 'replaced receipt blocks the next deployment'

    # Simulate the SMB connection dropping after one byte and then after the
    # last byte, before committing either copy. Only a third attempt is valid.
    $local = [IO.Path]::Combine($temp.FullName,'Client',$first.Node)
    $env:COMPUTERNAME=$first.Node
    try {
        $held=Open-HpcOperationLock $local ([datetime]::UtcNow.AddSeconds(1))
        try {
            Check-Rollout (!(Test-HpcPendingMailbox $cluster $local)) 'completed probe skips the setup lock'
            Reject-Rollout { Open-HpcOperationLock $local ([datetime]::UtcNow.AddMilliseconds(10)) } 'lock timeout'
        } finally { $held.Dispose() }
        [IO.File]::Delete("$evidence.complete")
        [IO.File]::WriteAllText($evidence,'{')
        [IO.File]::WriteAllBytes("$evidence.1",$bytes)
        [IO.File]::WriteAllText("$evidence.1.complete",'000')
        Check-Rollout (!(Get-HpcCommittedReceipt $evidence)) 'incomplete receipts remain unconfirmed'
        Check-Rollout (Test-HpcPendingMailbox $cluster $local) 'incomplete receipt reopens transfer'
        Invoke-HpcMailbox $cluster $first.Revision $local ops
        $recovered=Get-HpcCommittedReceipt $evidence
        Check-Rollout ($recovered.Path -ceq "$evidence.2" -and $recovered.Hash -ceq (Read-HpcJson "$stem.done").Hash) 'exactly the previous local bytes are recovered'
        Invoke-HpcMailbox $cluster $first.Revision $local ops
        Check-Rollout (![IO.File]::Exists("$evidence.3")) 'no extra transfer after receipt commit'
    } finally { $env:COMPUTERNAME=$cluster.Management }

    $result = Invoke-HpcRollout @run
    Check-Rollout ($result.Complete -and $result.JobIds.Count -eq 5) 'full install with checked job receipts'
    Check-Rollout ($result.Confirmed -eq $plan.Steps.Count -and $script:sent -eq 6 -and $script:directCount -eq 13) 'three tool installs, three setups and thirteen commands'
    Reject-Rollout { Invoke-HpcRollout @run } 'already completed'
    # Match the planned lab sequence. Submit the real journal to the independent
    # acceptance reader at both checkpoints. No generated CMS or credentials.
    $releasePath = [IO.Path]::Combine($temp.FullName,'Release.json')
    Write-HpcOnce $releasePath $release
    $evidenceInputs = @{
        ClusterPath=$clusterPath
        ReleasePath=$releasePath; JournalRoot=$ledger
        PlanPaths=@($run.PlanPath); PlanSha256=@($run.PlanSha256)
    }
    $route = @(
        @('Stage',$b,$null),@('Rotate',$b,$a),@('Rollback',$a,$b),@('Rotate',$b,$a),
        @('Stage',$c,$null),@('Rotate',$c,$b),@('Validate',$c,$null),
        @('Stage',$d,$null),@('Rotate',$d,$c),@('Stage',$e,$null),@('Rotate',$e,$d),@('Retire',$e,$a)
    )
    foreach ($row in $route) {
        $mode,$target,$prior = $row
        $next = New-ApprovedFixture $mode $target $prior
        Reject-Rollout { Invoke-HpcRollout @next -ApproveRetire } 'without site parameters'
        $next.Remove('Site')
        $next.Remove('Packages')
        if ($mode -eq 'Retire') { Reject-Rollout { Invoke-HpcOperations @next } 'explicit approval' }
        $summary = Invoke-HpcOperations @next -ApproveRetire:($mode -eq 'Retire')
        Check-Rollout ($summary.Complete -and $summary.Mode -eq $mode) "complete plan $mode"
        $evidenceInputs.PlanPaths += $next.PlanPath
        $evidenceInputs.PlanSha256 += $next.PlanSha256
        if ($mode -in 'Validate','Retire') {
            $extended = $mode -eq 'Retire'
            $report = & "$PSScriptRoot/Confirm-Run10.ps1" @evidenceInputs -Extended:$extended
            Check-Rollout ($report.Plans -eq $evidenceInputs.PlanPaths.Count -and $report.Receipts -eq ($script:directCount+3) -and $script:sent -eq 6) 'accepted all real dispatch records'
            Check-Rollout ($report.Jobs -eq $script:jobCount -and $report.FinalGeneration.Id -eq $target.Id) 'accepted jobs and certificate generation'
            "Run 10 $($report.Profile) simulated: $($report.Receipts) receipts, $($report.Jobs) jobs, $($report.Tasks) tasks."
        }
    }
    Check-Rollout ($script:executed.Count -eq $script:sent -and $script:sent -eq $script:created) 'one execution per deployment'
    Check-Rollout ($script:depth -eq 0) 'balanced site drive after failures and success'

    # The mailbox never interprets arbitrary command lines, setup orders,
    # missing CMS, changed hashes or a different device as a direct operation.
    $probe = New-ApprovedFixture Install $a
    $sample = Read-HpcJson $probe.PlanPath
    $setup = $sample.Steps | Where-Object Action -eq Setup | Select-Object -First 1
    $env:COMPUTERNAME=$setup.Node
    $local = [IO.Path]::Combine($temp.FullName,'Client',$setup.Node)
    $pointer = [IO.Path]::Combine($temp.FullName,'Orders',$setup.Node,'command.json')
    $cmd = @{Node=$setup.Node;Id='../other';Revision=$setup.Revision;OrderSha256=$setup.OrderSha256}
    & $script:publishCommand $pointer $cmd
    Reject-Rollout { Invoke-HpcMailbox $cluster $setup.Revision $local ops } 'Unexpected direct command'
    $cmd.Id=$setup.Id
    $cmd.Node='CN02'
    & $script:publishCommand $pointer $cmd
    Reject-Rollout { Invoke-HpcMailbox $cluster $setup.Revision $local ops } 'Unexpected direct command'
    $cmd.Node=$setup.Node
    Publish-HpcOrder $probe.PlanPath $cluster $setup
    $cmd.OrderSha256='0'*64
    & $script:publishCommand $pointer $cmd
    Reject-Rollout { Invoke-HpcMailbox $cluster $setup.Revision $local ops } 'Unexpected CMS command'
    $cmd.OrderSha256=$setup.OrderSha256
    & $script:publishCommand $pointer $cmd
    Reject-Rollout { Invoke-HpcMailbox $cluster $setup.Revision $local ops } 'not valid'
    Check-Rollout (![IO.File]::Exists([IO.Path]::Combine($local,"$($setup.Id).Execute"))) 'no setup claim via mailbox'
    $env:COMPUTERNAME=$cluster.Management

    # Crash in the pre-intent window. A dangling reservation is fail-closed.
    $bad = New-ApprovedFixture Install $b
    $badPlan = Read-HpcJson $bad.PlanPath
    $out = [IO.Path]::Combine($ledger,$badPlan.Id)
    Initialize-HpcPrivateDirectory $out
    $step = $badPlan.Steps[0]
    Publish-HpcOrder $bad.PlanPath $cluster $step
    $count = $script:sent
    $script:fault='BadSequence'
    $direct = @{
        Step=$step;Site=$site;Cluster=$cluster;Packages=$packages;Plan=$badPlan;Journal=$out
        JobIds=@{};RequestPolicy=$false;TimeoutMinutes=1
    }
    Push-Location 'H10:\'
    try {
        Reject-Rollout { Invoke-HpcDispatch @direct } 'foreign'
        $script:fault=''
        Reject-Rollout { Invoke-HpcDispatch @direct } 'existing reservation' -FileError
    } finally { Pop-Location }
    Check-Rollout ($script:sent -eq $count) 'no assignment after invalid TS or ambiguous creation'
    "Rollout: $script:checks offline checks, $script:sent assignments, $script:directCount direct commands, $script:jobCount synthetic jobs."
} finally {
    $env:COMPUTERNAME=$originalNode
    $temp.Delete($true)
}

