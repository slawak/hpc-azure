#requires -Version 7.4
# WSL process, inside the existing sandbox lock. Site integrations are trusted
# operator code, never loaded from Work, an archive produced by a guest, or a PR.
. "$PSScriptRoot/Schedule.ps1"
. "$PSScriptRoot/TrialEvidence.ps1"
. "$PSScriptRoot/ClientTransport.ps1"
. "$PSScriptRoot/Archive.ps1"
. "$PSScriptRoot/Database.ps1"
. "$PSScriptRoot/Provision.ps1"
. "$PSScriptRoot/Checkpoint.ps1"

function Assert-Run10Budget($Manifest,[ValidateSet('10A','10B','10C','10D','10E')][string]$Phase,
    [long]$Now=[datetimeoffset]::UtcNow.ToUnixTimeSeconds(),[switch]$Step) {
    if (!$Manifest['run10'] -or $Manifest['manualCleanup'] -or
        (Get-McmLeaseLimit $Manifest) -ne 172800 -or $Manifest.expiresUtc -ne $Manifest.expiresUnix-900) {
        throw 'Require the timed Run 10 profile.'
    }
    $start=[long]$Manifest.expiresUnix-172800
    $hours=([decimal]($Now-$start))/3600
    # 6+8+6+6+8 planned upper estimates. Leave at least two hours to destroy.
    $remaining=if ($Step) { 1.5d } else { @{ '10A'=34; '10B'=28; '10C'=20; '10D'=14; '10E'=8 }[$Phase] }
    $forecast=$hours+$remaining+2
    if ($hours -lt 0 -or $forecast -gt 47.75 -or
        ($Phase -eq '10A' -and !$Step -and $Manifest.mediaUntil -lt $Now+6*3600)) {
        throw "Run 10 $Phase cannot fit in approved time or media window."
    }
    if (!$Step -and $forecast -gt 36) { Write-Warning "Run 10 $Phase uses part of the approved contingency." }
}

function Get-Run10Integration($Paths,$Manifest) {
    $file="$($Paths.Handoff)/Run10.psm1"
    $approval="$($Paths.Handoff)/run10.json"
    foreach ($path in $file,$approval) { Assert-McmReadOnlyFile $path; Assert-OperatorPrivate $path }
    $a=Read-OperatorJson $approval
    if ($a.runId -cne $Manifest.runId -or $a.labId -cne $Manifest.labId -or
        $a.moduleSha256 -cnotmatch '^[A-F0-9]{64}\z' -or
        (Get-FileHash -LiteralPath $file).Hash -cne $a.moduleSha256) { throw 'Unapproved Run 10 integration.' }
    foreach ($field in 'retireSelfSignedA','isolatedFailureTests','destroyOnExit') {
        if ($a[$field] -isnot [bool] -or !$a[$field]) { throw "Missing advance approval for $field." }
    }
    $module=Import-Module -Name $file -NoClobber -Force -PassThru -Scope Local
    foreach ($name in 'Test-Run10Dependencies','Initialize-Run10Dependencies','Invoke-Run10Trial') {
        if (!$module.ExportedFunctions.ContainsKey($name)) { throw "Missing site function $name." }
    }
    $module.ExportedFunctions
}

function Invoke-Run10Station($Context,$Payload) {
    $Payload.ApprovalSha256=$Context.Approval
    $result=Invoke-McmRemote $Context OPS01 Run10Station $Payload
    Assert-McmOk $result
    $result
}

function Save-Run10Record($Context,[string]$Name,$Data) {
    if ($Name -cnotmatch '^[A-Za-z0-9-]+\z') { throw 'Invalid result name.' }
    $dest="$($Context.Results)/$Name.json"
    $isPlan=$Name -cmatch '^Plan-([1-9]|1[0-3])\z'
    if ($isPlan) { $Data=ConvertTo-McmStableValue $Data }
    $json=$Data | ConvertTo-Json -Depth 20 -Compress -WarningAction Stop
    if (Test-Path -LiteralPath $dest) {
        # A crash can separate a completed local export from its cursor update.
        if ($isPlan -and [IO.File]::ReadAllText((Get-OperatorPath $dest)) -ceq $json) { return }
        throw 'No overwrite of an accepted result.'
    }
    Write-LocalHpcFile $dest $json
}

