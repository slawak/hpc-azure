#requires -Version 7.4
# Evaluate the shipped rule tree against normalized alias fixtures. This is a
# small closed subset, not the Azure Policy engine or a resolver for ARM aliases.
[CmdletBinding()]
param([guid]$CheckAliasesInSubscription)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$policy = Get-Content -Raw -LiteralPath "$PSScriptRoot/../access/Guard.rules.json" | ConvertFrom-Json -AsHashtable
if ($policy.then.effect -cne 'deny') { throw 'Expected an enforcing policy' }
$parameters = @{
    labId = 'hpc-abcdef01'
    labScope = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-hpc-abcdef01'
    location = 'westeurope'
    vmSizes = @('Standard_D4s_v5', 'Standard_D2s_v5')
    sqlSkus = @('S0','S1','S3')
    sqlAdminObjectId = '11111111-2222-3333-4444-555555555555'
}

# Only literal parameters and simple concat expressions occur in this policy.
# Do not evaluate user-supplied code or use Invoke-Expression here.
function Resolve-GuardOperand($Value) {
    if ($Value -isnot [string] -or !$Value.StartsWith('[')) { return ,$Value }
    if ($Value -notmatch "^\[(?:concat\((.*)\)|(parameters\('[A-Za-z]+'\)))\]$") {
        throw "Unsupported policy expression $Value"
    }
    $parts = @([string]($Matches[1] ?? $Matches[2]) -split ', *')
    $result = foreach ($part in $parts) {
        if ($part -match "^parameters\('([A-Za-z]+)'\)$") {
            if (!$parameters.Contains($Matches[1])) { throw "Unknown guard parameter $part" }
            $parameters[$Matches[1]]
        } elseif ($part -match "^'([^']*)'$") { $Matches[1] }
        else { throw "Unsupported expression part $part" }
    }
    if ($parts.Count -eq 1) { return ,$result }
    return ($result -join '')
}

function Test-GuardCondition($Node, $Record) {
    if ($Node.Contains('allOf')) {
        foreach ($child in $Node.allOf) { if (!(Test-GuardCondition $child $Record)) { return $false } }
        return $true
    }
    if ($Node.Contains('anyOf')) {
        foreach ($child in $Node.anyOf) { if (Test-GuardCondition $child $Record) { return $true } }
        return $false
    }
    if ($Node.Contains('count')) {
        # Use the indexer because the dictionary also exposes a Count property.
        $countNode = $Node['count']
        $actual = 0
        foreach ($member in $Record[$countNode.field]) {
            if (!$countNode.Contains('where') -or (Test-GuardCondition $countNode.where $member)) { $actual++ }
        }
    } elseif ($Node.Contains('field')) {
        $actual = $Record[$Node.field]
        if ($Node.Contains('exists')) { return $Record.Contains($Node.field) -eq ($Node.exists -eq 'true') }
    } else { throw 'Unexpected guard condition' }
    $ops = @($Node.Keys | Where-Object { $_ -notin 'count','field' })
    if ($ops.Count -ne 1) { throw 'Invalid policy operator count' }
    $expected = Resolve-GuardOperand $Node[$ops[0]]
    # Keep both JSON true and JSON false usable with the policy's text literals.
    # PowerShell would otherwise coerce the nonempty string 'false' to true.
    if ($actual -is [bool] -and $expected -is [string]) { $actual = $actual.ToString().ToLowerInvariant() }
    switch ($ops[0]) {
        'equals'    { return $actual -eq $expected }
        'notEquals' { return $actual -ne $expected }
        'contains'  { return [string]$actual -like "*$expected*" }
        'in'        { return $actual -in $expected }
        'notIn'     { return $actual -notin $expected }
        'greater'   { return $actual -gt $expected }
        default     { throw "Unsupported guard operator $($ops[0])" }
    }
}

$checks = [Collections.Generic.List[string]]::new()
function Assert-Guard($Label,$Fixture,[bool]$Denied) {
    $outcome = Test-GuardCondition $policy['if'] $Fixture
    if ($outcome -isnot [bool] -or $outcome -ne $Denied) { throw "Unexpected deny outcome ($outcome) for $Label" }
    $checks.Add($Label)
}

