#requires -Version 7.4
# Offline checks only. Run each suite in a clean process to isolate its test doubles.
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$root = Split-Path -Parent $PSScriptRoot

# This block is also parsed and executed by native Windows PowerShell.
$checkSyntax = {
    param([switch]$Runtime)
    $ErrorActionPreference = 'Stop'
    if ($Runtime -and (!$PSVersionTable.PSVersion.ToString().StartsWith('5.1.') -or
        ![Environment]::Is64BitProcess -or $PSVersionTable.PSEdition -ne 'Desktop')) {
        throw 'Expected native Windows PowerShell 5.1 x64.'
    }
    $base = (Get-Location).Path
    $scripts = @(Get-ChildItem -LiteralPath $base -File -Recurse -Filter '*.ps1' -Force |
        Where-Object {
            !$Runtime -or $_.FullName.Substring($base.Length + 1) -notmatch '^(Management|tests)[\\/]'
        } | Sort-Object FullName)
    if (!$scripts.Count) { throw 'No PowerShell sources found.' }
    $count = 0
    foreach ($scriptFile in $scripts) {
        $issues = $null
        $null = [Management.Automation.Language.Parser]::ParseFile($scriptFile.FullName,[ref]$null,[ref]$issues)
        foreach ($issue in $issues) {
            $count++
            [Console]::Error.WriteLine(('{0}({1},{2}) {3}' -f $scriptFile.FullName,
                $issue.Extent.StartLineNumber,$issue.Extent.StartColumnNumber,$issue.Message))
        }
    }
    if ($count) { throw ('Parser found {0} error(s).' -f $count) }
    'PASS PowerShell {0} parser, {1} files' -f $PSVersionTable.PSVersion,$scripts.Count
}

Push-Location -LiteralPath $root
try {
    & $checkSyntax
    if ($IsWindows) {
        $system = if ([Environment]::Is64BitProcess) { 'System32' } else { 'Sysnative' }
        $desktop = Join-Path $env:SystemRoot "$system\WindowsPowerShell\v1.0\powershell.exe"
        & $desktop -NoLogo -NoProfile -NonInteractive -Command ("& {" + $checkSyntax.ToString() + "} -Runtime")
        if ($LASTEXITCODE -ne 0) { throw 'Windows PowerShell runtime parsing failed.' }
    } else {
        'SKIP Native Windows PowerShell 5.1 x64 parser requires Windows.'
    }

    $suites = @(Get-ChildItem -LiteralPath $PSScriptRoot -File -Filter '*.Tests.ps1' | Sort-Object Name)
    if (!$suites.Count) { throw 'No test suites found.' }
    $pwsh = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
    $failed = @()
    foreach ($suite in $suites) {
        "RUN  $($suite.Name)"
        & $pwsh -NoLogo -NoProfile -NonInteractive -File $suite.FullName
        if ($LASTEXITCODE -ne 0) {
            "FAIL $($suite.Name) (exit $LASTEXITCODE)"
            $failed += $suite.Name
        } else {
            "PASS $($suite.Name)"
        }
    }
    if ($failed.Count) { throw "Failed $($failed.Count) of $($suites.Count) suites: $($failed -join ', ')" }
    "PASS All $($suites.Count) suites."
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
} finally {
    Pop-Location
}
