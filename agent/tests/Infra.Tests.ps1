#requires -Version 7.4
# Local by default. Optional read-only catalog check as administrator.
[CmdletBinding()]
param([guid]$CheckOperationsInSubscription,[switch]$IncludeLocalLab)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Keep the independent review surface small. Any expansion requires a reason here
# and an entry in research/infra-actions.md as well as a changed role definition.
function Get-ExpectedInfraAction {
    $lifecycle = @(
        'Compute/virtualMachines', 'Compute/disks'
        'Network/virtualNetworks', 'Network/virtualNetworks/subnets', 'Network/networkSecurityGroups'
        'Network/publicIPAddresses', 'Network/natGateways', 'Network/networkInterfaces'
        'Network/privateDnsZones', 'Network/privateDnsZones/virtualNetworkLinks'
        'Network/privateEndpoints', 'Network/privateEndpoints/privateDnsZoneGroups'
        'Sql/servers', 'Sql/servers/databases'
    )
    foreach ($resource in $lifecycle) {
        foreach ($verb in 'read','write','delete') { "Microsoft.$resource/$verb" }
    }
    foreach ($type in 'privateDnsZones','virtualNetworks','virtualNetworks/subnets',
            'networkSecurityGroups','publicIPAddresses','natGateways','networkInterfaces') {
        "Microsoft.Network/$type/join/action"
    }
    'Microsoft.Resources/subscriptions/resourceGroups/read'
    'Microsoft.Compute/virtualMachines/instanceView/read'
    'Microsoft.Network/privateDnsZones/SOA/read'
    'Microsoft.Sql/servers/privateEndpointConnectionsApproval/action'
    # Even a new standalone DTU database with a SKU triggers a pre-create link lookup.
    # https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/internal/services/mssql/resources/mssql_database/r_create.go#L113-L119
    foreach ($path in 'databases/replicationLinks', 'restorableDroppedDatabases', 'databases/backupLongTermRetentionPolicies',
            'databases/backupShortTermRetentionPolicies', 'databases/transparentDataEncryption',
            'operationResults','databases/azureAsyncOperation','databases/operationResults') {
        "Microsoft.Sql/servers/$path/read"
    }
    foreach ($policy in 'connectionPolicies','sqlVulnerabilityAssessments','databases/securityAlertPolicies') {
        "Microsoft.Sql/servers/$policy/read"
        "Microsoft.Sql/servers/$policy/write"
    }
}

function Assert-InfraAction {
    param([object]$Actual,[string[]]$Expected)
    if ($Actual -isnot [array] -or $Actual.Count -ne $Expected.Count) { throw 'Unexpected action count or shape.' }
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($name in $Actual) {
        if ($name -isnot [string] -or !$seen.Add($name) -or $name -cnotin $Expected) {
            throw 'Invalid, duplicate or unreviewed action.'
        }
    }
}

$expected = @(Get-ExpectedInfraAction)
$actions = Get-Content -LiteralPath "$PSScriptRoot/../access/Infra.actions.json" -Raw | ConvertFrom-Json -NoEnumerate
Assert-InfraAction -Actual $actions -Expected $expected
$operate = Get-Content -Raw -LiteralPath "$PSScriptRoot/../access/Operate.actions.json" | ConvertFrom-Json -NoEnumerate
$wanted = @(($actions + $operate) | Sort-Object -Unique)
$overlap = @($operate | Where-Object { $_ -cin $actions } | Sort-Object)
if ($actions.Count -ne 67 -or $operate.Count -ne 6 -or $wanted.Count -ne 71 -or
    ($overlap -join ',') -cne 'Microsoft.Compute/virtualMachines/instanceView/read,Microsoft.Compute/virtualMachines/read') {
    throw 'Recheck the Infra and Operate role boundary.'
}
$link = 'Microsoft.Sql/servers/databases/replicationLinks/read'
$inventory = 'Microsoft.Resources/subscriptions/resourceGroups/resources/read'
$localActions = @($inventory, 'Microsoft.Sql/locations/connectionPoliciesAzureAsyncOperation/read',
    'Microsoft.Network/networkInterfaces/effectiveNetworkSecurityGroups/action')
if ($link -cnotin $actions -or $link -in $operate -or $inventory -in $wanted) {
    throw 'Only Infra reads SQL replication metadata. The GitHub agent role excludes group inventory.'
}
. "$PSScriptRoot/../access/Access.Model.ps1"
$localPlan = @{profile='Infra'; authentication='LocalCertificate'; labId='hpcwsl-1234abcd'
    subscriptionId='11111111-2222-3333-4444-555555555555'; lease='aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'
    role='eeeeeeee-dddd-cccc-bbbb-aaaaaaaaaaaa'; grants=@{Group='bbbbbbbb-cccc-dddd-eeee-aaaaaaaaaaaa'}}
