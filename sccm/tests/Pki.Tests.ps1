#requires -Version 7.4
# No network or persistent trust changes. Only the test process trusts its ephemeral CA.
using namespace System.Security.Cryptography
using namespace System.Security.Cryptography.X509Certificates
using namespace System.Security.Cryptography.Pkcs
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../Management/Hpc.Pki.ps1"

$cluster = [pscustomobject]@{
    Name='HPC01'; Head='HN01'; Domain='cluster.example.org'
    Computes=@(1..8 | ForEach-Object { 'CN{0:D2}' -f $_ })
    MinDays=14; RootSha256=@(); IssuerSha256=@()
}
$dir = [IO.Directory]::CreateTempSubdirectory('HpcPkiTest').FullName
$script:rejected = 0
function Reject([scriptblock]$Body,[string]$Expected) {
    try { $null = & $Body }
    catch {
        if ($_.Exception.Message -notmatch $Expected) { throw }
        $script:rejected++
        return
    }
    throw "Accepted an invalid input. Expected $Expected"
}
function Assert-Generation($Generation,$Source,$Trust) {
    if ($Generation.Name -cne $cluster.Name -or $Generation.Source -cne $Source -or
        $Generation.Trust -cne $Trust -or $Generation.Id -cnotmatch '^[0-9a-f]{32}$' -or
        ($Generation | Out-String) -match '(?im)^(Pfx|Password)\s*:') {
        throw 'Invalid result or secrets visible in standard formatting.'
    }
    if ($Source -eq 'ExistingStore') {
        if ($Generation.Pfx -or $Generation.Password) { throw 'Existing store leaked key data.' }
        return
    }
    $bag = [X509Certificate2Collection]::new()
    try {
        $password = [Net.NetworkCredential]::new('', $Generation.Password).Password
        Assert-HpcInputPfx $Generation.Pfx $password
        $bag.Import($Generation.Pfx,$password,[X509KeyStorageFlags]::EphemeralKeySet)
        if ($bag.Count -ne 1 -or !$bag[0].HasPrivateKey -or
            $bag[0].Thumbprint -cne $Generation.Thumbprint -or
            (Get-HpcLeafSha256 $bag[0]) -cne $Generation.LeafSha256) {
            throw 'Unexpected transport PFX.'
        }
    } finally { foreach ($cert in $bag) { $cert.Dispose() } }
}

# The production chain gate stays online. Replace it here only for certificates
# issued by a throwaway offline CA without CDP/OCSP infrastructure.
function Assert-HpcIssuerChain($Certificate,$Cluster,$ExtraStore) {
    $chain = [X509Chain]::new()
    try {
        $chain.ChainPolicy.TrustMode = 'CustomRootTrust'
        $null = $chain.ChainPolicy.CustomTrustStore.Add($script:root)
        $chain.ChainPolicy.RevocationMode = 'NoCheck'
        $chain.ChainPolicy.DisableCertificateDownloads = $true
        if (!$chain.Build($Certificate) -or $chain.ChainElements.Count -ne 2) { throw 'Test issuer mismatch.' }
        if ((Get-HpcLeafSha256 $chain.ChainElements[1].Certificate) -notin $Cluster.IssuerSha256) {
            throw 'Test issuer pin mismatch.'
        }
        if ($ExtraStore) { $script:extraCount = @($ExtraStore).Count }
    } finally { $chain.Dispose() }
}

function Issue-TestCertificate($Path) {
    $csr = [CertificateRequest]::LoadSigningRequest([IO.File]::ReadAllBytes($Path),
        'SHA256','UnsafeLoadCertificateExtensions',[RSASignaturePadding]::Pkcs1)
    $csr.Create($script:root,[DateTimeOffset]::UtcNow.AddMinutes(-1),
        [DateTimeOffset]::UtcNow.AddDays(40),[RandomNumberGenerator]::GetBytes(16))
}

$script:submitCount = 0
$script:extraCount = 0
function Invoke-HpcCertReq([string[]]$Arguments) {
    if ($Arguments[1] -ne '-q' -or $Arguments[2] -ne '-binary' -or
        $Arguments[3] -ne '-config' -or $Arguments[4] -ne 'ca01.example.org\Site CA') {
        throw 'Invalid certreq options.'
    }
    if ($Arguments[0] -eq '-submit' -and $Arguments[6] -eq 'CertificateTemplate:HPCTLS') {
        $script:submitCount++
        $script:submitted = $Arguments[7]
        return # Pending
    }
    if ($Arguments[0] -ne '-retrieve' -or $Arguments[5] -ne '12') { throw 'Bad retrieval.' }
    $reply = Issue-TestCertificate $script:submitted
    try { [IO.File]::WriteAllBytes($Arguments[-1],$reply.RawData) } finally { $reply.Dispose() }
}

