# Administrative only. The agent has no Microsoft.Consumption permissions.
# https://learn.microsoft.com/azure/cost-management-billing/costs/tutorial-acm-create-budgets
function Get-VS50BudgetId($Plan,$Paths) {
    $expected = "/subscriptions/$($Plan.subscriptionId)/resourceGroups/rg-$($Plan.labId)"
    if ($Plan.profile -cne 'Infra' -or $Plan.edition -cne 'VisualStudio50' -or
        $Plan.location -cne 'westeurope' -or $Plan.labId -cnotmatch '\A[a-z][a-z0-9]{1,14}-[a-f0-9]{8}\z' -or
        $Paths.Lab -ine $expected -or $Plan['currency'] -cne 'USD') {
        throw 'Invalid VS50 budget scope, region or currency.'
    }
    return "$expected/providers/Microsoft.Consumption/budgets/hpc-vs50-$($Plan.labId)"
}

function Get-VS50BudgetUtc { [datetime]::UtcNow }

function Assert-VS50BudgetContact($Address) {
    $parsed = $null
    if ($Address -isnot [string] -or $Address.Length -gt 254 -or
        $Address -match '[\s<>,;:"()\\]' -or ![Net.Mail.MailAddress]::TryCreate($Address,[ref]$parsed) -or
        $parsed.Address -cne $Address -or !$parsed.Host.Contains('.')) {
        throw 'Specify a single administrator notification address without display name.'
    }
}

# https://learn.microsoft.com/rest/api/consumption/budgets/create-or-update?view=rest-consumption-2026-06-01
function Get-VS50BudgetBody($Plan,[datetime]$Start) {
    $alerts = @{}
    foreach ($percent in 20,50,80,90) {
        $alerts["Actual_GreaterThanOrEqualTo_${percent}_Percent"] = @{
            enabled=$true; operator='GreaterThanOrEqualTo'; threshold=$percent; thresholdType='Actual'
            contactEmails=@($Plan.budgetEmail)
        }
    }
    # The API derives the currency from the scope. Read it back before any grant.
    $culture = [Globalization.CultureInfo]::InvariantCulture
    return @{properties=@{
        category='Cost'; amount=50; timeGrain='Monthly'
        timePeriod=@{
            startDate=$Start.ToString('yyyy-MM-ddTHH:mm:ssZ',$culture)
            endDate=$Start.AddMonths(12).AddDays(-1).ToString('yyyy-MM-ddTHH:mm:ssZ',$culture)
        }
        notifications=$alerts
    }}
}