function Invoke-Run10Plan($Context,$Rule) {
    $number=$Rule.Number
    $steps=@{Install=16;Stage=3;Rotate=19;Rollback=19;Validate=8;Retire=14}[$Rule.Mode]
    if ($Context.Plans.Count+1 -ne $number -or
        $Context.Manifest.expiresUtc -lt [datetimeoffset]::UtcNow.AddHours($Rule.Hours+2).ToUnixTimeSeconds()) {
        throw 'Plan out of sequence or too close to teardown.'
    }
    $active=$Context.State['Current']
    if ($active) {
        if ($active.Number -ne $number -or $active.Through -lt 1 -or $active.Through -gt $steps) { throw 'Invalid dispatch cursor.' }
        $issued=$active.Approval
    } else {
        $issued=Invoke-Run10Station $Context @{Action='Issue';Number=$number}
    }
    if ($issued.Expires -le [datetimeoffset]::UtcNow.ToUnixTimeSeconds()+120 -or
        $issued.Expires -gt $Context.Manifest.expiresUtc-7200 -or $issued.Hash -cnotmatch '^[a-f0-9]{64}\z' -or $issued.Id -cnotmatch '^[a-f0-9]{32}\z' -or
        $issued.Thumbprint -notmatch '^[a-f0-9]{40}\z' -or $issued.Leaf -cnotmatch '^[a-f0-9]{64}\z' -or $issued.Steps -ne $steps -or
        @($Context.Plans | Where-Object { $_.Id -eq $issued.Id -or $_.Hash -eq $issued.Hash }).Count) {
        throw "Invalid approval for plan $number."
    }
    if ($Rule.Target -ne 'A') {
        $pki=Read-OperatorJson "$($Context.Results)/10A/LabPki.json"
        if ($pki.RunId -cne $Context.Manifest.runId -or $pki.RootSha256 -ine $Context.LabRoot -or
            $pki.Leaves[$Rule.Target] -ine $issued.Leaf) { throw 'Certificate outside the accepted lab issuance.' }
    }
    if ($Rule.Source) {
        if ($issued.Leaf -in $Context.Leaves.Values) { throw 'Reused leaf.' }
        $Context.Leaves[$Rule.Target]=$issued.Leaf
    }
    if ($issued.Leaf -cne $Context.Leaves[$Rule.Target]) { throw 'Target certificate changed.' }
    $record=[ordered]@{Id=$issued.Id;Hash=$issued.Hash;Leaf=$issued.Leaf;Thumbprint=$issued.Thumbprint;Number=$number}
    if (!$active) {
        $active=@{Number=$number;Through=1;Approval=$issued;Continue=$false}
        $Context.State.Current=$active
        Save-McmProgress $Context
    }
    # Execute one new operation per ARM request. Each re-entry checks all
    # previous receipts and the same journal before advancing.
    $Context.Run10PlanEnd=$issued.Expires
    if ($active['ArchiveRead']) {
        if ($active.Through -ne $steps -or $active.Continue -or $active.ArchiveRead.ApprovalSha256 -cne $Context.Approval) {
            throw 'Unexpected pending archive request.'
        }
        # Reconcile exactly the interrupted read, then revalidate the station
        # journal and fetch the complete checkpoint into a new private directory.
        if (Test-McmPending $Context OPS01 Run10Archive) {
            $null=Invoke-McmRemote $Context OPS01 Run10Archive $active.ArchiveRead -PollOnly
        }
        $active.Remove('ArchiveRead')
        Save-McmProgress $Context
    }
    for ($i=$active.Through;$i -le $steps;$i++) {
        Assert-Run10Budget $Context.Manifest $Rule.Phase -Step
        if (!$active.Continue) {
            $done=Invoke-Run10Station $Context @{Action='Dispatch';Number=$number;PlanSha256=$issued.Hash;Through=$i}
            if ($done.Pending -isnot [bool]) { throw 'Missing stage acknowledgement.' }
            if ($done.Pending) {
                if ($number -ne 1 -or $i -gt 3 -or $done.Confirmed -ne $i-1 -or $done.Complete -or @($done.Jobs).Count) {
                    throw 'Unexpected split dispatch.'
                }
                $active.Continue=$true
                Save-McmProgress $Context
            }
        }
        if ($active.Continue) {
            Assert-Run10Budget $Context.Manifest $Rule.Phase -Step
            $done=Invoke-Run10Station $Context @{Action='Dispatch';Number=$number;PlanSha256=$issued.Hash;Through=$i;ContinueStage=$true}
            if ($done.Pending -isnot [bool] -or $done.Pending) { throw 'Unfinished stage.' }
        }
        if ($done.Confirmed -ne $i -or $done.Complete -isnot [bool] -or $done.Complete -ne ($i -eq $steps)) {
            throw 'Unexpected plan progress.'
        }
        if ($i -lt $steps) {
            $active.Through=$i+1
            $active.Continue=$false
            Save-McmProgress $Context
        }
    }
    $Context.Remove('Run10PlanEnd')
    $expected=if ($Rule.Mode -eq 'Stage') { 0 } else { 5 }
    if (@($done.Jobs).Count -ne $expected) { throw 'Job count mismatch.' }
    foreach ($id in $done.Jobs) {
        if ($id -notmatch '^[1-9][0-9]*\z' -or !$Context.Jobs.Add([int]$id)) { throw 'Repeated job ID.' }
    }
    $record.JobIds=@($done.Jobs)
    $Context.Plans.Add($record)
    Save-Run10PlanArchive $Context $record
    Save-Run10Record $Context "Plan-$number" $record
    $Context.State.Remove('Current')
    Save-Run10Cursor $Context
}

