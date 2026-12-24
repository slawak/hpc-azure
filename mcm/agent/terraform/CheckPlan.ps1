# Run 08 has no managed group, cloud database, administrator bastion or agent identity on a VM.
# Reconstruct the expected objects independently of terraform show and the local state.
function Get-McmTfTopology($Manifest) {
    $id = $Manifest.labId
    if ($Manifest.lease -cnotmatch '^[a-f0-9]{8}-([a-f0-9]{4}-){3}[a-f0-9]{12}\z' -or
        $id -cne "hpcmcm08-$($Manifest.lease.Substring(0,8))" -or $Manifest.resourceGroup -cne "rg-$id" -or
        ([guid]$Manifest.subscriptionId).ToString() -ine $Manifest.subscriptionId -or
        $Manifest.location -cne 'swedencentral' -or $Manifest.profile -cne 'McmStandard24') {
        throw 'Invalid McmStandard24 target.'
    }
    $scope = "/subscriptions/$($Manifest.subscriptionId)/resourceGroups/rg-$id"
    $net = "$scope/providers/Microsoft.Network"
    $compute = "$scope/providers/Microsoft.Compute"
    $ips = @{DC01=4; CA01=5; CM01=6; SQL01=7; HN01=10; CN01=11; CN02=12}
    $run10 = [bool]$Manifest['run10']
    $image = 'latest'
    $extraPasswords = @()
    if ($run10) {
        if ($Manifest['imageVersion'] -isnot [string] -or $Manifest.imageVersion -cnotmatch '\A[0-9]+\.[0-9]+\.[0-9]+\z') {
            throw 'Run 10 requires a fixed image version.'
        }
        $image = $Manifest.imageVersion
        $ips.CL01=8
        $ips.OPS01=9
        $extraPasswords = @('hpcsubmit','hpcdenied')
    }
    $ids = @{
        'azurerm_virtual_network.lab'="$net/virtualNetworks/vnet-$id"
        'azurerm_subnet.nodes'="$net/virtualNetworks/vnet-$id/subnets/hpc"
        'azurerm_network_security_group.nodes'="$net/networkSecurityGroups/nsg-$id-nodes"
        'azurerm_public_ip.egress'="$net/publicIPAddresses/pip-$id-egress"
        'azurerm_nat_gateway.egress'="$net/natGateways/nat-$id"
        'azurerm_managed_disk.directory'="$compute/disks/disk-$id-adds"
    }
    $nodes = @{}
    foreach ($node in $ips.Keys) {
        $name = "$id-$($node.ToLowerInvariant())"
        $vm = "$compute/virtualMachines/$name"
        $nic = "$net/networkInterfaces/nic-$name"
        $ids[('azurerm_windows_virtual_machine.node["{0}"]' -f $node)] = $vm
        $ids[('azurerm_network_interface.node["{0}"]' -f $node)] = $nic
        $nodes[$node] = @{
            Vm=$vm; Nic=$nic; Disk="$compute/disks/os-$name"; Name=$name; Ip="10.77.0.$($ips[$node])"
            Size=if ($node -in 'CA01','DC01','CL01','OPS01') {'Standard_D2s_v5'} elseif ($node -in 'CM01','SQL01') {'Standard_D4s_v5'} else {'Standard_D4as_v7'}
            Capacity=if ($node -eq 'CM01') {256} else {128}
            Controller=if ($node -in 'HN01','CN01','CN02') {'NVMe'} else {'SCSI'}
            Dns=if ($node -notin 'DC01','CA01') {'10.77.0.4'} else {''}
        }
    }
    $subnet = $ids['azurerm_subnet.nodes']
    $nat = $ids['azurerm_nat_gateway.egress']
    # Association IDs are provider-specific. Check both endpoints against fixed ARM IDs.
    $links = @{
        'azurerm_subnet_network_security_group_association.nodes'=@{subnet_id=$subnet;network_security_group_id=$ids['azurerm_network_security_group.nodes']}
        'azurerm_subnet_nat_gateway_association.nodes'=@{subnet_id=$subnet;nat_gateway_id=$nat}
        'azurerm_nat_gateway_public_ip_association.egress'=@{nat_gateway_id=$nat;public_ip_address_id=$ids['azurerm_public_ip.egress']}
        'azurerm_virtual_machine_data_disk_attachment.directory'=@{managed_disk_id=$ids['azurerm_managed_disk.directory'];virtual_machine_id=$nodes.DC01.Vm}
    }
    $passwords = foreach ($key in (@($ips.Keys) + $extraPasswords + 'dsrm','join','job','pfx','setup','mcm_join','mcm_admin')) {
        'random_password.lab["{0}"]' -f $key
    }
    @{Scope=$scope;Run10=$run10;Image=$image;Ids=$ids;Links=$links;Nodes=$nodes;Passwords=@($passwords)}
}

