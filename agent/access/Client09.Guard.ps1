# Additional deny conditions for the local six-VM allocation. The base policy
# retains its SQL, location, VM image, identity and DC-only data disk checks.
function Add-Client09Rules($Rules,$Plan,$Paths) {
    $id = $Plan.labId
    $expectedScope = "/subscriptions/$($Plan.subscriptionId)/resourceGroups/$(Get-AccessResourceGroupName $Plan)"
    if ($Paths.Lab -cne $expectedScope -or $id -cnotmatch '\A[a-z][a-z0-9]{1,14}-[a-f0-9]{8}\z') {
        throw 'Run 09 requires the exact local lab group and ID.'
    }
    $net = "$expectedScope/providers/Microsoft.Network"
    $vnet = "$net/virtualNetworks/vnet-$id"
    $vm = 'Microsoft.Compute/virtualMachines'
    $nic = 'Microsoft.Network/networkInterfaces'
    $disk = 'Microsoft.Compute/disks'
    $os = "$vm/storageProfile.osDisk"
    $refs = "$vm/networkProfile.networkInterfaces[*]"
    $ips = "$nic/ipConfigurations[*]"
    $sqlNic = "nic-$id-sql"
    $addresses = [ordered]@{
        DC01='10.77.0.4'; CA01='10.77.0.5'; HN01='10.77.0.10'
        CN01='10.77.0.11'; CN02='10.77.0.12'; CL01='10.77.0.20'
    }
    # Count once, then compare the only array member. Azure Policy caps the
    # number of field-count expressions per array, so avoid six separate counts.
    # https://learn.microsoft.com/azure/governance/policy/how-to/author-policies-for-arrays
    $vmViolations = @(
        @{count=@{field=$refs}; notEquals=1}
        @{field="$os.createOption"; notEquals='FromImage'}
        @{field="$os.managedDisk.storageAccountType"; notEquals='StandardSSD_LRS'}
        @{field="$vm/securityProfile.securityType"; notEquals='TrustedLaunch'}
        @{field="$vm/securityProfile.uefiSettings.secureBootEnabled"; notEquals='true'}
        @{field="$vm/securityProfile.uefiSettings.vTpmEnabled"; notEquals='true'}
    )
    $nicViolations = @(
        @{count=@{field=$ips}; notEquals=1}
        @{field="$nic/enableIPForwarding"; equals='true'}
        @{field="$nic/networkSecurityGroup.id"; exists='true'}
        @{allOf=@(
            @{field='name'; equals=$sqlNic}
            @{field="$nic/ipconfigurations[*].subnet.id"; notEquals="$vnet/subnets/sql-endpoint"}
        )}
    )
    $nics = @($sqlNic)
    $disks = @("disk-$id-adds")
    foreach ($node in $addresses.Keys) {
        $name = "$id-$($node.ToLowerInvariant())"
        $size = if ($node -ceq 'CL01') { $Plan.clientVmSize } else { 'Standard_D4s_v5' }
        $vmViolations += @{allOf=@(
            @{field='name'; equals=$name}
            @{anyOf=@(
                @{field="$vm/hardwareProfile.vmSize"; notEquals=$size}
                @{field="$vm/osProfile.computerName"; notEquals=$node}
                @{field="$os.name"; notEquals="os-$name"}
                @{field="$refs.id"; notEquals="$net/networkInterfaces/nic-$name"}
            )}
        )}
        $nicViolations += @{allOf=@(
            @{field='name'; equals="nic-$name"}
            @{anyOf=@(
                @{field="$nic/ipconfigurations[*].subnet.id"; notEquals="$vnet/subnets/hpc"}
                @{field="$nic/ipconfigurations[*].privateIPAllocationMethod"; notEquals='Static'}
                @{field="$ips.privateIPAddress"; notEquals=$addresses[$node]}
            )}
        )}
        $nics += "nic-$name"
        $disks += "os-$name"
    }
    $nicViolations += @{field='name'; notIn=$nics}
    $Rules['if'].anyOf += @(
        @{allOf=@(@{field='type'; equals=$vm}, @{anyOf=$vmViolations})}
        @{allOf=@(@{field='type'; equals=$nic}, @{anyOf=$nicViolations})}
        @{allOf=@(
            @{field='type'; equals=$disk}
            @{anyOf=@(
                @{field='name'; notIn=$disks}
                @{field="$disk/sku.name"; notEquals='StandardSSD_LRS'}
            )}
        )}
    )
}
