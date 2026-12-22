#requires -Version 7.4
# Build outside the checkout on the trusted operator machine.
[CmdletBinding(DefaultParameterSetName='Signed')]
param(
    [Parameter(Mandatory)][string]$InventoryPath,
    [Parameter(Mandatory)][string]$MediaPath,
    [Parameter(Mandatory)][string]$OutputDirectory,
    [Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{32}\z')][string]$RunId,
    [Parameter(Mandatory,ParameterSetName='Signed')][ValidatePattern('^[a-f0-9]{40}\z')][string]$SigningThumbprint,
    [Parameter(Mandatory,ParameterSetName='Lab')][switch]$AllowUnsignedLabScripts,
    [switch]$ExerciseRollback,[switch]$Retire,[switch]$AcceptHpcLicense
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/common/Plan.ps1"
. "$PSScriptRoot/common/Content.ps1"

if (!$AcceptHpcLicense -or $RunId -cnotmatch '^[a-f0-9]{32}\z') {
    throw 'Review the HPC license and specify a lowercase 32-hex RunId.'
}
if (!$SigningThumbprint -and !$AllowUnsignedLabScripts) { throw 'Signing is the default.' }
if ($SigningThumbprint) {
    $signer = Get-Item -LiteralPath "Cert:\CurrentUser\My\$SigningThumbprint"
    if (!$signer.HasPrivateKey) { throw 'Missing signing key.' }
}
$lab = (Get-Content -Raw -LiteralPath $InventoryPath | ConvertFrom-Json).lab.value
Assert-McmInventory $lab
. "$PSScriptRoot/common/Package.ps1"
$plan = New-McmPackagePlan $lab $RunId ([bool]$SigningThumbprint) -ExerciseRollback:$ExerciseRollback -Retire:$Retire
if ((Get-FileHash -LiteralPath $MediaPath -Algorithm SHA256).Hash -ne
    '30d5949c3994812d93aeff7dd518f5fb421e9baf1a375f0cdd901831b32fe04f') { throw 'Full media digest mismatch.' }
$path = Join-Path (Get-Item -LiteralPath $OutputDirectory).FullName $RunId
if (Test-Path -LiteralPath $path) { throw 'Use an empty new source, never overwrite a published revision.' }
$null = New-Item -ItemType Directory -Path $path
foreach ($dir in 'media','baseline','guest') { $null = New-Item -ItemType Directory -Path (Join-Path $path $dir) }
$hashes = [ordered]@{}
foreach ($file in Get-McmFiles) {
    $source = if ($file -eq 'media/v8364.zip') { $MediaPath } else { Get-McmScriptPath $file }
    $dest = Join-Path $path $file
    # https://learn.microsoft.com/intune/configmgr/osd/understand/task-sequence-steps#run-powershell-script
    # Windows PowerShell reads the UTF-16LE BOM before enforcing AllSigned.
    # Convert before signing so the client verifies exactly the published bytes.
    if ($file.EndsWith('.ps1')) {
        [IO.File]::WriteAllText($dest,[IO.File]::ReadAllText($source),[Text.Encoding]::Unicode)
    } else {
        Copy-Item -LiteralPath $source -Destination $dest
    }
    if ($SigningThumbprint -and $file.EndsWith('.ps1')) {
        $signature = Set-AuthenticodeSignature -FilePath $dest -Certificate $signer -HashAlgorithm SHA256
        if ($signature.Status -ne 'Valid') { throw "Signature verification failed for $file." }
    }
    $hashes[$file] = (Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash
}
$index = New-McmIndex $plan $hashes
$revision = $index.Revision
[IO.File]::WriteAllText("$path/Manifest.json",$index.Manifest)
[IO.File]::WriteAllText("$path/Plan.json",$index.Text)
Test-McmContent -SourcePath $path -ExpectedRevision $revision
[pscustomobject]@{
    SourcePath=$path; RunId=$RunId; Revision=$revision
    Pauses=@($plan.Steps | Where-Object PauseAfter | ForEach-Object Id)
    LastStep=$plan.Steps[-1].Id
}
