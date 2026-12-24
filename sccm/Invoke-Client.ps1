#requires -Version 5.1
# Native full-OS MCM sequence. Keep interactive scheduler credentials out of SYSTEM.
# https://learn.microsoft.com/intune/configmgr/develop/osd/how-to-use-task-sequence-variables-in-a-running-task-sequence
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('\A[a-f0-9]{64}\z')][string]$Revision,
    [Parameter(Mandatory)][ValidateSet('Execute','Verify')][string]$Phase
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
try {
    if ($PSVersionTable.PSEdition -ne 'Desktop' -or ![Environment]::Is64BitProcess -or
        ![Security.Principal.WindowsIdentity]::GetCurrent().IsSystem) { throw 'WrongClientContext' }
    $ts = New-Object -ComObject Microsoft.SMS.TSEnvironment
    if ($ts.Value('_SMSTSInWinPE') -ne 'false') { throw 'WrongClientContext' }
    . "$PSScriptRoot\Common.ps1"
    $manifest = Confirm-HpcContent $PSScriptRoot $Revision
    if ($manifest.Kind -cne 'Client' -or $manifest.Operations -cne '') { throw 'WrongClientManifest' }
    . "$PSScriptRoot\Client\Profile.ps1"
    $files = @(Get-HpcClientPackageFiles)
    if ($manifest.PSObject.Properties['Maintenance']) { $files += @('Invoke-Lifecycle.ps1','Lifecycle.ps1') }
    if ($manifest.Files.Count -ne $files.Count -or @($files | Where-Object { $_ -cnotin $manifest.Files.Path }).Count) {
        throw 'WrongClientManifest'
    }
    . "$PSScriptRoot\Media.ps1"
    . "$PSScriptRoot\Client\Install.ps1"
    . "$PSScriptRoot\Client\Runtime.ps1"
    $root = Join-Path $env:ProgramData 'HPC-Client'
    Initialize-HpcPrivateDirectory $root
    $lock = [IO.File]::Open("$root\active.lock",'OpenOrCreate','Write','None')
    try {
        $params = @{
            Profile=Read-HpcJson "$PSScriptRoot\Client.json"; StateRoot=$root
            Revision=$Revision; MediaPath="$PSScriptRoot\v8364.zip"; Phase=$Phase
            SequenceId=$ts.Value('_SMSTSPackageID'); DeploymentId=$ts.Value('_SMSTSAdvertID')
        }
        if ($Phase -eq 'Execute') {
            $flag = Invoke-HpcClientPhase @params
            if ($flag -isnot [string] -or $flag -cnotin 'Yes','No') { throw 'ClientBootMismatch' }
            $ts.Value('HpcClientReboot') = $flag
            if ($ts.Value('HpcClientReboot') -cne $flag) { throw 'ClientBootMismatch' }
        } else {
            Invoke-HpcClientPhase @params -RebootFlag ($ts.Value('HpcClientReboot'))
        }
    } finally { $lock.Dispose() }
    exit 0
} catch {
    $reason = 'ClientStepFailed'
    if ($_.Exception.Message -cin 'CcmExecTimeout','CcmExecUnavailable','DomainChannelTimeout',
        'ClientBootMismatch','ClientAlreadyAccepted','ReviewClientState','WrongClientAssignment',
        'ClientListener','ClientFirewall','ClientSqlReachable','ClientSqlInconclusive','ClientAddressMismatch',
        'WrongClientManifest','WrongClientContext') { $reason = $_.Exception.Message }
    Write-Output ("Client phase={0} reason={1} file={2} line={3}" -f $Phase,$reason,
        [IO.Path]::GetFileName($_.InvocationInfo.ScriptName),$_.InvocationInfo.ScriptLineNumber)
    exit 1
}
