#requires -Version 7.4
<#
.SYNOPSIS
  Grant from a separate admin console, then revoke after the selected interval.
  The console must stay up. This timer does not confer an Azure-side TTL.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Directory,
    [Parameter(Mandatory)][string]$ConfirmLab,
    [Parameter(Mandatory)][ValidateRange(1,480)][int]$Minutes,
    [switch]$AcknowledgeGuestControl,
    [switch]$AcknowledgeInfrastructureControl
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$manage = Join-Path $PSScriptRoot 'Invoke-AgentAccess.ps1'
$argsBase = @{Directory=$Directory;ConfirmLab=$ConfirmLab}
$active=$false
try {
    $result = & $manage @argsBase -Action Grant -AcknowledgeGuestControl:$AcknowledgeGuestControl `
        -AcknowledgeInfrastructureControl:$AcknowledgeInfrastructureControl
    if ($result.phase -ne 'Active') { throw 'No confirmed activation.' }
    $active=$true
    Write-Host "Active for $Minutes minutes on the admin timer. Keep this terminal running."
    Start-Sleep -Seconds ($Minutes*60)
} finally {
    # Never rely exclusively on a local timer. A separate operator can also revoke.
    if ($active) {
        & $manage @argsBase -Action Revoke
        & $manage @argsBase -Action Audit
    }
}
