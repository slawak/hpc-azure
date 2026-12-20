#requires -Version 7.4
using namespace System.Security.Cryptography
using namespace System.Security.Cryptography.X509Certificates
# Integration through the real workflow, CSR, signature, PFX and journal.
# Replace ARM, Windows and the AD CS service. No network or machine store changes.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../src/Certificates.ps1"
. "$PSScriptRoot/../src/Azure.ps1"
. "$PSScriptRoot/../src/Workflow.ps1"
. "$PSScriptRoot/../src/guest/RequestPolicy.ps1"

function Assert-Test($Ok,$Message) { if (!$Ok) { throw $Message } }
function Expect-Error($Block,$Pattern) {
    try { & $Block } catch { if ($_.Exception.Message -like $Pattern) { return }; throw }
    throw "Expected $Pattern"
}

$folder = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$null = New-Item -ItemType Directory -Path $folder
$lab = @{
    lab_id='hpc-12345678'; sql_admin='operator'; sql_private_ip='10.77.1.10'; head_principal_id='head'
    domain_fqdn='hpc.test'; domain_netbios='HPCLAB'; admin_user='labadmin'; private_ips=@{CA01='10.77.0.5'}
    sql_fqdn='lab.database.windows.net'; subscription_id=[guid]::NewGuid().ToString()
}
$sentinel = [guid]::NewGuid().ToString()
$ctx = @{
    Directory=$folder; Lab=$lab; Transport=@{}; HeadClientId=''; Credentials=@{pfx_password=$sentinel}
    Journal=@{ phase='domain'; done=@(); certs=@{}; recipients=@{}; restart=@{}; drained=$false }
}
$now = [datetimeoffset]::UtcNow
$hash = [HashAlgorithmName]::SHA256
$padding = [RSASignaturePadding]::Pkcs1
$caKey = [RSA]::Create(3072)
$caName = "HPC8364-$($lab.lab_id)"
$rootReq = [CertificateRequest]::new("CN=$caName",$caKey,$hash,$padding)
$rootReq.CertificateExtensions.Add([X509BasicConstraintsExtension]::new($true,$false,0,$true))
$rootReq.CertificateExtensions.Add([X509KeyUsageExtension]::new(6,$true))
$rootReq.CertificateExtensions.Add([X509SubjectKeyIdentifierExtension]::new($rootReq.PublicKey,$false))
$mockRoot = $rootReq.CreateSelfSigned($now.AddHours(-2),$now.AddYears(2))
$publicCa = [Convert]::ToBase64String($mockRoot.RawData)
$crls = [CertificateRevocationListBuilder]::new()
$cdp = "file:///C:/ProgramData/Hpc8364Lab/pki/$caName.crl"
$issued = @{}
$events = [Collections.Generic.List[string]]::new()
$mock = @{lose='probe'; failedCheck=''; crl=1; badSignature=$false; restarts=0; stage=0}