$lab = $parameters.labId
$scope = $parameters.labScope
$region = $parameters.location
# Read the actual declarations for tests that would otherwise mirror a typo
# in policy. Only consume fixed strings from this module, never execute HCL.
function Get-FixtureLiteral($File,$Type,$Label,$Field='name') {
    $hcl = Get-Content -Raw -LiteralPath "$PSScriptRoot/../../infra/$File.tf"
    $pattern = '(?ms)^resource "' + $Type + '" "' + $Label + '"\s*\{(.*?)^\}'
    $block = [regex]::Matches($hcl,$pattern)
    if ($block.Count -ne 1) { throw "Missing or ambiguous fixture for $Type.$Label" }
    $indent = if ($Field -in 'name','minimum_tls_version','sku_name') { '  ' } else { '    ' }
    $property = '(?m)^' + $indent + $Field + '[ \t]*=[ \t]*"([^"]+)"'
    $values = [regex]::Matches($block[0].Groups[1].Value,$property)
    if ($values.Count -ne 1) { throw "Expected a unique $Type.$Label.$Field declaration" }
    return $values[0].Groups[1].Value.Replace('${local.lab_id}',$lab)
}
$serverName = Get-FixtureLiteral sql azurerm_mssql_server lab
$vnetName = Get-FixtureLiteral network azurerm_virtual_network lab
$pipName = Get-FixtureLiteral network azurerm_public_ip egress
$diskName = Get-FixtureLiteral compute azurerm_managed_disk directory
$vmName = Get-FixtureLiteral compute azurerm_windows_virtual_machine node
$vmType = 'Microsoft.Compute/virtualMachines'
$vm = @{
    type=$vmType; location=$region
    "$vmType/hardwareProfile.vmSize"='Standard_D2s_v5'
    "$vmType/storageProfile.imageReference.publisher"=Get-FixtureLiteral compute azurerm_windows_virtual_machine node publisher
    "$vmType/storageProfile.imageReference.offer"=Get-FixtureLiteral compute azurerm_windows_virtual_machine node offer
    "$vmType/storageProfile.imageReference.sku"=Get-FixtureLiteral compute azurerm_windows_virtual_machine node sku
}
foreach ($hostName in 'dc01','cn01','cn02','hn01') {
    $vm.name = $vmName.Replace('${lower(each.key)}',$hostName)
    if ($hostName -eq 'hn01') { $vm['identity.type']='SystemAssigned' }
    Assert-Guard $hostName $vm $false
}
$vm.Remove('identity.type')
Assert-Guard 'head without identity' $vm $true
$vm['identity.type']='SystemAssigned'
$diskAlias = "$vmType/storageProfile.dataDisks[*]"
$vm[$diskAlias] = @(@{
    "$diskAlias.createOption"='Attach'
    "$diskAlias.lun"=0; "$diskAlias.caching"='None'
    "$diskAlias.managedDisk.id"="$scope/providers/Microsoft.Compute/disks/$diskName"
})
Assert-Guard 'head must not attach AD disk' $vm $true
$vm.name = "$lab-dc01"
$vm.Remove('identity.type')
Assert-Guard 'DC may attach domain disk' $vm $false
$vm[$diskAlias][0]["$diskAlias.lun"] = 1
Assert-Guard 'unexpected AD disk LUN' $vm $true
$vm[$diskAlias][0]["$diskAlias.lun"] = 0
$vm[$diskAlias][0]["$diskAlias.caching"] = 'ReadWrite'
Assert-Guard 'unsafe AD disk caching' $vm $true
$vm[$diskAlias][0]["$diskAlias.caching"] = 'None'
$vm[$diskAlias][0]["$diskAlias.createOption"] = 'Empty'
Assert-Guard 'DC inline disk' $vm $true
$vm[$diskAlias][0]["$diskAlias.createOption"] = 'Attach'
$vm[$diskAlias][0]["$diskAlias.managedDisk.id"] = 'other'
Assert-Guard 'foreign disk' $vm $true
$vm.Remove($diskAlias)
$vm.name = "$lab-hn01"
$vm['identity.type'] = 'SystemAssigned'
Assert-Guard 'head MI' $vm $false
$vm['identity.type'] = 'SystemAssigned, UserAssigned'
Assert-Guard 'additional UAMI' $vm $true
$vm['identity.type'] = 'SystemAssigned'
$vm.name = "$lab-cn01"
Assert-Guard 'compute MI' $vm $true
$vm.Remove('identity.type')
$vm.name = "$lab-cn03"
Assert-Guard 'extra VM' $vm $true
$vm.name = 'hpc-12345678-cn01'
Assert-Guard 'foreign VM' $vm $true
$vm.name = "$lab-hn01"
$vm['identity.type'] = 'SystemAssigned'
$vm.location = 'northeurope'
Assert-Guard 'another region' $vm $true
$vm.location = $region
$vm["$vmType/hardwareProfile.vmSize"] = 'Standard_NC24s_v3'
Assert-Guard 'oversized VM' $vm $true
$vm["$vmType/hardwareProfile.vmSize"] = 'Standard_D4s_v5'
$vm["$vmType/networkProfile.networkInterfaceConfigurations[*]"] = @(@{})
Assert-Guard 'inline NIC' $vm $true
$vm.Remove("$vmType/networkProfile.networkInterfaceConfigurations[*]")
$vm["$vmType/storageProfile.imageReference.sku"] = '2022-datacenter'
Assert-Guard 'unexpected image' $vm $true
Assert-Guard 'VM extension' @{type="$vmType/extensions"} $true
Assert-Guard 'managed run command' @{type="$vmType/runCommands";location=$region} $false
Assert-Guard 'large disk' @{type='Microsoft.Compute/disks';location=$region;'Microsoft.Compute/disks/diskSizeGB'=512} $true

