#requires -Version 7.4
# Real CMS round trips. No local key stores, credentials or MCM infrastructure.
using namespace System.Security.Cryptography
using namespace System.Security.Cryptography.X509Certificates
using namespace System.Security.Cryptography.Pkcs

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../Operations/Envelope.ps1"

function New-TestCmsLeaf([string]$Name,[switch]$Sign,[switch]$Expired,[switch]$CA,[switch]$IncorrectEku) {
    $key = [RSA]::Create(2048)
    try {
        $request = [CertificateRequest]::new("CN=$Name",$key,[HashAlgorithmName]::SHA256,[RSASignaturePadding]::Pkcs1)
        $usage = if ($Sign) { [X509KeyUsageFlags]::DigitalSignature } else { [X509KeyUsageFlags]::KeyEncipherment }
        $purpose = if ($Sign) { '1.3.6.1.4.1.311.10.3.12' } else { '1.3.6.1.4.1.311.80.1' }
        if ($IncorrectEku) { $purpose = '1.3.6.1.5.5.7.3.1' }
        $purposes = [OidCollection]::new()
        $null = $purposes.Add([Oid]::new($purpose))
        $request.CertificateExtensions.Add([X509KeyUsageExtension]::new($usage,$true))
        $request.CertificateExtensions.Add([X509EnhancedKeyUsageExtension]::new($purposes,$false))
        $request.CertificateExtensions.Add([X509BasicConstraintsExtension]::new($CA.IsPresent,$false,0,$true))
        $start = [datetimeoffset]::UtcNow.AddDays(-2)
        $finish = if ($Expired) { $start.AddDays(1) } else { $start.AddDays(10) }
        return $request.CreateSelfSigned($start,$finish)
    } finally { $key.Dispose() }
}

function Assert-TestReject([string]$Label,[scriptblock]$Test) {
    try { $null = & $Test } catch {
        if ($_.Exception.Message.Contains($secret)) { throw "Data disclosed in $Label" }
        return
    }
    throw "Accepted unexpected input for $Label"
}

