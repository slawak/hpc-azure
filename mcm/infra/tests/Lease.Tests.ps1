#requires -Version 7.4
# Offline-only model and quota tests. No Azure CLI, browser or tokens.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
# Changes to the two provider pins are reviewed together with the original
# module and its manifest in tests/DependencyPins.Tests.ps1.
$moduleRoot = Join-Path $PSScriptRoot '..'
$baselineRoot = Join-Path $PSScriptRoot '../../../infra'
if ((Get-FileHash "$moduleRoot/.terraform.lock.hcl").Hash -ne (Get-FileHash "$baselineRoot/.terraform.lock.hcl").Hash) {
    throw 'The Run 08 lock file differs from the reviewed baseline.'
}
foreach ($key in 'random','azurerm') {
    $pattern = '(?ms)^    ' + $key + ' = \{.*?^    \}'
    $pin = [regex]::Match((Get-Content -Raw "$moduleRoot/versions.tf"),$pattern)
    $expected = [regex]::Match((Get-Content -Raw "$baselineRoot/versions.tf"),$pattern)
    if (!$pin.Success -or $pin.Value -cne $expected.Value) { throw "Review Run 08 provider $key." }
}
. "$PSScriptRoot/../Lease.ps1"
function Expect-McmFailure([scriptblock]$Operation,[string]$Expected) {
    try { $null = & $Operation } catch {
        if ($_.Exception.Message -like $Expected) { return }
        throw
    }
    throw "Expected failure missing: $Expected"
}
$ids = @{
    SubscriptionId='11111111-2222-3333-4444-555555555555'
    TenantId='22222222-2222-3333-4444-555555555555'
    Lease='1234abcd-2222-3333-4444-555555555555'
    Grant='44444444-2222-3333-4444-555555555555'
}
$expiry = [datetimeoffset]::UtcNow.AddHours(2).ToUnixTimeSeconds()
$ctx = Get-McmLease @ids -Expiry $expiry
$lab = "/subscriptions/$($ids.SubscriptionId)/resourceGroups/rg-hpcmcm08-1234abcd"
$actions = $ctx.Body.properties.definition.actions
$url = "https://management.azure.com${lab}?api-version=2022-09-01"
$delete = $actions.ExpireLab.actions.DeleteLab
if ($actions.Count -ne 2 -or $actions.ReadLab.inputs.uri -cne $url -or
    $delete.inputs.method -ne 'DELETE' -or $delete.inputs.uri -cne $url -or
    $delete.inputs.authentication.type -ne 'ManagedServiceIdentity' -or
    $delete.operationOptions -ne 'DisableAsyncPattern' -or
    $actions.ExpireLab.expression -notlike "*$expiry*" -or
    $actions.ExpireLab.expression -notlike "*$($ids.Lease)*" -or
    $ctx.Binding.scope -ne $lab -or $ctx.Binding.body.properties.assignableScopes.Count -ne 1 -or
    $ctx.Binding.body.properties.assignableScopes[0] -ne $lab -or
    ($ctx.Binding.body.properties.permissions[0].actions -join ',') -cne
        'Microsoft.Resources/subscriptions/resourceGroups/read,Microsoft.Resources/subscriptions/resourceGroups/delete' -or
    $ctx.WorkflowId -notlike "*/resourceGroups/rg-hpcmcmctl08-1234abcd/providers/Microsoft.Logic/workflows/*") {
    throw 'Expiry must be separate, marker-bound and restricted to a single disposable resource group.'
}
$group = @{id=$lab;location='swedencentral';tags=$ctx.Paths.Marker.Clone();properties=@{provisioningState='Succeeded'}}
Assert-McmGroup $group $ctx $lab
$group.tags.hpcExpiry = '9999999999'
Expect-McmFailure { Assert-McmGroup $group $ctx $lab } '*marker mismatch*'
Expect-McmFailure { Get-McmLease @ids -Expiry 1609459200 } '*expiry*'
Expect-McmFailure { Get-McmLease @ids -Expiry ([datetimeoffset]::UtcNow.AddHours(12).ToUnixTimeSeconds()) } '*expiry*'