$nsg = @{type='Microsoft.Network/networkSecurityGroups';location=$region;name="deny-probe-$lab"}
Assert-Guard 'admin deny probe' $nsg $true
$nsg.name=Get-FixtureLiteral security azurerm_network_security_group nodes
Assert-Guard 'regular NSG' $nsg $false
$nsg.name=Get-FixtureLiteral security azurerm_network_security_group sql
Assert-Guard 'SQL NSG' $nsg $false
$nsg.name="nsg-$lab-extra"
Assert-Guard 'extra NSG' $nsg $true
$nic = @{type='Microsoft.Network/networkInterfaces';location=$region}
$ipAlias = "$($nic.type)/ipConfigurations[*]"
$nic[$ipAlias] = @(@{},@{})
Assert-Guard 'private NIC' $nic $false
$nic[$ipAlias][1]["$ipAlias.publicIPAddress"] = @{id='pip'}
Assert-Guard 'second NIC config with PIP' $nic $true
$network = @{type='Microsoft.Network/virtualNetworks';location=$region;name=$vnetName}
Assert-Guard 'vnet' $network $false
# https://learn.microsoft.com/rest/api/virtualnetwork/subnets/get
$network["$($network.type)/subnets[*]"] = @(@{'Microsoft.Network/virtualnetworks/subnets[*].sharingScope'='Tenant'})
Assert-Guard 'tenant-wide inline subnet sharing' $network $true
$network.Remove("$($network.type)/subnets[*]")
$childSubnet = @{type='Microsoft.Network/virtualNetworks/subnets'; name='hpc'}
Assert-Guard 'unshared subnet' $childSubnet $false
$childSubnet['Microsoft.Network/virtualnetworks/subnets/sharingScope'] = 'Tenant'
Assert-Guard 'tenant-wide child subnet sharing' $childSubnet $true
$network["$($network.type)/virtualNetworkPeerings[*]"] = @(@{})
Assert-Guard 'inline peering' $network $true
Assert-Guard 'child peering' @{type='Microsoft.Network/virtualNetworks/virtualNetworkPeerings'} $true
$pip = @{
    type='Microsoft.Network/publicIPAddresses';location=$region;name=$pipName
    'Microsoft.Network/publicIPAddresses/sku.name'='Standard'
    'Microsoft.Network/publicIPAddresses/publicIPAllocationMethod'='Static'
}
Assert-Guard 'outbound IP' $pip $false
$pip.name = "pip-$lab-extra"
Assert-Guard 'extra public IP' $pip $true
$nat = @{type='Microsoft.Network/natGateways';location=$region;name=Get-FixtureLiteral network azurerm_nat_gateway egress}
$nat["$($nat.type)/sku.name"]=Get-FixtureLiteral network azurerm_nat_gateway egress sku_name
Assert-Guard 'NAT before binding' $nat $false
$otherSku = $nat.Clone()
$otherSku["$($nat.type)/sku.name"]='StandardV2'
Assert-Guard 'unapproved NAT SKU' $otherSku $true
$otherNat=$nat.Clone()
$otherNat.name="nat-$lab-egress"
Assert-Guard 'incorrect NAT suffix' $otherNat $true
$natAlias = "$($nat.type)/publicIpAddresses[*]"
$nat[$natAlias] = @(@{"$natAlias.id"="$scope/providers/Microsoft.Network/publicIPAddresses/$pipName"})
Assert-Guard 'NAT explicit IP' $nat $false
$nat[$natAlias][0]["$natAlias.id"] = 'foreign'
Assert-Guard 'NAT other IP' $nat $true
$pe = @{type='Microsoft.Network/privateEndpoints';location=$region;name=Get-FixtureLiteral sql azurerm_private_endpoint sql}
$conn = "$($pe.type)/privateLinkServiceConnections[*]"
$pe[$conn] = @(@{"$conn.privateLinkServiceId"="$scope/providers/Microsoft.Sql/servers/$serverName"})
Assert-Guard 'PE to lab SQL' $pe $false
$otherPe=$pe.Clone()
$otherPe.name="pe-$lab-extra"
Assert-Guard 'additional private endpoint' $otherPe $true
$pe["$($pe.type)/manualPrivateLinkServiceConnections[*]"] = @(@{})
Assert-Guard 'manual private link' $pe $true
$pe.Remove("$($pe.type)/manualPrivateLinkServiceConnections[*]")
$pe[$conn] += @(@{"$conn.privateLinkServiceId"='foreign'})
Assert-Guard 'additional connection' $pe $true
$pe[$conn] = @($pe[$conn][1])
Assert-Guard 'PE to different target' $pe $true
$pe[$conn] = @()
Assert-Guard 'no automatic target' $pe $true
$dns = @{type='Microsoft.Network/privateDnsZones';location='global';name=Get-FixtureLiteral sql azurerm_private_dns_zone sql}
Assert-Guard 'global private DNS' $dns $false
$dns.name = 'external.example'
Assert-Guard 'unrelated private DNS' $dns $true
$link = @{type='Microsoft.Network/privateDnsZones/virtualNetworkLinks';location='global';name=Get-FixtureLiteral sql azurerm_private_dns_zone_virtual_network_link sql}
$link["$($link.type)/virtualNetwork.id"] = "$scope/providers/Microsoft.Network/virtualNetworks/$vnetName"
$link["$($link.type)/registrationEnabled"] = $false
Assert-Guard 'lab VNet link' $link $false
$link["$($link.type)/registrationEnabled"] = $true
Assert-Guard 'private DNS auto registration' $link $true
$link["$($link.type)/registrationEnabled"] = $false
$link["$($link.type)/virtualNetwork.id"] = 'external'
Assert-Guard 'external VNet link' $link $true
$zoneType='Microsoft.Network/privateEndpoints/privateDnsZoneGroups'
$zoneAlias="$zoneType/privateDnsZoneConfigs[*]"
$group=@{type=$zoneType;name='sql';$zoneAlias=@()}
Assert-Guard 'empty private DNS binding' $group $true
$group[$zoneAlias]=@(@{"$zoneAlias.privateDnsZoneId"="$scope/providers/Microsoft.Network/privateDnsZones/privatelink.database.windows.net"})
Assert-Guard 'SQL zone binding' $group $false
$group.name='other'
Assert-Guard 'unapproved private DNS group name' $group $true
$group.name='sql'
$group[$zoneAlias]+=@(@{"$zoneAlias.privateDnsZoneId"='foreign'})
Assert-Guard 'extra private DNS binding' $group $true
$group[$zoneAlias]=@($group[$zoneAlias][1])
Assert-Guard 'foreign private DNS binding' $group $true

