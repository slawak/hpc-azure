#requires -Version 7.4
# Synthetic terraform show records and ARM responses. No login, live CLI or deployment.
[CmdletBinding()]
param([string]$MockPlanPath,[switch]$Run10Mock)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot/Fixtures.ps1"
. "$PSScriptRoot/../agent/sandbox/Sandbox.ps1"
. "$PSScriptRoot/../agent/terraform/Terraform.ps1"
Assert-Blocked { Get-McmTfWaitSeconds @{Deadline=1090} 1000 } 'deadline'
if ((Get-McmTfWaitSeconds @{Deadline=1200} 1000) -ne 110 -or
    (Get-McmTfWaitSeconds @{Deadline=18000} 1000) -ne 5400) { throw 'Incorrect Terraform shutdown reserve.' }
if ($IsLinux) {
    $proc=[Diagnostics.Process]::Start('/usr/bin/sleep','60')
    try {
        Assert-Blocked { Wait-McmTerraform $proc 1 } 'deadline'
        if (!$proc.HasExited) { throw 'Terraform timeout left a child process.' }
    } finally { if (!$proc.HasExited) { $proc.Kill() };$proc.Dispose() }
}
$tf = New-TestInventory
$lab = $tf.lab.value
$time = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
$m = @{
    labId=$lab.lab_id; subscriptionId=$lab.subscription_id; resourceGroup=$lab.resource_group
    profile=$lab.profile; location=$lab.location; lease='01234567-1111-2222-3333-444444444444'
    expiresUtc=$time+8000; expiresUnix=$time+8900; timerGrant=[guid]::NewGuid().ToString()
    accessResourceIds=@()
}
$t = Get-McmTfTopology $m
$ctx = @{Manifest=$m;Topology=$t}
$plan = @{
    complete=$true; errored=$false; format_version='1.2'; timestamp=[DateTimeOffset]::UtcNow
    variables=@{subscription_id=@{value=$m.subscriptionId};resource_group_name=@{value=$m.resourceGroup}
        image_version=@{value='latest'};run10=@{value=$false};enable_bastion=@{value=$false}}
}
# Optional additional check of the JSON 'test_plan' event from a provider mock.
# terraform test does not include top-level show metadata or rendered variables.
if ($MockPlanPath) {
    $fixture = Get-Content -Raw -LiteralPath $MockPlanPath | ConvertFrom-Json -AsHashtable -Depth 100
    $ref = $m.Clone()
    $ref.subscriptionId='11111111-2222-3333-4444-555555555555'
    $ref.labId='hpcmcm08-1234abcd'
    $ref.resourceGroup="rg-$($ref.labId)"
    $ref.lease='1234abcd-1111-2222-3333-444444444444'
    $check=$plan.Clone()
    $check.variables=$plan.variables.Clone()
    $check.variables.subscription_id=@{value=$ref.subscriptionId}
    $check.variables.resource_group_name=@{value=$ref.resourceGroup}
    $check.resource_changes=$fixture.resource_changes
    $expectedChanges = 38
    if ($Run10Mock) {
        $ref.run10 = $true
        $ref.imageVersion = '26100.1234.250101'
        $check.variables.image_version = @{value=$ref.imageVersion}
        $check.variables.run10 = @{value=$true}
        $expectedChanges = 46
    }
    if ((Assert-McmTfPlan $check $ref) -ne $expectedChanges) { throw 'Unexpected provider changes.' }
    Write-Host 'PASS actual terraform test mock resource_changes.'
}

