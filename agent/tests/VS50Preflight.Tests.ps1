#requires -Version 7.4
# Synthetic ARM responses. Exercise the real administrator URL builder without az or HTTPS.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../access/Access.Model.ps1"
. "$PSScriptRoot/../access/Access.Arm.ps1"
. "$PSScriptRoot/../access/VS50.Preflight.ps1"

$tenant = [guid]::NewGuid().ToString()
$subscription = [guid]::NewGuid().ToString()
$script:ApprovalSubscription = "/subscriptions/$subscription"
$script:AdminBearer = ConvertTo-SecureString 'offline' -AsPlainText -Force
$paths = @{ Subscription = $script:ApprovalSubscription }
$skuPath = "$script:ApprovalSubscription/providers/Microsoft.Compute/skus"
$nextLink = "https://management.azure.com$($skuPath)?api-version=2021-07-01&`$skiptoken=two"
$small = 'Standard_D2s_v5'
$large = 'Standard_D4s_v5'

function New-TestSku($Name,$Cpu) {
    @{
        name=$Name; resourceType='virtualMachines'; family='standardDSv5Family'
        locations=@('westeurope'); restrictions=@()
        capabilities=@(@{name='vCPUs';value=$Cpu},@{name='HyperVGenerations';value='V1,V2'})
    }
}
function New-TestData {
    @{
        plan=@{
            subscriptionId=$subscription; tenantId=$tenant; location='westeurope'
            edition='VisualStudio50'; profile='Infra'; lifetimeMinutes=360; offerConfirmed=$true
            nodeSizes=@{DC01=$small;HN01=$large;CN01=$small;CN02=$small}; vmSizes=@($small,$large)
            maxRunUsd=12; remainingUsd=11.87; currency='USD'
        }
        subscription=@{
            id=$paths.Subscription; tenantId=$tenant; subscriptionId=$subscription; state='Enabled'
            subscriptionPolicies=@{quotaId='MSDN_2014-09-01';spendingLimit='On'}
        }
        locations=@{value=@(@{name='westeurope'})}; unregistered=''
        first=@{value=@((New-TestSku $small '2'));nextLink=$nextLink}
        second=@{value=@((New-TestSku $large '4'))}
        usage=@{value=@(
            @{name=@{value='cores'};currentValue=10;limit=20}
            @{name=@{value='standardDSv5Family'};currentValue=2;limit=12}
            @{name=@{value='virtualMachines'};currentValue=1;limit=5}
        )}
        calls=[Collections.Generic.List[string]]::new()
    }
}

function Invoke-WebRequest {
    param($Method,$Uri,$Authentication,$Token,$MaximumRedirection,$SkipHttpErrorCheck,$TimeoutSec,
        $ErrorAction,$Verbose,$Debug,$Body,$ContentType)
    $url = [uri]$Uri
    if ($Method -ne 'GET' -or $Body -or $MaximumRedirection -ne 0 -or $url.Scheme -ne 'https' -or
        $url.Authority -ne 'management.azure.com' -or $Authentication -ne 'Bearer' -or
        $Token -isnot [securestring]) { throw 'Unexpected HTTP call.' }
    $path = $url.AbsolutePath
    $data.calls.Add($path)
    $payload = switch ($path) {
        $script:ApprovalSubscription { $data.subscription }
        "$script:ApprovalSubscription/locations" { $data.locations }
        "$script:ApprovalSubscription/providers/Microsoft.Compute/locations/westeurope/usages" { $data.usage }
        $skuPath {
            if ($Uri -ceq $nextLink) { $data.second }
            elseif ([uri]::UnescapeDataString($url.Query) -ceq "?api-version=2021-07-01&`$filter=location eq 'westeurope'") {
                $data.first
            } else { throw 'Unexpected SKU filter.' }
        }
        default {
            if (!$path.StartsWith("$script:ApprovalSubscription/providers/Microsoft.")) { throw 'Unexpected provider.' }
            $state = if ($data.unregistered -and $path.EndsWith($data.unregistered)) { 'NotRegistered' } else { 'Registered' }
            @{registrationState=$state}
        }
    }
    @{StatusCode=200; Content=($payload | ConvertTo-Json -Depth 20 -Compress)}
}

$data = New-TestData
# Exercise JSON wire types used by the control file.
$data.plan = $data.plan | ConvertTo-Json -Depth 10 | ConvertFrom-Json -AsHashtable
$estimate = Get-VS50Estimate $data.plan
if ($data.calls.Count -or $estimate.cores -ne 10 -or $estimate.hourlyUsd -ne 1.59d -or $estimate.runUsd -ne 11.87d) {
    throw 'Unexpected standard estimate or HTTP access during estimation.'
}
if (@(Assert-VS50Preflight $data.plan $paths).Count) { throw 'Unexpected administrator output.' }
foreach ($ns in 'Microsoft.Sql','Microsoft.Compute','Microsoft.Network','Microsoft.Logic','Microsoft.ManagedIdentity') {
    if ("$script:ApprovalSubscription/providers/$ns" -notin $data.calls) { throw "Missing $ns check." }
}
$data.subscription.subscriptionPolicies.quotaId = 'MSDNDevTest_2014-09-01'
$data.first.value[0].restrictions = @(@{type='Zone'})
Assert-VS50Preflight $data.plan $paths
$data.plan.lifetimeMinutes = 60
$data.plan.nodeSizes.HN01 = $small
$data.plan.vmSizes = @($small)
$data.first.Remove('nextLink')
Assert-VS50Preflight $data.plan $paths
$smaller = Get-VS50Estimate $data.plan
if ($smaller.cores -ne 8 -or $smaller.runUsd -ne 2.78d) { throw 'Incorrect reduced profile calculation.' }

