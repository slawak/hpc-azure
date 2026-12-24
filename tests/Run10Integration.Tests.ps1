#requires -Version 7.4
# Exercise the real approval and import boundary, without executing any site adapter.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../mcm/tests/Fixtures.ps1"
. "$PSScriptRoot/../mcm/agent/sandbox/Sandbox.ps1"
. "$PSScriptRoot/../mcm/agent/Workflow.ps1"
. "$PSScriptRoot/../run10/Controller.ps1"
foreach ($case in 'CM01/Run10Shares','CL01/Run10PrepareClient','HN01/Run10PrepareClient') {
    $hostName,$op=$case.Split('/')
    $expected=if ($hostName -eq 'CM01') { 'HPCLAB\McmAdmin' } else { 'SYSTEM' }
    if ((Get-McmRemoteIdentity $hostName $op) -cne $expected) { throw 'Wrong installer token.' }
    $null=[scriptblock]::Create((New-McmGuestSource @{Action=$op;Node=$hostName;Payload=@{}}))
    foreach ($foreign in 'CN01','SQL01','OPS01','CA01') {
        Assert-Blocked { Get-McmRemoteIdentity $foreign $op } 'target|authorized'
    }
}
if (!$IsLinux) { 'SKIP WSL registration file mode test on other systems.'; return }
# Only the kernel read-only bind mount is simulated. Owner-only modes are real.
function Assert-McmReadOnlyFile($Path) { $null=Get-OperatorPath $Path }
$dir=[IO.Directory]::CreateTempSubdirectory().FullName
try {
    $path="$dir/Run10.psm1"
    $paths=@{Handoff=$dir}
    $m=@{runId='a'*32;labId='hpcmcm08-12345678'}
    Write-LocalHpcFile $path @'
function Test-Run10Dependencies { param($Manifest,$Paths) @{ready=$true;id=$Manifest.runId;path=$Paths.Handoff} }
function Initialize-Run10Dependencies { throw 'should not execute' }
function Invoke-Run10Trial { throw 'should not execute' }
'@
    $auth=$m.Clone()
    $auth.moduleSha256=(Get-FileHash -LiteralPath $path).Hash
    $auth.isolatedFailureTests=$true
    $auth.destroyOnExit=$true
    $auth.retireSelfSignedA=$false
    Write-LocalHpcFile "$dir/run10.json" ($auth|ConvertTo-Json)
    Assert-Blocked { Get-Run10Integration $paths $m } 'approval'
    $auth.retireSelfSignedA=$true
    Write-LocalHpcFile "$dir/run10.json" ($auth|ConvertTo-Json)
    $api=Get-Run10Integration $paths $m
    $answer=& $api['Test-Run10Dependencies'] -Manifest $m -Paths $paths
    Assert-McmOk $answer
    if ($answer.id -cne $m.runId -or $answer.path -cne $dir) { throw 'Invalid preflight.' }
    [IO.File]::AppendAllText($path,' ')
    Assert-Blocked { Get-Run10Integration $paths $m } 'Unapproved'
} finally { [IO.Directory]::Delete($dir,$true) }
'PASS protected site registration, run scope, guest actions and module tamper checks.'
