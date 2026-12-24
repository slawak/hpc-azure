#requires -Version 7.4
# Operator process only. Share the signed-in-user guard, ARM destination checks,
# tag-checked deletion workflow and custom role verification with the VS50 lab.
foreach ($source in 'Access.Model','Access.Arm','Access.Lifecycle','VS50.Watchdog') {
    . "$PSScriptRoot/../../agent/access/$source.ps1"
}

function Get-McmLease($SubscriptionId,$TenantId,$Lease,$Expiry,$Grant,[switch]$Cleanup,[switch]$Run10,[string]$ImageVersion) {
    foreach ($id in $SubscriptionId,$TenantId,$Lease) { Assert-AccessGuid $id }
    if ($Run10) {
        if ($null -ne $Grant -or $ImageVersion -cnotmatch '\A[0-9]+\.[0-9]+\.[0-9]+\z') {
            throw 'Run 10 requires a fixed image version and no timer grant.'
        }
    } else { Assert-AccessGuid $Grant }
    $maxSeconds = if ($Run10) {172800} else {36000}
    $now = [datetimeoffset]::UtcNow.ToUnixTimeSeconds()
    if ([string]$Expiry -cnotmatch '\A\d{10}\z' -or (!$Cleanup -and ([long]$Expiry -le $now + 1800 -or
        [long]$Expiry -gt $now + $maxSeconds))) { throw "Require a fixed expiry after 30 minutes and within $maxSeconds seconds." }
    $suffix = $Lease.Substring(0,8)
    $plan = @{
        subscriptionId=$SubscriptionId; tenantId=$TenantId; lease=$Lease
        labId="hpcmcm08-$suffix"; location='swedencentral'; expiresUnix=[long]$Expiry
        watchdogRoles=@{Lab=@{role=$Lease;grant=$Grant}}
    }
    $sub = "/subscriptions/$SubscriptionId"
    $paths = @{
        Subscription=$sub; Lab="$sub/resourceGroups/rg-$($plan.labId)"
        Control="$sub/resourceGroups/rg-hpcmcmctl08-$suffix"
        Marker=@{
            purpose='McmStandard24'; hpcLease=$Lease; hpcExpiry=[string]$Expiry
            hpcLab=$plan.labId; hpcGrant=$Grant
        }
    }
    if ($Run10) {
        $paths.Remove('Control')
        $paths.Probe = "$sub/resourceGroups/rg-hpc-test-probe"
        $plan.Remove('watchdogRoles')
        $paths.Marker.Remove('hpcGrant')
        $paths.Marker.hpcCleanup = 'Agent'
        $paths.Marker.hpcRun = '10'
        $paths.Marker.hpcImageVersion = $ImageVersion
        return @{Plan=$plan; Paths=$paths}
    }
    # Reuse the VS50 Lab action and role only. There is no agent or trust object
    # in this operator deployment. Reject changes to the expected action set.
    $templatePaths = $paths.Clone()
    $templatePaths.Identity = $templatePaths.Fic = "Unused"
    $templatePlan = $plan.Clone()
    $templatePlan.principalId = "Unused"
    $templatePlan.watchdogRoles = @{Lab=$plan.watchdogRoles.Lab; Trust=@{role="Unused"; grant="Unused"}}
    $workflow = Get-VS50WorkflowBody $templatePlan $templatePaths
    $actions = $workflow.properties.definition.actions
    $actions.Remove('ReadTrust')
    $actions.Remove('ExpireTrust')
    if (($actions.Keys | Sort-Object) -join ',' -cne 'ExpireLab,ReadLab') { throw 'Unexpected expiry workflow.' }
    $binding = @(Get-VS50Bindings $templatePlan $templatePaths | Where-Object { $_.scope -eq $paths.Lab })
    if ($binding.Count -ne 1) { throw 'Expected a single group expiry role.' }
    @{
        Plan=$plan; Paths=$paths; Body=$workflow; Binding=$binding[0]
        WorkflowId=(Get-VS50WorkflowId $plan $paths)
    }
}

function Assert-McmProbeGroup($Context) {
    $probe = Invoke-AdminArm GET $Context.Paths.Probe '2022-09-01'
    if ($probe.id -ine $Context.Paths.Probe -or $probe.properties.provisioningState -ne 'Succeeded') {
        throw 'Check the existing rg-hpc-test-probe boundary group.'
    }
}

