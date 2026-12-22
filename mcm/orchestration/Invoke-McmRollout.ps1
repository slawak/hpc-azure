#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SourcePath,
    [Parameter(Mandatory)][hashtable]$ResourceId,
    [Parameter(Mandatory)][string]$ExpectedRevision,
    [Parameter(Mandatory)][string]$ThroughStepId,
    [ValidateRange(50,180)][int]$TimeoutMinutes = 60,
    [switch]$Execute,
    [switch]$Resume,
    [switch]$AllowUnsignedLabScripts
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../common/Content.ps1"
. "$PSScriptRoot/../common/Plan.ps1"
. "$PSScriptRoot/Checks.ps1"
. "$PSScriptRoot/Shares.ps1"
. "$PSScriptRoot/Provider.ps1"
. "$PSScriptRoot/Rollout.ps1"

Test-McmContent -SourcePath $SourcePath -ExpectedRevision $ExpectedRevision | Out-Null
$plan = Read-Run08Record (Get-Item -LiteralPath (Join-Path $SourcePath 'Plan.json')).FullName
Assert-Run08Plan $plan $ResourceId $ExpectedRevision $ThroughStepId
if (!$plan.Signed -and !$AllowUnsignedLabScripts) { throw 'AllSigned is the default. Unsigned packages require explicit lab opt-in.' }
if (!$Execute) {
    foreach ($step in $plan.Steps) {
        $step
        if ($step.Id -ceq $ThroughStepId) { break }
    }
    return
}

if ($PSVersionTable.PSEdition -ne 'Desktop' -or ![Environment]::Is64BitProcess) {
    throw 'Execute on CM01 in elevated 64-bit Windows PowerShell 5.1.'
}
$root = 'C:\ProgramData\HpcMcm08'
if ($SourcePath.TrimEnd('\') -ine "$root\Source\$($plan.RunId)") { throw 'Use the dedicated local source directory.' }
Assert-Run08Host $plan
Set-Run08Shares
$lock = [IO.File]::Open("$root\Ledger\site.lock",'OpenOrCreate','ReadWrite','None')
try {
    Connect-Run08Site
    Push-Location 'H08:\'
    try {
        $record = "$root\Ledger\site.json"
        if ($Resume.IsPresent -ne [IO.File]::Exists($record)) {
            throw 'Use -Resume only with an existing ledger. Use a fresh site for another run.'
        }
        foreach ($node in $ResourceId.Keys) { Assert-Run08Device $node $ResourceId[$node] }
        if (!$Resume) {
            $created = New-Run08Objects $plan $ResourceId
            $created.SourceVersion = Wait-Run08Distribution $plan $created.PackageId
            Save-Run08Record $record $created
        }
        $site = Read-Run08Record $record
        if ($site.Revision -cne $ExpectedRevision) { throw 'Approved package changed.' }
        foreach ($node in $ResourceId.Keys) {
            if ($site.ResourceId.$node -ne $ResourceId[$node]) { throw 'Approved target changed.' }
        }
        Invoke-Run08Barriers $plan $site $root $TimeoutMinutes $ThroughStepId
    } finally { Pop-Location }
} finally { $lock.Dispose() }
