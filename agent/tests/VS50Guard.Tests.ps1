#requires -Version 7.4
[CmdletBinding()]
param([guid]$CheckAliasesInSubscription)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# Reuse the exact evaluator and normalized data from the base policy suite.
# Only the additional VS50 cases count below.
$requestedSubscription = $CheckAliasesInSubscription
. "$PSScriptRoot/Guard.Tests.ps1" 6>$null
. "$PSScriptRoot/../access/Access.Model.ps1"
. "$PSScriptRoot/../access/VS50.Guard.ps1"
$checks.Clear()
$base = $policy
$before = $base | ConvertTo-Json -Depth 80 -Compress
$plan = @{
    profile='Infra'; edition='VisualStudio50'
    subscriptionId=$scope.Split('/')[2]; labId=$lab
    principalId=$parameters.sqlAdminObjectId; location=$region; lease=[guid]::NewGuid().ToString()
    vmSizes=$parameters.vmSizes
    nodeSizes=@{DC01='Standard_D2s_v5';HN01='Standard_D4s_v5';CN01='Standard_D2s_v5';CN02='Standard_D2s_v5'}
}
$paths = @{Lab=$scope;Policy="/subscriptions/$($plan.subscriptionId)/providers/Microsoft.Authorization/policyDefinitions/test"}
$policy = Get-VS50Guard $plan $paths $base
$bodies = Get-PolicyBodies $plan $paths
$actual = [Text.Json.Nodes.JsonNode]::Parse(($bodies.definition.properties.policyRule | ConvertTo-Json -Depth 80))
$expected = [Text.Json.Nodes.JsonNode]::Parse(($policy | ConvertTo-Json -Depth 80))
if (![Text.Json.Nodes.JsonNode]::DeepEquals($actual,$expected) -or
    $bodies.assignment.properties.enforcementMode -ne 'Default' -or
    $bodies.assignment.properties.parameters.labScope.value -cne $scope) {
    throw 'The operator must assign the stricter policy to the selected lab.'
}
$checks.Add('integration with Get-PolicyBodies')
if ($before -cne ($base | ConvertTo-Json -Depth 80 -Compress) -or $policy.then.effect -cne 'deny') {
    throw 'VS50 must retain the base deny policy without modifying it.'
}
$baseCount = $base['if'].anyOf.Count
for ($index=0; $index -lt $baseCount; $index++) {
    if (($policy['if'].anyOf[$index] | ConvertTo-Json -Depth 80 -Compress) -cne
        ($base['if'].anyOf[$index] | ConvertTo-Json -Depth 80 -Compress)) {
        throw 'Missing or altered base policy condition.'
    }
}

function Assert-InvalidPlan($Label,$Proposal,$Target) {
    try { $null = Get-VS50Guard $Proposal $Target $base }
    catch {
        if ($_.Exception.Message -notmatch 'VisualStudio50') { throw }
        $checks.Add($Label)
        return
    }
    throw "Invalid proposal accepted: $Label"
}
Assert-InvalidPlan 'foreign lab path' $plan @{Lab="$scope-extra"}
$bad = $plan.Clone()
$bad.profile = 'Operate'
Assert-InvalidPlan 'wrong profile' $bad $paths
$bad = $plan.Clone()
$bad.nodeSizes = $plan.nodeSizes.Clone()
$bad.nodeSizes.HN01 = 'Standard_D64s_v5'
Assert-InvalidPlan 'oversized head' $bad $paths
$bad.nodeSizes.Remove('DC01')
Assert-InvalidPlan 'missing node' $bad $paths

