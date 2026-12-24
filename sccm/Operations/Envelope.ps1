# Dot-source on the issuing workstation (PowerShell 7.4+) and on Windows nodes
# (Windows PowerShell 5.1). Never sign plaintext carrying deployment credentials.
if ($PSVersionTable.PSEdition -eq 'Desktop') {
    Add-Type -AssemblyName System.Security -ErrorAction Stop
} else {
    Add-Type -AssemblyName System.Security.Cryptography.Pkcs -ErrorAction Stop
}

function Get-HpcEnvelopeSha256 {
    param([Parameter(Mandatory)][Security.Cryptography.X509Certificates.X509Certificate2]$Certificate)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($sha.ComputeHash($Certificate.RawData)).Replace('-','') }
    finally { $sha.Dispose() }
}

function Assert-HpcEnvelopeKey {
    param(
        [Parameter(Mandatory)][Security.Cryptography.X509Certificates.X509Certificate2]$Certificate,
        [Parameter(Mandatory)][ValidateSet('Encrypt','Sign')][string]$Purpose,
        [switch]$RequirePrivate
    )
    $now = [datetime]::UtcNow
    if ($now -lt $Certificate.NotBefore.ToUniversalTime() -or
        $now -ge $Certificate.NotAfter.ToUniversalTime() -or
        ($RequirePrivate -and !$Certificate.HasPrivateKey)) {
        throw 'Expired, not yet valid or missing CMS key.'
    }

    $rsa = [Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPublicKey($Certificate)
    try {
        if (!$rsa) { throw 'Expected RSA key.' }
        $modulus = $rsa.ExportParameters($false).Modulus
        if ($modulus.Length -lt 256 -or ($modulus.Length -eq 256 -and $modulus[0] -lt 128)) {
            throw 'CMS requires RSA with at least 2048 bits.'
        }
    }
    finally { if ($rsa) { $rsa.Dispose() } }

    $bc = $Certificate.Extensions['2.5.29.19']
    $ku = $Certificate.Extensions['2.5.29.15']
    $eku = $Certificate.Extensions['2.5.29.37']
    if (($bc -and $bc.CertificateAuthority) -or !$ku -or !$eku) {
        throw 'Expected an end certificate with explicit KU and EKU.'
    }
    # Dedicated keys. No TLS, CA or script signing certificates.
    if ($Purpose -eq 'Sign') {
        $oid = '1.3.6.1.4.1.311.10.3.12' # Document Signing
        $usage = [int]$ku.KeyUsages -eq 128 # DigitalSignature
    } else {
        $oid = '1.3.6.1.4.1.311.80.1' # Document Encryption
        $usage = [int]$ku.KeyUsages -in 32,48 # KeyEncipherment, optionally DataEncipherment
    }
    if (!$usage -or $eku.EnhancedKeyUsages.Count -ne 1 -or $eku.EnhancedKeyUsages[0].Value -ne $oid) {
        throw 'Incorrect CMS certificate purpose.'
    }
}

function Get-HpcTransportCertificate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][ValidatePattern('\A[0-9A-Fa-f]{64}\z')][string]$Sha256
    )
    $ErrorActionPreference = 'Stop'
    $file = Get-Item -LiteralPath $Path -Force
    if ($file -isnot [IO.FileInfo] -or $file.Length -gt 64KB -or !$file.Length -or
        ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Expected a regular public DER certificate file.'
    }
    $bytes = [IO.File]::ReadAllBytes($file.FullName)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        if ([BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','') -ne $Sha256 -or
            [Security.Cryptography.X509Certificates.X509Certificate2]::GetCertContentType($bytes) -ne 'Cert') {
            throw 'Unexpected transport certificate file or SHA-256 pin.'
        }
    } finally { $sha.Dispose() }
    $cert = [Security.Cryptography.X509Certificates.X509Certificate2]::new($bytes)
    try {
        if ($cert.HasPrivateKey -or (Get-HpcEnvelopeSha256 $cert) -ne $Sha256) {
            throw 'Expected only the approved public DER certificate.'
        }
        Assert-HpcEnvelopeKey $cert Encrypt
        return $cert
    } catch { $cert.Dispose(); throw }
}

function Find-HpcTransportCertificate {
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidatePattern('\A[0-9A-Fa-f]{64}\z')][string]$Sha256)
    $ErrorActionPreference = 'Stop'
    $found = @(Get-ChildItem -LiteralPath 'Cert:\LocalMachine\My' |
        Where-Object { (Get-HpcEnvelopeSha256 $_) -eq $Sha256 })
    if ($found.Count -ne 1) { throw 'Expected exactly one pinned machine transport certificate.' }
    Assert-HpcEnvelopeKey $found[0] Encrypt -RequirePrivate
    return $found[0]
}

