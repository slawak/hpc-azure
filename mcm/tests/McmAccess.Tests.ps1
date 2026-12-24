#requires -Version 7.4
# Offline-only. Real lease model and key pair, fake Graph, RBAC, CLI and ARM.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../infra/Lease.ps1"
. "$PSScriptRoot/../agent/sandbox/Sandbox.ps1"
. "$PSScriptRoot/../agent/access/Agent.ps1"
. "$PSScriptRoot/../agent/access/Directory.ps1"
. "$PSScriptRoot/../agent/access/Guard.ps1"
. "$PSScriptRoot/../agent/access/Lifecycle.ps1"
. "$PSScriptRoot/../agent/access/Renew.ps1"
. "$PSScriptRoot/Fixtures.ps1"

function Reject-McmAccess([scriptblock]$Test,$Pattern) {
    try { $null = & $Test } catch {
        if ($_.Exception.Message -like $Pattern) { return }
        throw
    }
    throw "Expected access rejection matching $Pattern."
}

$uid = [guid]::NewGuid().ToString()
$tid = [guid]::NewGuid().ToString()
$lease = [guid]::NewGuid().ToString()
$grant = [guid]::NewGuid().ToString()
$until = [datetimeoffset]::UtcNow.AddHours(2).ToUnixTimeSeconds()
$ctx = Get-McmLease $uid $tid $lease $until $grant
$plan = New-McmAccessRecord $tid $uid $lease $until $grant ('A'*64)
Assert-McmAccessRecord $plan $tid $uid $lease
Reject-McmAccess { Assert-McmAccessRecord $plan $uid $tid $lease } '*different or invalid*'
$bad = $plan.Clone()
$bad.role = $bad.grant
Reject-McmAccess { Assert-McmAccessRecord $bad $tid $uid $lease } '*Duplicate*'
$ids = $plan.Clone()
foreach ($id in 'clientId','principalId','applicationId') { $ids[$id] = [guid]::NewGuid().ToString() }
$sample = New-McmAgentManifest $ids ('B'*64)
$guardPaths = Get-McmGuardPaths $ids
if ($sample.accessResourceIds[0] -cne $guardPaths.Assignments.Group.id -or
    $sample.accessResourceIds[1] -cne $guardPaths.Guard) { throw 'Operator and agent scopes differ.' }
if ($sample.expiresUtc -ne $until-900 -or $sample.accessResourceIds.Count -ne 2) { throw 'Incorrect agent deadline or scope.' }
foreach ($key in 'runId','labId','lease','resourceGroup','grant','profile','certificateSha256','mediaSha256') {
    $changed = $sample.Clone()
    $changed[$key]='foreign'
    Reject-McmAccess { Assert-McmAgentManifest $changed } '*'
}
$changed=$sample.Clone()
$changed.expiresUtc = $until
Reject-McmAccess { Assert-McmAgentManifest $changed } '*expired*'
$changed.expiresUtc = [datetimeoffset]::UtcNow.AddMinutes(-1).ToUnixTimeSeconds()
$changed.expiresUnix = $changed.expiresUtc+900
Reject-McmAccess { Assert-McmAgentManifest $changed } '*expired*'

# No timer and the same agent role for the extended topology.
$end = [datetimeoffset]::UtcNow.AddHours(48).ToUnixTimeSeconds()
$longLease = Get-McmLease $uid $tid $lease $end $null -Run10 -ImageVersion '26100.1234.250101'
$markers = $longLease.Paths.Marker
$extended = New-McmAccessRecord $tid $uid $lease $end $null ('A'*64) -Run10Tags $markers
foreach ($id in 'clientId','principalId','applicationId') { $extended[$id] = [guid]::NewGuid().ToString() }
Assert-McmAccessRecord $extended $tid $uid $lease
$longManifest = New-McmAgentManifest $extended ('B'*64)
$copy = $longManifest | ConvertTo-Json | ConvertFrom-Json -AsHashtable
Assert-McmAgentManifest $copy
if (!(Test-McmGroupMode $copy $markers) -or (Test-McmGroupMode $sample $markers) -or
    $copy.expiresUtc -ne $end-900 -or (Get-McmMediaDeadline $copy) -ne $end-38*3600 -or
    $copy.accessResourceIds.Count -ne 2) { throw 'Unexpected Run 10 handoff.' }
