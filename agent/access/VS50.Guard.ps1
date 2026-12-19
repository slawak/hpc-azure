# The definition belongs to exactly one lab. Keep the base constraints, including
# the NSG deny probe, and append stricter rules derived from the operator's plan.
# https://learn.microsoft.com/azure/governance/policy/concepts/definition-structure-policy-rule
# https://learn.microsoft.com/azure/governance/policy/how-to/author-policies-for-arrays

function Get-VS50SubnetViolation($Prefix, $NameField, $NetworkRoot, $LabId) {
    # Subnet associations happen after subnet creation. Missing associations
    # are valid during deployment and teardown. A foreign association is never valid.
    foreach ($subnet in 'hpc','sql-endpoint') {
        $suffix = if ($subnet -eq 'hpc') { 'nodes' } else { 'sql' }
        $nsg = "$NetworkRoot/networkSecurityGroups/nsg-$LabId-$suffix"
        @{ allOf = @(
            @{field=$NameField; equals=$subnet}
            @{field="$($Prefix)networkSecurityGroup.id"; exists='true'}
            @{field="$($Prefix)networkSecurityGroup.id"; notEquals=$nsg}
        ) }
    }
    @{field=$NameField; notIn=@('hpc','sql-endpoint')}
    @{field="$($Prefix)routeTable.id"; exists='true'}
    $outbound = $Prefix.Replace('virtualNetworks','virtualnetworks') + 'defaultOutboundAccess'
    # AzureRM 5.16 sends an explicit value, with true as the provider default.
    # https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/internal/services/network/resources/subnet/r_create.go#L79-L98
    @{field=$outbound; notEquals='false'}
    # https://learn.microsoft.com/azure/private-link/disable-private-endpoint-network-policy
    @{allOf=@(
        @{field=$NameField; equals='sql-endpoint'}
        @{field="$($Prefix)privateEndpointNetworkPolicies"; notEquals='NetworkSecurityGroupEnabled'}
    )}
    @{ allOf = @(
        @{field="$($Prefix)natGateway.id"; exists='true'}
        @{ anyOf = @(
            @{field=$NameField; notEquals='hpc'}
            @{field="$($Prefix)natGateway.id"; notEquals="$NetworkRoot/natGateways/nat-$LabId"}
        ) }
    ) }
    foreach ($collection in 'delegations','serviceEndpoints','serviceEndpointPolicies') {
        @{count=@{field="$Prefix$collection[*]"}; greater=0}
    }
}