# Independently model the expected NSG. The ARM fixture includes both plural
# and singular fields. Reordering ports or hosts does not change semantics.
function New-Rule($Direction,$Name,$Priority,$Protocol,$Source,$Destination,$Ports,$Access='Allow') {
    @{name=$Name;properties=@{priority=$Priority;direction=$Direction;access=$Access;protocol=$Protocol
        sourceAddressPrefixes=$Source;destinationAddressPrefixes=$Destination
        destinationPortRanges=$Ports;sourcePortRange='*'}}
}
$ips = $lab.private_ips
$cluster = @($ips.HN01,$ips.CN01,$ips.CN02)
$clients = $cluster + $ips.SQL01
$members = $clients + $ips.CM01
$all = $members + $ips.CA01 + $ips.DC01
$rules = @(
    New-Rule Inbound DenyRemoteDesktopAndWinRM 101 '*' '*' '*' '3389','5985','5986' Deny
    New-Rule Outbound AllowWebEgress 130 Tcp $all Internet '80','443'
    New-Rule Outbound AllowActivation 140 Tcp $all '20.118.99.224','40.83.235.53' '1688'
    foreach ($d in 'Inbound','Outbound') {
        New-Rule $d "AllowCluster$d" 110 '*' $cluster $cluster '*'
        New-Rule $d "AllowAdTcp$d" 111 Tcp $members $ips.DC01 '53','88','135','389','445','464','3268','49152-65535'
        New-Rule $d "AllowAdUdp$d" 112 Udp $members $ips.DC01 '53','88','123','389','464'
        New-Rule $d "AllowAdIcmp$d" 113 Icmp $members $ips.DC01 '*'
        New-Rule $d "AllowClientsToSite$d" 120 Tcp $clients $ips.CM01 '80','443','445','10123'
        New-Rule $d "AllowHeadToHpcSql$d" 121 Tcp $ips.HN01 $ips.SQL01 '1433'
        New-Rule $d "DenyOther$d" 4096 '*' '*' '*' '*' Deny
    }
)
$spec = @{}
foreach ($address in $t.Ids.Keys) {
    $spec[$address]=@{name=$t.Ids[$address].Split('/')[-1];resource_group_name=$m.resourceGroup;location=$m.location}
}
foreach ($node in $t.Nodes.Keys) {
    $n = $t.Nodes[$node]
    $spec[('azurerm_windows_virtual_machine.node["{0}"]' -f $node)] += @{
        computer_name=$node;size=$lab.vm_sizes.$node;admin_username=$lab.admin_user;disk_controller_type=$n.Controller
        vtpm_enabled=$true; secure_boot_enabled=$true;provision_vm_agent=$true;network_interface_ids=@($null)
        os_disk=@(@{name="os-$($n.Name)";disk_size_gb=$n.Capacity;storage_account_type='StandardSSD_LRS'})
        source_image_reference=@(@{publisher='MicrosoftWindowsServer';offer='WindowsServer';sku='2025-datacenter-g2';version='latest'})
    }
    $spec[('azurerm_network_interface.node["{0}"]' -f $node)] += @{
        accelerated_networking_enabled=$true;dns_servers=$n.Dns
        ip_configuration=@(@{private_ip_address=$ips.$node;private_ip_address_allocation='Static'})
    }
}
foreach ($address in $t.Links.Keys) { $spec[$address] = @{} }
$spec['azurerm_virtual_machine_data_disk_attachment.directory']=@{lun=0;caching='None'}
$spec['azurerm_managed_disk.directory']+=@{disk_size_gb=32;create_option='Empty';storage_account_type='StandardSSD_LRS';network_access_policy='DenyAll';public_network_access_enabled=$false}
$spec['azurerm_nat_gateway.egress']+=@{sku_name='Standard'}
$spec['azurerm_public_ip.egress']+=@{sku='Standard';allocation_method='Static'}
$spec['azurerm_virtual_network.lab']+=@{address_space=@('10.77.0.0/16')}
$spec['azurerm_subnet.nodes']+=@{address_prefixes=@('10.77.0.0/24');default_outbound_access_enabled=$false;virtual_network_name="vnet-$($m.labId)"}
$spec['azurerm_network_security_group.nodes']+=@{security_rule=@(foreach ($r in $rules) { @{name=$r.name} + $r.properties })}
foreach ($address in $t.Passwords) { $spec[$address] = @{length=32;min_special=2} }
$plan.resource_changes=@(foreach ($addr in $spec.Keys) {
    $provider=if ($addr -like 'random_*') {'random'} else {'azurerm'}
    @{mode='managed';address=$addr;type=$addr.Split('.')[0];provider_name="registry.terraform.io/hashicorp/$provider"
      change=@{actions=@('create');before=$null;after=$spec[$addr]}}
})
if ((Assert-McmTfPlan $plan $m) -ne 38) { throw 'Incomplete Terraform fixture.' }
$plan.variables.enable_bastion.value=$true
Assert-Blocked { Assert-McmTfPlan $plan $m } 'Invalid Terraform'
$plan.variables.enable_bastion.value=$false
$cm=$spec['azurerm_windows_virtual_machine.node["CM01"]']
$cm.size='Standard_D16s_v5'
Assert-Blocked { Assert-McmTfPlan $plan $m } 'VM profile'
$cm.size=$lab.vm_sizes.CM01
$cm.identity=@(@{type='SystemAssigned'})
Assert-Blocked { Assert-McmTfPlan $plan $m } 'VM profile'
$cm.Remove('identity')
$spec['azurerm_subnet_nat_gateway_association.nodes'].subnet_id='/foreign'
Assert-Blocked { Assert-McmTfPlan $plan $m } 'Foreign ARM'
$spec['azurerm_subnet_nat_gateway_association.nodes'].Clear()
$first=$plan.resource_changes[0]
$first.change.actions=@('delete','create')
Assert-Blocked { Assert-McmTfPlan $plan $m } 'Unexpected Terraform'
$first.change.actions=@('create')
Write-Host 'PASS 38 initial changes, restricted VM profile, associations, identities and replacement rejection.'

