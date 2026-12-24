# Operator only (PowerShell 7.4+). Share DER and profile parsing with Windows.
# Calling these helpers does not install a CA or alter the operator trust store.
. "$PSScriptRoot/guest/Trust.ps1"

function Test-LabWorkgroupCa($Lab) {
    if ($Lab.private_ips -is [Collections.IDictionary]) { return $Lab.private_ips.Contains('CA01') }
    return $null -ne $Lab.private_ips.PSObject.Properties['CA01']
}

function Confirm-LabPkiDirectory($Context) {
    if ($Context.CaNode -ne 'CA01') { return }
    $config = Get-PhaseConfig $Context DC01 PkiAudit ad
    $result = Invoke-GuestCommand $Context DC01 $config
    if ($result.publications -isnot [long] -and $result.publications -isnot [int] -or $result.publications -ne 0) {
        throw 'Unexpected directory PKI inventory.'
    }
    Write-LabEvent $Context DC01 PkiAudit @{publications=0}
}

function Initialize-LabCertificateMode {
    param($Context,[string]$Action,[switch]$PrepareOnly)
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
    $Context.CaNode = if (Test-LabWorkgroupCa $Context.Lab) { 'CA01' } else { 'DC01' }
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
    if (!$pki.pin) { Confirm-LabPkiDirectory $Context }
    if (!$pki.pin -and $Context['SeparateCa']) {
        if ($pki['installAttempted']) { throw 'Unconfirmed CA setup. Inspect CA01 without adopting a partial installation.' }
        $pki.installAttempted = $true
        Save-LabJournal $Context
    }
    $operation = if ($pki.pin) { 'CaCheck' } else { 'CaInstall' }
    $config = Get-PhaseConfig $Context $Context.CaNode $operation ad
    $result = Invoke-GuestCommand $Context $Context.CaNode $config
    Confirm-LabPkiDirectory $Context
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
        Write-LabEvent $Context $Context.CaNode $operation @{ca_sha256=$issuer.GetCertHashString('SHA256')}
        $Context.Issuer = $issuer
    } catch { $issuer.Dispose(); throw }
    if ($operation -eq 'CaInstall' -and $Context.CaNode -eq 'CA01') {
        $check = Invoke-GuestCommand $Context CA01 (Get-PhaseConfig $Context CA01 CaCheck ad)
        if ($check.thumbprint -cne $pki.pin -or $check.der -cne $pki.root_der) { throw 'CA pin readback failed.' }
        Write-LabEvent $Context CA01 CaCheck @{ca_sha256=$issuer.GetCertHashString('SHA256')}
    }
    if (!$PrepareOnly) { Sync-LabTrust $Context }
}

function Sync-LabTrust {
    param($Context,[switch]$PassThru)
    $pki = $Context.Journal.pki
    $crl = Invoke-GuestCommand $Context $Context.CaNode (Get-PhaseConfig $Context $Context.CaNode CaCrl ad)
    Confirm-LabPkiDirectory $Context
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
    if ($PassThru -and $pki.Contains('crlNumber') -and $number -lt $pki.crlNumber) {
        throw 'Cluster CRL number regressed.'
    }
    $pki.crlNumber = $number
    Save-LabJournal $Context
    # Run 09 sends the identical signed bytes to CL01 outside the HPC node loop.
    if ($PassThru) { return $crl.der }
}