$script:negativeTests = 0
function Assert-Rejection([scriptblock]$Change,$Pattern,[switch]$Offline) {
    $data = New-TestData
    & $Change
    try { Assert-VS50Preflight $data.plan $paths }
    catch {
        if ($_.Exception.Message -notlike $Pattern) { throw }
        if ($Offline -and $data.calls.Count) { throw 'Local rejection contacted ARM.' }
        $script:negativeTests++
        return
    }
    throw "Unexpected acceptance for $Change"
}

Assert-Rejection { $data.plan.offerConfirmed='true' } '*confirmed*' -Offline
Assert-Rejection { $data.plan.offerConfirmed=$false } '*confirmed*' -Offline
Assert-Rejection { $data.plan.profile='Operate' } '*confirmed*' -Offline
Assert-Rejection { $data.plan.location='eastus' } '*confirmed*' -Offline
Assert-Rejection { $data.plan.currency='EUR' } '*confirmed*' -Offline
Assert-Rejection { $data.plan.lifetimeMinutes=361 } '*minutes*' -Offline
Assert-Rejection { $data.plan.lifetimeMinutes=60.5 } '*minutes*' -Offline
Assert-Rejection { $data.plan.nodeSizes.Remove('CN01') } '*four nodes*' -Offline
Assert-Rejection { $data.plan.nodeSizes.CN02='Standard_E8s_v5' } '*CN02*' -Offline
Assert-Rejection { $data.plan.vmSizes=@($small) } '*vmSizes*' -Offline
Assert-Rejection { $data.plan.maxRunUsd=11.86 } '*exceeds*' -Offline
Assert-Rejection { $data.plan.remainingUsd=11.86 } '*exceeds*' -Offline
Assert-Rejection { $data.plan.remainingUsd=11.8699 } '*exceeds*' -Offline
Assert-Rejection { $data.plan.maxRunUsd=13 } '*maxRunUsd*' -Offline
Assert-Rejection { $data.plan.remainingUsd=[double]::NaN } '*remainingUsd*' -Offline
Assert-Rejection { $data.plan.remainingUsd='50' } '*remainingUsd*' -Offline
Assert-Rejection { $data.plan.nodeSizes.CN02=$large } '*exceeds*' -Offline
Assert-Rejection { $data.subscription.subscriptionId=[guid]::NewGuid().ToString() } '*enabled*'
Assert-Rejection { $data.subscription.tenantId=[guid]::NewGuid().ToString() } '*enabled*'
Assert-Rejection { $data.subscription.state='Warned' } '*enabled*'
Assert-Rejection { $data.subscription.subscriptionPolicies.quotaId='PayAsYouGo_2014-09-01' } '*quota profile*'
Assert-Rejection { $data.subscription.subscriptionPolicies.spendingLimit='Off' } '*spendingLimit*'
Assert-Rejection { $data.subscription.subscriptionPolicies.spendingLimit='CurrentPeriodOff' } '*spendingLimit*'
Assert-Rejection { $data.subscription.subscriptionPolicies.spendingLimit=@() } '*spendingLimit*'
Assert-Rejection { $data.unregistered='Microsoft.Logic' } '*register Microsoft.Logic*'
Assert-Rejection { $data.locations.value[0].name='eastus' } '*region*'
Assert-Rejection { $data.first.value[0].locations=@('eastus') } '*West Europe DSv5*'
Assert-Rejection { $data.first.value[0].family='standardDv5Family' } '*West Europe DSv5*'
Assert-Rejection { $data.second.value[0].restrictions=@(@{type='Location'}) } '*restricted*'
Assert-Rejection { $data.first.value[0].capabilities[0].value='4' } '*vCPU*'
Assert-Rejection { $data.second.value[0].capabilities[1].value='V1' } '*generation 2*'
Assert-Rejection { $data.first.value[0].capabilities+=@{name='TrustedLaunchDisabled';value='True'} } '*Trusted Launch*'
Assert-Rejection { $data.first.Remove('nextLink') } '*missing*'
Assert-Rejection { $data.first.nextLink=$nextLink.Replace('management.azure.com','example.org') } '*pagination*'
Assert-Rejection { $data.first.nextLink=$nextLink.Replace($subscription,[guid]::NewGuid().ToString()) } '*pagination*'
Assert-Rejection { $data.second.nextLink=$nextLink } '*pagination*'
Assert-Rejection { $data.usage.value[0].currentValue=11 } '*Insufficient*cores*'
Assert-Rejection { $data.usage.value[1].limit=11 } '*Insufficient*standardDSv5Family*'
Assert-Rejection { $data.usage.value[2].limit=4 } '*Insufficient*virtualMachines*'
Assert-Rejection { $data.usage.value[1].currentValue=-1 } '*Invalid*quota*'
Assert-Rejection { $data.usage.value[1].name.value='unknown' } '*single quota*'
Assert-Rejection { $data.usage.nextLink=$nextLink } '*partial usage*'
Write-Host "PASS VS50 cost, offer, providers, SKU pages and free vCPUs. $negativeTests rejection checks. Synthetic HTTP only."