function Get-VS50Guard($Plan, $Paths, $Rules) {
    $id = $Plan.labId
    $nodes = 'HN01','DC01','CN01','CN02'
    $allowed = 'Standard_D2s_v5','Standard_D4s_v5'
    $names = if ($Plan.nodeSizes -is [Collections.IDictionary]) {
        $Plan.nodeSizes.Keys
    } else { $Plan.nodeSizes.PSObject.Properties.Name }
    if ($Plan.profile -cne 'Infra' -or $Plan.edition -cne 'VisualStudio50' -or
        $id -cnotmatch '\A[a-z][a-z0-9]{1,14}-[a-f0-9]{8}\z' -or
        $Plan.subscriptionId -cnotmatch '\A[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}\z' -or
        $Paths.Lab -ine "/subscriptions/$($Plan.subscriptionId)/resourceGroups/rg-$id" -or
        (@($names | Sort-Object) -join ',') -cne 'CN01,CN02,DC01,HN01' -or
        @($Plan.vmSizes | Where-Object { $_ -cnotin $allowed }).Count) {
        throw 'Invalid VisualStudio50 policy inputs.'
    }

    # Always return an independent JSON tree. Hashes of the unmodified base
    # policy and the VS50 generator can therefore be verified separately.
    $rule = ConvertTo-Json -InputObject $Rules -Depth 80 | ConvertFrom-Json -AsHashtable -Depth 80
    if ($rule['then'].effect -cne 'deny' -or !$rule['if'].anyOf.Count) {
        throw 'Expected the base deny policy.'
    }
    $net = "$($Paths.Lab)/providers/Microsoft.Network"
    $vnet = "$net/virtualNetworks/vnet-$id"
    $vm = 'Microsoft.Compute/virtualMachines'
    $disk = 'Microsoft.Compute/disks'
    $nic = 'Microsoft.Network/networkInterfaces'
    $pe = 'Microsoft.Network/privateEndpoints'
    $pip = 'Microsoft.Network/publicIPAddresses'
    $database = 'Microsoft.Sql/servers/databases'
    $vnetType = 'Microsoft.Network/virtualNetworks'
    $nicList = "$vm/networkProfile.networkInterfaces[*]"
    $os = "$vm/storageProfile.osDisk"
    $data = "disk-$id-adds"
    $sqlNic = "nic-$id-sql"
    $osNames = @()
    $nicNames = @()

    # Each VM is tied to one size, one named OS disk and the matching NIC.
    # One length check plus four per-node counts reaches the limit of five
    # field-count expressions on this array. Do not duplicate these conditions.
    $vmViolations = @(
        @{count=@{field=$nicList}; notEquals=1}
        @{field="$os.createOption"; notEquals='FromImage'}
        @{field="$os.managedDisk.storageAccountType"; notEquals='StandardSSD_LRS'}
        @{field="$os.diskSizeGB"; greater=128}
        @{field="$vm/securityProfile.securityType"; notEquals='TrustedLaunch'}
        @{field="$vm/securityProfile.uefiSettings.secureBootEnabled"; notEquals='true'}
        @{field="$vm/securityProfile.uefiSettings.vTpmEnabled"; notEquals='true'}
    )
    foreach ($node in $nodes) {
        $size = $Plan.nodeSizes.$node
        if ($size -isnot [string] -or $size -cnotin $allowed -or $size -cnotin $Plan.vmSizes) {
            throw "Unexpected VisualStudio50 size for $node."
        }
        $vmName = "$id-$($node.ToLowerInvariant())"
        $osNames += "os-$vmName"
        $nicNames += "nic-$vmName"
        $vmViolations += @{ allOf=@(
            @{field='name'; equals=$vmName}
            @{anyOf=@(
                @{field="$vm/hardwareProfile.vmSize"; notEquals=$size}
                @{field="$vm/osProfile.computerName"; notEquals=$node}
                @{field="$os.name"; notEquals="os-$vmName"}
                @{count=@{
                    field=$nicList
                    where=@{field="$nicList.id"; equals="$net/networkInterfaces/nic-$vmName"}
                }; notEquals=1}
            )}
        ) }
    }

    # https://learn.microsoft.com/azure/virtual-machines/disks-restrict-import-export-overview
    # The OS disk may inherit the image size. Only the dedicated AD disk
    # explicitly requests both network controls from azurerm_managed_disk.
    $diskViolations = @(
        @{field='name'; notIn=($osNames + $data)}
        @{field="$disk/sku.name"; notEquals='StandardSSD_LRS'}
        @{field="$disk/diskSizeGB"; greater=128}
        @{allOf=@(
            @{field='name'; in=$osNames}
            @{field="$disk/creationData.createOption"; notEquals='FromImage'}
        )}
        @{allOf=@(
            @{field='name'; equals=$data}
            @{anyOf=@(
                @{field="$disk/diskSizeGB"; notEquals=32}
                @{field="$disk/creationData.createOption"; notEquals='Empty'}
                @{field="$disk/networkAccessPolicy"; notEquals='DenyAll'}
                @{field="$disk/publicNetworkAccess"; notEquals='Disabled'}
            )}
        )}
    )

    # Keep both the standalone NIC and VM-side references within this group.
    # A private endpoint creates its own NIC and receives a deterministic name.
    # https://learn.microsoft.com/azure/private-link/manage-private-endpoint
    $ips = "$nic/ipConfigurations[*]"
    $subnetId = "$nic/ipconfigurations[*].subnet.id"
    $nicViolations = @(
        @{field='name'; notIn=($nicNames + $sqlNic)}
        @{field="$nic/enableIPForwarding"; equals='true'}
        @{field="$nic/networkSecurityGroup.id"; exists='true'}
        @{count=@{field=$ips}; notEquals=1}
        @{allOf=@(
            @{field='name'; in=$nicNames}
            @{count=@{field=$ips; where=@{field=$subnetId; equals="$vnet/subnets/hpc"}}; notEquals=1}
        )}
        @{allOf=@(
            @{field='name'; equals=$sqlNic}
            @{count=@{field=$ips; where=@{field=$subnetId; equals="$vnet/subnets/sql-endpoint"}}; notEquals=1}
        )}
        foreach ($group in 'applicationGatewayBackendAddressPools','loadBalancerBackendAddressPools',
                'loadBalancerInboundNatRules','applicationSecurityGroups') {
            @{count=@{field="$ips.$group[*]"}; greater=0}
        }
    )
    $peIps = "$pe/ipConfigurations[*]"
    $peViolations = @(
        @{field="$pe/customNetworkInterfaceName"; notEquals=$sqlNic}
        @{field="$pe/subnet.id"; notEquals="$vnet/subnets/sql-endpoint"}
        @{count=@{field=$peIps}; notEquals=1}
        @{count=@{field=$peIps; where=@{field="$peIps.privateIPAddress"; equals='10.77.1.10'}}; notEquals=1}
    )

    # Azure accepts subnet properties inline and through the child resource.
    # Apply the same restrictions to both paths, including nested array counts.
    $prefixes = "$vnetType/addressSpace.addressPrefixes[*]"
    $inline = "$vnetType/subnets[*]"
    $vnetViolations = @(
        @{field="$vnetType/enableDdosProtection"; equals='true'}
        @{field="$vnetType/ddosProtectionPlan.id"; exists='true'}
        @{count=@{field=$prefixes}; notEquals=1}
        @{count=@{field=$prefixes; where=@{field=$prefixes; equals='10.77.0.0/16'}}; notEquals=1}
        @{count=@{
            field=$inline
            where=@{anyOf=@(Get-VS50SubnetViolation "$inline." "$inline.name" $net $id)}
        }; greater=0}
    )
    $pipViolations = @(
        @{field="$pip/ddosSettings.protectionMode"; equals='Enabled'}
        @{field="$pip/ddosSettings.ddosProtectionPlan.id"; exists='true'}
        @{field="$pip/publicIPPrefix.id"; exists='true'}
        @{field="$pip/linkedPublicIPAddress.id"; exists='true'}
        @{field="$pip/servicePublicIPAddress.id"; exists='true'}
    )

    $byType = [ordered]@{
        $vm = $vmViolations
        $disk = $diskViolations
        $nic = $nicViolations
        $pe = $peViolations
        $vnetType = $vnetViolations
        "$vnetType/subnets" = @(Get-VS50SubnetViolation "$vnetType/subnets/" 'name' $net $id)
        $pip = $pipViolations
        'Microsoft.Network/natGateways' = @(
            @{count=@{field='Microsoft.Network/natGateways/publicIpPrefixes[*]'}; greater=0}
        )
        # Match the SQL 2025-01-01 CREATE payload from AzureRM 5.16.0.
        # https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/internal/services/mssql/resources/mssql_database/r_create.go#L190-L205
        $database = @(
            @{allOf=@(
                @{field='name'; notEquals='master'}
                @{anyOf=@(
                    @{field="$database/requestedBackupStorageRedundancy"; notEquals='Local'}
                    @{field="$database/zoneRedundant"; equals='true'}
                    @{field="$database/sourceDatabaseId"; exists='true'}
                    @{allOf=@(
                        @{field="$database/createMode"; exists='true'}
                        @{field="$database/createMode"; notEquals='Default'}
                    )}
                )}
            )}
        )
    }
    foreach ($type in $byType.Keys) {
        $rule['if'].anyOf += @{allOf=@(
            @{field='type'; equals=$type}
            @{anyOf=$byType[$type]}
        )}
    }
    return $rule
}
