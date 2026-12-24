. "$PSScriptRoot/../AccessMode.ps1"
# Read the deployment back from ARM. The local state alone cannot establish
# the identity of a machine, the current subnet attachment or the live SQL path.
function Read-McmTfArm($Context,[string]$Id,[string]$Version='2025-05-01') {
    $scope = $Context.Topology.Scope
    if (($Id -ine $scope -and !$Id.StartsWith("$scope/",[StringComparison]::OrdinalIgnoreCase)) -or
        $Id -notmatch '^/[A-Za-z0-9./-]+\z' -or $Id.Contains('..')) { throw 'Refusing foreign ARM path.' }
    $uri = "https://management.azure.com$($Id)?api-version=$Version"
    $json = & /usr/bin/az rest --method get --url $uri --subscription $Context.Manifest.subscriptionId --output json --only-show-errors
    if ($LASTEXITCODE) { throw 'Cannot verify ARM resource.' }
    $answer = ($json -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    if ($Id -ine "$scope/resources" -and ($answer.id -ine $Id -or $answer.location -ine 'swedencentral' -or
        $answer.properties.provisioningState -ine 'Succeeded')) { throw "Resource not ready on expected target $Id." }
    $answer
}

function Assert-McmTfLease($Context,[int]$ReserveSeconds) {
    $m = $Context.Manifest
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    if ([long]$m.expiresUtc -le $now + $ReserveSeconds -or [long]$m.expiresUtc -gt [long]$m.expiresUnix -or
        [long]$m.expiresUnix -gt $now + (Get-McmLeaseLimit $m)) { throw 'Too little approved time remaining or invalid lease.' }
    $group = Read-McmTfArm $Context $Context.Topology.Scope '2022-09-01'
    if ($group.tags.purpose -cne 'McmStandard24' -or $group.tags.hpcLab -cne $m.labId -or
        $group.tags.hpcLease -cne $m.lease -or !(Test-McmGroupMode $m $group.tags) -or
        $group.tags.hpcExpiry -cne [string]$m.expiresUnix) {
        throw 'Changed group or cleanup markers.'
    }
}

function Assert-McmTfInventory($Context,[switch]$Empty) {
    $t = $Context.Topology
    $answer = Read-McmTfArm $Context "$($t.Scope)/resources" '2021-04-01'
    if ($answer.value -isnot [array] -or $answer['nextLink']) { throw 'Expected a complete resource list.' }
    $seen = @{}
    $ids = @($t.Ids.Values) + @($t.Nodes.Values.Disk)
    $assigned = @($Context.Manifest.accessResourceIds)
    if (!$Context.Manifest['manualCleanup'] -and !$Context.Manifest['run10']) {
        $assigned += "$($t.Scope)/providers/Microsoft.Authorization/roleAssignments/$($Context.Manifest.timerGrant)"
    }
    foreach ($row in $answer.value) {
        if ($row.id -in $assigned -and
            $row.id -match ('^'+[regex]::Escape($t.Scope)+'/providers/Microsoft\.Authorization/(roleAssignments|policyAssignments)/[a-z0-9-]+\z')) { continue }
        if ($Empty -or $row.id -notin $ids -or $seen[$row.id]) { throw 'Unexpected resource in the MCM group.' }
        $seen[$row.id]=$true
    }
    # The subnet is a child resource. Some ARM list versions only return the VNet.
    if (!$Empty) {
        foreach ($id in $ids) {
            if ($id -ne $t.Ids['azurerm_subnet.nodes'] -and !$seen[$id]) { throw "Missing resource $id." }
        }
    }
}

# https://learn.microsoft.com/rest/api/virtualnetwork/virtual-networks/get
# https://learn.microsoft.com/rest/api/virtualnetwork/network-security-groups/get
function Assert-McmTfNetwork($Context) {
    $map = $Context.Topology.Ids
    $net = (Read-McmTfArm $Context $map['azurerm_virtual_network.lab']).properties
    $subnetId = $map['azurerm_subnet.nodes']
    $natId = $map['azurerm_nat_gateway.egress']
    $pipId = $map['azurerm_public_ip.egress']
    $nsgId = $map['azurerm_network_security_group.nodes']
    if ($net['virtualNetworkPeerings'] -or ($net.addressSpace.addressPrefixes -join ',') -ne '10.77.0.0/16' -or
        $net.subnets.Count -ne 1 -or $net.subnets[0].id -ine $subnetId) { throw 'Unexpected VNet connection.' }
    $subnet = $net.subnets[0].properties
    $prefix = if ($subnet['addressPrefixes']) { $subnet.addressPrefixes -join ',' } else { $subnet.addressPrefix }
    if ($prefix -ne '10.77.0.0/24' -or $subnet['routeTable'] -or $subnet['serviceEndpoints'] -or
        $subnet['delegations'] -or $subnet['privateEndpoints'] -or $subnet.defaultOutboundAccess -ne $false -or
        $subnet.natGateway.id -ine $natId -or $subnet.networkSecurityGroup.id -ine $nsgId) { throw 'Unexpected subnet attachment.' }
    $nsg = Read-McmTfArm $Context $nsgId
    Assert-McmTfRules $nsg.properties.securityRules -Arm -Run10:([bool]$Context.Manifest['run10'])
    $nat = Read-McmTfArm $Context $natId
    $pip = Read-McmTfArm $Context $pipId
    if ($nat.sku.name -ine 'Standard' -or $nat.properties.publicIpAddresses.Count -ne 1 -or
        $nat.properties.publicIpAddresses[0].id -ine $pipId -or $nat.properties['publicIpPrefixes'] -or
        $nat.properties.subnets.Count -ne 1 -or $nat.properties.subnets[0].id -ine $subnetId -or
        $pip.sku.name -ine 'Standard' -or $pip.properties.publicIPAllocationMethod -ine 'Static' -or
        $pip.properties['ipConfiguration'] -or $pip.properties.natGateway.id -ine $natId) { throw 'Unexpected NAT path.' }
}

# https://learn.microsoft.com/rest/api/compute/virtual-machines/get?view=rest-compute-2025-04-01
# https://learn.microsoft.com/azure/templates/microsoft.compute/2024-03-02/disks
function Assert-McmTfDeployment($Context,$Lab) {
    Assert-McmInventory $Lab -Run10:([bool]$Context.Manifest['run10'])
    if ($Lab.subscription_id -ine $Context.Manifest.subscriptionId -or $Lab.lab_id -cne $Context.Manifest.labId) {
        throw 'Terraform output belongs to another lab.'
    }
    Assert-McmTfInventory $Context
    Assert-McmTfNetwork $Context
    $t = $Context.Topology
    $dataDisk = $t.Ids['azurerm_managed_disk.directory']
    $disk = Read-McmTfArm $Context $dataDisk '2024-03-02'
    if ($disk.properties.networkAccessPolicy -ne 'DenyAll' -or $disk.properties.publicNetworkAccess -ne 'Disabled' -or
        $disk.properties.diskSizeGB -ne 32 -or $disk.sku.name -ne 'StandardSSD_LRS' -or
        $disk.managedBy -ine $t.Nodes.DC01.Vm) { throw 'Unexpected AD volume.' }
    foreach ($name in $t.Nodes.Keys) {
        $node = $t.Nodes[$name]
        $vm = Read-McmTfArm $Context $node.Vm '2025-04-01'
        $p = $vm.properties
        $storage = $p.storageProfile
        $os = $storage.osDisk
        $image = $storage.imageReference
        $uefi = $p.securityProfile.uefiSettings
        if ($vm['identity'] -or $p.vmId -ine $Lab.vm_ids.$name -or $p.osProfile.computerName -ine $name -or
            $p.hardwareProfile.vmSize -ine $node.Size -or $p.networkProfile.networkInterfaces.Count -ne 1 -or
            $p.networkProfile.networkInterfaces[0].id -ine $node.Nic -or $storage.diskControllerType -ine $node.Controller -or
            $os.managedDisk.id -ine $node.Disk -or $os.diskSizeGB -ne $node.Capacity -or $os.managedDisk.storageAccountType -ine 'StandardSSD_LRS' -or
            $image.publisher -ne 'MicrosoftWindowsServer' -or $image.offer -ne 'WindowsServer' -or $image.sku -ne '2025-datacenter-g2' -or
            ($t.Run10 -and ($image.version -cne $t.Image -or ($image['exactVersion'] -and $image.exactVersion -cne $t.Image))) -or
            !$uefi.secureBootEnabled -or !$uefi.vTpmEnabled) { throw "Unexpected or replaced VM $name." }
        if ($name -eq 'DC01') {
            if ($storage.dataDisks.Count -ne 1 -or $storage.dataDisks[0].managedDisk.id -ine $dataDisk -or
                $storage.dataDisks[0].lun -ne 0 -or $storage.dataDisks[0].caching -ine 'None') { throw 'Unexpected DC attachment.' }
        } elseif ($storage['dataDisks']) { throw 'Unexpected data disk.' }

        $nic = (Read-McmTfArm $Context $node.Nic).properties
        $ip = $nic.ipConfigurations[0].properties
        if ($nic['networkSecurityGroup'] -or $nic.enableIPForwarding -or !$nic.enableAcceleratedNetworking -or
            $nic.virtualMachine.id -ine $node.Vm -or $nic.ipConfigurations.Count -ne 1 -or
            $ip.subnet.id -ine $t.Ids['azurerm_subnet.nodes'] -or $ip.privateIPAddress -ne $node.Ip -or
            $ip.privateIPAllocationMethod -ine 'Static' -or $ip['publicIPAddress'] -or $ip['loadBalancerBackendAddressPools'] -or
            $ip['loadBalancerInboundNatRules'] -or ($nic.dnsSettings['dnsServers'] -join ',') -ne $node.Dns) {
            throw "Unexpected network interface $name."
        }
    }
}
