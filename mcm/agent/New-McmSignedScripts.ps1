#requires -Version 7.4
# Run only on a trusted Windows signing station. Never export the private key.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{40}\z')][string]$Thumbprint,
    [Parameter(Mandatory)][string]$OutputPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/Media.ps1"
if (!$IsWindows -or (Test-Path -LiteralPath $OutputPath)) { throw 'Use a new path on Windows.' }
$cert=Get-Item -LiteralPath "Cert:\CurrentUser\My\$Thumbprint"
$eku=@($cert.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.37' })
if (!$cert.HasPrivateKey -or $cert.NotBefore -gt (Get-Date) -or
    @($cert.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.19' -and $_.CertificateAuthority }).Count -or $cert.NotAfter -lt (Get-Date).AddDays(1) -or
    $eku.Count -ne 1 -or ($eku[0].EnhancedKeyUsages.Value -join ',') -ne '1.3.6.1.5.5.7.3.3') { throw 'Expected a valid code signer.' }
$dir=[IO.Directory]::CreateTempSubdirectory('h08-sign-').FullName
try {
    $bundle=@{Signer=Get-McmDigest $cert.RawData;PublicDer=[Convert]::ToBase64String($cert.RawData);Files=@{}}
    foreach ($name in Get-McmFiles | Where-Object { $_.EndsWith('.ps1') }) {
        $path=Join-Path $dir (Split-Path $name -Leaf)
        [IO.File]::WriteAllText($path,[IO.File]::ReadAllText((Get-McmScriptPath $name)),[Text.Encoding]::Unicode)
        $signature=Set-AuthenticodeSignature -FilePath $path -Certificate $cert -HashAlgorithm SHA256
        if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Thumbprint -ne $Thumbprint) {
            throw "Check the signing chain for $name."
        }
        $bundle.Files[$name]=[Convert]::ToBase64String([IO.File]::ReadAllBytes($path))
    }
    $null=Read-McmScripts $bundle $true
    $bundle | ConvertTo-Json -Depth 4 -Compress | Set-Content -LiteralPath $OutputPath -Encoding utf8NoBOM
    Get-FileHash -LiteralPath $OutputPath -Algorithm SHA256
} finally {
    $cert.Dispose()
    Remove-Item -LiteralPath $dir -Recurse -Force
}