$guard = Get-McmGuard $extended
if (($guard.role.properties.permissions[0].actions -join ',') -cne ((Get-McmAgentActions | Sort-Object) -join ',')) {
    throw 'The extended lease must not grant further rights.'
}
foreach ($key in 'run10','manualCleanup','mediaUntil','timerGrant','imageVersion') {
    $changed=$copy.Clone()
    $changed[$key] = if ($key -eq 'manualCleanup') { $true } else { 0 }
    Reject-McmAccess { Assert-McmAgentManifest $changed } '*Run 10*'
}
$changed=$copy.Clone()
foreach ($key in 'expiresUnix','expiresUtc','mediaUntil') { $changed[$key]+=600 }
Reject-McmAccess { Assert-McmAgentManifest $changed } '*expired*'
$markers.hpcImageVersion = 'latest'
if (Test-McmGroupMode $copy $markers) { throw 'Accepting a changed image version.' }
if ($copy.Contains('remainingUsd') -or $copy.Contains('estimatedHourlyUsd') -or $copy.timerGrant -or
    ($guard.definition | ConvertTo-Json -Depth 60) -notlike '*26100.1234.250101*') { throw 'Unexpected guard or handoff.' }
Write-Host 'PASS Run 10 fixed access and media deadlines, image pin and unchanged agent actions.'

$fake = @{
    app=$null; sp=$null; guard=$false; control=$true; lab=$true
    run=$true; excess=$false; deny='AuthorizationFailed'; denied=403; canary=$false
    revokeError=$false; wrongSp=$false; role=$false; wrongCache=$false; wrongTag=$false
    probes=0; cli=0; graphPosts=0; interruptApp=$true; interruptPrincipal=$true
}
function Invoke-McmAgentCli([string[]]$Arguments) {
    switch ($Arguments[0]) {
        login {
            if ($Arguments -notcontains '--service-principal' -or $Arguments -notcontains '--certificate' -or
                $Arguments -notcontains $paths.Certificate -or $Arguments -notcontains $handoff.clientId -or
                $Arguments -notcontains $tid -or $Arguments -contains '--password') { throw 'Wrong login arguments.' }
            $fake.cli++
        }
        account {
            switch ($Arguments[1]) {
                set { if ($Arguments -notcontains $uid) { throw 'Wrong Azure subscription.' } }
                show {
                    @{environmentName='AzureCloud'; tenantId=$tid; id=$uid; state='Enabled'
                        user=@{type=if ($fake.wrongCache) {'user'} else {'servicePrincipal'}; name=$handoff.clientId}
                    } | ConvertTo-Json
                }
                'get-access-token' { 'synthetic-only' }
                default { throw 'Unexpected CLI account command.' }
            }
        }
        default { throw 'Unexpected CLI operation.' }
    }
}
function Invoke-WebRequest {
    param($Uri,$Method,$Token,$MaximumRedirection)
    if ($Method -ne 'GET' -or $Token -isnot [securestring] -or $MaximumRedirection -ne 0) { throw 'Unsafe probe.' }
    $deniedTargets = if ($ctx.Paths['Probe']) {
        "https://management.azure.com$($ctx.Paths.Probe)?api-version=2022-09-01"
        "https://management.azure.com$($ctx.Paths.Probe)/resources?api-version=2021-04-01"
    } else {
        "https://management.azure.com$($ctx.Paths.Control)?api-version=2022-09-01"
        "https://management.azure.com$($ctx.WorkflowId)?api-version=2019-05-01"
    }
    if ($Uri -in $deniedTargets) {
        $fake.probes++
        return @{StatusCode=$fake.denied;Content=(@{error=@{code=$fake.deny}} | ConvertTo-Json)}
    }
    if ($Uri -ne "https://management.azure.com$($ctx.Paths.Lab)?api-version=2022-09-01") { throw 'Unknown probe.' }
    $tags = $ctx.Paths.Marker.Clone()
    if ($fake.wrongTag) { $tags.hpcLab='foreign' }
    @{StatusCode=200; Content=(@{id=$ctx.Paths.Lab; properties=@{provisioningState='Succeeded'}
        location='swedencentral';tags=$tags} | ConvertTo-Json)}
}
$env:ARM_SUBSCRIPTION_ID=$uid
$env:ARM_TENANT_ID=$tid
$env:ARM_CLIENT_ID=$sample.clientId
Assert-McmAgentBoundary $sample
if ($fake.probes -ne 2) { throw 'Expected two negative probes.' }
foreach ($value in 200,404,500) {
    $fake.denied=$value
    Reject-McmAccess { Assert-McmAgentBoundary $sample } '*explicit authorization*'
}
$fake.denied=403
$fake.deny='RequestDisallowedByPolicy'
Reject-McmAccess { Assert-McmAgentBoundary $sample } '*explicit authorization*'
$fake.deny='AuthorizationFailed'
$fake.wrongTag=$true
Reject-McmAccess { Assert-McmAgentBoundary $sample } '*marker drift*'
$fake.wrongTag=$false
Write-Host 'PASS isolated agent expiry, scope, positive lab read and explicit denials on both control targets'
if (!$IsLinux) { Write-Host 'SKIP WSL operator and Linux file permission tests.'; return }

