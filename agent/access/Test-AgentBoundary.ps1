#requires -Version 7.4
# Non-destructive smoke test. Run inside the selected GitHub or local lab session.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Manifest)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/Access.Model.ps1"
$target = Get-Content -Raw -LiteralPath $Manifest | ConvertFrom-Json -AsHashtable
$local = $target['authentication'] -ceq 'LocalCertificate'
$probeGroup = if ($local) { $target['boundaryResourceGroup'] } else { $target['controlResourceGroup'] }
$probeLabel = if ($local) { 'probe group' } else { 'control group' }
$probePattern = if ($local) { '\A[a-z0-9][a-z0-9-]{0,89}\z' } else { '\Arg-hpcctl-[0-9a-f]{8}\z' }
if ($target.subscriptionId -ne $env:ARM_SUBSCRIPTION_ID -or $target.tenantId -ne $env:ARM_TENANT_ID -or
    $target.clientId -ne $env:ARM_CLIENT_ID -or $target.profile -cnotin 'Operate','Infra' -or
    $target.labId -cnotmatch '\A[a-z][a-z0-9]{1,14}-[a-f0-9]{8}\z' -or
    $target.resourceGroup -cne (Get-AccessResourceGroupName $target) -or
    $probeGroup -cnotmatch $probePattern -or $probeGroup -eq $target.resourceGroup -or
    ($local -and ($target.profile -cne 'Infra' -or $target['edition']))) { throw 'Unexpected probe target.' }

function Read-BoundaryObject([string]$Id,[string]$Version,[switch]$ExpectForbidden,[switch]$InstanceView) {
    $request = @{
        Uri="https://management.azure.com$($Id)?api-version=$Version"; Authentication='Bearer'; Token=$bearer
        Method='GET'; MaximumRedirection=0; SkipHttpErrorCheck=$true; TimeoutSec=60; Verbose=$false; Debug=$false
    }
    try { $response = Invoke-WebRequest @request }
    catch { throw 'Azure boundary probe interrupted.' }
    $content = $response.Content
    if ($content -is [byte[]]) { $content = [Text.Encoding]::UTF8.GetString($content) }
    $body = $content | ConvertFrom-Json -AsHashtable
    if ($ExpectForbidden) {
        if ($response.StatusCode -ne 403 -or $body.error.code -ne 'AuthorizationFailed') {
            throw "Expected an explicit authorization denial on the $probeLabel."
        }
    } elseif ($InstanceView) {
        if ($response.StatusCode -ne 200 -or !$body['statuses']) {
            throw 'Cannot read VM instanceView. Verify the Operate role before restarting a VM.'
        }
    } elseif ($response.StatusCode -ne 200 -or $body.id -ne $Id) {
        throw 'Expected permitted read on the target.'
    }
    return $body
}

$raw = az account get-access-token --resource https://management.azure.com/ --subscription $target.subscriptionId --query accessToken -o tsv --only-show-errors
if ($LASTEXITCODE -or !$raw) { throw 'ARM token unavailable.' }
$bearer = ConvertTo-SecureString $raw -AsPlainText -Force
$raw = $null
try {
    $base = "/subscriptions/$(([guid]$target.subscriptionId).ToString())/resourceGroups"
    $lab = "$base/$($target.resourceGroup)"
    $null = Read-BoundaryObject "$base/$probeGroup" '2022-09-01' -ExpectForbidden
    if ($target['edition'] -eq 'VisualStudio50') {
        # Only probe resources created for this lab, never enumerate other groups.
        $control = "$base/$($target.controlResourceGroup)/providers"
        $suffix = $target.controlResourceGroup.Substring('rg-hpcctl-'.Length)
        $null = Read-BoundaryObject "$control/Microsoft.Logic/workflows/hpc-expire-$suffix" '2019-05-01' -ExpectForbidden
        $null = Read-BoundaryObject "$control/Microsoft.ManagedIdentity/userAssignedIdentities/id-agent-$($target.labId)" '2023-01-31' -ExpectForbidden
    }
    if ($target.profile -eq 'Operate') {
        foreach ($node in 'DC01','HN01','CN01','CN02') {
            $id = "$lab/providers/Microsoft.Compute/virtualMachines/$($target.labId)-$($node.ToLowerInvariant())"
            $null = Read-BoundaryObject "$id/instanceView" '2025-04-01' -InstanceView
            $vm = Read-BoundaryObject $id '2025-04-01'
            if ($vm.properties.vmId -ne $target.vmIds[$node] -or $vm.properties.osProfile.computerName -ne $node -or
                ($node -eq 'HN01' -and $vm.identity.principalId -ne $target.headId)) {
                throw "VM or head identity changed: $node"
            }
        }
    } else {
        $group = Read-BoundaryObject $lab '2022-09-01'
        if ($group.location -ne $target.location) { throw 'Group location mismatch.' }
        if ($local -and (
            $target['localLease'] -cnotmatch '\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z' -or
            $group['tags']?['hpcLab'] -cne $target.labId -or
            $group['tags']?['hpcLease'] -cne $target.localLease)) { throw 'Local lab group marker mismatch.' }
        if ($target['edition'] -eq 'VisualStudio50') {
            $deadline = [datetimeoffset]$target.expiresUtc
            if ($deadline -le [datetimeoffset]::UtcNow -or
                $group.tags.hpcExpiry -ne [string]$deadline.ToUnixTimeSeconds() -or
                $group.tags.hpcLab -cne $target.labId -or $group.tags.hpcLease -cnotlike "$suffix-*") {
                throw 'VS50 group marker or deadline mismatch.'
            }
        }
    }
    Write-Host "PASS $($target.profile) lab read and explicit $probeLabel denial."
} finally { $bearer.Dispose() }
