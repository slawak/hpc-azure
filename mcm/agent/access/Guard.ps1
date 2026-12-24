#requires -Version 7.4
# Operator only. Load mcm/infra/Lease.ps1 first for the existing verified ARM client.
# https://learn.microsoft.com/azure/role-based-access-control/custom-roles-rest
# https://learn.microsoft.com/azure/governance/policy/concepts/definition-structure-policy-rule
. "$PSScriptRoot/../AccessMode.ps1"
function Get-McmAgentActions([switch]$ManualCleanup) {
    # Explicit operations only. No Microsoft.Authorization, Microsoft.Sql, storage,
    # credential export, group changes, billing, workflow, extension or wildcard grants.
    foreach ($path in 'Compute/virtualMachines','Compute/virtualMachines/runCommands','Compute/disks',
        'Network/networkInterfaces','Network/virtualNetworks','Network/virtualNetworks/subnets',
        'Network/networkSecurityGroups','Network/natGateways','Network/publicIPAddresses') {
        foreach ($verb in 'read','write','delete') {
            # Remote.ps1 removes completed Run Command objects on each VM.
            if ($ManualCleanup -and $verb -eq 'delete' -and $path -ne 'Compute/virtualMachines/runCommands') { continue }
            "Microsoft.$path/$verb"
        }
    }
    foreach ($path in 'virtualNetworks/subnets','networkInterfaces','networkSecurityGroups','natGateways','publicIPAddresses') {
        "Microsoft.Network/$path/join/action"
    }
    'Microsoft.Compute/virtualMachines/instanceView/read'
    'Microsoft.Compute/virtualMachines/restart/action'
    'Microsoft.Resources/subscriptions/resourceGroups/read'
    'Microsoft.Resources/subscriptions/resourceGroups/resources/read'
}

function Get-McmGuardNodes([switch]$Run10) {
    $nodes = [ordered]@{
        dc01  = @{size='Standard_D2s_v5'; role='domain-controller'; ip='10.77.0.4'}
        ca01  = @{size='Standard_D2s_v5'; role='workgroup-ca'; ip='10.77.0.5'}
        cm01  = @{size='Standard_D4s_v5'; role='primary-site'; ip='10.77.0.6'}
        sql01 = @{size='Standard_D4s_v5'; role='hpc-sql'; ip='10.77.0.7'}
        hn01  = @{size='Standard_D4as_v7';role='head'; ip='10.77.0.10'}
        cn01  = @{size='Standard_D4as_v7';role='compute'; ip='10.77.0.11'}
        cn02  = @{size='Standard_D4as_v7';role='compute'; ip='10.77.0.12'}
    }
    if ($Run10) {
        $nodes.cl01 = @{size='Standard_D2s_v5';role='job-client';ip='10.77.0.8'}
        $nodes.ops01 = @{size='Standard_D2s_v5';role='management';ip='10.77.0.9'}
    }
    $nodes
}

# The subnet is also writable inline in a virtualNetworks PUT. Allow missing
# associations while Terraform is creating/destroying the individual resources.
function Get-McmSubnetViolations($Prefix,$NameField,$Net,$Id) {
    @{field=$NameField; notEquals='hpc'}
    $outbound = $Prefix.Replace('virtualNetworks','virtualnetworks')
    @{field="$($outbound)defaultOutboundAccess"; notEquals='false'}
    @{field="$($outbound)sharingScope"; equals='Tenant'}
    @{field="$($Prefix)routeTable.id"; exists='true'}
    $array = "$($Prefix)addressPrefixes[*]"
    $scalar = "$($Prefix)addressPrefix"
    $cidr = '10.77.0.0/24'
    @{count=@{field=$array}; greater=1}
    @{count=@{field=$array;where=@{field=$array;notEquals=$cidr}}; greater=0}
    @{allOf=@(@{count=@{field=$array};equals=0},@{field=$scalar;notEquals=$cidr})}
    @{allOf=@(@{field=$scalar;exists='true'},@{field=$scalar;notIn=@('',$cidr)})}
    foreach ($entry in @(
        @{alias='networkSecurityGroup.id'; id="$Net/networkSecurityGroups/nsg-$Id-nodes"}
        @{alias='natGateway.id'; id="$Net/natGateways/nat-$Id"}
    )) {
        $key = $Prefix + $entry.alias
        @{allOf=@(@{field=$key;exists='true'},@{field=$key;notEquals=$entry.id})}
    }
    foreach ($collection in 'delegations','serviceEndpoints','serviceEndpointPolicies') {
        @{count=@{field="$Prefix$collection[*]"};greater=0}
    }
}

