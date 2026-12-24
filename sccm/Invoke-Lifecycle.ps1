#requires -Version 5.1
# Only signed revision 2 includes this lifecycle entry point.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{64}\z')][string]$Revision,
    [Parameter(Mandatory)][ValidateSet('Update','Remove','Removed','RemoveTools','VerifyRestore')][string]$Phase
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
try {
    if ($PSVersionTable.PSEdition -ne 'Desktop' -or ![Environment]::Is64BitProcess -or
        ![Security.Principal.WindowsIdentity]::GetCurrent().IsSystem) { throw 'Wrong execution context.' }
    $ts=New-Object -ComObject Microsoft.SMS.TSEnvironment
    $sequence=$ts.Value('_SMSTSPackageID')
    $deployment=$ts.Value('_SMSTSAdvertID')
    if ($ts.Value('_SMSTSInWinPE') -ine 'false' -or $sequence -cnotmatch '^H08[A-Z0-9]{5}\z' -or
        $deployment -cnotmatch '^H08[A-Z0-9]{5}\z') { throw 'Expected an assigned H08 task sequence.' }
    . "$PSScriptRoot\Common.ps1"
    $manifest=Confirm-HpcContent $PSScriptRoot $Revision
    . "$PSScriptRoot\Lifecycle.ps1"
    $run=[IO.File]::ReadAllText('C:\Program Files\Hpc08Agent\run.txt')
    Assert-HpcLifecycleTarget $manifest $run $env:COMPUTERNAME $Phase
    Assert-HpcClientReady -AfterRestart:($Phase -ceq 'Removed')
    if ((Get-CimInstance Win32_ComputerSystem).Domain -ine 'hpc.test' -or !(Test-ComputerSecureChannel)) {
        throw 'Wrong disposable lab domain.'
    }
    $state=Join-Path $env:ProgramData 'HPC-Lifecycle'
    Initialize-HpcPrivateDirectory $state
    $lock=[IO.File]::Open("$state\maintenance.lock",'OpenOrCreate','Write','None')
    try {
        $record=[ordered]@{
            RunId=$run;Node=$env:COMPUTERNAME;Revision=$Revision;Kind=$manifest.Kind
            Sequence=$sequence;Deployment=$deployment
            Boot=(Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().Ticks
        }
        Write-HpcOnce "$state\$($manifest.Kind)-$Phase.claim" $record
        if ($manifest.Kind -in 'Operations','Management') {
            Invoke-HpcToolLifecycle $PSScriptRoot $manifest $record $Phase
        } else {
            Invoke-HpcRoleLifecycle $PSScriptRoot $manifest $record $Phase $state
        }
        Write-HpcOnce "$state\$($manifest.Kind)-$Phase.json" $record
    } finally { $lock.Dispose() }
    exit 0
} catch {
    Write-Output ("Package phase={0} file={1} line={2}" -f $Phase,
        [IO.Path]::GetFileName($_.InvocationInfo.ScriptName),$_.InvocationInfo.ScriptLineNumber)
    exit 1
}
