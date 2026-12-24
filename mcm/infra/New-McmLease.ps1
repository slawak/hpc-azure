#requires -Version 7.4
# Run 10 creates one group without an expiry identity. Standard leases include a separate timer.
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$SubscriptionId,
    [Parameter(Mandatory)][string]$TenantId,
    [switch]$Run10,
    [string]$ImageVersion,
    [string]$LeaseId,
    [ValidateRange(60,2880)][int]$LifetimeMinutes=480,
    [ValidateRange(0.01,50)][decimal]$EstimatedHourlyUsd,
    [ValidateRange(0.01,10000)][decimal]$RemainingUsd
)
$ErrorActionPreference='Stop'
. "$PSScriptRoot/Lease.ps1"
$estimate = $null
if ($Run10) {
    if ($PSBoundParameters.ContainsKey('LifetimeMinutes') -and $LifetimeMinutes -ne 2880) {
        throw 'Run 10 has a fixed 48-hour deadline.'
    }
    if ($PSBoundParameters.ContainsKey('EstimatedHourlyUsd') -or $PSBoundParameters.ContainsKey('RemainingUsd')) {
        throw 'Cost parameters are only available for the standard profile.'
    }
    if (!$PSBoundParameters.ContainsKey('LeaseId')) { $LeaseId=[guid]::NewGuid().ToString() }
    foreach ($id in $SubscriptionId,$TenantId,$LeaseId) { Assert-AccessGuid $id }
    if ($LeaseId -in $SubscriptionId,$TenantId) { throw 'Use an independent, fresh Run 10 lease ID.' }
    Connect-BootstrapAccount @{subscriptionId=$SubscriptionId;tenantId=$TenantId}
    $ImageVersion = Resolve-McmRun10Image $SubscriptionId $ImageVersion
    $null = Get-McmCapacity $SubscriptionId -Run10
    $expiry = [datetimeoffset]::UtcNow.AddHours(48).ToUnixTimeSeconds()
    $ctx = Get-McmLease $SubscriptionId $TenantId $LeaseId $expiry $null -Run10 -ImageVersion $ImageVersion
    $providers = 'Microsoft.Compute','Microsoft.Network'
} else {
    if ($PSBoundParameters.ContainsKey('LeaseId') -or $PSBoundParameters.ContainsKey('ImageVersion')) {
        throw 'LeaseId and ImageVersion apply only to Run 10.'
    }
    if ($LifetimeMinutes -gt 600 -or $RemainingUsd -gt 50) {
        throw 'The standard profile is limited to 600 minutes and USD 50.'
    }
    if ($PSBoundParameters.ContainsKey('EstimatedHourlyUsd') -xor $PSBoundParameters.ContainsKey('RemainingUsd')) {
        throw 'Supply both EstimatedHourlyUsd and RemainingUsd or omit both.'
    }
    if ($PSBoundParameters.ContainsKey('EstimatedHourlyUsd')) {
        $estimate = [math]::Ceiling(($LifetimeMinutes / 60d + 0.5d) * $EstimatedHourlyUsd * 1.10d * 100d) / 100d
        if ($estimate -gt $RemainingUsd) { throw "Estimated USD $estimate exceeds confirmed remaining credit." }
        Write-Host "Estimated USD $estimate"
    }
    $expiry = [datetimeoffset]::UtcNow.AddMinutes($LifetimeMinutes).ToUnixTimeSeconds()
    $ctx = Get-McmLease $SubscriptionId $TenantId ([guid]::NewGuid().ToString()) $expiry ([guid]::NewGuid().ToString())
    Connect-BootstrapAccount $ctx.Plan
    $null = Get-McmCapacity $SubscriptionId
    $providers = 'Microsoft.Compute','Microsoft.Network','Microsoft.Logic'
}
$paths = $ctx.Paths
foreach ($provider in $providers) {
    $record = Invoke-AdminArm GET "$($paths.Subscription)/providers/$provider" '2021-04-01'
    if ($record.registrationState -ne 'Registered') { throw "Register $provider first." }
}
if ($Run10) {
    Assert-McmProbeGroup $ctx
    if (Invoke-AdminArm GET $paths.Lab '2022-09-01' -Optional) { throw 'Resource group name collision.' }
    $policy="$($paths.Subscription)/providers/Microsoft.Authorization/policyDefinitions/hpc-mcm-$LeaseId"
    if (Invoke-AdminArm GET $policy '2023-04-01' -Optional) { throw 'Run 10 lease policy collision.' }
    $result = [pscustomobject]@{
        ResourceGroupName="rg-$($ctx.Plan.labId)"; LeaseId=$ctx.Plan.lease
        ExpiresUtc=[datetimeoffset]::FromUnixTimeSeconds($expiry); ImageVersion=$ImageVersion
        Preview=[bool]$WhatIfPreference
    }
    Write-Host "Run 10 lab $($paths.Lab), lease $($result.LeaseId), image $ImageVersion. No automatic deletion."
    if ($PSCmdlet.ShouldProcess($paths.Lab,'Create an isolated lab group with supervised agent cleanup')) {
        if (Invoke-AdminArm GET $paths.Lab '2022-09-01' -Optional) { throw 'Resource group name collision.' }
        $null = Invoke-AdminArm PUT $paths.Lab '2022-09-01' @{location=$ctx.Plan.location;tags=$paths.Marker}
        Assert-McmGroup (Invoke-AdminArm GET $paths.Lab '2022-09-01') $ctx $paths.Lab
        return $result
    }
    if ($WhatIfPreference) { return $result }
    return
}
foreach ($id in $paths.Control,$paths.Lab) {
    if (Invoke-AdminArm GET $id '2022-09-01' -Optional) { throw 'Resource group name collision.' }
}
$binding = $ctx.Binding
if (Invoke-AdminArm GET $binding.role '2022-04-01' -Optional) { throw 'Role name collision.' }
Write-Host "Lab $($paths.Lab) / Control $($paths.Control) / Role $($binding.role)"
Write-Host "Automatic lab deletion after $([datetimeoffset]::FromUnixTimeSeconds($expiry))"
if (!$PSCmdlet.ShouldProcess($paths.Lab,'Create an isolated lab and a separate timed deletion workflow')) { return }
foreach ($id in $paths.Control,$paths.Lab) {
    $null = Invoke-AdminArm PUT $id '2022-09-01' @{location=$ctx.Plan.location;tags=$paths.Marker}
    Assert-McmGroup (Invoke-AdminArm GET $id '2022-09-01') $ctx $id
}
$null = Invoke-AdminArm PUT $ctx.WorkflowId '2019-05-01' $ctx.Body
$null = Get-McmWatchdog $ctx
$null = Invoke-AdminArm PUT $binding.role '2022-04-01' $binding.body
Assert-VS50Role (Invoke-AdminArm GET $binding.role '2022-04-01') $binding
$null = Invoke-AdminArm PUT $binding.grant '2022-04-01' @{properties=@{
    principalId=$ctx.Plan.watchdogId; principalType='ServicePrincipal'; roleDefinitionId=$binding.role
}}
Assert-VS50Assignment (Invoke-AdminArm GET $binding.grant '2022-04-01') $ctx.Plan $binding
[pscustomobject]@{
    ResourceGroupName="rg-$($ctx.Plan.labId)"; ControlGroupName=$paths.Control.Split('/')[-1]
    LeaseId=$ctx.Plan.lease; RoleId=$binding.role; ExpiresUtc=[datetimeoffset]::FromUnixTimeSeconds($expiry); EstimatedUsd=$estimate
}
