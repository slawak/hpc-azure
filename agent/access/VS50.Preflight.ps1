# Administrator only. All ARM calls are GETs. No external price lookup or CLI profile switch.
# See ../research/vs50-preflight.md for assumptions, limitations and the operator's manual checks.
function Get-VS50Estimate($Plan) {
    # Conservative Windows PAYG USD inputs, West Europe, 2026-12-19. No VS discount assumed.
    # https://learn.microsoft.com/rest/api/cost-management/retail-prices/azure-retail-prices
    $rates = @{
        Standard_D2s_v5 = @{ cores = 2; hourly = 0.207d }
        Standard_D4s_v5 = @{ cores = 4; hourly = 0.414d }
    }
    $nodes = $Plan.nodeSizes
    $minutes = $Plan.lifetimeMinutes
    if ($nodes -isnot [System.Collections.IDictionary] -or $nodes.Count -ne 4 -or
        ($minutes -isnot [int] -and $minutes -isnot [long]) -or $minutes -lt 60 -or $minutes -gt 360) {
        throw 'VS50 requires four nodes and 60 to 360 whole minutes.'
    }

    $cores = 0
    $compute = 0d
    foreach ($node in 'DC01','HN01','CN01','CN02') {
        $size = $nodes[$node]
        if ($node -cnotin $nodes.Keys -or $size -isnot [string] -or $size -cnotin $rates.Keys) {
            throw "VS50 requires an explicit Standard_D2s_v5 or Standard_D4s_v5 for $node."
        }
        $cores += $rates[$size].cores
        $compute += $rates[$size].hourly
    }
    # 3x S0 + 3x S1 + S3, 4x E10 + E4, NAT + Public IP + Private Endpoint + DNS.
    $hourly = [math]::Ceiling(($compute + 0.40d + 0.08d + 0.07d) * 100d) / 100d
    # Extra half hour for deletion, 10% margin and 50 cents for variable usage.
    $run = [math]::Ceiling(($hourly * ($minutes / 60d + 0.5d) * 1.10d + 0.50d) * 100d) / 100d
    return [pscustomobject]@{ cores = $cores; hourlyUsd = $hourly; runUsd = $run }
}

function ConvertTo-VS50Decimal($Value) {
    # ConvertFrom-Json returns fractional numbers as doubles. A direct decimal
    # cast can carry binary rounding error into an exact credit comparison.
    if ($Value -is [double]) {
        $culture = [Globalization.CultureInfo]::InvariantCulture
        return [decimal]::Parse($Value.ToString('R', $culture), [Globalization.NumberStyles]::Float, $culture)
    }
    return [decimal]$Value
}

function Assert-VS50Money($Value, $Minimum, $Maximum, $Label) {
    if (($Value -isnot [int] -and $Value -isnot [long] -and $Value -isnot [decimal] -and $Value -isnot [double]) -or
        ![double]::IsFinite($Value) -or $Value -lt $Minimum -or $Value -gt $Maximum) {
        throw "VS50 requires numeric $Label between $Minimum and $Maximum USD."
    }
}

function Assert-VS50Skus($Sizes, $Subscription) {
    # https://learn.microsoft.com/rest/api/compute/resource-skus/list
    $path = "$Subscription/providers/Microsoft.Compute/skus"
    $seen = @{}
    $links = @{}
    $page = Invoke-AdminArm GET $path '2021-07-01' -WestEuropeSkus
    while ($true) {
        foreach ($sku in $page.value) {
            if ($sku.resourceType -ne 'virtualMachines' -or $sku.name -notin $Sizes) { continue }
            $name = $sku.name
            if ($seen[$name] -or 'westeurope' -notin $sku.locations -or $sku.family -ne 'standardDSv5Family') {
                throw "VS50 requires one West Europe DSv5 SKU record per size. Check $name."
            }
            # The lab uses regional VMs. A zone-only restriction does not exclude regional deployments.
            foreach ($restriction in $sku.restrictions) {
                if ($restriction.type -ne 'Zone') { throw "VS50 SKU $name is restricted for this subscription." }
            }
            $cpu = @($sku.capabilities | Where-Object name -eq 'vCPUs')
            $gen = @($sku.capabilities | Where-Object name -eq 'HyperVGenerations')
            $disabled = @($sku.capabilities | Where-Object { $_.name -eq 'TrustedLaunchDisabled' -and $_.value -ne 'False' })
            $expected = if ($name -eq 'Standard_D2s_v5') { '2' } else { '4' }
            if ($cpu.Count -ne 1 -or $cpu[0].value -ne $expected -or $gen.Count -ne 1 -or
                'V2' -notin ($gen[0].value -split '\s*,\s*') -or $disabled.Count) {
                throw "VS50 SKU $name lacks expected vCPU, generation 2 or Trusted Launch support."
            }
            $seen[$name] = $true
        }
        $next = $page['nextLink']
        if (!$next) { break }
        $uri = [uri]$next
        if ($next -isnot [string] -or !$uri.IsAbsoluteUri -or $uri.Scheme -ne 'https' -or
            $uri.Host -ne 'management.azure.com' -or !$uri.IsDefaultPort -or $uri.UserInfo -or
            $uri.Fragment -or $uri.AbsolutePath -ne $path -or !$uri.Query -or
            $links[$next] -or $links.Count -ge 24) { throw 'Unsafe or excessive VS50 SKU pagination.' }
        $links[$next] = $true
        $page = Invoke-AdminArm GET $path '2021-07-01' -SkuNextLink $next
    }
    foreach ($size in $Sizes) {
        if (!$seen[$size]) { throw "VS50 SKU $size missing in West Europe." }
    }
}

