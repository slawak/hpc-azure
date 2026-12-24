#requires -Version 7.4
# Trusted WSL operator checkout only. Stop the agent before changing its handoff.
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][ValidateSet('Prepare','Audit','Renew','Revoke','Cleanup')][string]$Action,
    [Parameter(Mandatory)][string]$SubscriptionId,
    [Parameter(Mandatory)][string]$TenantId,
    [Parameter(Mandatory)][Alias('LabKey')][string]$LeaseId,
    [switch]$ManualCleanup,
    [switch]$Run10,
    [ValidateRange(60,600)][int]$LifetimeMinutes=480,
    [string]$ConfirmLab
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
. "$PSScriptRoot/../../infra/Lease.ps1"
. "$PSScriptRoot/../sandbox/Sandbox.ps1"
. "$PSScriptRoot/Agent.ps1"
. "$PSScriptRoot/Directory.ps1"
. "$PSScriptRoot/Guard.ps1"
. "$PSScriptRoot/Lifecycle.ps1"

if ($Run10 -and $ManualCleanup) { throw 'Run 10 requires an independent deletion timer.' }
if (!$IsLinux) { throw 'Use the trusted WSL operator terminal.' }
foreach ($id in $SubscriptionId,$TenantId,$LeaseId) { Assert-AccessGuid $id }
$paths = Get-McmSandboxPaths
$labId = "hpcmcm08-$($LeaseId.Substring(0,8))"
if (($Action -ne 'Prepare' -or $ConfirmLab) -and $ConfirmLab -cne $labId) { throw "Supply -ConfirmLab $labId." }
$null = Get-OperatorPath $paths.Operator -OutsideGit
Assert-OperatorPrivate $paths.Operator
if ($env:AZURE_CONFIG_DIR) {
    $cache = Get-OperatorPath $env:AZURE_CONFIG_DIR -OutsideGit
    if ($cache -ceq $paths.Root -or $cache.StartsWith("$($paths.Root)/",[StringComparison]::Ordinal)) {
        throw 'Keep the operator CLI cache outside the entire agent sandbox.'
    }
}
if ($Action -eq 'Renew' -and !$ManualCleanup) { throw 'Only manual labs support Renew.' }
if ($PSBoundParameters.ContainsKey('LifetimeMinutes') -and (!$ManualCleanup -or $Action -notin 'Prepare','Renew')) {
    throw 'LifetimeMinutes applies only to Prepare or Renew with ManualCleanup.'
}
$preview = $WhatIfPreference -and $ManualCleanup -and $Action -in 'Prepare','Renew'
if (!$preview -and !$PSCmdlet.ShouldProcess("rg-$labId in $SubscriptionId",$Action)) { return }
$script:McmGraphToken = $null
$lock = if (!$preview) { Enter-LocalHpcLock $paths.Operator }
try {
    Connect-BootstrapAccount @{subscriptionId=$SubscriptionId;tenantId=$TenantId}
    if (Test-Path -LiteralPath $paths.Control) {
        Assert-OperatorPrivate $paths.Control
        $record = Read-OperatorJson $paths.Control
    } elseif ($Action -eq 'Prepare') {
        $null = Get-OperatorPath $paths.Media -OutsideGit
        Assert-OperatorPrivate $paths.Media
        $hash = (Get-FileHash -LiteralPath $paths.Media).Hash
        if ($ManualCleanup) {
            $until = [datetimeoffset]::UtcNow.AddMinutes($LifetimeMinutes).ToUnixTimeSeconds()
            $record = New-McmAccessRecord $TenantId $SubscriptionId $LeaseId $until $null $hash -ManualCleanup
        } else {
            $group = Invoke-AdminArm GET "/subscriptions/$SubscriptionId/resourceGroups/rg-$labId" '2022-09-01'
            if ($group.tags.hpcLease -cne $LeaseId) { throw 'Lease differs from the lab marker.' }
            $tags = if ($Run10) { $group.tags }
            $record = New-McmAccessRecord $TenantId $SubscriptionId $LeaseId $group.tags.hpcExpiry $group.tags.hpcGrant $hash -Run10Tags $tags
        }
    } else { throw 'Missing operator journal. Check the original WSL operator account.' }
    Assert-McmAccessRecord $record $TenantId $SubscriptionId $LeaseId
    if ([bool]$record['run10'] -ne [bool]$Run10) { throw 'Run profile differs from the operator journal.' }
    if ([bool]$record['manualCleanup'] -ne [bool]$ManualCleanup) { throw 'Cleanup mode differs from the operator journal.' }
    if ($ManualCleanup) {
        $context = Get-McmManualContext $record
        if ($Action -eq 'Prepare' -and ($record.accessEpoch -le [datetimeoffset]::UtcNow.ToUnixTimeSeconds()+900 -or
            $record.accessEpoch -gt [datetimeoffset]::UtcNow.ToUnixTimeSeconds()+36000)) {
            throw 'Invalid or insufficient remaining access time.'
        }
    } else {
        $context = Get-McmLease $SubscriptionId $TenantId $LeaseId $record.expiresUnix $record.timerGrant -Cleanup:($Action -ne 'Prepare') -Run10:$Run10
        if ($Run10) {
            $context.Paths.Marker.hpcHourlyUsd = ([decimal]$record.estimatedHourlyUsd).ToString('G29',[cultureinfo]::InvariantCulture)
            $context.Paths.Marker.hpcRemainingUsd = ([decimal]$record.remainingUsd).ToString('G29',[cultureinfo]::InvariantCulture)
        }
    }
    switch ($Action) {
        { $_ -in 'Prepare','Audit' } {
            . "$PSScriptRoot/../Media.ps1"
            if ($preview) {
                Assert-McmSource -Source $paths.Source
                Assert-McmMedia -Paths $paths -ExpiresUtc $record.accessEpoch
                Get-McmCapacity $SubscriptionId
                Initialize-McmManualGroup $record $context $paths -Preview
                $null = $PSCmdlet.ShouldProcess("rg-$labId in $SubscriptionId",'Prepare access with manual deletion')
                return
            }
            Start-McmAccess $record $context $paths -Audit:($Action -eq 'Audit')
        }
        'Renew' {
            . "$PSScriptRoot/../Media.ps1"
            . "$PSScriptRoot/Renew.ps1"
            $workLock = Enter-LocalHpcLock $paths.Work
            try {
                $record = Invoke-McmRenewal $record $paths $LifetimeMinutes -Preview:$preview
                if ($preview) {
                    $deadline = [datetimeoffset]::FromUnixTimeSeconds($record.accessEpoch).ToString('u')
                    $null = $PSCmdlet.ShouldProcess("rg-$labId","Renew manual lab access until $deadline")
                    return
                }
            } finally { $workLock.Dispose() }
        }
        'Revoke' { Stop-McmAccess $record $paths }
        'Cleanup' { Remove-McmAccess $record $context $paths }
    }
    [pscustomobject]@{
        LabId=$labId; Phase=$record.phase; Group=$record.resourceGroupName; RunId=$record.runId
        AccessExpiresUtc=[datetimeoffset]::FromUnixTimeSeconds($record.accessEpoch)
        ManualCleanup=[bool]$ManualCleanup
        DeleteAfterUtc=if (!$ManualCleanup) { [datetimeoffset]::FromUnixTimeSeconds($record.expiresUnix) }
    }
} finally {
    if ($lock) { $lock.Dispose() }
    if ($script:McmGraphToken) { $script:McmGraphToken.Dispose() }
}
