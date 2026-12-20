# Pure gates. No site module, credentials, Windows paths or state changes here.
function Assert-Run08Plan {
    param($Plan, [hashtable]$ResourceId, [string]$Revision, [string]$ThroughStepId)
    $targets = @('CN01','CN02','HN01','SQL01')
    if ($Plan.Schema -ne 1 -or $Plan.SiteCode -cne 'H08' -or
        $Plan.RunId -cnotmatch '^[a-f0-9]{32}\z' -or $Plan.LabId -cnotmatch '^hpcmcm08-[a-f0-9]{8}\z' -or
        $Plan.Revision -cne $Revision -or $Revision -cnotmatch '^[a-f0-9]{64}\z' -or
        $Plan.Signed -isnot [bool] -or !$Plan.Steps.Count) {
        throw 'Invalid Run 08 plan, lab, site or revision.'
    }
    if ((($ResourceId.Keys | Sort-Object) -join ',') -cne ($targets -join ',')) {
        throw 'Approve precisely CN01, CN02, HN01 and SQL01.'
    }
    foreach ($node in $targets) {
        if ([string]$ResourceId[$node] -cnotmatch '^[1-9][0-9]{0,9}\z' -or [long]$ResourceId[$node] -gt 2147483647) {
            throw "Invalid ResourceID for $node."
        }
    }
    if (@($ResourceId.Values | ForEach-Object { [int]$_ } | Sort-Object -Unique).Count -ne 4) {
        throw 'ResourceIDs must be distinct.'
    }

    $seen = @()
    foreach ($step in $Plan.Steps) {
        if ($step.Id -cnotmatch '^[0-9]{2}-[a-z0-9-]{1,48}\z' -or $seen -contains $step.Id -or
            $step.Reboot -isnot [bool] -or $step.PauseAfter -isnot [bool] -or
            !$step.Nodes.Count -or @($step.Nodes | Sort-Object -Unique).Count -ne $step.Nodes.Count) {
            throw 'Invalid or duplicate step, target or phase flag.'
        }
        foreach ($node in $step.Nodes) {
            if ($node -cnotin $targets) { throw 'Target outside the four managed devices.' }
        }
        $seen += $step.Id
    }
    if ($ThroughStepId -cnotin $seen) { throw 'Unknown stop step.' }
    # The reviewed checkout, rather than a client-side file, defines legal order and roles.
    $rollback = @($Plan.Steps | Where-Object { $_.Action -eq 'Switch' -and $_.Generation -eq 'v1' }).Count -gt 0
    $retire = @($Plan.Steps | Where-Object Action -eq 'Retire').Count -gt 0
    $trusted = @(New-McmSteps -ExerciseRollback:$rollback -Retire:$retire)
    if ((ConvertTo-Json -InputObject $trusted -Depth 6 -Compress) -cne
        (ConvertTo-Json -InputObject $Plan.Steps -Depth 6 -Compress)) {
        throw 'Plan differs from the trusted site sequence.'
    }
}

function Assert-Run08Id {
    param([string]$Id)
    if ($Id -cnotmatch '^H08[A-Z0-9]{5}\z') { throw 'Invalid or external CM object ID.' }
}

function Assert-Run08Members {
    param([object[]]$Members, [string]$Node, [int]$ResourceId)
    if ($Members.Count -ne 1 -or $Members[0].Name -ine $Node -or
        [int]$Members[0].ResourceID -ne $ResourceId) {
        throw "Unexpected membership in collection for $Node."
    }
}

# Use the final device-level deployment result, not a successful individual step.
# https://learn.microsoft.com/powershell/module/configurationmanager/get-cmdeploymentstatusdetails
# https://learn.microsoft.com/intune/configmgr/develop/reference/core/servers/configure/sms_classicdeploymentassetdetails-server-wmi-class
function Test-Run08Completion {
    param([object[]]$Rows, $Assignment)
    if (!$Rows.Count) { return $false }
    if ($Rows.Count -gt 1) { throw 'Multiple executions or devices for one deployment.' }
    $row = $Rows[0]
    if ($row.DeploymentID -cne $Assignment.DeploymentId -or $row.PackageID -cne $Assignment.TaskSequenceId -or
        $row.CollectionID -cne $Assignment.CollectionId -or $row.DeviceName -ine $Assignment.Node -or
        [int]$row.DeviceID -ne [int]$Assignment.ResourceId) {
        throw 'Unexpected target or task sequence in deployment status.'
    }
    switch ($row.StatusType) {
        1 { return $true }
        2 { return $false } # in progress
        4 { return $false } # not yet reported
        5 { throw 'Task sequence failed. Inspect smsts.log and reconcile before continuing.' }
        default { throw 'Unknown device-level deployment status.' }
    }
}

function Assert-Run08Receipt {
    param($Receipt, $Plan, $Step, $Assignment)
    if ($Receipt.Success -isnot [bool] -or !$Receipt.Success -or $null -eq $Receipt.Result -or
        $Receipt.StepId -cne $Step.Id -or $Receipt.Node -cne $Assignment.Node -or
        $Receipt.RunId -cne $Plan.RunId -or $Receipt.Revision -cne $Plan.Revision -or
        $Receipt.Generation -cne $Step.Generation -or $Receipt.Action -cne $Step.Action -or
        $Receipt.TaskSequenceId -cne $Assignment.TaskSequenceId -or
        $Receipt.DeploymentId -cne $Assignment.DeploymentId) {
        throw 'Foreign or failed receipt.'
    }
    $completed = ([datetimeoffset]$Receipt.CompletedUtc).UtcDateTime
    if ($completed -lt ([datetimeoffset]$Assignment.StartedUtc).UtcDateTime.AddMinutes(-1) -or
        $completed -gt ([datetimeoffset]$Assignment.ExpiresUtc).UtcDateTime.AddMinutes(1) -or
        $completed -gt [datetime]::UtcNow.AddMinutes(1)) {
        throw 'Completion outside the approved execution window.'
    }
}

