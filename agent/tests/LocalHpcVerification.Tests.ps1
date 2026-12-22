#requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../access/Operator.Common.ps1"
. "$PSScriptRoot/../access/Access.Model.ps1"
. "$PSScriptRoot/../access/LocalHpc.Verification.ps1"

$manifest = @{
    caNode='CA01'; subscriptionId='sub'; resourceGroup='rg-test'; labId='lab-1234abcd'; location='swedencentral'
    tenantId='tenant'; principalId='object'; clientId='application'; sqlServer='sql-lab-1234abcd'
}
$scope = '/subscriptions/sub/resourceGroups/rg-test/providers'
$network = "$scope/Microsoft.Network"
$serverId = "$scope/Microsoft.Sql/servers/sql-lab-1234abcd"
$vmId = "$scope/Microsoft.Compute/virtualMachines/lab-1234abcd-cl01"
$nicId = "$network/networkInterfaces/nic-lab-1234abcd-cl01"
$clientVm = @{id=$vmId; properties=@{
    vmId=[guid]::NewGuid().ToString()
    provisioningState='Succeeded'
    osProfile=@{computerName='CL01'}; hardwareProfile=@{vmSize='Standard_D2as_v7'}
    networkProfile=@{networkInterfaces=@(@{id=$nicId})}
    storageProfile=@{osDisk=@{name='os-lab-1234abcd-cl01'}; dataDisks=@()}
}}
$clientIp = @{
    privateIPAllocationMethod='Static'; privateIPAddress='10.77.0.20'
    subnet=@{id="$network/virtualNetworks/vnet-lab-1234abcd/subnets/hpc"}
}
$clientNic = @{id=$nicId; properties=@{
    provisioningState='Succeeded'; virtualMachine=@{id=$vmId}
    dnsSettings=@{dnsServers=@('10.77.0.4')}; ipConfigurations=@(@{properties=$clientIp})
}}
$admin = @{azureADOnlyAuthentication=$true; sid='object'; tenantId='tenant'}
$sql = @{state='Ready'; publicNetworkAccess='Disabled'; minimalTlsVersion='1.2'; administrators=$admin}
$policy = @{connectionType='Proxy'}
$link = @{
    privateLinkServiceId=$serverId; groupIds=@('sqlServer')
    privateLinkServiceConnectionState=@{status='Approved'}
}
$endpoint = @{
    provisioningState='Succeeded'
    subnet=@{id="$network/virtualNetworks/vnet-lab-1234abcd/subnets/sql-endpoint"}
    privateLinkServiceConnections=@(@{properties=$link})
    ipConfigurations=@(@{properties=@{privateIPAddress='10.77.1.10'}})
}
$hpc = @('10.77.0.12/32','10.77.0.10/32','10.77.0.11/32')
$nodes = $hpc + @('10.77.0.4/32','10.77.0.5/32')
function New-Rule($Name,$Priority,$Direction,$Access,$Protocol,$Source,$Destination,$Ports) {
    @{
        name="securityRules/$Name"; priority=$Priority; direction=$Direction; access=$Access; protocol=$Protocol
        sourceAddressPrefixes=@($Source); destinationAddressPrefixes=@($Destination)
        sourcePortRange='0-65535'; destinationPortRanges=@($Ports)
    }
}
$head = New-Rule AllowHeadToPrivateSql 120 Outbound Allow Tcp '10.77.0.10' '10.77.1.10/32' '1433-1433'
$group = @{
    networkSecurityGroup=@{id="$network/networkSecurityGroups/nsg-lab-1234abcd-nodes"}
    association=@{subnet=@{id="$network/virtualNetworks/vnet-lab-1234abcd/subnets/hpc"}}
    effectiveSecurityRules=@(
        @{name='defaultSecurityRules/AllowVnetInBound'; priority=65000}
        New-Rule DenyRemoteDesktopAndWinRM 100 Inbound Deny All '*' '*' @('3389','5985-5986')
        foreach ($d in 'Inbound','Outbound') {
            New-Rule "AllowCluster$d" 110 $d Allow All $hpc $hpc '*'
            New-Rule "AllowAdTcp$d" 111 $d Allow Tcp $hpc '10.77.0.4' @('53','88','135','389','445','464','3268','49152-65535')
            New-Rule "AllowAdUdp$d" 112 $d Allow Udp $hpc '10.77.0.4' @('53','88','123','389','464')
            New-Rule "AllowAdIcmp$d" 113 $d Allow Icmp $hpc '10.77.0.4' '*'
            New-Rule "DenyOther$d" 4096 $d Deny All '*' '*' '0-65535'
        }
        $head
        New-Rule AllowWebEgress 130 Outbound Allow Tcp $nodes Internet @('443','80')
        New-Rule AllowActivation 140 Outbound Allow Tcp $nodes @('20.118.99.224','40.83.235.53') '1688'
    )
}
$seen = [Collections.Generic.List[string]]::new()
$poll = @{waits=0;mode='none'}
function Start-Sleep([int]$Seconds) {
    if ($Seconds -ne 8) { throw 'Unexpected polling interval.' }
    $poll.waits++
    switch ($poll.mode) {
        'ready' { $clientVm.properties.provisioningState='Succeeded' }
        'replaced' { $clientVm.properties.vmId=[guid]::NewGuid().ToString() }
        'timeout' { if ($poll.waits -gt 30) { throw 'Unbounded preflight.' } }
        default { throw 'Unexpected wait.' }
    }
}
function Read-LocalHpcAzure($Subscription,$Arguments,$Check) {
    if ($Subscription -ne 'sub') { throw 'Wrong scope.' }
    $arm = 'https://management.azure.com'
    if ($Arguments[0] -eq 'network') {
        if (($Arguments[0..5] -join ' ') -ne 'network nic list-effective-nsg --resource-group rg-test --name') {
            throw 'Unexpected network request.'
        }
        $seen.Add($Arguments[6])
        $response = @{value=@($group)} | ConvertTo-Json -Depth 10 -Compress
        return $response | ConvertFrom-Json -AsHashtable -NoEnumerate
    }
    if (($Arguments[0..3] -join ' ') -ne 'rest --method get --url') { throw 'Expected an ARM GET.' }
    switch ($Arguments[4]) {
        "$arm${vmId}?api-version=2024-03-01" { return $clientVm }
        "$arm${nicId}?api-version=2024-05-01" { return $clientNic }
        "$arm${serverId}?api-version=2023-08-01&`$expand=administrators/activedirectory" {
            return @{id=$serverId; location='swedencentral'; properties=$sql}
        }
        "$arm$serverId/connectionPolicies/default?api-version=2023-08-01" {
            return @{id="$serverId/connectionPolicies/default"; properties=$policy}
        }
        "$arm$network/privateEndpoints/pe-lab-1234abcd-sql?api-version=2024-05-01" {
            return @{id="$network/privateEndpoints/pe-lab-1234abcd-sql"; properties=$endpoint}
        }
        default { throw "Unexpected read for $Check." }
    }
}