function Test-LocalCrlProfile {
    $key = [RSA]::Create(2048)
    try {
        foreach ($variant in 'exact','wrongAki','noncriticalUsage','foreignCdp','extra','ca') {
            $request = New-LabHpcRequest $key
            $bc = $request.CertificateExtensions | Where-Object { $_.Oid.Value -eq '2.5.29.19' }
            $null = $request.CertificateExtensions.Remove($bc)
            $request.CertificateExtensions.Add([X509SubjectKeyIdentifierExtension]::new($request.PublicKey,$false))
            $aki = [byte[]](@(48,22,128,20) + $mockRoot.Extensions['2.5.29.14'].RawData[2..21])
            if ($variant -eq 'wrongAki') { $aki[4] = $aki[4] -bxor 1 }
            $request.CertificateExtensions.Add([X509Extension]::new('2.5.29.35',$aki,$false))
            if ($variant -eq 'noncriticalUsage') { $request.CertificateExtensions[0].Critical=$false }
            if ($variant -eq 'ca') {
                $request.CertificateExtensions.Add([X509BasicConstraintsExtension]::new($true,$false,0,$true))
            }
            if ($variant -eq 'extra') {
                $request.CertificateExtensions.Add([X509Extension]::new('1.2.3.4',[byte[]](5,0),$false))
            }
            if ($variant -eq 'foreignCdp') {
                $request.CertificateExtensions.Add([CertificateRevocationListBuilder]::BuildCrlDistributionPointExtension(
                    [string[]]@('http://example.invalid/blocked.crl'),$false))
            }
            $cert = $request.Create($mockRoot,$now.AddMinutes(-1),$now.AddDays(10),[byte[]](5,7))
            try {
                Expect-Error { Assert-IssuedLabCertificate $cert $mockRoot } '*'
                if ($variant -eq 'exact') {
                    Assert-IssuedLabCertificate $cert $mockRoot -LocalCrl
                    $bytes = $cert.RawData
                    $bytes[-1] = $bytes[-1] -bxor 1
                    $bad = [X509Certificate2]::new($bytes)
                    try { Expect-Error { Assert-IssuedLabCertificate $bad $mockRoot -LocalCrl } '*signature*' }
                    finally { $bad.Dispose() }
                } else {
                    Expect-Error { Assert-IssuedLabCertificate $cert $mockRoot -LocalCrl } '*'
                }
            } finally { $cert.Dispose() }
        }
        'PASS exact standalone leaf, strict default, issuer identifier, key usage, CDP and signature guards'
    } finally { $key.Dispose() }
}

function Invoke-GuestCommand($Context,$Node,$Config,$Values=@{}) {
    $action = $Config.action
    $events.Add("$Node/$action")
    $source = New-GuestSource $Config
    $errors = $null
    $null = [Management.Automation.Language.Parser]::ParseInput($source,[ref]$null,[ref]$errors)
    Assert-Test (!$errors) "Invalid composed $action script $errors"
    Assert-Test (!$source.Contains($sentinel) -and !$Values.Count) 'Secret in PKI action'
    if ($action -eq 'PkiAudit') {
        Assert-Test ($Node -eq 'DC01') 'Directory check must stay on the DC'
        return @{publications=$mock.publications}
    }
    Assert-Test (($action -like 'Ca*') -eq ($Node -eq 'CA01')) 'PKI command on wrong VM'
    if ($action -ne 'CaInstall') { Assert-Test ($Config.ca_thumbprint -eq $mockRoot.Thumbprint) 'Wrong CA pin' }
    switch ($action) {
        { $_ -in 'CaInstall','CaCheck' } {
            Assert-Test ($source.Contains('function Invoke-LabAuthority')) 'Missing authority'
            return @{der=$publicCa;thumbprint=$mockRoot.Thumbprint}
        }
        'CaCrl' {
            $bytes = $crls.Build($mockRoot,[bigint]$mock.crl,$now.AddDays(7),$hash,$padding,$now.AddMinutes(-1))
            return @{der=[Convert]::ToBase64String($bytes);thumbprint=$mockRoot.Thumbprint}
        }
        'TrustCa' {
            $number = [bigint]0
            $null = [CertificateRevocationListBuilder]::Load([Convert]::FromBase64String($Config.crl_der),[ref]$number)
            Assert-Test ($Config.ca_der -ceq $publicCa -and $number -eq $mock.crl) 'Bad trust update'
            return @{thumbprint=$mockRoot.Thumbprint;ready=$true;crl_number=[int]$number}
        }
        'CaIssue' {
            Assert-Test ($source.Contains('function Invoke-LabIssue') -and $source.Contains('function Assert-LabHpcCsr')) 'Policy missing'
            Assert-LabHpcCsr -Csr $Config.csr
            $g = $Config.generation
            if (!$issued[$g]) {
                $req = [CertificateRequest]::LoadSigningRequest([Convert]::FromBase64String($Config.csr),$hash,
                    [CertificateRequestLoadOptions]::UnsafeLoadCertificateExtensions,$padding)
                $req.CertificateExtensions.Add([CertificateRevocationListBuilder]::BuildCrlDistributionPointExtension(
                    [string[]]@($cdp),$false))
                $id = $issued.Count + 1
                $cert = $req.Create($mockRoot,$now.AddMinutes(-5),$now.AddDays(59),[byte[]](42,$id))
                $issued[$g] = @{leaf=$cert;request=$Config.csr;id=$id;revoked=$false}
            }
            $row = $issued[$g]
            Assert-Test ($row.request -ceq $Config.csr) 'CSR changed during retry'
            if ($mock.lose -eq $g) { $mock.lose=''; throw 'Lost issue response' }
            $raw = $row.leaf.RawData
            if ($mock.badSignature) { $raw[-1] = $raw[-1] -bxor 1 }
            return @{request_id=$row.id;der=[Convert]::ToBase64String($raw);thumbprint=$row.leaf.Thumbprint}
        }
        'CaRevoke' {
            $row = $issued[$Config.generation]
            Assert-Test (!$row.revoked -and $Config.generation -in 'probe','v1' -and
                $row.leaf.Thumbprint -eq $Config.revoke_thumbprint) 'Bad revocation target'
            $crls.AddEntry($row.leaf)
            $row.revoked=$true
            $mock.crl++
            return @{request_id=$row.id;thumbprint=$row.leaf.Thumbprint;revoked=$true}
        }
        { $_ -in 'CheckIssued','CheckRevoked' } {
            $revoked = $action -eq 'CheckRevoked'
            $der = if ($revoked) { $Config.revoked_der } else { $Config.issued_der }
            $leaf = ConvertFrom-LabPublicDer $der
            try {
                Assert-IssuedLabCertificate $leaf $Context.Issuer
                $rows = @($issued.Values | Where-Object { $_.leaf.Thumbprint -eq $leaf.Thumbprint })
                Assert-Test ($rows.Count -eq 1 -and $rows[0].revoked -eq $revoked) 'Wrong certificate state'
                if ($mock.failedCheck -eq "$Node/$action") { throw 'Windows verdict unavailable' }
                return @{thumbprint=$leaf.Thumbprint;ready=$true}
            } finally { $leaf.Dispose() }
        }
        default { throw "Unexpected action $action" }
    }
}