function Save-Run10Snapshot($Context,$Phase) {
    $target="$($Context.Results)/$Phase"
    New-OperatorDirectory $target
    Copy-Run10PhaseEvidence $Context $Phase $target
    $summary=[ordered]@{
        RunId=$Context.Manifest.runId; Phase=$Phase; Time=[datetime]::UtcNow
        Devices=$Context.State.Site.Ids; StationApproval=$Context.Approval; Binding=$Context.State.Binding
        Cluster=$Context.ClusterSha256;Release=$Context.ReleaseSha256;LabRoot=$Context.LabRoot
        Plans=@($Context.Plans.ToArray()); ClientGenerations=$Context.Clients
        Jobs=@($Context.Jobs | Sort-Object); ClientTasks=$Context.ClientTasks
    }
    Write-LocalHpcFile "$target/Summary.json" ($summary|ConvertTo-Json -Depth 8)
    if ($Phase -eq '10D') {
        $options=@{
            ClusterPath="$target/Cluster.json"; ReleasePath="$target/Release.json"; JournalRoot="$target/State"
            PlanPaths=[string[]]@($Context.Plans | ForEach-Object { "$target/Plans/$($_.Id).json" })
            PlanSha256=[string[]]$Context.Plans.Hash; Extended=$true
        }
        $check=& "$PSScriptRoot/../sccm/tests/Confirm-Run10.ps1" @options
        if ($check.Nodes -ne 3 -or $check.Plans -ne 13 -or $check.Generations -ne 5 -or $check.Receipts -ne 164 -or
            $check.Reboots -ne 21 -or $check.SqlChecks -ne 9 -or $check.Jobs -ne 45 -or $check.Tasks -ne 387 -or
            $check.InstallationAssignments -ne 6 -or $check.DirectCommands -ne 161 -or
            $Context.Jobs.Count -ne 65 -or $Context.ClientTasks -ne 172 -or $Context.Clients -cne 'BCDE') {
            throw 'Regular acceptance incomplete. Fault injection prohibited.'
        }
        Assert-Run10JobSet $Context $check $target
        Write-LocalHpcFile "$target/ClusterAcceptance.json" ($check|ConvertTo-Json -Depth 10)
    }
    $hashes=Get-Run10Files $target
    Save-Run10Record $Context "Accepted-$Phase" @{runId=$Context.Manifest.runId;phase=$Phase;files=$hashes;utc=[datetime]::UtcNow}
    $pin=(Get-FileHash -LiteralPath "$($Context.Results)/Accepted-$Phase.json").Hash.ToLowerInvariant()
    $null=Wait-Run10Observer $Context $Phase $pin
    $null=Assert-Run10Snapshot $Context.Results $Phase $Context.Manifest.runId $pin
}