$temp = [IO.Directory]::CreateTempSubdirectory('local-verification-').FullName
function Assert-Rejected($Stage,$Pattern) {
    try { $null = Invoke-LocalHpcController $manifest $temp $Stage }
    catch {
        if ($_.Exception.Message -notmatch $Pattern) { throw }
        return
    }
    throw "Expected $Stage to stop at $Pattern."
}
try {
    Set-Content "$temp/Invoke-Lab.ps1" 'param($LabId,$Action,[switch]$AcceptHpcLicense,$CertificateMode,[switch]$PrepareCaInParallel,[switch]$UseLocalCrlProfile,[long]$ClientExpiresUnix)
        if ($manifest.Contains("clientVmSize") -and $Action -ne "ClientExport") {
            if ($ClientExpiresUnix -ne ([datetimeoffset]$manifest.localExpiresUtc).ToUnixTimeSeconds()) { throw "Missing or changed Run 09 expiry" }
        } elseif ($PSBoundParameters.ContainsKey("ClientExpiresUnix")) { throw "Unexpected expiry option" }
        if ($Action -eq "ClientExport") { return "$Action/$UseLocalCrlProfile/$AcceptHpcLicense" }
        if (!$UseLocalCrlProfile) { throw "Missing local profile" }
        if ($Action -eq "Install") { return "$Action/$CertificateMode/$PrepareCaInParallel/$AcceptHpcLicense" }
        "$LabId/$Action/$AcceptHpcLicense"'
    $journal = [IO.Directory]::CreateDirectory("$temp/.lab/$($manifest.labId)").FullName
    Set-Content "$journal/state.json" '{"lab":"lab-1234abcd","phase":"v2","certificate_mode":"SelfSigned"}'
    Assert-Rejected CaTestFirst 'requires an uninstalled domain'
    $seen.Clear()
    $result = @(Invoke-LocalHpcController $manifest $temp CaTest)
    if ($result.Count -ne 8 -or $result[-1] -cne 'lab-1234abcd/CaTest/False' -or
        ($seen -join ',').Replace('nic-lab-1234abcd-','') -cne 'dc01,ca01,hn01,cn01,cn02') {
        throw 'Expected SQL, all five NICs and only then the unlicensed probe.'
    }
    # Live CLI responses include a separate IPv6 deny and dual-stack wildcards.
    $wildcards = @('0.0.0.0/0','::/0')
    $group.effectiveSecurityRules[1].sourceAddressPrefixes = $wildcards
    $deny = New-Rule DefaultIPv6OutboundDeny '0' Outbound Deny All '::/0' '2603:1000::1/128' '0-65535'
    $manager = @{
        networkSecurityGroup=@{}
        association=@{networkManager=@{id="$network/adminNetworkSecurityGroups/default"}}
        effectiveSecurityRules=@($deny)
    }
    function Test-ManagerResponse {
        $null = Assert-LocalHpcNsg @{value=@($manager,$group)} $network $manifest.labId DC01
    }
    Test-ManagerResponse
    $deny.access = 'Allow'
    try { Test-ManagerResponse; throw 'Accepted an extra allow.' }
    catch { if ($_.Exception.Message -notmatch 'Unexpected Network Manager') { throw } }
    $deny.access = 'Deny'
    $deny.destinationAddressPrefixes = @('0.0.0.0/0')
    try { Test-ManagerResponse; throw 'Accepted an IPv4 destination.' }
    catch { if ($_.Exception.Message -notmatch 'Unexpected Network Manager destinations') { throw } }
    $deny.destinationAddressPrefixes = @('2603:1000::1/128')
    $manager.association.networkManager.id = 'other'
    try { Test-ManagerResponse; throw 'Accepted an unrelated association.' }
    catch { if ($_.Exception.Message -notmatch 'Unexpected Network Manager') { throw } }
    $group.effectiveSecurityRules[1].sourceAddressPrefixes = @('::/0')
    Assert-Rejected CaTest 'DenyRemoteDesktopAndWinRM'
    $group.effectiveSecurityRules[1].sourceAddressPrefixes = $wildcards
    $admin.sid = $manifest.clientId
    Assert-Rejected CaTest 'Entra administrator'
    $admin.sid = $manifest.principalId
    $sql.publicNetworkAccess = 'Enabled'
    Assert-Rejected CaTest 'SQL server'
    $sql.publicNetworkAccess = 'Disabled'
    $sql.minimalTlsVersion = '1.0'
    Assert-Rejected CaTest 'SQL server'
    $sql.minimalTlsVersion = '1.2'
    $admin.azureADOnlyAuthentication = $false
    Assert-Rejected CaTest 'Entra administrator'
    $admin.azureADOnlyAuthentication = $true
    $policy.connectionType = 'Redirect'
    Assert-Rejected CaTest 'Proxy'
    $policy.connectionType = 'Proxy'
    $link.privateLinkServiceConnectionState.status = 'Pending'
    Assert-Rejected CaTest 'approved private link'
    $link.privateLinkServiceConnectionState.status = 'Approved'
    $link.privateLinkServiceId = "$serverId-other"
    Assert-Rejected CaTest 'approved private link'
    $link.privateLinkServiceId = $serverId
    $head.sourceAddressPrefixes = @('10.77.0.10','10.77.0.5')
    Assert-Rejected CaTest 'AllowHeadToPrivateSql'
    $head.sourceAddressPrefixes = @('10.77.0.10')
    Set-Content "$journal/state.json" '{"lab":"lab-1234abcd","phase":"domain"}'
    Assert-Rejected CaTest 'Run Install and Rotate first'
    if ((Invoke-LocalHpcController $manifest $temp CaTestFirst)[-1] -cne 'lab-1234abcd/CaTest/False') {
        throw 'Missing CA-first probe.'
    }
    if ((Invoke-LocalHpcController $manifest $temp Install)[-1] -cne 'Install/SelfSigned/False/True' -or
        (Invoke-LocalHpcController $manifest $temp InstallWithCaPrep)[-1] -cne 'Install/SelfSigned/True/True') {
        throw 'Missing self-signed install or CA worker selection.'
    }
    $group.effectiveSecurityRules += New-Rule Bypass 101 Inbound Allow All '*' '*' '*'
    Assert-Rejected CaTest 'additional effective NSG'
    Assert-Rejected Install 'additional effective NSG'
    Assert-Rejected InstallWithCaPrep 'additional effective NSG'
    $group.association.subnet.id = 'other'
    Assert-Rejected CaTest 'effective subnet'

    $journal = [IO.Directory]::CreateDirectory("$temp/.lab/$($manifest.labId)").FullName
    Set-Content "$journal/state.json" '{"lab":"lab-1234abcd","phase":"v2"}'
    Assert-Rejected All 'final rerun'
    Set-Content "$journal/state.json" '{"lab":"lab-1234abcd","phase":"done"}'
    foreach ($stage in 'All') {
        if ((Invoke-LocalHpcController $manifest $temp $stage)[-1] -cne "lab-1234abcd/$stage/True") {
            throw "Expected license acceptance for $stage."
        }
    }

    foreach ($stage in 'ClientInstall','ClientTest','ClientCleanup','ClientExport') {
        Assert-Rejected $stage 'Prepare -Client09'
    }

    $manifest.authentication = 'LocalCertificate'
    $manifest.profile = 'Infra'
    $manifest.localExpiresUtc = [datetimeoffset]::UtcNow.AddHours(1)
    $manifest.clientVmSize = 'Standard_D2as_v7'
    $manifest.vmSizes = @('Standard_D4s_v5',$manifest.clientVmSize)
    $group.association.subnet.id = "$network/virtualNetworks/vnet-lab-1234abcd/subnets/hpc"
    $group.effectiveSecurityRules = @($group.effectiveSecurityRules | Where-Object name -NotLike '*Bypass')
    foreach ($rule in $group.effectiveSecurityRules) {
        if ($rule.name -match '/Allow(Ad|Web|Activation)') { $rule.sourceAddressPrefixes += '10.77.0.20/32' }
    }
    Assert-Rejected ClientInstall 'AllowClientScheduler'
    foreach ($direction in 'Inbound','Outbound') {
        $scheduler = New-Rule "AllowClientScheduler$direction" 114 $direction Allow Tcp '10.77.0.20' '10.77.0.10' @('443','5800-5802','5969','5999')
        $group.effectiveSecurityRules += $scheduler
    }
    Set-Content "$journal/state.json" '{"lab":"lab-1234abcd","phase":"domain"}'
    Assert-Rejected Install 'CaTestFirst'
    $seen.Clear()
    if ((Invoke-LocalHpcController $manifest $temp CaTest)[-1] -cne 'lab-1234abcd/CaTest/False' -or
        ($seen -join ',').Replace('nic-lab-1234abcd-','') -cne 'dc01,ca01,hn01,cn01,cn02,cl01') {
        throw 'Missing CA-first probe or effective NSG for one of the six nodes.'
    }
    Set-Content "$journal/state.json" '{"lab":"lab-1234abcd","phase":"domain","certificate_mode":"Adcs"}'
    if ((Invoke-LocalHpcController $manifest $temp Install)[-1] -cne 'Install//False/True') { throw 'CA-first license or mode drift.' }
    Set-Content "$journal/state.json" '{"lab":"lab-1234abcd","phase":"v1","certificate_mode":"Adcs"}'
    foreach ($stage in 'ClientInstall','ClientTest') {
        $seen.Clear()
        $expected = "lab-1234abcd/$stage/$($stage -eq 'ClientInstall')"
        if ((Invoke-LocalHpcController $manifest $temp $stage)[-1] -cne $expected -or $seen.Count -ne 6) {
            throw "$stage did not verify six effective NSGs and pass the correct license flag."
        }
    }
    # Read-only retry after Run Command deletion. Never accept a replacement,
    # wait on an unrelated state, or continue through access expiry.
    $clientVm.properties.provisioningState='Updating'
    $poll.mode='ready'
    $null = Invoke-LocalHpcController $manifest $temp ClientTest
    if ($poll.waits -ne 1) { throw 'Expected one wait for CL01.' }
    $clientVm.properties.provisioningState='Updating'
    $poll.mode='replaced'
    $originalId = $clientVm.properties.vmId
    Assert-Rejected ClientTest 'CL01 VM, size'
    $clientVm.properties.vmId=$originalId
    $poll.mode='timeout'
    $poll.waits=0
    Assert-Rejected ClientTest 'CL01 VM preflight timed out'
    if ($poll.waits -ne 30) { throw 'Incorrect preflight retry bound.' }
    $poll.mode='none'
    $manifest.localExpiresUtc = [datetimeoffset]::UtcNow.AddSeconds(5)
    Assert-Rejected ClientTest 'Insufficient access time'
    $manifest.localExpiresUtc = [datetimeoffset]::UtcNow.AddHours(-1)
    Assert-Rejected ClientTest 'Access expired'
    $manifest.localExpiresUtc = [datetimeoffset]::UtcNow.AddHours(1)
    $clientVm.properties.provisioningState='Failed'
    Assert-Rejected ClientTest 'CL01 VM provisioning'
    $clientVm.properties.provisioningState='Succeeded'
    $clientVm.properties.vmId=[guid]::Empty.ToString()
    Assert-Rejected ClientTest 'CL01 VM, size'
    $clientVm.properties.vmId=$originalId

    # Azure can omit unused arrays or send them empty. Both must produce
    # the same result. Conflicting selectors must never be ignored.
    $scheduler.sourceAddressPrefix='10.77.0.20'
    $scheduler.sourceAddressPrefixes=@()
    $scheduler.sourceApplicationSecurityGroups=@()
    $scheduler.destinationApplicationSecurityGroups=@()
    $scheduler.sourcePortRanges=@()
    $null = Invoke-LocalHpcController $manifest $temp ClientTest
    $scheduler.sourceAddressPrefixes=@('10.77.0.20/32')
    $null = Invoke-LocalHpcController $manifest $temp ClientTest
    $scheduler.sourceAddressPrefix='*'
    Assert-Rejected ClientTest 'AllowClientSchedulerOutbound'
    $scheduler.Remove('sourceAddressPrefix')
    $scheduler.destinationPortRange=$scheduler.destinationPortRanges[0]
    $null = Invoke-LocalHpcController $manifest $temp ClientTest
    $originalPorts=$scheduler.destinationPortRanges
    $scheduler.destinationPortRanges=@($originalPorts[0])
    Assert-Rejected ClientTest 'AllowClientSchedulerOutbound'
    $scheduler.destinationPortRanges=$originalPorts
    $scheduler.destinationPortRange='1433'
    Assert-Rejected ClientTest 'AllowClientSchedulerOutbound'
    $scheduler.Remove('destinationPortRange')
    foreach ($field in 'sourceApplicationSecurityGroups','destinationApplicationSecurityGroups') {
        $scheduler[$field]=@(@{id='foreign'})
        Assert-Rejected ClientTest 'Unexpected application security group'
        $scheduler.Remove($field)
    }
    $clientVm.identity = @{type='SystemAssigned'}
    Assert-Rejected ClientInstall 'CL01 VM'
    $clientVm.Remove('identity')
    $clientVm.properties.hardwareProfile.vmSize = 'Standard_D4s_v5'
    Assert-Rejected ClientTest 'CL01 VM'
    $clientVm.properties.hardwareProfile.vmSize = 'Standard_D2as_v7'
    $clientIp.publicIPAddress = @{id='foreign'}
    Assert-Rejected ClientTest 'private static'
    $clientIp.Remove('publicIPAddress')
    $clientIp.privateIPAddress = '10.77.0.21'
    Assert-Rejected ClientInstall 'private static'
    $clientIp.privateIPAddress = '10.77.0.20'
    $clientNic.properties.dnsSettings.dnsServers += '8.8.8.8'
    Assert-Rejected ClientTest 'CL01 NIC'
    $clientNic.properties.dnsSettings.dnsServers = @('10.77.0.4')
    $scheduler.destinationAddressPrefixes = @('10.77.0.11')
    Assert-Rejected ClientTest 'AllowClientSchedulerOutbound'
    $scheduler.destinationAddressPrefixes = @('10.77.0.10')
    $scheduler.destinationPortRanges += '1433'
    Assert-Rejected ClientTest 'AllowClientSchedulerOutbound'
    $cluster = $group.effectiveSecurityRules | Where-Object name -Like '*/AllowClusterInbound'
    $cluster.sourceAddressPrefixes += '10.77.0.20'
    Assert-Rejected ClientTest 'AllowClusterInbound'
    $seen.Clear()
    if ((Invoke-LocalHpcController $manifest $temp ClientCleanup)[-1] -cne 'lab-1234abcd/ClientCleanup/False' -or
        (Invoke-LocalHpcController $manifest $temp ClientExport)[-1] -cne 'ClientExport/False/False' -or $seen.Count) {
        throw 'Cleanup and offline export must remain available when a preflight fails.'
    }
} finally { Remove-Item -Recurse -Force -LiteralPath $temp }
Write-Host 'PASS local SQL, five or six effective NSGs, client binding, isolation, actions and final All guard (simulated)'
