# Consumption Logic App in the administrator's RG. No webhook, external inputs or shared credential.
# https://learn.microsoft.com/azure/logic-apps/create-managed-service-identity
# https://learn.microsoft.com/azure/azure-resource-manager/management/delete-resource-group
function Get-VS50WorkflowId($Plan,$Paths) {
    return "$($Paths.Control)/providers/Microsoft.Logic/workflows/hpc-expire-$($Plan.lease.Substring(0,8))"
}

function New-VS50HttpAction($Method,$Id,$Api) {
    $action = @{
        type='Http'; runAfter=@{}
        inputs=@{
            method=$Method; uri="https://management.azure.com$($Id)?api-version=$Api"
            authentication=@{type='ManagedServiceIdentity';audience='https://management.azure.com/'}
            retryPolicy=@{type='None'}
        }
    }
    # Re-check all markers on the next tick. Never follow a DELETE to a provider operation URL.
    # https://learn.microsoft.com/azure/logic-apps/logic-apps-workflow-actions-triggers#disable-asynchronous-pattern-in-actions-json-definition
    if ($Method -eq 'DELETE') { $action.operationOptions='DisableAsyncPattern' }
    return $action
}

function Get-VS50WorkflowBody($Plan,$Paths) {
    $actions = @{}
    $deadline = [datetimeoffset]::FromUnixTimeSeconds($Plan.expiresUnix).UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
    # Independent top-level actions: a missing UAMI or FIC cannot block deletion of the lab.
    foreach ($kind in 'Lab','Trust') {
        $read = "Read$kind"
        if ($kind -eq 'Lab') {
            $source = $target = $Paths.Lab
            $api = '2022-09-01'
        } else {
            $source = $Paths.Identity
            $target = $Paths.Fic
            $api = '2023-01-31'
        }
        $actions[$read] = New-VS50HttpAction 'GET' $source $api
        $checks = @(
            "greaterOrEquals(ticks(utcNow()),ticks('$deadline'))"
            "equals(toLower(coalesce(body('$read')?['id'],'')),'$($source.ToLowerInvariant())')"
            "equals(body('$read')?['tags']?['hpcLease'],'$($Plan.lease)')"
            "equals(body('$read')?['tags']?['hpcLab'],'$($Plan.labId)')"
            "equals(body('$read')?['tags']?['hpcExpiry'],'$($Plan.expiresUnix)')"
        )
        if ($kind -eq 'Trust') {
            $checks += "equals(body('$read')?['properties']?['principalId'],'$($Plan.principalId)')"
        }
        $actions["Expire$kind"] = @{
            type='If'; runAfter=@{$read=@('Succeeded')}
            expression="@and($($checks -join ','))"
            actions=@{"Delete$kind"=(New-VS50HttpAction 'DELETE' $target $api)}
            else=@{actions=@{}}
        }
    }
    return @{
        location=$Plan.location; tags=$Paths.Marker; identity=@{type='SystemAssigned'}
        properties=@{state='Enabled';definition=@{
            '$schema'='https://schema.management.azure.com/providers/Microsoft.Logic/schemas/2016-06-01/workflowdefinition.json#'
            contentVersion='1.0.0.0'; parameters=@{}; outputs=@{}
            triggers=@{Clock=@{type='Recurrence';recurrence=@{frequency='Minute';interval=3}}}
            actions=$actions
        }}
    }
}

function Get-VS50Bindings($Plan,$Paths) {
    $auth = 'providers/Microsoft.Authorization'
    foreach ($kind in 'Lab','Trust') {
        $keys = $Plan.watchdogRoles[$kind]
        if ($kind -eq 'Lab') {
            $scope = $assignable = $Paths.Lab
            $actions = @('Microsoft.Resources/subscriptions/resourceGroups/read',
                         'Microsoft.Resources/subscriptions/resourceGroups/delete')
        } else {
            $assignable = $Paths.Control
            $scope = $Paths.Identity
            $actions = @('Microsoft.ManagedIdentity/userAssignedIdentities/read',
                         'Microsoft.ManagedIdentity/userAssignedIdentities/federatedIdentityCredentials/delete')
        }
        @{
            role="$($Paths.Subscription)/$auth/roleDefinitions/$($keys.role)"
            short="/$auth/roleDefinitions/$($keys.role)"
            grant="$scope/$auth/roleAssignments/$($keys.grant)"; scope=$scope
            body=@{properties=@{
                roleName="HPC expiry $kind $($Plan.lease)"
                description="VS50 expiry $kind for $($Plan.labId), lease $($Plan.lease)"
                type='CustomRole';assignableScopes=@($assignable)
                permissions=@(@{actions=$actions;notActions=@();dataActions=@();notDataActions=@()})
            }}
        }
    }
}

