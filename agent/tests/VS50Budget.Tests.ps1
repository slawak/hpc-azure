#requires -Version 7.4
# Exercise the actual ARM adapter. HTTP, clock and credentials are synthetic.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../access/Access.Arm.ps1"
. "$PSScriptRoot/../access/VS50.Budget.ps1"
function Assert-BudgetTest($Ok,$Message) { if (!$Ok) { throw $Message } }
function Expect-BudgetError($Action,$Like) {
    try { & $Action } catch {
        if ($_.Exception.Message.Contains($plan.budgetEmail)) { throw 'Private budget address leaked in error.' }
        if ($_.Exception.Message -like $Like) { return }
        throw
    }
    throw "Expected error matching $Like"
}
function Get-VS50BudgetUtc { return $mock.time }
function Start-Sleep { param($Seconds) }
function Invoke-WebRequest {
    param($Method,$Uri,$Authentication,$Token,$MaximumRedirection,$SkipHttpErrorCheck,$TimeoutSec,
        $ErrorAction,$Verbose,$Debug,$Body,$ContentType)
    $mock.calls.Add($Method)
    if ($Uri -cne "https://management.azure.com$($expectedId)?api-version=2026-06-01" -or
        $Method -notin 'GET','PUT' -or $MaximumRedirection -ne 0 -or $Authentication -ne 'Bearer') {
        throw 'Unexpected endpoint, method or credentials.'
    }
    if ($mock.failure -and $mock.failure -eq $Method) {
        return @{StatusCode=$mock.http; Content=(@{error=@{code=$mock.code;message=$plan.budgetEmail}} | ConvertTo-Json)}
    }
    if ($Method -eq 'PUT') {
        if ($mock.record) { throw 'Unexpected budget overwrite' }
        $record = [Text.Encoding]::UTF8.GetString($Body) | ConvertFrom-Json -AsHashtable
        if ($record.properties.Contains('currency') -or $record.properties.Contains('currentSpend')) {
            throw 'Invalid read-only property'
        }
        $record.properties.currentSpend = @{amount=0.00;unit=$mock.unit}
        $record.type='Microsoft.Consumption/budgets'
        $record.name=$expectedId.Split('/')[-1]
        $record.id=$expectedId.Substring(1)
        $mock.record=$record
        return @{StatusCode=201;Content='{}'}
    }
    if (!$mock.record) { return @{StatusCode=404;Content=''} }
    $json = ConvertTo-Json $mock.record -Depth 20 -Compress
    return @{StatusCode=200; Content=[Text.Encoding]::UTF8.GetBytes($json)}
}