$net = "$scope/providers/Microsoft.Network"
$vnet = "$net/virtualNetworks/vnet-$lab"
$foreign = $net.Replace("rg-$lab",'rg-external')
$vmType = 'Microsoft.Compute/virtualMachines'
$os = "$vmType/storageProfile.osDisk"
$nicList = "$vmType/networkProfile.networkInterfaces[*]"
$ipList = 'Microsoft.Network/networkInterfaces/ipConfigurations[*]'
foreach ($node in 'DC01','CN01','CN02','HN01') {
    $hostName = "$lab-$($node.ToLowerInvariant())"
    $vm = @{
        type=$vmType; location=$region; name=$hostName
        "$vmType/storageProfile.imageReference.publisher"='MicrosoftWindowsServer'
        "$vmType/storageProfile.imageReference.offer"='WindowsServer'
        "$vmType/storageProfile.imageReference.sku"='2025-datacenter-g2'
        "$vmType/hardwareProfile.vmSize"=$plan.nodeSizes[$node]
        "$vmType/osProfile.computerName"=$node
        "$vmType/securityProfile.securityType"='TrustedLaunch'
        "$vmType/securityProfile.uefiSettings.secureBootEnabled"='true'
        "$vmType/securityProfile.uefiSettings.vTpmEnabled"='true'
        "$os.createOption"='FromImage'; "$os.name"="os-$hostName"
        "$os.managedDisk.storageAccountType"='StandardSSD_LRS'
        $nicList=@(@{"$nicList.id"="$net/networkInterfaces/nic-$hostName"})
    }
    if ($node -eq 'HN01') { $vm['identity.type']='SystemAssigned' }
    if ($node -eq 'DC01') {
        $vm[$diskAlias] = @(@{
            "$diskAlias.createOption"='Attach'
            "$diskAlias.lun"=0; "$diskAlias.caching"='None'
            "$diskAlias.managedDisk.id"="$scope/providers/Microsoft.Compute/disks/disk-$lab-adds"
        })
    }
    Assert-Guard "$node from image" $vm $false
    $wrong = $vm.Clone()
    $wrong["$vmType/osProfile.computerName"] = 'WRONG'
    Assert-Guard "$node with a different computer name" $wrong $true
    $wrong = $vm.Clone()
    $wrong["$vmType/hardwareProfile.vmSize"] = if ($node -eq 'HN01') { 'Standard_D2s_v5' } else { 'Standard_D4s_v5' }
    Assert-Guard "$node size reserved for another VM" $wrong $true
    $wrong = $vm.Clone()
    $wrong[$nicList] = @(@{"$nicList.id"="$foreign/networkInterfaces/nic-$hostName"})
    Assert-Guard "$node foreign NIC" $wrong $true
    $wrong = $vm.Clone()
    $wrong["$os.name"] = 'other-disk'
    Assert-Guard "$node unrelated OS disk" $wrong $true
    $nic = @{
        type='Microsoft.Network/networkInterfaces';location=$region;name="nic-$hostName"
        $ipList=@(@{"$ipList.subnet.id"="$vnet/subnets/hpc"})
    }
    Assert-Guard "$node NIC" $nic $false
    $nic[$ipList][0]["$ipList.subnet.id"] = "$foreign/virtualNetworks/vnet-$lab/subnets/hpc"
    Assert-Guard "$node NIC joined outside group" $nic $true
}
$vm["$os.diskSizeGB"] = 128
Assert-Guard 'explicit 128 GiB' $vm $false
$vm["$os.diskSizeGB"] = 129
Assert-Guard 'too large OS volume' $vm $true
$vm.Remove("$os.diskSizeGB")
$vm["$vmType/securityProfile.uefiSettings.vTpmEnabled"] = 'false'
Assert-Guard 'vTPM disabled' $vm $true
$vm["$vmType/securityProfile.uefiSettings.vTpmEnabled"] = 'true'
$vm[$nicList] += @(@{"$nicList.id"="$net/networkInterfaces/nic-$lab-cn02"})
Assert-Guard 'second NIC' $vm $true
$diskType = 'Microsoft.Compute/disks'
$disk = @{
    type=$diskType; location=$region; name="os-$lab-dc01"
    "$diskType/sku.name"='StandardSSD_LRS'; "$diskType/creationData.createOption"='FromImage'
    "$diskType/diskSizeGB"=127
}
Assert-Guard 'generated OS disk' $disk $false
$disk.name="os-$lab-dc01-extra"
Assert-Guard 'extra disk' $disk $true
$disk.name="disk-$lab-adds"
$disk["$diskType/creationData.createOption"]='Empty'
$disk["$diskType/diskSizeGB"]=32
$disk["$diskType/networkAccessPolicy"]='DenyAll'
$disk["$diskType/publicNetworkAccess"]='Disabled'
Assert-Guard 'AD disk' $disk $false
$disk["$diskType/networkAccessPolicy"]='AllowAll'
Assert-Guard 'AD disk export' $disk $true
$disk["$diskType/networkAccessPolicy"]='DenyAll'
$disk["$diskType/diskSizeGB"]=64
Assert-Guard 'larger AD disk' $disk $true
$disk["$diskType/diskSizeGB"]=32
$disk["$diskType/creationData.createOption"]='Copy'
Assert-Guard 'cross-resource disk copy' $disk $true

