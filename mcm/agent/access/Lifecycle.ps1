# Run 08 operator state. Do not copy this control record into the sandbox.
function New-McmAccessRecord($TenantId,$SubscriptionId,$LeaseId,$Expiry,$TimerGrant,$MediaHash,[switch]$ManualCleanup,$Run10Tags) {
    $suffix = $LeaseId.Substring(0,8)
    $record = @{
        format=1; profile='McmStandard24'; location='swedencentral'; phase='New'
        labId="hpcmcm08-$suffix"; resourceGroupName="rg-hpcmcm08-$suffix"
        tenantId=$TenantId; subscriptionId=$SubscriptionId; lease=$LeaseId
        expiresUnix=[long]$Expiry; timerGrant=$TimerGrant; manualCleanup=[bool]$ManualCleanup
        role=[guid]::NewGuid().ToString(); grant=[guid]::NewGuid().ToString()
        marker=[guid]::NewGuid().ToString(); runId=[guid]::NewGuid().ToString('N')
        applicationId=''; clientId=''; principalId=''; mediaSha256=$MediaHash
    }
    if ($Run10Tags) {
        if ($Run10Tags['hpcRun'] -cne '10') { throw 'Expected a Run 10 lease.' }
        $record.run10 = $true
        $record.mediaUntil = [long]$Expiry - 38*3600
        $record.estimatedHourlyUsd = [decimal]$Run10Tags['hpcHourlyUsd']
        $record.remainingUsd = [decimal]$Run10Tags['hpcRemainingUsd']
    }
    $record.accessEpoch = Get-McmAccessDeadline $record
    $record
}

function Get-McmManualContext($Record) {
    $sub = "/subscriptions/$($Record.subscriptionId)"
    @{
        Paths=@{
            Lab="$sub/resourceGroups/$($Record.resourceGroupName)"
            Probe="$sub/resourceGroups/rg-hpc-test-probe"
            Subscription=$sub
            Marker=@{
                purpose='McmStandard24'; hpcLab=$Record.labId; hpcLease=$Record.lease
                hpcExpiry=[string]$Record.accessEpoch; hpcCleanup='Manual'
            }
        }
    }
}

function Assert-McmProbeGroup($Context) {
    $probe = Invoke-AdminArm GET $Context.Paths.Probe '2022-09-01'
    if ($probe.id -ine $Context.Paths.Probe -or $probe.properties.provisioningState -ne 'Succeeded') {
        throw 'Check the existing rg-hpc-test-probe boundary group.'
    }
}

function Initialize-McmManualGroup($Record,$Context,$Paths,[switch]$Preview) {
    if (!$Record['manualCleanup'] -or $Record.phase -ne 'New') { throw 'Expected a new manual lab.' }
    Assert-McmProbeGroup $Context
    foreach ($provider in 'Microsoft.Compute','Microsoft.Network') {
        $entry = Invoke-AdminArm GET "$($Context.Paths.Subscription)/providers/$provider" '2021-04-01'
        if ($entry.registrationState -ne 'Registered') { throw "Register $provider first." }
    }
    $id = $Context.Paths.Lab
    $group = Invoke-AdminArm GET $id '2022-09-01' -Optional
    if ($group) {
        if (!(Test-Path -LiteralPath $Paths.Control)) { throw 'Resource group name collision.' }
        Assert-McmGroup $group $Context $id
        return
    }
    if ($Preview) { return }
    # Journal before the PUT so a lost response can be reconciled on the next Prepare.
    Save-McmControl $Record $Paths
    $null = Invoke-AdminArm PUT $id '2022-09-01' @{location=$Record.location;tags=$Context.Paths.Marker}
}

