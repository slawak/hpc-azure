# Actual .NET RSA keys, signatures and requests. No CA, registry, socket or cloud access.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../src/Certificates.ps1"
. "$PSScriptRoot/../src/guest/RequestPolicy.ps1"

function Assert-Rejected {
    param([string]$Encoded,[string]$Reason)
    try { $null = Assert-LabHpcCsr -Csr $Encoded -PassThru }
    catch {
        if ($_.Exception.Message -like $Reason) { return }
        throw
    }
    throw "Invalid request was accepted. Expected $Reason"
}

$first = [Security.Cryptography.RSA]::Create(2048)
$second = [Security.Cryptography.RSA]::Create(2048)
$wide = [Security.Cryptography.RSA]::Create(3072)
try {
    foreach ($key in $first,$second) {
        $request = New-LabHpcRequest -Rsa $key
        $encoded = [Convert]::ToBase64String($request.CreateSigningRequest())
        if (@(Assert-LabHpcCsr -Csr $encoded).Count) { throw 'Unexpected success output.' }
        $pkcs1 = Assert-LabHpcCsr -Csr $encoded -PassThru
        $now = [datetimeoffset]::UtcNow
        $leaf = $request.CreateSelfSigned($now.AddMinutes(-1),$now.AddDays(1))
        try {
            if ($pkcs1 -cne [Convert]::ToBase64String($leaf.GetPublicKey())) { throw 'Public key mismatch.' }
        } finally { $leaf.Dispose() }
    }

    $request = New-LabHpcRequest -Rsa $first
    $der = $request.CreateSigningRequest()
    $canonical = [Convert]::ToBase64String($der)
    Assert-Rejected ($canonical + "`n") '*length*'
    Assert-Rejected ($canonical.Substring(4)) '*length*'
    Assert-Rejected ('!' + $canonical.Substring(1)) '*encoding*'
    Assert-Rejected ([Convert]::ToBase64String($der,0,$der.Length-1)) '*Noncanonical*'
    $large = New-LabHpcRequest -Rsa $wide
    Assert-Rejected ([Convert]::ToBase64String($large.CreateSigningRequest())) '*length*'

    # Keep a valid signature over each altered payload. Only the exact profile
    # should reject the changes to CN, KU, EKU and SAN (including DC01).
    foreach ($index in 24,374,405,431) {
        $bad = $der.Clone()
        $bad[$index] = switch ($index) {
            24  { [byte][char]'X' } # CN=XN01
            374 { 0xE0 }            # extra nonRepudiation
            405 { 0x03 }            # code signing replaces TLS client
            431 { [byte][char]'D' } # DC01 rather than CN01
        }
        if ($index -eq 431) { $bad[432] = [byte][char]'C' }
        $signature = $first.SignData($bad,4,476,[Security.Cryptography.HashAlgorithmName]::SHA256,
            [Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $signature.CopyTo($bad,500)
        Assert-Rejected ([Convert]::ToBase64String($bad)) '*profile*'
    }

    foreach ($index in 0,3,61,316,320,350,499) {
        $bad = $der.Clone()
        if ($index -eq 61) { $bad[61] = $bad[61] -band 127 }
        else { $bad[$index] = $bad[$index] -bxor 1 }
        Assert-Rejected ([Convert]::ToBase64String($bad)) '*profile*'
    }
    $bad = $der.Clone()
    $bad[755] = $bad[755] -bxor 1
    Assert-Rejected ([Convert]::ToBase64String($bad)) '*signature*'
    $other = (New-LabHpcRequest -Rsa $second).CreateSigningRequest()
    [Array]::Copy($other,500,$bad,500,256)
    Assert-Rejected ([Convert]::ToBase64String($bad)) '*signature*'

    $request.CertificateExtensions[0] = [Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new(
        $true,$false,0,$true)
    Assert-Rejected ([Convert]::ToBase64String($request.CreateSigningRequest())) '*length*'
    $extra = New-LabHpcRequest -Rsa $first
    $extra.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509SubjectKeyIdentifierExtension]::new(
        $extra.PublicKey,$false))
    Assert-Rejected ([Convert]::ToBase64String($extra.CreateSigningRequest())) '*length*'
    # One low-bit mutation at each byte tests coverage of both fixed
    # regions, the variable modulus and the signature. Import errors on an
    # invalid public key are also acceptable rejections.
    for ($index=0; $index -lt $der.Length; $index++) {
        $mutated = $der.Clone()
        $mutated[$index] = $mutated[$index] -bxor 1
        Assert-Rejected ([Convert]::ToBase64String($mutated)) '*'
    }
    Write-Host 'PASS PKCS#10 exact HPC policy, key binding, signed profile changes and 756 single-byte mutations'
} finally {
    $first.Dispose()
    $second.Dispose()
    $wide.Dispose()
}
