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
    [Parameter(Mandatory,ParameterSetName='Infra')]
    [Parameter(Mandatory,ParameterSetName='VisualStudio50')][string]$NewPrefix,
    [Parameter(Mandatory,ParameterSetName='VisualStudio50')][switch]$VisualStudio50,
    [Parameter(Mandatory,ParameterSetName='VisualStudio50')][switch]$OfferConfirmed,
    [Parameter(Mandatory,ParameterSetName='VisualStudio50')][string]$BudgetEmail,
    [Parameter(Mandatory,ParameterSetName='VisualStudio50')][ValidateRange(0.01,50)][decimal]$RemainingUsd,
    [Parameter(ParameterSetName='VisualStudio50')][ValidateRange(1,12)][decimal]$MaxRunUsd = 12,
    [Parameter(ParameterSetName='VisualStudio50')][ValidateRange(60,360)][int]$LifetimeMinutes = 360,
    [Parameter(ParameterSetName='VisualStudio50')][switch]$AllowMissingBudget,
    [Parameter(ParameterSetName='VisualStudio50')][hashtable]$NodeSizes = @{
        HN01='Standard_D4s_v5'; DC01='Standard_D2s_v5'; CN01='Standard_D2s_v5'; CN02='Standard_D2s_v5'
    },
    [Parameter(Mandatory,ParameterSetName='Infra')][string[]]$VmSizes,
    [ValidateRange(1,168)][int]$ReviewHours = 8
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Access.Model.ps1"
. "$PSScriptRoot/Operator.Common.ps1"

$isCredit = $PSCmdlet.ParameterSetName -ceq 'VisualStudio50'
$profileName = if ($isCredit) { 'Infra' } else { $PSCmdlet.ParameterSetName }
$suffix = [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(4)).ToLowerInvariant()
$labId = if ($profileName -eq 'Infra') { "$NewPrefix-$suffix" } else { $ExistingLabId }
$plan = @{
    format=1; profile=$profileName; labId=$labId; tenantId=$TenantId.ToString()
    subscriptionId=$SubscriptionId.ToString(); location=$Location; subject=$Subject
    lease=[guid]::NewGuid().ToString(); role=[guid]::NewGuid().ToString()
    vmSizes=@(); grants=@{}; vmIds=@{}; phase='Planned'; principalId=''; clientId=''
    reviewHours=$ReviewHours; reviewUtc=''; hashes=@{}
}
if ($isCredit) {
    if (!$VisualStudio50 -or !$OfferConfirmed) { throw 'Confirm the personal USD credit offer explicitly.' }
    . "$PSScriptRoot/VS50.Model.ps1"
    . "$PSScriptRoot/VS50.Preflight.ps1"
    $plan.edition = 'VisualStudio50'
    $plan.currency = 'USD'
    $plan.offerConfirmed = $true
    $plan.budgetEmail = $BudgetEmail
    $plan.allowMissingBudget = [bool]$AllowMissingBudget
    $plan.remainingUsd = $RemainingUsd
    $plan.maxRunUsd = $MaxRunUsd
    $plan.lifetimeMinutes = $LifetimeMinutes
    $plan.nodeSizes = $NodeSizes
    $plan.vmSizes = @($NodeSizes.Values | Sort-Object -Unique)
    $plan.expiresUnix = 0
    $plan.watchdogId = ''
    $plan.watchdogRoles = @{}
    foreach ($kind in 'Lab','Trust') {
        $plan.watchdogRoles[$kind] = @{role=[guid]::NewGuid().ToString(); grant=[guid]::NewGuid().ToString()}
    }
    $estimate = Get-VS50Estimate $plan
    $plan.estimatedRunUsd = $estimate.runUsd
    $plan.estimatedHourlyUsd = $estimate.hourlyUsd
} elseif ($profileName -eq 'Infra') { $plan.vmSizes = @($VmSizes | Sort-Object -Unique) }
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
    edition=$plan['edition']; estimatedRunUsd=$plan['estimatedRunUsd']; hourlyUsd=$plan['estimatedHourlyUsd']
    lifetimeMinutes=$plan['lifetimeMinutes']; subject=$Subject; controlDirectory=$path; status='Offline plan only'
}
