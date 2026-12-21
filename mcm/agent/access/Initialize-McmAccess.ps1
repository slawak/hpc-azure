#requires -Version 7.4
# Trusted WSL operator checkout only. Stop the agent before changing its handoff.
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][ValidateSet('Prepare','Audit','Revoke','Cleanup')][string]$Action,
    [Parameter(Mandatory)][string]$SubscriptionId,
    [Parameter(Mandatory)][string]$TenantId,
    [Parameter(Mandatory)][string]$LeaseId,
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
if (!$PSCmdlet.ShouldProcess("rg-$labId in $SubscriptionId",$Action)) { return }
$script:McmGraphToken = $null
$lock = Enter-LocalHpcLock $paths.Operator
try {
    Connect-BootstrapAccount @{subscriptionId=$SubscriptionId;tenantId=$TenantId}
    if (Test-Path -LiteralPath $paths.Control) {
        Assert-OperatorPrivate $paths.Control
        $record = Read-OperatorJson $paths.Control
    } elseif ($Action -eq 'Prepare') {
        $group = Invoke-AdminArm GET "/subscriptions/$SubscriptionId/resourceGroups/rg-$labId" '2022-09-01'
        if ($group.tags.hpcLease -cne $LeaseId) { throw 'Lease differs from the lab marker.' }
        $null = Get-OperatorPath $paths.Media -OutsideGit
        Assert-OperatorPrivate $paths.Media
        $hash = (Get-FileHash -LiteralPath $paths.Media).Hash
        $record = New-McmAccessRecord $TenantId $SubscriptionId $LeaseId $group.tags.hpcExpiry $group.tags.hpcGrant $hash
    } else { throw 'Missing operator journal. Check the original WSL operator account.' }
    Assert-McmAccessRecord $record $TenantId $SubscriptionId $LeaseId
    $context = Get-McmLease $SubscriptionId $TenantId $LeaseId $record.expiresUnix $record.timerGrant -Cleanup:($Action -ne 'Prepare')
    switch ($Action) {
        { $_ -in 'Prepare','Audit' } {
            . "$PSScriptRoot/../Media.ps1"
            Start-McmAccess $record $context $paths -Audit:($Action -eq 'Audit')
        }
        'Revoke' { Stop-McmAccess $record $paths }
        'Cleanup' { Remove-McmAccess $record $context $paths }
    }
    [pscustomobject]@{
        LabId=$labId; Phase=$record.phase; Group=$record.resourceGroupName; RunId=$record.runId
        AccessExpiresUtc=[datetimeoffset]::FromUnixTimeSeconds($record.accessEpoch)
        DeleteAfterUtc=[datetimeoffset]::FromUnixTimeSeconds($record.expiresUnix)
    }
} finally {
    $lock.Dispose()
    if ($script:McmGraphToken) { $script:McmGraphToken.Dispose() }
}
