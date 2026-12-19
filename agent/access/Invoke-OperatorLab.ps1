#requires -Version 7.4
# Run only on an isolated runner. Never grant this process an administrator session.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Manifest,
    [Parameter(Mandatory)][string]$Repository,
    [Parameter(Mandatory)][string]$Handoff,
    [Parameter(Mandatory)][ValidateSet('Test','Rotate','Rollback','Retire')][string]$Action
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Operator.Common.ps1"
$ctx = Get-OperatorBinding $Manifest $Repository $Handoff
$m = $ctx.manifest
$account = ((az account show --only-show-errors --output json) -join [Environment]::NewLine) | ConvertFrom-Json
if ($LASTEXITCODE -or $account.id -ne $m.subscriptionId -or $account.tenantId -ne $m.tenantId -or
    $account.environmentName -ne 'AzureCloud' -or $account.user.type -ne 'servicePrincipal' -or
    $account.user.name -ne $m.clientId) { throw 'Expected the manifest Azure workload identity.' }
if (Get-ChildItem -LiteralPath (Join-Path $ctx.repo 'infra') -Force | Where-Object {
    $_.Name -eq '.terraform' -or $_.Name -like '*.tfstate*' -or $_.Name -like '*.tfplan'
}) { throw 'Use an isolated controller without a Terraform state or provider installation.' }
if (Get-Alias terraform -ErrorAction SilentlyContinue) { throw 'Remove conflicting Terraform alias.' }
Assert-OperatorPrivate $ctx.handoff
$lockPath = Join-Path $ctx.handoff 'operator.lock'
if (Test-Path -LiteralPath $lockPath) { $null = Get-OperatorPath $lockPath }
$sessionLock = [IO.File]::Open($lockPath,'OpenOrCreate','ReadWrite','None')
try {
    $file = Join-Path $ctx.handoff 'operator.json'
    $data = Read-OperatorJson $file
    if ($data.binding -cne $ctx.binding) { throw 'Handoff identity mismatch.' }
    $snapshot = Select-OperatorOutput $ctx $data.snapshot
    $checkpoint = Join-Path $ctx.handoff 'checkpoint'
    $fresh = Test-Path -LiteralPath $checkpoint
    $base = Join-Path $ctx.repo '.lab'
    if ($fresh -and (Test-Path -LiteralPath $base)) { throw 'Use a fresh extracted repository for first transfer.' }
    if (!$fresh) { Assert-OperatorPrivate $base }
    $path = if ($fresh) { $checkpoint } else { $ctx.work }
    Assert-OperatorPrivate $path
    $marker = Get-OperatorPath (Join-Path $path 'operator.sha256')
    if ([IO.File]::ReadAllText($marker) -cne (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash) {
        throw 'Controller journal belongs to another handoff.'
    }
    $null = Test-OperatorCheckpoint $ctx $snapshot $path $Action
    if ($fresh) {
        New-OperatorDirectory $base
        # A same-volume directory rename consumes the only exported checkpoint.
        [IO.Directory]::Move($checkpoint,$ctx.work)
    }
    $shim = @{response=($snapshot | ConvertTo-Json -Depth 10 -Compress); callCount=0; path="-chdir=$($ctx.repo)/infra"}
    function terraform {
        if ($shim.callCount -or $args.Count -ne 3 -or $args[0] -cne $shim.path -or
            $args[1] -cne 'output' -or $args[2] -cne '-json') { throw 'Unexpected Terraform command.' }
        $shim.callCount++
        Set-Variable -Name LASTEXITCODE -Value 0 -Scope 1
        return $shim.response
    }
    & (Join-Path $ctx.repo 'Invoke-Lab.ps1') -Action $Action -LabId $m.labId
    if ($shim.callCount -ne 1) { throw 'Incompatible controller interface.' }
} finally {
    $data = $snapshot = $shim = $null
    $sessionLock.Dispose()
}