$directory = [IO.Directory]::CreateTempSubdirectory('hpc-envelope-')
$secret = [guid]::NewGuid().ToString('N')
$objects = [Collections.Generic.List[X509Certificate2]]::new()
try {
    $device = New-TestCmsLeaf Node1
    $other = New-TestCmsLeaf Node2
    $expired = New-TestCmsLeaf Node3 -Expired
    $ca = New-TestCmsLeaf CA -CA
    $tls = New-TestCmsLeaf TLS -IncorrectEku
    $signer = New-TestCmsLeaf Operator -Sign
    $impostor = New-TestCmsLeaf Operator -Sign
    foreach ($cert in $device,$other,$expired,$ca,$tls,$signer,$impostor) { $objects.Add($cert) }
    $pin = $device.GetCertHashString([HashAlgorithmName]::SHA256)
    $signerPin = $signer.GetCertHashString([HashAlgorithmName]::SHA256)
    $path = Join-Path $directory.FullName 'node.cer'
    [IO.File]::WriteAllBytes($path,$device.RawData)
    $public = Get-HpcTransportCertificate -Path $path -Sha256 $pin.ToLowerInvariant()
    $objects.Add($public)
    if ($public.HasPrivateKey -or (Get-HpcEnvelopeSha256 $public) -ne $pin) { throw 'Incorrect public certificate.' }
    # Synthetic enumeration only. The test never opens the machine key store.
    & {
        function Get-ChildItem([string]$LiteralPath) {
            if ($LiteralPath -cne 'Cert:\LocalMachine\My') { throw 'Wrong key store.' }
            $candidates
        }
        $candidates = @($other,$device)
        if ((Find-HpcTransportCertificate $pin).Thumbprint -ne $device.Thumbprint) { throw 'Wrong device.' }
        $candidates = @($other)
        Assert-TestReject 'Machine pin missing' { Find-HpcTransportCertificate $pin }
        $candidates = @($public)
        Assert-TestReject 'No machine private key' { Find-HpcTransportCertificate $pin }
        $candidates = @($device,$device)
        Assert-TestReject 'Machine pin ambiguous' { Find-HpcTransportCertificate $pin }
    }
    Assert-TestReject 'Wrong DER pin' { Get-HpcTransportCertificate $path $signerPin }
    $extra = [byte[]]($device.RawData + 0)
    [IO.File]::WriteAllBytes($path,$extra)
    $wrongHash = [Convert]::ToHexString([SHA256]::HashData($extra))
    Assert-TestReject 'DER suffix' { Get-HpcTransportCertificate $path $wrongHash }
    $order = [pscustomobject]@{
        Id = [guid]::NewGuid().ToString('N')
        Node = 'Node1'
        Expiry = [datetimeoffset]::UtcNow.AddHours(1).ToUnixTimeSeconds()
        Inner = @{Label="Test $([char]0xE4)"; Value=$secret; Nested=@{ Test=$true; Count=1 }}
    }
    $envelope = Protect-HpcOrder -Order $order -Recipient $public -Signer $signer
    if ($envelope -isnot [string]) { throw 'Unexpected output.' }
    if ($IsWindows) {
        # Only disposable CI keys. The native process imports a temporary user key,
        # without PersistKeySet. It must decrypt the real payload created by PS 7.
        $fixture = Join-Path $directory.FullName 'cross-engine.json'
        $wire = @{
            Pfx=[Convert]::ToBase64String($device.Export('Pfx','test-only'))
            Message=$envelope; Signer=$signerPin; Expected=$order.Id
        }
        [IO.File]::WriteAllText($fixture,($wire | ConvertTo-Json -Compress))
        $desktop = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        & $desktop -NoProfile -NonInteractive -File "$PSScriptRoot/Check-Desktop.ps1" -Fixture $fixture
        if ($LASTEXITCODE -ne 0) { throw 'Windows PowerShell transport interoperability failed.' }
    }
    $signed = [SignedCms]::new()
    $signed.Decode([Convert]::FromBase64String($envelope))
    $signed.CheckSignature($true)
    $raw = [Text.Encoding]::UTF8.GetString($signed.ContentInfo.Content)
    if ($raw.Contains($secret)) { throw 'Unencrypted content.' }
    $header = $raw | ConvertFrom-Json
    if ($header.RecipientSha256 -ne $pin) { throw 'Wrong recipient pin.' }
    $cms = [EnvelopedCms]::new()
    $cms.Decode([Convert]::FromBase64String($header.Encrypted))
    if ($cms.RecipientInfos.Count -ne 1 -or $cms.ContentEncryptionAlgorithm.Oid.Value -ne '2.16.840.1.101.3.4.1.42') {
        throw 'Unexpected CMS parameters.'
    }

    $verified = Unprotect-HpcOrder -Envelope $envelope -SignerSha256 $signerPin -Recipient $device
    if ($verified.Id -ne $order.Id -or $verified.Node -ne 'Node1' -or
        $verified.Inner.Label -cne $order.Inner.Label -or $verified.Inner.Value -cne $secret -or
        $verified.Expiry -ne $order.Expiry -or !$verified.Inner.Nested.Test) { throw 'Round trip changed payload.' }
    Assert-TestReject 'Private key missing' { Unprotect-HpcOrder $envelope $signerPin $public }
    Assert-TestReject 'Other device' { Unprotect-HpcOrder $envelope $signerPin $other }
    Assert-TestReject 'Damaged pin' { Unprotect-HpcOrder $envelope '00' $device }
    Assert-TestReject 'Wrong signer pin' { Unprotect-HpcOrder $envelope $pin $device }
    Assert-TestReject 'Unpinned issuer' { Unprotect-HpcOrder (Protect-HpcOrder $order $public $impostor) $signerPin $device }
    Assert-TestReject 'Malformed data' { Unprotect-HpcOrder 'not-base64' $signerPin $device }
    Assert-TestReject 'Unsigned payload' { Unprotect-HpcOrder $header.Encrypted $signerPin $device }
    Assert-TestReject 'Oversized input' { Unprotect-HpcOrder ('A' * (1MB+1)) $signerPin $device }
    Assert-TestReject 'Oversized order' { Protect-HpcOrder @{Value=('A' * 481KB)} $public $signer }
    Assert-TestReject 'Non-object' { Protect-HpcOrder 'invalid' $public $signer }
    Assert-TestReject 'Wrong role' { Protect-HpcOrder $order $public $device }
    Assert-TestReject 'Expired recipient' { Protect-HpcOrder $order $expired $signer }
    Assert-TestReject 'CA recipient' { Protect-HpcOrder $order $ca $signer }
    Assert-TestReject 'TLS recipient' { Protect-HpcOrder $order $tls $signer }
    $bytes = [Convert]::FromBase64String($envelope)
    $bytes[-1] = $bytes[-1] -bxor 1
    Assert-TestReject 'Corrupt signature' { Unprotect-HpcOrder ([Convert]::ToBase64String($bytes)) $signerPin $device }
    Write-Output 'PASS real CMS, explicit recipient and sender, 20 invalid inputs rejected.'
} finally {
    foreach ($cert in $objects) { $cert.Dispose() }
    $directory.Delete($true)
}
