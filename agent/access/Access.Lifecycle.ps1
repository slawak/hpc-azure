# Common operations are kept separate from the CLI to exercise the exact lifecycle offline.
function Assert-MatchingObject($Actual,$Expected,[string]$Label) {
    $left = [Text.Json.Nodes.JsonNode]::Parse((ConvertTo-Json -InputObject $Actual -Compress -Depth 80))
    $right = [Text.Json.Nodes.JsonNode]::Parse((ConvertTo-Json -InputObject $Expected -Compress -Depth 80))
    if (![Text.Json.Nodes.JsonNode]::DeepEquals($left,$right)) { throw "Azure configuration drift: $Label." }
}

function Assert-IdentityBinding($Plan,$Paths,[switch]$Create) {
    $identity = Invoke-AdminArm GET $Paths.Identity '2023-01-31' -Optional
    if (!$identity -and $Create -and !$Plan.principalId) {
        $null = Invoke-AdminArm PUT $Paths.Identity '2023-01-31' @{location=$Plan.location;tags=$Paths.Marker}
        $identity = Invoke-AdminArm GET $Paths.Identity '2023-01-31'
    }
    if (!$identity -or $identity.id -ne $Paths.Identity -or $identity.tags.hpcLease -ne $Plan.lease -or
        $identity.properties.tenantId -ne $Plan.tenantId -or $identity.location -ne $Plan.location) {
        throw 'Control identity missing or foreign.'
    }
    if ((Test-IsVS50 $Plan) -and !$Create -and $Plan.phase -in 'Prepared','Active','Granting' -and
        ($identity.tags['hpcLease'] -cne $Plan.lease -or $identity.tags['hpcLab'] -cne $Plan.labId -or $identity.tags['hpcExpiry'] -cne [string]$Plan.expiresUnix)) {
        throw 'Identity expiry markers changed.'
    }
    $p = $identity.properties
    if (!$Plan.principalId -and $Create) {
        Assert-AccessGuid $p.principalId
        Assert-AccessGuid $p.clientId
        $Plan.principalId = $p.principalId
        $Plan.clientId = $p.clientId
    }
    if ($Plan.principalId -ne $p.principalId -or $Plan.clientId -ne $p.clientId) { throw 'Identity replacement.' }
}

function Assert-TrustBinding($Plan,$Paths,[switch]$Enabled) {
    $response = Invoke-AdminArm GET "$($Paths.Identity)/federatedIdentityCredentials" '2023-01-31'
    $items = @($response.value)
    if ($response['nextLink'] -or $items.Count -ne [int][bool]$Enabled) { throw 'Unexpected federation count.' }
    if ($Enabled) {
        $expected = (Get-FicBody $Plan).properties
        $p = $items[0].properties
        if ($items[0].id -ne $Paths.Fic -or $p.subject -cne $expected.subject -or
            $p.issuer -cne $expected.issuer -or @($p.audiences).Count -ne 1 -or
            $p.audiences[0] -cne $expected.audiences[0]) { throw 'Unexpected OIDC trust relationship.' }
    }
}

function Test-RoleReference($Plan,$Paths,$Id) {
    # Assignment readbacks may omit the subscription prefix. Never accept another subscription.
    $short = "/providers/Microsoft.Authorization/roleDefinitions/$($Plan.role)"
    return ($Id -is [string] -and $Id -in $Paths.Role,$short)
}

function Assert-RoleBinding($Plan,$Paths,[switch]$Create) {
    $body = Get-RoleBody $Plan $Paths
    $role = Invoke-AdminArm GET $Paths.Role '2022-04-01' -Optional
    if (!$role -and $Create) {
        $null = Invoke-AdminArm PUT $Paths.Role '2022-04-01' $body
        $role = Invoke-AdminArm GET $Paths.Role '2022-04-01'
    }
    if (!$role -or !(Test-RoleReference $Plan $Paths $role.id) -or $role.properties.type -ne 'CustomRole' -or
        $role.properties.roleName -cne $body.properties.roleName -or $role.properties.permissions.Count -ne 1 -or
        $role.properties.assignableScopes.Count -ne 1 -or $role.properties.assignableScopes[0] -ne $Paths.Lab) {
        throw 'Unexpected role name, type or assignable scope.'
    }
    $permission = $role.properties.permissions[0]
    foreach ($field in 'notActions','dataActions','notDataActions') {
        if ($permission[$field]) { throw 'Unexpected permission outside allowed actions.' }
    }
    Assert-MatchingObject @($permission.actions | Sort-Object) @($body.properties.permissions[0].actions) 'role allowlist'
}

