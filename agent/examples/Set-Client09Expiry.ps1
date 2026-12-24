#requires -Version 7.4
<#
.SYNOPSIS
    Optional operator timer for a local Run 09. The deadline is the original
    certificate expiry. The independent Azure workflow can delete the whole lab.
.DESCRIPTION
    Setup after Prepare, Audit before starting the agent, Remove after Cleanup.
    Use the private operator record and interactive operator login in WSL.
    See ../Client09Expiry.md for teardown and incident handling.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][ValidateSet('Setup','Audit','Remove')][string]$Action,
    [Parameter(Mandatory)][guid]$SubscriptionId,
    [Parameter(Mandatory)][guid]$TenantId,
    [Parameter(Mandatory)][string]$ConfirmLab,
    [switch]$AcknowledgeAutoDelete
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
foreach ($file in 'Operator.Common','LocalHpc.Common','Access.Model','Access.Arm','Access.Lifecycle','VS50.Watchdog') {
    . "$PSScriptRoot/../access/$file.ps1"
}

# The local lab has only hpcLab and hpcLease. Do not rewrite its tags or
# install the VS50 federation branch. All URIs and the UTC deadline are fixed.
# https://learn.microsoft.com/azure/logic-apps/authenticate-with-managed-identity
function Get-ClientTimerBody {
    $checks = @(
        "greaterOrEquals(ticks(utcNow()),ticks('$deadline'))"
        "equals(toLower(coalesce(body('ReadLab')?['id'],'')),'$($paths.Lab.ToLowerInvariant())')"
        "equals(body('ReadLab')?['tags']?['hpcLease'],'$($plan.lease)')"
        "equals(body('ReadLab')?['tags']?['hpcLab'],'$($plan.labId)')"
    )
    $actions = @{
        ReadLab=(New-VS50HttpAction GET $paths.Lab '2022-09-01')
        ExpireLab=@{
            type='If'; runAfter=@{ReadLab=@('Succeeded')}; expression="@and($($checks -join ','))"
            actions=@{DeleteLab=(New-VS50HttpAction DELETE $paths.Lab '2022-09-01')}
            else=@{actions=@{}}
        }
    }
    @{
        location=$plan.location; tags=$tags; identity=@{type='SystemAssigned'}
        properties=@{state='Enabled';definition=@{
            '$schema'='https://schema.management.azure.com/providers/Microsoft.Logic/schemas/2016-06-01/workflowdefinition.json#'
            contentVersion='1.0.0.0'; parameters=@{}; outputs=@{}; actions=$actions
            triggers=@{Clock=@{type='Recurrence';recurrence=@{frequency='Minute';interval=3}}}
        }}
    }
}

# https://learn.microsoft.com/azure/azure-resource-manager/management/delete-resource-group
function Get-ClientTimerBinding {
    $auth = 'providers/Microsoft.Authorization'
    $permissions = @('Microsoft.Resources/subscriptions/resourceGroups/read',
                     'Microsoft.Resources/subscriptions/resourceGroups/delete')
    @{
        role="$($paths.Subscription)/$auth/roleDefinitions/$($receipt.role)"
        short="/$auth/roleDefinitions/$($receipt.role)"
        grant="$($paths.Lab)/$auth/roleAssignments/$($receipt.grant)"; scope=$paths.Lab
        body=@{properties=@{
            roleName="HPC client expiry $($plan.lease)"
            description="Run 09 expiry for $($plan.labId), lease $($plan.lease)"
            type='CustomRole';assignableScopes=@($paths.Lab)
            permissions=@(@{actions=$permissions;notActions=@();dataActions=@();notDataActions=@()})
        }}
    }
}

function Assert-TimerObject($Object,$Id) {
    if ($Object.id -ne $Id -or $Object.location -ne $plan.location) { throw 'Unexpected expiry target.' }
    foreach ($key in $tags.Keys) {
        if ($Object.tags[$key] -cne $tags[$key]) { throw 'Foreign expiry owner, deadline or lease.' }
    }
}

function Save-TimerReceipt {
    Write-LocalHpcFile $filePath ($receipt | ConvertTo-Json -Depth 6)
}

