# Operator only. Hold both locks throughout a switch. Never touch the VM or Terraform state.
. "$PSScriptRoot/../../common/Plan.ps1"

function Assert-McmPaused($Record,$Paths) {
    if (!$Record['manualCleanup'] -or $Record.phase -cne 'Active') {
        throw 'Renew requires an active manual lab.'
    }
    if (Get-ChildItem -LiteralPath $Paths.Work -Force -Filter 'pending-*.json') {
        throw 'Resolve pending guest commands before renewal.'
    }
    $journal = "$($Paths.Work)/workflow.json"
    if (Test-Path -LiteralPath $journal) {
        $state = Read-OperatorJson $journal
        if ($state.SqlOpen -ne $false -or $state.MediaSha256 -cne $Record.mediaSha256) {
            throw 'Check SQL grant and media binding before renewal.'
        }
        $null = Get-OperatorPath $Paths.Inventory -OutsideGit
        $lab = ([IO.File]::ReadAllText($Paths.Inventory) | ConvertFrom-Json).lab.value
        Assert-McmInventory $lab
        if ($lab.subscription_id -ne $Record.subscriptionId -or $lab.lab_id -cne $Record.labId -or
            $state.Binding -cne (Get-McmDomainBinding $lab $Record.runId)) {
            throw 'The journal does not match the existing run and VM identities.'
        }
    }
}