# Independent authorization matrix for mcm/infra/security.tf. Scope the test of
# each nested array to the current rule. "not all in" catches a foreign value
# even when the remaining values are valid.
# https://learn.microsoft.com/azure/governance/policy/how-to/author-policies-for-arrays
function Get-McmNsgProfile($Nodes) {
    $cluster = @($Nodes.hn01.ip,$Nodes.cn01.ip,$Nodes.cn02.ip)
    $clients = $cluster + $Nodes.sql01.ip
    $run10 = $Nodes.Contains('ops01')
    if ($run10) { $clients += @($Nodes.cl01.ip,$Nodes.ops01.ip) }
    $members = $clients + $Nodes.cm01.ip
    $all = $members + $Nodes.dc01.ip + $Nodes.ca01.ip
    function Rule($Name,$Priority,$Direction,$Protocol,$Source,$Destination,$Port,$Access='Allow') {
        @{name=$Name;priority=$Priority;direction=$Direction;protocol=$Protocol
          source=$Source;destination=$Destination;port=$Port;access=$Access}
    }
    Rule DenyRemoteDesktopAndWinRM 101 Inbound '*' '*' '*' @('3389','5985','5986') Deny
    foreach ($way in 'Inbound','Outbound') {
        Rule "AllowCluster$way" 110 $way '*' $cluster $cluster '*'
        Rule "AllowAdTcp$way" 111 $way Tcp $members $Nodes.dc01.ip @('53','88','135','389','445','464','3268','49152-65535')
        Rule "AllowAdUdp$way" 112 $way Udp $members $Nodes.dc01.ip @('53','88','123','389','464')
        Rule "AllowAdIcmp$way" 113 $way Icmp $members $Nodes.dc01.ip '*'
        if ($run10) {
            Rule "AllowClientScheduler$way" 114 $way Tcp $Nodes.cl01.ip $Nodes.hn01.ip @('443','5800','5801','5802','5969','5999')
            Rule "AllowOperationsRpc$way" 115 $way Tcp $Nodes.ops01.ip $Nodes.cm01.ip @('135','445','49152-65535')
            Rule "AllowCrl$way" 116 $way Tcp ($cluster + $Nodes.cl01.ip + $Nodes.ops01.ip) $Nodes.ca01.ip '80'
        }
        Rule "AllowClientsToSite$way" 120 $way Tcp $clients $Nodes.cm01.ip @('80','443','445','10123')
        Rule "AllowHeadToHpcSql$way" 121 $way Tcp $Nodes.hn01.ip $Nodes.sql01.ip '1433'
        Rule "DenyOther$way" 4096 $way '*' '*' '*' '*' Deny
    }
    Rule AllowWebEgress 130 Outbound Tcp $all Internet @('80','443')
    Rule AllowActivation 140 Outbound Tcp $all @('20.118.99.224','40.83.235.53') '1688'
}