function Invoke-McmGraph {
    param($Method,$Path,$Body,[switch]$Optional)
    switch -Wildcard ("$Method $Path") {
        'GET /applications[?]*' { return @{value=@($fake.app | Where-Object { $_ })} }
        'POST /applications' {
            $fake.graphPosts++
            $fake.app=$Body.Clone()
            $fake.app.id=[guid]::NewGuid().ToString()
            $fake.app.appId=[guid]::NewGuid().ToString()
            $fake.app.requiredResourceAccess=@()
            $fake.app.passwordCredentials=@()
            $fake.app.keyCredentials=@()
            if ($fake.interruptApp) {
                $fake.interruptApp=$false
                throw 'Response lost after application creation.'
            }
            return $fake.app
        }
        'GET /applications/*/federatedIdentityCredentials' { return @{value=@()} }
        'GET /applications/*' { return $fake.app }
        'PATCH /applications/*' {
            if (!$fake.guard -or $Body.keyCredentials.Count -ne 1 -or $Body.keyCredentials[0].key -like '*PRIVATE KEY*') {
                throw 'Premature or unsafe publication.'
            }
            $fake.app.keyCredentials=$Body.keyCredentials
            if ($fake['interruptKey']) {
                $fake.interruptKey=$false
                throw 'Response lost after key rotation.'
            }
            return
        }
        'DELETE /applications/*' { $fake.app=$null; return }
        'GET /servicePrincipals[?]*' { return @{value=@($fake.sp | Where-Object { $_ })} }
        'POST /servicePrincipals' {
            $fake.graphPosts++
            $fake.sp=@{id=[guid]::NewGuid().ToString(); appId=$Body.appId; servicePrincipalType='Application'
                keyCredentials=@(); passwordCredentials=@(); appOwnerOrganizationId=$tid; accountEnabled=$true}
            if ($fake.interruptPrincipal) {
                $fake.interruptPrincipal=$false
                throw 'Response lost after principal creation.'
            }
            return $fake.sp
        }
        'GET /servicePrincipals/*/memberOf' { return @{value=@()} }
        'GET /servicePrincipals/*/appRoleAssignments' { return @{value=@()} }
        'GET /servicePrincipals/*' { return $fake.sp }
        'DELETE /servicePrincipals/*' { $fake.sp=$null; return }
        default { throw "Unexpected Graph request $Method $Path." }
    }
}

