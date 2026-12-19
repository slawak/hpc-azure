#requires -Version 7.4
# Offline only. Keep the output with the administrator, outside the agent checkout.
[CmdletBinding(DefaultParameterSetName='Operate')]
param(
    [Parameter(Mandatory)][guid]$TenantId,
    [Parameter(Mandatory)][guid]$SubscriptionId,
    [Parameter(Mandatory)][string]$Location,
    [Parameter(Mandatory)][string]$Subject,
    [Parameter(Mandatory)][string]$Directory,
    [Parameter(Mandatory,ParameterSetName='Operate')][string]$ExistingLabId,
    [Parameter(Mandatory,ParameterSetName='Infra')][string]$NewPrefix,
    [Parameter(Mandatory,ParameterSetName='Infra')][string[]]$VmSizes,
    [ValidateRange(1,168)][int]$ReviewHours = 8
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Access.Model.ps1"
. "$PSScriptRoot/Operator.Common.ps1"

$profileName = $PSCmdlet.ParameterSetName
$suffix = [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(4)).ToLowerInvariant()
$labId = if ($profileName -eq 'Infra') { "$NewPrefix-$suffix" } else { $ExistingLabId }
$plan = @{
    format=1; profile=$profileName; labId=$labId; tenantId=$TenantId.ToString()
    subscriptionId=$SubscriptionId.ToString(); location=$Location; subject=$Subject
    lease=[guid]::NewGuid().ToString(); role=[guid]::NewGuid().ToString()
    vmSizes=@(); grants=@{}; vmIds=@{}; phase='Planned'; principalId=''; clientId=''
    reviewHours=$ReviewHours; reviewUtc=''; hashes=@{}
}
if ($profileName -eq 'Infra') { $plan.vmSizes = @($VmSizes | Sort-Object -Unique) }
foreach ($slot in Get-LabSlots $plan) { $plan.grants[$slot] = [guid]::NewGuid().ToString() }
$plan.hashes = Get-DefinitionHashes $plan
Assert-AccessPlan $plan
$derived = Get-AccessPaths $plan
$path = Get-OperatorPath -Path $Directory -New -OutsideGit
New-OperatorDirectory $path
Assert-OperatorPrivate $path
Save-ControlFile $path $plan
# Local preview of every allowed action before any Azure login.
Write-AccessJson (Join-Path $path 'role.preview.json') (Get-RoleBody $plan $derived)
[pscustomobject]@{
    labId=$labId; profile=$profileName; group=$derived.Lab; identity=$derived.Identity
    subject=$Subject; controlDirectory=$path; status='Offline plan only'
}