function Get-McmNsgViolations($Nodes) {
    $rules = @(Get-McmNsgProfile $Nodes)
    $r = 'Microsoft.Network/networkSecurityGroups/securityRules[*]'
    $unexpected = @(
        @{field="$r.name";notIn=@($rules.name)}
        @{field="$r.sourcePortRange";notEquals='*'}
        foreach ($part in 'sourcePortRanges','sourceApplicationSecurityGroups','destinationApplicationSecurityGroups') {
            @{count=@{field="$r.$part[*]"};greater=0}
        }
        # A scalar must have no plural alternatives. Count the collection
        # directly so omitted and empty arrays are equivalent in ARM.
        # Group by field to stay within the field-count limit per alias.
        foreach ($key in 'source','destination','port') {
            $plural = if ($key -eq 'port') { 'destinationPortRanges' } else { $key+'AddressPrefixes' }
            $names = @(foreach ($rule in $rules) {
                if ($rule[$key] -isnot [array]) { $rule.name }
            })
            @{allOf=@(
                @{field="$r.name";in=$names}
                @{count=@{field="$r.$plural[*]"};greater=0}
            )}
        }
        foreach ($rule in $rules) {
            $wrong = @(
                foreach ($field in 'priority','access','direction','protocol') {
                    @{field="$r.$field";notEquals=$rule[$field]}
                }
                # AzureRM 5.16.0 may send an empty scalar alongside a list.
                # https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/internal/services/network/resources/network_security_group/r_create.go
                foreach ($key in 'source','destination','port') {
                    $single = if ($key -eq 'port') { 'destinationPortRange' } else { $key+'AddressPrefix' }
                    $plural = if ($key -eq 'port') { $single+'s' } else { $single+'es' }
                    $expected = $rule[$key]
                    if ($expected -is [array]) {
                        @{allOf=@(@{field="$r.$single";exists='true'},@{field="$r.$single";notEquals=''})}
                        # A missing entry can weaken a deny rule. For this
                        # alias "notEquals" means every item is different.
                        foreach ($required in $expected) {
                            @{field="$r.$plural[*]";notEquals=$required}
                        }
                        @{not=@{field="$r.$plural[*]";in=@($expected)}}
                    } else {
                        @{field="$r.$single";notEquals=$expected}
                    }
                }
            )
            @{allOf=@(@{field="$r.name";equals=$rule.name},@{anyOf=$wrong})}
        }
    )
    @{count=@{field=$r};notEquals=$rules.Count}
    @{count=@{field=$r;where=@{anyOf=$unexpected}};greater=0}
}

