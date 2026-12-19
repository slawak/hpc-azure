# Administrator uses a trusted local CLI with MFA. No Graph access for RBAC assignments.
# https://learn.microsoft.com/azure/role-based-access-control/role-assignments-rest
function Connect-BootstrapAccount($Plan) {
    if ($env:AZURE_CORE_LOG_LEVEL -eq 'debug' -or $DebugPreference -ne 'SilentlyContinue' -or $env:TF_LOG) {
        throw 'Disable debug logging for the bootstrap session.'
    }
    $script:AdminCli = (Get-Command az -CommandType Application -ErrorAction Stop)[0].Source
    $raw = & $script:AdminCli account show --only-show-errors --output json
    if ($LASTEXITCODE) { throw 'Sign in as the bootstrap operator first.' }
    $account = ($raw -join [Environment]::NewLine) | ConvertFrom-Json
    if ($account.environmentName -cne 'AzureCloud' -or $account.user.type -ne 'user' -or
        $account.id -ne $Plan.subscriptionId -or $account.tenantId -ne $Plan.tenantId) {
        throw 'Require the selected Azure Public subscription, tenant and an interactive administrator.'
    }
    $script:AdminBearer = $null
    $script:ApprovalSubscription = "/subscriptions/$($Plan.subscriptionId)"
}

function Invoke-AdminArm {
    param([ValidateSet('GET','PUT','DELETE')][string]$Method,[string]$Path,[string]$Version,
        $Body=$null,[switch]$Optional,[string]$ExpectDeny='',[string]$PrincipalFilter='',
        [switch]$WestEuropeSkus,[string]$SkuNextLink='')
    $subscriptionRead = $Method -eq 'GET' -and $Path -eq $script:ApprovalSubscription
    if ((!$subscriptionRead -and !$Path.StartsWith("$script:ApprovalSubscription/",[StringComparison]::OrdinalIgnoreCase)) -or
        $Path -cnotmatch '\A/[a-zA-Z0-9._/-]+\z' -or $Path.Contains('..') -or
        $Version -notmatch '\A20\d\d-\d\d-\d\d(?:-preview)?\z') { throw 'Invalid administrator ARM destination.' }
    if (!$script:AdminBearer) {
        $token = & $script:AdminCli account get-access-token --resource https://management.azure.com/ --query accessToken -o tsv --only-show-errors
        if ($LASTEXITCODE -or !$token) { throw 'ARM access token unavailable.' }
        $script:AdminBearer = ConvertTo-SecureString $token -AsPlainText -Force
        $token = $null
    }
    $request = @{
        Method=$Method; Uri="https://management.azure.com$($Path)?api-version=$Version"
        Authentication='Bearer'; Token=$script:AdminBearer; MaximumRedirection=0
        SkipHttpErrorCheck=$true; TimeoutSec=120; ErrorAction='Stop'; Verbose=$false; Debug=$false
    }
    if ($WestEuropeSkus -or $SkuNextLink) {
        if ($Method -ne 'GET' -or $Path -ne "$script:ApprovalSubscription/providers/Microsoft.Compute/skus" -or
            $PrincipalFilter -or ($WestEuropeSkus -and $SkuNextLink)) { throw 'Unexpected SKU catalog request.' }
        if ($WestEuropeSkus) {
            $request.Uri += '&$filter=' + [uri]::EscapeDataString("location eq 'westeurope'")
        } else {
            $page = [uri]$SkuNextLink
            if ($page.Scheme -ne 'https' -or $page.Authority -ne 'management.azure.com' -or
                $page.AbsolutePath -ne $Path -or $page.UserInfo -or $page.Fragment -or !$page.Query) {
                throw 'Untrusted SKU pagination URL.'
            }
            $request.Uri = "https://management.azure.com$Path$($page.Query)"
        }
    }
    if ($PrincipalFilter) {
        Assert-AccessGuid $PrincipalFilter
        # https://learn.microsoft.com/rest/api/authorization/role-assignments/list-for-subscription
        $request.Uri += '&$filter=' + [uri]::EscapeDataString("principalId eq '$PrincipalFilter'")
    }
    if ($null -ne $Body) {
        $request.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 80 -Compress))
        $request.ContentType = 'application/json'
    }
    for ($retry=0; $retry -lt 4; $retry++) {
        try { $response = Invoke-WebRequest @request }
        catch { throw "ARM request interrupted at $Method $Path. Read back the state before retrying." }
        $status = [int]$response.StatusCode
        if ($status -ne 429) { break }
        Start-Sleep -Seconds (3 * ($retry + 1))
    }
    if ($status -eq 404 -and $Optional) { return }
    $json = @{}
    $content = $response.Content
    if ($content -is [byte[]]) { $content = [Text.Encoding]::UTF8.GetString($content) }
    if ($content) {
        try { $json = $content | ConvertFrom-Json -AsHashtable -Depth 90 }
        catch { throw "Unexpected ARM response from $Method $Path ($status)." }
    }
    if ($ExpectDeny) {
        # Only the expected assignment counts. A missing permission, timeout or unrelated
        # policy is never positive evidence. A successful PUT leaves an inert NSG for review.
        $id = [regex]::Escape($ExpectDeny)
        if ($status -eq 403 -and $json['error'] -and $json.error['code'] -eq 'RequestDisallowedByPolicy' -and
            ($content -match ('"policyAssignmentId"\s*:\s*"' + $id + '"') -or
             $content -match ('"policyAssignment"\s*:\s*\{[^{}]*?"id"\s*:\s*"' + $id + '"'))) { return }
        throw "Expected deny by $ExpectDeny. Access blocked. Inspect the reserved probe NSG and policy propagation."
    }
    if ($status -lt 200 -or $status -ge 300) {
        $code = 'unknown'
        if ($json['error'] -and $json.error['code'] -match '^[a-zA-Z0-9._-]{1,90}$') { $code=$json.error.code }
        throw "ARM $Method $Path returned HTTP $status ($code)."
    }
    return $json
}