function ConvertTo-VS50BudgetUtc($Value) {
    # Invoke-AdminArm uses ConvertFrom-Json -AsHashtable. PS may have parsed ISO strings.
    if ($Value -is [datetime] -and $Value.Kind -ne 'Unspecified') { return $Value.ToUniversalTime() }
    if ($Value -is [datetimeoffset]) { return $Value.UtcDateTime }
    $parsed = [datetimeoffset]::MinValue
    if ($Value -is [string] -and $Value -match '(Z|[+-]\d\d:\d\d)$' -and
        [datetimeoffset]::TryParse($Value,[Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::AdjustToUniversal,[ref]$parsed)) {
        return $parsed.UtcDateTime
    }
    throw 'Missing or invalid Azure budget time period.'
}

# https://learn.microsoft.com/rest/api/consumption/budgets/get?view=rest-consumption-2026-06-01
function Assert-VS50BudgetResult($Record,$Id,$Body,[datetime]$Now,[int]$ReviewHours) {
    # Both ARM resource ID spellings occur in Microsoft examples.
    if (!$Record -or $Record.id -notin $Id,$Id.Substring(1) -or
        $Record.type -ine 'Microsoft.Consumption/budgets' -or $Record.name -ine $Id.Split('/')[-1]) {
        throw 'Missing or unexpected VS50 budget.'
    }
    $actual = $Record.properties
    $expected = $Body.properties
    if ($actual.category -cne 'Cost' -or $actual.timeGrain -cne 'Monthly' -or
        $actual.amount -isnot [ValueType] -or $actual.amount -is [bool] -or $actual.amount -ne 50 -or
        ($null -ne $actual['filter'] -and
            ($actual.filter -isnot [Collections.IDictionary] -or $actual.filter.Count -ne 0))) {
        throw 'Expected an unfiltered monthly group budget of 50.'
    }
    if (!$actual['currentSpend'] -or $actual.currentSpend['unit'] -cne 'USD') {
        throw 'Azure did not confirm USD. Check the billing currency and availability of cost data before granting access.'
    }
    $start = ConvertTo-VS50BudgetUtc $actual.timePeriod.startDate
    $end = ConvertTo-VS50BudgetUtc $actual.timePeriod.endDate
    if ($start -ne (ConvertTo-VS50BudgetUtc $expected.timePeriod.startDate) -or
        $end -ne (ConvertTo-VS50BudgetUtc $expected.timePeriod.endDate) -or
        $start -gt $Now -or $end -le $Now.AddHours($ReviewHours)) {
        throw 'Budget time period changed or fails to cover the review window.'
    }
    $alerts = $actual.notifications
    if ($alerts -isnot [Collections.IDictionary] -or $alerts.Count -ne 4) {
        throw 'Expected four VS50 alerts.'
    }
    foreach ($name in $expected.notifications.Keys) {
        $rule = $alerts[$name]
        $wanted = $expected.notifications[$name]
        if (!$rule -or $rule.enabled -isnot [bool] -or !$rule.enabled -or
            $rule.operator -cne $wanted.operator -or $rule.thresholdType -cne 'Actual' -or
            $rule.threshold -isnot [ValueType] -or $rule.threshold -is [bool] -or
            $rule.threshold -ne $wanted.threshold -or $rule.contactEmails -isnot [array] -or
            $rule.contactEmails.Count -ne 1 -or $rule.contactEmails[0] -cne $wanted.contactEmails[0] -or
            $rule['contactGroups'] -or $rule['contactRoles']) {
            throw 'Unexpected VS50 alert threshold, mode or recipient.'
        }
    }
}

function Assert-VS50Budget($Plan,$Paths,[switch]$Create) {
    if ($Plan['edition'] -cne 'VisualStudio50') { return }
    $id = Get-VS50BudgetId $Plan $Paths
    Assert-VS50BudgetContact $Plan.budgetEmail
    if ($Plan.allowMissingBudget -isnot [bool]) { throw 'Invalid VS50 budget exception flag.' }
    $version = '2026-06-01'
    $now = Get-VS50BudgetUtc
    $month = [datetime]::new($now.Year,$now.Month,1,0,0,0,[DateTimeKind]::Utc)
    $state = $Plan['budgetState']
    if ($state -and $state -notin 'VerifiedUSD','SubscriptionTypeNotSupported') { throw 'Unknown budget status.' }
    if ($state -eq 'VerifiedUSD') {
        # A later month resets spending, not the original budget start date.
        $month = [datetime]::ParseExact("$($Plan.budgetStartMonth)-01",'yyyy-MM-dd',
            [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]'AssumeUniversal,AdjustToUniversal')
    }
    $body = Get-VS50BudgetBody $Plan $month
    $method = 'GET'
    try {
        $result = Invoke-AdminArm GET $id $version -Optional
        if (!$result -and $Create -and $state -ne 'VerifiedUSD') {
            # No updates, no subscription-level budget, no overwrite of detected drift.
            $method = 'PUT'
            $null = Invoke-AdminArm PUT $id $version $body
            $method = 'GET'
            $result = Invoke-AdminArm GET $id $version
        }
    } catch {
        # Match only the sanitized error format from Access.Arm.ps1 for this request.
        # https://learn.microsoft.com/azure/cost-management-billing/costs/cost-management-error-codes#subscriptiontypenotsupported
        $unsupported = $_.Exception.Message -cin @(
            "ARM $method $id returned HTTP 400 (SubscriptionTypeNotSupported).",
            "ARM $method $id returned HTTP 409 (SubscriptionTypeNotSupported)."
        )
        if (!$unsupported -or !$Plan.allowMissingBudget -or $state -eq 'VerifiedUSD') { throw }
        $Plan.budgetState = 'SubscriptionTypeNotSupported'
        $Plan.budgetCheckedUtc = $now.ToString('o')
        Write-Warning "VS50 $($Plan.labId) $($Plan.budgetCheckedUtc) SubscriptionTypeNotSupported. Explicit exception. No verified alerts. Check the credit manually."
        return
    }
    Assert-VS50BudgetResult $result $id $body $now $Plan.reviewHours
    $Plan.budgetState = 'VerifiedUSD'
    $Plan.budgetStartMonth = $month.ToString('yyyy-MM',[Globalization.CultureInfo]::InvariantCulture)
    $Plan.budgetCheckedUtc = $now.ToString('o')
}