function Get-McmGuardRule($Id,$Lab,$Until,[switch]$Run10,[string]$ImageVersion) {
    $nodes = Get-McmGuardNodes -Run10:$Run10
    $defaultDns = @("nic-$Id-dc01")
    $defaultDns += "nic-$Id-ca01"
    $net = "$Lab/providers/Microsoft.Network"
    $vm = 'Microsoft.Compute/virtualMachines'
    $disk = 'Microsoft.Compute/disks'
    $nic = 'Microsoft.Network/networkInterfaces'
    $network = 'Microsoft.Network/virtualNetworks'
    $nsg = 'Microsoft.Network/networkSecurityGroups'
    $nat = 'Microsoft.Network/natGateways'
    $pip = 'Microsoft.Network/publicIPAddresses'
    $os = "$vm/storageProfile.osDisk"
    $data = "$vm/storageProfile.dataDisks[*]"
    $nicList = "$vm/networkProfile.networkInterfaces[*]"
    $ips = "$nic/ipConfigurations[*]"
    $dns = "$nic/dnsSettings.dnsServers[*]"
    $names = @($nodes.Keys | ForEach-Object { "$Id-$_" })
    $directory = "disk-$Id-adds"
    $vmViolations = @(
        @{field='name';notIn=$names}
        @{field="$vm/storageProfile.imageReference.publisher";notEquals='MicrosoftWindowsServer'}
        @{field="$vm/storageProfile.imageReference.offer";notEquals='WindowsServer'}
        @{field="$vm/storageProfile.imageReference.sku";notEquals='2025-datacenter-g2'}
        if ($Run10) { @{field="$vm/storageProfile.imageReference.version";notEquals=$ImageVersion} }
        @{field="$vm/storageProfile.imageReference.id";exists='true'}
        @{field="$os.createOption";notEquals='FromImage'}
        @{field="$os.managedDisk.storageAccountType";notEquals='StandardSSD_LRS'}
        @{field="$vm/securityProfile.securityType";notEquals='TrustedLaunch'}
        @{field="$vm/securityProfile.uefiSettings.secureBootEnabled";notEquals='true'}
        @{field="$vm/securityProfile.uefiSettings.vTpmEnabled";notEquals='true'}
        @{field="$vm/osProfile.windowsConfiguration.provisionVMAgent";equals='false'}
        @{field="$vm/osProfile.windowsConfiguration.enableAutomaticUpdates";equals='false'}
        @{field="$vm/osProfile.allowExtensionOperations";equals='false'}
        @{allOf=@(@{field='identity.type';exists='true'},@{field='identity.type';notEquals='None'})}
        @{count=@{field="$vm/networkProfile.networkInterfaceConfigurations[*]"};greater=0}
        @{count=@{field=$nicList};notEquals=1}
        @{count=@{field=$data};greater=1}
        @{allOf=@(@{field='name';notEquals="$Id-dc01"},@{count=@{field=$data};greater=0})}
        @{count=@{field=$data;where=@{anyOf=@(
            @{field="$data.createOption";notEquals='Attach'}
            @{field="$data.lun";notEquals=0}
            @{field="$data.caching";notEquals='None'}
            @{field="$data.managedDisk.id";notEquals="$Lab/providers/$disk/$directory"}
        )}};greater=0}
    )
    $nicViolations = @(
        @{field='name';notIn=@($names | ForEach-Object { "nic-$_" })}
        @{field="$nic/enableIPForwarding";equals='true'}
        @{field="$nic/networkSecurityGroup.id";exists='true'}
        @{count=@{field=$ips};notEquals=1}
        @{count=@{field=$ips;where=@{anyOf=@(
            @{field="$ips.name";notEquals='private'}
            @{field="$nic/ipconfigurations[*].subnet.id";notEquals="$net/virtualNetworks/vnet-$Id/subnets/hpc"}
            @{field="$ips.publicIPAddress";exists='true'}
            @{field="$nic/ipconfigurations[*].privateIPAllocationMethod";notEquals='Static'}
            @{field="$ips.privateIPAddressPrefixLength";exists='true'}
        )}};greater=0}
        foreach ($group in 'applicationGatewayBackendAddressPools','loadBalancerBackendAddressPools',
                'loadBalancerInboundNatRules','applicationSecurityGroups') {
            @{count=@{field="$ips.$group[*]"};greater=0}
        }
        @{allOf=@(@{field='name';in=$defaultDns},@{count=@{field=$dns};greater=0})}
        @{allOf=@(
            @{field='name';notIn=$defaultDns}
            @{anyOf=@(
                @{count=@{field=$dns};notEquals=1}
                @{count=@{field=$dns;where=@{field=$dns;equals=$nodes.dc01.ip}};notEquals=1}
            )}
        )}
    )
    foreach ($node in $nodes.Keys) {
        $hostName = "$Id-$node"
        $entry = $nodes[$node]
        $size = if ($node -eq 'cm01') { 256 } else { 128 }
        $controller = if ($entry.size -eq 'Standard_D4as_v7') { 'NVMe' } else { 'SCSI' }
        # The array cardinality is one above. Test its single ID directly rather
        # than emitting seven counts on one alias (Azure permits five).
        $vmViolations += @{allOf=@(
            @{field='name';equals=$hostName}
            @{anyOf=@(
                @{field="tags['role']";notEquals=$entry.role}
                @{field="$vm/hardwareProfile.vmSize";notEquals=$entry.size}
                @{field="$vm/storageProfile.diskControllerType";notEquals=$controller}
                @{field="$vm/osProfile.computerName";notEquals=$node}
                @{field="$os.name";notEquals="os-$hostName"}
                @{field="$os.diskSizeGB";notEquals=$size}
                @{field="$nicList.id";notEquals="$net/networkInterfaces/nic-$hostName"}
            )}
        )}
        $nicViolations += @{allOf=@(
            @{field='name';equals="nic-$hostName"}
            @{field="$ips.privateIPAddress";notEquals=$entry.ip}
        )}
    }
    $osNames = @($names | ForEach-Object { "os-$_" })
    $prefix = "$network/addressSpace.addressPrefixes[*]"
    $inline = "$network/subnets[*]"
    $tags = @(
        @{field="tags['purpose']";notEquals='McmStandard24'}
        @{field="tags['lab_id']";notEquals=$Id}
        @{field="tags['build']";notEquals='6.3.8364'}
    )
    $types = [ordered]@{
        $vm = $vmViolations
        "$vm/runCommands" = @(
            # Both src/Azure.ps1 and mcm/agent/Remote.ps1 use hpc-*.
            @{not=@{anyOf=@(foreach ($name in $names) { @{field='fullName';like="$name/hpc-*"} })}}
        )
        $nic = $nicViolations
        $disk = @(
            @{field='name';notIn=($osNames + $directory)}
            @{field="$disk/sku.name";notEquals='StandardSSD_LRS'}
            @{allOf=@(
                @{field='name';in=$osNames}
                @{anyOf=@(
                    @{field="$disk/creationData.createOption";notEquals='FromImage'}
                    @{field="$disk/diskSizeGB";greater=256}
                    @{allOf=@(@{field='name';notEquals="os-$Id-cm01"},@{field="$disk/diskSizeGB";greater=128})}
                )}
            )}
            @{allOf=@(
                @{field='name';equals=$directory}
                @{anyOf=@(
                    $tags
                    @{field="$disk/creationData.createOption";notEquals='Empty'}
                    @{field="$disk/diskSizeGB";notEquals=32}
                    @{field="$disk/networkAccessPolicy";notEquals='DenyAll'}
                    @{field="$disk/publicNetworkAccess";notEquals='Disabled'}
                )}
            )}
        )
        $network = @(
            @{field='name';notEquals="vnet-$Id"}
            @{field="$network/enableDdosProtection";equals='true'}
            @{field="$network/ddosProtectionPlan.id";exists='true'}
            @{count=@{field="$network/dhcpOptions.dnsServers[*]"};greater=0}
            @{count=@{field="$network/virtualNetworkPeerings[*]"};greater=0}
            @{count=@{field=$prefix};notEquals=1}
            @{count=@{field=$prefix;where=@{field=$prefix;equals='10.77.0.0/16'}};notEquals=1}
            @{count=@{field=$inline};greater=1}
            @{count=@{field=$inline;where=@{anyOf=@(
                Get-McmSubnetViolations "$inline." "$inline.name" $net $Id
            )}};greater=0}
        )
        "$network/subnets" = @(Get-McmSubnetViolations "$network/subnets/" 'name' $net $Id)
        $nsg = @(
            @{field='name';notEquals="nsg-$Id-nodes"}
            Get-McmNsgViolations $nodes
        )
        $nat = @(
            @{field='name';notEquals="nat-$Id"}
            @{field="$nat/sku.name";notEquals='Standard'}
            @{count=@{field="$nat/publicIpPrefixes[*]"};greater=0}
            @{count=@{field="$nat/publicIpAddresses[*]";where=@{
                field="$nat/publicIpAddresses[*].id";notEquals="$net/publicIPAddresses/pip-$Id-egress"
            }};greater=0}
        )
        $pip = @(
            @{field='name';notEquals="pip-$Id-egress"}
            @{field="$pip/sku.name";notEquals='Standard'}
            @{field="$pip/publicIPAllocationMethod";notEquals='Static'}
            @{field="$pip/ddosSettings.protectionMode";equals='Enabled'}
            foreach ($ref in 'ddosSettings.ddosProtectionPlan','publicIPPrefix','linkedPublicIPAddress','servicePublicIPAddress') {
                @{field="$pip/$ref.id";exists='true'}
            }
        )
    }
    $regional = @($vm,"$vm/runCommands",$disk,$network,$nsg,$nic,$nat,$pip)
    $resources = @($regional + "$network/subnets")
    $deny = @(
        # Limit only this deployment surface. Do not block authorization changes
        # by the operator or the independent deletion of the resource group.
        @{allOf=@(
            @{anyOf=@(@{field='type';like='Microsoft.Compute/*'},@{field='type';like='Microsoft.Network/*'})}
            @{field='type';notIn=$resources}
        )}
        @{allOf=@(
            @{field='type';in=$regional}
            @{field='location';notEquals="[parameters('location')]"}
        )}
        @{allOf=@(
            @{field='type';in=$resources}
            # Keep both operands in the canonical UTC format of utcNow().
            # string() also prevents PowerShell from reformatting the JSON
            # timestamp when comparing the Azure readback to this rule.
            @{value='[utcNow()]';greaterOrEquals="[string('$Until')]"}
        )}
        @{allOf=@(
            @{field='type';in=@($vm,$nic,$network,$nsg,$nat,$pip)}
            @{anyOf=$tags}
        )}
        foreach ($type in $types.Keys) {
            @{allOf=@(@{field='type';equals=$type},@{anyOf=$types[$type]})}
        }
    )
    @{if=@{anyOf=$deny};then=@{effect='deny'}}
}