$arm=@{}
function Read-McmTfArm($Context,$Id,$Version) {
    if (!$arm.ContainsKey($Id)) { throw "No fixture for $Id." }
    $arm[$Id]
}
$arm[$t.Scope]=@{tags=@{purpose=$m.profile;hpcLease=$m.lease;hpcExpiry=[string]$m.expiresUnix;hpcGrant=$m.timerGrant;hpcLab=$m.labId}}
$list=@{value=@(@{id="$($t.Scope)/providers/Microsoft.Authorization/roleAssignments/$($m.timerGrant)"})}
$arm["$($t.Scope)/resources"]=$list
Assert-McmTfLease $ctx 2400
Assert-McmTfInventory $ctx -Empty
Assert-Blocked { Assert-McmTfLease $ctx 9000 } 'Too little'
$manual=$m.Clone()
$manual.manualCleanup=$true
$manual.timerGrant=$null
$manual.expiresUnix=$manual.expiresUtc
$manualCtx=@{Manifest=$manual;Topology=$t}
$timed=$arm[$t.Scope]
$arm[$t.Scope]=@{tags=@{purpose=$m.profile;hpcLease=$m.lease;hpcExpiry=[string]$manual.expiresUnix;hpcCleanup='Manual';hpcLab=$m.labId}}
Assert-McmTfLease $manualCtx 2400
Assert-Blocked { Assert-McmTfInventory $manualCtx -Empty } 'Unexpected'
$arm[$t.Scope]=$timed
Assert-Blocked { Assert-McmTfLease $manualCtx 2400 } 'Changed group'
$list.nextLink='more'
Assert-Blocked { Assert-McmTfInventory $ctx -Empty } 'complete'
$list.Remove('nextLink')
foreach ($id in (@($t.Ids.Values) + @($t.Nodes.Values.Disk))) { $list.value += @{id=$id} }
Assert-Blocked { Assert-McmTfInventory $ctx -Empty } 'Unexpected'
$subId=$t.Ids['azurerm_subnet.nodes']
$natId=$t.Ids['azurerm_nat_gateway.egress']
$ipId=$t.Ids['azurerm_public_ip.egress']
$nsgId=$t.Ids['azurerm_network_security_group.nodes']
$dataId=$t.Ids['azurerm_managed_disk.directory']
$arm[$t.Ids['azurerm_virtual_network.lab']]=@{properties=@{
    addressSpace=@{addressPrefixes=@('10.77.0.0/16')};subnets=@(@{id=$subId;properties=@{
        addressPrefix='10.77.0.0/24';natGateway=@{id=$natId};networkSecurityGroup=@{id=$nsgId};defaultOutboundAccess=$false}})}}
