#requires -Version 7.4
[CmdletBinding()]
param([guid]$CheckAliasesInSubscription)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Exercise the generated deny policy, not a second list of accepted SKUs.
# As in VS50Guard, the local evaluator uses normalized aliases. Azure decides
# applicability. The optional alias lookup is for the operator account only.
$requestedSubscription = $CheckAliasesInSubscription
. "$PSScriptRoot/Guard.Tests.ps1" 6>$null
. "$PSScriptRoot/../access/Access.Model.ps1"
$checks.Clear()
$plan = @{
    profile='Infra'; authentication='LocalCertificate'; location='swedencentral'; caNode='CA01'
    labId=$lab; resourceGroup='rg-operator-selected'; subscriptionId=$scope.Split('/')[2]
    principalId=$parameters.sqlAdminObjectId; lease=[guid]::NewGuid().ToString()
    role=[guid]::NewGuid().ToString(); grants=@{Group=[guid]::NewGuid().ToString()}
    vmSizes=@('Standard_D4s_v5')
}
$paths = Get-AccessPaths $plan
$scope = $paths.Lab
$parameters.labScope = $scope
$parameters.location = $plan.location
$parameters.vmSizes = $plan.vmSizes
$base = Get-PolicyBodies $plan $paths
$policy = $base.definition.properties.policyRule
$actions = @(Get-AgentActions $plan)
$sizeField = "$vmType/hardwareProfile.vmSize"
$image = @{
    type=$vmType; location=$plan.location; name="$lab-cl01"
    $sizeField='Standard_D4s_v5'
    "$vmType/storageProfile.imageReference.publisher"='MicrosoftWindowsServer'
    "$vmType/storageProfile.imageReference.offer"='WindowsServer'
    "$vmType/storageProfile.imageReference.sku"='2025-datacenter-g2'
}
Assert-Guard '07 denies CL01 even when it uses a server SKU' $image $true
$image.name = "$lab-ca01"
Assert-Guard '07 accepts CA01' $image $false