$skus = foreach ($name in 'Standard_D2s_v5','Standard_D4s_v5','Standard_D4as_v7') {
    $v7 = $name.EndsWith('v7')
    [pscustomobject]@{
        resourceType='virtualMachines';name=$name;locations=@('swedencentral')
        family=$(if ($v7) { 'StandardDasv7Family' } else { 'standardDSv5Family' })
        restrictions=@()
        capabilities=@(
            @{name='vCPUs';value=$name.Substring(10,1)}
            @{name='HyperVGenerations';value='V2'}
            @{name='AcceleratedNetworkingEnabled';value='True'}
            @{name='DiskControllerTypes';value=$(if ($v7) { 'NVMe' } else { 'SCSI' })}
        )
    }
}
$usage = @(
    @{name=@{value='cores'};currentValue=26;limit=50}
    @{name=@{value='standardDSv5Family'};currentValue=8;limit=20}
    @{name=@{value='standardDasv7Family'};currentValue=0;limit=12}
    @{name=@{value='virtualMachines'};currentValue=0;limit=7}
)
$later = [datetimeoffset]::UtcNow.AddHours(48).ToUnixTimeSeconds()
$extended = Get-McmLease @ids -Expiry $later -Run10
if ($extended.Paths.Marker.hpcRun -cne '10' -or
    $extended.Body.properties.definition.actions.ExpireLab.expression -notlike "*$later*" -or
    $extended.Binding.scope -cne $lab) { throw 'Incorrect Run 10 expiry.' }
Expect-McmFailure { Get-McmLease @ids -Expiry ($later+120) -Run10 } '*expiry*'
Expect-McmFailure { Get-McmLease @ids -Expiry $later } '*expiry*'
Expect-McmFailure { Test-McmQuota $skus $usage -Run10 } '*cores needs 28*'
$rows = @(Test-McmQuota $skus $usage)
if ($rows.Count -ne 4 -or ($rows | Where-Object Metric -eq 'cores').Needed -ne 24) { throw 'Incorrect inventory.' }
foreach ($row in $usage) {
    $row.limit--
    Expect-McmFailure { Test-McmQuota $skus $usage } '*needs*free*'
    $row.limit++
}
$cliUsage = @'
[
  {"name":{"value":"cores"},"currentValue":"0","limit":"40"},
  {"name":{"value":"standardDSv5Family"},"currentValue":"0","limit":"20"},
  {"name":{"value":"StandardDasv7Family"},"currentValue":"0","limit":"20"},
  {"name":{"value":"virtualMachines"},"currentValue":"0","limit":"25000"}
]
'@ | ConvertFrom-Json
$extendedQuota = @(Test-McmQuota $skus $cliUsage -Run10)
if (($extendedQuota | Where-Object Metric -eq 'cores').Needed -ne 28 -or
    ($extendedQuota | Where-Object Metric -eq 'virtualMachines').Needed -ne 9 -or
    ($extendedQuota | Where-Object Metric -eq 'standardDSv5Family').Needed -ne 16) { throw 'Wrong Run 10 quota.' }
$regional = Test-McmQuota $skus $cliUsage | Where-Object Metric -eq 'cores'
if ($regional.Limit -isnot [long] -or $regional.Limit -ne 40 -or $regional.Free -ne 40) {
    throw 'Expected numeric CLI quota counts.'
}
$cliUsage[0].currentValue = '17'
Expect-McmFailure { Test-McmQuota $skus $cliUsage } '*cores needs 24 free, found 23*'
foreach ($invalid in $null,'',' 0','0.5','-1','1e2','9223372036854775808',-1,$true,1.5) {
    $cliUsage[0].currentValue = $invalid
    Expect-McmFailure { Test-McmQuota $skus $cliUsage } '*Invalid quota for cores*'
}
'PASS numeric and string quota counts, insufficient capacity and invalid counts'
$skus[2].restrictions = @([pscustomobject]@{type='Location'})
Expect-McmFailure { Test-McmQuota $skus $usage } '*restrictions*'
$skus[2].restrictions = @([pscustomobject]@{type='Zone'})
$null = Test-McmQuota $skus $usage
$skus[2].capabilities[3].value='SCSI'
Expect-McmFailure { Test-McmQuota $skus $usage } '*capabilities*'
Expect-McmFailure { & "$PSScriptRoot/../New-McmLease.ps1" -SubscriptionId $ids.SubscriptionId -TenantId $ids.TenantId -EstimatedHourlyUsd 10 -RemainingUsd 2 -WhatIf } '*exceeds*'
'PASS McmStandard24 quota, SKU restrictions, expiry scope and budget rejection'

