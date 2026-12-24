# Control records contain IDs and validated names.
# https://learn.microsoft.com/azure/role-based-access-control/best-practices
function Test-IsVS50($Plan) { return ($Plan['edition'] -ceq 'VisualStudio50') }

# The operator selects one client SKU. The union sent to Azure Policy is not
# a menu of alternatives for the five servers. Older plans have no client.
function Test-Client09($Plan) {
    if (!$Plan.Contains('clientVmSize')) { return $false }
    $size = $Plan.clientVmSize
    if ($Plan['authentication'] -cne 'LocalCertificate' -or $Plan['profile'] -cne 'Infra' -or
        $Plan['edition'] -or $Plan['caNode'] -cne 'CA01' -or $Plan['location'] -cne 'swedencentral' -or
        $size -isnot [string] -or $size -cnotin 'Standard_D2as_v7','Standard_D2s_v5','Standard_D4s_v5') {
        throw 'Run 09 requires the local Infra profile in swedencentral with CA01 and an approved CL01 SKU.'
    }
    $sizes = @('Standard_D4s_v5')
    if ($size -cne $sizes[0]) { $sizes += $size }
    if ($Plan['vmSizes'] -isnot [array] -or $Plan.vmSizes.Count -ne $sizes.Count -or
        ($Plan.vmSizes -join ',') -cne ($sizes -join ',')) {
        throw 'Run 09 requires five Standard_D4s_v5 servers and one explicit CL01 size.'
    }
    return $true
}

function Get-LabSlots($Plan) {
    if ($Plan.profile -ceq 'Infra') { return 'Group' }
    'DC01','HN01','CN01','CN02'
}

function Write-AccessJson($Path,$Value) {
    $tmp = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    [IO.File]::WriteAllText($tmp,($Value | ConvertTo-Json -Depth 80))
    [IO.File]::Move($tmp,$Path,$true)
}

function Save-ControlFile($Directory,$Plan) {
    Write-AccessJson (Join-Path $Directory 'control.json') $Plan
}

function Get-DefinitionHashes($Plan) {
    $files = @('Operate.actions.json')
    if ($Plan.profile -ceq 'Infra') { $files += 'Infra.actions.json','Guard.rules.json' }
    if ($Plan['authentication'] -ceq 'LocalCertificate') { $files += 'Access.Model.ps1' }
    if (Test-Client09 $Plan) { $files += 'Client09.Guard.ps1' }
    if (Test-IsVS50 $Plan) {
        $files += 'VS50.Model.ps1','VS50.Guard.ps1','VS50.Preflight.ps1','VS50.Budget.ps1','VS50.Watchdog.ps1'
    }
    $hashes = @{}
    foreach ($file in $files) { $hashes[$file] = (Get-FileHash -LiteralPath "$PSScriptRoot/$file" -Algorithm SHA256).Hash }
    return $hashes
}

function Assert-AccessGuid($Id) {
    if ($Id -cnotmatch '\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z' -or
        [guid]$Id -eq [guid]::Empty) { throw 'Expected a nonzero lowercase GUID.' }
}

function Assert-AccessPlan($Plan,[switch]$ForRevocation) {
    if ($Plan.format -ne 1 -or $Plan.profile -cnotin 'Infra','Operate' -or
        $Plan.labId -cnotmatch '\A[a-z][a-z0-9]{1,14}-[a-f0-9]{8}\z' -or
        $Plan.location -cnotmatch '\A[a-z][a-z0-9]{2,28}\z') { throw 'Invalid control record.' }
    foreach ($id in $Plan.tenantId,$Plan.subscriptionId,$Plan.role,$Plan.lease) { Assert-AccessGuid $id }
    $slots = @(Get-LabSlots $Plan)
    if ($Plan.grants.Count -ne $slots.Count) { throw 'Unexpected assignment count.' }
    foreach ($slot in $slots) { Assert-AccessGuid $Plan.grants[$slot] }
    if ($Plan.principalId) { Assert-AccessGuid $Plan.principalId; Assert-AccessGuid $Plan.clientId }
    if ($Plan.Contains('watchdogRoles') -and !(Test-IsVS50 $Plan)) { throw 'Missing VS50 edition.' }
    if ($Plan['edition'] -and !(Test-IsVS50 $Plan)) { throw 'Unknown edition.' }
    if (Test-IsVS50 $Plan) {
        . "$PSScriptRoot/VS50.Model.ps1"
        Assert-VS50Plan $Plan -ForRevocation:$ForRevocation
    }
    if ($ForRevocation) { return } # Revocation must still work after an upgrade or policy drift.
    $repo = '[A-Za-z0-9][A-Za-z0-9-]{0,38}'
    $name = '[A-Za-z0-9_.-]{1,100}'
    $subject = "\Arepo:(?:$repo/$name|$repo@[1-9][0-9]*/$name@[1-9][0-9]*):environment:[A-Za-z0-9._-]{1,64}\z"
    if ($Plan.subject -isnot [string] -or $Plan.subject -cnotmatch $subject) {
        throw 'Use an exact GitHub repository and environment subject, including both immutable IDs when applicable.'
    }
    if ($Plan.profile -ceq 'Infra') {
        if ($Plan.vmSizes.Count -lt 1 -or $Plan.vmSizes.Count -gt 4 -or
            @($Plan.vmSizes | Where-Object { $_ -cnotmatch '\AStandard_[A-Za-z0-9_]{2,48}\z' }).Count) {
            throw 'Select one to four explicit Standard VM SKUs.'
        }
    }
    $current = Get-DefinitionHashes $Plan
    foreach ($file in $current.Keys) {
        if ($current[$file] -cne $Plan.hashes[$file]) { throw "Definition changed since planning: $file" }
    }
}

