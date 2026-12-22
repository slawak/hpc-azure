#requires -Version 7.4
# Prepare on the trusted media workstation. No Azure credentials or upload.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InputDirectory,
    [Parameter(Mandatory)][string]$OutputDirectory
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../site/Site.Common.ps1"
$root=(Get-Item -LiteralPath $InputDirectory).FullName
if (Test-Path -LiteralPath $OutputDirectory) { throw 'Choose a new private output directory.' }
$out=(New-Item -ItemType Directory -Path $OutputDirectory).FullName
if ($out.StartsWith($root + [IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) {
    throw 'Keep output outside the input tree.'
}
$blobs=[ordered]@{}
foreach ($name in 'Sql','SqlModule','Site','Prerequisites') {
    $dir=Join-Path $root $name
    $hash=Get-SiteMediaHash $dir
    $file=Join-Path $out "$name.zip"
    [IO.Compression.ZipFile]::CreateFromDirectory($dir,$file,[IO.Compression.CompressionLevel]::Fastest,$false)
    $blobs[$name]=@{Sha256=(Get-FileHash -LiteralPath $file).Hash;TreeSha256=$hash;Uri=''}
}
$blobs | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath "$out/blobs.json" -Encoding utf8NoBOM
Write-Host 'Check media provenance and license rights before publishing to private blob storage.'
