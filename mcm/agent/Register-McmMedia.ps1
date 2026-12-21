#requires -Version 7.4
# Operator WSL only. The file paths should be outside both working copies.
[CmdletBinding(DefaultParameterSetName='Signed')]
param(
    [Parameter(Mandatory)][string]$BlobsPath,
    [Parameter(Mandatory,ParameterSetName='Signed')][string]$SignedScriptsPath,
    [Parameter(Mandatory,ParameterSetName='Signed')][ValidatePattern('^[a-f0-9]{64}\z')][string]$SignedScriptsSha256,
    [Parameter(ParameterSetName='Signed')][switch]$TrustLabSigner,
    [Parameter(Mandatory,ParameterSetName='Lab')][switch]$AllowUnsignedLabScripts,
    [switch]$ExerciseRollback,[switch]$Retire,[switch]$SelfSignedV1,
    [switch]$AcceptLicenseTerms,[switch]$ApproveTemporarySqlAdmin
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/sandbox/Sandbox.ps1"
. "$PSScriptRoot/../common/Operator.ps1"
. "$PSScriptRoot/Media.ps1"
$paths=Get-McmSandboxPaths
if (!$IsLinux -or !$AcceptLicenseTerms -or !$ApproveTemporarySqlAdmin -or
    (Test-Path -LiteralPath $paths.Manifest) -or (Test-Path -LiteralPath $paths.Media)) {
    throw 'Use an unassigned WSL sandbox and explicitly approve the media and temporary SQL rights.'
}
$null=Assert-McmPrivatePath $paths.Handoff -Directory
$inputFile=Assert-McmPrivatePath $BlobsPath
$bundle=$null
if (!$AllowUnsignedLabScripts) {
    $bytes=[IO.File]::ReadAllBytes((Get-Item -LiteralPath $SignedScriptsPath).FullName)
    if ((Get-McmDigest $bytes) -ne $SignedScriptsSha256) { throw 'Wrong signed script bundle.' }
    $bundle=[Text.Encoding]::UTF8.GetString($bytes) | ConvertFrom-Json -AsHashtable
}
try {
    $media=@{
        Schema=1;Blobs=([IO.File]::ReadAllText($inputFile) | ConvertFrom-Json -AsHashtable)
        Bundle=$bundle;AcceptLicenseTerms=$true;ApproveTemporarySqlAdmin=$true
        AllowUnsignedLabScripts=$AllowUnsignedLabScripts.IsPresent;TrustLabSigner=$TrustLabSigner.IsPresent
        ExerciseRollback=$ExerciseRollback.IsPresent;Retire=$Retire.IsPresent;SelfSignedV1=$SelfSignedV1.IsPresent
    }
    Assert-McmApproval $media ([datetimeoffset]::UtcNow.AddHours(1).ToUnixTimeSeconds())
} catch { throw 'Invalid private input. Review ZIP URLs, time bounds, hashes and script provenance.' }
$bytes=[Text.Encoding]::UTF8.GetBytes(($media | ConvertTo-Json -Depth 6 -Compress))
$options=[IO.FileStreamOptions]::new()
$options.Mode='CreateNew'
$options.Access='Write'
$options.UnixCreateMode=[IO.UnixFileMode]'UserRead,UserWrite'
$stream=[IO.File]::Open($paths.Media,$options)
try { $stream.Write($bytes) } finally { $stream.Dispose() }
Write-Host 'Media handoff prepared. Access preparation rechecks expiry against the actual lease.'