$arm[$natId]=@{sku=@{name='Standard'};properties=@{subnets=@(@{id=$subId});publicIpAddresses=@(@{id=$ipId})}}
$arm[$ipId]=@{sku=@{name='Standard'};properties=@{natGateway=@{id=$natId};publicIPAllocationMethod='Static'}}
$arm[$nsgId]=@{properties=@{securityRules=$rules}}
$arm[$dataId]=@{managedBy=$t.Nodes.DC01.Vm;sku=@{name='StandardSSD_LRS'};properties=@{diskSizeGB=32;networkAccessPolicy='DenyAll';publicNetworkAccess='Disabled'}}
foreach ($name in $t.Nodes.Keys) {
    $n=$t.Nodes[$name]
    $disk=@{diskControllerType=$n.Controller;osDisk=@{diskSizeGB=$n.Capacity;managedDisk=@{id=$n.Disk;storageAccountType='StandardSSD_LRS'}}
        imageReference=@{publisher='MicrosoftWindowsServer';offer='WindowsServer';sku='2025-datacenter-g2'}}
    if ($name -eq 'DC01') { $disk.dataDisks=@(@{managedDisk=@{id=$dataId};lun=0;caching='None'}) }
    $arm[$n.Vm]=@{properties=@{
        storageProfile=$disk;vmId=$lab.vm_ids.$name;osProfile=@{computerName=$name};hardwareProfile=@{vmSize=$n.Size}
        securityProfile=@{uefiSettings=@{secureBootEnabled=$true;vTpmEnabled=$true}}
        networkProfile=@{networkInterfaces=@(@{id=$n.Nic})}
    }}
    $arm[$n.Nic]=@{properties=@{
        virtualMachine=@{id=$n.Vm};enableIPForwarding=$false;enableAcceleratedNetworking=$true
        dnsSettings=@{dnsServers=$n.Dns}
        ipConfigurations=@(@{properties=@{subnet=@{id=$subId};privateIPAddress=$n.Ip;privateIPAllocationMethod='Static'}})
    }}
}
Assert-McmTfDeployment $ctx $lab
$hn=$t.Nodes.HN01
$arm[$hn.Nic].properties.ipConfigurations[0].properties.publicIPAddress=@{id=$ipId}
Assert-Blocked { Assert-McmTfDeployment $ctx $lab } 'interface'
$arm[$hn.Nic].properties.ipConfigurations[0].properties.Remove('publicIPAddress')
$arm[$hn.Vm].properties.vmId=[guid]::NewGuid().ToString()
Assert-Blocked { Assert-McmTfDeployment $ctx $lab } 'replaced VM'
$arm[$hn.Vm].properties.vmId=$lab.vm_ids.HN01
$rule=($rules | Where-Object name -eq 'AllowHeadToHpcSqlInbound').properties
$rule.sourceAddressPrefixes='*'
Assert-Blocked { Assert-McmTfNetwork $ctx } 'network security rule'
$rule.sourceAddressPrefixes=$ips.HN01
Write-Host 'PASS MCM group scope, expiry, ARM readback, public NIC, VM replacement and SQL exposure rejection.'

