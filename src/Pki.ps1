# Operator only (PowerShell 7.4+). Share DER and profile parsing with Windows.
# Calling these helpers does not install a CA or alter the operator trust store.
. "$PSScriptRoot/guest/Trust.ps1"

function Initialize-LabCertificateMode {
    param($Context,[string]$Action)
    $state = $Context.Journal
    $requested = $Context['RequestedMode']
    if ($Action -eq 'CaTest') { $requested = 'Adcs' }
    $mode = $state['certificate_mode']
    if (!$mode) {
        # Existing pre-AD-CS installations must stay self-signed.
        if ($state['pki']) { throw 'PKI journal without certificate mode.' }
        $mode = 'SelfSigned'
        if ($state.phase -eq 'domain' -and $Action -in 'Install','All','CaTest' -and $requested) {
            $mode = $requested
        }
        if ($state.phase -in 'joining','domain' -and $Action -notin 'Install','All','CaTest') {
            return # Leave phase validation to the requested workflow.
        }
        $state.certificate_mode = $mode
        if ($mode -eq 'Adcs') {
            $state.pki = @{pin=''; root_der=''; issued=@{}; requests=@{}; probeState='unused'}
        }
        Save-LabJournal $Context
    }
    if ($mode -notin 'SelfSigned','Adcs' -or ($requested -and $mode -ne $requested)) {
        throw 'Certificate mode is locked for this lab. Use a fresh deployment for another mode.'
    }
    if ($mode -ne 'Adcs') {
        if ($state['pki']) { throw 'Unexpected PKI journal.' }
        return
    }
    $pki = $state.pki
    if ($Action -eq 'CaTest' -and $pki.probeState -eq 'unused') {
        # Reserve the probe before the first CA side effect or trust deployment.
        $pki.probeState = 'started'
        Save-LabJournal $Context
    }
    if ($Action -ne 'CaTest' -and $pki.probeState -notin 'unused','complete') {
        throw 'Resume CaTest before installing HPC.'
    }
    if ($Context['Issuer']) { return } # Nested All/Install calls in the same process.
    if (!$pki.pin -and ($pki.root_der -or $state.phase -ne 'domain' -or $pki.issued.Count)) {
        throw 'Missing CA binding. Do not initialize a replacement CA.'
    }
    $operation = if ($pki.pin) { 'CaCheck' } else { 'CaInstall' }
    $config = Get-PhaseConfig $Context DC01 $operation ad
    $result = Invoke-GuestCommand $Context DC01 $config
    $issuer = ConvertFrom-LabPublicDer $result.der
    try {
        Assert-LabAnchorProfile -Root $issuer -Pin $result.thumbprint -ExpectedName "HPC8364-$($Context.Lab.lab_id)"
        if ($pki.pin -and ($pki.pin -ne $issuer.Thumbprint -or $pki.root_der -cne $result.der)) {
            throw 'Lab CA changed. Stop and investigate.'
        }
        # The authenticated ARM path and pinned VM IDs establish first use.
        # Compare the entire certificate thereafter. SHA1 is only the Windows store key.
        $pki.pin = $issuer.Thumbprint
        $pki.root_der = $result.der
        Save-LabJournal $Context
        Write-LabEvent $Context DC01 $operation @{ca_sha256=$issuer.GetCertHashString('SHA256')}
        $Context.Issuer = $issuer
    } catch { $issuer.Dispose(); throw }
    Sync-LabTrust $Context
}

function Sync-LabTrust {
    param($Context)
    $pki = $Context.Journal.pki
    $crl = Invoke-GuestCommand $Context DC01 (Get-PhaseConfig $Context DC01 CaCrl ad)
    if (!$crl.der -or $crl.thumbprint -ne $pki.pin) { throw 'Incorrect CRL source.' }
    $number = $null
    foreach ($node in 'HN01','CN01','CN02') {
        $config = Get-PhaseConfig $Context $node TrustCa ad
        $config.ca_der = $pki.root_der
        $config.crl_der = $crl.der
        $result = Invoke-GuestCommand $Context $node $config
        if ($result.ready -isnot [bool] -or !$result.ready -or $result.thumbprint -ne $pki.pin -or
            $null -eq $result.crl_number -or [long]$result.crl_number -lt 0 -or
            ($null -ne $number -and $number -ne [long]$result.crl_number)) {
            throw "Trust distribution failed on $node."
        }
        $number = [long]$result.crl_number
        Write-LabEvent $Context $node TrustCa @{issuer=$pki.pin; crl_number=$result.crl_number}
    }
}

