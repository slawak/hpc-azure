#requires -Version 7.4
# Start only via the published PowerShell entry point in the dedicated WSL sandbox.
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Probe','TestProviders','Check','Plan','Apply','Verify','Domain','Site','Preflight',
        'Run10','Install','Rotate','Workloads','Export','Run','Full','RevokeSqlInit','Destroy')]
    [string]$Action,
    [string]$ConfirmLab
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$true
. "$PSScriptRoot/sandbox/Sandbox.ps1"
$paths=Get-McmSandboxPaths
Assert-McmSandbox $paths
if ($Action -eq 'Probe') { Test-McmSandboxProbe $paths; return }
. "$PSScriptRoot/access/Agent.ps1"
. "$PSScriptRoot/terraform/Terraform.ps1"
. "$PSScriptRoot/Workflow.ps1"
$lock=Enter-LocalHpcLock $paths.Work
try {
    if ($Action -eq 'TestProviders') { Invoke-McmTerraform -Action TestProviders -Paths $paths; return }
    $manifest=Read-OperatorJson $paths.Manifest
    if ($Action -notin 'Check','Plan','Verify' -and $ConfirmLab -cne $manifest.labId) {
        throw 'Pass -ConfirmLab with the exact ID of the operator-approved lab.'
    }
    if ($manifest['manualCleanup'] -and $Action -in 'Full','Destroy') {
        throw 'Manual cleanup is enabled. Only the operator may tear down this lab.'
    }
    Connect-McmAgent $manifest $paths
    if ($Action -eq 'Check') {
        Write-Host "Verified $($manifest.labId) and both access denials outside the lab."
        return
    }
    $tf=@{Paths=$paths;Manifest=$manifest}
    if ($Action -eq 'Run10') {
        . "$PSScriptRoot/../../run10/Controller.ps1"
        Invoke-Run10Lab @tf
        return
    }
    if ($manifest['run10'] -and $Action -ceq 'RevokeSqlInit') {
        Restore-Run10Sql $paths $manifest
        return
    }
    if ($manifest['run10'] -and $Action -notin 'Plan','Verify','Destroy') {
        throw 'Run 10 only supports Run10 and read-only checks or cleanup.'
    }
    if ($Action -in 'Plan','Apply','Verify','Destroy') {
        if ($Action -eq 'Destroy' -and (Test-Path -LiteralPath "$($paths.Work)/workflow.json")) {
            if ($manifest['run10']) {
                try { Restore-Run10Sql $paths $manifest }
                catch { Write-Warning 'SQL revocation unconfirmed. Proceeding with restricted lab destruction.' }
            } elseif ((Read-OperatorJson "$($paths.Work)/workflow.json").SqlOpen) { throw 'Use RevokeSqlInit before controlled teardown. The independent timer stays active.' }
        }
        Invoke-McmTerraform @tf -Action $Action
        return
    }
    if ($Action -eq 'Full') {
        # Only a new empty lab. Resume a deployed lab with Run instead.
        Invoke-McmTerraform @tf -Action Plan
        Invoke-McmTerraform @tf -Action Apply
    } elseif ($Action -ne 'RevokeSqlInit') {
        Invoke-McmTerraform @tf -Action Verify
    }
    $ctx=New-McmRunContext $paths $manifest
    if ($Action -eq 'RevokeSqlInit') { Revoke-McmSql $ctx; return }
    if ($Action -eq 'Export' -and $ctx.State.Index -ne $ctx.Package.Plan.Steps.Count) {
        throw 'Export requires a completed plan.'
    }
    $rotationEnd=if ($ctx.Media.ExerciseRollback) {51} else {31}
    if ($Action -eq 'Workloads' -and $ctx.State.Index -lt $rotationEnd) { throw 'Finish the rotation first.' }
    Invoke-McmDeployment $ctx $Action
    if ($Action -eq 'Full') {
        if ('Export' -notin $ctx.State.Done) { throw 'No verified results.' }
        Assert-McmAgentBoundary $manifest
        Invoke-McmTerraform @tf -Action Destroy
    }
} finally { $lock.Dispose() }