# Update only this group's access tag. Preserve all unrelated resource group tags.
function Set-McmAccessTag($Record,$Lab) {
    $null = & $script:AdminCli tag update --subscription $Record.subscriptionId --resource-id $Lab `
        --operation Merge --tags "hpcExpiry=$($Record.accessEpoch)" --only-show-errors --output none
    if ($LASTEXITCODE) { throw 'Access tag update failed. Retry Renew with the same lab.' }
}

function Get-McmRenewalTargets($Old,$New) {
    $target = Get-McmGuard $New
    $ids = $target.paths
    $group = Invoke-AdminArm GET $ids.Lab '2022-09-01'
    $tagCurrent = $group.tags.hpcExpiry -ceq [string]$New.accessEpoch
    $expected = if ($tagCurrent) { $New } else { $Old }
    Assert-McmGroup $group (Get-McmManualContext $expected) $ids.Lab
    if (!(Test-McmGroupMode $New $group.tags)) { throw 'Foreign group cleanup mode.' }
    $def = Invoke-AdminArm GET $ids.Policy '2023-04-01'
    if ($def.id -ine $ids.Policy -or $def.properties.policyType -ne 'Custom' -or
        $def.properties.displayName -cne $target.definition.properties.displayName -or $def.properties.mode -ne 'All') {
        throw 'Unexpected policy definition during renewal.'
    }
    Assert-MatchingObject $def.properties.parameters $target.definition.properties.parameters 'policy parameters'
    $policyCurrent = $true
    try { Assert-MatchingObject $def.properties.policyRule $target.definition.properties.policyRule 'new policy' }
    catch {
        $prior = [datetimeoffset]::FromUnixTimeSeconds($Old.accessEpoch).UtcDateTime.ToString('o',[cultureinfo]::InvariantCulture)
        $rule = Get-McmGuardRule $Old.labId $ids.Lab $prior
        Assert-MatchingObject $def.properties.policyRule $rule 'original policy'
        $policyCurrent = $false
    }
    @{Target=$target; TagCurrent=$tagCurrent; PolicyCurrent=$policyCurrent}
}

function Set-McmRenewalDeadline($Record,[long]$Epoch) {
    $changed = @{} + $Record
    $changed.expiresUnix = $changed.accessEpoch = $Epoch
    Assert-McmAccessRecord $changed $Record.tenantId $Record.subscriptionId $Record.lease
    return $changed
}

function Invoke-McmRenewal($Record,$Paths,[int]$LifetimeMinutes,[switch]$Preview) {
    Assert-McmPaused $Record $Paths
    $pending = "$($Paths.Operator)/renewal.json"
    $key = "$($Paths.Operator)/renewal.pem"
    $currentKey = "$($Paths.Operator)/certificate.pem"
    $resume = Test-Path -LiteralPath $pending
    if (!$resume) {
        Start-McmAccess $Record (Get-McmManualContext $Record) $Paths -Audit
        $until = [datetimeoffset]::UtcNow.AddMinutes($LifetimeMinutes).ToUnixTimeSeconds()
        if ($until -le $Record.accessEpoch) { throw 'New deadline must extend existing access.' }
        $old = $Record
        $new = Set-McmRenewalDeadline $Record $until
        Assert-McmMedia $Paths $until
        $null = Get-McmRenewalTargets $old $new
        if ($Preview) { return $new }
        if (Test-Path -LiteralPath $key) { throw 'Review the unjournaled renewal key.' }
        New-McmAgentKey $new $key
        $intent = @{
            lease=$Record.lease; runId=$Record.runId; oldEpoch=$old.accessEpoch; newEpoch=$until
            keyHash=(Get-FileHash -LiteralPath $key).Hash
            oldHash=(Get-FileHash -LiteralPath $currentKey).Hash
            manifestHash=(Get-FileHash -LiteralPath $Paths.Manifest).Hash
            oldPin=(Read-OperatorJson $Paths.Manifest).certificateSha256
        }
        Write-LocalHpcFile $pending ($intent | ConvertTo-Json -Compress)
    } else {
        Assert-OperatorPrivate $pending
        $intent = Read-OperatorJson $pending
        if ($Record.lease -cne $intent.lease -or $Record.runId -cne $intent.runId -or
            $Record.accessEpoch -notin $intent.oldEpoch,$intent.newEpoch -or $intent.newEpoch -le $intent.oldEpoch) {
            throw 'Unexpected pending renewal.'
        }
        $old = Set-McmRenewalDeadline $Record $intent.oldEpoch
        $new = Set-McmRenewalDeadline $Record $intent.newEpoch
        if ($Preview) { throw 'Resume the pending renewal with the same operator arguments.' }
    }
    Assert-OperatorPrivate $key
    if ((Get-FileHash -LiteralPath $key).Hash -cne $intent.keyHash) { throw 'Staged key changed.' }
    foreach ($file in $currentKey,$Paths.Certificate) {
        Assert-OperatorPrivate $file
        if ((Get-FileHash -LiteralPath $file).Hash -cnotin $intent.oldHash,$intent.keyHash) { throw 'Unrecognized local key.' }
    }
    Assert-McmSource $Paths.Source
    Assert-McmMedia $Paths $new.accessEpoch
    if ((Get-FileHash -LiteralPath $Paths.Media).Hash -cne $new.mediaSha256) { throw 'Changed media approval.' }
    $null = Get-McmDirectoryPrincipal $new
    $app = Get-McmDirectoryApp $new
    if ($app.keyCredentials.Count -ne 1) { throw 'Expected one existing application certificate.' }
    $activePin = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
        [Convert]::FromBase64String($app.keyCredentials[0].key)))
    $cert = [Security.Cryptography.X509Certificates.X509Certificate2]::CreateFromPemFile($key)
    try {
        $pin = $cert.GetCertHashString('SHA256')
        if (!$cert.HasPrivateKey -or $cert.Subject -cne "CN=$($new.labId)" -or
            ([datetimeoffset]$cert.NotAfter).ToUnixTimeSeconds() -ne $new.accessEpoch -or
            $activePin -cnotin $intent.oldPin,$pin) { throw 'Unexpected certificate during renewal.' }
        $credential = @{
            type='AsymmetricX509Cert'; usage='Verify'; displayName=$cert.Subject
            key=[Convert]::ToBase64String($cert.RawData)
            startDateTime=$cert.NotBefore.ToUniversalTime().ToString('o')
            endDateTime=$cert.NotAfter.ToUniversalTime().ToString('o')
        }
    } finally { $cert.Dispose() }
    $manifest=Read-OperatorJson $Paths.Manifest
    if ($manifest.certificateSha256 -ceq $intent.oldPin) {
        if ((Get-FileHash -LiteralPath $Paths.Manifest).Hash -cne $intent.manifestHash) { throw 'Original handoff changed.' }
    } else {
        Assert-MatchingObject $manifest (New-McmAgentManifest $new $pin) 'renewed manifest'
    }
    $changes = Get-McmRenewalTargets $old $new
    $target = $changes.Target
    # A retry recognizes the exact staged key, tag and policy even after a lost response.
    if ($activePin -cne $pin) {
        $null = Invoke-McmGraph PATCH "/applications/$($new.applicationId)" @{keyCredentials=@($credential)}
    }
    $null = Confirm-McmAgentKey $new $key
    if (!$changes.TagCurrent) { Set-McmAccessTag $new $target.paths.Lab }
    if (!$changes.PolicyCurrent) {
        $null = Invoke-AdminArm PUT $target.paths.Policy '2023-04-01' $target.definition
    }
    $context = Get-McmManualContext $new
    Assert-McmAccessLease $new $context
    Assert-McmGuard $new
    # Publish only after all Azure readbacks agree. The work lock stays held until the final audit.
    Write-LocalHpcFile $currentKey ([IO.File]::ReadAllText($key))
    Confirm-McmHandoff $new $Paths -Publish
    Save-McmControl $new $Paths
    Start-McmAccess $new $context $Paths -Audit
    [IO.File]::Delete($pending)
    [IO.File]::Delete($key)
    return $new
}