# The same checks cover Terraform's snake_case and ARM's camelCase representations.
function Get-McmTfRuleValues($Rule,$Field) {
    $plural = if ($Field.EndsWith('Prefix')) { "$($Field)es" } else { "$($Field)s" }
    $parts = foreach ($key in $Field,$plural) {
        foreach ($value in $Rule[$key]) {
            if ($value) { $value -replace '/32$','' }
        }
    }
    ($parts | Sort-Object) -join ','
}

function Assert-McmTfRules($Rules,[switch]$Arm,[switch]$Run10) {
    $hpc = '10.77.0.10,10.77.0.11,10.77.0.12'
    $clients = "$hpc,10.77.0.7"
    $members = "$hpc,10.77.0.6,10.77.0.7"
    $all = "$hpc,10.77.0.4,10.77.0.5,10.77.0.6,10.77.0.7"
    if ($Run10) {
        $clients += ',10.77.0.8,10.77.0.9'
        $members = "$hpc,10.77.0.6,10.77.0.7,10.77.0.8,10.77.0.9"
        $all += ',10.77.0.8,10.77.0.9'
    }
    $expected = @{
        DenyRemoteDesktopAndWinRM="101 Inbound Deny * * * 3389,5985,5986"
        AllowWebEgress="130 Outbound Allow Tcp $all Internet 443,80"
        AllowActivation="140 Outbound Allow Tcp $all 20.118.99.224,40.83.235.53 1688"
    }
    foreach ($direction in 'Inbound','Outbound') {
        $expected["AllowCluster$direction"]="110 $direction Allow * $hpc $hpc *"
        $expected["AllowAdTcp$direction"]="111 $direction Allow Tcp $members 10.77.0.4 135,3268,389,445,464,49152-65535,53,88"
        $expected["AllowAdUdp$direction"]="112 $direction Allow Udp $members 10.77.0.4 123,389,464,53,88"
        $expected["AllowAdIcmp$direction"]="113 $direction Allow Icmp $members 10.77.0.4 *"
        if ($Run10) {
            $expected["AllowClientScheduler$direction"]="114 $direction Allow Tcp 10.77.0.8 10.77.0.10 443,5800,5801,5802,5969,5999"
            $expected["AllowOperationsRpc$direction"]="115 $direction Allow Tcp 10.77.0.9 10.77.0.6 135,445,49152-65535"
            $expected["AllowCrl$direction"]="116 $direction Allow Tcp $hpc,10.77.0.8,10.77.0.9 10.77.0.5 80"
        }
        $expected["AllowClientsToSite$direction"]="120 $direction Allow Tcp $clients 10.77.0.6 10123,443,445,80"
        $expected["AllowHeadToHpcSql$direction"]="121 $direction Allow Tcp 10.77.0.10 10.77.0.7 1433"
        $expected["DenyOther$direction"]="4096 $direction Deny * * * *"
    }
    foreach ($rule in $Rules) {
        $data = if ($Arm) { $rule.properties } else { $rule }
        $r = @{}
        foreach ($key in $data.Keys) { $r[$key.Replace('_','')] = $data[$key] }
        $src = Get-McmTfRuleValues $r sourceAddressPrefix
        $dst = Get-McmTfRuleValues $r destinationAddressPrefix
        $ports = Get-McmTfRuleValues $r destinationPortRange
        $actual = "$($r.priority) $($r.direction) $($r.access) $($r.protocol) $src $dst $ports"
        if ($actual -ine $expected[$rule.name] -or (Get-McmTfRuleValues $r sourcePortRange) -ne '*' -or
            $r['sourceApplicationSecurityGroups'] -or $r['destinationApplicationSecurityGroups'] -or
            $r['sourceApplicationSecurityGroupIds'] -or $r['destinationApplicationSecurityGroupIds']) {
            throw "Unexpected network security rule $($rule.name)."
        }
        $expected.Remove($rule.name)
    }
    if ($expected.Count) { throw 'Missing network security rule.' }
}