# A failed apply may leave only some objects in Terraform state. Only scoped deletes
# of this exact subset are permitted, including both ends of each association.
$destroy=$plan.Clone()
$destroy.Remove('resource_changes')
if ((Assert-McmTfPlan $destroy $m -Destroy) -ne 0) { throw 'Empty destroy should be idempotent.' }
Assert-Blocked { Assert-McmTfPlan $destroy $m } 'Incomplete Azure topology'
$destroy.resource_changes=@(foreach ($entry in $plan.resource_changes) {
    $obj=$entry.Clone()
    $before=if ($t.Links.ContainsKey($obj.address)) { $t.Links[$obj.address].Clone() } else { @{id=$t.Ids[$obj.address]} }
    $obj.change=@{actions=@('delete');before=$before;after=$null}
    $obj
})
if ((Assert-McmTfPlan $destroy $m -Destroy) -ne 38) { throw 'Incomplete deletion check.' }
$destroy.resource_changes=@($destroy.resource_changes | Where-Object address -eq 'azurerm_subnet_nat_gateway_association.nodes')
$null=Assert-McmTfPlan $destroy $m -Destroy
$destroy.resource_changes[0].change.before.nat_gateway_id='/foreign'
Assert-Blocked { Assert-McmTfPlan $destroy $m -Destroy } 'Foreign destroy association'
Write-Host 'PASS MCM destroy plan, partial teardown and foreign association rejection.'
# Linux launcher test. Run real module copying and saved-plan review with simulated CLI.
# No Windows ACL or external process is used by this part.
if ($IsLinux) {
    $root=[IO.Directory]::CreateTempSubdirectory('mcm-agent-tf-').FullName
    try {
        $paths=@{
            ToolConfig="$root/tools.json";Scratch="$root/tmp";Work="$root/work";Manifest="$root/handoff.json"
            Inventory="$root/work/run08-inventory.json";Source=[IO.Path]::GetFullPath("$PSScriptRoot/../..")
        }
        foreach ($dir in $paths.Scratch,$paths.Work) { New-OperatorDirectory $dir }
        Write-LocalHpcFile $paths.ToolConfig '{"terraform":"offline"}'
        Write-LocalHpcFile $paths.Manifest ($m | ConvertTo-Json -Compress)
        $tf.credentials.value | Add-Member vm_passwords @{DC01=0;CA01=0;CM01=0;SQL01=0;HN01=0;CN01=0;CN02=0}
        $sandbox = @{applies=0;checks=0;resources=$list.value;projection=$plan}
        $list.value=@()
        function Assert-McmAgentBoundary($Manifest) { $sandbox.checks++ }
        function Invoke-McmTfCli($Context,$Arguments,[switch]$Json,[switch]$Text) {
            switch ($Arguments[0]) {
                'init' { if ('-lockfile=readonly' -notin $Arguments) { throw 'Mutable lock.' } }
                'validate' { }
                'test' {
                    if ($Context.Manifest -or '-filter=tests/profile.tftest.hcl' -notin $Arguments) { throw 'Unexpected provider test.' }
                    'Success! 7 passed, 0 failed.'
                }
                'plan' {
                    if ("-var=resource_group_name=$($m.resourceGroup)" -notin $Arguments -or
                        '-var=enable_bastion=false' -notin $Arguments) { throw 'Wrong deployment flags.' }
                    if ('-destroy' -in $Arguments) {
                        $sandbox.projection=$script:destroy
                        $script:destroy.resource_changes[0].change.before.nat_gateway_id=$natId
                    }
                    Write-LocalHpcFile $Context.Plan 'not an actual plan'
                }
                'show' { $sandbox.projection }
                'apply' {
                    $sandbox.applies++
                    if ($Arguments[-1] -cne $Context.Plan) { throw 'Missing saved plan.' }
                    if ($sandbox.applies -eq 1) {
                        Write-LocalHpcFile "$($Context.Module)/terraform.tfstate" 'fixture'
                        $list.value=$sandbox.resources
                    } else { $list.value=@() }
                }
                'output' {
                    if ($sandbox['partial']) { return '{}' }
                    $script:tf | ConvertTo-Json -Depth 20 -Compress
                }
                default { throw 'Unexpected Terraform command.' }
            }
        }
        Invoke-McmTerraform -Action TestProviders -Paths $paths
        Invoke-McmTerraform -Action Plan -Paths $paths -Manifest $m
        $saved="$root/work/run08.tfplan"
        $plan.timestamp=[DateTimeOffset]::UtcNow.AddMinutes(-16)
        Assert-Blocked { Invoke-McmTerraform -Action Apply -Paths $paths -Manifest $m } 'Stale'
        $plan.timestamp=[DateTimeOffset]::UtcNow
        [IO.File]::AppendAllText($saved,'altered')
        Assert-Blocked { Invoke-McmTerraform -Action Apply -Paths $paths -Manifest $m } 'reviewed plan'
        Invoke-McmTerraform -Action Plan -Paths $paths -Manifest $m
        $original = [IO.File]::ReadAllText($paths.Manifest)
        [IO.File]::AppendAllText($paths.Manifest,' ')
        Assert-Blocked { Invoke-McmTerraform -Action Apply -Paths $paths -Manifest $m } 'reviewed plan'
        [IO.File]::WriteAllText($paths.Manifest,$original)
        $foreign="$root/work/infra/override.tf"
        Write-LocalHpcFile $foreign ''
        Assert-Blocked { Invoke-McmTerraform -Action Apply -Paths $paths -Manifest $m } 'workspace content'
        Remove-Item -LiteralPath $foreign
        $sandbox.partial=$true
        Assert-Blocked { Export-McmTfInventory @{Paths=$paths} } 'Incomplete Terraform outputs'
        if (Test-Path -LiteralPath $paths.Inventory) { throw 'Published incomplete inventory.' }
        $sandbox.partial=$false
        Invoke-McmTerraform -Action Apply -Paths $paths -Manifest $m
        if ((Test-Path -LiteralPath $saved) -or !(Test-Path -LiteralPath $paths.Inventory)) { throw 'Incorrect apply handoff.' }
        Assert-Blocked { Invoke-McmTerraform -Action Plan -Paths $paths -Manifest $m } 'Refusing'
        Invoke-McmTerraform -Action Verify -Paths $paths -Manifest $m
        [IO.File]::AppendAllText($paths.Inventory,'altered')
        Assert-Blocked { Invoke-McmTerraform -Action Verify -Paths $paths -Manifest $m } 'inventory differs'
        Invoke-McmTerraform -Action Destroy -Paths $paths -Manifest $m
        if ($sandbox.applies -ne 2 -or $sandbox.checks -ne 2 -or $list.value.Count) { throw 'Unexpected mutation count.' }
        Write-Host 'PASS staged MCM driver, stale and altered plans, manifest binding, added sources, state and inventory.'
    } finally { Remove-Item -LiteralPath $root -Force -Recurse }
}

