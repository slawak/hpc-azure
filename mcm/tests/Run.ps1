#requires -Version 7.4
# Each process has its own mocks. Never read an Azure account or operator state.
[CmdletBinding()]
param(
    [string]$MediaPath,[string]$ScriptDomDll,
    [switch]$LoopbackProviders,[string]$LoopbackArchive,[switch]$WithOpenTofu
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if ($LoopbackProviders -or $LoopbackArchive -or $WithOpenTofu) {
    . "$PSScriptRoot/../../tests/Loopback.ps1"
    Assert-LoopbackOptions $LoopbackProviders
}
$engine = (Get-Process -Id $PID).Path
$scripts = @(Get-ChildItem "$PSScriptRoot/.." -Recurse -Filter '*.ps1' -File |
    Where-Object FullName -NotMatch '[\\/]\.(git|lab|terraform)[\\/]')
foreach ($script in $scripts) {
    $errors=$null
    [void][Management.Automation.Language.Parser]::ParseFile($script.FullName,[ref]$null,[ref]$errors)
    if ($errors) { throw "$($script.Name) $errors" }
}
Write-Host "PASS parsed $($scripts.Count) Run 08 PowerShell files."
# Parse examples without executing them. Validate links against the checked-out
# tree, including on Linux where file and directory names are case-sensitive.
$examples = 0
$links = 0
foreach ($doc in Get-ChildItem "$PSScriptRoot/.." -Recurse -Filter '*.md' -File |
    Where-Object FullName -NotMatch '[\\/]\.(git|lab|terraform)[\\/]') {
    $body = [IO.File]::ReadAllText($doc.FullName)
    foreach ($sample in [regex]::Matches($body,'(?s)\x60{3}powershell\s*\n(.*?)\x60{3}')) {
        $null = [scriptblock]::Create($sample.Groups[1].Value)
        $examples++
    }
    $body = $body -replace '(?s)\x60{3}.*?\x60{3}', ''
    foreach ($link in [regex]::Matches($body,'\[[^\]\n]+\]\((?!https?://)([^)#\s]+)')) {
        $path = Join-Path $doc.DirectoryName $link.Groups[1].Value
        if (!(Test-Path -LiteralPath $path)) { throw "Broken local link in $($doc.Name) to $path" }
        $links++
    }
}
Write-Host "PASS parsed $examples PowerShell examples and checked $links relative links."
$suites = @($scripts | Where-Object { $_.Name -like '*.Tests.ps1' -or $_.Name -eq 'Test-Orchestration.ps1' } | Sort-Object Name)
if (@($suites | Where-Object DirectoryName -EQ $PSScriptRoot).Count -lt 13) {
    throw 'Expected at least 13 suites under mcm/tests.'
}
foreach ($required in 'Lease.Tests.ps1','Site.Tests.ps1','Test-Orchestration.ps1') {
    if ($required -notin $suites.Name) { throw "Missing Run 08 suite $required." }
}
foreach ($suite in $suites) {
    $options = @()
    if ($MediaPath -and $suite.Name -in 'Sql.Tests.ps1','Package.Tests.ps1') { $options += @('-MediaPath',$MediaPath) }
    if ($ScriptDomDll -and $suite.Name -eq 'Sql.Tests.ps1') { $options += @('-ScriptDomDll',$ScriptDomDll) }
    & $engine -NoLogo -NoProfile -File $suite.FullName @options
    if ($LASTEXITCODE) { throw "Failed $($suite.Name)." }
}
Write-Host "PASS $($suites.Count) isolated Run 08 suites. Review SKIP messages."
if ($LoopbackProviders) {
    $root = [IO.Directory]::CreateTempSubdirectory('hpc08-tf-').FullName
    try {
        $loop = New-LoopbackContext $root $LoopbackArchive -WithOpenTofu:$WithOpenTofu
        $module = "$root/mcm/infra"
        $null = [IO.Directory]::CreateDirectory("$module/tests")
        $source = "$PSScriptRoot/../infra"
        foreach ($file in Get-ChildItem -LiteralPath $source -Force -File) {
            if ($file.Name -cmatch '^([a-z0-9_]+\.tf|\.terraform\.lock\.hcl)$') {
                [IO.File]::Copy($file.FullName,(Join-Path $module $file.Name))
            }
        }
        $test = 'profile.tftest.hcl'
        Copy-Item -LiteralPath "$source/tests/$test" -Destination "$module/tests/$test"
        Test-LoopbackModule $loop $module $test 7
    } finally { Remove-Item -Recurse -Force -LiteralPath $root }
}