# Unknown commands, extra properties and any non-empty secret are private by default.
function Test-HpcPublicOrder($Order) {
    $fields='Action,Cluster,Expires,Generation,Id,Issued,JobPassword,Node,Pfx,PfxPassword,Previous,Revision,SetupPassword'
    if (($Order.PSObject.Properties.Name | Sort-Object) -join ',' -cne $fields -or
        $Order.Action -cnotin 'Test','SqlMachine','Stage' -or $null -ne $Order.Previous -or
        $Order.Generation -isnot [pscustomobject] -or
        ($Order.Generation.PSObject.Properties.Name | Sort-Object) -join ',' -cne 'Id,LeafSha256,Name,Source,Thumbprint,Trust' -or
        ($Order.Action -ceq 'Stage' -and $Order.Generation.Source -cne 'ExistingStore')) { return $false }
    foreach ($key in 'Pfx','PfxPassword','SetupPassword','JobPassword') {
        if ($Order.$key -isnot [string] -or $Order.$key.Length) { return $false }
    }
    foreach ($key in 'Id','Node','Cluster','Revision','Action') {
        if ($Order.$key -isnot [string] -or $Order.$key -cnotmatch '^[A-Za-z0-9._-]{1,128}\z') { return $false }
    }
    foreach ($key in 'Id','LeafSha256','Name','Source','Thumbprint','Trust') {
        if ($Order.Generation.$key -isnot [string] -or $Order.Generation.$key -cnotmatch '^[A-Za-z0-9._-]{1,128}\z') { return $false }
    }
    return ($Order.Issued -is [long] -or $Order.Issued -is [int]) -and
        ($Order.Expires -is [long] -or $Order.Expires -is [int])
}

function Protect-HpcOrder {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Order,
        [Parameter(Mandatory)][Security.Cryptography.X509Certificates.X509Certificate2]$Recipient,
        [Parameter(Mandatory)][Security.Cryptography.X509Certificates.X509Certificate2]$Signer
    )
    $ErrorActionPreference = 'Stop'
    Assert-HpcEnvelopeKey $Recipient Encrypt
    Assert-HpcEnvelopeKey $Signer Sign -RequirePrivate
    $plain = $null
    try {
        # https://learn.microsoft.com/dotnet/api/system.security.cryptography.pkcs.envelopedcms
        # Always pass algorithm and recipient explicitly. No certificate selection UI.
        $json = ConvertTo-Json -InputObject $Order -Depth 12 -Compress -WarningAction Stop
        if (!$json.StartsWith('{')) { throw 'Expected an order object.' }
        $plain = [Text.Encoding]::UTF8.GetBytes($json)
        $json = $null
        if ($plain.Length -gt 480KB) { throw 'Order too large.' }
        # Classify the exact serialized value, never a caller-provided sensitivity flag.
        if (Test-HpcPublicOrder (ConvertFrom-Json -InputObject ([Text.Encoding]::UTF8.GetString($plain)))) {
            $header = [ordered]@{
                Format = 'HPC-Signed-1'
                RecipientSha256 = Get-HpcEnvelopeSha256 $Recipient
                PublicOrder = [Convert]::ToBase64String($plain)
            } | ConvertTo-Json -Compress
        } else {
            $content = [Security.Cryptography.Pkcs.ContentInfo]::new($plain)
            $aes = [Security.Cryptography.Pkcs.AlgorithmIdentifier]::new(
                [Security.Cryptography.Oid]::new('2.16.840.1.101.3.4.1.42')) # AES-256-CBC
            $cms = [Security.Cryptography.Pkcs.EnvelopedCms]::new($content,$aes)
            $cms.Encrypt([Security.Cryptography.Pkcs.CmsRecipient]::new($Recipient))
            $header = [ordered]@{
                Format = 'HPC-Order-1'
                RecipientSha256 = Get-HpcEnvelopeSha256 $Recipient
                Encrypted = [Convert]::ToBase64String($cms.Encode())
            } | ConvertTo-Json -Compress
        }
        # Sign the destination and the entire payload. The endpoint must
        # authenticate this outer layer BEFORE it invokes any private key.
        $signedContent = [Security.Cryptography.Pkcs.ContentInfo]::new([Text.Encoding]::UTF8.GetBytes($header))
        $signed = [Security.Cryptography.Pkcs.SignedCms]::new($signedContent,$false)
        $identity = [Security.Cryptography.Pkcs.CmsSigner]::new($Signer)
        $identity.IncludeOption = [Security.Cryptography.X509Certificates.X509IncludeOption]::EndCertOnly
        $identity.DigestAlgorithm = [Security.Cryptography.Oid]::new('2.16.840.1.101.3.4.2.1') # SHA-256
        $signed.ComputeSignature($identity,$true)
        $encoded = [Convert]::ToBase64String($signed.Encode())
        if ($encoded.Length -gt 1MB) { throw 'Envelope too large.' }
        return $encoded
    } catch {
        # JSON and CMS exceptions may contain application data.
        throw 'Could not protect this order. Check type, size, signer and recipient.'
    } finally {
        if ($plain) { [Array]::Clear($plain,0,$plain.Length) }
    }
}

