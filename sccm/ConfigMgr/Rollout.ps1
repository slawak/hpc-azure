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

function Invoke-HpcDispatch {
    param($Step,$Site,$Cluster,$Packages,$Plan,$Journal,$JobIds,$RequestPolicy,$TimeoutMinutes)
    $node = $Step.Node
    $stem = [IO.Path]::Combine($Journal,$Step.Id)
    $evidence = [IO.Path]::Combine($Cluster.Exchange,'Evidence',$node,"$($Step.Id).json")
    $order = [IO.Path]::Combine($Cluster.Exchange,'Orders',$node,"$($Step.Id).cms")
    Assert-HpcPlanTime $Plan
    Assert-HpcTarget $Site $node
    $null = Test-HpcDistribution $Site $Packages.($Step.Kind)
    if ((Get-HpcDigest $order) -cne $Step.OrderSha256) { throw 'CMS order changed.' }
    $hasIntent=[IO.File]::Exists("$stem.intent")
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
    $notify = [datetime]::MinValue
    $until = [datetime]::UtcNow.AddMinutes($TimeoutMinutes)
    do {
        Assert-HpcPlanTime $Plan
        if ([datetime]::UtcNow -ge $until) { throw 'Observer timeout. Recheck the existing assignment.' }
        if (Test-HpcAssignment $Site $node $seq $dep) { break }
        if ($RequestPolicy -and [datetime]::UtcNow -ge $notify) {
            Invoke-CMClientAction -DeviceId $Site.Devices.$node.ResourceId -NotificationType RequestMachinePolicyNow | Out-Null
            $notify=[datetime]::UtcNow.AddMinutes(1)
        }
        Start-Sleep -Seconds 10
    } while ($true)
    Assert-HpcPlanTime $Plan
    $digest=Get-HpcDigest $evidence
    $receipt=Read-HpcJson $evidence
    Assert-HpcReceipt $receipt $Step $seq $dep $JobIds
    if ((Get-HpcDigest $evidence) -cne $digest) { throw 'Evidence changed during read.' }
    if (![IO.File]::Exists("$stem.done")) { Write-HpcOnce "$stem.done" @{Hash=$digest;Receipt=$receipt} }
    if ((Read-HpcJson "$stem.done").Hash -cne $digest) { throw 'Evidence differs from first acceptance.' }
}

function Invoke-HpcRollout {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Site,[Parameter(Mandatory)]$Cluster,[Parameter(Mandatory)]$Release,
        [Parameter(Mandatory)]$Packages,[Parameter(Mandatory)][string]$PlanPath,
        [Parameter(Mandatory)][string]$PlanSha256,[Parameter(Mandatory)][string]$JournalRoot,
        [ValidateRange(1,100)][int]$Through,[ValidateRange(1,240)][int]$TimeoutMinutes=90,
        [switch]$RequestPolicy,[switch]$ApproveRetire
    )
    Set-StrictMode -Version Latest
    $ErrorActionPreference='Stop'
    $plan = Read-HpcApprovedPlan $Cluster $Release $PlanPath $PlanSha256
    if ($plan.Mode -eq 'Retire' -and !$ApproveRetire) { throw 'Retirement needs explicit approval.' }
    if ($env:COMPUTERNAME -ine $Cluster.Management -or $Site.NetbiosDomain -ine $Cluster.NetBios) {
        throw 'Expected the approved management station and domain.'
    }
    if (!$Through) { $Through=$plan.Steps.Count }
    if ($Through -gt $plan.Steps.Count) { throw 'Step outside plan.' }
    foreach ($kind in 'Setup','Management','Operations') {
        if ($Release.$kind.Revision -cne $Packages.$kind.Revision) { throw 'Package release changed.' }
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
        Connect-HpcSite $Site
        $ids=@{}
        Push-Location -Path ($Site.SiteCode + ':\')
        try {
            foreach ($target in @($Cluster.Head)+$Cluster.Computes) { Assert-HpcTarget $Site $target }
            for ($i=0; $i -lt $Through; $i++) {
                $step = $plan.Steps[$i]
                Write-Verbose "$($i+1)/$($plan.Steps.Count) $($step.Node) $($step.Action)"
                Invoke-HpcDispatch $step $Site $Cluster $Packages $plan $journal $ids $RequestPolicy $TimeoutMinutes
            }
        } finally { Pop-Location }
        $summary = [pscustomobject]@{
            Plan=$plan.Id; Hash=$PlanSha256; Mode=$plan.Mode; Confirmed=$Through; Complete=($Through -eq $plan.Steps.Count)
            Generation=$plan.Generation; JobIds=@($ids.Keys | Sort-Object); Checked=[datetime]::UtcNow.ToString('o')
        }
        if ($summary.Complete) {
            Write-HpcOnce ([IO.Path]::Combine($journal,'accepted.json')) $summary
            [IO.File]::Delete($active)
        }
        $summary
    } finally { $lock.Dispose() }
}