function Assert-VS50Quota($Subscription, $Cores) {
    # Both regional and family-specific vCPU quotas apply. Quota never guarantees capacity.
    # https://learn.microsoft.com/rest/api/compute/usage/list
    $path = "$Subscription/providers/Microsoft.Compute/locations/westeurope/usages"
    $usage = Invoke-AdminArm GET $path '2025-04-01'
    if ($usage['nextLink']) { throw 'VS50 cannot validate a partial usage list.' }
    foreach ($metric in 'cores','standardDSv5Family','virtualMachines') {
        $rows = @($usage.value | Where-Object { $_.name.value -eq $metric })
        if ($metric -eq 'virtualMachines' -and !$rows.Count) { continue }
        if ($rows.Count -ne 1) { throw "VS50 requires a single quota record for $metric." }
        $row = $rows[0]
        foreach ($n in $row.limit,$row.currentValue) {
            if (($n -isnot [int] -and $n -isnot [long]) -or $n -lt 0) { throw "Invalid VS50 quota for $metric." }
        }
        $needed = if ($metric -eq 'virtualMachines') { 4 } else { $Cores }
        $free = $row.limit - $row.currentValue
        if ($free -lt $needed) { throw "Insufficient West Europe quota for $metric. Need $needed free, found $free." }
    }
}

function Assert-VS50Preflight($Plan,$Paths) {
    $cost = Get-VS50Estimate $Plan
    Assert-AccessGuid $Plan.subscriptionId
    Assert-AccessGuid $Plan.tenantId
    if ($Plan.edition -cne 'VisualStudio50' -or $Plan.profile -cne 'Infra' -or $Plan.location -cne 'westeurope' -or
        ($Plan.Contains('currency') -and $Plan.currency -cne 'USD') -or
        $Paths.Subscription -cne "/subscriptions/$($Plan.subscriptionId)" -or
        $Plan.offerConfirmed -isnot [bool] -or !$Plan.offerConfirmed) {
        throw 'VS50 requires confirmed personal VS USD 50 credit, Infra and the intended West Europe subscription.'
    }
    $sizes = @($Plan.nodeSizes.Values | Sort-Object -Unique)
    if ($Plan.vmSizes -isnot [array] -or $Plan.vmSizes.Count -ne $sizes.Count -or
        @($sizes | Where-Object { $_ -cnotin $Plan.vmSizes }).Count) {
        throw 'VS50 vmSizes must match the unique node sizes exactly.'
    }
    Assert-VS50Money $Plan.maxRunUsd 1 12 'maxRunUsd'
    Assert-VS50Money $Plan.remainingUsd 0.01 50 'remainingUsd'
    if ($cost.runUsd -gt (ConvertTo-VS50Decimal $Plan.maxRunUsd) -or $cost.runUsd -gt (ConvertTo-VS50Decimal $Plan.remainingUsd)) {
        throw "VS50 estimated USD $($cost.runUsd) exceeds the run allowance or manually confirmed credit."
    }

    # https://learn.microsoft.com/rest/api/resources/subscriptions/get
    # https://learn.microsoft.com/azure/cost-management-billing/costs/understand-cost-mgt-data
    $sub = Invoke-AdminArm GET $Paths.Subscription '2022-12-01'
    if ($sub.subscriptionId -isnot [string] -or $sub.tenantId -isnot [string] -or $sub.state -isnot [string] -or
        $sub.subscriptionId -ne $Plan.subscriptionId -or $sub.tenantId -ne $Plan.tenantId -or
        $sub.state -ne 'Enabled' -or ($sub['id'] -and $sub.id -ne $Paths.Subscription)) {
        throw 'VS50 requires the selected, enabled subscription in the selected tenant.'
    }
    # Shared IDs, never proof of a specific VS offer or available funds. Require both checks.
    $policy = $sub.subscriptionPolicies
    if ($policy.spendingLimit -isnot [string] -or $policy.quotaId -isnot [string] -or
        $policy.spendingLimit -ne 'On' -or $policy.quotaId -notin 'MSDN_2014-09-01','MSDNDevTest_2014-09-01') {
        throw 'VS50 requires spendingLimit On and a recognized personal VS quota profile. Verify offer manually.'
    }
    Assert-AdminProviders $Plan $Paths
    Assert-VS50Skus $sizes $Paths.Subscription
    Assert-VS50Quota $Paths.Subscription $cost.cores
}
