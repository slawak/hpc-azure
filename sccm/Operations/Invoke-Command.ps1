#requires -Version 5.1
# One local poll of a fixed, per-machine mailbox. No arbitrary command text,
# caller-supplied path, CM task sequence or remote administrator session.
[CmdletBinding()]
param([Parameter(Mandatory)][ValidatePattern('\A[a-f0-9]{64}\z')][string]$Revision)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
try {
    if (![Environment]::Is64BitProcess -or ![Security.Principal.WindowsIdentity]::GetCurrent().IsSystem -or
        $PSVersionTable.PSEdition -ne 'Desktop') { throw 'Expected x64 Windows PowerShell under SYSTEM.' }
    $base = Join-Path $env:ProgramFiles "HPC-Operations\$Revision"
    if ($PSScriptRoot -ine "$base\Operations") { throw 'Unexpected installation.' }
    . "$base\Common.ps1"
    $manifest = Confirm-HpcContent $base $Revision
    if ($manifest.Kind -cne 'Operations') { throw 'Wrong operation package.' }
    $cluster = Read-HpcJson "$base\Cluster.json"
    Assert-HpcProfile $cluster
    foreach ($module in 'Envelope','Certificate','Health','Runtime') { . "$base\Operations\$module.ps1" }
    $root = Join-Path $env:ProgramData 'HPC-Operations'
    Initialize-HpcPrivateDirectory $root
    if (!(Test-HpcPendingMailbox $cluster $root)) { exit 0 }
    $lock = Open-HpcOperationLock $root ([datetime]::UtcNow.AddSeconds(15))
    try { Invoke-HpcMailbox $cluster $Revision $root $base }
    finally { $lock.Dispose() }
    exit 0
} catch {
    Write-Output ("HPC command failed in {0}, line {1}." -f
        [IO.Path]::GetFileName($_.InvocationInfo.ScriptName),$_.InvocationInfo.ScriptLineNumber)
    exit 1
}