function Assert-VS50Role($Role,$Binding) {
    $expected = $Binding.body.properties
    $p = $Role.properties
    if ($Role.id -notin $Binding.role,$Binding.short -or $p.type -ne 'CustomRole' -or
        $p.roleName -cne $expected.roleName -or $p.description -cne $expected.description -or
        $p.assignableScopes.Count -ne 1 -or $p.assignableScopes[0] -ne $expected.assignableScopes[0] -or
        $p.permissions.Count -ne 1) { throw 'Unexpected expiry role or scope.' }
    $rights = $p.permissions[0]
    if ($rights['notActions'] -or $rights['dataActions'] -or $rights['notDataActions']) { throw 'Unexpected expiry permissions.' }
    Assert-MatchingObject @($rights.actions | Sort-Object) @($expected.permissions[0].actions | Sort-Object) 'expiry permissions'
}

function Assert-VS50Assignment($Grant,$Plan,$Binding) {
    $p = $Grant.properties
    if ($Grant.id -ne $Binding.grant -or $p.scope -ne $Binding.scope -or
        $p.principalId -ne $Plan.watchdogId -or $p.roleDefinitionId -notin $Binding.role,$Binding.short -or
        $p['condition'] -or $p['delegatedManagedIdentityResourceId']) { throw 'Unexpected expiry assignment.' }
}

function Assert-VS50Health($Workflow) {
    # https://learn.microsoft.com/rest/api/logic/workflow-runs/list?view=rest-logic-2019-05-01
    $runs = Invoke-AdminArm GET "$($Workflow.id)/runs" '2019-05-01'
    $version = "$($Workflow.id)/versions/$($Workflow.properties.version)"
    $now = [datetimeoffset]::UtcNow
    $latest = @($runs.value | Where-Object {
        $_.properties.workflow.id -eq $version -and $_.properties.status -ne 'Running'
    } | Sort-Object { [datetimeoffset]$_.properties.startTime } -Descending | Select-Object -First 1)
    if (!$latest.Count -or $latest[0].properties.status -ne 'Succeeded' -or
        [datetimeoffset]$latest[0].properties.startTime -lt $now.AddMinutes(-10) -or
        [datetimeoffset]$latest[0].properties.startTime -gt $now.AddMinutes(1)) {
        throw 'Require a recent successful run of the current expiry workflow. Check RBAC propagation and wait for the next tick.'
    }
}