if (!$IsLinux) { throw 'Use the WSL operator terminal.' }
$setup = $Action -eq 'Setup'
$remove = $Action -eq 'Remove'
if ($setup -ne [bool]$AcknowledgeAutoDelete) { throw 'Use -AcknowledgeAutoDelete with Setup only.' }
$local = Get-LocalHpcPaths
$null = Get-OperatorPath $local.Operator -OutsideGit
$lock = Enter-LocalHpcLock $local.Operator
try {
    $plan = Read-OperatorJson $local.Control
    Assert-AccessPlan $plan -ForRevocation
    if (!(Test-Client09 $plan) -or $plan.subscriptionId -ne "$SubscriptionId" -or $plan.tenantId -ne "$TenantId" -or
        $plan.labId -cne $ConfirmLab -or !$plan.principalId) { throw 'Use the exact local Run 09 operator record.' }
    $paths = Get-AccessPaths $plan
    $probe = "$($paths.Subscription)/resourceGroups/$($plan.boundaryResourceGroup)"
    if ($plan.boundaryResourceGroup -cnotmatch '\A[a-z0-9][a-z0-9-]{0,89}\z' -or
        $probe -in $paths.Lab,$paths.Control -or $paths.Lab -eq $paths.Control) {
        throw 'Require distinct control, lab and boundary groups.'
    }
    $expiry = ([datetimeoffset]$plan.expiresUtc).ToUniversalTime()
    $deadline = $expiry.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
    if ($remove) {
        if ($plan.phase -cne 'Cleaned') { throw 'Revoke the local agent and finish Cleanup first.' }
    } elseif ($plan.phase -cne 'Active' -or $expiry -le [datetimeoffset]::UtcNow -or
        $expiry -gt [datetimeoffset]::UtcNow.AddHours(8)) { throw 'Require an active, unexpired lab within eight hours.' }

    $workflow = Get-VS50WorkflowId $plan $paths
    $tags = $paths.Marker.Clone()
    $tags.hpcExpiry = [string]$expiry.ToUnixTimeSeconds()
    $tags.hpcOwner = 'Client09Expiry'
    $filePath = Join-Path $local.Operator 'expiry09.json'
    $saved = Test-Path -LiteralPath $filePath
    if ($saved) {
        $receipt = Read-OperatorJson $filePath
        if ($receipt.lab -cne $paths.Lab -or $receipt.lease -cne $plan.lease -or $receipt.tenant -cne $plan.tenantId -or
            $receipt.labId -cne $plan.labId -or $receipt.expiresUnix -ne $expiry.ToUnixTimeSeconds()) {
            throw 'Expiry receipt changed or belongs to another lab.'
        }
        foreach ($id in $receipt.role,$receipt.grant) { Assert-AccessGuid $id }
        if ($receipt.watchdogId) { Assert-AccessGuid $receipt.watchdogId }
    } elseif (!$setup) { throw 'No local expiry receipt.' }
    else {
        $receipt = @{
            lab=$paths.Lab; labId=$plan.labId; lease=$plan.lease; tenant=$plan.tenantId
            role=[guid]::NewGuid().ToString(); grant=[guid]::NewGuid().ToString()
            expiresUnix=$expiry.ToUnixTimeSeconds(); watchdogId=''
        }
    }
    $binding = Get-ClientTimerBinding
    if ($binding.role -eq $paths.Role -or $binding.grant -eq $paths.Assignments.Group.id -or
        $receipt.watchdogId -eq $plan.principalId) { throw 'Expiry identity and RBAC must be independent.' }
    if (!$PSCmdlet.ShouldProcess("$workflow for $($paths.Lab), auto-delete at $deadline", $Action)) { return }
    Connect-BootstrapAccount $plan
    $lab = Invoke-AdminArm GET $paths.Lab '2022-09-01' -Optional
    if ($remove) {
        if ($lab) { throw 'Keep expiry until the lab group is gone.' }
    } else {
        if (!$lab -or $lab.id -ne $paths.Lab -or $lab.location -ne $plan.location -or
            $lab.tags['hpcLease'] -cne $plan.lease -or $lab.tags['hpcLab'] -cne $plan.labId) {
            throw 'Missing or foreign lab group.'
        }
        $provider = Invoke-AdminArm GET "$($paths.Subscription)/providers/Microsoft.Logic" '2021-04-01'
        if ($provider.registrationState -ne 'Registered') { throw 'Register Microsoft.Logic before setup.' }
    }
    $control = Invoke-AdminArm GET $paths.Control '2022-09-01' -Optional
    if (!$saved) {
        if ($control) { throw 'A new timer requires a fresh control group.' }
        Save-TimerReceipt
    }
    if (!$control -and $setup -and !$receipt.watchdogId) {
        $null = Invoke-AdminArm PUT $paths.Control '2022-09-01' @{location=$plan.location;tags=$tags}
        $control = Invoke-AdminArm GET $paths.Control '2022-09-01'
    }
    if ($control) {
        Assert-TimerObject $control $paths.Control
        $items = Invoke-AdminArm GET "$($paths.Control)/resources" '2021-04-01'
        if ($items['nextLink'] -or @($items.value | Where-Object { $_.id -ne $workflow }).Count) {
            throw 'Unexpected resources in timer group.'
        }
    } elseif (!$remove) { throw 'Missing expiry control group.' }

    $expected = Get-ClientTimerBody
    $logic = Invoke-AdminArm GET $workflow '2019-05-01' -Optional
    if (!$logic -and $setup -and !$receipt.watchdogId) {
        $null = Invoke-AdminArm PUT $workflow '2019-05-01' $expected
        $logic = Invoke-AdminArm GET $workflow '2019-05-01'
    }
    if ($logic) {
        Assert-TimerObject $logic $workflow
        Assert-MatchingObject $logic.properties.definition $expected.properties.definition 'expiry workflow'
        if ($logic.identity.type -ne 'SystemAssigned' -or $logic.identity.tenantId -ne $plan.tenantId -or
            $logic.identity.principalId -eq $plan.principalId -or (!$remove -and (
                $logic.properties.state -ne 'Enabled' -or $logic.properties.provisioningState -ne 'Succeeded' -or
                !$logic.properties.version))) { throw 'Unexpected expiry identity or workflow state.' }
        if (!$receipt.watchdogId -and ($setup -or $remove)) {
            Assert-AccessGuid $logic.identity.principalId
            $receipt.watchdogId = $logic.identity.principalId
            Save-TimerReceipt
        }
        if ($receipt.watchdogId -ne $logic.identity.principalId) { throw 'Expiry identity replaced.' }
    } elseif (!$remove) { throw 'Missing expiry workflow.' }

    $role = Invoke-AdminArm GET $binding.role '2022-04-01' -Optional
    if (!$role -and $setup) {
        $null = Invoke-AdminArm PUT $binding.role '2022-04-01' $binding.body
        $role = Invoke-AdminArm GET $binding.role '2022-04-01'
    }
    if ($role) { Assert-VS50Role $role $binding }
    elseif (!$remove) { throw 'Missing timer role.' }
    $assignments = "$($paths.Subscription)/providers/Microsoft.Authorization/roleAssignments"
    $grant = Invoke-AdminArm GET $binding.grant '2022-04-01' -Optional
    if (!$grant -and $setup) {
        $list = Invoke-AdminArm GET $assignments '2022-04-01' -PrincipalFilter $receipt.watchdogId
        if ($list['nextLink'] -or @($list.value).Count) { throw 'Expiry identity already has rights.' }
        # Verify the exact lab again immediately before granting deletion rights.
        Assert-MarkedGroup $plan $paths $paths.Lab
        $null = Invoke-AdminArm PUT $binding.grant '2022-04-01' @{properties=@{
            principalId=$receipt.watchdogId;principalType='ServicePrincipal';roleDefinitionId=$binding.role
        }}
        $grant = Invoke-AdminArm GET $binding.grant '2022-04-01'
    }
    if ($grant) { Assert-VS50Assignment $grant $receipt $binding }
    elseif (!$remove) { throw 'Missing timer assignment.' }
    if ($remove) {
        if ($grant) { Remove-AdminObject $binding.grant '2022-04-01' }
        if ($role) { Remove-AdminObject $binding.role '2022-04-01' }
        if ($logic) { Remove-AdminObject $workflow '2019-05-01' }
        if ($control) {
            Assert-TimerObject (Invoke-AdminArm GET $paths.Control '2022-09-01') $paths.Control
            $items = Invoke-AdminArm GET "$($paths.Control)/resources" '2021-04-01'
            if ($items['nextLink'] -or @($items.value).Count) { throw 'Timer group is not empty.' }
            Remove-AdminObject $paths.Control '2022-09-01'
        }
    } else {
        $list = Invoke-AdminArm GET $assignments '2022-04-01' -PrincipalFilter $receipt.watchdogId
        if ($list['nextLink'] -or @($list.value).Count -ne 1) { throw 'Require exactly one timer assignment.' }
        Assert-VS50Assignment $list.value[0] $receipt $binding
        if (!$setup) { Assert-VS50Health $logic }
    }
    [pscustomobject]@{
        LabId=$plan.labId; Lab=$paths.Lab; ExpiresUtc=$deadline; Workflow=$workflow
        Removed=$remove; HealthyRunVerified=($Action -eq 'Audit'); Receipt=$filePath
    }
} finally { $lock.Dispose() }