$server = @{
    type='Microsoft.Sql/servers';name=$serverName;location=$region
    'Microsoft.Sql/servers/publicNetworkAccess'='Disabled'
    'Microsoft.Sql/servers/minimalTlsVersion'=Get-FixtureLiteral sql azurerm_mssql_server lab minimum_tls_version
    'Microsoft.Sql/servers/administrators.azureADOnlyAuthentication'='true'
    'Microsoft.Sql/servers/administrators.sid'=$parameters.sqlAdminObjectId
}
Assert-Guard 'SQL as planned' $server $false
$oldServer=$server.Clone()
$oldServer['Microsoft.Sql/servers/minimalTlsVersion']='1.1'
Assert-Guard 'older client requesting weaker SQL TLS' $oldServer $true
$oldServer.Remove('Microsoft.Sql/servers/minimalTlsVersion')
Assert-Guard 'missing SQL TLS minimum' $oldServer $true
$server['Microsoft.Sql/servers/administrators.azureADOnlyAuthentication']='false'
Assert-Guard 'SQL mixed authentication' $server $true
$server['Microsoft.Sql/servers/administrators.azureADOnlyAuthentication']='true'
$server['Microsoft.Sql/servers/publicNetworkAccess']='Enabled'
Assert-Guard 'public SQL' $server $true
$server['Microsoft.Sql/servers/publicNetworkAccess']='Disabled'
$server['Microsoft.Sql/servers/administrators.sid']='other'
Assert-Guard 'unapproved SQL admin' $server $true
$server.Remove('Microsoft.Sql/servers/administrators.sid')
Assert-Guard 'no SQL admin' $server $true
Assert-Guard 'admin subresource' @{type='Microsoft.Sql/servers/administrators';'Microsoft.Sql/servers/administrators/sid'='other'} $true
Assert-Guard 'SQL firewall rule' @{type='Microsoft.Sql/servers/firewallRules'} $true
$db = @{type='Microsoft.Sql/servers/databases';location=$region;name='master'}
Assert-Guard 'SQL master' $db $false
$sqlText = Get-Content -Raw -LiteralPath "$PSScriptRoot/../../infra/sql.tf"
$databases = [regex]::Matches($sqlText,'(?m)^    (HPC\w+)\s*=\s*"(S\d+)"')
if ($databases.Count -ne 7) { throw 'Expected seven database SKU mappings in Terraform' }
foreach ($database in $databases) {
    $db.name=$database.Groups[1].Value
    $sku=$database.Groups[2].Value
    $db['Microsoft.Sql/servers/databases/sku.name']=$sku
    Assert-Guard $db.name $db $false
    $db['Microsoft.Sql/servers/databases/sku.name']=if ($sku -eq 'S3') { 'S0' } else { 'S3' }
    Assert-Guard "$($db.name) wrong tier" $db $true
}
$db['Microsoft.Sql/servers/databases/sku.name']='P15'
Assert-Guard 'expensive SQL' $db $true
$db['Microsoft.Sql/servers/databases/sku.name']='S0'
$db.name='Extra'
Assert-Guard 'eighth user DB' $db $true
Write-Host "PASS $($checks.Count) Azure Policy fixtures (local alias model only)"

