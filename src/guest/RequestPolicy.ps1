# Windows PowerShell 5.1, CA host. Exact policy for the lab's own .NET PKCS#10 encoder.
# https://www.rfc-editor.org/rfc/rfc2986.html#section-4.2
# https://www.rfc-editor.org/rfc/rfc8017.html#appendix-A.1.1
function Assert-LabHpcCsr {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $Csr,
        [switch] $PassThru
    )

    # No PEM, whitespace, alternative DER encodings or trailing bytes. Bound
    # input before allocation. Compare public bytes with ordinal semantics.
    if ($Csr.Length -ne 1008) { throw 'Unexpected lab CSR length.' }
    try { $der = [Convert]::FromBase64String($Csr) }
    catch { throw 'Invalid lab CSR encoding.' }
    if ($der.Length -ne 756 -or ![string]::Equals(
        [Convert]::ToBase64String($der), $Csr, [StringComparison]::Ordinal)) {
        throw 'Noncanonical lab CSR.'
    }

    # All bytes except the 256-byte modulus and 256-byte signature are fixed.
    # This rejects duplicate attributes/extensions and any request for CA rights.
    # See research/request-policy.md for generation, offsets and validation.
    $prefix = @(
        '308202F0308201D8020100'                       # CSR, signed request info, v0
        '300F310D300B06035504031304484E3031'           # CN=HN01, PrintableString
        '30820122300D06092A864886F70D0101010500'       # SPKI, rsaEncryption
        '0382010F003082010A0282010100'                 # BIT STRING, RSA, positive modulus
    ) -join ''
    $suffix = @(
        '0203010001'                                   # exponent 65537
        'A0819B30819806092A864886F70D01090E31818A308187' # only extensionRequest
        '300C0603551D130101FF04023000'                 # critical basicConstraints, CA=false
        '300E0603551D0F0101FF0404030205A0'             # critical KU: sign, encipher key
        '301D0603551D250416301406082B0601050507030106082B06010505070302' # server/client TLS
        '30480603551D110441303F'                       # SAN, six DNS names in fixed order
        '8204484E30318204434E30318204434E3032'         # HN01, CN01, CN02
        '820D686E30312E6870632E74657374'               # hn01.hpc.test
        '820D636E30312E6870632E74657374'               # cn01.hpc.test
        '820D636E30322E6870632E74657374'               # cn02.hpc.test
        '300D06092A864886F70D01010B05000382010100'    # sha256WithRSAEncryption, BIT STRING
    ) -join ''
    if ([BitConverter]::ToString($der,0,61).Replace('-','') -cne $prefix -or
        [BitConverter]::ToString($der,317,183).Replace('-','') -cne $suffix -or
        $der[61] -lt 128 -or ($der[316] -band 1) -ne 1) {
        throw 'Unexpected HPC CSR profile.'
    }

    # Verify the exact DER CertificationRequestInfo including its tag and length.
    # https://learn.microsoft.com/dotnet/api/system.security.cryptography.rsa.verifydata?view=netframework-4.8.1
    $public = [Security.Cryptography.RSAParameters]::new()
    $public.Modulus = [byte[]]$der[61..316]
    $public.Exponent = [byte[]](1,0,1)
    $verifier = [Security.Cryptography.RSA]::Create()
    try {
        $verifier.ImportParameters($public)
        $valid = $verifier.VerifyData($der, 4, 476, [byte[]]$der[500..755],
            [Security.Cryptography.HashAlgorithmName]::SHA256,
            [Security.Cryptography.RSASignaturePadding]::Pkcs1)
        if (!$valid) { throw 'Invalid HPC CSR signature.' }
    } finally { $verifier.Dispose() }

    if ($PassThru) {
        # Same PKCS#1 DER as X509Certificate2.GetPublicKey(), without the SPKI wrapper.
        return [Convert]::ToBase64String($der,52,270)
    }
}

# Windows standalone CA, controller-distributed CRL only. RFC 5280 section 4.2.1.9
# forbids certificate signing when Basic Constraints is absent in a v3 certificate.
# Accept only this exact five-extension profile. Caller still checks signature,
# issuer pin, request key, signed CRL and Windows offline chain status separately.
function Test-LabLocalCrlLeaf {
    param($Certificate,$Issuer)
    if (!$Issuer -or $Certificate.Version -ne 3 -or $Certificate.Subject -cne 'CN=HN01' -or
        $Issuer.Subject -cnotmatch '^CN=HPC8364-[a-z][a-z0-9]{1,14}-[a-f0-9]{8}$' -or
        $Certificate.Issuer -cne $Issuer.Subject -or $Certificate.Extensions.Count -ne 5 -or
        $Certificate.Extensions['2.5.29.19'] -or $Certificate.Extensions['2.5.29.31']) { return $false }
    $ski = $Issuer.Extensions['2.5.29.14']
    if (!$ski -or $ski.RawData.Length -ne 22) { return $false }
    $subjectKey = [Security.Cryptography.X509Certificates.X509SubjectKeyIdentifierExtension]::new(
        $Certificate.PublicKey,$false)
    $expected = @{
        '2.5.29.15'='030205A0'
        '2.5.29.37'='301406082B0601050507030106082B06010505070302'
        '2.5.29.17'='303F8204484E30318204434E30318204434E3032820D686E30312E6870632E74657374820D636E30312E6870632E74657374820D636E30322E6870632E74657374'
        '2.5.29.14'=[BitConverter]::ToString($subjectKey.RawData).Replace('-','')
        '2.5.29.35'='30168014' + [BitConverter]::ToString($ski.RawData,2).Replace('-','')
    }
    foreach ($ext in $Certificate.Extensions) {
        $oid = $ext.Oid.Value
        if (!$expected.ContainsKey($oid) -or $ext.Critical -ne ($oid -eq '2.5.29.15') -or
            [BitConverter]::ToString($ext.RawData).Replace('-','') -cne $expected[$oid]) { return $false }
        $expected.Remove($oid)
    }
    return ($expected.Count -eq 0)
}
