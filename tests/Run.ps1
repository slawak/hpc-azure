#requires -Version 7.4
# Each suite has its own process. Test doubles never shadow commands in another suite.
[CmdletBinding()]
param(
    [string]$MediaPath,
    [switch]$CheckAuthenticode,
    [string]$ScriptDomDll,
    [switch]$LoopbackProviders,
    [string]$LoopbackArchive,
    [switch]$WithOpenTofu
)
if ($LoopbackProviders -or $LoopbackArchive -or $WithOpenTofu) {
    . "$PSScriptRoot/Loopback.ps1"
    Assert-LoopbackOptions $LoopbackProviders
}
$ErrorActionPreference = 'Stop'
if ($CheckAuthenticode -and !$MediaPath) { throw 'Supply -MediaPath for Authenticode validation.' }
$engine = (Get-Process -Id $PID).Path
if ([IO.Path]::GetFileNameWithoutExtension($engine) -ne 'pwsh') { $engine = (Get-Command pwsh -CommandType Application)[0].Source }
$files = @(Get-ChildItem "$PSScriptRoot/.." -Recurse -Filter '*.ps1' -File |
    Where-Object { $_.FullName -notmatch '[\\/]\.(terraform|git|lab)[\\/]' })
foreach ($file in $files) {
    $errors = $null
    $null = [Management.Automation.Language.Parser]::ParseFile($file.FullName,[ref]$null,[ref]$errors)
    if ($errors) { throw "Parse errors in $($file.Name) $errors" }
}
Write-Host "PASS syntax of $($files.Count) PowerShell files"
foreach ($test in Get-ChildItem $PSScriptRoot -Filter '*.Tests.ps1' -File | Sort-Object Name) {
    $options = @()
    if ($test.BaseName -eq 'Database.Tests' -and $ScriptDomDll) { $options += @('-ScriptDomDll',$ScriptDomDll) }
    if ($test.BaseName -eq 'Media.Tests' -and $MediaPath) {
        $options += @('-Path',$MediaPath)
        if ($CheckAuthenticode) { $options += '-CheckAuthenticode' }
    }
    & $engine -NoLogo -NoProfile -File $test.FullName @options
    if ($LASTEXITCODE -ne 0) { throw "Failed $($test.Name) with exit $LASTEXITCODE." }
}

if ($LoopbackProviders) {
    & "$PSScriptRoot/../agent/tests/Test-ProviderModule.ps1" -LoopbackProviders `
        -LoopbackArchive $LoopbackArchive -WithOpenTofu:$WithOpenTofu
}
