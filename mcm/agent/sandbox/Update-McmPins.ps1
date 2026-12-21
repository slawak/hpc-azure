#requires -Version 7.4
# Maintainer only, never called during Prepare/Apply. Review the diff before
# accepting new hashes. -Check is used in CI and has no write side effects.
[CmdletBinding(SupportsShouldProcess)]
param([switch]$Check)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Sandbox.ps1"

$repo = [IO.Path]::GetFullPath("$PSScriptRoot/../../..")
$inventory = "$PSScriptRoot/Mcm.files.json"
$files = foreach ($folder in 'agent/access','src','src/guest','mcm','mcm/agent','mcm/agent/sandbox',
    'mcm/agent/access','mcm/agent/terraform','mcm/agent/site','mcm/agent/rollout',
    'mcm/bootstrap','mcm/common','mcm/infra','mcm/infra/tests','mcm/guest','mcm/orchestration','mcm/pki','mcm/site') {
    foreach ($entry in Get-ChildItem -LiteralPath "$repo/$folder" -File -Force) {
        $name = "$folder/$($entry.Name)"
        if (Test-McmRuntimeName $name) { $name }
    }
}
# Ordinal sort is stable across control-plane locales.
[string[]]$names = $files
[Array]::Sort($names,[StringComparer]::Ordinal)
$pins = [ordered]@{}
foreach ($name in $names) {
    $path = Get-OperatorPath (Join-Path $repo $name)
    $pins[$name] = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
}
$content = (($pins | ConvertTo-Json).Replace("`r`n","`n")) + "`n"
if ($Check) {
    if ([IO.File]::ReadAllText($inventory) -cne $content) { throw 'Review changes to the Run 08 runtime and update the pin file.' }
} elseif ($PSCmdlet.ShouldProcess($inventory,'Replace reviewed MCM SHA256 file pins')) {
    [IO.File]::WriteAllText($inventory,$content)
} else { return }
$null = Get-McmPinSet $inventory
Write-Host "Verified $($pins.Count) Run 08 runtime pins."
