#requires -Version 7.4
# Trusted operator checkout, after Prepare, before starting the sole agent.
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$ModulePath,
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{64}\z')][string]$ModuleSha256,
    [Parameter(Mandatory)][string]$ConfirmLab,
    [switch]$RetireSelfSignedA,[switch]$IsolatedFailureTests,[switch]$DestroyOnExit
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../mcm/agent/sandbox/Sandbox.ps1"
. "$PSScriptRoot/../mcm/agent/access/Agent.ps1"
. "$PSScriptRoot/Controller.ps1"
if (!$IsLinux -or !$RetireSelfSignedA -or !$IsolatedFailureTests -or !$DestroyOnExit) {
    throw 'Require WSL and advance approval of retirement, isolated trials and teardown.'
}
$paths=Get-McmSandboxPaths
Assert-OperatorPrivate $paths.Handoff
$m=Read-OperatorJson $paths.Manifest
Assert-McmAgentManifest $m
Assert-Run10Budget $m 10A
if ($ConfirmLab -cne $m.labId) { throw 'Wrong target.' }
if ($ModulePath) { $file=Get-OperatorPath $ModulePath -OutsideGit }
else {
    $file=Get-OperatorPath "$PSScriptRoot/LabIntegration.ps1"
    $pins=Get-McmPinSet "$PSScriptRoot/../mcm/agent/sandbox/Mcm.files.json"
    if ($ModuleSha256 -ine $pins['run10/LabIntegration.ps1']) { throw 'Review the pinned lab integration.' }
}
$expected=$ModuleSha256.ToUpperInvariant()
if ((Get-FileHash -LiteralPath $file).Hash -cne $expected) { throw 'Unexpected site adapter.' }
$errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile($file,[ref]$null,[ref]$errors)
if ($errors) { throw 'Site adapter parse error.' }
$functions=$ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst]},$false)
foreach ($name in 'Test-Run10Dependencies','Initialize-Run10Dependencies','Invoke-Run10Trial') {
    if ($name -cnotin $functions.Name) { throw "Missing $name." }
}
$approval=@{runId=$m.runId;labId=$m.labId;moduleSha256=$expected
    retireSelfSignedA=$true;isolatedFailureTests=$true;destroyOnExit=$true}
$dest=Join-Path $paths.Handoff 'Run10.psm1'
$auth=Join-Path $paths.Handoff 'run10.json'
if ((Test-Path -LiteralPath $dest) -or (Test-Path -LiteralPath $auth)) { throw 'A prior handoff exists.' }
if ($PSCmdlet.ShouldProcess($m.labId,'Register reviewed Run 10 adapter')) {
    [IO.File]::Copy($file,$dest)
    [IO.File]::SetUnixFileMode($dest,[IO.UnixFileMode]::UserRead)
    if ((Get-FileHash -LiteralPath $dest).Hash -cne $expected) { throw 'Adapter changed during registration.' }
    Write-LocalHpcFile $auth ($approval | ConvertTo-Json -Compress)
}
