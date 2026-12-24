#requires -Version 5.1
# Build on an isolated Windows signing station. Never persist private material.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ClusterPath,
    [string]$MediaPath, [string]$OutputDirectory,
    [string]$SigningThumbprint, [string]$TimeStampServer,
    [switch]$CheckOnly
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Common.ps1"
$cluster = Read-HpcJson $ClusterPath
Assert-HpcProfile $cluster
# Reconstruct the public profile: reject accidental secret fields, including nested data.
$allowed = 'Name','Head','Computes','Domain','NetBios','SetupUser','JobUser','Addresses','SqlServer',
    'SqlAddress','SqlPort','Management','Recipients','OrderSignerSha256','Exchange','MinDays','RootSha256','IssuerSha256'
foreach ($name in $cluster.PSObject.Properties.Name) {
    if ($name -cnotin $allowed) { throw "Unknown configuration field: $name." }
}
foreach ($map in $cluster.Addresses,$cluster.Recipients) {
    foreach ($name in $map.PSObject.Properties.Name) {
        if ($name -notin (@($cluster.Head) + $cluster.Computes)) { throw 'Unexpected node in public profile.' }
    }
}
$common = 'Common.ps1'
$files = [ordered]@{
    Operations=@($common,'Install-Tools.ps1','Invoke-Step.ps1','Operations/Certificate.ps1',
        'Operations/Cluster.ps1','Operations/Health.ps1','Operations/Envelope.ps1','Operations/Runtime.ps1','Operations/Worker.ps1')
    Setup=@($common,'Invoke-Step.ps1','Setup/Install.ps1')
    Management=@($common,'Install-Tools.ps1','Operations/Certificate.ps1','Operations/Envelope.ps1',
        'Management/Hpc.Pki.ps1','Management/Orders.ps1','ConfigMgr/Provider.ps1','ConfigMgr/Publish.ps1','ConfigMgr/Plan.ps1','ConfigMgr/Receipt.ps1','ConfigMgr/Rollout.ps1')
}
foreach ($kind in $files.Keys) {
    foreach ($file in $files[$kind]) {
        $path = Join-Path $PSScriptRoot $file
        if ((Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw $file }
        $null = [scriptblock]::Create([IO.File]::ReadAllText($path))
    }
}
# https://www.microsoft.com/en-us/download/details.aspx?id=108895
if ($MediaPath -and (Get-HpcDigest $MediaPath) -ne '30d5949c3994812d93aeff7dd518f5fb421e9baf1a375f0cdd901831b32fe04f') {
    throw 'Wrong Microsoft 8364 full media.'
}
if ($CheckOnly) { return [pscustomobject]@{Profile=$cluster.Name;Packages=@($files.Keys);MediaChecked=[bool]$MediaPath} }
if (!$MediaPath -or !$OutputDirectory -or $SigningThumbprint -notmatch '\A[0-9a-f]{40}\z' -or
    $env:OS -ne 'Windows_NT' -or (Test-Path -LiteralPath $OutputDirectory)) {
    throw 'Require Windows, media, code signing certificate and a NEW output folder.'
}
$signer = Get-Item -LiteralPath "Cert:\CurrentUser\My\$SigningThumbprint"
$signerSha = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($signer.RawData)).Replace('-','')
if ($signerSha -eq $cluster.OrderSignerSha256 -or $signerSha -in $cluster.Recipients.PSObject.Properties.Value) { throw 'Separate signing identities required.' }
if (!$signer.HasPrivateKey -or $signer.Thumbprint -ne $SigningThumbprint -or
    '1.3.6.1.5.5.7.3.3' -notin $signer.Extensions['2.5.29.37'].EnhancedKeyUsages.Value) {
    throw 'Expected a code signing certificate.'
}
$release = [ordered]@{Id=[guid]::NewGuid().ToString('N');Cluster=$cluster.Name;Build='6.3.8364.0'}
$dest = [IO.Directory]::CreateDirectory($OutputDirectory).FullName
# Each item is hashed AFTER signing. Endpoints run only the exact published bytes.
foreach ($kind in $files.Keys) {
    $out = [IO.Directory]::CreateDirectory((Join-Path $dest $kind)).FullName
    $entries = @()
    foreach ($file in $files[$kind]) {
        $target = Join-Path $out $file
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
        $script = [IO.File]::ReadAllText((Join-Path $PSScriptRoot $file))
        [IO.File]::WriteAllText($target,$script,[Text.Encoding]::Unicode)
        $params = @{FilePath=$target;Certificate=$signer;HashAlgorithm='SHA256'}
        if ($TimeStampServer) { $params.TimeStampServer=$TimeStampServer }
        $sig = Set-AuthenticodeSignature @params
        if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Thumbprint -ne $SigningThumbprint -or
            ($TimeStampServer -and !$sig.TimeStamperCertificate)) { throw "Signature error: $file." }
        $entries += @{Path=$file;Hash=Get-HpcDigest $target}
    }
    if ($kind -eq 'Setup') {
        $zip = Join-Path $out 'v8364.zip'
        [IO.File]::Copy($MediaPath,$zip)
        $entries += @{Path='v8364.zip';Hash='30d5949c3994812d93aeff7dd518f5fb421e9baf1a375f0cdd901831b32fe04f'}
    }
    Write-HpcOnce "$out/Cluster.json" $cluster
    $entries += @{Path='Cluster.json';Hash=Get-HpcDigest "$out/Cluster.json"}
    $ops = if ($kind -eq 'Operations') { '' } else { $release.Operations.Revision }
    Write-HpcOnce "$out/Manifest.json" @{Id=$release.Id;Kind=$kind;Operations=$ops;Files=$entries}
    $rev = Get-HpcDigest "$out/Manifest.json"
    $null = Confirm-HpcContent $out $rev
    $release[$kind]=@{Revision=$rev}
}
Write-HpcOnce "$dest/Release.json" $release
[pscustomobject]@{Id=$release.Id;Path=$dest;ReleaseSha256=Get-HpcDigest "$dest/Release.json"}