function Get-McmGuardPaths($Plan) {
    $ids = @($Plan.subscriptionId,$Plan.tenantId,$Plan.lease,$Plan.role,$Plan.grant,$Plan.principalId)
    if (!$Plan['manualCleanup'] -and !$Plan['run10']) { $ids += $Plan.timerGrant }
    foreach ($id in $ids) { Assert-AccessGuid $id }
    $suffix = $Plan.lease.Substring(0,8)
    if ($Plan.profile -cne 'McmStandard24' -or $Plan.location -cne 'swedencentral' -or
        $Plan.labId -cne "hpcmcm08-$suffix" -or $Plan.resourceGroupName -cne "rg-$($Plan.labId)" -or
        ($ids | Sort-Object -Unique).Count -ne $ids.Count) { throw 'Unexpected Run 08 guard scope.' }
    $sub = "/subscriptions/$($Plan.subscriptionId)"
    $auth = 'providers/Microsoft.Authorization'
    $lab = "$sub/resourceGroups/$($Plan.resourceGroupName)"
    @{
        Lab=$lab; Subscription=$sub
        Role="$sub/$auth/roleDefinitions/$($Plan.role)"
        Assignments=@{Group=@{scope=$lab;id="$lab/$auth/roleAssignments/$($Plan.grant)"}}
        Policy="$sub/$auth/policyDefinitions/hpc-mcm-$($Plan.lease)"
        Guard="$lab/$auth/policyAssignments/mcm-$suffix"
        Probe="$lab/providers/Microsoft.Network/networkSecurityGroups/deny-probe-$($Plan.labId)"
        Marker=@{purpose='McmStandard24';lab_id=$Plan.labId;build='6.3.8364'}
    }
}