# The ordinary workflow tests exercise secret transport, HPC jobs and SQL.
# Here the non-PKI boundary records ordering and inspects encrypted PFXs.
function Invoke-LabStep {
    param($Context,$Node,$Action,$Generation,$Old,[switch]$Once)
    $id = "$Node/$Action/$Generation"
    if ($Once -and $id -in $Context.Journal.done) { return }
    $events.Add($id)
    $cfg = Get-PhaseConfig $Context $Node $Action $Generation $Old
    if ($mock['interrupt'] -eq $id) { throw 'Interrupted binding change' }
    if ($Action -eq 'Stage') {
        if ($Context.Journal.certificate_mode -eq 'SelfSigned' -and $Generation -ne 'v3') {
            Assert-Test (!$cfg['ca_thumbprint'] -and !$Context['Issuer']) 'CA leaked into self-signed staging'
            return
        }
        $program = New-GuestSource $cfg
        Assert-Test ($program.Contains('function Assert-LabPkiChain') -and $Node -ne 'DC01') 'Missing guest chain check'
        $base = if ($Generation -eq 'v3') { "$folder/ca" } else { $folder }
        $thumb = Get-LabCertificateThumbprint "$base/$Generation.pfx" $sentinel -Issuer $Context.Issuer
        Assert-Test ($thumb -eq $issued[$Generation].leaf.Thumbprint -and
            $cfg.ca_thumbprint -eq $mockRoot.Thumbprint -and !$issued[$Generation].revoked) 'Incorrect staged PFX'
        $mock.stage++
    }
    if ($Once) { $Context.Journal.done += $id; Save-LabJournal $Context }
}
function Restart-LabVM($Context,$Node) { $mock.restarts++ }
function Invoke-Reopened($Action,$Mode='') {
    if ($ctx['Issuer']) { $ctx.Issuer.Dispose(); $ctx.Remove('Issuer') }
    $ctx.Journal = Get-Content -Raw "$folder/state.json" | ConvertFrom-Json -AsHashtable
    $ctx.RequestedMode = $Mode
    Invoke-LabWorkflow $ctx $Action
}

