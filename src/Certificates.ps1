# Operator, PowerShell 7.4+. Reuse the guest's exact profile check before distribution.
# Pass the Terraform-generated password as an in-memory value. The Pkcs12Builder
# string overloads require a string. Never send it in shell arguments or logs.
. (Join-Path $PSScriptRoot 'guest/Certificates.ps1')
. (Join-Path $PSScriptRoot 'guest/RequestPolicy.ps1')

function Get-LabCertificateThumbprint {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [ValidateLength(20, 128)] [string] $Password,
        [Security.Cryptography.X509Certificates.X509Certificate2] $Issuer,
        [switch]$LocalCrl
    )

    $bytes = [IO.File]::ReadAllBytes($PSCmdlet.GetUnresolvedProviderPathFromPSPath($Path))
    $certificate = [Security.Cryptography.X509Certificates.X509Certificate2]::new(
        $bytes, $Password, [Security.Cryptography.X509Certificates.X509KeyStorageFlags]::EphemeralKeySet
    )
    try {
        if ($Issuer) { Assert-IssuedLabCertificate -Certificate $certificate -Issuer $Issuer -LocalCrl:$LocalCrl }
        else { Assert-LabCertificateProfile -Certificate $certificate }
        if (!$certificate.HasPrivateKey) { throw 'Expected a private key in the lab PFX.' }
        return $certificate.Thumbprint
    } finally { $certificate.Dispose() }
}

# Avoid older .NET PFX defaults. localKeyId associates this encrypted key with its
# end certificate across OpenSSL and Windows. No CA or CA signing key is produced.
# https://learn.microsoft.com/dotnet/api/system.security.cryptography.pkcs.pkcs12builder
function Export-LabPfx {
    param($Certificate, $Rsa, [string] $Password)

    Add-Type -AssemblyName System.Security.Cryptography.Pkcs
    $sha256 = [Security.Cryptography.HashAlgorithmName]::SHA256
    $pbe = [Security.Cryptography.PbeParameters]::new(
        [Security.Cryptography.PbeEncryptionAlgorithm]::Aes256Cbc, $sha256, 100000
    )
    $contents = [Security.Cryptography.Pkcs.Pkcs12SafeContents]::new()
    $keyBag = $contents.AddShroudedKey($Rsa, $Password, $pbe)
    # Specify the Windows RSA provider for the temporary Windows PowerShell import.
    $provider = [System.Formats.Asn1.AsnWriter]::new([System.Formats.Asn1.AsnEncodingRules]::DER)
    $provider.WriteCharacterString([System.Formats.Asn1.UniversalTagNumber]::BMPString,
        'Microsoft Enhanced RSA and AES Cryptographic Provider')
    $null = $keyBag.Attributes.Add([Security.Cryptography.AsnEncodedData]::new(
        '1.3.6.1.4.1.311.17.1', $provider.Encode()))
    $certBag = $contents.AddCertificate($Certificate)
    $keyId = [Security.Cryptography.Pkcs.Pkcs9LocalKeyId]::new($Certificate.GetCertHash($sha256))
    $null = $keyBag.Attributes.Add($keyId)
    $null = $certBag.Attributes.Add($keyId)

    $builder = [Security.Cryptography.Pkcs.Pkcs12Builder]::new()
    # The outer bag contains a public certificate and a separately encrypted key.
    $builder.AddSafeContentsUnencrypted($contents)
    $builder.SealWithMac($Password, $sha256, 100000)
    return ,$builder.Encode()
}

# Self-signed and CA-issued certificates use precisely the same signed profile.
# https://learn.microsoft.com/dotnet/api/system.security.cryptography.x509certificates.certificaterequest.createsigningrequest
function New-LabHpcRequest {
    param([Security.Cryptography.RSA] $Rsa)
    # DER PrintableString CN=HN01, deterministic on Windows and Linux.
    $subject = [Security.Cryptography.X509Certificates.X500DistinguishedName]::new(
        [Convert]::FromBase64String('MA8xDTALBgNVBAMTBEhOMDE='))
    $request = [Security.Cryptography.X509Certificates.CertificateRequest]::new(
        $subject, $Rsa, [Security.Cryptography.HashAlgorithmName]::SHA256,
        [Security.Cryptography.RSASignaturePadding]::Pkcs1
    )
    $extensions = $request.CertificateExtensions
    $extensions.Add([Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new(
        $false, $false, 0, $true))
    $extensions.Add([Security.Cryptography.X509Certificates.X509KeyUsageExtension]::new(
        'DigitalSignature, KeyEncipherment', $true))
    $eku = [Security.Cryptography.OidCollection]::new()
    $null = $eku.Add([Security.Cryptography.Oid]::new('1.3.6.1.5.5.7.3.1'))
    $null = $eku.Add([Security.Cryptography.Oid]::new('1.3.6.1.5.5.7.3.2'))
    $extensions.Add([Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension]::new($eku, $false))
    $san = [Security.Cryptography.X509Certificates.SubjectAlternativeNameBuilder]::new()
    foreach ($name in Get-LabCertificateDnsName) { $san.AddDnsName($name) }
    $extensions.Add($san.Build())
    return $request
}

function Write-LabKeyFile {
    param([string] $Destination, [byte[]] $Bytes)
    # CreateNew rejects existing files and symlinks. On Windows use a private parent directory.
    $options = [IO.FileStreamOptions]::new()
    $options.Mode = [IO.FileMode]::CreateNew
    $options.Access = [IO.FileAccess]::Write
    $options.Share = [IO.FileShare]::None
    if (!$IsWindows) { $options.UnixCreateMode = [IO.UnixFileMode]'UserRead, UserWrite' }
    $stream = [IO.FileStream]::new($destination, $options)
    try { $stream.Write($Bytes, 0, $Bytes.Length) }
    finally { $stream.Dispose() }
}

function New-LabCertificate {
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact='Low')]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [ValidateLength(20, 128)] [string] $Password
    )

    # Match the actual setup/CreateHpcCertificate.ps1 in the 8364 distribution.
    # https://www.microsoft.com/en-us/download/details.aspx?id=108895
    $destination = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Path)
    if (!$PSCmdlet.ShouldProcess($destination, 'Create a new encrypted HPC communication PFX')) { return }
    $rsa = [Security.Cryptography.RSA]::Create(2048)
    $certificate = $null
    try {
        $request = New-LabHpcRequest -Rsa $rsa
        $start = [DateTimeOffset]::UtcNow.AddMinutes(-5)
        $certificate = $request.CreateSelfSigned($start, $start.AddDays(90))
        Assert-LabCertificateProfile -Certificate $certificate
        $pfx = Export-LabPfx -Certificate $certificate -Rsa $rsa -Password $Password

        Write-LabKeyFile -Destination $destination -Bytes $pfx
        return $certificate.Thumbprint
    } finally {
        if ($certificate) { $certificate.Dispose() }
        $rsa.Dispose()
    }
}
