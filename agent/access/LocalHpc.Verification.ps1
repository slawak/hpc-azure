# Read back Azure's applied settings before the SQL and CA guest probes.
# Keep ARM responses in memory and emit only a summary for the run log.
function Read-LocalHpcAzure([string]$Subscription, [string[]]$Arguments, [string]$Check) {
    try {
        $raw = & /usr/bin/az @Arguments --subscription $Subscription --only-show-errors --output json 2>$null
        if ($LASTEXITCODE) { throw 'Azure CLI failed.' }
        return ($raw -join "`n") | ConvertFrom-Json -AsHashtable -NoEnumerate -Depth 30
    } catch { throw "Cannot read $Check. Check deployment readiness and the scoped role before retrying this step." }
}

function Assert-LocalHpcSql($Manifest, [string]$Scope) {
    $id = $Manifest.labId
    if ($Manifest.sqlServer -cne "sql-$id") { throw 'Unexpected SQL server in the handoff.' }
    $serverId = "$Scope/providers/Microsoft.Sql/servers/sql-$id"
    $network = "$Scope/providers/Microsoft.Network"
    $endpointId = "$network/privateEndpoints/pe-$id-sql"
    $arm = 'https://management.azure.com'
    $get = @('rest','--method','get','--url')
    $url = "$arm${serverId}?api-version=2023-08-01&`$expand=administrators/activedirectory"
    $server = Read-LocalHpcAzure $Manifest.subscriptionId ($get + $url) 'SQL server and administrator'
    $sql = $server.properties
    $admin = $sql.administrators
    if ($server.id -ne $serverId -or $server.location -ne $Manifest.location -or
        $sql.state -ne 'Ready' -or $sql.publicNetworkAccess -ne 'Disabled' -or $sql.minimalTlsVersion -ne '1.2' -or
        $admin.azureADOnlyAuthentication -isnot [bool] -or !$admin.azureADOnlyAuthentication -or
        $admin.sid -ne $Manifest.principalId -or $admin.tenantId -ne $Manifest.tenantId) {
        throw 'SQL server readiness, network, TLS or Entra administrator check failed.'
    }
    $policyId = "$serverId/connectionPolicies/default"
    $policy = Read-LocalHpcAzure $Manifest.subscriptionId ($get + "$arm${policyId}?api-version=2023-08-01") 'SQL connection policy'
    if ($policy.id -ne $policyId -or $policy.properties.connectionType -ne 'Proxy') {
        throw 'Expected the SQL connection policy to be Proxy.'
    }
    $pe = Read-LocalHpcAzure $Manifest.subscriptionId ($get + "$arm${endpointId}?api-version=2024-05-01") 'SQL private endpoint'
    $props = $pe.properties
    if ($pe.id -ne $endpointId -or $props.provisioningState -ne 'Succeeded' -or
        $props.subnet.id -ne "$network/virtualNetworks/vnet-$id/subnets/sql-endpoint" -or
        $props['manualPrivateLinkServiceConnections'] -or $props.privateLinkServiceConnections.Count -ne 1 -or
        $props.ipConfigurations.Count -ne 1 -or $props.ipConfigurations[0].properties.privateIPAddress -ne '10.77.1.10') {
        throw 'Expected one provisioned SQL private endpoint on the dedicated subnet and address.'
    }
    $link = $props.privateLinkServiceConnections[0].properties
    if ($link.privateLinkServiceId -ne $serverId -or ($link.groupIds -join ',') -ne 'sqlServer' -or
        $link.privateLinkServiceConnectionState.status -ne 'Approved') {
        throw 'Expected an approved private link to the assigned SQL server.'
    }
    Write-Output 'SQL ready, assigned Entra-only administrator, TLS 1.2, Proxy, public access disabled, private endpoint approved.'
}

# Azure reports singletons as well as arrays, host routes and inclusive port ranges.
function Test-LocalHpcRuleValues($Rule, [string]$Field, [string]$Expected) {
    $plural = if ($Field.EndsWith('Prefix')) { "${Field}es" } else { "${Field}s" }
    $values = $Rule[$plural]
    if (!$values) { $values = $Rule[$Field] }
    # The CLI expands * to both address families on the deny rules.
    if ($Field.EndsWith('Prefix') -and @($values).Count -eq 2 -and
        '0.0.0.0/0' -in $values -and '::/0' -in $values) {
        return $Expected -eq '*'
    }
    $normalized = foreach ($value in $values) {
        switch -Regex ($value) {
            '^(0-65535|0\.0\.0\.0/0)$' { '*' }
            '^(\d+)-\1$' { $Matches[1] }
            '^5985-5986$' { '5985'; '5986' }
            default { $value -replace '/32$','' }
        }
    }
    return (($normalized | Sort-Object -Unique) -join ',') -eq (($Expected.Split(',') | Sort-Object) -join ',')
}