function Get-AccessResourceGroupName($Plan) {
    if ($Plan['authentication'] -ceq 'LocalCertificate' -and $Plan.profile -ceq 'Infra' -and
        $Plan.Contains('resourceGroup')) {
        $name = $Plan.resourceGroup
        if ($name -isnot [string] -or $name -cnotmatch '\Arg-[a-z0-9][a-z0-9-]{0,86}\z') {
            throw 'Invalid local lab resource group name.'
        }
        return $name
    }
    return "rg-$($Plan.labId)"
}

function Get-AccessPaths($Plan) {
    $short = $Plan.lease.Substring(0,8)
    $sub = "/subscriptions/$($Plan.subscriptionId)"
    $auth = 'providers/Microsoft.Authorization'
    $lab = "$sub/resourceGroups/$(Get-AccessResourceGroupName $Plan)"
    $control = "$sub/resourceGroups/rg-hpcctl-$short"
    $identity = "$control/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-agent-$($Plan.labId)"
    $assignments = @{}
    foreach ($slot in Get-LabSlots $Plan) {
        $scope = $lab
        if ($slot -ne 'Group') { $scope += "/providers/Microsoft.Compute/virtualMachines/$($Plan.labId)-$($slot.ToLowerInvariant())" }
        $assignments[$slot] = @{scope=$scope; id="$scope/$auth/roleAssignments/$($Plan.grants[$slot])"}
    }
    $marker = @{hpcLease=$Plan.lease; hpcLab=$Plan.labId}
    if (Test-IsVS50 $Plan) { $marker.hpcExpiry = [string]$Plan.expiresUnix }
    @{
        Subscription=$sub; Lab=$lab; Control=$control; Identity=$identity
        Fic="$identity/federatedIdentityCredentials/agent-environment"
        Role="$sub/$auth/roleDefinitions/$($Plan.role)"; Assignments=$assignments
        Policy="$sub/$auth/policyDefinitions/hpc-guard-$($Plan.lease)"
        Guard="$lab/$auth/policyAssignments/hpc-$short"
        Probe="$lab/providers/Microsoft.Network/networkSecurityGroups/deny-probe-$($Plan.labId)"
        Marker=$marker
    }
}

function Get-AgentActions($Plan) {
    $list = @(Get-Content -Raw -LiteralPath "$PSScriptRoot/Operate.actions.json" | ConvertFrom-Json)
    if ($Plan.profile -eq 'Infra') {
        $list += @(Get-Content -Raw -LiteralPath "$PSScriptRoot/Infra.actions.json" | ConvertFrom-Json)
        if ($Plan['authentication'] -ceq 'LocalCertificate') {
            # List the contents of the scoped group to verify autonomous teardown.
            $list += 'Microsoft.Resources/subscriptions/resourceGroups/resources/read',
                'Microsoft.Sql/locations/connectionPoliciesAzureAsyncOperation/read',
                'Microsoft.Network/networkInterfaces/effectiveNetworkSecurityGroups/action'
        }
    }
    foreach ($action in $list) {
        if ($action -notmatch '\AMicrosoft\.(Compute|Sql|Network|Resources)/[A-Za-z0-9/]+/(read|write|action|delete)\z' -or
            $action -match '(/extensions/|listkeys|listsecrets|/virtualNetworkPeerings/|/beginGetAccess/|/runCommand/)' -or
            ($action -like 'Microsoft.Resources/*' -and !$action.EndsWith('/read'))) {
            throw "Unsafe ARM action $action."
        }
    }
    $list | Sort-Object -Unique
}