function Assert-McmAccessRecord($Record,$TenantId,$SubscriptionId,$LeaseId) {
    $suffix = $LeaseId.Substring(0,8)
    if ($Record.format -ne 1 -or $Record.profile -cne 'McmStandard24' -or
        $Record.location -cne 'swedencentral' -or $Record.lease -cne $LeaseId -or
        $Record.subscriptionId -cne $SubscriptionId -or $Record.tenantId -cne $TenantId -or
        $Record.labId -cne "hpcmcm08-$suffix" -or $Record.resourceGroupName -cne "rg-hpcmcm08-$suffix" -or
        $Record.runId -cnotmatch '\A[a-f0-9]{32}\z' -or $Record.mediaSha256 -cnotmatch '\A[A-F0-9]{64}\z' -or
        [string]$Record.expiresUnix -cnotmatch '\A\d{10}\z' -or $Record.accessEpoch -ne (Get-McmAccessDeadline $Record) -or
        $Record.phase -cnotin 'New','CreatingApp','CreatingPrincipal','Guard','Active','Revoking','Revoked','Cleaned') {
        throw 'Control record belongs to a different or invalid lease.'
    }
    $ids = @($Record.tenantId,$Record.subscriptionId,$Record.lease,$Record.grant,$Record.role,$Record.marker)
    if (!$Record['manualCleanup']) { $ids += $Record.timerGrant }
    if ($Record.principalId) { $ids += $Record.principalId }
    if ($Record.applicationId -or $Record.clientId -or $Record.principalId) {
        $ids += @($Record.applicationId,$Record.clientId)
    }
    foreach ($id in $ids) { Assert-AccessGuid $id }
    if (($ids | Sort-Object -Unique).Count -ne $ids.Count -or
        ($Record.phase -in 'Guard','Active' -and !$Record.principalId)) {
        throw 'Duplicate or missing control identifier.'
    }
    # Keep a canonical ISO string for the operator policy. The agent gets integer seconds.
    $Record.expiresUtc = [datetimeoffset]::FromUnixTimeSeconds($Record.accessEpoch).ToString('o')
}

function Assert-McmEmptyGroup($Record,$Context) {
    $resources = Invoke-AdminArm GET "$($Context.Paths.Lab)/resources" '2021-04-01'
    $known = @(Get-McmAccessIds $Record)
    if (!$Record['manualCleanup']) { $known += $Context.Binding.grant }
    if ($resources['nextLink'] -or $resources.value -isnot [array] -or
        @($resources.value | Where-Object { !$_.id -or $_.id -notin $known }).Count) {
        throw 'Lab must be empty. Inspect resources before proceeding.'
    }
}

