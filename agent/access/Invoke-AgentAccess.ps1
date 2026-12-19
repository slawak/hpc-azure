#requires -Version 7.4
<#
.SYNOPSIS
  Manage one isolated HPC lease from an administrator-only checkout and CLI session.
  A lease is a local responsibility record. Azure RBAC does not expire with it.
#>
[CmdletBinding(SupportsShouldProcess,ConfirmImpact='Medium')]
param(
    [Parameter(Mandatory)][string]$Directory,
    [Parameter(Mandatory)][ValidateSet('Prepare','Grant','Audit','Revoke','DestroyLab','Cleanup','VerifyCleanup')][string]$Action,
    [string]$ConfirmLab,
    [switch]$AcknowledgeAutoDelete,
    [switch]$AcknowledgeGuestControl,
    [switch]$AcknowledgeInfrastructureControl
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/Access.Model.ps1"
. "$PSScriptRoot/Access.Arm.ps1"
. "$PSScriptRoot/Access.Lifecycle.ps1"

. "$PSScriptRoot/Operator.Common.ps1"
$dir = Get-OperatorPath -Path $Directory -OutsideGit
Assert-OperatorPrivate $dir
foreach ($file in 'control.json','access.lock') {
    $candidate = Join-Path $dir $file
    if (Test-Path -LiteralPath $candidate) { $null = Get-OperatorPath $candidate }
}
$script:AdminBearer = $null
$lock = [IO.File]::Open((Join-Path $dir 'access.lock'),'OpenOrCreate','ReadWrite','None')
try {
    $record = Get-Content -Raw -LiteralPath (Join-Path $dir 'control.json') | ConvertFrom-Json -AsHashtable
    Assert-AccessPlan $record -ForRevocation:($Action -in 'Revoke','DestroyLab','Cleanup','VerifyCleanup')
    if (Test-IsVS50 $record) {
        foreach ($part in 'Model','Budget','Preflight','Watchdog') { . "$PSScriptRoot/VS50.$part.ps1" }
        if ($Action -eq 'Prepare' -and !$AcknowledgeAutoDelete) {
            throw 'VS50 Prepare requires -AcknowledgeAutoDelete for permanent automatic lab deletion.'
        }
    }
    $paths = Get-AccessPaths $record
    if ($Action -notin 'Audit','VerifyCleanup' -and $ConfirmLab -cne $record.labId) { throw 'Confirm the exact lab ID from your reviewed plan.' }
    if ($Action -eq 'Grant' -and (!$AcknowledgeGuestControl -or
        ($record.profile -eq 'Infra' -and !$AcknowledgeInfrastructureControl))) {
        throw 'Grant requires explicit acknowledgement of guest control and, for Infra, infrastructure control.'
    }
    if ($Action -eq 'DestroyLab' -and ($record.phase -ne 'Revoked' -or $record.profile -ne 'Infra')) {
        throw 'DestroyLab is restricted to a revoked Infra deployment.'
    }
    $target = "$($record.profile) $($paths.Lab) | $($record.subject)"
    if ($Action -notin 'Audit','VerifyCleanup' -and !$PSCmdlet.ShouldProcess($target,$Action)) { return }
    Connect-BootstrapAccount $record
    switch ($Action) {
        'Prepare' { Initialize-AccessResources $record $paths $dir }
        'Grant' {
            try { Enable-AgentGrant $record $paths $dir }
            catch {
                $failure = $_
                if ($record.phase -eq 'Granting') {
                    Write-Warning 'Grant interrupted. Revoking federation, assignments and the disposable identity.'
                    Disable-AgentGrant $record $paths $dir
                }
                throw $failure
            }
        }
        'Audit' {
            if ($record.phase -in 'Prepared','Active') {
                Assert-AgentState $record $paths -Enabled:($record.phase -eq 'Active')
                if ($record.phase -eq 'Active' -and [datetime]::UtcNow -ge [datetime]$record.reviewUtc) {
                    Write-Warning 'Review overdue. This time is not an Azure expiry. Revoke the grant.'
                }
            } elseif ($record.phase -in 'Revoked','Cleaned') {
                if (Invoke-AdminArm GET $paths.Identity '2023-01-31' -Optional) { throw 'Identity still exists.' }
                if ($record.principalId) { Assert-ExistingAssignments $record $paths }
            } else { throw 'Incomplete setup. Inspect control.json, then repeat Prepare or run Revoke.' }
        }
        'Revoke' { Disable-AgentGrant $record $paths $dir }
        'DestroyLab' {
            if (Invoke-AdminArm GET $paths.Lab '2022-09-01' -Optional) {
                Assert-MarkedGroup $record $paths $paths.Lab
                if (!$PSCmdlet.ShouldContinue("Permanently delete every resource, the domain, SQL, disks and CA in $($paths.Lab)?",'Destroy lab')) { return }
                Remove-AdminObject $paths.Lab '2022-09-01'
            }
        }
        'VerifyCleanup' {
            if (!(Test-IsVS50 $record)) { throw 'VerifyCleanup requires VisualStudio50.' }
            Test-VS50Cleanup $record $paths
            return
        }
        'Cleanup' { Remove-AgentControl $record $paths $dir }
    }
    $deadline = if ($record['expiresUnix']) { [datetimeoffset]::FromUnixTimeSeconds($record.expiresUnix).UtcDateTime }
    [pscustomobject]@{
        edition=$record['edition']; expiresUtc=$deadline; budgetState=$record['budgetState']
        labId=$record.labId; profile=$record.profile; phase=$record.phase; action=$Action
        principalId=$record.principalId; resourceGroup=$paths.Lab; reviewUtc=$record.reviewUtc
    }
} finally {
    if ($script:AdminBearer) { $script:AdminBearer.Dispose() }
    $lock.Dispose()
}