$peType='Microsoft.Network/privateEndpoints'
$peIps="$peType/ipConfigurations[*]"
$pe = @{
    type=$peType;location=$region;name="pe-$lab-sql"
    "$peType/customNetworkInterfaceName"="nic-$lab-sql"
    "$peType/subnet.id"="$vnet/subnets/sql-endpoint"
    $peIps=@(@{"$peIps.privateIPAddress"='10.77.1.10'})
    $conn=@(@{"$conn.privateLinkServiceId"="$scope/providers/Microsoft.Sql/servers/sql-$lab"})
}
Assert-Guard 'fixed private endpoint' $pe $false
$pe["$peType/customNetworkInterfaceName"]='different'
Assert-Guard 'unbound PE NIC name' $pe $true
$pe["$peType/customNetworkInterfaceName"]="nic-$lab-sql"
$pe["$peType/subnet.id"]="$foreign/subnets/sql-endpoint"
Assert-Guard 'out of scope PE subnet' $pe $true
$pe["$peType/subnet.id"]="$vnet/subnets/sql-endpoint"
$pe[$peIps][0]["$peIps.privateIPAddress"]='10.77.1.11'
Assert-Guard 'alternative PE address' $pe $true
$nic.name="nic-$lab-sql"
$nic[$ipList]=@(@{"$ipList.subnet.id"="$vnet/subnets/sql-endpoint"})
Assert-Guard 'platform PE NIC' $nic $false
$nic.name="nic-$lab-unused"
Assert-Guard 'extra NIC' $nic $true
$nic.name="nic-$lab-sql"
$nic["$ipList.loadBalancerBackendAddressPools[*]"]=@(@{})
Assert-Guard 'backend pool link' $nic $true

$vn='Microsoft.Network/virtualNetworks'
$inline="$vn/subnets[*]"
$prefixes="$vn/addressSpace.addressPrefixes[*]"
$network = @{
    type=$vn;location=$region;name="vnet-$lab"
    $prefixes=@(@{$prefixes='10.77.0.0/16'})
}
Assert-Guard 'VNet before subnet creation' $network $false
$network[$inline]=@(@{
    "$inline.name"='hpc'; "$inline.natGateway.id"="$net/natGateways/nat-$lab"
    "$inline.defaultOutboundAccess"=$false
    "$inline.networkSecurityGroup.id"="$net/networkSecurityGroups/nsg-$lab-nodes"
})
Assert-Guard 'VNet after associations' $network $false
$network[$inline][0]["$inline.networkSecurityGroup.id"]="$foreign/networkSecurityGroups/nsg-$lab-nodes"
Assert-Guard 'external inline NSG' $network $true
$network[$inline][0].Remove("$inline.networkSecurityGroup.id")
$network[$inline][0]["$inline.delegations[*]"]=@(@{})
Assert-Guard 'inline delegation' $network $true
$network[$inline]=@(@{
    "$inline.name"='sql-endpoint'; "$inline.defaultOutboundAccess"=$false
    "$inline.privateEndpointNetworkPolicies"='NetworkSecurityGroupEnabled'
})
Assert-Guard 'inline SQL endpoint before NSG association' $network $false
$network[$inline][0]["$inline.privateEndpointNetworkPolicies"]='Disabled'
Assert-Guard 'inline SQL endpoint without NSG enforcement' $network $true
$network[$inline][0]["$inline.privateEndpointNetworkPolicies"]='NetworkSecurityGroupEnabled'
$network[$inline][0]["$inline.sharingScope"]='Tenant'
Assert-Guard 'inline SQL subnet shared outside the subscription' $network $true
$network[$inline][0].Remove("$inline.sharingScope")
$network[$inline][0].Remove("$inline.defaultOutboundAccess")
Assert-Guard 'implicit outbound on inline SQL subnet' $network $true
$subnetType="$vn/subnets"
$subnet=@{type=$subnetType;name='hpc'}
Assert-Guard 'implicit default outbound' $subnet $true
$subnet["$subnetType/defaultOutboundAccess"]=$true
Assert-Guard 'explicit default outbound' $subnet $true
$subnet["$subnetType/defaultOutboundAccess"]=$false
Assert-Guard 'subnet before associations' $subnet $false
$subnet["$subnetType/sharingScope"]='Tenant'
Assert-Guard 'shared compute subnet' $subnet $true
$subnet.Remove("$subnetType/sharingScope")
$subnet["$subnetType/serviceEndpoints[*]"]=@(@{})
Assert-Guard 'service_endpoint still maps to the ARM serviceEndpoints list' $subnet $true
$subnet.Remove("$subnetType/serviceEndpoints[*]")
$subnet["$subnetType/natGateway.id"]="$foreign/natGateways/nat-$lab"
Assert-Guard 'external NAT' $subnet $true
$subnet["$subnetType/natGateway.id"]="$net/natGateways/nat-$lab"
Assert-Guard 'lab NAT' $subnet $false
$subnet.name='sql-endpoint'
$subnet["$subnetType/privateEndpointNetworkPolicies"]='NetworkSecurityGroupEnabled'
Assert-Guard 'NAT on SQL network' $subnet $true
$subnet.Remove("$subnetType/natGateway.id")
$subnet["$subnetType/networkSecurityGroup.id"]="$net/networkSecurityGroups/nsg-$lab-sql"
Assert-Guard 'SQL NSG' $subnet $false
$subnet["$subnetType/privateEndpointNetworkPolicies"]='RouteTableEnabled'
Assert-Guard 'SQL endpoint ignoring its NSG' $subnet $true
$subnet.Remove("$subnetType/privateEndpointNetworkPolicies")
Assert-Guard 'SQL endpoint missing network policies' $subnet $true
$subnet["$subnetType/privateEndpointNetworkPolicies"]='NetworkSecurityGroupEnabled'
$subnet["$subnetType/routeTable.id"]='unexpected'
Assert-Guard 'external route table' $subnet $true
Assert-Guard 'extra subnet' @{type=$subnetType;name='other';"$subnetType/defaultOutboundAccess"=$false} $true
Assert-Guard 'reserved NSG probe' @{type='Microsoft.Network/networkSecurityGroups';location=$region;name="deny-probe-$lab"} $true
$pip.name="pip-$lab-egress"
Assert-Guard 'standard public IP' $pip $false
$pip["$($pip.type)/ddosSettings.protectionMode"]='Enabled'
Assert-Guard 'paid DDoS option' $pip $true
$nat.Remove($natAlias)
$nat["$($nat.type)/publicIpPrefixes[*]"]=@(@{})
Assert-Guard 'NAT with separate public prefix' $nat $true