function Unprotect-HpcOrder {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Envelope,
        [Parameter(Mandatory)][ValidatePattern('\A[0-9A-Fa-f]{64}\z')][string]$SignerSha256,
        [Parameter(Mandatory)][Security.Cryptography.X509Certificates.X509Certificate2]$Recipient
    )
    $ErrorActionPreference = 'Stop'
    $plain = $null
    try {
        if ($Envelope.Length -gt 1MB) { throw 'Order too large.' }
        $signed = [Security.Cryptography.Pkcs.SignedCms]::new()
        $signed.Decode([Convert]::FromBase64String($Envelope))
        if ($signed.SignerInfos.Count -ne 1 -or $signed.Certificates.Count -ne 1 -or
            $signed.Detached -or $signed.ContentInfo.ContentType.Value -ne '1.2.840.113549.1.7.1' -or
            [Convert]::ToBase64String($signed.Encode()) -cne $Envelope) {
            throw 'Unexpected signed content.'
        }
        $info = $signed.SignerInfos[0]
        if (!$info.Certificate -or (Get-HpcEnvelopeSha256 $info.Certificate) -ne $SignerSha256 -or
            $info.DigestAlgorithm.Value -ne '2.16.840.1.101.3.4.2.1') { throw 'Unapproved signer.' }
        Assert-HpcEnvelopeKey $info.Certificate Sign
        # Trust is the exact public leaf pin from the independently approved
        # deployment. Signer rotation or revocation requires replacing that pin.
        # https://learn.microsoft.com/dotnet/api/system.security.cryptography.pkcs.signedcms.checksignature
        $signed.CheckSignature($true)
        $utf8 = [Text.UTF8Encoding]::new($false,$true)
        $header = ConvertFrom-Json -InputObject $utf8.GetString($signed.ContentInfo.Content)
        Assert-HpcEnvelopeKey $Recipient Encrypt -RequirePrivate
        if ($header.RecipientSha256 -cne (Get-HpcEnvelopeSha256 $Recipient)) { throw 'Wrong recipient.' }
        if ($header.Format -ceq 'HPC-Signed-1') {
            $plain = [Convert]::FromBase64String($header.PublicOrder)
        } elseif ($header.Format -ceq 'HPC-Order-1') {
            $cms = [Security.Cryptography.Pkcs.EnvelopedCms]::new()
            $cms.Decode([Convert]::FromBase64String($header.Encrypted))
            if ($cms.RecipientInfos.Count -ne 1 -or $cms.RecipientInfos[0].Type -ne 'KeyTransport' -or
                $cms.ContentEncryptionAlgorithm.Oid.Value -ne '2.16.840.1.101.3.4.1.42') {
                throw 'Unexpected CMS parameters.'
            }
            $extra = [Security.Cryptography.X509Certificates.X509Certificate2Collection]::new()
            $null = $extra.Add($Recipient)
            $cms.Decrypt($cms.RecipientInfos[0],$extra)
            $plain = $cms.ContentInfo.Content
        } else { throw 'Unknown order format.' }
        if ($plain.Length -gt 480KB -or $plain[0] -ne 123) { throw 'Expected an order object.' }
        $order = ConvertFrom-Json -InputObject $utf8.GetString($plain)
        if ($order -isnot [pscustomobject]) { throw 'Missing order.' }
        if ($header.Format -ceq 'HPC-Signed-1' -and !(Test-HpcPublicOrder $order)) {
            throw 'Confidential order requires encryption.'
        }
        return $order
    } catch {
        throw 'CMS order rejected. Check pins, key access, validity and message integrity.'
    } finally {
        if ($plain) { [Array]::Clear($plain,0,$plain.Length) }
    }
}
