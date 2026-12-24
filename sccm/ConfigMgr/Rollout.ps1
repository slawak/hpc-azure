#requires -Version 5.1
. "$PSScriptRoot/Publish.ps1"
. "$PSScriptRoot/Plan.ps1"
. "$PSScriptRoot/Receipt.ps1"

function Read-HpcApprovedPlan {
    param($Cluster,$Release,[string]$PlanPath,[string]$PlanSha256)
    if ($PlanSha256 -cnotmatch '\A[0-9a-f]{64}\z' -or (Get-HpcDigest $PlanPath) -cne $PlanSha256) {
        throw 'Use an independently approved plan hash.'
    }
    $p = Read-HpcJson $PlanPath
    if ((Get-HpcDigest $PlanPath) -cne $PlanSha256 -or $p.Id -cnotmatch '\A[0-9a-f]{32}\z' -or
        $p.Cluster -cne $Cluster.Name -or $p.ReleaseId -cne $Release.Id -or $p.Steps -isnot [array] -or
        ($p.Issued -isnot [int] -and $p.Issued -isnot [long]) -or
        ($p.Expires -isnot [int] -and $p.Expires -isnot [long]) -or
        $p.Expires -le $p.Issued -or $p.Expires - $p.Issued -gt 86400) { throw 'Wrong plan header.' }
    $expected = New-HpcPlan $Cluster $Release $p.Mode $p.Generation $p.Previous
    foreach ($field in 'Generation','Previous') {
        if ((ConvertTo-Json -InputObject $p.$field -Compress -Depth 4) -cne
            (ConvertTo-Json -InputObject $expected.$field -Compress -Depth 4)) { throw 'Unexpected public generation fields.' }
    }
    if ($expected.Steps.Count -ne $p.Steps.Count) { throw 'Incomplete plan.' }
    $ids=@{}
    for ($i=0; $i -lt $expected.Steps.Count; $i++) {
        $step = $p.Steps[$i]
        $wanted = $expected.Steps[$i]
        if ($step.Id -cnotmatch '\A[0-9a-f]{32}\z' -or $ids[$step.Id] -or
            $step.OrderSha256 -cnotmatch '\A[0-9a-f]{64}\z') { throw 'Bad operation identity.' }
        $ids[$step.Id]=$true
        foreach ($field in 'Node','Head','JobUser','Action','Reboot','Kind','Revision','Computes','Generation','Previous') {
            $value = ConvertTo-Json -InputObject $step.$field -Compress -Depth 4
            if ($value -cne (ConvertTo-Json -InputObject $wanted.$field -Compress -Depth 4)) {
                throw "Plan differs from compiled sequence at $i / $field."
            }
        }
    }
    $p
}

function Get-HpcSequenceSteps {
    param($Step,$Packages)
    $package = $Packages.($Step.Kind)
    if ($package.Revision -cne $Step.Revision) { throw 'Package drift.' }
    if ($Step.Action -ceq 'Stage') {
        [pscustomobject]@{
            Kind='Script'; Name='Install tools'; PackageId=$package.Id; ScriptName='Install-Tools.ps1'
            Arguments="-Revision $($package.Revision)"
        }
        return
    }
    if ($Step.Action -cne 'Setup' -or $Step.Kind -cne 'Setup' -or !$Step.Reboot) {
        throw 'Operations are direct commands, not task sequences.'
    }
    $arguments = "-Revision $($package.Revision) -OperationId $($Step.Id) -Phase"
    [pscustomobject]@{
        Kind='Script'; Name='Execute'; PackageId=$package.Id; ScriptName='Invoke-Step.ps1'
        Arguments="$arguments Execute"
    }
    if ($Step.Reboot) {
        [pscustomobject]@{Kind='Reboot';Name='Restart Windows'}
        [pscustomobject]@{
            Kind='Script'; Name='Verify'; PackageId=$package.Id; ScriptName='Invoke-Step.ps1'
            Arguments="$arguments Verify"
        }
    }
}