$dbType='Microsoft.Sql/servers/databases'
$db=@{
    type=$dbType; location=$region; name='HPCScheduler'
    "$dbType/sku.name"='S3'; "$dbType/requestedBackupStorageRedundancy"='Local'
}
Assert-Guard 'local SQL backup' $db $false
$db["$dbType/requestedBackupStorageRedundancy"]='Geo'
Assert-Guard 'geo backup' $db $true
$db["$dbType/requestedBackupStorageRedundancy"]='Local'
$db["$dbType/sourceDatabaseId"]='external'
Assert-Guard 'clone from another DB' $db $true
Assert-Guard 'platform master' @{type=$dbType;name='master'} $false

$json = $policy | ConvertTo-Json -Depth 80 -Compress
# Do not rely on serialized object key order when counting policy expressions.
function Get-CountField($Tree) {
    if ($Tree -is [Collections.IDictionary]) {
        if ($Tree.Contains('count')) { $Tree['count'].field }
        foreach ($value in $Tree.Values) { Get-CountField $value }
    } elseif ($Tree -is [array]) {
        foreach ($value in $Tree) { Get-CountField $value }
    }
}
foreach ($group in Get-CountField $policy | Group-Object) {
    if ($group.Count -gt 5) { throw "Too many count expressions for $($group.Name)" }
}
$aliases = @([regex]::Matches($json,'"field":"(Microsoft\.[^"]+)"') |
    ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
if ($aliases.Count -lt 32) { throw 'Expected additional VS50 provider aliases.' }
Write-Host "PASS $($checks.Count) VisualStudio50 policy cases, $($aliases.Count) unique provider aliases (local model)"
if ($requestedSubscription -ne [guid]::Empty -and $null -ne $requestedSubscription) {
    # Optional live check. No registration and no assignment.
    foreach ($namespace in 'Microsoft.Compute','Microsoft.Network','Microsoft.Sql') {
        $advertised = & az provider show --subscription $requestedSubscription --namespace $namespace --expand 'resourceTypes/aliases' --query 'resourceTypes[].aliases[].name' --only-show-errors --output tsv
        if ($LASTEXITCODE -ne 0 -or !$advertised) { throw "Provider metadata unavailable for $namespace" }
        foreach ($alias in $aliases) {
            if ($alias.StartsWith("$namespace/") -and $alias -notin $advertised) { throw "Missing $alias" }
        }
    }
    Write-Host "PASS $($aliases.Count) policy aliases in selected subscription"
}
