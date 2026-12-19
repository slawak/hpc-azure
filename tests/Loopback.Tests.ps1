#requires -Version 7.4
# Fast guard checks on every platform. No download, no process and no cloud login.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Loopback.ps1"

function Assert-Denied([scriptblock]$Action, [string]$Expected) {
    try { & $Action }
    catch {
        if ($_.Exception.Message -like $Expected) { return }
        throw
    }
    throw "Expected rejection: $Expected"
}

$runner = "$PSScriptRoot/../agent/tests/Test-ProviderModule.ps1"
Assert-Denied { & $runner -LoopbackArchive 'unused' } '*-LoopbackProviders*'
Assert-Denied { & $runner -WithOpenTofu } '*-LoopbackProviders*'
Assert-Denied { & $runner -SchemaPath 'unused' -LoopbackProviders } '*static schema or loopback*'

# Do not force a new community build on a normal Dependabot PR. Use a
# synthetic lock to test version matching independently of current releases.
$pins = Get-Content -Raw -LiteralPath "$PSScriptRoot/loopback.providers.json" | ConvertFrom-Json -AsHashtable
foreach ($arch in 'amd64','arm64') {
    if ($pins.archiveSha256[$arch] -cnotmatch '^[0-9a-f]{64}$') { throw 'Invalid release digest.' }
}
$manifest = foreach ($name in 'azurerm','random') {
    @{ source="hashicorp/$name"; repo="hashicorp/terraform-provider-$name"
       sha=$pins.providers[$name].sha; version=$pins.providers[$name].version }
}
$lock = ($manifest | ForEach-Object {
    "provider `"registry.terraform.io/$($_.source)`" {`n  version = `"$($_.version)`"`n}"
}) -join "`n"
Assert-LoopbackVersions $pins $lock $manifest
$reject = '*does not match the reviewed release*'
Assert-Denied { Assert-LoopbackVersions $pins ($lock.Replace($manifest[1].version,'0.0.0')) $manifest } $reject
Assert-Denied { Assert-LoopbackVersions $pins $lock ($manifest + $manifest[0]) } $reject
Assert-Denied { Assert-LoopbackVersions $pins $lock @($manifest[0]) } $reject
foreach ($key in 'repo','sha','version') {
    $changed = $manifest[1].Clone()
    $changed[$key] = 'unexpected'
    Assert-Denied { Assert-LoopbackVersions $pins $lock @($manifest[0],$changed) } $reject
}

$root = [IO.Directory]::CreateTempSubdirectory('loopback-negative-').FullName
try {
    $savedConfig = $env:TF_CLI_CONFIG_FILE
    try {
        $env:TF_CLI_CONFIG_FILE = "$root/ambient.tfrc"
        [IO.File]::WriteAllText($env:TF_CLI_CONFIG_FILE,'provider_installation { dev_overrides {} }')
        Assert-Denied { & $runner } '*Clear development overrides*'
        if ($IsLinux) {
            Assert-Denied { & $runner -LoopbackProviders -LoopbackArchive 'unused' } '*clean shell*'
        }
        [IO.File]::Delete($env:TF_CLI_CONFIG_FILE)
    } finally { $env:TF_CLI_CONFIG_FILE = $savedConfig }

    [IO.File]::WriteAllText("$root/test.tar.gz",'invalid archive')
    Assert-Denied { Expand-LoopbackArchive "$root/test.tar.gz" ('0' * 64) $root } '*SHA-256 mismatch*'
    if (@([IO.Directory]::GetFileSystemEntries($root)).Count -ne 1) { throw 'Untrusted archive was extracted.' }
} finally {
    [IO.Directory]::Delete($root,$true)
}
Write-Host 'PASS loopback opt-in, schema mode, stale lock, manifest identity and archive rejection checks.'
