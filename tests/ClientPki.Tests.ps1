#requires -Version 7.4
using namespace System.Security.Cryptography
using namespace System.Security.Cryptography.X509Certificates
# Public-only issuance, publication and retry through the controller and guest
# adapter. Replace Azure, Windows stores/CryptoAPI and AD CS with local fixtures.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../src/Certificates.ps1"
. "$PSScriptRoot/../src/Workflow.ps1"
. "$PSScriptRoot/../src/ClientPki.ps1"
. "$PSScriptRoot/../src/guest/ClientTrust.ps1"
. "$PSScriptRoot/../src/guest/Issuance.ps1"

function Assert-Test($Ok,$Message) { if (!$Ok) { throw $Message } }
function Expect-Error($Block,$Pattern) {
    try { & $Block } catch { if ($_.Exception.Message -like $Pattern) { return }; throw }
    throw "Expected $Pattern"
}

$folder = [IO.Directory]::CreateTempSubdirectory()
$lab = @{
    lab_id='hpc-12345678'; sql_admin='operator'; sql_private_ip='10.77.1.10'; head_principal_id='head'
    domain_fqdn='hpc.test'; domain_netbios='HPCLAB'; admin_user='labadmin'
    private_ips=@{CA01='10.77.0.5';CL01='10.77.0.20'}; sql_fqdn='lab.database.windows.net'
}
$sentinel = [guid]::NewGuid().ToString()
$ctx = @{
    Directory=$folder.FullName; Lab=$lab; HeadClientId=''; Credentials=@{pfx_password=$sentinel}
    Journal=@{phase='domain';certs=@{}}; LocalCrl=$true
}
$now = [datetimeoffset]::UtcNow
$hash = [HashAlgorithmName]::SHA256
$padding = [RSASignaturePadding]::Pkcs1
$caKey = [RSA]::Create(3072)
$rootReq = [CertificateRequest]::new("CN=HPC8364-$($lab.lab_id)",$caKey,$hash,$padding)
$rootReq.CertificateExtensions.Add([X509BasicConstraintsExtension]::new($true,$false,0,$true))
$rootReq.CertificateExtensions.Add([X509KeyUsageExtension]::new(6,$true))
$rootReq.CertificateExtensions.Add([X509SubjectKeyIdentifierExtension]::new($rootReq.PublicKey,$false))
$ca = $rootReq.CreateSelfSigned($now.AddHours(-2),$now.AddYears(2))
$publicCa = [Convert]::ToBase64String($ca.RawData)
$crls = [CertificateRevocationListBuilder]::new()
$issued = @{}
$events = [Collections.Generic.List[string]]::new()
$mock = @{crl=1; lost=$true; stale=$false; unknown=$false; installed=$false; peers=@{}}
$watermark = Join-Path $folder.FullName 'cl01.crl'

function Invoke-GuestCommand($Context,$Node,$Config) {
    $events.Add("$Node/$($Config.action)")
    if ($Config.action -eq 'PkiAudit') {
        Assert-Test ($Node -eq 'DC01') 'Unexpected audit'
        return @{publications=0}
    }
    Assert-Test (($Config.action -like 'Ca*') -eq ($Node -eq 'CA01')) 'Wrong CA'
    switch ($Config.action) {
        { $_ -in 'CaInstall','CaCheck' } { return @{der=$publicCa;thumbprint=$ca.Thumbprint} }
        'CaCrl' {
            $bytes = $crls.Build($ca,[bigint]$mock.crl,$now.AddDays(7),$hash,$padding,$now.AddMinutes(-1))
            return @{der=[Convert]::ToBase64String($bytes);thumbprint=$ca.Thumbprint}
        }
        'TrustCa' {
            Assert-Test ($Node -in 'HN01','CN01','CN02') 'CL01 must not be a cluster node'
            $mock.peers[$Node] = $Config.crl_der
            return @{thumbprint=$ca.Thumbprint;ready=$true;crl_number=$mock.crl}
        }
        'CaIssue' {
            Assert-LabHpcCsr -Csr $Config.csr
            $g = $Config.generation
            Assert-Test (!$issued[$g]) 'Duplicate issue'
            $req = [CertificateRequest]::LoadSigningRequest([Convert]::FromBase64String($Config.csr),$hash,
                [CertificateRequestLoadOptions]::UnsafeLoadCertificateExtensions,$padding)
            # CA01 local CRL profile as in run 07B.
            $null = $req.CertificateExtensions.Remove(($req.CertificateExtensions | Where-Object { $_.Oid.Value -eq '2.5.29.19' }))
            $req.CertificateExtensions.Add([X509SubjectKeyIdentifierExtension]::new($req.PublicKey,$false))
            $aki = [byte[]](@(48,22,128,20) + $ca.Extensions['2.5.29.14'].RawData[2..21])
            $req.CertificateExtensions.Add([X509Extension]::new('2.5.29.35',$aki,$false))
            $id = $issued.Count + 1
            $cert = $req.Create($ca,$now.AddMinutes(-5),$now.AddDays(59),[byte[]](42,$id))
            $issued[$g] = @{leaf=$cert;id=$id;revoked=$false;csr=$Config.csr}
            return @{request_id=$id;der=[Convert]::ToBase64String($cert.RawData);thumbprint=$cert.Thumbprint}
        }
        'CaRevoke' {
            $row = $issued[$Config.generation]
            Assert-Test ($Config.generation -in 'probe','clientprobe' -and
                $row.leaf.Thumbprint -ceq $Config.revoke_thumbprint) 'Unexpected revocation target'
            if (!$row.revoked) {
                $crls.AddEntry($row.leaf)
                $row.revoked=$true
                if (!$mock.stale) { $mock.crl++ }
            }
            if ($mock.lost -and $Config.generation -eq 'clientprobe') {
                $mock.lost=$false
                throw 'Lost revoke response'
            }
            return @{request_id=$row.id;thumbprint=$row.leaf.Thumbprint;revoked=$true}
        }
        'CheckIssued' { return @{thumbprint=$Config.issued_thumbprint;ready=$true} }
        'CheckRevoked' { return @{thumbprint=$Config.revoke_thumbprint;ready=$true} }
        default { throw "Unexpected action $($Config.action)" }
    }
}