function Assert-McmAccessLease($Record,$Context,[switch]$Empty) {
    if ($Record['manualCleanup']) {
        $group = Invoke-AdminArm GET $Context.Paths.Lab '2022-09-01'
        Assert-McmGroup $group $Context $Context.Paths.Lab
        if (!(Test-McmGroupMode $Record $group.tags)) { throw 'Unexpected timer on manual lab.' }
        Assert-McmProbeGroup $Context
        if ($Empty) { Assert-McmEmptyGroup $Record $Context }
        return
    }
    foreach ($id in $Context.Paths.Lab,$Context.Paths.Control) {
        Assert-McmGroup (Invoke-AdminArm GET $id '2022-09-01') $Context $id
    }
    if ($Empty) { Assert-McmEmptyGroup $Record $Context }
    $logic = Get-McmWatchdog $Context
    Assert-VS50Role (Invoke-AdminArm GET $Context.Binding.role '2022-04-01') $Context.Binding
    Assert-VS50Assignment (Invoke-AdminArm GET $Context.Binding.grant '2022-04-01') $Context.Plan $Context.Binding
    $list = Invoke-AdminArm GET "$($Context.Paths.Subscription)/providers/Microsoft.Authorization/roleAssignments" `
        '2022-04-01' -PrincipalFilter $Context.Plan.watchdogId
    if ($list['nextLink'] -or @($list.value).Count -ne 1) { throw 'Review timer role count and RBAC propagation.' }
    Assert-VS50Assignment $list.value[0] $Context.Plan $Context.Binding
    Assert-VS50Health $logic
}

function New-McmAgentManifest($Record,$Fingerprint) {
    $manifest = @{
        authentication='LocalCertificate'; certificateSha256=$Fingerprint
        resourceGroup=$Record.resourceGroupName; expiresUtc=$Record.accessEpoch
        accessResourceIds=@(Get-McmAccessIds $Record)
    }
    foreach ($name in 'profile','labId','lease','resourceGroupName','runId','location','tenantId','subscriptionId',
        'clientId','principalId','grant','timerGrant','expiresUnix','mediaSha256') {
        $manifest[$name] = $Record[$name]
    }
    if ($Record['manualCleanup']) { $manifest.manualCleanup = $true }
    if ($Record['run10']) {
        foreach ($name in 'run10','mediaUntil','estimatedHourlyUsd','remainingUsd') {
            $manifest[$name] = $Record[$name]
        }
    }
    Assert-McmAgentManifest $manifest
    $manifest
}

function Confirm-McmHandoff($Record,$Paths,[switch]$Publish) {
    $key = "$($Paths.Operator)/certificate.pem"
    if ($Publish -and !(Test-Path -LiteralPath $key)) { New-McmAgentKey $Record $key }
    $fingerprint = Confirm-McmAgentKey $Record $key -Publish:$Publish
    $manifest = New-McmAgentManifest $Record $fingerprint
    if ($Publish) {
        Write-LocalHpcFile $Paths.Certificate ([IO.File]::ReadAllText($key))
        Write-LocalHpcFile $Paths.Manifest ($manifest | ConvertTo-Json -Depth 6)
    }
    Assert-OperatorPrivate $Paths.Certificate
    Assert-OperatorPrivate $Paths.Manifest
    if ((Get-FileHash -LiteralPath $key).Hash -cne (Get-FileHash -LiteralPath $Paths.Certificate).Hash) {
        throw 'Handoff certificate drift.'
    }
    Assert-MatchingObject (Read-OperatorJson $Paths.Manifest) $manifest 'agent handoff'
}

function Start-McmAccess($Record,$Context,$Paths,[switch]$Audit) {
    $publish = !$Audit -and $Record.phase -in 'New','CreatingApp','CreatingPrincipal','Guard'
    if (!$publish -and $Record.phase -ne 'Active') { throw 'Access is inactive. Check the operator journal.' }
    foreach ($directory in $Paths.Handoff,$Paths.Work,$Paths.Auth) {
        $null = Get-OperatorPath $directory -OutsideGit
        Assert-OperatorPrivate $directory
    }
    Assert-McmSource -Source $Paths.Source
    if ($publish -and $Record['run10'] -and $Record.mediaUntil -lt [datetimeoffset]::UtcNow.AddHours(8).ToUnixTimeSeconds()) {
        throw 'Run 10 requires eight hours of initial media coverage before publishing.'
    }
    Assert-McmMedia -Paths $Paths -ExpiresUtc (Get-McmMediaDeadline $Record)
    if ($Record['run10'] -and $publish) { Assert-Run10Media (Read-OperatorJson $Paths.Media) $Record }
    if ((Get-FileHash -LiteralPath $Paths.Media).Hash -cne $Record.mediaSha256) {
        throw 'Media handoff changed. Reconcile approval.'
    }
    if ($publish) {
        $null = Get-McmCapacity $Record.subscriptionId -Run10:([bool]$Record['run10'])
        if ($Record.phase -eq 'New') {
            # TestProviders leaves its empty process lock after the offline test.
            # Accept that regular file only. Never reuse Terraform state or a cache.
            $unexpected = @(Get-ChildItem -LiteralPath $Paths.Work -Force | Where-Object {
                $_.Name -cne 'local-hpc.lock' -or $_.PSIsContainer -or
                ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $_.Length -ne 0
            })
            if ((Test-Path -LiteralPath $Paths.Manifest) -or (Test-Path -LiteralPath $Paths.Certificate) -or
                (Test-Path -LiteralPath "$($Paths.Operator)/certificate.pem") -or
                $unexpected.Count -or (Get-ChildItem -LiteralPath $Paths.Auth -Force)) {
                throw 'Expected an empty private work area and Azure CLI cache for a fresh lease.'
            }
            if ($Record['manualCleanup']) { Initialize-McmManualGroup $Record $Context $Paths }
        }
    }
    Assert-McmAccessLease $Record $Context -Empty:$publish
    if ($publish) {
        if ($Record.phase -eq 'New') { Save-McmControl $Record $Paths }
        Initialize-McmDirectory $Record $Paths
        New-McmGuard $Record
        # The canary and policy propagation can take time. Recheck before publishing.
        Assert-McmAccessLease $Record $Context -Empty
        if ($Record.accessEpoch -le [datetimeoffset]::UtcNow.ToUnixTimeSeconds()+900) {
            throw 'Insufficient time after propagation. Revoke the lab identity.'
        }
    }
    Assert-McmGuard $Record
    $null = Get-McmDirectoryPrincipal $Record
    Confirm-McmHandoff $Record $Paths -Publish:$publish
    if ($publish) {
        $Record.phase = 'Active'
        Save-McmControl $Record $Paths
    }
}

function Remove-Run10Handoff($Record,$Paths) {
    $module=Join-Path $Paths.Handoff 'Run10.psm1'
    $approval=Join-Path $Paths.Handoff 'run10.json'
    if (!(Test-Path -LiteralPath $approval) -and !(Test-Path -LiteralPath $module)) { return }
    Assert-OperatorPrivate $Paths.Handoff
    foreach ($file in $module,$approval) {
        $null=Get-OperatorPath $file -OutsideGit
        Assert-OperatorPrivate $file
        if ((Get-Item -Force -LiteralPath $file).PSIsContainer) { throw 'Unexpected Run 10 handoff directory.' }
    }
    $a=Read-OperatorJson $approval
    if (!$Record['run10'] -or $a.runId -cne $Record.runId -or $a.labId -cne $Record.labId -or
        $a.moduleSha256 -cnotmatch '^[A-F0-9]{64}\z' -or
        (Get-FileHash -LiteralPath $module).Hash -cne $a.moduleSha256) {
        throw 'Foreign or modified Run 10 handoff.'
    }
    # Keep the reviewed pair together in private operator storage, outside the sandbox.
    $archive=Join-Path $Paths.Operator "run10-$($Record.runId)"
    New-OperatorDirectory $archive
    [IO.File]::Move($module,"$archive/Run10.psm1")
    try { [IO.File]::Move($approval,"$archive/run10.json") }
    catch { [IO.File]::Move("$archive/Run10.psm1",$module); throw }
}

function Stop-McmAccess($Record,$Paths) {
    if ($Record.phase -eq 'Cleaned') { throw 'This lease has been cleaned.' }
    $Record.phase = 'Revoking'
    Save-McmControl $Record $Paths
    # Try each revocation independently. No missing media or stale policy can
    # prevent a best effort to remove both Entra objects and local keys.
    $failures = @()
    try { if ($Record.principalId) { Revoke-McmGuard $Record } }
    catch { $failures += 'role assignment' }
    try { Remove-McmDirectory $Record $Paths }
    catch { $failures += 'Entra application or service principal' }
    if ($Record['run10']) {
        try { Remove-Run10Handoff $Record $Paths }
        catch { $failures += 'Run 10 handoff (review ownership, binding and module hash)' }
    }
    foreach ($file in $Paths.Manifest,$Paths.Certificate,"$($Paths.Operator)/certificate.pem",$Paths.Media,
        "$($Paths.Operator)/renewal.pem","$($Paths.Operator)/renewal.json") {
        try {
            if (Test-Path -LiteralPath $file) {
                $null = Get-OperatorPath $file -OutsideGit
                Assert-OperatorPrivate (Split-Path -Parent $file)
                if ($file -ceq $Paths.Media -and (Get-FileHash -LiteralPath $file).Hash -cne $Record.mediaSha256) {
                    $failures += 'foreign media.json (review and move it aside)'
                    continue
                }
                [IO.File]::Delete($file)
            }
        } catch { $failures += 'local key or handoff' }
    }
    if ($failures.Count) { throw "Revocation incomplete. Review and retry: $($failures -join ', ')." }
    $Record.phase = 'Revoked'
    Save-McmControl $Record $Paths
}

function Remove-McmAccess($Record,$Context,$Paths) {
    if ($Record.phase -ne 'Revoked') { throw 'Revoke the MCM identity before cleanup.' }
    $lab = Invoke-AdminArm GET $Context.Paths.Lab '2022-09-01' -Optional
    if ($Record['manualCleanup']) {
        if ($lab) { throw 'Delete the lab group yourself before cleaning up the access definitions.' }
        if ($Record.principalId) { Remove-McmGuard $Record }
        $Record.phase = 'Cleaned'
        Save-McmControl $Record $Paths
        return
    }
    if ($lab) {
        Assert-McmGroup $lab $Context $Context.Paths.Lab
        Assert-McmEmptyGroup $Record $Context
        Remove-AdminObject $Context.Paths.Lab '2022-09-01'
    }
    if ($Record.principalId) { Remove-McmGuard $Record }
    if (Invoke-AdminArm GET $Context.Paths.Control '2022-09-01' -Optional) {
        & "$PSScriptRoot/../../infra/Remove-McmLease.ps1" -LeaseId $Record.lease -SubscriptionId $Record.subscriptionId `
            -TenantId $Record.tenantId -Confirm:$false
    }
    if ((Invoke-AdminArm GET $Context.Paths.Control '2022-09-01' -Optional) -or
        (Invoke-AdminArm GET $Context.Binding.role '2022-04-01' -Optional)) {
        throw 'Cleanup incomplete. Review remaining timer resources.'
    }
    $Record.phase = 'Cleaned'
    Save-McmControl $Record $Paths
}