function Assert-McmGroup($Group,$Context,$ExpectedId) {
    if (!$Group -or $Group.id -ine $ExpectedId -or $Group.location -cne 'swedencentral' -or
        $Group.properties.provisioningState -ne 'Succeeded') { throw 'Missing or foreign resource group.' }
    if ($Group.tags['hpcRun'] -ceq '10' -and $Group.tags.Contains('hpcGrant')) {
        throw 'Unexpected Run 10 timer grant.'
    }
    if ($Group.tags['hpcRun'] -cne $Context.Paths.Marker['hpcRun']) { throw 'Wrong run profile.' }
    foreach ($key in $Context.Paths.Marker.Keys) {
        if ($Group.tags[$key] -cne $Context.Paths.Marker[$key]) { throw "Lease marker mismatch on $ExpectedId." }
    }
}

function Get-McmWatchdog($Context) {
    $logic = Invoke-AdminArm GET $Context.WorkflowId '2019-05-01'
    if ($logic.id -ine $Context.WorkflowId -or $logic.location -ne 'swedencentral' -or
        $logic.properties.state -ne 'Enabled' -or $logic.properties.provisioningState -ne 'Succeeded' -or
        !$logic.properties.version -or $logic.identity.type -ne 'SystemAssigned' -or
        $logic.identity.tenantId -ne $Context.Plan.tenantId) { throw 'Invalid expiry workflow.' }
    foreach ($key in $Context.Paths.Marker.Keys) {
        if ($logic.tags[$key] -cne $Context.Paths.Marker[$key]) { throw 'Foreign expiry workflow.' }
    }
    Assert-MatchingObject $logic.properties.definition $Context.Body.properties.definition 'Run 08 expiry'
    Assert-AccessGuid $logic.identity.principalId
    $Context.Plan.watchdogId = $logic.identity.principalId
    return $logic
}

# Azure CLI can serialize both limit and currentValue as decimal strings.
function ConvertTo-McmQuotaCount($Value,[string]$Metric) {
    if (($Value -is [int] -or $Value -is [long]) -and $Value -ge 0) { return [long]$Value }
    $count = 0L
    if ($Value -is [string] -and $Value -cmatch '\A[0-9]+\z' -and [long]::TryParse($Value,[ref]$count)) {
        return $count
    }
    throw "Invalid quota for $Metric."
}

# Query the actual mapping from VM SKU to quota family. Family identifiers are
# not derived from the VM name. No zone is requested in this profile.
# https://learn.microsoft.com/cli/azure/vm#az-vm-list-skus
# https://learn.microsoft.com/azure/virtual-machines/quotas
function Test-McmQuota($Skus,$Usage,[switch]$Run10) {
    $requests = @{
        Standard_D2s_v5 = @{Count=2; Cores=2; Disk='SCSI'}
        Standard_D4s_v5 = @{Count=2; Cores=4; Disk='SCSI'}
        Standard_D4as_v7 = @{Count=3; Cores=4; Disk='NVMe'}
    }
    if ($Run10) { $requests.Standard_D2s_v5.Count = 4 }
    $needed = @{cores=0;virtualMachines=0}
    $families = @{}
    foreach ($name in $requests.Keys) {
        $matchesSku = @($Skus | Where-Object { $_.name -ceq $name -and $_.resourceType -eq 'virtualMachines' })
        if ($matchesSku.Count -ne 1) { throw "Missing or ambiguous SKU $name." }
        $sku = $matchesSku[0]
        if ($sku.family -notmatch '^standard[a-z0-9]+family$' -or 'swedencentral' -notin $sku.locations -or
            $null -eq $sku.restrictions -or @($sku.restrictions | Where-Object type -ne 'Zone').Count) {
            throw "Check the regional availability and restrictions for $name."
        }
        $cap = @{}
        foreach ($entry in $sku.capabilities) { $cap[$entry.name] = $entry.value }
        $request = $requests[$name]
        if ($cap.vCPUs -ne [string]$request.Cores -or 'V2' -notin ($cap.HyperVGenerations -split '\s*,\s*') -or
            $cap["TrustedLaunchDisabled"] -eq 'True' -or $cap.AcceleratedNetworkingEnabled -ne 'True' -or
            ($cap["DiskControllerTypes"] -and $request.Disk -notin ($cap["DiskControllerTypes"] -split '\s*,\s*'))) {
            throw "Unexpected CPU, Gen2, disk, network or Trusted Launch capabilities for $name."
        }
        $families[$name] = $sku.family
        $cores = $request.Cores * $request.Count
        $needed[$sku.family] += $cores
        $needed.cores += $cores
        $needed.virtualMachines += $request.Count
    }
    if ($families.Standard_D2s_v5 -ne $families.Standard_D4s_v5 -or $needed.Count -ne 4) {
        throw 'Unexpected McmStandard24 VM family mapping.'
    }
    if ($Run10 -and ($needed.cores -ne 28 -or $needed.virtualMachines -ne 9)) { throw 'Unexpected Run 10 topology.' }
    foreach ($metric in ($needed.Keys | Sort-Object)) {
        $rows = @($Usage | Where-Object { $_.name.value -eq $metric })
        if ($rows.Count -ne 1) { throw "Missing or duplicate quota record for $metric." }
        $row = $rows[0]
        $limit = ConvertTo-McmQuotaCount $row.limit $metric
        $used = ConvertTo-McmQuotaCount $row.currentValue $metric
        $free = $limit - $used
        if ($free -lt $needed[$metric]) { throw "$metric needs $($needed[$metric]) free, found $free." }
        if ($Run10 -and $metric -eq 'cores' -and $used -gt 30-$needed.cores) {
            throw "Run 10 requires 28 cores within the 30-vCPU ceiling in Sweden Central. Already in use: $used."
        }
        [pscustomobject]@{Metric=$metric;Needed=$needed[$metric];Free=$free;Limit=$limit}
    }
}

