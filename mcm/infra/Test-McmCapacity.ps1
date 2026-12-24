#requires -Version 7.4
# Read-only. Run before the first plan, once RBAC and the workflow have converged.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SubscriptionId,
    [Parameter(Mandatory)][string]$TenantId,
    [Parameter(Mandatory)][ValidatePattern('^rg-hpcmcm08-[0-9a-f]{8}$')][string]$ResourceGroupName
)
$ErrorActionPreference='Stop'
. "$PSScriptRoot/Lease.ps1"
Assert-AccessGuid $SubscriptionId
Assert-AccessGuid $TenantId
Connect-BootstrapAccount @{subscriptionId=$SubscriptionId;tenantId=$TenantId}
$id = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName"
$group = Invoke-AdminArm GET $id '2022-09-01'
$tags = $group.tags
$run10 = $tags['hpcRun'] -ceq '10'
$ctx = Get-McmLease $SubscriptionId $TenantId $tags.hpcLease $tags.hpcExpiry $tags['hpcGrant'] -Run10:$run10 -ImageVersion $tags['hpcImageVersion']
if ($id -cne $ctx.Paths.Lab) { throw 'Resource group and lease do not match.' }
Assert-McmGroup $group $ctx $ctx.Paths.Lab
$items = Invoke-AdminArm GET "$id/resources" '2021-04-01'
if ($items['nextLink'] -or $items.value -isnot [array] -or $items.value.Count) { throw 'Expected a fresh empty lab.' }
if ($run10) {
    Assert-McmProbeGroup $ctx
    $null = Resolve-McmRun10Image $SubscriptionId $tags.hpcImageVersion
    Get-McmCapacity $SubscriptionId -Run10
    return
}
Assert-McmGroup (Invoke-AdminArm GET $ctx.Paths.Control '2022-09-01') $ctx $ctx.Paths.Control
$logic = Get-McmWatchdog $ctx
Assert-VS50Role (Invoke-AdminArm GET $ctx.Binding.role '2022-04-01') $ctx.Binding
Assert-VS50Assignment (Invoke-AdminArm GET $ctx.Binding.grant '2022-04-01') $ctx.Plan $ctx.Binding
$list = Invoke-AdminArm GET "$($ctx.Paths.Subscription)/providers/Microsoft.Authorization/roleAssignments" `
    '2022-04-01' -PrincipalFilter $ctx.Plan.watchdogId
if ($list['nextLink'] -or @($list.value).Count -ne 1) { throw 'Review expiry role count and RBAC propagation.' }
Assert-VS50Assignment $list.value[0] $ctx.Plan $ctx.Binding
Assert-VS50Health $logic
Get-McmCapacity $SubscriptionId -Run10:($tags['hpcRun'] -ceq '10')