# AzureRM 5.16.0 uses distinct API versions in the same namespace. An alias
# name alone does not establish that the resource type advertises our API.
# https://learn.microsoft.com/azure/governance/policy/concepts/definition-structure-alias
# https://github.com/hashicorp/terraform-provider-azurerm/tree/v5.16.0/internal/services
function Assert-GuardMetadata($Namespace, $Aliases, $Types) {
    $expectedApi = @{
        'Microsoft.Compute/disks' = '2023-04-02'
        'Microsoft.Compute/virtualMachines' = '2024-03-01'
        'Microsoft.Network/privateDnsZones/virtualNetworkLinks' = '2024-06-01'
        'Microsoft.Sql/servers' = '2025-01-01'
        'Microsoft.Sql/servers/databases' = '2025-01-01'
        # No direct writes by this Terraform module. Still verify the aliases.
        'Microsoft.Sql/servers/administrators' = $null
        'Microsoft.Sql/servers/azureADOnlyAuthentications' = $null
    }
    foreach ($networkType in 'natGateways','networkInterfaces','privateEndpoints','privateEndpoints/privateDnsZoneGroups',
            'publicIPAddresses','virtualNetworks','virtualNetworks/subnets') {
        $expectedApi["Microsoft.Network/$networkType"] = '2025-07-01'
    }
    $byType = @{}
    foreach ($type in $Types) { $byType["$Namespace/$($type.resourceType)"] = $type }
    foreach ($alias in $Aliases) {
        if ($alias.Split('/')[0] -ne $Namespace) { continue }
        $resource = $alias.Substring(0,$alias.LastIndexOf('/'))
        if (!$expectedApi.ContainsKey($resource)) { throw "Review provider API for $resource." }
        $item = $byType[$resource]
        if (!$item -or $alias -notin $item.aliases) { throw "Alias missing: $alias" }
        $version = $expectedApi[$resource]
        if ($version -and $version -notin $item.apiVersions) {
            throw "AzureRM 5.16.0 API $version not advertised for $resource."
        }
    }
}

