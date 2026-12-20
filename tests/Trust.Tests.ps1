#requires -Version 7.4
using namespace System.Security.Cryptography
using namespace System.Security.Cryptography.X509Certificates
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot/../src/guest/Trust.ps1"

function Expect-Failure([scriptblock]$Block,[string]$Pattern) {
    try { & $Block }
    catch {
        if ($_.Exception.Message -like $Pattern) { return }
        throw
    }
    throw "Expected failure matching '$Pattern'"
}

Initialize-LabCrlReader
$key = [RSA]::Create(3072)
$clientKey = [RSA]::Create(2048)
$name = 'HPC8364-lab-1234'
$hash = [HashAlgorithmName]::SHA256
$padding = [RSASignaturePadding]::Pkcs1
$request = [CertificateRequest]::new("CN=$name, DC=hpc, DC=test",$key,$hash,$padding)
$request.CertificateExtensions.Add([X509BasicConstraintsExtension]::new($true,$false,0,$true))
$request.CertificateExtensions.Add([X509KeyUsageExtension]::new(6,$true))
$request.CertificateExtensions.Add([X509SubjectKeyIdentifierExtension]::new($request.PublicKey,$false))
$now = [datetimeoffset]::UtcNow
$issuer = $request.CreateSelfSigned($now.AddHours(-2),$now.AddDays(10))
$pin = $issuer.Thumbprint
$der = [Convert]::ToBase64String($issuer.RawData)
$public = ConvertFrom-LabPublicDer $der
$csr = [CertificateRequest]::new('CN=HN01',$clientKey,$hash,$padding)
$csr.CertificateExtensions.Add([X509BasicConstraintsExtension]::new($false,$false,0,$true))
$cdps = [CertificateRevocationListBuilder]::BuildCrlDistributionPointExtension(
    [string[]]@("file:///C:/ProgramData/Hpc8364Lab/pki/$name.crl"),$false)
$csr.CertificateExtensions.Add($cdps)
$leaf = $csr.Create($issuer,$now.AddHours(-1),$now.AddDays(3),[byte[]](42,1))
$serial = $leaf.Thumbprint

Assert-LabCdp $leaf $public
# Run 05 AD CS emitted file://C:/... instead of the required file:///C:/...
$unexpected = [CertificateRevocationListBuilder]::BuildCrlDistributionPointExtension(
    [string[]]@("file://C:/ProgramData/Hpc8364Lab/pki/$name.crl"),$false)
Expect-Failure { Assert-LabCdp @{Extensions=@($unexpected)} $public } '*single local lab CDP*'
Expect-Failure { Assert-LabCdp $public $public } '*single local lab CDP*'
Expect-Failure { Assert-LabCdp $leaf $leaf } '*single local lab CDP*'
Assert-LabAnchorProfile $public $pin $name
Expect-Failure { Assert-LabAnchorProfile $issuer $pin $name } '*Unexpected lab CA*'
Expect-Failure { Assert-LabAnchorProfile $public ('a'*40) $name } '*Unexpected lab CA*'
Expect-Failure { Assert-LabAnchorProfile $public $pin 'HPC8364-other' } '*Unexpected lab CA*'
Expect-Failure { Assert-LabAnchorProfile $leaf $serial $name } '*Unexpected lab CA*'
Expect-Failure { ConvertFrom-LabPublicDer ([Convert]::ToBase64String($issuer.Export('Pfx'))) } '*Only public DER*'
Expect-Failure { ConvertFrom-LabPublicDer " $der" } '*Noncanonical*'

$builder = [CertificateRevocationListBuilder]::new()
$start = $now.AddMinutes(-5)
$end = $now.AddDays(1)
$first = $builder.Build($issuer,[bigint]1,$end,$hash,$padding,$start)
$builder.AddEntry($leaf)
$second = $builder.Build($issuer,[bigint]2,$end,$hash,$padding,$start)
$number = [bigint]0
$parsed = [CertificateRevocationListBuilder]::Load($second,[ref]$number)
if ($number -ne 2 -or !$parsed.RemoveEntry([byte[]](42,1))) { throw 'Broken signed CRL fixture.' }
Assert-LabCrlUpdate 1 1 $first $first
Assert-LabCrlUpdate 1 2 $first $second
Expect-Failure { Assert-LabCrlUpdate 2 1 $second $first } '*Stale*'
Expect-Failure { Assert-LabCrlUpdate 1 1 $first $second } '*conflicting*'

Assert-LabChainVerdict $true @($serial,$pin) $serial $pin @()
Assert-LabChainVerdict $false @($serial,$pin) $serial $pin @('Revoked') -ExpectRevoked
Expect-Failure { Assert-LabChainVerdict $true @($serial,$pin) $serial $pin @() -ExpectRevoked } '*explicitly*'
Expect-Failure { Assert-LabChainVerdict $false @($serial,$pin) $serial $pin @('RevocationStatusUnknown') -ExpectRevoked } '*explicitly*'
Expect-Failure { Assert-LabChainVerdict $false @($serial,$pin) $serial $pin @('OfflineRevocation') } '*active*'
Expect-Failure { Assert-LabChainVerdict $false @($serial,$pin) $serial $pin @('Revoked') } '*active*'
Expect-Failure { Assert-LabChainVerdict $true @($serial,'other') $serial $pin @() } '*direct chain*'
Expect-Failure { Assert-LabChainVerdict $true @($serial,'intermediate',$pin) $serial $pin @() } '*direct chain*'