# Offline controller verifies key, signature and path to this exact private root.
# Windows separately requires the current signed CRL and an explicit chain verdict.
# https://learn.microsoft.com/dotnet/api/system.security.cryptography.x509certificates.x509chainpolicy.trustmode
function Assert-IssuedLabCertificate {
    param($Certificate,$Issuer)
    Assert-LabCertificateProfile -Certificate $Certificate -Issuer $Issuer
    Assert-LabCdp -Certificate $Certificate -Root $Issuer
    $chain = [Security.Cryptography.X509Certificates.X509Chain]::new()
    try {
        $chain.ChainPolicy.TrustMode = 'CustomRootTrust'
        $null = $chain.ChainPolicy.CustomTrustStore.Add($Issuer)
        $chain.ChainPolicy.DisableCertificateDownloads = $true
        $chain.ChainPolicy.RevocationMode = 'NoCheck'
        if (!$chain.Build($Certificate) -or $chain.ChainElements.Count -ne 2 -or
            !$Issuer.Equals($chain.ChainElements[1].Certificate)) { throw 'Invalid HPC signature or chain.' }
    } finally { $chain.Dispose() }
}

# PKCS#8 span overloads need a small bridge on PowerShell 7.4 / .NET 8.
# https://learn.microsoft.com/dotnet/api/system.security.cryptography.asymmetricalgorithm.exportencryptedpkcs8privatekey
function Initialize-LabRequestCrypto {
    if ('HpcLab.RequestKey' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Security.Cryptography;
namespace HpcLab {
    public static class RequestKey {
        public static byte[] Export(RSA key, string password) {
            var pbe = new PbeParameters(PbeEncryptionAlgorithm.Aes256Cbc, HashAlgorithmName.SHA256, 150000);
            return key.ExportEncryptedPkcs8PrivateKey(password, pbe);
        }
        public static void Import(RSA key, string password, byte[] bytes) {
            key.ImportEncryptedPkcs8PrivateKey(password, bytes, out int read);
            if (read != bytes.Length) throw new CryptographicException("Extra request key data.");
        }
    }
}
'@
}

function Get-AdcsLabGeneration {
    param($Context,[ValidateSet('probe','v1','v2')]$Generation,[switch]$Create)
    $state = $Context.Journal
    $pki = $state.pki
    $keyFile = Join-Path $Context.Directory "$Generation.key"
    $file = Join-Path $Context.Directory "$Generation.pfx"
    $password = $Context.Credentials.pfx_password
    $issuer = $Context.Issuer
    $known = $pki.issued[$Generation]
    if ($known) {
        if ($Generation -ne 'probe' -and ($state.certs[$Generation] -ne $known.thumbprint -or
            (Get-LabCertificateThumbprint -Path $file -Password $password -Issuer $issuer) -ne $known.thumbprint)) {
            throw 'Issued PFX and saved certificate do not match.'
        }
        if (Test-Path -LiteralPath $keyFile) { Remove-Item -LiteralPath $keyFile -Force }
        return $known.thumbprint
    }
    if (!$Create -or $state.certs[$Generation]) { throw 'Missing certificate issue receipt.' }
    Initialize-LabRequestCrypto
    $rsa = [Security.Cryptography.RSA]::Create(2048)
    $leaf = $null
    try {
        # A lost ARM response must reuse the exact same signed CSR.
        if (Test-Path -LiteralPath $keyFile) {
            [HpcLab.RequestKey]::Import($rsa,$password,[IO.File]::ReadAllBytes($keyFile))
        } else {
            if ($pki.requests[$Generation] -or (Test-Path -LiteralPath $file)) { throw 'Missing original request key.' }
            Write-LabKeyFile -Destination $keyFile -Bytes ([HpcLab.RequestKey]::Export($rsa,$password))
        }
        $csr = (New-LabHpcRequest -Rsa $rsa).CreateSigningRequest()
        $digest = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($csr))
        if ($pki.requests[$Generation] -and $pki.requests[$Generation] -cne $digest) { throw 'Changed CSR on retry.' }
        if ($digest -in $pki.requests.Values -and !$pki.requests[$Generation]) { throw 'Reused key.' }
        $pki.requests[$Generation] = $digest
        Save-LabJournal $Context
        $config = Get-PhaseConfig $Context DC01 CaIssue $Generation
        $config.generation = $Generation
        $config.csr = [Convert]::ToBase64String($csr)
        $reply = Invoke-GuestCommand $Context DC01 $config
        $leaf = ConvertFrom-LabPublicDer $reply.der
        Assert-IssuedLabCertificate -Certificate $leaf -Issuer $issuer
        if ($reply.thumbprint -ne $leaf.Thumbprint -or [int]$reply.request_id -le 0 -or
            [Convert]::ToBase64String($leaf.GetPublicKey()) -cne [Convert]::ToBase64String($rsa.ExportRSAPublicKey())) {
            throw 'Issued certificate does not match request or receipt.'
        }
        foreach ($other in $pki.issued.Values) {
            if ($other.request_id -eq $reply.request_id -or $other.thumbprint -eq $leaf.Thumbprint) { throw 'Duplicate CA receipt.' }
        }
        if ($Generation -ne 'probe') {
            if (!(Test-Path -LiteralPath $file)) {
                Write-LabKeyFile -Destination $file -Bytes (Export-LabPfx $leaf $rsa $password)
            }
            if ((Get-LabCertificateThumbprint -Path $file -Password $password -Issuer $issuer) -ne $leaf.Thumbprint) {
                throw 'Mismatched issued PFX.'
            }
            $state.certs[$Generation] = $leaf.Thumbprint
        }
        $pki.issued[$Generation] = @{
            request_id=[int]$reply.request_id; thumbprint=$leaf.Thumbprint; der=$reply.der; revoked=$false
        }
        Save-LabJournal $Context
        Remove-Item -LiteralPath $keyFile -Force
        Write-LabEvent $Context DC01 CaIssue @{
            generation=$Generation; request_id=$reply.request_id; thumbprint=$leaf.Thumbprint; serial=$leaf.SerialNumber
        }
        return $leaf.Thumbprint
    } finally {
        if ($leaf) { $leaf.Dispose() }
        $rsa.Dispose()
    }
}