function Assert-LocalHpcNsg($Effective, [string]$Network, [string]$Id, [string]$Node) {
    $groups = $Effective
    if ($Effective -is [Collections.IDictionary]) { $groups = $Effective.value }
    # Azure can also report a Network Manager IPv6 deny alongside the subnet NSG.
    # Accept only this additional restriction, never another allow or NIC NSG.
    if ($groups.Count -eq 2) {
        $manager = @($groups | Where-Object { $_.association['networkManager'] })
        if ($manager.Count -ne 1) { throw "Unexpected effective subnet or NSG on $Node." }
        $entry = $manager[0]
        $deny = $entry.effectiveSecurityRules
        if ($entry.association.Count -ne 1 -or $entry.networkSecurityGroup.Count -ne 0 -or
            $entry.association.networkManager.id -notmatch ('^' + [regex]::Escape($Network) + '/adminNetworkSecurityGroups/[^/]+$') -or
            $deny.Count -ne 1 -or $deny[0].name -ne 'securityRules/DefaultIPv6OutboundDeny' -or
            $deny[0].access -ne 'Deny' -or $deny[0].direction -ne 'Outbound' -or $deny[0].priority -ne '0' -or
            $deny[0].protocol -ne 'All' -or !(Test-LocalHpcRuleValues $deny[0] sourceAddressPrefix '::/0') -or
            !(Test-LocalHpcRuleValues $deny[0] sourcePortRange '*') -or
            !(Test-LocalHpcRuleValues $deny[0] destinationPortRange '*')) {
            throw "Unexpected Network Manager rule on $Node."
        }
        $targets = $deny[0].destinationAddressPrefixes
        if (!$targets -or @($targets | Where-Object {
            $_ -notmatch '^[0-9a-f:]+/128$' -or
                [Uri]::CheckHostName(($_ -split '/')[0]) -ne [UriHostNameType]::IPv6
        }).Count) {
            throw "Unexpected Network Manager destinations on $Node."
        }
        $groups = @($groups | Where-Object { !$_.association['networkManager'] })
    }
    if ($groups.Count -ne 1 -or $groups[0].networkSecurityGroup.id -ne "$Network/networkSecurityGroups/nsg-$Id-nodes" -or
        $groups[0].association.subnet.id -ne "$Network/virtualNetworks/vnet-$Id/subnets/hpc") {
        throw "Unexpected effective subnet or NSG on $Node."
    }
    # Only custom priorities can precede the two catch-all denies.
    $rules = @{}
    foreach ($rule in $groups[0].effectiveSecurityRules) {
        if ([int]$rule.priority -gt 4096) { continue }
        $name = ($rule.name -split '/')[-1]
        if ($rules.ContainsKey($name)) { throw "Duplicate effective rule on $Node." }
        $rules[$name] = $rule
    }
    function Confirm-Rule($Name, $Priority, $Direction, $Access, $Protocol, $Source, $Destination, $Ports) {
        $rule = $rules[$Name]
        if (!$rule -or $rule.priority -ne $Priority -or $rule.direction -ne $Direction -or $rule.access -ne $Access -or
            ($rule.protocol -replace '^All$','*') -ne $Protocol -or
            !(Test-LocalHpcRuleValues $rule sourceAddressPrefix $Source) -or
            !(Test-LocalHpcRuleValues $rule destinationAddressPrefix $Destination) -or
            !(Test-LocalHpcRuleValues $rule sourcePortRange '*') -or
            !(Test-LocalHpcRuleValues $rule destinationPortRange $Ports)) {
            throw "Unexpected effective NSG rule $Name on $Node."
        }
        $rules.Remove($Name)
    }
    $cluster = '10.77.0.10,10.77.0.11,10.77.0.12'
    $nodes = "$cluster,10.77.0.4,10.77.0.5"
    Confirm-Rule DenyRemoteDesktopAndWinRM 100 Inbound Deny '*' '*' '*' '3389,5985,5986'
    foreach ($direction in 'Inbound','Outbound') {
        Confirm-Rule "AllowCluster$direction" 110 $direction Allow '*' $cluster $cluster '*'
        Confirm-Rule "AllowAdTcp$direction" 111 $direction Allow Tcp $cluster '10.77.0.4' '53,88,135,389,445,464,3268,49152-65535'
        Confirm-Rule "AllowAdUdp$direction" 112 $direction Allow Udp $cluster '10.77.0.4' '53,88,123,389,464'
        Confirm-Rule "AllowAdIcmp$direction" 113 $direction Allow Icmp $cluster '10.77.0.4' '*'
        Confirm-Rule "DenyOther$direction" 4096 $direction Deny '*' '*' '*' '*'
    }
    Confirm-Rule AllowHeadToPrivateSql 120 Outbound Allow Tcp '10.77.0.10' '10.77.1.10' '1433'
    Confirm-Rule AllowWebEgress 130 Outbound Allow Tcp $nodes Internet '80,443'
    Confirm-Rule AllowActivation 140 Outbound Allow Tcp $nodes '20.118.99.224,40.83.235.53' '1688'
    if ($rules.Count) { throw "Unexpected additional effective NSG rules on $Node." }
    Write-Output "$Node effective subnet NSG verified, SQL restricted to HN01 and cluster traffic to HPC members."
}