try {
    Test-LocalCrlProfile
    Save-LabJournal $ctx
    $mock.publications=1
    Expect-Error { Invoke-Reopened CaTest } '*directory PKI inventory*'
    Assert-Test ($events -notcontains 'CA01/CaInstall') 'CA installation after AD publication'
    $mock.publications=0
    Expect-Error { Invoke-Reopened CaTest } '*Lost issue*'
    Assert-Test ($events.IndexOf('HN01/SqlProbe/ad') -ge 0 -and
        $events.IndexOf('HN01/SqlProbe/ad') -lt $events.IndexOf('DC01/PkiAudit')) 'SQL must precede CA'
    Assert-Test ($events.IndexOf('DC01/PkiAudit') -ge 0 -and
        $events.IndexOf('DC01/PkiAudit') -lt $events.IndexOf('CA01/CaInstall') -and
        $events.LastIndexOf('DC01/PkiAudit') -gt $events.IndexOf('CA01/CaCrl')) 'Missing directory audit'
    Assert-Test ((Test-Path "$folder/probe.key") -and !(Test-Path "$folder/probe.pfx")) 'Missing retry key'
    Expect-Error { Invoke-Reopened Install } '*CaTest*'
    $mock.failedCheck = 'CN02/CheckRevoked'
    Expect-Error { Invoke-Reopened CaTest } '*verdict unavailable*'
    Assert-Test ($ctx.Journal.pki.probeState -eq 'revoking' -and $issued.probe.revoked) 'Unsafe retry checkpoint'
    $mock.failedCheck = ''
    Invoke-Reopened CaTest
    Invoke-Reopened CaTest
    Assert-Test ($ctx.Journal.pki.probeState -eq 'complete' -and $issued.Count -eq 1 -and
        !(Test-Path "$folder/probe.*") -and @($events | Where-Object { $_ -match '/CheckIssued$' }).Count -eq 3) 'Probe repeated'
    Expect-Error { Invoke-Reopened Install SelfSigned } '*mode is locked*'
    $ctx.Journal.pki.root_der = 'different'
    Save-LabJournal $ctx
    Expect-Error { Invoke-Reopened Install } '*CA changed*'
    $ctx.Journal.pki.root_der = $publicCa
    Save-LabJournal $ctx
    $mock.badSignature=$true
    Expect-Error { Invoke-Reopened Install } '*Invalid HPC signature*'
    Assert-Test (!(Test-Path "$folder/v1.pfx")) 'Invalid signature staged'
    $mock.badSignature=$false
    Invoke-Reopened Install
    Expect-Error { Invoke-Reopened CaTest } '*before Install*'
    Invoke-Reopened Rotate
    Invoke-Reopened Rollback
    Assert-Test ($ctx.Journal.phase -eq 'v1' -and !$issued.v1.revoked -and !$issued.v2.revoked) 'Unsafe rollback'
    Invoke-Reopened Rotate
    $mock.failedCheck = 'CN01/CheckRevoked'
    Expect-Error { Invoke-Reopened Retire } '*verdict unavailable*'
    Assert-Test ((Test-Path "$folder/v1.pfx") -and $ctx.Journal.phase -eq 'retiring') 'Missing retirement gate'
    Expect-Error { Invoke-Reopened Rollback } '*retained v1*'
    $mock.failedCheck = ''
    Invoke-Reopened Retire
    Invoke-Reopened Test
    Invoke-Reopened All Adcs
    Assert-Test ($issued.Count -eq 3 -and $issued.v1.revoked -and !$issued.v2.revoked -and $ctx.Journal.phase -eq 'done' -and
        !(Test-Path "$folder/v1.pfx") -and !(Test-Path "$folder/*.key") -and (Test-Path "$folder/v2.pfx") -and
        $mock.stage -eq 12 -and $mock.restarts -eq 9) 'Incomplete rotation'
    foreach ($file in 'evidence.jsonl','state.json') {
        Assert-Test (!(Get-Content -Raw "$folder/$file").Contains($sentinel)) 'Secret in evidence or state'
    }
    # A fresh Install/All can choose AD CS without opting into the preflight probe.
    $ctx.Issuer.Dispose()
    $ctx.Remove('Issuer')
    $ctx.Journal = @{phase='domain';certs=@{}}
    $ctx.RequestedMode = 'Adcs'
    $events.Clear()
    Initialize-LabCertificateMode $ctx All
    Assert-Test ($ctx.Journal.pki.probeState -eq 'unused' -and $events -contains 'CA01/CaInstall' -and
        $events -notcontains 'CA01/CaIssue') 'Unexpected mandatory probe'
    # Fresh self-signed cluster, with an independent, retryable CA experiment.
    $ctx.Issuer.Dispose()
    $ctx.Remove('Issuer')
    foreach ($row in $issued.Values) { $row.leaf.Dispose() }
    $issued.Clear()
    $crls = [CertificateRevocationListBuilder]::new()
    $ctx.Journal = @{
        lab=$lab.lab_id; machines='fixture'; subscription=$lab.subscription_id; group='rg-test'
        identity='head'; sql=$lab.sql_fqdn; phase='v2'; certificate_mode='SelfSigned'
        certs=@{v1='1'*40}; done=@(); restart=@{}; drained=$false
    }
    Remove-Item "$folder/v2.pfx"
    $null = Get-LabGeneration $ctx v2 -Create
    Save-LabJournal $ctx
    $events.Clear()
    Expect-Error { Invoke-Reopened RotateCa } '*Finish CaTest*'
    $mock.lose='probe'
    Expect-Error { Invoke-LabCaPreparation (Open-LabCaContext $ctx) } '*Lost issue*'
    Assert-Test (!$ctx.Journal['pki'] -and $events -notcontains 'HN01/TrustCa') 'Background work changed member trust'
    Invoke-Reopened Test
    Invoke-LabCaPreparation (Open-LabCaContext $ctx)
    Assert-Test ($issued.Count -eq 1 -and $events -notcontains 'CN01/TrustCa') 'Repeated background submission'
    $mock.failedCheck='CN02/CheckRevoked'
    Expect-Error { Invoke-Reopened CaTest } '*verdict unavailable*'
    Expect-Error { Invoke-Reopened RotateCa } '*Finish CaTest*'
    Invoke-Reopened Test
    $mock.failedCheck=''
    Invoke-Reopened CaTest
    Assert-Test ($ctx.Journal.phase -eq 'v2' -and $issued.probe.revoked) 'Probe disturbed v2'
    $mock.lose='v3'
    Expect-Error { Invoke-Reopened RotateCa } '*Lost issue*'
    Assert-Test ($ctx.Journal.phase -eq 'v2' -and $events -notcontains 'HN01/Drain/v2') 'Drained before issuance'
    $mock.interrupt='CN02/Switch/v3'
    Expect-Error { Invoke-Reopened RotateCa } '*Interrupted binding*'
    Assert-Test ($ctx.Journal.phase -eq 'rotatingCa' -and $ctx.Journal.drained) 'Lost partial CA switch'
    $mock.interrupt=''
    Invoke-Reopened RotateCa
    Invoke-Reopened Test
    Assert-Test ($ctx.Journal.phase -eq 'v3' -and $events -contains 'HN01/Job/v3' -and
        $events -notcontains 'HN01/Setup/v3' -and $issued.Count -eq 2) 'Missing CA migration proof'
    $events.Clear()
    Invoke-Reopened RollbackCa
    Assert-Test ($ctx.Journal.phase -eq 'v2' -and $events -contains 'HN01/Job/v2' -and
        $events -notcontains 'CA01/CaCheck') 'Rollback depended on CA'
    Invoke-Reopened RotateCa
    Assert-Test ($issued.Count -eq 2 -and $ctx.Journal.phase -eq 'v3') 'Duplicate v3 issuance'
    Write-Host 'PASS independent CA preparation, self-signed v2, gated v3, retry and CA-independent rollback'
    Write-Host 'PASS AD CS workflow, real signed PKCS#10, PFX, CRLs, probe, retry, CA pin, signature, rollback and retirement'
} finally {
    if ($ctx['Issuer']) { $ctx.Issuer.Dispose() }
    foreach ($row in $issued.Values) { $row.leaf.Dispose() }
    $mockRoot.Dispose()
    $caKey.Dispose()
    Remove-Item -LiteralPath $folder -Recurse -Force
}