function Invoke-Run10PackageAcceptance($Context) {
    if ('10D' -cnotin $Context.State.Finished) { throw 'No protected baseline.' }
    foreach ($action in 'Update','Uninstall','Restore','VerifyRestore') {
        $file="$($Context.Results)/Package-$action.json"
        if ($action -cin $Context.State['PackageSteps']) {
            Assert-Run10PackageReply (Read-OperatorJson $file) $Context.Manifest.runId $action
            continue
        }
        $last=-1
        do {
            Assert-Run10Budget $Context.Manifest 10E -Step
            $result=Invoke-Run10Station $Context @{Action=$action}
            Assert-Run10PackageReply $result $Context.Manifest.runId $action -Progress
            if ($result.Assignments -le $last) { throw 'No progress in package rollout.' }
            $last=$result.Assignments
        } until ($result.Complete)
        if ([IO.File]::Exists($file)) {
            $saved=Read-OperatorJson $file
            Assert-Run10PackageReply $saved $Context.Manifest.runId $action
            if ($saved.Digest -cne $result.Digest) { throw 'Completed package evidence changed.' }
        } else { Save-Run10Record $Context "Package-$action" $result }
        if ($action -cne 'Restore') {
            $barrier=@{Update='SavePackages';Uninstall='RestorePackages';VerifyRestore='CheckBaseline'}[$action]
            $null=Wait-Run10Observer $Context $barrier
        }
        if (!$Context.State.Contains('PackageSteps')) { $Context.State.PackageSteps=@() }
        $Context.State.PackageSteps+=@($action)
        Save-McmProgress $Context
    }
}