# Independent cross-check of the two test lists. Only public data touches disk.
if ($IsLinux -and (Get-Command openssl -CommandType Application -ErrorAction SilentlyContinue)) {
    $directory = [IO.Directory]::CreateTempSubdirectory('hpc-crl-').FullName
    try {
        $caFile = Join-Path $directory 'ca.pem'
        $leafFile = Join-Path $directory 'leaf.pem'
        $crlFile = Join-Path $directory 'list.pem'
        [IO.File]::WriteAllText($caFile,$public.ExportCertificatePem())
        [IO.File]::WriteAllText($leafFile,$leaf.ExportCertificatePem())
        foreach ($index in 1,2) {
            $bytes = if ($index -eq 1) { $first } else { $second }
            [IO.File]::WriteAllText($crlFile,[PemEncoding]::WriteString('X509 CRL',[byte[]]$bytes))
            $out = & openssl verify -crl_check -trusted $caFile -CRLfile $crlFile $leafFile 2>&1
            if (($index -eq 1 -and $LASTEXITCODE -ne 0) -or
                ($index -eq 2 -and ($LASTEXITCODE -eq 0 -or "$out" -notmatch 'error 23 '))) {
                throw "Unexpected OpenSSL verdict on CRL $index. $out"
            }
        }
        'PASS OpenSSL accepts initial leaf and rejects revoked leaf with error 23'
    } finally { Remove-Item -LiteralPath $directory -Force -Recurse }
}

# No machine-store writes. On Windows run the actual CryptoAPI adapter against disposable DER.
if ($IsWindows) {
    Assert-LabTrustAnchor $public $pin $name
    if ((Read-LabCrl $first $public $leaf) -ne 1) { throw 'Initial CRL number failed.' }
    if ((Read-LabCrl $second $public $leaf -ExpectRevoked) -ne 2) { throw 'Revocation failed.' }
    Expect-Failure { Read-LabCrl $first $public $leaf -ExpectRevoked } '*Unexpected certificate status*'
    Expect-Failure { Read-LabCrl $second $public $leaf } '*Unexpected certificate status*'
    $expired = $builder.Build($issuer,[bigint]3,$now.AddMinutes(-1),$hash,$padding,$start)
    Expect-Failure { Read-LabCrl $expired $public } '*stale CRL*'
    $tampered = $second.Clone()
    $tampered[-1] = $tampered[-1] -bxor 1
    Expect-Failure { Read-LabCrl $tampered $public } '*Invalid issuer signature*'
    'PASS Windows CryptoAPI signature, freshness, CRL number and membership'
} else { 'SKIP crypt32.dll tests require Windows' }

# Simulate a missing local list on a machine that already trusts this exact root.
& {
    function Read-LabCrl { return 1 }
    function Get-LabCrlPath { return 'missing.crl' }
    function Test-Path($LiteralPath) { return $LiteralPath -eq "Cert:\LocalMachine\Root\$pin" }
    Expect-Failure { Install-LabTrust -Root $public -Crl $first } '*Missing CRL watermark*'
}

# Member dispatch tests. Replace store access, network discovery and native calls.
function Get-CimInstance {
    [pscustomobject]@{Domain='hpc.test';PartOfDomain=$true;DomainRole=$script:domainRole}
}
function Assert-LabTrustAnchor($Root,$Pin,$ExpectedName) {
    Assert-LabAnchorProfile $Root $Pin $ExpectedName
}
function Install-LabTrust($Root,[byte[]]$Crl) {
    if ($Root.HasPrivateKey -or $Crl.Length -ne $second.Length) { throw 'Wrong distribution data.' }
    return 2
}
function Assert-LabPkiChain($Certificate,$CaThumbprint,[switch]$ExpectRevoked) {
    if ($Certificate.HasPrivateKey -or $Certificate.Thumbprint -ne $serial -or
        $CaThumbprint -ne $pin -or $ExpectRevoked.IsPresent -ne $script:expectedStatus) {
        throw 'Incorrect leaf, pin or revocation expectation.'
    }
}
$script:domainRole = 3
$leafDer = [Convert]::ToBase64String($leaf.RawData)
$config = [pscustomobject]@{
    node='HN01';domain_fqdn='hpc.test';lab_id='lab-1234';ca_thumbprint=$pin;ca_der=$der
    crl_der=[Convert]::ToBase64String($second);revoked_der=$leafDer;revoke_thumbprint=$serial
    issued_der=$leafDer;issued_thumbprint=$serial
}
$original = $env:COMPUTERNAME
try {
    $env:COMPUTERNAME = 'HN01'
    $result = Invoke-LabTrust TrustCa $config
    if (!$result.ready -or $result.thumbprint -ne $pin -or $result.crl_number -ne 2) { throw 'Trust response.' }
    foreach ($action in 'CheckRevoked','CheckIssued') {
        $script:expectedStatus = $action -eq 'CheckRevoked'
        $result = Invoke-LabTrust $action $config
        if (!$result.ready -or $result.thumbprint -ne $serial) { throw 'Wrong probe response.' }
    }
    $config.revoke_thumbprint = $config.issued_thumbprint = $pin
    Expect-Failure { Invoke-LabTrust CheckRevoked $config } '*leaf pin mismatch*'
    Expect-Failure { Invoke-LabTrust CheckIssued $config } '*leaf pin mismatch*'
    $script:domainRole = 5
    Expect-Failure { Invoke-LabTrust TrustCa $config } '*member server*'
    $script:domainRole = 3
    $env:COMPUTERNAME = 'CN01'
    Expect-Failure { Invoke-LabTrust TrustCa $config } '*member server*'
} finally {
    $env:COMPUTERNAME = $original
    foreach ($item in $leaf,$public,$issuer,$key,$clientKey) { $item.Dispose() }
}
'PASS Trust CA profile, DER, signed CRL fixture, rollback, verdict policy, member routing'