$plan.clientVmSize='Standard_D2as_v7'
$plan.vmSizes += $plan.clientVmSize
$parameters.vmSizes = $plan.vmSizes
$bodies = Get-PolicyBodies $plan $paths
$policy = $bodies.definition.properties.policyRule
$role = (Get-RoleBody $plan $paths).properties
if ($policy.then.effect -cne 'deny' -or $bodies.assignment.properties.enforcementMode -cne 'Default' -or
    $bodies.assignment.properties.parameters.labScope.value -cne $scope -or
    $paths.Assignments.Count -ne 1 -or $paths.Assignments.Group.scope -cne $scope -or
    ($role.assignableScopes -join ',') -cne $scope -or $role.permissions.Count -ne 1 -or
    $role.permissions[0].dataActions.Count -or (Compare-Object $actions $role.permissions[0].actions -CaseSensitive) -or
    !(Get-DefinitionHashes $plan).Contains('Client09.Guard.ps1')) {
    throw 'Run 09 must keep the original role, single group assignment and pinned deny guard.'
}
$net = "$scope/providers/Microsoft.Network"
$vnet = "$net/virtualNetworks/vnet-$lab"
$refs = "$vmType/networkProfile.networkInterfaces[*]"
$os = "$vmType/storageProfile.osDisk"
$nicType = 'Microsoft.Network/networkInterfaces'
$ips = "$nicType/ipConfigurations[*]"
$nodes = [ordered]@{DC01=4; CA01=5; HN01=10; CN01=11; CN02=12; CL01=20}
foreach ($node in $nodes.Keys) {
    $name = "$lab-$($node.ToLowerInvariant())"
    $vm = $image + @{
        "$vmType/osProfile.computerName"=$node
        "$vmType/securityProfile.securityType"='TrustedLaunch'
        "$vmType/securityProfile.uefiSettings.secureBootEnabled"='true'
        "$vmType/securityProfile.uefiSettings.vTpmEnabled"='true'
        "$os.createOption"='FromImage'; "$os.name"="os-$name"
        "$os.managedDisk.storageAccountType"='StandardSSD_LRS'
        # Supply both length and the unique member's alias as in the ARM record.
        $refs=@(@{}); "$refs.id"="$net/networkInterfaces/nic-$name"
    }
    $vm.name=$name
    if ($node -eq 'HN01') { $vm['identity.type']='SystemAssigned' }
    if ($node -eq 'CL01') { $vm[$sizeField]=$plan.clientVmSize }
    Assert-Guard "09 approved $node" $vm $false
    $other = $vm.Clone()
    $other[$sizeField] = if ($node -eq 'CL01') { 'Standard_D4s_v5' } else { $plan.clientVmSize }
    Assert-Guard "09 swapped SKU for $node" $other $true
    $nic = @{
        type=$nicType; location=$plan.location; name="nic-$name"
        $ips=@(@{}); "$ips.subnet.id"="$vnet/subnets/hpc"
        "$ips.privateIPAddress"="10.77.0.$($nodes[$node])"; "$ips.privateIPAllocationMethod"='Static'
    }
    Assert-Guard "09 approved NIC $node" $nic $false
    $other = $nic.Clone()
    $other["$ips.privateIPAddress"] = if ($node -eq 'CL01') { '10.77.0.10' } else { '10.77.0.20' }
    Assert-Guard "09 swapped address $node" $other $true
}
function Assert-Mutation($Item,$Field,$Value) {
    $bad = $Item.Clone()
    $bad[$Field] = $Value
    Assert-Guard "09 CL01 refuses $($Item.type) $Field" $bad $true
}
Assert-Mutation $vm name "$lab-cl02"
Assert-Mutation $vm 'identity.type' 'SystemAssigned'
Assert-Mutation $vm "$os.name" "os-$lab-cn01"
Assert-Mutation $vm "$refs.id" "$net/networkInterfaces/nic-$lab-cn01"
Assert-Mutation $vm "$vmType/osProfile.computerName" 'HN01'
Assert-Mutation $vm $refs @(@{},@{})
Assert-Mutation $vm $diskAlias @(@{})
Assert-Mutation $nic name "nic-$lab-cl02"
Assert-Mutation $nic "$ips.privateIPAllocationMethod" 'Dynamic'
Assert-Mutation $nic "$ips.subnet.id" "$vnet/subnets/sql-endpoint"
Assert-Mutation $nic $ips @(@{"$ips.publicIPAddress"=@{id='foreign'}})
Assert-Mutation $nic $ips @(@{},@{})
Assert-Mutation $nic "$nicType/enableIPForwarding" $true
$disk = @{
    type='Microsoft.Compute/disks'; location=$plan.location; name="os-$lab-cl01"
    'Microsoft.Compute/disks/sku.name'='StandardSSD_LRS'
}
Assert-Guard 'approved CL01 OS disk' $disk $false
Assert-Mutation $disk name "os-$lab-cl02"
Assert-Mutation $disk 'Microsoft.Compute/disks/sku.name' 'Premium_LRS'
foreach ($sku in 'Standard_D2s_v5','Standard_D4s_v5') {
    $plan.clientVmSize = $sku
    $plan.vmSizes = @('Standard_D4s_v5')
    if ($sku -cne 'Standard_D4s_v5') { $plan.vmSizes += $sku }
    $parameters.vmSizes = $plan.vmSizes
    $policy = (Get-PolicyBodies $plan $paths).definition.properties.policyRule
    $vm[$sizeField] = $sku
    Assert-Guard "approved client fallback $sku" $vm $false
    Assert-Mutation $vm $sizeField 'Standard_D2as_v7'
}
$plan.vmSizes += 'Standard_D64s_v5'
try {
    $null = Get-PolicyBodies $plan $paths
    throw 'Accepted an extra SKU.'
} catch { if ($_.Exception.Message -notmatch 'Run 09 requires') { throw } }

Write-Host "PASS $($checks.Count) Run 09 policy fixtures and unchanged local Infra rights (offline)."
if ($requestedSubscription) {
    $json = $policy | ConvertTo-Json -Depth 80 -Compress
    $used = @([regex]::Matches($json,'"field":"(Microsoft\.[^"]+)"') |
        ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
    Assert-SubscriptionAliases $requestedSubscription $used
}