function Assert-McmSource { }
function Assert-McmMedia { }
function Get-McmCapacity { }
function New-McmGuard($Record) {
    if (!$fake.canary) { throw 'Synthetic canary failed.' }
    $fake.guard=$true
}
function Assert-McmGuard($Record) { if (!$fake.guard) { throw 'Guard not ready.' } }
function Revoke-McmGuard($Record) {
    if ($fake.revokeError) { throw 'Simulated RBAC outage.' }
    $fake.guard=$false
}
function Remove-McmGuard($Record) {
    if ($fake.lab -or $fake.guard) { throw 'Guard removed too early.' }
}
function Get-McmWatchdog($Context) {
    $Context.Plan.watchdogId=$grant
    @{id=$Context.WorkflowId;properties=@{version='100'}}
}
function Assert-VS50Assignment { }
function Assert-VS50Role { }
function Invoke-AdminArm {
    param($Method,$Path,$Version,$Body,[switch]$Optional,$PrincipalFilter)
    if ($ctx.Paths['Probe']) {
        if ($fake['policy'] -and $Path -eq $fake.policy.id) {
            if ($Method -eq 'GET') { return $fake.policy }
            if ($Method -ne 'PUT') { throw 'Unexpected policy operation.' }
            $fake.policy.properties=$Body.properties
            $fake.policyWrites++
            if ($fake.interruptPolicy) {
                $fake.interruptPolicy=$false
                throw 'Response lost after policy update.'
            }
            return
        }
        if ($Method -eq 'PUT' -and $Path -eq $ctx.Paths.Lab -and !$fake.lab -and
            $Body.tags.hpcCleanup -ceq 'Manual' -and !$Body.tags.Contains('hpcGrant')) {
            if (!(Test-Path $paths.Control)) { throw 'No recovery record.' }
            $fake.lab=$true
            return
        }
        if ($Method -ne 'GET') { throw 'Unexpected write in manual mode.' }
        if ($Path -eq $ctx.Paths.Probe) { return @{id=$Path; properties=@{provisioningState='Succeeded'}} }
        if ($Path -in "$($ctx.Paths.Subscription)/providers/Microsoft.Compute","$($ctx.Paths.Subscription)/providers/Microsoft.Network") {
            return @{registrationState='Registered'}
        }
        if ($Path -eq $ctx.Paths.Lab) {
            if (!$fake.lab) { return }
            return @{id=$Path;tags=$ctx.Paths.Marker;location='swedencentral';properties=@{provisioningState='Succeeded'}}
        }
        if ($Path -ne "$($ctx.Paths.Lab)/resources") { throw 'Unexpected access outside manual lab.' }
    }
    if ($Method -ne 'GET') { throw 'Unexpected ARM operation.' }
    if (!$ctx.Paths['Probe'] -and $Path -in $ctx.Paths.Lab,$ctx.Paths.Control) {
        if (($Path -eq $ctx.Paths.Lab -and !$fake.lab) -or ($Path -eq $ctx.Paths.Control -and !$fake.control)) { return }
        return @{id=$Path;tags=$ctx.Paths.Marker;location='swedencentral';properties=@{provisioningState='Succeeded'}}
    }
    if ($Path -eq "$($ctx.Paths.Lab)/resources") {
        if ($fake.excess) { return @{value=@(@{id='foreign'})} }
        return @{value=@()}
    }
    if ($Path -eq "$($ctx.Paths.Subscription)/providers/Microsoft.Authorization/roleAssignments") { return @{value=@(@{})} }
    if ($Path -in $ctx.Binding.grant,$ctx.Binding.role) { if ($fake.control) { return @{} }; return }
    if ($Path -eq "$($ctx.WorkflowId)/runs") {
        $status=if ($fake.run) {'Succeeded'} else {'Failed'}
        return @{value=@(@{properties=@{workflow=@{id="$($ctx.WorkflowId)/versions/100"}
            status=$status;startTime=[datetimeoffset]::UtcNow.AddMinutes(-2)}})}
    }
    throw "Unexpected ARM request $Path."
}
function Remove-AdminObject($Path,$Version) {
    if ($Path -ne $ctx.Paths.Lab -or $fake.guard -or $fake.excess) { throw 'Unsafe removal.' }
    $fake.lab=$false
}

$root=[IO.Directory]::CreateTempSubdirectory('access-mcm08-').FullName
$paths=@{Operator="$root/operator";Control="$root/operator/control.json";Auth="$root/auth";Scratch=$root
    Work="$root/work"; Source="$root/source"; Handoff="$root/handoff"; Media="$root/handoff/media.json"
    Manifest="$root/handoff/agent.json";Certificate="$root/handoff/certificate.pem"}