function Assert-SubscriptionAliases([guid]$Subscription, $Aliases) {
    if ($Subscription -eq [guid]::Empty -or !$Aliases) { throw 'Require subscription ID and policy aliases.' }
    # Administrative GETs only. Do not query or register providers as the agent.
    foreach ($namespace in 'Microsoft.Compute','Microsoft.Network','Microsoft.Sql') {
        $query = 'resourceTypes[].{resourceType:resourceType,apiVersions:apiVersions,aliases:aliases[].name}'
        $raw = & az provider show --subscription $Subscription --namespace $namespace --expand 'resourceTypes/aliases' `
            --query $query --only-show-errors --output json
        if ($LASTEXITCODE -ne 0 -or !$raw) { throw "Provider metadata unavailable for $namespace" }
        $types = ($raw -join "`n") | ConvertFrom-Json
        Assert-GuardMetadata $namespace $Aliases $types
    }
    Write-Host "PASS $($Aliases.Count) provider aliases and AzureRM target API availability in selected subscription"
}

# Offline checks of the metadata gate, including a namespace with two API families.
$dnsLink = 'privateDnsZones/virtualNetworkLinks'
$dnsAlias = "Microsoft.Network/$dnsLink/virtualNetwork.id"
$metadata = @{resourceType=$dnsLink; apiVersions=@('2024-06-01'); aliases=@($dnsAlias)}
Assert-GuardMetadata 'Microsoft.Network' @($dnsAlias) @($metadata)
foreach ($change in 'apiVersions','aliases','resourceType') {
    $badMetadata = $metadata.Clone()
    $badMetadata[$change] = if ($change -eq 'apiVersions') { '2025-07-01' } else { 'other' }
    try { Assert-GuardMetadata 'Microsoft.Network' @($dnsAlias) @($badMetadata) }
    catch {
        if ($_.Exception.Message -match 'Alias missing:|not advertised for') { continue }
        throw
    }
    throw "Provider catalog accepted mismatched $change."
}
Write-Host 'PASS API and alias lookup including three rejected metadata variants (offline)'

if ($PSBoundParameters.ContainsKey('CheckAliasesInSubscription')) {
    $json = $policy | ConvertTo-Json -Depth 80 -Compress
    $used = @([regex]::Matches($json,'"field":"(Microsoft\.[^"]+)"') |
        ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
    Assert-SubscriptionAliases $CheckAliasesInSubscription $used
}
