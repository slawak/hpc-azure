# Administrator-only journal. The deadline is set exactly once, before the first Azure write.
function Assert-VS50Plan($Plan,[switch]$ForRevocation) {
    if ($Plan.profile -cne 'Infra' -or $Plan.watchdogRoles.Count -ne 2) { throw 'Invalid VS50 controller.' }
    $ids = @($Plan.role,$Plan.grants.Group)
    foreach ($kind in 'Lab','Trust') {
        $binding = $Plan.watchdogRoles[$kind]
        Assert-AccessGuid $binding.role
        Assert-AccessGuid $binding.grant
        $ids += $binding.role,$binding.grant
    }
    if (@($ids | Sort-Object -Unique).Count -ne 6) { throw 'Duplicate VS50 controller identifiers.' }
    if ($Plan.watchdogId) {
        Assert-AccessGuid $Plan.watchdogId
        if ($Plan.watchdogId -eq $Plan.principalId) { throw 'Identical agent and controller.' }
    }
    if ($ForRevocation) { return }
    . "$PSScriptRoot/VS50.Budget.ps1"
    . "$PSScriptRoot/VS50.Preflight.ps1"
    if ($Plan.location -cne 'westeurope' -or $Plan.currency -cne 'USD' -or
        $Plan.offerConfirmed -isnot [bool] -or !$Plan.offerConfirmed -or $Plan.allowMissingBudget -isnot [bool]) {
        throw 'Require the confirmed personal USD offer and West Europe.'
    }
    Assert-VS50BudgetContact $Plan.budgetEmail
    $estimate = Get-VS50Estimate $Plan
    Assert-VS50Money $Plan.maxRunUsd 1 12 'maxRunUsd'
    Assert-VS50Money $Plan.remainingUsd 0.01 50 'remainingUsd'
    if ($estimate.runUsd -gt (ConvertTo-VS50Decimal $Plan.maxRunUsd) -or $estimate.runUsd -gt (ConvertTo-VS50Decimal $Plan.remainingUsd) -or
        $estimate.runUsd -ne (ConvertTo-VS50Decimal $Plan.estimatedRunUsd) -or $estimate.hourlyUsd -ne (ConvertTo-VS50Decimal $Plan.estimatedHourlyUsd)) {
        throw 'VS50 estimate changed or exceeds the approved allowance or remaining credit.'
    }
    if (($Plan.vmSizes -join ',') -cne (($Plan.nodeSizes.Values | Sort-Object -Unique) -join ',')) {
        throw 'Unexpected VS50 VM sizes.'
    }
    if ($Plan.phase -eq 'Planned') {
        if ($Plan.expiresUnix -ne 0 -or $Plan.watchdogId -or $Plan['startedUnix']) { throw 'Reused timer.' }
    } elseif ($Plan.startedUnix -le 0 -or $Plan.startedUnix -gt [datetimeoffset]::UtcNow.ToUnixTimeSeconds()+60 -or
        ($Plan.expiresUnix -ne $Plan.startedUnix + 60L * $Plan.lifetimeMinutes)) { throw 'Invalid VS50 deadline.' }
}

function Assert-VS50Time($Plan,[int]$MinimumSeconds=0) {
    if ($Plan.expiresUnix -le [datetimeoffset]::UtcNow.ToUnixTimeSeconds() + $MinimumSeconds) {
        throw 'VS50 deadline reached or insufficient time. Check cleanup and revoke. Never extend the lease.'
    }
}