$secrets = [Collections.Generic.List[object]]::new()
$caKey = [RSA]::Create(2048)
try {
    $caRequest = [CertificateRequest]::new('CN=EphemeralTestCA',$caKey,'SHA256',[RSASignaturePadding]::Pkcs1)
    $caRequest.CertificateExtensions.Add([X509BasicConstraintsExtension]::new($true,$false,0,$true))
    $caRequest.CertificateExtensions.Add([X509KeyUsageExtension]::new('KeyCertSign,CrlSign',$true))
    $script:root = $caRequest.CreateSelfSigned([DateTimeOffset]::UtcNow.AddDays(-1),[DateTimeOffset]::UtcNow.AddYears(1))
    $cluster.RootSha256 = $cluster.IssuerSha256 = @((Get-HpcLeafSha256 $script:root))

    $self = New-HpcSelfSignedCertificate -Cluster $cluster
    $secrets.Add($self)
    Assert-Generation $self SelfSigned SelfSigned
    $next = New-HpcSelfSignedCertificate -Cluster $cluster
    $secrets.Add($next)
    if ($next.Thumbprint -eq $self.Thumbprint -or $next.Id -eq $self.Id) { throw 'Repeated generation.' }
    $store = Register-HpcExistingCertificate $cluster $self.Thumbprint $self.LeafSha256 SelfSigned
    Assert-Generation $store ExistingStore SelfSigned
    Reject { New-HpcSelfSignedCertificate $cluster -ValidityDays 2 } 'validity'
    $wrong = $cluster.PSObject.Copy()
    $wrong.Computes = @('CN01','CN02')
    $bad = $cluster.PSObject.Copy()
    $bad.Computes = @('CN01','HN01')
    Reject { New-HpcSelfSignedCertificate $bad } 'duplicate'
    Reject { Register-HpcExistingCertificate $cluster $self.Thumbprint 'abc' SelfSigned } 'LeafSha256'

    $pfx = "$dir/test.p12"
    [IO.File]::WriteAllBytes($pfx,$self.Pfx)
    $external = Import-HpcExternalCertificate $cluster $pfx $self.Password SelfSigned $self.LeafSha256
    $secrets.Add($external)
    Assert-Generation $external ExternalPfx SelfSigned
    if ($external.Thumbprint -cne $self.Thumbprint) { throw 'Wrong imported leaf.' }
    Reject { Import-HpcExternalCertificate $cluster $pfx $self.Password SelfSigned $next.LeafSha256 } 'Unapproved'
    Reject { Import-HpcExternalCertificate $cluster $pfx $next.Password SelfSigned $self.LeafSha256 } 'integrity'
    Reject { Import-HpcExternalCertificate $wrong $pfx $self.Password SelfSigned $self.LeafSha256 } 'DNS'
    Reject { Import-HpcExternalCertificate $cluster $pfx $self.Password CA $self.LeafSha256 } 'issuer'
    $plain = [Net.NetworkCredential]::new('', $self.Password).Password
    $contents = [Pkcs12SafeContents]::new()
    $pbe = [PbeParameters]::new('Aes256Cbc','SHA256',10000)
    foreach ($n in 1,2) { $null = $contents.AddShroudedKey($caKey,$plain,$pbe) }
    $builder = [Pkcs12Builder]::new()
    $builder.AddSafeContentsUnencrypted($contents)
    $builder.SealWithMac($plain,'SHA256',10000)
    Reject { Assert-HpcInputPfx $builder.Encode() $plain } 'Exactly one'
    'PASS self-signed 1+8, external PFX, store reference, pin, SAN, expiry, password and bag checks'

    $path = "$dir/hpc.csr"
    $csrArgs = @{Cluster=$cluster; RequestPath=$path; KeyPassword=$self.Password}
    $new = New-HpcCertificateRequest @csrArgs
    if ($new.RequestSha256 -ne (Get-FileHash $path).Hash) { throw 'Request hash mismatch.' }
    Reject { New-HpcCertificateRequest @csrArgs } 'fresh request'
    $leaf = Issue-TestCertificate $path
    $out = "$dir/result.cer"
    [IO.File]::WriteAllBytes($out,$leaf.RawData)
    $pin = Get-HpcLeafSha256 $leaf
    $response = Complete-HpcCertificateRequest @csrArgs -CertificatePath $out -ExpectedLeafSha256 $pin
    $secrets.Add($response)
    Assert-Generation $response ExternalCSR CA
    $externalPfx = "$dir/ca.pfx"
    [IO.File]::WriteAllBytes($externalPfx,$response.Pfx)
    $fromCA = Import-HpcExternalCertificate $cluster $externalPfx $response.Password CA $pin
    $secrets.Add($fromCA)
    Assert-Generation $fromCA ExternalPfx CA
    [IO.File]::WriteAllText($out,$leaf.ExportCertificatePem())
    $pubCA = [X509Certificate2]::new($script:root.RawData)
    $extra = [X509Certificate2Collection]::new($pubCA)
    [IO.File]::WriteAllBytes("$dir/issuers.p7b",$extra.Export('Pkcs7'))
    $fromPem = Complete-HpcCertificateRequest @csrArgs -CertificatePath $out -ExpectedLeafSha256 $pin -ChainPath "$dir/issuers.p7b"
    $secrets.Add($fromPem)
    Assert-Generation $fromPem ExternalCSR CA
    if ($script:extraCount -ne 1) { throw 'Chain file not passed.' }
    Reject { Complete-HpcCertificateRequest @csrArgs -CertificatePath $out -ExpectedLeafSha256 $self.LeafSha256 } 'Unapproved'
    Reject { Complete-HpcCertificateRequest @csrArgs -CertificatePath $pfx -ExpectedLeafSha256 $self.LeafSha256 } 'public X.509'
    Reject { Complete-HpcCertificateRequest @csrArgs -CertificatePath $out -ExpectedLeafSha256 $pin -ChainPath $pfx } 'PKCS#7'
    Reject { Open-HpcRequestKey $wrong $path $self.Password } 'inventory'
    $another = New-HpcCertificateRequest -Cluster $cluster -RequestPath "$dir/other.csr" -KeyPassword $self.Password
    Reject { Complete-HpcCertificateRequest $cluster $another.RequestPath $self.Password $out $pin } 'does not match'
    'PASS real signed PKCS#10, encrypted PKCS#8, external CA response DER/PEM, PKCS#7 and key match'

    $requestArgs = @{
        Cluster=$cluster; RequestPath="$dir/ad.req"; CertificatePath="$dir/ad.cer"
        KeyPassword=$self.Password; CA='ca01.example.org\Site CA'
    }
    $noIssuer = $cluster.PSObject.Copy()
    $noIssuer.IssuerSha256 = @()
    $requestArgs.Cluster = $noIssuer
    Reject { Request-HpcCaCertificate @requestArgs -Template HPCTLS } 'Missing IssuerSha256'
    if ([IO.File]::Exists($requestArgs.RequestPath)) { throw 'Issued unapproved request.' }
    $requestArgs.Cluster = $cluster
    Reject { Request-HpcCaCertificate @requestArgs -Template HPCTLS } 'No certificate returned'
    Reject { Request-HpcCaCertificate @requestArgs -Template HPCTLS } 'already exists'
    $live = Request-HpcCaCertificate @requestArgs -RetrieveId 12
    $secrets.Add($live)
    Assert-Generation $live EnterpriseCA CA
    if ($script:submitCount -ne 1) { throw 'Repeated issuance.' }
    'PASS mock certreq with pending approval, replay rejection and later retrieval'
} finally {
    foreach ($g in $secrets) { Clear-HpcGenerationSecret $g }
    foreach ($var in 'root','pubCA','leaf') {
        $item = Get-Variable $var -Scope Script -ValueOnly -ErrorAction SilentlyContinue
        if ($item) { $item.Dispose() }
    }
    $caKey.Dispose()
    Remove-Item -Recurse -Force -LiteralPath $dir
}
if ($self.Password -or $self.Pfx) { throw 'Secret cleanup failed.' }
"PASS $script:rejected rejected cases. No live AD CS, online revocation or Windows key store."
