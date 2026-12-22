#requires -Version 7.4
# Creates two NEW groups and one expiry identity, no agent credentials or grants.
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$SubscriptionId,
    [Parameter(Mandatory)][string]$TenantId,
    [ValidateRange(60,600)][int]$LifetimeMinutes=480,
    [ValidateRange(0.01,50)][decimal]$EstimatedHourlyUsd,
    [ValidateRange(0.01,50)][decimal]$RemainingUsd
)
$ErrorActionPreference='Stop'
. "$PSScriptRoot/Lease.ps1"
$estimate = $null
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
$paths = $ctx.Paths
Connect-BootstrapAccount $ctx.Plan
$null = Get-McmCapacity $SubscriptionId
foreach ($provider in 'Microsoft.Compute','Microsoft.Network','Microsoft.Logic') {
    $record = Invoke-AdminArm GET "$($paths.Subscription)/providers/$provider" '2021-04-01'
    if ($record.registrationState -ne 'Registered') { throw "Register $provider first." }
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
