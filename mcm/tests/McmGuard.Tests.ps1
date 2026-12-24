#requires -Version 7.4
# Local model with normalized aliases. No ARM calls without the explicit read-only
# catalog option. No scripts from Terraform, guest state or plan input are executed.
[CmdletBinding()]
param([guid]$CheckAliasesInSubscription)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../infra/Lease.ps1"
. "$PSScriptRoot/../agent/access/Guard.ps1"

$now = [datetimeoffset]::UtcNow
$id = 'hpcmcm08-abcd1234'
$proposal = @{
    profile='McmStandard24'; labId=$id; resourceGroupName="rg-$id"; location='swedencentral'
    lease='abcd1234-0304-4506-8102-030405060708'; expiresUnix=$now.ToUnixTimeSeconds()+3600
    accessEpoch=$now.ToUnixTimeSeconds()+2700
}
foreach ($key in 'subscriptionId','tenantId','principalId','role','grant','timerGrant') {
    $proposal[$key] = [guid]::NewGuid().ToString()
}
$fixture = Get-McmGuard $proposal
$scope = $fixture.paths.Lab
$policy = $fixture.definition.properties.policyRule
$actions = $fixture.role.properties.permissions[0].actions
$run10=$proposal.Clone()
$run10.timerGrant=$null
$run10.run10=$true
$run10.expiresUnix=$now.ToUnixTimeSeconds()+172800
$run10.accessEpoch=$run10.expiresUnix-900
$run10.mediaUntil=$run10.expiresUnix-38*3600
$run10.imageVersion='26100.1234.250101'
$run10Policy=(Get-McmGuard $run10).definition.properties.policyRule
$compiled = (@($policy,$run10Policy) | ConvertTo-Json -Compress -Depth 80)
$aliases = @([regex]::Matches($compiled,'"field":"(Microsoft\.[^"]+)"') |
    ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
function Get-CountFields($Expression) {
    foreach ($key in $Expression.Keys) {
        if ($key -eq 'count') { $Expression[$key].field }
        foreach ($child in $Expression[$key]) {
            if ($child -is [Collections.IDictionary]) { Get-CountFields $child }
        }
    }
}
$counts = Get-CountFields $policy['if'] | Group-Object
if (@(Get-CountFields $run10Policy['if'] | Group-Object | Where-Object Count -gt 5).Count) { throw 'Run 10 count limit.' }
if ($aliases.Count -lt 90 -or @($counts | Where-Object Count -gt 5).Count -or
    $fixture.assignment.properties.enforcementMode -cne 'Default' -or
    $policy.then.effect -cne 'deny') { throw 'Expected bounded, enforcing policy.' }

# Direct catalog checks use the operator's Azure CLI, never the agent's identity.
# https://learn.microsoft.com/azure/governance/policy/concepts/definition-structure-alias
if ($PSBoundParameters.ContainsKey('CheckAliasesInSubscription')) {
    if ($CheckAliasesInSubscription -eq [guid]::Empty) { throw 'Select the test subscription.' }
    foreach ($namespace in 'Microsoft.Compute','Microsoft.Network') {
        $query = 'resourceTypes[].{type:resourceType,aliases:aliases[].name,versions:apiVersions}'
        $raw = & az provider show --subscription $CheckAliasesInSubscription --namespace $namespace `
            --expand resourceTypes/aliases --query $query --only-show-errors --output json
        if ($LASTEXITCODE -or !$raw) { throw 'Azure provider catalog unavailable.' }
        $items = ($raw -join "`n") | ConvertFrom-Json
        foreach ($alias in $aliases) {
            if (!$alias.StartsWith("$namespace/")) { continue }
            $type = $alias.Substring(0,$alias.LastIndexOf('/'))
            $matchesType = @($items | Where-Object { "$namespace/$($_.type)" -eq $type })
            $api = if ($type -eq 'Microsoft.Compute/disks') { '2023-04-02' }
                elseif ($namespace -eq 'Microsoft.Compute') { '2024-03-01' } else { '2025-07-01' }
            if ($matchesType.Count -ne 1 -or $alias -notin $matchesType[0].aliases -or $api -notin $matchesType[0].versions) {
                throw "Review missing Azure policy alias or API $alias / $api."
            }
        }
    }
    Write-Host "PASS live provider catalog $($aliases.Count) aliases for Run 08 and Run 10."
}
$allow = @((Get-Content -Raw "$PSScriptRoot/../../agent/access/Operate.actions.json") | ConvertFrom-Json) +
         @((Get-Content -Raw "$PSScriptRoot/../../agent/access/Infra.actions.json") | ConvertFrom-Json) +
         'Microsoft.Resources/subscriptions/resourceGroups/resources/read'
if ($actions.Count -ne 36 -or @($actions | Sort-Object -Unique).Count -ne 36 -or
    @($actions | Where-Object { $_ -notin $allow -or $_ -match '(Sql|/private|Authorization|Storage|Logic|/extensions|[*])' }).Count -or
    $fixture.role.properties.assignableScopes.Count -ne 1 -or $fixture.role.properties.assignableScopes[0] -ne $scope) {
    throw 'Unexpected Run 08 permissions.'
}

function Test-McmCondition($Expression,$Object) {
    if ($Expression.Contains('allOf')) {
        foreach ($entry in $Expression.allOf) { if (!(Test-McmCondition $entry $Object)) { return $false } }
        return $true
    }
    if ($Expression.Contains('anyOf')) {
        foreach ($entry in $Expression.anyOf) { if (Test-McmCondition $entry $Object) { return $true } }
        return $false
    }
    if ($Expression.Contains('not')) { return !(Test-McmCondition $Expression['not'] $Object) }
    if ($Expression.Contains('count')) {
        $query = $Expression['count']
        $total = 0
        foreach ($part in $Object[$query.field]) {
            if ($part -is [string]) { $part = @{$query.field=$part} }
            if (!$query.Contains('where') -or (Test-McmCondition $query.where $part)) { $total++ }
        }
        $values = @($total)
    } elseif ($Expression.Contains('value') -and $Expression.value -ceq '[utcNow()]') {
        $values = @($now.UtcDateTime.ToString('o',[cultureinfo]::InvariantCulture))
    } elseif ($Expression.Contains('field')) {
        $alias = $Expression.field
        if ($Expression.Contains('exists')) { return $Object.Contains($alias) -eq ($Expression.exists -eq 'true') }
        if ($alias.EndsWith('[*]')) {
            if (!$Object.Contains($alias)) { return $true }
            $values = @($Object[$alias])
        } else {
            $values = @($Object[$alias])
        }
    } else { throw 'Unsupported guard expression.' }
    $operators = @($Expression.Keys | Where-Object { $_ -notin 'count','field','value' })
    if ($operators.Count -ne 1) { throw 'Expected one comparison.' }
    $expected = $Expression[$operators[0]]
    if ($expected -is [string] -and $expected -ceq "[parameters('location')]") {
        $expected = $fixture.assignment.properties.parameters.location.value
    } elseif ($expected -is [string] -and $expected -cmatch "^\[string\('([0-9T:.-]+Z)'\)\]$") {
        $expected = $Matches[1]
    }
    foreach ($actual in $values) {
        if ($actual -is [bool]) { $actual = $actual.ToString().ToLowerInvariant() }
        $ok = switch ($operators[0]) {
            'equals' { $actual -eq $expected }
            'notEquals' { $actual -ne $expected }
            'greater' { $actual -gt $expected }
            'greaterOrEquals' { $actual -ge $expected }
            'in' { $actual -in $expected }
            'notIn' { $actual -notin $expected }
            'like' { $actual -like $expected }
            default { throw "Unknown guard operator $($operators[0])." }
        }
        if (!$ok) { return $false }
    }
    $true
}
$cases = [Collections.Generic.List[string]]::new()
function Check($Label,$Object,[bool]$Denied) {
    $outcome = Test-McmCondition $policy['if'] $Object
    if ($outcome -isnot [bool] -or $outcome -ne $Denied) { throw "Unexpected denial $outcome for $Label." }
    $cases.Add($Label)
}
function Reject-Change($Original,$Key,$Value) {
    $mutated = $Original.Clone()
    $mutated[$Key]=$Value
    Check "$($mutated.name) $Key" $mutated $true
}
function ObjectBase($Type,$Name) {
    @{type=$Type;name=$Name;location='swedencentral';"tags['purpose']"='McmStandard24'
      "tags['lab_id']"=$id;"tags['build']"='6.3.8364'}
}
$net = "$scope/providers/Microsoft.Network"
$vnet = "$net/virtualNetworks/vnet-$id"
$v = 'Microsoft.Compute/virtualMachines'
$d = 'Microsoft.Compute/disks'
$os = "$v/storageProfile.osDisk"
$n = 'Microsoft.Network/networkInterfaces'
$ips = "$n/ipConfigurations[*]"
$nicList = "$v/networkProfile.networkInterfaces[*]"
$data = "$v/storageProfile.dataDisks[*]"
$nodes = Get-McmGuardNodes
foreach ($node in $nodes.Keys) {
    $vm = ObjectBase $v "$id-$node"
    $vm += @{
        "tags['role']"=$nodes[$node].role
        "$v/storageProfile.imageReference.publisher"='MicrosoftWindowsServer'
        "$v/storageProfile.imageReference.offer"='WindowsServer'
        "$v/storageProfile.imageReference.sku"='2025-datacenter-g2'
        "$v/hardwareProfile.vmSize"=$nodes[$node].size
        "$v/storageProfile.diskControllerType"=if ($node -in 'hn01','cn01','cn02') { 'NVMe' } else { 'SCSI' }
        "$v/osProfile.computerName"=$node.ToUpperInvariant()
        "$v/securityProfile.securityType"='TrustedLaunch'
        "$v/securityProfile.uefiSettings.secureBootEnabled"=$true
        "$v/securityProfile.uefiSettings.vTpmEnabled"=$true
        "$os.createOption"='FromImage'; "$os.managedDisk.storageAccountType"='StandardSSD_LRS'
        "$os.name"="os-$id-$node"; "$os.diskSizeGB"=if ($node -eq 'cm01') { 256 } else { 128 }
        $nicList=@(@{}); "$nicList.id"="$net/networkInterfaces/nic-$id-$node"
    }
    Check "$node VM" $vm $false
    $policy = $run10Policy
    $vm["$v/storageProfile.imageReference.version"]=$run10.imageVersion
    Check "$node pinned image" $vm $false
    Reject-Change $vm "$v/storageProfile.imageReference.version" 'latest'
    Reject-Change $vm "$v/storageProfile.imageReference.version" '26100.0001.240101'
    $policy = $fixture.definition.properties.policyRule
    Reject-Change $vm identity.type 'SystemAssigned'
    Reject-Change $vm "$v/hardwareProfile.vmSize" 'Standard_D64s_v5'
    Reject-Change $vm "$os.diskSizeGB" 512
    Reject-Change $vm "$nicList.id" "$net/networkInterfaces/nic-other"
    Reject-Change $vm "$v/securityProfile.uefiSettings.vTpmEnabled" $false
    Reject-Change $vm "$v/osProfile.windowsConfiguration.enableAutomaticUpdates" $false
    Reject-Change $vm "$v/osProfile.windowsConfiguration.provisionVMAgent" $false
    Reject-Change $vm "tags['role']" 'other'
    Reject-Change $vm 'location' 'northeurope'
    $vm[$data] = @(@{"$data.createOption"='Attach';"$data.lun"=0;"$data.caching"='None'
        "$data.managedDisk.id"="$scope/providers/$d/disk-$id-adds"})
    Check "$node dedicated AD disk" $vm ($node -ne 'dc01')
    $vm[$data][0]["$data.lun"]=1
    Check "$node wrong disk LUN" $vm $true
    $iface = ObjectBase $n "nic-$id-$node"
    $iface[$ips] = @(@{"$ips.name"='private';"$ips.subnet.id"="$vnet/subnets/hpc";"$ips.privateIPAllocationMethod"='Static'})
    $iface["$ips.privateIPAddress"] = $nodes[$node].ip
    if ($node -notin 'dc01','ca01') { $iface["$n/dnsSettings.dnsServers[*]"]=@('10.77.0.4') }
    Check "$node NIC" $iface $false
    Reject-Change $iface "$ips.privateIPAddress" '10.77.0.9'
    Reject-Change $iface "$n/dnsSettings.dnsServers[*]" @('8.8.8.8')
    $iface[$ips][0]["$ips.publicIPAddress"] = @{id='pip'}
    Check "$node public IP" $iface $true
}
$drive = ObjectBase $d "disk-$id-adds"
$drive += @{"$d/sku.name"='StandardSSD_LRS'; "$d/diskSizeGB"=32; "$d/creationData.createOption"='Empty'
    "$d/networkAccessPolicy"='DenyAll'; "$d/publicNetworkAccess"='Disabled'}
Check 'DC volume' $drive $false
Reject-Change $drive "$d/publicNetworkAccess" 'Enabled'
Reject-Change $drive "$d/diskSizeGB" 33
Reject-Change $drive 'name' "disk-$id-ad2"
$run = @{type="$v/runCommands";location='swedencentral';name='hpc-mcm-test';fullName="$id-hn01/hpc-mcm-test"}
Check 'managed run command' $run $false
Reject-Change $run fullName "$id-other/hpc-mcm-test"
Reject-Change $run fullName "$id-hn01/foreign"
$now = $now.AddHours(1)
Check 'lease expired' $run $true
$now = $now.AddHours(-1)
foreach ($type in "$v/extensions",'Microsoft.Network/bastionHosts','Microsoft.Network/virtualNetworks/virtualNetworkPeerings',
    'Microsoft.Compute/snapshots','Microsoft.Network/networkSecurityGroups/securityRules') {
    Check "unsupported $type" @{type=$type} $true
}

$network = 'Microsoft.Network/virtualNetworks'
$subnet = "$network/subnets"
$segment = @{type=$subnet;name='hpc'; "$subnet/defaultOutboundAccess"=$false
    "$subnet/addressPrefixes[*]"=@('10.77.0.0/24')
    "$subnet/natGateway.id"="$net/natGateways/nat-$id"
    "$subnet/networkSecurityGroup.id"="$net/networkSecurityGroups/nsg-$id-nodes"}
Check 'Subnet' $segment $false
Reject-Change $segment "$subnet/networkSecurityGroup.id" "$net/networkSecurityGroups/foreign"
Reject-Change $segment "$subnet/defaultOutboundAccess" $true
Reject-Change $segment "$subnet/addressPrefixes[*]" @('10.77.0.0/24','10.77.1.0/24')
Reject-Change $segment "$subnet/serviceEndpoints[*]" @('Microsoft.Storage')
Reject-Change $segment 'name' 'AzureBastionSubnet'
$inline = "$subnet[*]"
$virtual = ObjectBase $network "vnet-$id"
$virtual["$network/addressSpace.addressPrefixes[*]"]=@('10.77.0.0/16')
Check 'Empty VNet' $virtual $false
$virtual[$inline]=@(@{"$inline.name"='hpc';"$inline.defaultOutboundAccess"=$false;"$inline.addressPrefix"='10.77.0.0/24'})
Check 'Inline subnet' $virtual $false
Reject-Change $virtual "$network/virtualNetworkPeerings[*]" @('other')
$virtual[$inline][0]["$inline.routeTable.id"]='unexpected'
Check 'Unexpected inline route table' $virtual $true
$public = 'Microsoft.Network/publicIPAddresses'
$egress = ObjectBase $public "pip-$id-egress"
$egress["$public/sku.name"]='Standard'
$egress["$public/publicIPAllocationMethod"]='Static'
Check 'Standard public IP' $egress $false
Reject-Change $egress 'name' "pip-$id-other"
Reject-Change $egress "$public/ddosSettings.protectionMode" 'Enabled'
$nat = 'Microsoft.Network/natGateways'
$gateway = ObjectBase $nat "nat-$id"
$gateway["$nat/sku.name"]='Standard'
$addresses = "$nat/publicIpAddresses[*]"
$gateway[$addresses]=@(@{"$addresses.id"="$net/publicIPAddresses/pip-$id-egress"})
Check 'NAT' $gateway $false
Reject-Change $gateway $addresses @(@{"$addresses.id"="$net/publicIPAddresses/pip-$id-other"})
Reject-Change $gateway "$nat/publicIpPrefixes[*]" @('other')
$security = 'Microsoft.Network/networkSecurityGroups'
$r = "$security/securityRules[*]"
$group = ObjectBase $security "nsg-$id-nodes"
$group[$r] = @(
    foreach ($rule in Get-McmNsgProfile $nodes) {
        $item = @{"$r.sourcePortRange"='*'}
        foreach ($key in 'name','priority','direction','protocol','access') { $item["$r.$key"]=$rule[$key] }
        foreach ($key in 'source','destination','port') {
            $single = if ($key -eq 'port') { 'destinationPortRange' } else { $key+'AddressPrefix' }
            $plural = if ($key -eq 'port') { 'destinationPortRanges' } else { $key+'AddressPrefixes' }
            if ($rule[$key] -is [array]) {
                $item["$r.$single"]=''
                $item["$r.$plural[*]"]=$rule[$key]
            } else { $item["$r.$single"]=$rule[$key] }
        }
        $item
    }
)
Check 'Expected NSG' $group $false
foreach ($key in 'sourceAddressPrefixes','destinationAddressPrefixes','destinationPortRanges') {
    $alias = "$r.$key[*]"
    $scalar = $group[$r] | Where-Object { !$_.ContainsKey($alias) } | Select-Object -First 1
    $scalar[$alias]=@()
    Check "Empty $key alongside scalar" $group $false
    $scalar[$alias]=@('*')
    Check "Unexpected $key alongside scalar" $group $true
    $scalar.Remove($alias)
}
Reject-Change $group $r @()
Reject-Change $group $r $group[$r][1..16]
$group[$r][0]["$r.access"]='Allow'
Check 'Remote access' $group $true
$group[$r][0]["$r.access"]='Deny'
$group[$r][0]["$r.destinationPortRanges[*]"]=@('3389','5985')
Check 'Missing WinRM denial' $group $true
$group[$r][0]["$r.destinationPortRanges[*]"]+=@('5986')
$group[$r][15]["$r.destinationPortRanges[*]"]+=@('22')
Check 'Extra outbound port' $group $true

# Mock only ARM I/O. Exercise the same policy/role verification, activation and
# cleanup as the operator. Force JSON serialization between PUT and GET.
$paths = $fixture.paths
$assignment = $paths.Assignments.Group.id
$store = @{}
$store[$scope] = @{id=$scope; location='swedencentral'; tags=@{
    purpose='McmStandard24'; hpcLease=$proposal.lease; hpcExpiry="$($proposal.expiresUnix)"
    hpcLab=$proposal.labId; hpcGrant=$proposal.timerGrant
}}
$probe = @{blocked=$false; tested=$false; waited=$false}
function Start-Sleep([int]$Seconds) {
    if ($Seconds -ne 300 -or $probe.waited) { throw 'Unexpected retry.' }
    $probe.waited=$true
}
function Invoke-AdminArm($Method,$Path,$Version,$Body,[switch]$Optional,$ExpectDeny,$PrincipalFilter) {
    switch ($Method) {
        GET {
            if ($Path -like '*/policyExemptions') { return @{value=@()} }
            if ($Path -like '*/roleAssignments') {
                if ($PrincipalFilter -ne $proposal.principalId) { throw 'Unexpected assignment filter.' }
                return @{value=@($store.Values | Where-Object { $_.id -like '*/roleAssignments/*' })}
            }
            if (!$Optional -and !$store.ContainsKey($Path)) { throw "Missing $Path" }
            return $store[$Path]
        }
        PUT {
            if ($Path -eq $fixture.paths.Probe) {
                if (!$probe.waited -or $ExpectDeny -ne $fixture.paths.Guard -or !$probe.blocked) { throw 'Canary not confirmed.' }
                $probe.tested=$true
                return
            }
            if ($Path -eq $assignment -and !$probe.tested) { throw 'Premature role assignment.' }
            $item = $Body | ConvertTo-Json -Depth 80 | ConvertFrom-Json -AsHashtable
            $item.id = $Path
            if ($Path -eq $assignment) { $item.properties.scope=$scope }
            $store[$Path] = $item
            return
        }
        DELETE { $store.Remove($Path); return }
        default { throw "Unexpected ARM method $Method" }
    }
}
function Expect-Failure($Pattern,[scriptblock]$Operation) {
    try { & $Operation } catch {
        if ($_.Exception.Message -notmatch $Pattern) { throw }
        $cases.Add($Pattern)
        return
    }
    throw "Expected failure $Pattern"
}
Revoke-McmGuard $proposal
Expect-Failure 'Canary not confirmed' { New-McmGuard $proposal }
if ($store.ContainsKey($assignment)) { throw 'Access before denial.' }
$probe.blocked=$true
New-McmGuard $proposal
Assert-McmGuard $proposal
if (!$probe.tested -or !$store.ContainsKey($assignment)) { throw 'No grant.' }
$store[$paths.Guard].properties.enforcementMode='DoNotEnforce'
Expect-Failure 'not enforced' { Assert-McmGuard $proposal }
$store[$paths.Guard].properties.enforcementMode='Default'
$store[$paths.Role].properties.permissions[0].actions += '*'
Expect-Failure 'role allowlist' { Assert-McmGuard $proposal }
$store[$paths.Role].properties.permissions[0].actions = $actions
$store['extra']=@{id="$scope/providers/Microsoft.Authorization/roleAssignments/other"}
Expect-Failure 'assignment count' { Assert-McmGuard $proposal }
$store.Remove('extra')
$store[$assignment].properties.scope=$paths.Subscription
Expect-Failure 'Unexpected role' { Revoke-McmGuard $proposal }
$store[$assignment].properties.scope=$scope
$expired = $proposal.Clone()
$expired.accessEpoch -= 7200
$expired.expiresUnix -= 7200
Expect-Failure 'expiry' { Assert-McmGuard $expired }
Revoke-McmGuard $expired
Expect-Failure 'group deletion' { Remove-McmGuard $expired }
$store.Remove($scope)
$store.Remove($paths.Guard)
Remove-McmGuard $expired
Remove-McmGuard $expired
if ($store.Count) { throw 'Incomplete cleanup.' }
$proposal.manualCleanup=$true
$proposal.timerGrant=$null
$proposal.expiresUnix=$proposal.accessEpoch
$store[$scope]=@{id=$scope; location='swedencentral'; tags=@{
    purpose='McmStandard24'; hpcLease=$proposal.lease; hpcExpiry="$($proposal.expiresUnix)"
    hpcLab=$proposal.labId; hpcCleanup='Manual'
}}
$probe.waited=$false
$probe.tested=$false
New-McmGuard $proposal
Assert-McmGuard $proposal
$deletes = @($store[$paths.Role].properties.permissions[0].actions -like '*/delete')
if (!$probe.tested -or ($deletes -join ',') -cne 'Microsoft.Compute/virtualMachines/runCommands/delete') {
    throw 'Unexpected manual role or policy probe.'
}
Revoke-McmGuard $proposal
$store.Remove($scope)
$store.Remove($paths.Guard)
Remove-McmGuard $proposal
if ($store.Count) { throw 'Incomplete manual cleanup.' }
Write-Host "PASS MCM guard: $($cases.Count) checks, $($aliases.Count) aliases, $($actions.Count) actions and mocked ARM lifecycle."