function Assert-McmTfCreate($Address,$Values,$Topology) {
    $v = $Values
    if ($Topology.Links.ContainsKey($Address)) {
        foreach ($key in $Topology.Links[$Address].Keys) {
            # IDs can be unknown in the initial create plan. Check all bindings again after apply.
            if ($v[$key] -and $v[$key] -ine $Topology.Links[$Address][$key]) { throw 'Foreign ARM association.' }
        }
        if ($Address -like '*attachment*' -and ($v.lun -ne 0 -or $v.caching -ne 'None')) { throw 'Wrong AD disk attachment.' }
        return
    }
    if ($Address -cin $Topology.Passwords) {
        if ($v.length -ne 32 -or $v.min_special -lt 2) { throw 'Unexpected password parameters.' }
        return
    }
    $target = $Topology.Ids[$Address]
    if ($v.name -cne $target.Split('/')[-1] -or $v.resource_group_name -ine $Topology.Scope.Split('/')[-1] -or
        ($Address -ne 'azurerm_subnet.nodes' -and $v.location -cne 'swedencentral')) { throw "Unexpected target $Address." }
    switch -Regex ($Address) {
        '^azurerm_windows_virtual_machine\.node\["([A-Z0-9]+)"\]$' {
            $name = $Matches[1]
            $node = $Topology.Nodes[$name]
            $os = $v.os_disk[0]
            $image = $v.source_image_reference[0]
            if ($v.size -ne $node.Size -or $v.computer_name -cne $name -or $v['identity'] -or
                $v.disk_controller_type -ine $node.Controller -or !$v.vtpm_enabled -or !$v.secure_boot_enabled -or
                $v.admin_username -cne 'hpclabadmin' -or !$v.provision_vm_agent -or $v['custom_data'] -or $v['user_data'] -or
                $os.name -cne "os-$($node.Name)" -or $os.disk_size_gb -ne $node.Capacity -or $os.storage_account_type -ne 'StandardSSD_LRS' -or
                $image.publisher -ne 'MicrosoftWindowsServer' -or $image.offer -ne 'WindowsServer' -or $image.sku -ne '2025-datacenter-g2' -or
                $image.version -cne $Topology.Image -or ($v['network_interface_ids'] -and ($v.network_interface_ids -join ',') -ne $node.Nic)) {
                throw "Unexpected VM profile $name."
            }
        }
        '^azurerm_network_interface\.node\["([A-Z0-9]+)"\]$' {
            $node = $Topology.Nodes[$Matches[1]]
            $ip = $v.ip_configuration[0]
            if ($v.ip_configuration.Count -ne 1 -or $ip.private_ip_address -ne $node.Ip -or $ip['public_ip_address_id'] -or
                $ip.private_ip_address_allocation -ne 'Static' -or $v['ip_forwarding_enabled'] -or
                ($ip['subnet_id'] -and $ip.subnet_id -ine $Topology.Ids['azurerm_subnet.nodes']) -or
                ($v['dns_servers'] -join ',') -ne $node.Dns -or !$v.accelerated_networking_enabled) { throw 'Unexpected NIC.' }
        }
        '^azurerm_network_security_group\.' { Assert-McmTfRules $v.security_rule -Run10:$Topology.Run10 }
        '^azurerm_virtual_network\.' {
            if (($v.address_space -join ',') -ne '10.77.0.0/16' -or $v['dns_servers']) { throw 'Unexpected VNet.' }
        }
        '^azurerm_subnet\.' {
            if (($v.address_prefixes -join ',') -ne '10.77.0.0/24' -or $v.default_outbound_access_enabled -ne $false -or
                $v.virtual_network_name -ne $Topology.Ids['azurerm_virtual_network.lab'].Split('/')[-1]) { throw 'Unexpected subnet.' }
        }
        '^azurerm_managed_disk\.' {
            if ($v.disk_size_gb -ne 32 -or $v.create_option -ne 'Empty' -or $v.storage_account_type -ne 'StandardSSD_LRS' -or
                $v.network_access_policy -ne 'DenyAll' -or $v.public_network_access_enabled -ne $false) { throw 'Unexpected AD disk.' }
        }
        '^azurerm_public_ip\.' {
            if ($v.sku -ne 'Standard' -or $v.allocation_method -ne 'Static') { throw 'Unexpected egress address.' }
        }
        '^azurerm_nat_gateway\.' { if ($v.sku_name -ne 'Standard') { throw 'Unexpected gateway.' } }
    }
}