function Assert-HpcPlanTime($Plan) {
    $now=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    if ($Plan.Expires -le $now -or $Plan.Issued -gt $now+60) { throw 'Outside approved time window.' }
}

function Publish-HpcOrder($PlanPath,$Cluster,$Step) {
    $filename = "$($Step.Id).cms"
    $source = [IO.Path]::Combine([IO.Path]::GetDirectoryName($PlanPath),$filename)
    $info = [IO.FileInfo]::new($source)
    if (!$info.Exists -or $info.Length -gt 1MB -or ($info.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        (Get-HpcDigest $source) -cne $Step.OrderSha256) { throw 'CMS order changed.' }
    $path = [IO.Path]::Combine($Cluster.Exchange,'Orders',$Step.Node,$filename)
    if (![IO.File]::Exists($path)) {
        $file = [IO.File]::OpenRead($source)
        try {
            $output = [IO.File]::Open($path,'CreateNew','Write','None')
            try { $file.CopyTo($output); $output.Flush($true) } finally { $output.Dispose() }
        } finally { $file.Dispose() }
    }
    if (([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint) -or
        (Get-HpcDigest $path) -cne $Step.OrderSha256) { throw 'CMS order changed.' }
}

# Only an explicitly committed transfer can be accepted. A disconnected
# writer can leave partial data or an incomplete marker in an earlier slot.
function Get-HpcCommittedReceipt([string]$Base) {
    for ($i=0; $i -lt 8; $i++) {
        $path=if ($i) { "$Base.$i" } else { $Base }
        $end=[IO.FileInfo]::new("$path.complete")
        if (!$end.Exists) { continue }
        if ($end.Attributes -band [IO.FileAttributes]::ReparsePoint -or $end.Length -gt 73) {
            throw 'Invalid receipt marker.'
        }
        if ($end.Length -lt 73) { continue }
        try { $marker=[IO.File]::ReadAllText($end.FullName) }
        catch [IO.IOException] { return }
        $file=[IO.FileInfo]::new($path)
        if ($marker -cnotmatch '\A([0-9]{8}) ([0-9a-f]{64})\z' -or
            !$file.Exists -or $file.Length -lt 1 -or $file.Length -gt 4MB -or
            ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
            $file.Length -ne [int]$Matches[1] -or (Get-HpcDigest $path) -cne $Matches[2]) {
            throw 'Committed receipt length or digest mismatch.'
        }
        return @{Path=$path;Hash=$Matches[2]}
    }
}

function Get-HpcStepDeadline($Plan,$TimeoutMinutes,$Deadline) {
    $until=[datetime]::UtcNow.AddMinutes($TimeoutMinutes)
    $expires=[DateTimeOffset]::FromUnixTimeSeconds($Plan.Expires).UtcDateTime
    if ($expires -lt $until) { $until=$expires }
    if ($Deadline -and $Deadline -lt $until) { $until=$Deadline }
    if ($until -le [datetime]::UtcNow) { throw 'Step window exhausted.' }
    return $until
}

function Invoke-HpcDispatch {
    param($Step,$Site,$Cluster,$Packages,$Plan,$Journal,$JobIds,$RequestPolicy,$TimeoutMinutes,$Deadline,$StagePhase='Combined')
    $until=Get-HpcStepDeadline $Plan $TimeoutMinutes $Deadline
    $node = $Step.Node
    $stem = [IO.Path]::Combine($Journal,$Step.Id)
    $evidence = [IO.Path]::Combine($Cluster.Exchange,'Evidence',$node,"$($Step.Id).json")
    $order = [IO.Path]::Combine($Cluster.Exchange,'Orders',$node,"$($Step.Id).cms")
    Assert-HpcPlanTime $Plan
    if ($Plan.Mode -cne 'Install' -or $Step.Action -cnotin 'Stage','Setup') { throw 'Installation only.' }
    Assert-HpcTarget $Site $node
    $null = Test-HpcDistribution $Site $Packages.($Step.Kind)
    if ((Get-HpcDigest $order) -cne $Step.OrderSha256) { throw 'CMS order changed.' }
    $hasIntent=[IO.File]::Exists("$stem.intent")
    if ($StagePhase -ceq 'Command' -and (!$hasIntent -or ![IO.File]::Exists("$stem.assignment"))) {
        throw 'Missing original stage assignment.'
    }
    if (!$hasIntent) {
        if ([IO.File]::Exists($evidence) -or [IO.File]::Exists("$stem.assignment") -or [IO.File]::Exists("$stem.done")) {
            throw 'Unexpected previous execution.'
        }
        $steps = @(Get-HpcSequenceSteps $Step $Packages)
        # A crash during creation leaves a reservation, never a second TS.
        Write-HpcOnce "$stem.reserved" @{Plan=$Plan.Id;Node=$node}
        $seq = New-HpcSequence $Site "HPC-$($Step.Id)" $steps
        Assert-HpcSiteId $Site $seq
        Write-HpcOnce "$stem.intent" @{Sequence=$seq;Node=$node;Id=$Step.Id}
        Assert-HpcPlanTime $Plan
        $deadline = [DateTimeOffset]::FromUnixTimeSeconds($Plan.Expires).UtcDateTime
        Start-HpcAssignment $Site $node $seq $deadline
    }
    $claim = Read-HpcJson "$stem.reserved"
    if ($claim.Plan -cne $Plan.Id -or $claim.Node -cne $node) { throw 'Wrong reservation.' }
    $intent = Read-HpcJson "$stem.intent"
    if ($intent.Node -cne $node -or $intent.Id -cne $Step.Id) { throw 'Journal target changed.' }
    $seq = $intent.Sequence
    Assert-HpcSiteId $Site $seq
    $dep = Get-HpcAssignment $Site $node $seq
    Assert-HpcSiteId $Site $dep
    if (![IO.File]::Exists("$stem.assignment")) { Write-HpcOnce "$stem.assignment" @{Deployment=$dep;Sequence=$seq} }
    $assigned = Read-HpcJson "$stem.assignment"
    if ($assigned.Deployment -cne $dep -or $assigned.Sequence -cne $seq) { throw 'Assignment changed.' }
    Wait-HpcAssignment $Site $Packages.($Step.Kind) $node $seq $dep $until `
        -RequestPolicy:$RequestPolicy -PreviouslyAccepted:($StagePhase -ceq 'Command' -or [IO.File]::Exists("$stem.done"))
    Assert-HpcPlanTime $Plan
    if ($Step.Action -ceq 'Stage') {
        # The assignment installed only the command receiver, with no order ID.
        if ($StagePhase -ceq 'Assignment') { return }
        Invoke-HpcDirectStep $Step $Cluster $Plan $Journal $JobIds $TimeoutMinutes $until
        return
    }
    $committed=Get-HpcCommittedReceipt $evidence
    if (!$committed) { throw 'No completed setup receipt transfer.' }
    Confirm-HpcStep $Step $committed.Path $stem $seq $dep $JobIds $committed.Hash
}

function Confirm-HpcStep($Step,$evidence,$stem,$seq,$dep,$JobIds,$digest) {
    $receipt=Read-HpcJson $evidence
    Assert-HpcReceipt $receipt $Step $seq $dep $JobIds
    if ((Get-HpcDigest $evidence) -cne $digest) { throw 'Evidence changed during read.' }
    if (![IO.File]::Exists("$stem.done")) { Write-HpcOnce "$stem.done" @{Hash=$digest;Receipt=$receipt} }
    if ((Read-HpcJson "$stem.done").Hash -cne $digest) { throw 'Evidence differs from first acceptance.' }
}

# Update only the fixed per-device mailbox under the operator ACL. A file
# lock prevents a client reading a partially written command. A resumed
# controller may re-publish only the same immutable direct action.
function Send-HpcCommand($Path,$Command) {
    if ([IO.File]::Exists($Path) -and ([IO.File]::GetAttributes($Path) -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Indirect command file.'
    }
    $bytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $Command -Compress))
    $stream = [IO.File]::Open($Path,'Create','Write','None')
    try { $stream.Write($bytes,0,$bytes.Length); $stream.Flush($true) } finally { $stream.Dispose() }
}

function Invoke-HpcDirectStep($Step,$Cluster,$Plan,$Journal,$JobIds,$TimeoutMinutes,$Deadline) {
    $until=Get-HpcStepDeadline $Plan $TimeoutMinutes $Deadline
    if ($Step.Kind -cne 'Operations' -or $Step.Action -ceq 'Setup') { throw 'Direct operation required.' }
    Assert-HpcPlanTime $Plan
    $stem = [IO.Path]::Combine($Journal,$Step.Id)
    $orders = [IO.Path]::Combine($Cluster.Exchange,'Orders',$Step.Node)
    $order = [IO.Path]::Combine($orders,"$($Step.Id).cms")
    $evidence = [IO.Path]::Combine($Cluster.Exchange,'Evidence',$Step.Node,"$($Step.Id).json")
    if ((Get-HpcDigest $order) -cne $Step.OrderSha256) { throw 'CMS order changed.' }
    $command = [ordered]@{
        Id=$Step.Id; Node=$Step.Node; Revision=$Step.Revision; OrderSha256=$Step.OrderSha256
    }
    if (![IO.File]::Exists("$stem.command")) {
        if ([IO.File]::Exists($evidence) -or [IO.File]::Exists("$stem.done")) { throw 'Unexpected previous execution.' }
        Write-HpcOnce "$stem.command" $command
    }
    Assert-HpcCommand (Read-HpcJson "$stem.command") $Step
    $committed=Get-HpcCommittedReceipt $evidence
    if (!$committed) {
        if ([IO.File]::Exists("$stem.done")) { throw 'Lost direct receipt.' }
        Send-HpcCommand ([IO.Path]::Combine($orders,'command.json')) $command
        do {
            Assert-HpcPlanTime $Plan
            if ([datetime]::UtcNow -ge $until) { throw 'Direct command timeout. Resume the same approved plan.' }
            $committed=Get-HpcCommittedReceipt $evidence
            if ($committed) { break }
            Start-Sleep -Seconds 5
        } while ($true)
    }
    Assert-HpcPlanTime $Plan
    Confirm-HpcStep $Step $committed.Path $stem Direct $Step.Id $JobIds $committed.Hash
}

function Invoke-HpcOperations {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Cluster,[Parameter(Mandatory)]$Release,
        [Parameter(Mandatory)][string]$PlanPath,[Parameter(Mandatory)][string]$PlanSha256,
        [Parameter(Mandatory)][string]$JournalRoot,
        [ValidateRange(1,100)][int]$Through,[ValidateRange(1,240)][int]$TimeoutMinutes=90,
        [switch]$ApproveRetire
    )
    Invoke-HpcRollout @PSBoundParameters
}

function Invoke-HpcRollout {
    [CmdletBinding()]
    param(
        [Parameter()]$Site,[Parameter(Mandatory)]$Cluster,[Parameter(Mandatory)]$Release,
        [Parameter()]$Packages,[Parameter(Mandatory)][string]$PlanPath,
        [Parameter(Mandatory)][string]$PlanSha256,[Parameter(Mandatory)][string]$JournalRoot,
        [ValidateRange(1,100)][int]$Through,[ValidateRange(1,240)][int]$TimeoutMinutes=90,
        [ValidateSet('Combined','Assignment','Command')][string]$StagePhase='Combined',
        [switch]$RequestPolicy,[switch]$ApproveRetire
    )
    Set-StrictMode -Version Latest
    $ErrorActionPreference='Stop'
    # A bounded invocation has one shared window including checks of the prefix.
    $deadline=if ($Through) { [datetime]::UtcNow.AddMinutes($TimeoutMinutes) }
    $plan = Read-HpcApprovedPlan $Cluster $Release $PlanPath $PlanSha256
    if ($plan.Mode -eq 'Retire' -and !$ApproveRetire) { throw 'Retirement needs explicit approval.' }
    $install = $plan.Mode -ceq 'Install'
    if ($install -and (!$Site -or !$Packages)) { throw 'Install requires site and packages.' }
    if (!$install -and ($Site -or $Packages -or $RequestPolicy)) { throw 'Use Invoke-HpcOperations without site parameters.' }
    if ($env:COMPUTERNAME -ine $Cluster.Management -or ($install -and $Site.NetbiosDomain -ine $Cluster.NetBios)) {
        throw 'Expected the approved management station and domain.'
    }
    if (!$Through) { $Through=$plan.Steps.Count }
    if ($Through -gt $plan.Steps.Count) { throw 'Step outside plan.' }
    if ($StagePhase -ne 'Combined' -and (!$install -or $plan.Steps[$Through-1].Action -cne 'Stage')) {
        throw 'Only an installation stage can be split.'
    }
    if ($install) {
        foreach ($kind in 'Setup','Management','Operations') {
            if ($Release.$kind.Revision -cne $Packages.$kind.Revision) { throw 'Package release changed.' }
        }
    }
    Assert-HpcPlanTime $plan
    Assert-HpcPublishJournal ([IO.Path]::Combine($JournalRoot,'state.json'))
    $journal = [IO.Path]::Combine($JournalRoot,$plan.Id)
    Initialize-HpcPrivateDirectory $journal
    $lock = [IO.File]::Open([IO.Path]::Combine($JournalRoot,'rollout.lock'),'OpenOrCreate','Write','None')
    try {
        $active = [IO.Path]::Combine($JournalRoot,'active.json')
        if ([IO.File]::Exists([IO.Path]::Combine($journal,'accepted.json'))) { throw 'Plan already completed.' }
        $binding = ConvertTo-Json -InputObject ([ordered]@{
            Plan=$PlanSha256; Site=$Site; Packages=$Packages; Cluster=$Cluster
        }) -Compress -Depth 9
        if (![IO.File]::Exists($active)) { Write-HpcOnce $active @{Plan=$plan.Id;Binding=$binding} }
        $saved=Read-HpcJson $active
        if ($saved.Plan -cne $plan.Id -or $saved.Binding -cne $binding) { throw 'Unfinished or changed rollout. Reconcile first.' }
        $ids=@{}
        for ($i=0; $i -lt $Through; $i++) {
            $step = $plan.Steps[$i]
            Write-Verbose "$($i+1)/$($plan.Steps.Count) $($step.Node) $($step.Action)"
            Assert-HpcPlanTime $plan
            Publish-HpcOrder $PlanPath $Cluster $step
            if ($install -and $step.Action -cin 'Stage','Setup') {
                if ($i -eq 0) { Connect-HpcSite $Site }
                Push-Location -Path ($Site.SiteCode + ':\')
                try {
                    if ($i -eq 0) {
                        foreach ($target in @($Cluster.Head)+$Cluster.Computes) { Assert-HpcTarget $Site $target }
                    }
                    $phase=if ($i+1 -eq $Through) { $StagePhase } else { 'Combined' }
                    Invoke-HpcDispatch $step $Site $Cluster $Packages $plan $journal $ids $RequestPolicy $TimeoutMinutes $deadline $phase
                } finally { Pop-Location }
            } else {
                Invoke-HpcDirectStep $step $Cluster $plan $journal $ids $TimeoutMinutes $deadline
            }
        }
        $summary = [pscustomobject]@{
            Plan=$plan.Id; Hash=$PlanSha256; Mode=$plan.Mode; Confirmed=($Through-[int]($StagePhase -ceq 'Assignment'))
            Complete=($StagePhase -cne 'Assignment' -and $Through -eq $plan.Steps.Count)
            Generation=$plan.Generation; JobIds=@($ids.Keys | Sort-Object); Checked=[datetime]::UtcNow.ToString('o')
        }
        if ($summary.Complete) {
            Write-HpcOnce ([IO.Path]::Combine($journal,'accepted.json')) $summary
            [IO.File]::Delete($active)
        }
        $summary
    } finally { $lock.Dispose() }
}