function Assert-GuardBinding($Plan,$Paths,[switch]$Create) {
    if ($Plan.profile -ne 'Infra') { return }
    $wanted = Get-PolicyBodies $Plan $Paths
    # https://learn.microsoft.com/azure/governance/policy/concepts/assignment-structure
    $def = Invoke-AdminArm GET $Paths.Policy '2023-04-01' -Optional
    if (!$def -and $Create) {
        $null = Invoke-AdminArm PUT $Paths.Policy '2023-04-01' $wanted.definition
        $def = Invoke-AdminArm GET $Paths.Policy '2023-04-01'
    }
    if (!$def -or $def.properties.mode -ne 'All' -or $def.properties.displayName -ne $wanted.definition.properties.displayName) {
        throw 'Guard policy missing or different.'
    }
    Assert-MatchingObject $def.properties.policyRule $wanted.definition.properties.policyRule 'policy rule'
    $grant = Invoke-AdminArm GET $Paths.Guard '2023-04-01' -Optional
    if (!$grant -and $Create) {
        $null = Invoke-AdminArm PUT $Paths.Guard '2023-04-01' $wanted.assignment
        $grant = Invoke-AdminArm GET $Paths.Guard '2023-04-01'
    }
    if (!$grant -or $grant.id -ne $Paths.Guard -or $grant.properties.policyDefinitionId -ne $Paths.Policy -or
        $grant.properties.enforcementMode -ne 'Default' -or $grant.properties['notScopes'] -or
        $grant.properties['overrides'] -or $grant.properties['resourceSelectors']) { throw 'Guard assignment is not enforced.' }
    Assert-MatchingObject $grant.properties.parameters $wanted.assignment.properties.parameters 'guard parameters'
    $exemptions = Invoke-AdminArm GET "$($Paths.Lab)/providers/Microsoft.Authorization/policyExemptions" '2022-07-01-preview'
    if ($exemptions['nextLink'] -or @($exemptions.value | Where-Object { $_.properties.policyAssignmentId -eq $Paths.Guard }).Count) {
        throw 'Policy exemption or incomplete enumeration.'
    }
}