function Assert-Run08Results {
    param($Plan, $Step, [hashtable]$Results, [string]$Root)
    if ($Results.Count -ne $Step.Nodes.Count) { throw 'Incomplete evidence set.' }
    foreach ($node in $Step.Nodes) {
        if (!$Results.ContainsKey($node)) { throw "No evidence from $node." }
        $r = $Results[$node].Result
        if ($Step.Action -eq 'Preflight' -and ($r.ready -isnot [bool] -or !$r.ready -or
            $r.node -cne $node -or $r.domain -cne 'hpc.test' -or $r.profile -cne 'McmStandard24')) {
            throw 'Target failed the Run 08 preflight.'
        }
        if ($Step.Action -in 'SqlInit','Verify','SqlMachine') {
            if ($r.databases -ne 7 -or $r.windows_auth -isnot [bool] -or !$r.windows_auth) {
                throw 'Expected seven catalogs with Windows authentication.'
            }
            if ($Step.Action -eq 'SqlInit') {
                if ($node -cne 'SQL01' -or $r.empty -isnot [bool] -or !$r.empty -or
                    $r.dba_revoked -isnot [bool] -or !$r.dba_revoked) {
                    throw 'Preparation or withdrawal of temporary SQL privileges not confirmed.'
                }
            } elseif ($node -cne 'HN01' -or $r.persisted -isnot [bool] -or !$r.persisted -or
                $r.machine -isnot [bool] -or $r.machine -ne ($Step.Action -eq 'SqlMachine') -or
                ($r.machine -and [int]$r.service_processes -le 0)) {
                throw 'SQL connection or identity check failed.'
            }
        }
        if ($Step.Reboot -and ($r.bootChanged -isnot [bool] -or !$r.bootChanged -or
            $r.code -notin 0,3010 -or [long]$r.boot -le [long]$r.previousBoot)) {
            throw 'Invalid boot or installer evidence.'
        }
    }
    if ($Step.Action -notin 'Probe','Revoked','Stage','Check') { return }
    $first = $Results['HN01'].Result
    $verdict = @{ Probe='CheckIssued'; Revoked='CheckRevoked'; Stage='Stage' }[$Step.Action]
    foreach ($node in 'CN01','CN02','HN01') {
        $r = $Results[$node].Result
        if ($r.thumbprint -notmatch '^[0-9a-f]{40}\z' -or $r.thumbprint -cne $first.thumbprint) {
            throw 'Cluster members reported different or invalid certificates.'
        }
        if ($verdict -and ($r.verdict -cne $verdict -or $r.ca_thumbprint -notmatch '^[0-9a-f]{40}\z' -or
            $r.ca_thumbprint -eq $r.thumbprint -or $r.ca_thumbprint -cne $first.ca_thumbprint -or
            [long]$r.crl_number -lt 1 -or $r.crl_number -ne $first.crl_number -or
            $r.selfSignedV1 -isnot [bool] -or $r.selfSignedV1 -ne $first.selfSignedV1)) {
            throw 'Different issuer, CRL, certificate mode or failed probe.'
        }
    }
    if ($Step.Action -eq 'Probe') { return }
    $probe = (Read-Run08Record "$Root/Ledger/02-probe-complete.json").HN01.Result
    if ($Step.Action -eq 'Revoked') {
        if ($first.thumbprint -cne $probe.thumbprint -or $first.ca_thumbprint -cne $probe.ca_thumbprint -or
            [long]$first.crl_number -le [long]$probe.crl_number) { throw 'No revocation of the original probe.' }
        return
    }
    $v1 = $Plan.Steps | Where-Object { $_.Action -eq 'Stage' -and $_.Generation -eq 'v1' }
    if ($Step.Action -eq 'Stage') {
        $revoked = (Read-Run08Record "$Root/Ledger/03-revoked-complete.json").HN01.Result
        if ($first.thumbprint -ceq $probe.thumbprint -or $first.ca_thumbprint -cne $probe.ca_thumbprint -or
            $first.crl_number -ne $revoked.crl_number -or $first.selfSignedV1 -ne $revoked.selfSignedV1) {
            throw 'Unapproved certificate profile.'
        }
        if ($Step.Generation -eq 'v2' -and
            $first.thumbprint -ceq (Read-Run08Record "$Root/Ledger/$($v1.Id)-complete.json").HN01.Result.thumbprint) {
            throw 'Rotation reused the first certificate.'
        }
    } else {
        $stage = $Plan.Steps | Where-Object { $_.Action -eq 'Stage' -and $_.Generation -eq $Step.Generation }
        if ($first.thumbprint -cne (Read-Run08Record "$Root/Ledger/$($stage.Id)-complete.json").HN01.Result.thumbprint) {
            throw 'Active binding differs from the staged generation.'
        }
    }
}
