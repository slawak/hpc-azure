#requires -Version 5.1
# Build on an isolated Windows signing station. Never persist private material.
[CmdletBinding(DefaultParameterSetName='Server')]
param(
    [Parameter(Mandatory,ParameterSetName='Server')][string]$ClusterPath,
    [Parameter(Mandatory,ParameterSetName='Client')][string]$ClientPath,
    [string]$MediaPath, [string]$OutputDirectory,
    [string]$SigningThumbprint, [string]$TimeStampServer,
    [switch]$CheckOnly
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Common.ps1"
$clientOnly = $PSCmdlet.ParameterSetName -eq 'Client'
if ($clientOnly) {
    . "$PSScriptRoot/Client/Profile.ps1"
    $cluster = Read-HpcJson (Get-Item -LiteralPath $ClientPath -Force).FullName
    Assert-HpcClientProfile $cluster
    $files = [ordered]@{
        Client = @(Get-HpcClientPackageFiles | Where-Object { $_ -like '*.ps1' })
    }
    # The signed user probes are a separate deliverable, never an MCM SYSTEM step.
    $probeFiles = 'Common.ps1','Client/Profile.ps1','Client/Install.ps1','Client/Access.ps1','Client/Test-ClientAccess.ps1'
    $config = 'Client.json'
} else {
    $config = 'Cluster.json'
    $cluster = Read-HpcJson (Get-Item -LiteralPath $ClusterPath -Force).FullName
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
        Operations=@($common,'Install-Tools.ps1','Operations/Invoke-Command.ps1','Operations/Certificate.ps1',
            'Operations/Cluster.ps1','Operations/Health.ps1','Operations/Envelope.ps1','Operations/Runtime.ps1','Operations/Worker.ps1')
        Setup=@($common,'Media.ps1','Invoke-Step.ps1','Setup/Install.ps1')
        Management=@($common,'Install-Tools.ps1','Operations/Certificate.ps1','Operations/Envelope.ps1',
            'Management/Hpc.Pki.ps1','Management/Orders.ps1','ConfigMgr/Provider.ps1','ConfigMgr/Publish.ps1','ConfigMgr/Plan.ps1','ConfigMgr/Receipt.ps1','ConfigMgr/Rollout.ps1')
    }
}
$inputs = @($files.Values | ForEach-Object { $_ })
if ($clientOnly) { $inputs += $probeFiles }
foreach ($file in $inputs | Sort-Object -Unique) {
    $path = Join-Path $PSScriptRoot $file
    if ((Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw $file }
    $null = [scriptblock]::Create([IO.File]::ReadAllText($path))
}
# https://www.microsoft.com/en-us/download/details.aspx?id=108895
if ($MediaPath -and (Get-HpcDigest (Get-Item -LiteralPath $MediaPath -Force).FullName) -ne '30d5949c3994812d93aeff7dd518f5fb421e9baf1a375f0cdd901831b32fe04f') {
    throw 'Wrong Microsoft 8364 full media.'
}
if ($CheckOnly) { return [pscustomobject]@{Profile=$cluster.Name;Packages=@($files.Keys);MediaChecked=[bool]$MediaPath} }
if (!$MediaPath -or !$OutputDirectory -or $SigningThumbprint -notmatch '\A[0-9a-f]{40}\z' -or
    $env:OS -ne 'Windows_NT' -or (Test-Path -LiteralPath $OutputDirectory)) {
    throw 'Require Windows, media, code signing certificate and a NEW output folder.'
}
$signer = Get-Item -LiteralPath "Cert:\CurrentUser\My\$SigningThumbprint"
$signerSha = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($signer.RawData)).Replace('-','')
if (!$clientOnly -and ($signerSha -eq $cluster.OrderSignerSha256 -or $signerSha -in $cluster.Recipients.PSObject.Properties.Value)) { throw 'Separate signing identities required.' }
if (!$signer.HasPrivateKey -or $signer.Thumbprint -ne $SigningThumbprint -or
    '1.3.6.1.5.5.7.3.3' -notin $signer.Extensions['2.5.29.37'].EnhancedKeyUsages.Value) {
    throw 'Expected a code signing certificate.'
}
$release = [ordered]@{Id=[guid]::NewGuid().ToString('N');Cluster=$cluster.Name;Build='6.3.8364.0'}
$dest = [IO.Directory]::CreateDirectory($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)).FullName
$MediaPath = (Get-Item -LiteralPath $MediaPath -Force).FullName
function Write-HpcSignedScripts([string]$Out,[string[]]$Scripts) {
    foreach ($file in $Scripts) {
        $target = Join-Path $out $file
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
        $script = [IO.File]::ReadAllText((Join-Path $PSScriptRoot $file))
        [IO.File]::WriteAllText($target,$script,[Text.Encoding]::Unicode)
        $params = @{FilePath=$target;Certificate=$signer;HashAlgorithm='SHA256'}
        if ($TimeStampServer) { $params.TimeStampServer=$TimeStampServer }
        $sig = Set-AuthenticodeSignature @params
        if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Thumbprint -ne $SigningThumbprint -or
            ($TimeStampServer -and !$sig.TimeStamperCertificate)) { throw "Signature error: $file." }
        @{Path=$file;Hash=Get-HpcDigest $target}
    }
}
# Each item is hashed AFTER signing. Endpoints run only the exact published bytes.
foreach ($kind in $files.Keys) {
    $out = [IO.Directory]::CreateDirectory((Join-Path $dest $kind)).FullName
    $entries = @(Write-HpcSignedScripts $out $files[$kind])
    if ($kind -in 'Setup','Client') {
        $zip = Join-Path $out 'v8364.zip'
        [IO.File]::Copy($MediaPath,$zip)
        $entries += @{Path='v8364.zip';Hash='30d5949c3994812d93aeff7dd518f5fb421e9baf1a375f0cdd901831b32fe04f'}
    }
    Write-HpcOnce "$out/$config" $cluster
    $entries += @{Path=$config;Hash=Get-HpcDigest "$out/$config"}
    $ops = if ($kind -in 'Operations','Client') { '' } else { $release.Operations.Revision }
    Write-HpcOnce "$out/Manifest.json" @{Id=$release.Id;Kind=$kind;Operations=$ops;Files=$entries}
    $rev = Get-HpcDigest "$out/Manifest.json"
    $null = Confirm-HpcContent $out $rev
    $release[$kind]=@{Revision=$rev}
}
if ($clientOnly) {
    $kit = [IO.Directory]::CreateDirectory((Join-Path $dest 'UserCheck')).FullName
    $tools = @(Write-HpcSignedScripts $kit $probeFiles)
    [IO.File]::Copy("$dest/Client/Client.json","$kit/Client.json")
    $tools += @{Path='Client.json'; Hash=Get-HpcDigest "$kit/Client.json"}
    Write-HpcOnce "$kit/Manifest.json" @{Id=$release.Id; Kind='UserCheck'; Files=$tools}
    $kitHash = Get-HpcDigest "$kit/Manifest.json"
    $null = Confirm-HpcContent $kit $kitHash
}
Write-HpcOnce "$dest/Release.json" $release
$result = [ordered]@{Id=$release.Id;Path=$dest;ReleaseSha256=Get-HpcDigest "$dest/Release.json"}
if ($clientOnly) {
    $result.UserCheckSha256 = $kitHash
    $result.ProfileSha256 = Get-HpcDigest "$dest/Client/Client.json"
}
[pscustomobject]$result