# Exercise the operator entry points with an in-memory ARM adapter. Never copy
# live ARM or CLI dispatch into the fixture's Access.Arm.ps1.
$temp = [IO.Directory]::CreateTempSubdirectory('hpc-mcm-watchdog-').FullName
try {
    $module = [IO.Directory]::CreateDirectory("$temp/mcm/infra").FullName
    $access = [IO.Directory]::CreateDirectory("$temp/agent/access").FullName
    foreach ($scriptName in 'New-McmLease','Test-McmCapacity','Remove-McmLease','Lease') {
        Copy-Item -LiteralPath "$PSScriptRoot/../$scriptName.ps1" -Destination $module
    }
    foreach ($scriptName in 'Access.Model','Access.Lifecycle','VS50.Watchdog') {
        Copy-Item -LiteralPath "$PSScriptRoot/../../../agent/access/$scriptName.ps1" -Destination $access
    }
    $arm = @{}
    $fixture = @{ tenant=$ids.TenantId; principal=[guid]::NewGuid().ToString(); extra=@() }
    Set-Content -LiteralPath "$access/Access.Arm.ps1" -Value @'
function Connect-BootstrapAccount($Plan) { if ($Plan.tenantId -ne $fixture.tenant) { throw 'Foreign tenant.' } }
function Remove-AdminObject($Path,$Version) { $arm.Remove($Path) }
function Invoke-AdminArm {
    param($Method,$Path,$Version,$Body,[switch]$Optional,[string]$PrincipalFilter)
    if ($Method -eq 'GET') {
        if ($Path -match '/providers/Microsoft\.[a-z]+$') { return @{registrationState='Registered'} }
        if ($Path.EndsWith('/resources')) { return @{value=$fixture.extra} }
        if ($Path.EndsWith('/roleAssignments')) {
            if ($PrincipalFilter -ne $fixture.principal) { throw 'Foreign role filter.' }
            return @{value=@($arm[$fixture.grant])}
        }
        if ($Path.EndsWith('/runs')) {
            return @{value=@(@{properties=@{
                workflow=@{id="$($fixture.workflow)/versions/1"};status='Succeeded'
                startTime=[datetimeoffset]::UtcNow
            }})}
        }
        if ($arm[$Path]) { return $arm[$Path] }
        if ($Optional) { return }
        throw "Unexpected read $Path."
    }
    if ($Method -ne 'PUT' -or $arm[$Path]) { throw "Unexpected write $Path." }
    $entry = $Body | ConvertTo-Json -Depth 50 | ConvertFrom-Json -AsHashtable
    $entry.id = $Path
    if ($Path -match '/resourceGroups/[^/]+$') { $entry.properties=@{provisioningState='Succeeded'} }
    if ($Path -match '/roleAssignments/') {
        $entry.properties.scope = $Path.Split('/providers/Microsoft.Authorization/roleAssignments/')[0]
        $fixture.grant = $Path
    }
    if ($Path -match '/workflows/') {
        $entry.identity.principalId=$fixture.principal
        $entry.identity.tenantId=$fixture.tenant
        $entry.properties.provisioningState='Succeeded'
        $entry.properties.version='1'
        $fixture.workflow = $Path
    }
    $arm[$Path]=$entry
}
'@
    Add-Content -LiteralPath "$module/Lease.ps1" -Value 'function Get-McmCapacity($SubscriptionId) { return "offline" }'
    $account = @{SubscriptionId=$ids.SubscriptionId; TenantId=$ids.TenantId}
    Expect-McmFailure { & "$module/New-McmLease.ps1" @account -RemainingUsd 40 -WhatIf } '*omit both*'
    Expect-McmFailure { & "$module/New-McmLease.ps1" @account -EstimatedHourlyUsd 3 -WhatIf } '*omit both*'
    Expect-McmFailure { & "$module/New-McmLease.ps1" @account -Run10 } '*Confirm*'
    Expect-McmFailure { & "$module/New-McmLease.ps1" @account -Run10 -LifetimeMinutes 480 } '*fixed*'
    Expect-McmFailure { & "$module/New-McmLease.ps1" @account -LifetimeMinutes 601 } '*600 minutes*'
    Expect-McmFailure { & "$module/New-McmLease.ps1" @account -Run10 -EstimatedHourlyUsd 1 -RemainingUsd 50 } '*exceeds*'
    & "$module/New-McmLease.ps1" @account -LifetimeMinutes 480 -WhatIf
    if ($arm.Count) { throw 'Preview changed the lab.' }
    $leaseRecord = & "$module/New-McmLease.ps1" @account -EstimatedHourlyUsd 3 -RemainingUsd 40
    if ($arm.Count -ne 5 -or $leaseRecord.EstimatedUsd -ne 28.05d) { throw 'Unexpected lease writes or cost.' }
    $test = { & "$module/Test-McmCapacity.ps1" @account -ResourceGroupName $leaseRecord.ResourceGroupName }
    if ((& $test) -ne 'offline') { throw 'Unexpected live quota call.' }
    $fixture.extra = @(@{id='foreign'})
    Expect-McmFailure $test '*fresh empty lab*'
    $fixture.extra = @()
    $arm[$fixture.workflow].properties.state='Disabled'
    Expect-McmFailure $test '*expiry workflow*'
    $arm[$fixture.workflow].properties.state='Enabled'
    $remove = { & "$module/Remove-McmLease.ps1" @account -LeaseId $leaseRecord.LeaseId -Confirm:$false }
    Expect-McmFailure $remove '*Keep the timer*'
    if ($arm.Count -ne 5) { throw 'Premature timer deletion.' }
    $arm.Remove("/subscriptions/$($ids.SubscriptionId)/resourceGroups/$($leaseRecord.ResourceGroupName)")
    $arm.Remove($fixture.grant)
    & $remove
    if ($arm.Count) { throw 'Orphaned timer resources.' }
    $start = [datetimeoffset]::UtcNow.ToUnixTimeSeconds()
    $leaseRecord = & "$module/New-McmLease.ps1" @account -Run10 -EstimatedHourlyUsd 1.25 -RemainingUsd 100
    $tags = $arm[$fixture.workflow].tags
    if ($arm.Count -ne 5 -or $leaseRecord.EstimatedUsd -ne 66.69d -or
        $leaseRecord.ExpiresUtc.ToUnixTimeSeconds() -lt $start + 172800 -or
        $leaseRecord.ExpiresUtc.ToUnixTimeSeconds() -gt [datetimeoffset]::UtcNow.ToUnixTimeSeconds() + 172800 -or
        $tags.hpcRun -cne '10' -or $tags.hpcHourlyUsd -cne '1.25' -or $tags.hpcRemainingUsd -cne '100' -or
        (& $test) -ne 'offline') { throw 'Run 10 timer or budget binding failed.' }
    $arm.Remove("/subscriptions/$($ids.SubscriptionId)/resourceGroups/$($leaseRecord.ResourceGroupName)")
    $arm.Remove($fixture.grant)
    & $remove
    if ($arm.Count) { throw 'Orphaned Run 10 timer.' }
    'PASS Run 10 fixed deadline, quota, budget, operator timer and cleanup.'
    $start = [datetimeoffset]::UtcNow.ToUnixTimeSeconds()
    $leaseRecord = & "$module/New-McmLease.ps1" @account -LifetimeMinutes 480
    if ($arm.Count -ne 5 -or $null -ne $leaseRecord.EstimatedUsd -or
        $leaseRecord.ExpiresUtc.ToUnixTimeSeconds() -lt $start + 480*60 -or
        $leaseRecord.ExpiresUtc.ToUnixTimeSeconds() -gt [datetimeoffset]::UtcNow.ToUnixTimeSeconds() + 480*60 -or
        (& $test) -ne 'offline') { throw 'Expected an eight-hour lease and working timer without cost inputs.' }
    'PASS McmStandard24 preview and eight-hour lease without a budget'
    'PASS McmStandard24 simulated lease, verification, drift rejection and cleanup'
} finally {
    [IO.Directory]::Delete($temp,$true)
}