function Invoke-Run10Phases($Context) {
    $schedule=@(Get-Run10Schedule)
    foreach ($phase in '10A','10B','10C','10D','10E') {
        if ($phase -cin $Context.State.Finished) { continue }
        $continuing=($phase -ceq '10E' -and [bool]$Context.State['PackageSteps']) -or
            ($phase -ceq '10A' -and [bool]$Context.State.Done.Count) -or [bool]$Context.State['Current']
        Assert-Run10Budget $Context.Manifest $phase -Step:$continuing
        Assert-McmAgentBoundary $Context.Manifest
        Write-Host "Starting $phase"
        switch ($phase) {
            '10A' {
                if ('Domain' -cnotin $Context.State.Done) {
                    Initialize-McmDirectory $Context
                    Complete-McmCheckpoint $Context Domain
                }
                Initialize-McmAgentSite $Context
                if ('SQL01/Run10SqlInit' -cnotin $Context.State.Done) { Initialize-Run10Databases $Context }
                Initialize-Run10Workstations $Context
            }
            '10B' {
                if ($Context.State['ServerPublication']) { break }
                $publication=Invoke-Run10Station $Context @{Action='Publish'}
                if ($publication.Digest -cnotmatch '^[a-f0-9]{64}\z') { throw 'Missing server publication digest.' }
                Save-Run10Record $Context ServerPublication @{sha256=$publication.Digest}
                $Context.State.ServerPublication=$publication.Digest
                Save-McmProgress $Context
            }
            '10C' {
                if (!$Context.State['ClientPublication']) {
                    $client=Invoke-Run10Station $Context @{Action='Client'}
                    if ($client.Digest -cnotmatch '^[a-f0-9]{64}\z') { throw 'Missing client publication digest.' }
                    Save-Run10Record $Context ClientPublication @{sha256=$client.Digest}
                    $Context.State.ClientPublication=$client.Digest
                    Save-McmProgress $Context
                }
                if (!$Context.Clients) { Invoke-Run10ClientAcceptance $Context B }
            }
            '10E' {
                Invoke-Run10PackageAcceptance $Context
                $trials=Get-Run10Trials
                foreach ($name in $trials.Keys) {
                    Assert-Run10Budget $Context.Manifest $phase -Step
                    $evidence=& $Context.Integration['Invoke-Run10Trial'] -Context $Context -Name $name
                    Confirm-Run10Trial $Context $name $evidence
                }
            }
        }
        foreach ($rule in $schedule | Where-Object Phase -eq $phase) {
            if ($rule.Number -gt $Context.Plans.Count) { Invoke-Run10Plan $Context $rule }
            if ($rule.Number -in 7,10,12 -and !$Context.Clients.Contains($rule.Target)) { Invoke-Run10ClientAcceptance $Context $rule.Target }
        }
        Save-Run10Snapshot $Context $phase
        $Context.State.Finished+=@($phase)
        Save-Run10Cursor $Context
    }
}

function Invoke-Run10Lab($Paths,$Manifest) {
    $results="$($Paths.Work)/results-10"
    $resume=[IO.Directory]::Exists($results)
    if ($resume) {
        Assert-OperatorPrivate $results
        if ([IO.File]::Exists("$results/destroyed.json") -or ![IO.File]::Exists("$($Paths.Work)/workflow.json")) {
            throw 'No deployment cursor or already destroyed. Reconcile deployment before continuing.'
        }
        Assert-Run10Budget $Manifest 10B -Step
    } else { Assert-Run10Budget $Manifest 10A }
    $integration=Get-Run10Integration $Paths $Manifest
    if (!$resume -or ![IO.File]::Exists("$results/Accepted-10A.json")) {
        Assert-McmMedia $Paths (Get-McmMediaDeadline $Manifest)
        Assert-Run10Media (Read-OperatorJson $Paths.Media) $Manifest
    }
    $preflight=& $integration['Test-Run10Dependencies'] -Manifest $Manifest -Paths $Paths
    Assert-McmOk $preflight
    $tf=@{Paths=$Paths;Manifest=$Manifest}
    if (!$resume) {
        Invoke-McmTerraform @tf -Action Plan
        New-OperatorDirectory $results
    }
    $ctx=$null
    $supervised=[IO.File]::Exists("$($Paths.Handoff)/$($Manifest.runId)-supervised.json")
    try {
        if ($resume) { Invoke-McmTerraform @tf -Action Verify }
        else { Invoke-McmTerraform @tf -Action Apply }
        $inventory=Get-Content -Raw -LiteralPath $Paths.Inventory | ConvertFrom-Json
        $lab=$inventory.lab.value
        Assert-McmInventory $lab -Run10
        if ($lab.subscription_id -ne $Manifest.subscriptionId -or $lab.lab_id -cne $Manifest.labId -or
            !$inventory.credentials.sensitive) { throw 'Wrong Run 10 inventory.' }
        $ctx=@{
            Manifest=$Manifest; Paths=$Paths; Lab=$lab; Integration=$integration; Results=$results; FixtureId=$preflight.FixtureId
            Media=Read-OperatorJson $Paths.Media; Credentials=$inventory.credentials.value
            Record="$($Paths.Work)/workflow.json"; Leaves=@{}; Clients=''; ClientTasks=0
            Jobs=[Collections.Generic.HashSet[int]]::new(); Plans=[Collections.Generic.List[object]]::new()
            State=@{Binding=Get-McmDomainBinding $lab $Manifest.runId;Run10Deadline=$Manifest.expiresUtc
                Done=@();Transport=@{};SqlOpen=$false;Site=@{};Boot=@{};Finished=@()}
        }
        if ($resume) { Restore-Run10Cursor $ctx }
        else { Save-McmProgress $ctx }
        Invoke-Run10Phases $ctx
    } finally {
        try {
            if ($ctx -and $ctx.State.SqlOpen) { Revoke-McmSql $ctx }
        } finally {
            # The supervised path reserves failure recovery and its deadline for the parent.
            if (!$supervised) {
                Assert-McmAgentBoundary $Manifest
                Invoke-McmTerraform @tf -Action Destroy
                Write-LocalHpcFile "$results/destroyed.json" (@{runId=$Manifest.runId;empty=$true;utc=[datetime]::UtcNow}|ConvertTo-Json)
            }
        }
    }
}

