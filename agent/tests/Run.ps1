#requires -Version 7.4
[CmdletBinding()]
param(
    [string]$LabZip,
    [switch]$LoopbackProviders,
    [string]$LoopbackArchive,
    [switch]$WithOpenTofu
)
if ($LoopbackProviders -or $LoopbackArchive -or $WithOpenTofu) {
    . "$PSScriptRoot/../../tests/Loopback.ps1"
    Assert-LoopbackOptions $LoopbackProviders
}
$ErrorActionPreference='Stop'
$files = @(Get-ChildItem "$PSScriptRoot/.." -Recurse -File -Filter '*.ps1' | Where-Object FullName -NotMatch '[\\/]\.(git|lab|terraform)[\\/]')
foreach ($file in $files) {
    $errors=$null
    $null=[Management.Automation.Language.Parser]::ParseFile($file.FullName,[ref]$null,[ref]$errors)
    if ($errors) { throw "Parse errors in $($file.Name) $errors" }
}
Write-Host "PASS parsed $($files.Count) PowerShell files"
$engine = (Get-Process -Id $PID).Path
$suites = @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.Tests.ps1' -File | Sort-Object Name)
foreach ($suite in $suites) {
    $extra = @()
    if ($LabZip -and $suite.Name -in 'Source.Tests.ps1','Workspace.Tests.ps1') {
        $extra = @('-LabZip',(Resolve-Path -LiteralPath $LabZip).Path)
    }
    & $engine -NoLogo -NoProfile -File $suite.FullName @extra
    if ($LASTEXITCODE) { throw "Failed $($suite.Name)." }
}
Write-Host "PASS $($suites.Count) test processes. Inspect explicit SKIP lines."

if ($LoopbackProviders) {
    & "$PSScriptRoot/Test-ProviderModule.ps1" -LoopbackProviders `
        -LoopbackArchive $LoopbackArchive -WithOpenTofu:$WithOpenTofu
}