$localPlan.location='swedencentral'
$localPlan.vmSizes=@('Standard_D4s_v5')
$localPlan.principalId=[guid]::NewGuid().ToString()
if ((Get-AccessPaths $localPlan).Lab -cne "/subscriptions/$($localPlan.subscriptionId)/resourceGroups/rg-hpcwsl-1234abcd") {
    throw 'Existing local operator records must retain their generated resource group.'
}
$localPlan.resourceGroup = 'rg-hpc-test-05'
$localPaths = Get-AccessPaths $localPlan
$policyBodies = Get-PolicyBodies $localPlan $localPaths
$policy = $policyBodies.definition.properties.policyRule
$expectedScope = "/subscriptions/$($localPlan.subscriptionId)/resourceGroups/rg-hpc-test-05"
if ($localPaths.Lab -cne $expectedScope -or $localPaths.Assignments.Group.scope -cne $expectedScope -or
    !$localPaths.Guard.StartsWith("$expectedScope/providers/") -or
    $policyBodies.assignment.properties.parameters.labScope.value -cne $expectedScope) {
    throw 'The local role grant and guard must use the exact deployment group.'
}
if ([regex]::Matches(($policy | ConvertTo-Json -Depth 80),'-ca01').Count -ne 1) { throw 'Expected CA01 in the local VM gate only.' }
$localRole = (Get-RoleBody $localPlan $localPaths).properties
Assert-InfraAction -Actual $localRole.permissions[0].actions -Expected ($wanted + $localActions)
if ($localRole.assignableScopes.Count -ne 1 -or $localRole.assignableScopes[0] -cne $localPaths.Lab -or
    $localRole.permissions.Count -ne 1 -or $localRole.permissions[0].dataActions.Count) {
    throw 'Local teardown must retain the single-group management role.'
}
$linkIndex = [array]::IndexOf($actions,$link)
foreach ($forbidden in @(
    '*', 'Microsoft.Compute/*/read', 'Microsoft.Authorization/roleAssignments/write'
    'Microsoft.Authorization/policyAssignments/delete', 'Microsoft.ManagedIdentity/userAssignedIdentities/assign/action'
    'Microsoft.Resources/subscriptions/resourceGroups/delete', 'Microsoft.Resources/subscriptions/resourceGroups/write'
    'Microsoft.Network/virtualNetworks/virtualNetworkPeerings/write', 'Microsoft.Compute/disks/beginGetAccess/action'
    'Microsoft.Compute/virtualMachines/runCommands/write', 'Microsoft.Sql/servers/administrators/write'
    'Microsoft.Sql/servers/databases/replicationLinks/write', 'Microsoft.Sql/servers/databases/replicationLinks/delete'
    'Microsoft.Sql/servers/replicationLinks/read', 'Microsoft.Sql/servers/databases/transparentDataEncryption/write'
    'Microsoft.Sql/servers/azureADOnlyAuthentications/write', 'Microsoft.Sql/servers/databases/backupLongTermRetentionPolicies/write'
    'Microsoft.Sql/servers/databases/backupShortTermRetentionPolicies/write', 'Microsoft.Resources/subscriptions/resources/read'
    $inventory, 'Microsoft.Resources/subscriptions/providers/read', 'Microsoft.Sql/register/action'
    'Microsoft.Storage/storageAccounts/listKeys/action', $actions[1].ToLowerInvariant(), $null
)) {
    $copy = $actions.Clone()
    $copy[$linkIndex] = $forbidden
    try { Assert-InfraAction -Actual $copy -Expected $expected }
    catch {
        if ($_.Exception.Message -eq 'Invalid, duplicate or unreviewed action.') { continue }
        throw
    }
    throw 'Unsafe action substitution accepted.'
}
Write-Host "PASS Infra allowlist, $($actions.Count) actions, $($wanted.Count) with Operate. Azure authorization untested."

# https://learn.microsoft.com/cli/azure/provider/operation#az-provider-operation-show
# https://learn.microsoft.com/rest/api/authorization/provider-operations-metadata/get
function Get-ManagementOperations($Catalog) {
    $items = @($Catalog['operations'])
    foreach ($type in $Catalog['resourceTypes']) { $items += @($type['operations']) }
    foreach ($item in $items) {
        if ($item -and $item['name'] -and $item['isDataAction'] -ne $true) { $item['name'] }
    }
}

$fixture = @{
    operations = @(@{name='group/read';isDataAction=$false})
    resourceTypes = @(@{operations=@(@{name='sub/read'},@{name='data/read';isDataAction=$true})})
}
if ((@(Get-ManagementOperations $fixture) -join ',') -cne 'group/read,sub/read') {
    throw 'Operation catalog parsing failed.'
}
if ($PSBoundParameters.ContainsKey('CheckOperationsInSubscription')) {
    if ($CheckOperationsInSubscription -eq [guid]::Empty) { throw 'Specify an Azure subscription ID.' }
    $cli = (Get-Command az -CommandType Application)[0].Source
    $current = & $cli account show --only-show-errors --output json
    if ($LASTEXITCODE) { throw 'Administrator login required.' }
    $account = ($current -join [Environment]::NewLine) | ConvertFrom-Json
    if ($account.environmentName -cne 'AzureCloud' -or $account.id -ne $CheckOperationsInSubscription.ToString() -or
        $account.user.type -ne 'user') { throw 'Wrong administrator session or subscription.' }

    $known = foreach ($namespace in 'Microsoft.Resources','Microsoft.Compute','Microsoft.Network','Microsoft.Sql') {
        $raw = & $cli provider operation show --namespace $namespace --subscription $account.id --only-show-errors -o json
        if ($LASTEXITCODE) { throw "Cannot read the operations for $namespace." }
        $catalog = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
        Get-ManagementOperations $catalog
    }
    $catalogActions = if ($IncludeLocalLab) { $wanted + $localActions } else { $wanted }
    $unknown = @($catalogActions | Where-Object { $_ -notin $known })
    if ($unknown.Count) { throw "Unconfirmed management operations: $($unknown -join ', ')" }
    Write-Host "PASS catalog lists $($catalogActions.Count) lab operations. This is not a deployment or authorization check."
}