# Offline controller verifies key, signature and path to this exact private root.
# Windows separately requires the current signed CRL and an explicit chain verdict.
# https://learn.microsoft.com/dotnet/api/system.security.cryptography.x509certificates.x509chainpolicy.trustmode
function Assert-IssuedLabCertificate {
    param($Certificate,$Issuer,[switch]$LocalCrl)
    Assert-LabCertificateProfile -Certificate $Certificate -Issuer $Issuer -LocalCrl:$LocalCrl
    if (!$LocalCrl -or !(Test-LabLocalCrlLeaf $Certificate $Issuer)) {
        Assert-LabCdp -Certificate $Certificate -Root $Issuer
    }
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

function Assert-LabClientGeneration($Context,[string]$Stage) {
    $state = $Context.Journal
    $pki = $state.pki
    if ($state.phase -cne 'v1' -or $state.certificate_mode -cne 'Adcs' -or
        $Context.CaNode -cne 'CA01' -or $Context.Lab.private_ips.CL01 -cne '10.77.0.20' -or
        $Context['LocalCrl'] -isnot [bool] -or !$Context.LocalCrl -or
        $pki.probeState -cne 'complete' -or !$pki.issued['probe'] -or !$pki.issued.probe.revoked -or
        $pki['clientProbeState'] -cne $Stage -or $state.certs['clientprobe']) {
        throw 'The separate client probe requires a completed 07B probe and active v1 on run 09.'
    }
}

function Get-AdcsLabGeneration {
    param($Context,[ValidateSet('probe','clientprobe','v1','v2','v3')]$Generation,[switch]$Create)
    $state = $Context.Journal
    $pki = $state.pki
    if ($Generation -eq 'clientprobe') { Assert-LabClientGeneration $Context started }
    if ($Generation -eq 'v3' -and (!$Context['SeparateCa'] -or $pki.probeState -ne 'complete' -or
        !$pki.issued['probe'] -or $pki.issued.probe.revoked -ne $true)) {
        throw 'CA rotation requires a verified revoked probe.'
    }
    $keyFile = Join-Path $Context.Directory "$Generation.key"
    $file = Join-Path $Context.Directory "$Generation.pfx"
    $password = $Context.Credentials.pfx_password
    $issuer = $Context.Issuer
    $known = $pki.issued[$Generation]
    if ($known) {
        if ($Generation -notin 'probe','clientprobe' -and ($state.certs[$Generation] -ne $known.thumbprint -or
            (Get-LabCertificateThumbprint -Path $file -Password $password -Issuer $issuer -LocalCrl:([bool]$Context['LocalCrl'])) -ne $known.thumbprint)) {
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
        $config = Get-PhaseConfig $Context $Context.CaNode CaIssue $Generation
        $config.generation = $Generation
        $config.csr = [Convert]::ToBase64String($csr)
        $reply = Invoke-GuestCommand $Context $Context.CaNode $config
        $leaf = ConvertFrom-LabPublicDer $reply.der
        Assert-IssuedLabCertificate -Certificate $leaf -Issuer $issuer -LocalCrl:([bool]$Context['LocalCrl'])
        if ($reply.thumbprint -ne $leaf.Thumbprint -or [int]$reply.request_id -le 0 -or
            [Convert]::ToBase64String($leaf.GetPublicKey()) -cne [Convert]::ToBase64String($rsa.ExportRSAPublicKey())) {
            throw 'Issued certificate does not match request or receipt.'
        }
        foreach ($other in $pki.issued.Values) {
            if ($other.request_id -eq $reply.request_id -or $other.thumbprint -eq $leaf.Thumbprint) { throw 'Duplicate CA receipt.' }
        }
        if ($Generation -notin 'probe','clientprobe') {
            if (!(Test-Path -LiteralPath $file)) {
                Write-LabKeyFile -Destination $file -Bytes (Export-LabPfx $leaf $rsa $password)
            }
            if ((Get-LabCertificateThumbprint -Path $file -Password $password -Issuer $issuer -LocalCrl:([bool]$Context['LocalCrl'])) -ne $leaf.Thumbprint) {
                throw 'Mismatched issued PFX.'
            }
            $state.certs[$Generation] = $leaf.Thumbprint
        }
        $pki.issued[$Generation] = @{
            request_id=[int]$reply.request_id; thumbprint=$leaf.Thumbprint; der=$reply.der; revoked=$false
        }
        Save-LabJournal $Context
        Remove-Item -LiteralPath $keyFile -Force
        Write-LabEvent $Context $Context.CaNode CaIssue @{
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
    param($Context,[ValidateSet('probe','clientprobe','v1')]$Generation)
    $state = $Context.Journal
    if ($Generation -eq 'clientprobe') { Assert-LabClientGeneration $Context revoking }
    if (($Generation -eq 'v1' -and $state.phase -ne 'retiring') -or
        ($Generation -eq 'probe' -and $state.pki.probeState -ne 'revoking')) { throw 'Unsafe revocation phase.' }
    $record = $state.pki.issued[$Generation]
    if (!$record.revoked) {
        $config = Get-PhaseConfig $Context $Context.CaNode CaRevoke $Generation
        $config.generation = $Generation
        $config.revoke_thumbprint = $record.thumbprint
        $result = Invoke-GuestCommand $Context $Context.CaNode $config
        if ($result.revoked -isnot [bool] -or !$result.revoked -or $result.thumbprint -ne $record.thumbprint -or
            $result.request_id -ne $record.request_id) { throw 'CA revocation receipt mismatch.' }
        $record.revoked = $true
        Save-LabJournal $Context
        Write-LabEvent $Context $Context.CaNode CaRevoke @{generation=$Generation; request_id=$record.request_id; thumbprint=$record.thumbprint}
    }
    # The client workflow updates all four trust stores from a single CaCrl result.
    if ($Generation -eq 'clientprobe') { return }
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
        $pki.beforeRevocation = $pki.crlNumber
        $pki.probeState = 'revoking'
        Save-LabJournal $Context
    }
    Revoke-LabGeneration $Context probe
    if ($pki.Contains('beforeRevocation') -and $pki.crlNumber -le $pki.beforeRevocation) {
        throw 'Expected a newer CRL after probe revocation.'
    }
    $pki.probeState = 'complete'
    Save-LabJournal $Context
}

# The main controller lock covers both journals. Only preparation may overlap
# installation. Its guest commands are restricted to CA01 and DC01 audits.
function Open-LabCaContext($Context) {
    $main = $Context.Journal
    if (!(Test-LabWorkgroupCa $Context.Lab) -or $main.certificate_mode -ne 'SelfSigned' -or $main['pki']) {
        throw 'Expected a self-signed cluster with a separate workgroup CA.'
    }
    $path = Join-Path $Context.Directory 'ca'
    $null = [IO.Directory]::CreateDirectory($path)
    foreach ($name in 'pending.json','state.new') {
        if (Test-Path -LiteralPath "$path/$name") { throw "Reconcile ca/$name first." }
    }
    $binding = @('lab','machines','subscription','group','identity','sql')
    if (Test-Path -LiteralPath "$path/state.json") {
        $state = Get-Content -Raw -LiteralPath "$path/state.json" | ConvertFrom-Json -AsHashtable
        foreach ($field in $binding) {
            if (!$main[$field] -or $state[$field] -cne $main[$field]) { throw 'Foreign CA journal.' }
        }
        if ($state.phase -ne 'domain' -or $state.certificate_mode -ne 'Adcs' -or !$state['pki']) {
            throw 'Invalid CA journal.'
        }
    } else {
        $state = @{phase='domain';certs=@{}}
        foreach ($field in $binding) {
            if (!$main[$field]) { throw 'Missing CA deployment binding.' }
            $state[$field] = $main[$field]
        }
    }
    return @{
        LocalCrl=[bool]$Context['LocalCrl']
        Directory=$path; Journal=$state; SeparateCa=$true; Lab=$Context.Lab; HeadClientId=''
        Credentials=@{pfx_password=$Context.Credentials.pfx_password}
    }
}

function Invoke-LabCaPreparation($Ca) {
    $Ca.PreparingCa = $true
    try {
        Initialize-LabCertificateMode $Ca CaTest -PrepareOnly
        # Diagnose issuance early, without installing trust on any cluster node.
        if ($Ca.Journal.pki.probeState -eq 'started') {
            $null = Get-AdcsLabGeneration $Ca probe -Create
        }
        Write-LabEvent $Ca CA01 CaPreparation @{ready=$true}
    } catch {
        Write-LabEvent $Ca CA01 CaPreparation @{ready=$false; errorType=$_.Exception.GetType().Name}
        throw
    } finally { if ($Ca['Issuer']) { $Ca.Issuer.Dispose() } }
}

function Start-LabCaPreparation($Context) {
    $ca = Open-LabCaContext $Context
    Start-ThreadJob -ArgumentList $PSScriptRoot,$ca -ScriptBlock {
        param($Source,$Ca)
        Set-StrictMode -Version Latest
        $ErrorActionPreference = 'Stop'
        . "$Source/Azure.ps1"
        . "$Source/Certificates.ps1"
        . "$Source/Workflow.ps1"
        Invoke-LabCaPreparation $Ca
    }
}

function Complete-LabCaPreparation($Job) {
    try {
        $null = Wait-Job -Job $Job
        Receive-Job -Job $Job -ErrorAction Stop
        if ($Job.State -ne 'Completed') { throw 'CA preparation interrupted.' }
        Write-Host 'CA preparation completed. Member trust and revocation still require CaTest.'
    } catch {
        Write-Warning "Optional CA preparation failed. Review ca/state.json and ca/evidence.jsonl. $($_.Exception.Message)"
    } finally { Remove-Job -Job $Job }
}