# https://developer.hashicorp.com/terraform/internals/json-format
function Assert-McmTfPlan($Plan,$Manifest,[switch]$Destroy) {
    $topology = Get-McmTfTopology $Manifest
    if ($Plan.complete -ne $true -or $Plan.errored -ne $false -or $Plan.format_version -notmatch '^1\.' -or
        $Plan.variables.subscription_id.value -ine $Manifest.subscriptionId -or
        $Plan.variables.resource_group_name.value -cne $Manifest.resourceGroup -or
        $Plan.variables.run10.value -isnot [bool] -or $Plan.variables.run10.value -ne $topology.Run10 -or
        $Plan.variables.enable_bastion.value -ne $false -or $Plan.variables.image_version.value -cne $topology.Image) {
        throw 'Invalid Terraform plan or scope.'
    }
    $allowed = @($topology.Ids.Keys) + @($topology.Links.Keys) + $topology.Passwords
    $seen = @{}
    # Terraform omits resource_changes entirely for an already empty destroy.
    foreach ($entry in $Plan['resource_changes']) {
        $addr = $entry.address
        $change = $entry.change
        if ($entry.mode -ceq 'data' -and $addr -ceq 'data.azurerm_resource_group.lab' -and
            ($change.actions -join ',') -in 'read','no-op') { continue }
        $provider = if ($addr -cin $topology.Passwords) { 'random' } else { 'azurerm' }
        if ($entry.mode -cne 'managed' -or $addr -cnotin $allowed -or $seen[$addr] -or $entry['previous_address'] -or
            $entry.provider_name -cne "registry.terraform.io/hashicorp/$provider" -or
            $entry.type -cne $addr.Split('.')[0] -or $change.actions.Count -ne 1 -or $change['importing']) {
            throw "Unexpected Terraform object $addr."
        }
        $seen[$addr] = $true
        if (!$Destroy) {
            if ($change.actions[0] -cne 'create' -or $change.before) { throw 'Fresh creates only.' }
            Assert-McmTfCreate $addr $change.after $topology
        } else {
            if ($change.actions[0] -cne 'delete' -or $change.after) { throw 'Destruction only.' }
            if ($provider -eq 'random') { continue }
            if ($topology.Links.ContainsKey($addr)) {
                foreach ($key in $topology.Links[$addr].Keys) {
                    if ($change.before[$key] -ine $topology.Links[$addr][$key]) { throw 'Foreign destroy association.' }
                }
            } elseif ($change.before.id -ine $topology.Ids[$addr]) { throw "Foreign destroy ID $addr." }
        }
    }
    if (!$Destroy -and $seen.Count -ne $allowed.Count) { throw 'Incomplete Azure topology or generated passwords.' }
    $seen.Count
}
