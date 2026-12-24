#requires -Version 5.1
# Native full-OS ConfigMgr sequence. The TS, not this script, owns the reboot.
# https://learn.microsoft.com/intune/configmgr/osd/understand/task-sequence-variables
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('\A[a-f0-9]{64}\z')][string]$Revision,
    [Parameter(Mandatory)][ValidatePattern('\A[a-f0-9]{32}\z')][string]$OperationId,
    [Parameter(Mandatory)][ValidateSet('Execute','Verify')][string]$Phase
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
try {
    if (![Environment]::Is64BitProcess -or ![Security.Principal.WindowsIdentity]::GetCurrent().IsSystem -or
        $PSVersionTable.PSEdition -ne 'Desktop') { throw 'Expected x64 Windows PowerShell under SYSTEM.' }
    $ts = New-Object -ComObject Microsoft.SMS.TSEnvironment
    $seq = $ts.Value('_SMSTSPackageID')
    $deployment = $ts.Value('_SMSTSAdvertID')
    if ($seq -cnotmatch '^[A-Z0-9]{8}\z' -or $deployment -cnotmatch '^[A-Z0-9]{8}\z' -or
        $seq.Substring(0,3) -cne $deployment.Substring(0,3) -or $ts.Value('_SMSTSInWinPE') -eq 'true') {
        throw 'Expected assigned full-OS sequence.'
    }
    . "$PSScriptRoot\Common.ps1"
    $m = Confirm-HpcContent $PSScriptRoot $Revision
    if ($m.Kind -cne 'Setup') { throw 'Task sequences can only execute setup.' }
    $opsRevision = $m.Operations
    if ($opsRevision -cnotmatch '\A[a-f0-9]{64}\z') { throw 'Bad operations revision.' }
    $ops = Join-Path $env:ProgramFiles "HPC-Operations\$opsRevision"
    $installed = Confirm-HpcContent $ops $opsRevision
    if ($installed.Kind -cne 'Operations' -or $installed.Id -cne $m.Id -or
        (Get-HpcDigest "$ops\Cluster.json") -ne (Get-HpcDigest "$PSScriptRoot\Cluster.json")) { throw 'Mixed release.' }
    foreach ($module in 'Envelope','Certificate','Health','Runtime') { . "$ops\Operations\$module.ps1" }
    $cluster = Read-HpcJson "$ops\Cluster.json"
    Assert-HpcProfile $cluster
    Assert-HpcClientReady -AfterRestart:($Phase -eq 'Verify')
    Assert-HpcServerContext $cluster
    $root = Join-Path $env:ProgramData 'HPC-Operations'
    Initialize-HpcPrivateDirectory $root
    $order = Read-HpcOrder $cluster $OperationId
    Assert-HpcOrder $cluster $order $OperationId $Revision $m.Kind $Phase
    $lock = Open-HpcOperationLock $root ([datetimeoffset]::FromUnixTimeSeconds($order.Expires).UtcDateTime)
    try {
        $order = Read-HpcOrder $cluster $OperationId
        Assert-HpcOrder $cluster $order $OperationId $Revision $m.Kind $Phase
        Invoke-HpcOperation $cluster $order $root $PSScriptRoot $ops $seq $deployment $Phase
    } finally { $lock.Dispose() }
    exit 0
} catch {
    # Only emit fixed reasons. Other exceptions may contain credentials.
    $reason = 'StepFailed'
    if ($_.Exception.Message -cin 'CcmExecTimeout','CcmExecUnavailable','DomainChannelTimeout') {
        $reason = $_.Exception.Message
    }
    Write-Output ("HPC step failed in {0}, line {1}, phase={2}, reason={3}." -f
        [IO.Path]::GetFileName($_.InvocationInfo.ScriptName),$_.InvocationInfo.ScriptLineNumber,$Phase,$reason)
    exit 1
}