try {
    foreach ($dir in $paths.Auth,$paths.Work,$paths.Handoff,$paths.Operator) { New-OperatorDirectory $dir }
    & {
        $ctx=$longLease
        $ctx.Paths.Marker.hpcImageVersion=$copy.imageVersion
        $env:ARM_CLIENT_ID=$copy.clientId
        $before=$fake.probes
        Assert-McmAgentBoundary $copy
        if ($fake.probes -ne $before+2) { throw 'Expected both Run 10 boundary checks.' }
        $env:ARM_CLIENT_ID=$sample.clientId
        Assert-McmAccessLease $extended $ctx -Empty
        $ctx.Paths.Marker.hpcGrant=$grant
        Reject-McmAccess { Assert-McmAccessLease $extended $ctx -Empty } '*timer grant*'
        $ctx.Paths.Marker.Remove('hpcGrant')
        $retired=$extended.Clone()
        $retired.phase='Revoked'
        $fake.excess=$true
        Reject-McmAccess { Remove-McmAccess $retired $ctx $paths } '*empty*'
        $fake.excess=$false
        Remove-McmAccess $retired $ctx $paths
        if ($retired.phase -cne 'Cleaned' -or $fake.lab) { throw 'Incomplete Run 10 cleanup.' }
        $fake.lab=$true
        [IO.File]::Delete($paths.Control)
        Write-Host 'PASS Run 10 group, both probe denials, timer rejection and empty-group cleanup.'
    }
    foreach ($number in 1,2) {
        $binding=$extended.Clone()
        $binding.runId=[guid]::NewGuid().ToString('N')
        $module="$root/handoff/Run10.psm1"
        $auth="$root/handoff/run10.json"
        Write-LocalHpcFile $module "# synthetic module $number"
        $expected=(Get-FileHash $module).Hash
        $meta=@{labId=$binding.labId;runId=$binding.runId;moduleSha256=$expected}
        Write-LocalHpcFile $auth ($meta|ConvertTo-Json)
        Reject-McmAccess { Remove-Run10Handoff $extended $paths } '*Foreign*'
        Write-LocalHpcFile $module '# changed'
        Reject-McmAccess { Remove-Run10Handoff $binding $paths } '*modified*'
        if (!(Test-Path $auth) -or !(Test-Path $module)) { throw 'Removed a foreign handoff.' }
        Write-LocalHpcFile $module "# synthetic module $number"
        Remove-Run10Handoff $binding $paths
        $dest="$root/operator/run10-$($binding.runId)"
        if ((Test-Path $auth) -or (Test-Path $module) -or (Get-FileHash "$dest/Run10.psm1").Hash -cne $expected -or
            (Read-OperatorJson "$dest/run10.json").runId -cne $binding.runId) { throw 'Unsafe Run 10 archive.' }
    }
    Write-LocalHpcFile $paths.Media '{}'
    $plan.mediaSha256=(Get-FileHash $paths.Media).Hash
    $fake.run=$false
    Reject-McmAccess { Start-McmAccess $plan $ctx $paths } '*successful run*'
    $fake.run=$true
    $fake.excess=$true
    Reject-McmAccess { Start-McmAccess $plan $ctx $paths } '*empty*'
    if ($fake.graphPosts) { throw 'Unsafe identity creation.' }
    $fake.excess=$false
    Write-LocalHpcFile "$($paths.Work)/local-hpc.lock" 'foreign'
    Reject-McmAccess { Start-McmAccess $plan $ctx $paths } '*empty private work*'
    Remove-Item -LiteralPath "$($paths.Work)/local-hpc.lock"
    $probeLock=Enter-LocalHpcLock $paths.Work
    $probeLock.Dispose()
    Reject-McmAccess { Start-McmAccess $plan $ctx $paths } '*lost after application*'
    $plan=Read-OperatorJson $paths.Control
    Assert-McmAccessRecord $plan $tid $uid $lease
    $fake.app.notes='foreign'
    Reject-McmAccess { Start-McmAccess $plan $ctx $paths } '*Ambiguous*'
    $fake.app.notes=$plan.marker
    Reject-McmAccess { Start-McmAccess $plan $ctx $paths } '*lost after principal*'
    $plan=Read-OperatorJson $paths.Control
    Assert-McmAccessRecord $plan $tid $uid $lease
    Reject-McmAccess { Start-McmAccess $plan $ctx $paths } '*canary*'
    if ((Test-Path $paths.Certificate) -or (Test-Path $paths.Manifest) -or $fake.app.keyCredentials.Count) {
        throw 'Credential published before guard.'
    }
    $fake.canary=$true
    $plan=Read-OperatorJson $paths.Control
    Assert-McmAccessRecord $plan $tid $uid $lease
    $fake.app.keyCredentials=@(@{key='foreign'})
    Reject-McmAccess { Start-McmAccess $plan $ctx $paths } '*Unexpected credential before grant*'
    if ($fake.guard) { throw 'Grant for a foreign credential.' }
    $fake.app.keyCredentials=@()
    Start-McmAccess $plan $ctx $paths
    if ($plan.phase -ne 'Active' -or $fake.graphPosts -ne 2) { throw 'Principal creation was not idempotent.' }
    $handoff=Read-OperatorJson $paths.Manifest
    $env:AZURE_CONFIG_DIR=$paths.Auth
    $env:TMPDIR=$paths.Scratch
    Connect-McmAgent $handoff $paths
    $fake.wrongCache=$true
    Reject-McmAccess { Connect-McmAgent $handoff $paths } '*Unexpected agent login*'
    $fake.wrongCache=$false
    $fake.excess=$true
    Start-McmAccess $plan $ctx $paths -Audit
    $fake.app.passwordCredentials=@('unexpected')
    Reject-McmAccess { Start-McmAccess $plan $ctx $paths -Audit } '*application settings*'
    $fake.app.passwordCredentials=@()
    $fake.app.displayName='renamed'
    Write-LocalHpcFile $paths.Media '{"foreign":true}'
    $fake.revokeError=$true
    Reject-McmAccess { Stop-McmAccess $plan $paths } '*role assignment*'
    if ($fake.app -or $fake.sp -or (Test-Path $paths.Certificate) -or (Test-Path $paths.Manifest) -or
        !(Test-Path $paths.Media) -or $plan.phase -ne 'Revoking') {
        throw 'Incomplete independent revocation.'
    }
    Write-LocalHpcFile $paths.Media '{}'
    $fake.revokeError=$false
    Stop-McmAccess $plan $paths
    if ((Test-Path $paths.Media) -or $plan.phase -ne 'Revoked') { throw 'Media handoff still active.' }
    Stop-McmAccess $plan $paths
    Reject-McmAccess { Remove-McmAccess $plan $ctx $paths } '*empty*'
    $fake.excess=$false
    # The independent lease tests cover removal of the timer. Simulate an
    # already removed control group here without calling any external scripts.
    $fake.control=$false
    Remove-McmAccess $plan $ctx $paths
    if ($fake.lab -or $plan.phase -ne 'Cleaned') { throw 'Cleanup failed.' }
    Write-Host 'PASS operator lifecycle, simulated Graph and ARM, real short-lived certificate, replay and partial revocation'

    Remove-Item -LiteralPath $paths.Control
    Write-LocalHpcFile $paths.Media '{}'
    $lease=[guid]::NewGuid().ToString()
    $until=[datetimeoffset]::UtcNow.AddHours(8).ToUnixTimeSeconds()
    $plan=New-McmAccessRecord $tid $uid $lease $until $null (Get-FileHash $paths.Media).Hash -ManualCleanup
    Assert-McmAccessRecord $plan $tid $uid $lease
    $ctx=Get-McmManualContext $plan
    Initialize-McmManualGroup $plan $ctx $paths -Preview
    if ($fake.lab -or (Test-Path $paths.Control)) { throw 'Manual preview wrote state.' }
    $fake.lab=$true
    Reject-McmAccess { Start-McmAccess $plan $ctx $paths } '*collision*'
    $fake.lab=$false
    Start-McmAccess $plan $ctx $paths
    $plan=Read-OperatorJson $paths.Control
    Assert-McmAccessRecord $plan $tid $uid $lease
    Start-McmAccess $plan $ctx $paths -Audit
    $handoff=Read-OperatorJson $paths.Manifest
    if (!$handoff.manualCleanup -or $handoff.expiresUtc -ne $until -or $handoff.timerGrant) {
        throw 'Expected full manual access window without a timer.'
    }
    $fake.probes=0
    Connect-McmAgent $handoff $paths
    if ($fake.probes -ne 2) { throw 'Missing probe group denials.' }
    $ctx.Paths.Marker.hpcGrant=$grant
    Reject-McmAccess { Assert-McmAgentBoundary $handoff } '*marker drift*'
    $ctx.Paths.Marker.Remove('hpcGrant')
    $guard=Get-McmGuard $plan
    $fake.policy=@{id=$guard.paths.Policy;properties=$guard.definition.properties}
    $fake.policyWrites=0
    $fake.tagWrites=0
    function Set-McmAccessTag($Record,$Lab) {
        if ($Lab -cne $ctx.Paths.Lab) { throw 'Wrong lab.' }
        $fake.tagWrites++
        $ctx.Paths.Marker.hpcExpiry=[string]$Record.accessEpoch
    }
    $paths.Inventory="$($paths.Work)/inventory.json"
    $inventory=New-TestInventory
    $lab=$inventory.lab.value
    $lab.subscription_id=$uid
    $lab.lab_id=$plan.labId
    $lab.resource_group=$plan.resourceGroupName
    foreach ($node in $lab.vm_names.PSObject.Properties.Name) { $lab.vm_names.$node="$($plan.labId)-$node" }
    Write-LocalHpcFile $paths.Inventory ($inventory | ConvertTo-Json -Depth 8)
    $state=@{Index=5;Binding=(Get-McmDomainBinding $lab $plan.runId);MediaSha256=$plan.mediaSha256;SqlOpen=$true}
    $workflow="$($paths.Work)/workflow.json"
    Write-LocalHpcFile $workflow ($state | ConvertTo-Json)
    Reject-McmAccess { Invoke-McmRenewal $plan $paths 540 } '*SQL grant*'
    $state.SqlOpen=$false
    Write-LocalHpcFile $workflow ($state | ConvertTo-Json)
    $before=(Get-FileHash $workflow).Hash
    Write-LocalHpcFile "$($paths.Work)/pending-CM01.json" '{}'
    Reject-McmAccess { Invoke-McmRenewal $plan $paths 540 } '*pending guest*'
    Remove-Item -LiteralPath "$($paths.Work)/pending-CM01.json"
    $preview=Invoke-McmRenewal $plan $paths 540 -Preview
    if ($preview.accessEpoch -le $plan.accessEpoch -or (Test-Path "$($paths.Operator)/renewal.pem") -or
        $fake.tagWrites -or $fake.policyWrites) { throw 'Unsafe preview.' }
    $fake.interruptKey=$true
    $fake.interruptPolicy=$true
    Reject-McmAccess { Invoke-McmRenewal $plan $paths 540 } '*lost after key rotation*'
    $intent=Read-OperatorJson "$($paths.Operator)/renewal.json"
    Reject-McmAccess { Invoke-McmRenewal $plan $paths 540 } '*lost after policy update*'
    $plan=Invoke-McmRenewal $plan $paths 540
    $renewed=Read-OperatorJson $paths.Manifest
    if ($renewed.runId -cne $handoff.runId -or $renewed.lease -cne $lease -or
        $renewed.mediaSha256 -cne $handoff.mediaSha256 -or $renewed.clientId -cne $handoff.clientId -or
        $renewed.certificateSha256 -ceq $handoff.certificateSha256 -or $renewed.expiresUtc -ne $intent.newEpoch -or
        $renewed.expiresUnix -ne $intent.newEpoch -or $plan.accessEpoch -ne $intent.newEpoch -or
        $fake.policyWrites -ne 1 -or $fake.tagWrites -ne 1 -or (Get-FileHash $workflow).Hash -cne $before -or
        (Test-Path "$($paths.Operator)/renewal.json") -or (Test-Path "$($paths.Operator)/renewal.pem")) {
        throw 'Incorrect recovery or journal drift.'
    }
    Assert-MatchingObject $fake.policy.properties.policyRule (Get-McmGuard $plan).definition.properties.policyRule 'renewed guard'
    $handoff=$renewed
    Connect-McmAgent $handoff $paths
    Write-Host 'PASS manual renewal, pending-work protection, interruption recovery and checkpoint preservation'
    Stop-McmAccess $plan $paths
    Reject-McmAccess { Remove-McmAccess $plan $ctx $paths } '*yourself*'
    if (!$fake.lab -or $plan.phase -ne 'Revoked') { throw 'Lab must survive revocation.' }
    $fake.lab=$false
    Remove-McmAccess $plan $ctx $paths
    if ($plan.phase -ne 'Cleaned') { throw 'Failed manual cleanup.' }
    Write-Host 'PASS manual group, eight-hour access, probe denials and revocation without lab deletion'
} finally { Remove-Item -Recurse -LiteralPath $root -Force }