function Get-RoleBody($Plan,$Paths) {
    # https://learn.microsoft.com/azure/role-based-access-control/custom-roles-rest
    @{properties=@{
        roleName="HPC $($Plan.profile) $($Plan.labId) $($Plan.lease.Substring(0,8))"
        description="Ephemeral isolated HPC lab. Lease $($Plan.lease)"
        type='CustomRole'; assignableScopes=@($Paths.Lab)
        permissions=@(@{actions=@(Get-AgentActions $Plan);notActions=@();dataActions=@();notDataActions=@()})
    }}
}

function Get-FicBody($Plan) {
    # https://learn.microsoft.com/entra/workload-id/workload-identity-federation-create-trust-user-assigned-managed-identity
    @{properties=@{
        issuer='https://token.actions.githubusercontent.com'; subject=$Plan.subject
        audiences=@('api://AzureADTokenExchange')
    }}
}

function Get-PolicyBodies($Plan,$Paths) {
    if ($Plan.profile -ne 'Infra') { throw 'Only the Infra profile creates a guard policy.' }
    $client = Test-Client09 $Plan
    $rules = Get-Content -Raw -LiteralPath "$PSScriptRoot/Guard.rules.json" | ConvertFrom-Json -AsHashtable -Depth 80
    if (Test-IsVS50 $Plan) {
        . "$PSScriptRoot/VS50.Guard.ps1"
        $rules = Get-VS50Guard $Plan $Paths $rules
    } elseif ($Plan['authentication'] -ceq 'LocalCertificate') {
        # DC01 alone retains the data disk exception. Only HN01 gets an identity.
        $vm = @($rules['if'].anyOf | Where-Object { $_['allOf'] -and $_.allOf[0]['equals'] -ceq 'Microsoft.Compute/virtualMachines' })
        if ($vm.Count -ne 1) { throw 'Expected one VM policy.' }
        $names = $vm[0].allOf[1].anyOf[0]
        if ($names.allOf.Count -ne 4 -or $names.allOf[3].notEquals -cne "[concat(parameters('labId'), '-dc01')]") {
            throw 'Unexpected VM name policy.'
        }
        $names.allOf += @{field='name';notEquals="[concat(parameters('labId'), '-ca01')]"}
        if ($client) {
            $names.allOf += @{field='name';notEquals="[concat(parameters('labId'), '-cl01')]"}
            . "$PSScriptRoot/Client09.Guard.ps1"
            Add-Client09Rules $rules $Plan $Paths
        }
    }
    $values = @{
        labId=$Plan.labId; location=$Plan.location; vmSizes=@($Plan.vmSizes); sqlSkus=@('S0','S1','S3')
        labScope=$Paths.Lab; sqlAdminObjectId=$Plan.principalId
    }
    $parameters = @{}
    $bindings = @{}
    foreach ($k in $values.Keys) {
        $type = if ($values[$k] -is [array]) { 'Array' } else { 'String' }
        $parameters[$k] = @{type=$type}
        $bindings[$k] = @{value=$values[$k]}
    }
    $label = "HPC guard $($Plan.lease)"
    @{
        definition=@{properties=@{displayName=$label; mode='All'; policyType='Custom'; parameters=$parameters; policyRule=$rules}}
        assignment=@{properties=@{
            displayName=$label; policyDefinitionId=$Paths.Policy; enforcementMode='Default'; parameters=$bindings
        }}
    }
}

function Write-AgentManifest($Plan,$Directory) {
    $record = @{}
    foreach ($key in 'profile','subscriptionId','tenantId','principalId','clientId','subject','location','vmSizes','vmIds','labId') {
        $record[$key] = $Plan[$key]
    }
    if ($Plan.profile -eq 'Operate') { $record.headId = $Plan.headId }
    if (Test-IsVS50 $Plan) {
        foreach ($key in 'edition','nodeSizes','maxRunUsd','estimatedRunUsd','lifetimeMinutes') {
            $record[$key] = $Plan[$key]
        }
        $record.expiresUtc = [datetimeoffset]::FromUnixTimeSeconds($Plan.expiresUnix).UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
    }
    $record.controlResourceGroup = "rg-hpcctl-$($Plan.lease.Substring(0,8))"
    $record.prefix = $Plan.labId.Split('-')[0]
    $record.sqlServer = "sql-$($Plan.labId)"
    $record.identityName = "id-agent-$($Plan.labId)"
    $record.resourceGroup = "rg-$($Plan.labId)"
    $record.issuer = (Get-FicBody $Plan).properties.issuer
    Write-AccessJson (Join-Path $Directory 'agent.json') $record
}
