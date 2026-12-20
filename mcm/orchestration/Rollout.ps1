# The ledger is administrator-only on CM01. Never reconstruct it from client files.
function Save-Run08Record {
    param([string]$Path, $Value)
    $bytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $Value -Depth 10 -Compress))
    $stream = [IO.File]::Open($Path, 'CreateNew', 'Write', 'None')
    try { $stream.Write($bytes, 0, $bytes.Length); $stream.Flush($true) }
    finally { $stream.Dispose() }
}

function Read-Run08Record {
    param([string]$Path)
    $file = [IO.FileInfo]::new($Path)
    if (!$file.Exists -or $file.Length -gt 1MB -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Missing, indirect or oversized record.'
    }
    [IO.File]::ReadAllText($Path) | ConvertFrom-Json
}

function Get-Run08Assignment {
    param($Plan, $Step, [string]$Node, $Site, [string]$Root, [int]$TimeoutMinutes)
    $id = $Step.Id
    $prefix = "$Root/Ledger/$id-$Node"
    $receiptPath = "$Root/Evidence/$Node/$($Plan.RunId)-$id.json"
    $collection = $Site.Collections.$Node
    $resource = [int]$Site.ResourceId.$Node
    Assert-Run08Collection $collection $Node $resource $Plan.RunId

    if (![IO.File]::Exists("$prefix-intent.json")) {
        if ([IO.File]::Exists($receiptPath) -or [IO.File]::Exists("$prefix-assigned.json") -or
            [IO.File]::Exists("$Root/Ledger/$id-complete.json")) {
            throw 'Unexpected previous execution. Never use an existing client receipt as authorization.'
        }
        $ts = New-Run08Sequence $Plan $Step $Site.PackageId $Node
        $now = [datetime]::UtcNow
        $intent = [pscustomobject]@{
            TaskSequenceId=$ts; CollectionId=$collection; ResourceId=$resource; Node=$Node
            StepId=$id; RunId=$Plan.RunId; Revision=$Plan.Revision
            StartedUtc=$now.ToString('o'); ExpiresUtc=$now.AddMinutes($TimeoutMinutes).ToString('o')
        }
        # A crash in this window is ambiguous. Resume can observe, never repeat, the assignment.
        Save-Run08Record "$prefix-intent.json" $intent
        Start-Run08Assignment $intent
    }
    $assignment = Read-Run08Record "$prefix-intent.json"
    if ($assignment.Node -cne $Node -or $assignment.CollectionId -cne $collection -or
        $assignment.ResourceId -ne $resource -or $assignment.StepId -cne $id -or
        $assignment.RunId -cne $Plan.RunId -or $assignment.Revision -cne $Plan.Revision) {
        throw 'Mismatched assignment intent.'
    }
    $advert = Get-Run08DeploymentId $assignment
    if (![IO.File]::Exists("$prefix-assigned.json")) {
        Save-Run08Record "$prefix-assigned.json" @{ DeploymentId=$advert }
    }
    if ((Read-Run08Record "$prefix-assigned.json").DeploymentId -cne $advert) {
        throw 'Deployment changed during this run.'
    }
    $assignment | Add-Member -NotePropertyName DeploymentId -NotePropertyValue $advert
    $assignment | Add-Member -NotePropertyName ReceiptPath -NotePropertyValue $receiptPath
    return $assignment
}

function Wait-Run08Barrier {
    param($Plan, $Step, [object[]]$Assignments, [string]$Root)
    $path = "$Root/Ledger/$($Step.Id)-complete.json"
    $completed = [IO.File]::Exists($path)
    $results = @{}
    $notifyAt = [datetime]::MinValue
    while ($results.Count -lt $Assignments.Count) {
        $now = [datetime]::UtcNow
        foreach ($assignment in $Assignments) {
            $node = $assignment.Node
            if ($results.ContainsKey($node)) { continue }
            $rows = @(Get-CimInstance -Namespace root\SMS\site_H08 -ClassName SMS_ClassicDeploymentAssetDetails `
                -Property DeploymentID,PackageID,CollectionID,DeviceID,DeviceName,StatusType `
                -Filter "DeploymentID='$($assignment.DeploymentId)'")
            if ((Test-Run08Completion $rows $assignment) -and [IO.File]::Exists($assignment.ReceiptPath)) {
                $receipt = Read-Run08Record $assignment.ReceiptPath
                Assert-Run08Receipt $receipt $Plan $Step $assignment
                $results[$node] = $receipt
                continue
            }
            if ($completed -or $now -gt ([datetimeoffset]$assignment.ExpiresUtc).UtcDateTime) {
                throw "No confirmed success for $($Step.Id) on $node. Inspect existing deployment before proceeding."
            }
            if ($now -ge $notifyAt -and (!$rows.Count -or $rows[0].StatusType -eq 4)) {
                # Notification speeds policy retrieval. It is never proof of execution.
                Invoke-CMClientAction -DeviceId $assignment.ResourceId -NotificationType RequestMachinePolicyNow | Out-Null
            }
        }
        if ($now -ge $notifyAt) { $notifyAt = $now.AddMinutes(1) }
        if ($results.Count -lt $Assignments.Count) { Start-Sleep -Seconds 10 }
    }
    Assert-Run08Results $Plan $Step $results $Root
    if ($completed) {
        $archived = Read-Run08Record $path
        foreach ($node in $Step.Nodes) {
            if ((ConvertTo-Json $archived.$node -Depth 10 -Compress) -cne
                (ConvertTo-Json $results[$node] -Depth 10 -Compress)) { throw 'Completed evidence changed.' }
        }
    } else {
        Save-Run08Record $path $results
    }
}

function Invoke-Run08Barriers {
    param($Plan, $Site, [string]$Root, [int]$TimeoutMinutes, [string]$ThroughStepId)
    foreach ($step in $Plan.Steps) {
        $complete = [IO.File]::Exists("$Root/Ledger/$($step.Id)-complete.json")
        if ((Wait-Run08Distribution $Plan $Site.PackageId) -ne $Site.SourceVersion) {
            throw 'Source version changed since the approved distribution.'
        }
        Write-Host "Checking $($step.Id) on $($step.Nodes -join ', ')"
        $assignments = foreach ($node in $step.Nodes) {
            Get-Run08Assignment $Plan $step $node $Site $Root $TimeoutMinutes
        }
        Wait-Run08Barrier $Plan $step @($assignments) $Root
        if ($step.PauseAfter -and !$complete) {
            Write-Host "Operator handoff after $($step.Id). Complete the operator action before resuming."
            return
        }
        if ($step.Id -ceq $ThroughStepId) { return }
    }
}