function Assert-PublicRequest($Config) {
    # Only match disallowed fields at JSON keys. A Base64 certificate may contain
    # the letters 'pfx' or 'csr'. Check the actual secret in every field value.
    $json = $Config | ConvertTo-Json -Compress -Depth 8
    $forbidden = '"[^"]*(?:password|pfx|csr)[^"]*"\s*:'
    Assert-Test (!$json.Contains($sentinel) -and $json -notmatch $forbidden) 'Secret in trust payload'
}
Assert-PublicRequest @{ca_der='pfxAcsrA'}
Expect-Error { Assert-PublicRequest @{nested=@{pfx_password='fixture'}} } '*Secret in trust*'
Expect-Error { Assert-PublicRequest @{leaf_der=$sentinel} } '*Secret in trust*'

function Invoke-ClientCommand($Context,$Node,$Action,$Fields) {
    Assert-Test ($Node -ceq 'CL01' -and $Action -cin 'ClientRoot','ClientProbe','ClientRevoked') 'Wrong client action'
    $config = Get-PhaseConfig $Context $Node $Action $Context.Journal.phase
    foreach ($field in $Fields.Keys) {
        Assert-Test ($field -cin 'ca_der','crl_der','crl_number','generation','leaf_der','leaf_thumbprint') 'Unexpected field'
        $config[$field] = $Fields[$field]
    }
    Assert-PublicRequest $config
    $json = $config | ConvertTo-Json -Compress
    $events.Add("$Node/$Action/$($Fields['generation'])")
    # These overrides exist only for this simulated guest call.
    function Assert-ClientTrustSystem {}
    function Get-CimInstance { return @{Domain='hpc.test'; PartOfDomain=$true; DomainRole=3} }
    function Get-Item { return ConvertFrom-LabPublicDer $publicCa }
    function Test-Path { return $mock.installed }
    function Get-LabCrlPath { return $watermark }
    function Assert-LabTrustAnchor($Root,$Pin,$ExpectedName) { Assert-LabAnchorProfile $Root $Pin $ExpectedName }
    function Read-LabCrl($Bytes,$Root) {
        $number = [bigint]0
        $null = [CertificateRevocationListBuilder]::Load([byte[]]$Bytes,[ref]$number)
        return [long]$number
    }
    function Install-LabTrust($Root,$Crl) {
        foreach ($peer in 'HN01','CN01','CN02') {
            Assert-Test ($mock.peers[$peer] -ceq [Convert]::ToBase64String($Crl)) 'Split CRL'
        }
        [IO.File]::WriteAllBytes($watermark,$Crl)
        return Read-LabCrl $Crl $Root
    }
    function Assert-LabPkiChain($Certificate,$CaThumbprint,[switch]$ExpectRevoked,[switch]$LocalCrl) {
        Assert-Test ($LocalCrl -and $CaThumbprint -eq $ca.Thumbprint) 'Unexpected chain policy'
        Assert-IssuedLabCertificate $Certificate $Context.Issuer -LocalCrl
        $row = $issued[$config.generation]
        $pins = @($Certificate.Thumbprint,$CaThumbprint)
        $status = @()
        if ($row.revoked) { $status = if ($mock.unknown) { 'RevocationStatusUnknown' } else { 'Revoked' } }
        Assert-LabChainVerdict (!$row.revoked) $pins $row.leaf.Thumbprint $ca.Thumbprint $status -ExpectRevoked:$ExpectRevoked
    }
    return Invoke-ClientTrust -Config ($json | ConvertFrom-Json)
}