function Confirm-LabPublicLeaf {
    param($Context,[ValidateSet('probe','v1')]$Generation,[switch]$Revoked)
    $record = $Context.Journal.pki.issued[$Generation]
    $action = if ($Revoked) { 'CheckRevoked' } else { 'CheckIssued' }
    foreach ($node in 'HN01','CN01','CN02') {
        $config = Get-PhaseConfig $Context $node $action $Generation
        if ($Revoked) {
            $config.revoked_der = $record.der
            $config.revoke_thumbprint = $record.thumbprint
        } else {
            $config.issued_der = $record.der
            $config.issued_thumbprint = $record.thumbprint
        }
        $result = Invoke-GuestCommand $Context $node $config
        if ($result.ready -isnot [bool] -or !$result.ready -or $result.thumbprint -ne $record.thumbprint) {
            throw "$action failed on $node."
        }
        Write-LabEvent $Context $node $action @{generation=$Generation; thumbprint=$record.thumbprint; ready=$true}
    }
}

function Revoke-LabGeneration {
    param($Context,[ValidateSet('probe','v1')]$Generation)
    $state = $Context.Journal
    if (($Generation -eq 'v1' -and $state.phase -ne 'retiring') -or
        ($Generation -eq 'probe' -and $state.pki.probeState -ne 'revoking')) { throw 'Unsafe revocation phase.' }
    $record = $state.pki.issued[$Generation]
    if (!$record.revoked) {
        $config = Get-PhaseConfig $Context DC01 CaRevoke $Generation
        $config.generation = $Generation
        $config.revoke_thumbprint = $record.thumbprint
        $result = Invoke-GuestCommand $Context DC01 $config
        if ($result.revoked -isnot [bool] -or !$result.revoked -or $result.thumbprint -ne $record.thumbprint -or
            $result.request_id -ne $record.request_id) { throw 'CA revocation receipt mismatch.' }
        $record.revoked = $true
        Save-LabJournal $Context
        Write-LabEvent $Context DC01 CaRevoke @{generation=$Generation; request_id=$record.request_id; thumbprint=$record.thumbprint}
    }
    Sync-LabTrust $Context
    Confirm-LabPublicLeaf $Context $Generation -Revoked
}

function Invoke-LabCaProbe {
    param($Context)
    $pki = $Context.Journal.pki
    if ($pki.probeState -eq 'complete') { Confirm-LabPublicLeaf $Context probe -Revoked; return }
    if ($pki.probeState -eq 'started') {
        $null = Get-AdcsLabGeneration $Context probe -Create
        Confirm-LabPublicLeaf $Context probe
        # A retry after CA revocation must never demand a positive verdict again.
        $pki.probeState = 'revoking'
        Save-LabJournal $Context
    }
    Revoke-LabGeneration $Context probe
    $pki.probeState = 'complete'
    Save-LabJournal $Context
}