function Get-McmGuard($Plan) {
    $paths = Get-McmGuardPaths $Plan
    $until = [datetimeoffset]::FromUnixTimeSeconds($Plan.accessEpoch)
    if ($Plan.accessEpoch -ne (Get-McmAccessDeadline $Plan) -or $until -le [datetimeoffset]::UtcNow -or
        $until -gt [datetimeoffset]::UtcNow.AddSeconds((Get-McmLeaseLimit $Plan))) { throw 'Unexpected guard expiry.' }
    $label = "HPC MCM guard $($Plan.lease)"
    $policy = Get-McmGuardRule $Plan.labId $paths.Lab $until.UtcDateTime.ToString('o',[cultureinfo]::InvariantCulture) -Run10:([bool]$Plan['run10']) -ImageVersion $Plan['imageVersion']
    @{
        paths=$paths
        role=@{properties=@{
            roleName="HPC MCM $($Plan.lease)"; type='CustomRole'
            description="Run 08 dedicated lab $($Plan.labId)"
            assignableScopes=@($paths.Lab)
            permissions=@(@{actions=@(Get-McmAgentActions -ManualCleanup:([bool]$Plan['manualCleanup']) | Sort-Object);notActions=@();dataActions=@();notDataActions=@()})
        }}
        definition=@{properties=@{
            displayName=$label; mode='All'; policyType='Custom'
            parameters=@{location=@{type='String'}}; policyRule=$policy
        }}
        assignment=@{properties=@{
            displayName=$label; policyDefinitionId=$paths.Policy; enforcementMode='Default'
            parameters=@{location=@{value=$Plan.location}}
        }}
    }
}

