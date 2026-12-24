#requires -Version 7.4
# Manual operator emergency path only. Never invoke this from a timer or the sandbox.
[CmdletBinding(SupportsShouldProcess,ConfirmImpact='High')]
param(
    [Parameter(Mandatory)][string]$SubscriptionId,
    [Parameter(Mandatory)][string]$TenantId,
    [Parameter(Mandatory)][string]$LeaseId,
    [Parameter(Mandatory)][string]$ConfirmLab
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/Lease.ps1"
. "$PSScriptRoot/../agent/terraform/CheckPlan.ps1"
foreach ($id in $SubscriptionId,$TenantId,$LeaseId) { Assert-AccessGuid $id }
if ($ConfirmLab -cne "hpcmcm08-$($LeaseId.Substring(0,8))") { throw 'Incorrect lab confirmation.' }
$groupName="rg-$ConfirmLab"
$path="/subscriptions/$SubscriptionId/resourceGroups/$groupName"
Connect-BootstrapAccount @{subscriptionId=$SubscriptionId;tenantId=$TenantId}
$group=Invoke-AdminArm GET $path '2022-09-01' -Optional
if (!$group) { Write-Host 'Run 10 group already absent.'; return }
$image=$group.tags['hpcImageVersion']
$ctx=Get-McmLease $SubscriptionId $TenantId $LeaseId $group.tags.hpcExpiry $null -Run10 -Cleanup -ImageVersion $image
$topology=Get-McmTfTopology ($ctx.Plan + @{
    resourceGroup=$groupName; profile='McmStandard24'; run10=$true; imageVersion=$image
})
function Get-EmergencyInventory {
    Assert-McmGroup (Invoke-AdminArm GET $path '2022-09-01') $ctx $path
    $items=Invoke-AdminArm GET "$path/resources" '2021-04-01'
    if ($items['nextLink'] -or $items.value -isnot [array]) { throw 'Incomplete emergency inventory.' }
    $known=@($topology.Ids.Values) + @($topology.Nodes.Values.Disk) +
        "$path/providers/Microsoft.Authorization/policyAssignments/mcm-$($LeaseId.Substring(0,8))"
    foreach ($row in $items.value) {
        if ($row.id -notin $known) { throw "Inspect unexpected resource before manual cleanup: $($row.id)" }
        $row.id
    }
}
$ids=@(Get-EmergencyInventory | Sort-Object)
foreach ($id in $ids) { Write-Host $id }
if (!$PSCmdlet.ShouldProcess($path, "Emergency removal of the Run 10 group including $($ids.Count) resources")) { return }
if ((@(Get-EmergencyInventory | Sort-Object) -join ',') -cne ($ids -join ',')) { throw 'Inventory changed during review.' }
Remove-AdminObject $path '2022-09-01'
Write-Host 'Run 10 group deletion confirmed. Complete operator access cleanup.'