function Confirm-LocalHpcInfrastructure($Manifest) {
    $scope = "/subscriptions/$($Manifest.subscriptionId)/resourceGroups/$($Manifest.resourceGroup)"
    Assert-LocalHpcSql $Manifest $scope
    foreach ($node in 'DC01','CA01','HN01','CN01','CN02') {
        # The CLI follows the asynchronous effective NSG operation.
        $nic = "nic-$($Manifest.labId)-$($node.ToLowerInvariant())"
        $arguments = @('network','nic','list-effective-nsg','--resource-group',$Manifest.resourceGroup,'--name',$nic)
        $effective = Read-LocalHpcAzure $Manifest.subscriptionId $arguments "effective NSG for $node"
        Assert-LocalHpcNsg $effective "$scope/providers/Microsoft.Network" $Manifest.labId $node
    }
}

function Invoke-LocalHpcController($Manifest, [string]$Runtime, [string]$Stage) {
    $controller = Get-OperatorPath "$Runtime/Invoke-Lab.ps1"
    Write-Output "$([datetimeoffset]::UtcNow.ToString('o')) HPC $Stage"
    $options = @{}
    # Only the isolated five-VM launcher opts into controller-distributed CRLs.
    if ($Manifest['caNode'] -eq 'CA01') { $options.UseLocalCrlProfile = $true }
    $first = $Stage -eq 'CaTestFirst'
    if ($first) { $Stage = 'CaTest' }
    if ($Stage -in 'Install','InstallWithCaPrep','CaTest','RotateCa','SqlSessions') {
        Confirm-LocalHpcInfrastructure $Manifest
    }
    if ($Stage -in 'Install','InstallWithCaPrep','CaTest') {
        $state = Read-OperatorJson "$Runtime/.lab/$($Manifest.labId)/state.json"
        if ($state.lab -cne $Manifest.labId) { throw 'Unexpected installation journal.' }
        if ($first) {
            if ($state.phase -ne 'domain' -or ($state['certificate_mode'] -and $state.certificate_mode -ne 'Adcs')) {
                throw 'CaTestFirst requires an uninstalled domain and cannot change certificate mode.'
            }
            $options.CertificateMode = 'Adcs'
        } elseif ($Stage -eq 'CaTest' -and !$state['certificate_mode']) {
            throw 'Run Install and Rotate first. Local CaTest follows the self-signed v2 proof.'
        }
    }
    if ($Stage -in 'Install','InstallWithCaPrep') {
        # Existing AD CS journals remain locked to their original mode.
        if ($state['certificate_mode'] -ne 'Adcs') { $options.CertificateMode = 'SelfSigned' }
        if ($Stage -eq 'InstallWithCaPrep') {
            $options.PrepareCaInParallel = $true
            $Stage = 'Install'
        }
    }
    if ($Stage -eq 'All') {
        # Earlier phases let the controller install, rotate or retire on its own.
        $state = Read-OperatorJson "$Runtime/.lab/$($Manifest.labId)/state.json"
        if ($state.phase -cne 'done' -or $state.lab -cne $Manifest.labId) {
            throw 'All is the final rerun. Finish Retire and Test first.'
        }
    }
    & $controller @options -LabId $Manifest.labId -Action $Stage -AcceptHpcLicense:($Stage -in 'Install','All')
}