function Confirm-McmGuard($Plan,[switch]$Create) {
    $target = Get-McmGuard $Plan
    $paths = $target.paths
    # Keep adapters local. The common verification code checks every permission,
    # full policy JSON, exact assignment, exemptions, selectors and propagation.
    $model = $Plan.Clone()
    $model.profile = 'Infra'
    function Get-RoleBody($Plan,$Paths) { $target.role }
    function Get-PolicyBodies($Plan,$Paths) { $target }
    $group = Invoke-AdminArm GET $paths.Lab '2022-09-01'
    if ($group.id -ine $paths.Lab -or $group.location -cne $Plan.location -or
        $group.tags.purpose -cne 'McmStandard24' -or $group.tags.hpcLease -cne $Plan.lease -or
        $group.tags.hpcLab -cne $Plan.labId -or !(Test-McmGroupMode $Plan $group.tags) -or
        $group.tags.hpcExpiry -cne [string]$Plan.expiresUnix) { throw 'Foreign or unmarked MCM group.' }
    $newPolicy = $Create -and !(Invoke-AdminArm GET $paths.Guard '2023-04-01' -Optional)
    Assert-GuardBinding $model $paths -Create:$Create
    Assert-RoleBinding $model $paths -Create:$Create
    if ($Create) {
        # Allow the initial policy assignment to reach ARM before the probe.
        # The wait never substitutes for the explicit denial below.
        # https://learn.microsoft.com/azure/governance/policy/how-to/get-compliance-data#evaluation-triggers
        if ($newPolicy) {
            Write-Verbose 'Waiting five minutes for policy propagation before the MCM denial test.'
            Start-Sleep -Seconds 300
            Assert-GuardBinding $model $paths
            Assert-RoleBinding $model $paths
        }
        $binding = $paths.Assignments.Group
        $previous = Invoke-AdminArm GET $binding.id '2022-04-01' -Optional
        Assert-ExistingAssignments $model $paths -Enabled:([bool]$previous)
        # A plain 403 or a different assignment is not positive enforcement evidence.
        Test-GuardDeny $model $paths
        if (!$previous) {
            if ($Plan.accessEpoch -le [datetimeoffset]::UtcNow.ToUnixTimeSeconds()+900) {
                throw 'Insufficient lease lifetime to grant access.'
            }
            $null = Invoke-AdminArm PUT $binding.id '2022-04-01' @{properties=@{
                principalId=$Plan.principalId;principalType='ServicePrincipal';roleDefinitionId=$paths.Role
            }}
        }
    }
    Assert-ExistingAssignments $model $paths -Enabled
}

function New-McmGuard($Plan) { Confirm-McmGuard $Plan -Create }
function Assert-McmGuard($Plan) { Confirm-McmGuard $Plan }

function Revoke-McmGuard($Plan) {
    # Never require a live lease or unchanged policy to revoke an existing grant.
    $paths = Get-McmGuardPaths $Plan
    $id = $paths.Assignments.Group.id
    $entry = Invoke-AdminArm GET $id '2022-04-01' -Optional
    if ($entry) {
        if ($entry.id -ine $id -or $entry.properties.scope -ine $paths.Lab -or
            $entry.properties.principalId -ine $Plan.principalId -or
            !(Test-RoleReference $Plan $paths $entry.properties.roleDefinitionId)) {
            throw 'Unexpected role, assignee or scope. Review the assignment before removal.'
        }
        Remove-AdminObject $id '2022-04-01'
    }
    Assert-ExistingAssignments $Plan $paths
}

function Remove-McmGuard($Plan) {
    # Deleting the RG removes its policy assignment. Leave policy enforcement in
    # place until then, even when access has already been revoked.
    $paths = Get-McmGuardPaths $Plan
    if (Invoke-AdminArm GET $paths.Lab '2022-09-01' -Optional) { throw 'Confirm lab group deletion first.' }
    Revoke-McmGuard $Plan
    $role = Invoke-AdminArm GET $paths.Role '2022-04-01' -Optional
    if ($role) {
        if (!(Test-RoleReference $Plan $paths $role.id) -or $role.properties.type -ne 'CustomRole' -or
            $role.properties.roleName -cne "HPC MCM $($Plan.lease)" -or
            $role.properties.assignableScopes.Count -ne 1 -or $role.properties.assignableScopes[0] -ine $paths.Lab) {
            throw 'Foreign MCM role definition.'
        }
        Remove-AdminObject $paths.Role '2022-04-01'
    }
    $policy = Invoke-AdminArm GET $paths.Policy '2023-04-01' -Optional
    if ($policy) {
        if ($policy.id -ine $paths.Policy -or $policy.properties.policyType -ne 'Custom' -or
            $policy.properties.displayName -cne "HPC MCM guard $($Plan.lease)") { throw 'Foreign MCM policy definition.' }
        Remove-AdminObject $paths.Policy '2023-04-01'
    }
}