function Get-McmCapacity([string]$SubscriptionId,[switch]$Run10) {
    $argsCheck = @('--location','swedencentral','--subscription',$SubscriptionId,'--only-show-errors','-o','json')
    $raw = & $script:AdminCli vm list-skus --resource-type virtualMachines --all @argsCheck
    if ($LASTEXITCODE) { throw 'Cannot list subscription-specific VM SKUs.' }
    $skus = ($raw -join [Environment]::NewLine) | ConvertFrom-Json
    $raw = & $script:AdminCli vm list-usage @argsCheck
    if ($LASTEXITCODE) { throw 'Cannot read regional VM usage.' }
    Test-McmQuota $skus (($raw -join [Environment]::NewLine) | ConvertFrom-Json) -Run10:$Run10
}

# https://learn.microsoft.com/rest/api/compute/virtual-machine-images/list
# https://learn.microsoft.com/rest/api/compute/virtual-machine-images/get
function Resolve-McmRun10Image([string]$SubscriptionId,[string]$ImageVersion) {
    Assert-AccessGuid $SubscriptionId
    $base = "/subscriptions/$SubscriptionId/providers/Microsoft.Compute/locations/swedencentral/publishers/MicrosoftWindowsServer"
    $catalog = "$base/artifacttypes/vmimage/offers/WindowsServer/skus/2025-datacenter-g2/versions"
    $pattern = '\A[0-9]+\.[0-9]+\.[0-9]+\z'
    if (!$ImageVersion) {
        $available = @(Invoke-AdminArm GET $catalog '2025-04-01' | Where-Object {
            $_.location -ieq 'swedencentral' -and $_.name -cmatch $pattern -and $_.id -ieq "$catalog/$($_.name)"
        } | Sort-Object { [version]$_.name } -Descending)
        if (!$available.Count) { throw 'No Windows Server 2025 Datacenter Gen2 image in Sweden Central.' }
        $ImageVersion = $available[0].name
    }
    if ($ImageVersion -cnotmatch $pattern) { throw 'Require a fixed image version.' }
    $image = Invoke-AdminArm GET "$catalog/$ImageVersion" '2025-04-01'
    $p = $image.properties
    if ($image.id -ine "$catalog/$ImageVersion" -or $image.name -cne $ImageVersion -or
        $image.location -ine 'swedencentral' -or $p.osDiskImage.operatingSystem -ine 'Windows' -or
        $p.hyperVGeneration -ine 'V2' -or $p['plan'] -or
        ($p['imageDeprecationStatus'] -and $p.imageDeprecationStatus.imageState -eq 'Deprecated')) {
        throw 'Unavailable or incompatible Run 10 image.'
    }
    return $ImageVersion
}