function Assert-ExistingAssignments($Plan,$Paths,[switch]$Enabled) {
    $list = Invoke-AdminArm GET "$($Paths.Subscription)/providers/Microsoft.Authorization/roleAssignments" `
        '2022-04-01' -PrincipalFilter $Plan.principalId
    $allowed = @{}
    if ($Enabled) { foreach ($entry in $Paths.Assignments.Values) { $allowed[$entry.id] = $entry.scope } }
    if ($list['nextLink'] -or @($list.value).Count -ne $allowed.Count) { throw 'Unexpected or unpropagated RBAC assignment count.' }
    foreach ($item in $list.value) {
        $p = $item.properties
        if (!$allowed[$item.id] -or $p.scope -ne $allowed[$item.id] -or !(Test-RoleReference $Plan $Paths $p.roleDefinitionId) -or
            $p.principalId -ne $Plan.principalId -or $p['condition'] -or $p['delegatedManagedIdentityResourceId']) {
            throw 'Unexpected role, assignee, condition or scope.'
        }
        $allowed.Remove($item.id)
    }
}

function Test-GuardDeny($Plan,$Paths) {
    if ($Plan.profile -ne 'Infra') { return }
    if (Invoke-AdminArm GET $Paths.Probe '2024-05-01' -Optional) { throw 'Reserved probe already exists.' }
    # Intentionally attempt a forbidden EMPTY, unattached NSG. No role or token yet.
    Invoke-AdminArm PUT $Paths.Probe '2024-05-01' @{
        location=$Plan.location; tags=$Paths.Marker; properties=@{securityRules=@()}
    } -ExpectDeny $Paths.Guard
}

function Initialize-AccessResources($Plan,$Paths,$Directory) {
    if ($Plan.phase -notin 'Planned','Preparing','Prepared') { throw 'Cannot prepare this phase.' }
    $credit = Test-IsVS50 $Plan
    if ($credit) { Assert-VS50Preflight $Plan $Paths }
    else { Assert-AdminProviders $Plan $Paths }
    if ($Plan.phase -eq 'Planned') {
        # Reserve new names. We never repurpose another identity, role or existing Infra group.
        $resources = @($Paths.Control)
        if ($Plan.profile -eq 'Infra') { $resources += $Paths.Lab }
        foreach ($id in $resources) {
            if (Invoke-AdminArm GET $id '2022-09-01' -Optional) { throw 'Use fresh resource group names.' }
        }
        if ($credit) {
            $Plan.startedUnix = [datetimeoffset]::UtcNow.ToUnixTimeSeconds()
            $Plan.expiresUnix = $Plan.startedUnix + 60L * $Plan.lifetimeMinutes
            $Paths.Marker.hpcExpiry = [string]$Plan.expiresUnix
        }
        $Plan.phase='Preparing'
        Save-ControlFile $Directory $Plan
    }
    if ($credit) { Assert-VS50Time $Plan }
    Assert-TargetBoundary $Plan $Paths -Create -Empty
    Assert-MarkedGroup $Plan $Paths $Paths.Control -Create
    Assert-IdentityBinding $Plan $Paths -Create
    Save-ControlFile $Directory $Plan
    Assert-TrustBinding $Plan $Paths
    Assert-ExistingAssignments $Plan $Paths
    Assert-GuardBinding $Plan $Paths -Create
    Assert-RoleBinding $Plan $Paths -Create
    if ($credit) {
        Assert-VS50Watchdog $Plan $Paths $Directory -Create
        Assert-VS50Budget $Plan $Paths -Create
        Assert-VS50Time $Plan
    }
    $Plan.phase='Prepared'
    Save-ControlFile $Directory $Plan
    Write-AgentManifest $Plan $Directory
}

function Assert-AgentState($Plan,$Paths,[switch]$Enabled) {
    Assert-MarkedGroup $Plan $Paths $Paths.Control
    Assert-IdentityBinding $Plan $Paths
    Assert-TargetBoundary $Plan $Paths -Empty:(!$Enabled)
    Assert-GuardBinding $Plan $Paths
    Assert-RoleBinding $Plan $Paths
    Assert-TrustBinding $Plan $Paths -Enabled:$Enabled
    Assert-ExistingAssignments $Plan $Paths -Enabled:$Enabled
    if (Test-IsVS50 $Plan) {
        Assert-VS50Time $Plan
        Assert-VS50Budget $Plan $Paths
        Assert-VS50Watchdog $Plan $Paths
    }
}

function Enable-AgentGrant($Plan,$Paths,$Directory) {
    if ($Plan.phase -ne 'Prepared') { throw 'Require Prepared. Audit or revoke an existing or interrupted grant.' }
    if (Test-IsVS50 $Plan) {
        Assert-VS50Time $Plan 900
        Assert-VS50Preflight $Plan $Paths
    }
    Assert-AgentState $Plan $Paths
    Test-GuardDeny $Plan $Paths
    $Plan.phase='Granting'
    Save-ControlFile $Directory $Plan
    foreach ($item in $Paths.Assignments.Values) {
        if (Invoke-AdminArm GET $item.id '2022-04-01' -Optional) { throw 'Assignment name already exists.' }
        $null = Invoke-AdminArm PUT $item.id '2022-04-01' @{properties=@{
            principalId=$Plan.principalId; principalType='ServicePrincipal'; roleDefinitionId=$Paths.Role
        }}
    }
    # Wait for the new assignments to be visible before allowing token exchange.
    for ($i=0; $i -lt 12; $i++) {
        try { Assert-ExistingAssignments $Plan $Paths -Enabled; break }
        catch { if ($i -eq 11) { throw }; Start-Sleep -Seconds 5 }
    }
    Assert-TrustBinding $Plan $Paths
    if (Test-IsVS50 $Plan) { Assert-VS50Time $Plan 900 }
    $null = Invoke-AdminArm PUT $Paths.Fic '2023-01-31' (Get-FicBody $Plan)
    Assert-TrustBinding $Plan $Paths -Enabled
    $Plan.reviewUtc = [datetime]::UtcNow.AddHours($Plan.reviewHours).ToString('o')
    if ((Test-IsVS50 $Plan) -and [datetime]$Plan.reviewUtc -gt [datetimeoffset]::FromUnixTimeSeconds($Plan.expiresUnix).UtcDateTime) {
        $Plan.reviewUtc = [datetimeoffset]::FromUnixTimeSeconds($Plan.expiresUnix).UtcDateTime.ToString('o')
    }
    $Plan.phase = 'Active'
    Save-ControlFile $Directory $Plan
}

function Disable-AgentGrant($Plan,$Paths,$Directory) {
    if ($Plan.phase -in 'Planned','Cleaned') { throw 'No deployed control objects.' }
    $Plan.phase = 'Revoking'
    Save-ControlFile $Directory $Plan
    $problems = @()
    # Do not let a failed or already missing identity stop independent RBAC removal.
    try {
        $identity = Invoke-AdminArm GET $Paths.Identity '2023-01-31' -Optional
        if ($identity) {
            if (!$Plan.principalId -and $identity.tags.hpcLease -eq $Plan.lease) {
                Assert-IdentityBinding $Plan $Paths -Create
                Save-ControlFile $Directory $Plan
            }
            Assert-IdentityBinding $Plan $Paths
            if (Invoke-AdminArm GET $Paths.Fic '2023-01-31' -Optional) { Remove-AdminObject $Paths.Fic '2023-01-31' }
        }
    } catch { $problems += 'federation' }
    foreach ($item in $Paths.Assignments.Values) {
        try {
            $entry = Invoke-AdminArm GET $item.id '2022-04-01' -Optional
            if (!$entry) { continue }
            if ($entry.properties.principalId -ne $Plan.principalId -or
                !(Test-RoleReference $Plan $Paths $entry.properties.roleDefinitionId) -or $entry.properties.scope -ne $item.scope) {
                throw 'Assignment changed.'
            }
            Remove-AdminObject $item.id '2022-04-01'
        } catch { $problems += $item.scope }
    }
    try {
        if (Invoke-AdminArm GET $Paths.Identity '2023-01-31' -Optional) {
            Assert-IdentityBinding $Plan $Paths
            Remove-AdminObject $Paths.Identity '2023-01-31'
        }
    } catch { $problems += 'managed identity' }
    if ($Plan.principalId) {
        try { Assert-ExistingAssignments $Plan $Paths } catch { $problems += 'remaining RBAC or propagation delay' }
    }
    if ($problems.Count) { throw "Revoke incomplete. Verify and repeat: $($problems -join ', ')" }
    $Plan.phase='Revoked'
    Save-ControlFile $Directory $Plan
}

function Remove-AgentControl($Plan,$Paths,$Directory) {
    if ($Plan.phase -ne 'Revoked') { throw 'Revoke the identity first.' }
    if ($Plan.principalId) { Assert-ExistingAssignments $Plan $Paths }
    if ($Plan.profile -eq 'Infra' -and (Invoke-AdminArm GET $Paths.Lab '2022-09-01' -Optional)) {
        throw 'Keep policy in place until the disposable lab group is destroyed.'
    }
    if (Test-IsVS50 $Plan) { Remove-VS50Watchdog $Plan $Paths }
    $role = Invoke-AdminArm GET $Paths.Role '2022-04-01' -Optional
    if ($role) {
        if ($role.properties.description -ne "Ephemeral isolated HPC lab. Lease $($Plan.lease)" -or
            $role.properties.assignableScopes.Count -ne 1 -or $role.properties.assignableScopes[0] -ne $Paths.Lab) {
            throw 'Unexpected custom role.'
        }
        Remove-AdminObject $Paths.Role '2022-04-01'
    }
    if ($Plan.profile -eq 'Infra') {
        $policy = Invoke-AdminArm GET $Paths.Policy '2023-04-01' -Optional
        if ($policy) {
            if ($policy.properties.displayName -ne "HPC guard $($Plan.lease)") { throw 'Unexpected policy.' }
            Remove-AdminObject $Paths.Policy '2023-04-01'
        }
    }
    if ($Paths['Control'] -and (Invoke-AdminArm GET $Paths.Control '2022-09-01' -Optional)) {
        Assert-MarkedGroup $Plan $Paths $Paths.Control
        $items = Invoke-AdminArm GET "$($Paths.Control)/resources" '2021-04-01'
        if (@($items.value).Count -or $items['nextLink']) { throw 'Control group is not empty.' }
        Remove-AdminObject $Paths.Control '2022-09-01'
    }
    $Plan.phase='Cleaned'
    Save-ControlFile $Directory $Plan
}