function Assert-VS50Watchdog($Plan,$Paths,$Directory,[switch]$Create) {
    $id = Get-VS50WorkflowId $Plan $Paths
    $expected = Get-VS50WorkflowBody $Plan $Paths
    $logic = Invoke-AdminArm GET $id '2019-05-01' -Optional
    if (!$logic -and $Create -and !$Plan.watchdogId) {
        $null = Invoke-AdminArm PUT $id '2019-05-01' $expected
        $logic = Invoke-AdminArm GET $id '2019-05-01'
    }
    if (!$logic -or $logic.id -ne $id -or $logic.location -ne $Plan.location -or
        $logic.identity.type -ne 'SystemAssigned' -or $logic.identity.tenantId -ne $Plan.tenantId -or
        $logic.properties.state -ne 'Enabled' -or $logic.properties.provisioningState -ne 'Succeeded' -or
        !$logic.properties.version) { throw 'Expiry workflow missing, disabled or changed.' }
    foreach ($key in $Paths.Marker.Keys) {
        if ($logic.tags[$key] -cne $Paths.Marker[$key]) { throw 'Foreign expiry workflow.' }
    }
    Assert-MatchingObject $logic.properties.definition $expected.properties.definition 'expiry workflow'
    if ($Create -and !$Plan.watchdogId) {
        Assert-AccessGuid $logic.identity.principalId
        $Plan.watchdogId = $logic.identity.principalId
        Save-ControlFile $Directory $Plan
    }
    if ($logic.identity.principalId -ne $Plan.watchdogId -or $Plan.watchdogId -eq $Plan.principalId) {
        throw 'Expiry identity changed or not isolated.'
    }
    $allowed = @{}
    foreach ($binding in Get-VS50Bindings $Plan $Paths) {
        $role = Invoke-AdminArm GET $binding.role '2022-04-01' -Optional
        if (!$role -and $Create) {
            $null = Invoke-AdminArm PUT $binding.role '2022-04-01' $binding.body
            $role = Invoke-AdminArm GET $binding.role '2022-04-01'
        }
        Assert-VS50Role $role $binding
        $grant = Invoke-AdminArm GET $binding.grant '2022-04-01' -Optional
        if (!$grant -and $Create) {
            $null = Invoke-AdminArm PUT $binding.grant '2022-04-01' @{properties=@{
                principalId=$Plan.watchdogId;principalType='ServicePrincipal';roleDefinitionId=$binding.role
            }}
            $grant = Invoke-AdminArm GET $binding.grant '2022-04-01'
        }
        Assert-VS50Assignment $grant $Plan $binding
        $allowed[$binding.grant] = $binding
    }
    $list = Invoke-AdminArm GET "$($Paths.Subscription)/providers/Microsoft.Authorization/roleAssignments" `
        '2022-04-01' -PrincipalFilter $Plan.watchdogId
    if ($list['nextLink'] -or @($list.value).Count -ne 2) { throw 'Unexpected expiry assignment count. Check propagation.' }
    foreach ($item in $list.value) {
        if (!$allowed[$item.id]) { throw 'Foreign expiry assignment.' }
        Assert-VS50Assignment $item $Plan $allowed[$item.id]
        $allowed.Remove($item.id)
    }
    if (!$Create) { Assert-VS50Health $logic }
}

function Test-VS50Cleanup($Plan,$Paths) {
    if (!(Test-IsVS50 $Plan) -or !$Plan['startedUnix']) { throw 'Only deployed VS50 plans support VerifyCleanup.' }
    if (Invoke-AdminArm GET $Paths.Lab '2022-09-01' -Optional) { throw 'Lab group still present. Inspect locks and deletion status.' }
    if (Invoke-AdminArm GET $Paths.Fic '2023-01-31' -Optional) { throw 'Federation still present. Revoke now.' }
    if (Invoke-AdminArm GET $Paths.Identity '2023-01-31' -Optional) {
        Assert-IdentityBinding $Plan $Paths
        Assert-TrustBinding $Plan $Paths
    }
    if ($Plan.principalId) { Assert-ExistingAssignments $Plan $Paths }
    $control = Invoke-AdminArm GET $Paths.Control '2022-09-01' -Optional
    [pscustomobject]@{
        resourceGroup=$Paths.Lab; labAbsent=$true; federationAbsent=$true; directAgentRolesRemaining=0
        controlRemaining=[bool]$control; checkedUtc=[datetime]::UtcNow
    }
}

function Remove-VS50Watchdog($Plan,$Paths) {
    if (Invoke-AdminArm GET $Paths.Lab '2022-09-01' -Optional) { throw 'Keep expiry workflow while the lab exists.' }
    $id = Get-VS50WorkflowId $Plan $Paths
    $logic = Invoke-AdminArm GET $id '2019-05-01' -Optional
    if ($logic -and ($logic.id -ne $id -or $logic.tags.hpcLease -ne $Plan.lease -or
        $logic.tags.hpcLab -ne $Plan.labId -or ($Plan.watchdogId -and $logic.identity.principalId -ne $Plan.watchdogId))) {
        throw 'Refuse cleanup of a replaced workflow.'
    }
    foreach ($binding in Get-VS50Bindings $Plan $Paths) {
        $entry = Invoke-AdminArm GET $binding.grant '2022-04-01' -Optional
        if ($entry) {
            Assert-VS50Assignment $entry $Plan $binding
            Remove-AdminObject $binding.grant '2022-04-01'
        }
        $role = Invoke-AdminArm GET $binding.role '2022-04-01' -Optional
        if ($role) {
            Assert-VS50Role $role $binding
            Remove-AdminObject $binding.role '2022-04-01'
        }
    }
    if ($logic) { Remove-AdminObject $id '2019-05-01' }
}
