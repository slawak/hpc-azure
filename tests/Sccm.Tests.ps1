# Run the standalone MCM package suites as part of the existing Linux + Windows CI.
# No console, signing identity, repository credentials or cloud login required.
$ErrorActionPreference = 'Stop'
& (Get-Process -Id $PID).Path -NoProfile -NonInteractive -File "$PSScriptRoot/../sccm/tests/Run.ps1"
if ($LASTEXITCODE -ne 0) { throw "HPC package checks failed ($LASTEXITCODE)." }