function Invoke-Run10ClientAcceptance($Context,[ValidateSet('B','C','D','E')]$Generation) {
    $record=$Context.Plans[-1]
    if ($record.Leaf -cne $Context.Leaves[$Generation] -or
        $record.Number -ne @{B=5;C=7;D=10;E=12}[$Generation]) { throw 'Wrong active generation for CL01.' }
    $result=Invoke-Run10ClientCheck -Context $Context -Generation $Generation -Thumbprint $record.Thumbprint
    if (!$result -or $result -is [array] -or $result.Chain -cne "Online" -or $result.SqlProbe -cne "Timeout" -or
        $result.Peer.Chain -cne 'Online' -or $result.Peer.LeafSha256 -ine $record.Leaf -or
        $result.Peer.RootSha256 -ine $Context.LabRoot -or $result.LeafSha256 -ine $record.Leaf -or $result.RunId -cne $Context.Manifest.runId -or
        $result.Client -cne 'CL01' -or $result.Head -cne 'HN01' -or $result.Generation -cne $Generation -or
        $result.Thumbprint -ine $record.Thumbprint -or $result.Denied -isnot [bool] -or !$result.Denied -or
        $result.Account -ine 'HPCLAB\hpcsubmit' -or $result.DeniedAccount -ine 'HPCLAB\hpcdenied' -or
        $result.SchedulerCode -notin -2147220981,-2147220967 -or $result.Jobs -ne 5 -or $result.Tasks -ne 43 -or
        $result.JobIds.Count -ne 5 -or $result.Reports.Count -ne 5) { throw 'Missing independent client verification.' }
    for ($i=0;$i -lt 5;$i++) {
        $job=$result.Reports[$i]
        $size=@(1,1,1,8,32)[$i]
        if ($job.State -cne 'Finished' -or $job.JobId -ne $result.JobIds[$i] -or $job.JobId -lt 1 -or
            !$Context.Jobs.Add([int]$job.JobId) -or $job.Scenario -cne @('Pinned','Pinned','Automatic','Multi','Sweep')[$i] -or
            $job.Tasks.Count -ne $size) { throw 'Invalid or reused client job.' }
        for ($j=1;$j -le $size;$j++) {
            $task=$job.Tasks[$j-1]
            if ($task.Input -ne $j -or $task.ExitCode -ne 0 -or $task.Result -ne $j*$j -or $task.Node -cnotin 'CN01','CN02' -or
                ($i -lt 2 -and $task.Node -cne @('CN01','CN02')[$i])) { throw 'Wrong task result or placement.' }
        }
        $Context.ClientTasks+=$size
    }
    Save-Run10Record $Context "Client-$Generation" $result
    $Context.Clients+=$Generation
    Save-Run10Cursor $Context
}