$subscription = [guid]::NewGuid().ToString()
$plan = @{
    subscriptionId=$subscription;profile='Infra';edition='VisualStudio50';labId='vs50-abcdef12'
    budgetEmail='lab+admin@example.test';allowMissingBudget=$false;location='westeurope';currency='USD';reviewHours=8
}
$script:ApprovalSubscription = "/subscriptions/$subscription"
$script:AdminBearer = ConvertTo-SecureString 'never-send-this' -AsPlainText -Force
$paths = @{Lab="$script:ApprovalSubscription/resourceGroups/rg-vs50-abcdef12"}
$expectedId = "$($paths.Lab)/providers/Microsoft.Consumption/budgets/hpc-vs50-vs50-abcdef12"
$mock = @{
    time=[datetime]::new(2026,12,31,23,55,0,[DateTimeKind]::Utc)
    calls=[Collections.Generic.List[string]]::new()
    failure=''; http=0; code=''; record=$null; unit='USD'
}
try {
    Assert-VS50Budget @{profile='Operate'} $paths -Create
    Expect-BudgetError { Assert-VS50Budget $plan @{Lab=$script:ApprovalSubscription} -Create } '*scope*'
    foreach ($address in 'invalid','a@example.test,b@example.test',"a@example.test`nBcc: other@example.test") {
        $copy = $plan.Clone()
        $copy.budgetEmail = $address
        Expect-BudgetError { Assert-VS50Budget $copy $paths -Create } '*single administrator*'
    }
    Assert-BudgetTest ($mock.calls.Count -eq 0) 'Invalid inputs reached ARM'
    Expect-BudgetError { Assert-VS50Budget $plan $paths } '*Missing or unexpected*'
    Assert-BudgetTest (($mock.calls -join ',') -ceq 'GET') 'Audit wrote to ARM'
    $mock.calls.Clear()
    $output = @(Assert-VS50Budget $plan $paths -Create)
    Assert-BudgetTest ($output.Count -eq 0 -and ($mock.calls -join ',') -ceq 'GET,PUT,GET') 'Readback missing or unwanted output'
    $actual = $mock.record.properties
    Assert-BudgetTest ($actual.amount -eq 50 -and $actual.timeGrain -ceq 'Monthly' -and
        $actual.category -ceq 'Cost' -and $plan.budgetState -ceq 'VerifiedUSD' -and
        $plan.budgetStartMonth -ceq '2026-12') 'Wrong month, amount or budget category'
    $alerts = $actual.notifications.Values | Sort-Object threshold
    Assert-BudgetTest ((($alerts | ForEach-Object { $_.threshold * $actual.amount / 100 }) -join ',') -ceq '10,25,40,45') 'Wrong USD alerts'
    foreach ($alert in $alerts) {
        Assert-BudgetTest ($alert.enabled -and $alert.operator -ceq 'GreaterThanOrEqualTo' -and
            $alert.thresholdType -ceq 'Actual' -and $alert.contactEmails[0] -ceq $plan.budgetEmail) 'Invalid alert'
    }
    $mock.record.id = $expectedId
    $mock.time = $mock.time.AddHours(1)
    $mock.calls.Clear()
    Assert-VS50Budget $plan $paths
    Assert-VS50Budget $plan $paths -Create
    Assert-BudgetTest (($mock.calls -join ',') -ceq 'GET,GET') 'Rollover recreated budget'
    $baseline = $mock.record | ConvertTo-Json -Depth 20
    $plan.allowMissingBudget = $true
    $key = 'Actual_GreaterThanOrEqualTo_20_Percent'
    $cases = @(
        { $mock.record.id='/other' }
        { $p.amount=500 }
        { $p.category='Usage' }
        { $p.timeGrain='Annual' }
        { $p.filter=@{tags=@{name='project'}} }
        { $p.currentSpend.unit='EUR' }
        { $p.Remove('currentSpend') }
        { $p.timePeriod.startDate=$mock.time.AddDays(1) }
        { $p.timePeriod.endDate=$mock.time.AddMinutes(1) }
        { $n.enabled=$false }
        { $n.enabled='false' }
        { $n.threshold=90 }
        { $n.thresholdType='Forecasted' }
        { $n.operator='GreaterThan' }
        { $n.contactEmails=@('unexpected@example.test') }
        { $n.contactGroups=@('/unexpected') }
        { $n.contactRoles=@('Reader') }
        { $p.notifications.Remove($key) }
        { $p.notifications['unexpected']=$n }
    )
    foreach ($mutate in $cases) {
        $mock.record = $baseline | ConvertFrom-Json -AsHashtable
        $p = $mock.record.properties
        $n = $p.notifications[$key]
        & $mutate
        Expect-BudgetError { Assert-VS50Budget $plan $paths -Create } '*'
    }
    $mock.record = $baseline | ConvertFrom-Json -AsHashtable
    $mock.time = $mock.time.AddYears(1)
    Expect-BudgetError { Assert-VS50Budget $plan $paths } '*time period*'
    $mock.record = $null
    Expect-BudgetError { Assert-VS50Budget $plan $paths -Create } '*Missing or unexpected*'
    Assert-BudgetTest ($mock.calls -notcontains 'PUT') 'Drift triggered overwrite'
    $mock.failure='GET'; $mock.http=400; $mock.code='SubscriptionTypeNotSupported'
    Expect-BudgetError { Assert-VS50Budget $plan $paths } '*SubscriptionTypeNotSupported*'
    $plan.Remove('budgetState')
    $plan.Remove('budgetStartMonth')
    $plan.allowMissingBudget=$false
    Expect-BudgetError { Assert-VS50Budget $plan $paths -Create } '*SubscriptionTypeNotSupported*'
    $plan.allowMissingBudget=$true
    foreach ($code in 'AuthorizationFailed','BadRequest','SubscriptionNotFound','SubscriptionTypeNotSupported') {
        $mock.code=$code
        foreach ($http in 401,403,429,500) {
            $mock.http=$http
            Expect-BudgetError { Assert-VS50Budget $plan $paths } "*HTTP $http *"
        }
    }
    $mock.http=400; $mock.code='BadRequest'
    Expect-BudgetError { Assert-VS50Budget $plan $paths } '*BadRequest*'
    foreach ($method in 'GET','PUT') {
        $mock.http = if ($method -eq 'GET') { 400 } else { 409 }
        $mock.failure=$method; $mock.code='SubscriptionTypeNotSupported'
        $warning = @(Assert-VS50Budget $plan $paths -Create 3>&1)
        Assert-BudgetTest ($warning.Count -eq 1 -and $warning[0] -is [Management.Automation.WarningRecord] -and
            !$warning[0].Message.Contains($plan.budgetEmail) -and $plan.budgetState -ceq 'SubscriptionTypeNotSupported') 'Exception not audited'
    }
    $mock.failure=''
    Expect-BudgetError { Assert-VS50Budget $plan $paths } '*Missing or unexpected*'
    $mock.unit='EUR'
    Expect-BudgetError { Assert-VS50Budget $plan $paths -Create } '*USD*'
    Write-Host "PASS VS50 group budget, USD, four alerts, rollover, $($cases.Count) drift cases and explicit unsupported offer handling."
} finally { $script:AdminBearer.Dispose() }