function Test-ClientIssuePolicy {
    # Call the real CA guest up to (but never into) COM submission.
    function Get-LabCaInfo {
        return @{Directory=$ctx.Directory;Thumbprint=$ca.Thumbprint;Name="HPC8364-$($lab.lab_id)"}
    }
    $cfg = Get-PhaseConfig $ctx CA01 CaIssue clientprobe
    $cfg.generation = 'clientprobe'
    $cfg.csr = $issued.v1.csr
    $cfg.local_crl = $false
    Expect-Error { Invoke-LabIssue CaIssue $cfg } '*client probe topology*'
    $cfg.local_crl = $true
    foreach ($g in 'probe','v1') {
        $receipt = @{
            lab=$lab.lab_id;ca=$ca.Thumbprint;generation=$g;stage='issued'
            keyHash=Get-IssueDigest (Assert-LabHpcCsr -Csr $issued[$g].csr -PassThru)
        }
        Save-IssueReceipt (Join-Path $ctx.Directory "issue-$g.json") $receipt
    }
    Expect-Error { Invoke-LabIssue CaIssue $cfg } '*revoked 07B probe*'
    $path = Join-Path $ctx.Directory 'issue-probe.json'
    $receipt = Get-Content -Raw $path | ConvertFrom-Json
    $receipt.stage = 'revoked'
    Save-IssueReceipt $path $receipt
    Expect-Error { Invoke-LabIssue CaIssue $cfg } '*key reuse across generations*'
}

$beforeComputer = $env:COMPUTERNAME
try {
    $env:COMPUTERNAME = 'CL01'
    Initialize-LabCertificateMode $ctx CaTest
    Invoke-LabCaProbe $ctx
    $null = Get-AdcsLabGeneration $ctx v1 -Create
    Set-LabPhase $ctx v1
    Test-ClientIssuePolicy
    $ctx.LocalCrl = $false
    Expect-Error { Invoke-ClientPki $ctx } '*Client PKI requires*'
    $ctx.LocalCrl = $true
    Expect-Error { Get-AdcsLabGeneration $ctx clientprobe -Create } '*separate client probe*'
    $activeDer = $ctx.Journal.pki.issued.v1.der
    $ctx.Journal.pki.issued.v1.der = [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $ctx.Directory 'v1.pfx')))
    Expect-Error { Invoke-ClientPki $ctx } '*public DER*'
    $ctx.Journal.pki.issued.v1.der = $activeDer
    Assert-Test (!($events -like 'CL01/*')) 'Private material sent to CL01'
    $mock.stale = $true
    Expect-Error { Invoke-ClientPki $ctx } '*Lost revoke response*'
    $ctx.Journal = Get-Content -Raw (Join-Path $ctx.Directory state.json) | ConvertFrom-Json -AsHashtable
    $pki = $ctx.Journal.pki
    Assert-Test ($pki.clientProbeState -eq 'revoking' -and !$pki.issued.clientprobe.revoked) 'Retry state lost'
    $goodPin = $pki.issued.clientprobe.thumbprint
    $pki.issued.clientprobe.thumbprint = $ctx.Journal.certs.v1
    Expect-Error { Invoke-ClientPki $ctx } '*unsafe client probe*'
    $pki.issued.clientprobe.thumbprint = $goodPin
    Expect-Error { Invoke-ClientPki $ctx } '*newer CRL*'
    $mock.crl++
    $mock.unknown = $true
    Expect-Error { Invoke-ClientPki $ctx } '*explicitly reject*'
    $mock.unknown = $false
    $mock.installed = $true
    Expect-Error { Invoke-ClientPki $ctx } '*installed HPC certificate*'
    $mock.installed = $false
    Invoke-ClientPki $ctx
    Invoke-ClientPki $ctx
    $null = Get-AdcsLabGeneration $ctx v2 -Create
    Set-LabPhase $ctx v2
    $mock.crl++
    Invoke-ClientPki $ctx
    Assert-Test ($pki.clientProbeState -eq 'complete' -and $pki.issued.clientprobe.revoked -and
        $pki.probeState -eq 'complete' -and $pki.issued.probe.revoked -and $pki.crlNumber -eq $mock.crl) 'Incomplete PKI'
    Assert-Test ($issued.Count -eq 4 -and !$issued.v1.revoked -and !$issued.v2.revoked -and
        !$ctx.Journal.certs['clientprobe'] -and !(Get-ChildItem $ctx.Directory -Filter 'clientprobe.*')) 'Probe key/role leak'
    Assert-Test (@($events -ceq 'CL01/ClientProbe/clientprobe').Count -eq 1 -and
        @($events -ceq 'CL01/ClientProbe/v1').Count -eq 2 -and $events[-1] -ceq 'CL01/ClientProbe/v2') 'Bad retry order'
    $mock.crl--
    Expect-Error { Invoke-ClientPki $ctx } '*CRL number regressed*'
    Write-Host 'PASS client PKI public-only probe, issuer binding, revocation retries, four-host CRL and v1/v2 replay'
} finally {
    $env:COMPUTERNAME = $beforeComputer
    if ($ctx['Issuer']) { $ctx.Issuer.Dispose() }
    foreach ($item in $issued.Values) { $item.leaf.Dispose() }
    $ca.Dispose()
    $caKey.Dispose()
    $folder.Delete($true)
}