function Remove-AdminObject($Path,$Version) {
    $null = Invoke-AdminArm DELETE $Path $Version -Optional
    for ($i=0; $i -lt 30; $i++) {
        if (!(Invoke-AdminArm GET $Path $Version -Optional)) { return }
        Start-Sleep -Seconds 4
    }
    throw "Deletion pending at $Path. Check the Azure operation and repeat after completion."
}

function Assert-AdminProviders($Plan,$Paths) {
    $providers = @('Microsoft.ManagedIdentity','Microsoft.Compute')
    if ($Plan.profile -eq 'Infra') { $providers += 'Microsoft.Network','Microsoft.Sql' }
    if (Test-IsVS50 $Plan) { $providers += 'Microsoft.Logic' }
    foreach ($namespace in $providers) {
        $provider = Invoke-AdminArm GET "$($Paths.Subscription)/providers/$namespace" '2021-04-01'
        if ($provider.registrationState -ne 'Registered') {
            throw "Administrator must register $namespace on the isolated subscription before deployment."
        }
    }
    $locations = Invoke-AdminArm GET "$($Paths.Subscription)/locations" '2022-12-01'
    if ($Plan.location -notin @($locations.value | ForEach-Object { $_.name })) { throw 'Region unavailable.' }
}

function Assert-MarkedGroup($Plan,$Paths,$Id,[switch]$Create) {
    $group = Invoke-AdminArm GET $Id '2022-09-01' -Optional
    if (!$group -and $Create) {
        $null = Invoke-AdminArm PUT $Id '2022-09-01' @{location=$Plan.location;tags=$Paths.Marker}
        $group = Invoke-AdminArm GET $Id '2022-09-01'
    }
    if ($group -and (Test-IsVS50 $Plan) -and (
        !$group['tags'] -or $group.tags['hpcExpiry'] -cne [string]$Plan.expiresUnix -or
        $group.tags['hpcLease'] -cne $Plan.lease -or $group.tags['hpcLab'] -cne $Plan.labId)) {
        throw 'Expiry marker changed.'
    }
    if (!$group -or $group.id -ne $Id -or $group.location -ne $Plan.location -or
        !$group['tags'] -or $group.tags['hpcLease'] -ne $Plan.lease -or $group.tags['hpcLab'] -ne $Plan.labId) {
        throw "Resource group absent, unmarked or foreign: $Id"
    }
}

function Assert-TargetBoundary($Plan,$Paths,[switch]$Create,[switch]$Empty) {
    if ($Plan.profile -eq 'Infra') {
        Assert-MarkedGroup $Plan $Paths $Paths.Lab -Create:$Create
        if ($Empty) {
            $items = Invoke-AdminArm GET "$($Paths.Lab)/resources" '2021-04-01'
            $inventory = @($items.value)
            if (Test-IsVS50 $Plan) {
                $budget = Get-VS50BudgetId $Plan $Paths
                $inventory = @($inventory | Where-Object { $_.id -ne $budget })
            }
            if ($inventory.Count -or $items['nextLink']) { throw 'Infra needs an empty, fresh group.' }
        }
        return
    }
    $group = Invoke-AdminArm GET $Paths.Lab '2022-09-01'
    if ($group.id -ne $Paths.Lab -or $group.location -ne $Plan.location) { throw 'Selected lab or location mismatch.' }
    foreach ($name in Get-LabSlots $Plan) {
        $id = $Paths.Assignments[$name].scope
        $vm = Invoke-AdminArm GET $id '2025-04-01'
        $guid = ([guid]$vm.properties.vmId).ToString()
        Assert-AccessGuid $guid
        if ($vm.id -ne $id -or $vm.properties.osProfile.computerName -ne $name -or
            $vm.properties.provisioningState -ne 'Succeeded' -or $vm.location -ne $Plan.location -or
            ($vm['identity'] -and $vm.identity.type -like '*UserAssigned*') -or
            ($name -ne 'HN01' -and $vm['identity'] -and $vm.identity.type -like '*SystemAssigned*')) {
            throw "Unapproved lab VM or identity: $name"
        }
        if ($name -eq 'HN01') {
            if (!$vm['identity'] -or $vm.identity.type -ne 'SystemAssigned' -or
                $vm.identity.tenantId -ne $Plan.tenantId) { throw 'Expected an isolated system identity on HN01.' }
            $head = $vm.identity.principalId
            Assert-AccessGuid $head
            if ($Create -and !$Plan['headId']) { $Plan.headId = $head }
            if ($Plan.headId -ne $head) { throw 'Head identity replaced.' }
            # Run Command can reach IMDS. No direct ARM rights needed for this SQL-only head.
            $assignments = Invoke-AdminArm GET "$($Paths.Subscription)/providers/Microsoft.Authorization/roleAssignments" `
                '2022-04-01' -PrincipalFilter $head
            if ($assignments['nextLink'] -or @($assignments.value).Count) { throw 'Unexpected Azure RBAC grants to HN01.' }
        }
        if ($Create -and !$Plan.vmIds[$name]) { $Plan.vmIds[$name] = $guid }
        if ($Plan.vmIds[$name] -ne $guid) { throw "VM replaced: $name" }
    }
    if (@($Plan.vmIds.Values | Sort-Object -Unique).Count -ne 4) { throw 'Expected four independent VM IDs.' }
}
