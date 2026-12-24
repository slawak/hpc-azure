#requires -Version 7.4
# Clean up the timer and its role only after the target is gone.
[CmdletBinding(SupportsShouldProcess,ConfirmImpact='High')]
param(
    [Parameter(Mandatory)][string]$SubscriptionId,
    [Parameter(Mandatory)][string]$TenantId,
    [Parameter(Mandatory)][string]$LeaseId
)
$ErrorActionPreference='Stop'
. "$PSScriptRoot/Lease.ps1"
foreach ($id in $SubscriptionId,$TenantId,$LeaseId) { Assert-AccessGuid $id }
Connect-BootstrapAccount @{subscriptionId=$SubscriptionId;tenantId=$TenantId}
$control = "/subscriptions/$SubscriptionId/resourceGroups/rg-hpcmcmctl08-$($LeaseId.Substring(0,8))"
$group = Invoke-AdminArm GET $control '2022-09-01'
if ($group.tags['hpcRun']) { throw 'Unexpected timer for a run-specific group.' }
$ctx = Get-McmLease $SubscriptionId $TenantId $LeaseId $group.tags.hpcExpiry $group.tags.hpcGrant -Cleanup
Assert-McmGroup $group $ctx $ctx.Paths.Control
if (Invoke-AdminArm GET $ctx.Paths.Lab '2022-09-01' -Optional) {
    throw 'Keep the timer until Azure confirms the lab resource group has been deleted.'
}
$logic = Invoke-AdminArm GET $ctx.WorkflowId '2019-05-01' -Optional
if ($logic) { $null = Get-McmWatchdog $ctx }
$role = Invoke-AdminArm GET $ctx.Binding.role '2022-04-01' -Optional
if ($role) { Assert-VS50Role $role $ctx.Binding }
if (!$PSCmdlet.ShouldProcess($control,'Remove verified expiry role, workflow and empty control group')) { return }
if ($role) { Remove-AdminObject $ctx.Binding.role '2022-04-01' }
if ($logic) { Remove-AdminObject $ctx.WorkflowId '2019-05-01' }
$items = Invoke-AdminArm GET "$control/resources" '2021-04-01'
if ($items['nextLink'] -or $items.value -isnot [array] -or $items.value.Count) {
    throw 'Control group still contains resources. Inspect before retrying.'
}
Assert-McmGroup (Invoke-AdminArm GET $control '2022-09-01') $ctx $control
Remove-AdminObject $control '2022-09-01'