# Run 10 never accepts a floating image in either the plan or the operator handoff.
$fixed=$m.Clone()
$fixed.run10=$true
$fixed.runId=[guid]::NewGuid().ToString('N')
$fixed.timerGrant=$null
$fixed.expiresUnix=$time+172800
$fixed.expiresUtc=$fixed.expiresUnix-900
$fixed.mediaUntil=$fixed.expiresUnix-38*3600
$fixed.imageVersion='latest'
Assert-Blocked { Get-McmTfTopology $fixed } 'fixed image'
$fixed.imageVersion='26100.1234.250101'
$ft=Get-McmTfTopology $fixed
$testPlan=$plan.Clone()
$testPlan.variables=$plan.variables.Clone()
$testPlan.variables.run10=@{value=$true}
Assert-Blocked { Assert-McmTfPlan $testPlan $fixed } 'scope'
Assert-Blocked { Assert-McmTfCreate 'azurerm_windows_virtual_machine.node["CM01"]' $cm $ft } 'VM profile'
$cm.source_image_reference[0].version=$fixed.imageVersion
Assert-McmTfCreate 'azurerm_windows_virtual_machine.node["CM01"]' $cm $ft
Write-Host 'PASS Run 10 image pin in manifest, Terraform variables and VM resource.'

if ($IsLinux) {
    $root=[IO.Directory]::CreateTempSubdirectory('mcm-residual-').FullName
    try {
        $fc=@{Manifest=$fixed;Topology=$ft;Paths=@{Work=$root}}
        $arm[$ft.Scope]=@{tags=@{purpose=$fixed.profile;hpcLease=$fixed.lease;hpcLab=$fixed.labId
            hpcExpiry=[string]$fixed.expiresUnix;hpcCleanup='Agent';hpcRun='10';hpcImageVersion=$fixed.imageVersion}}
        foreach ($id in @($ft.Ids.Values)+@($ft.Nodes.Values.Disk)) {
            $testGuid=[guid]::NewGuid().ToString()
            $arm[$id]=@{properties=@{resourceGuid=$testGuid;vmId=$testGuid;uniqueId=$testGuid}
                tags=@{purpose='McmStandard24';lab_id=$fixed.labId;build='6.3.8364'}}
        }
        $deletes=[Collections.Generic.List[string]]::new()
        function Remove-McmResidualTarget($Context,$Target) {
            $deletes.Add($Target.Id)
            $list.value=@($list.value | Where-Object { $_.id -ine $Target.Id })
        }
        $disk=$ft.Nodes.OPS01.Disk
        $list.value=@(@{id=$disk})
        Assert-Blocked { Clear-McmResiduals $fc } 'No instance journal'
        Save-McmInstanceJournal $fc
        Assert-Blocked { Save-McmInstanceJournal $fc } 'already exists'
        $list.value+=@{id="$($ft.Scope)/providers/Microsoft.Compute/disks/foreign"}
        Assert-Blocked { Clear-McmResiduals $fc } 'Unknown resource'
        $list.value=@(@{id=$disk})
        $arm[$disk].managedBy=$ft.Nodes.OPS01.Vm
        Assert-Blocked { Clear-McmResiduals $fc } 'attached'
        $arm[$disk].Remove('managedBy')
        $original=$arm[$disk].properties.uniqueId
        $arm[$disk].properties.uniqueId=[guid]::NewGuid().ToString()
        Assert-Blocked { Clear-McmResiduals $fc } 'Replaced'
        $arm[$disk].properties.uniqueId=$original
        $list.value+=@{id=$ft.Nodes.OPS01.Nic}
        $list.value+=@{id=$ft.Nodes.OPS01.Vm}
        if ($deletes.Count) { throw 'Deleted an unproven resource.' }
        Clear-McmResiduals $fc
        Assert-McmTfInventory $fc -Empty
        if (($deletes -join ',') -cne ((@($ft.Nodes.OPS01.Vm,$disk,$ft.Nodes.OPS01.Nic)) -join ',')) {
            throw 'Unexpected targeted deletion sequence.'
        }
        Write-Host 'PASS residual identity, attachment, unknown-resource refusal and ordered targeted deletion.'
    } finally { Remove-Item -LiteralPath $root -Force -Recurse }
}
