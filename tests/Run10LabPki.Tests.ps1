#requires -Version 7.4
using namespace System.Security.Cryptography
using namespace System.Security.Cryptography.X509Certificates
# No machine trust, no external issuer, no ARM. Exercise the exact request,
# signing, CRL and policy checks with a temporary in-memory test root.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../mcm/agent/Workflow.ps1"
. "$PSScriptRoot/../sccm/ConfigMgr/Rollout.ps1"
. "$PSScriptRoot/../sccm/Management/Hpc.Pki.ps1"
. "$PSScriptRoot/../run10/LabCaEngine.ps1"
. "$PSScriptRoot/../run10/LabPki.ps1"
. "$PSScriptRoot/../run10/Schedule.ps1"
function Expect-Failure($Body,$Reason) {
    try { $null=& $Body } catch { if ($_.Exception.Message -notmatch $Reason) { throw };return }
    throw "Expected blocked case $Reason."
}
$run='4'*32
$dir=[IO.Directory]::CreateTempSubdirectory('Run10Pki').FullName
$cluster=Read-HpcJson "$PSScriptRoot/../sccm/examples/Cluster.json"
$issuerKey=[RSA]::Create(3072)
$ca=[CertificateRequest]::new("CN=HPC10-$run",$issuerKey,'SHA256',[RSASignaturePadding]::Pkcs1)
$ca.CertificateExtensions.Add([X509BasicConstraintsExtension]::new($true,$true,0,$true))
$ca.CertificateExtensions.Add([X509KeyUsageExtension]::new('KeyCertSign,CrlSign',$true))
$ca.CertificateExtensions.Add([X509SubjectKeyIdentifierExtension]::new($ca.PublicKey,$false))
$testIssuer=$ca.CreateSelfSigned([datetimeoffset]::UtcNow.AddMinutes(-10),[datetimeoffset]::UtcNow.AddDays(90))
$pin=Get-Run10PublicDigest $testIssuer.RawData
$cluster.IssuerSha256=$cluster.RootSha256=@($pin)
$ctx=@{Manifest=@{run10=$true;runId=$run};Results=$dir}
$inputsBySlot=@{}
function Write-LocalHpcFile($Path,$Content) { [IO.File]::WriteAllText($Path,$Content) }
function Invoke-McmRemote($Context,$Node,$Action,$Payload) {
    if ($Action -ceq 'Run10Authority' -and $Node -ceq 'CA01') {
        if ($Payload.Mode -eq 'Initialize') { return @{ready=$true;Der=[Convert]::ToBase64String($testIssuer.RawData)} }
        if ($Payload.Mode -eq 'Submit') { $inputsBySlot[$Payload.Generation]=$Payload }
        $reply=Invoke-Run10Signing $dir $testIssuer $run $Payload
        $json=@{node=$Node;action=$Action;id=$run;data=$reply}|ConvertTo-Json -Compress -Depth 6
        if ([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json)).Length -gt 3850) { throw 'Oversized reply.' }
        return $reply
    }
    if ($Action -ceq 'Run10Enrollment' -and $Node -ceq 'OPS01') {
        switch ($Payload.Mode) {
            Request {
                $key=[RSA]::Create(2048)
                try { $csr=(New-HpcPkiRequest $cluster $key).CreateSigningRequest() } finally { $key.Dispose() }
                return @{ready=$true;Generation=$Payload.Generation;Csr=[Convert]::ToBase64String($csr);RequestSha256=Get-Run10PublicDigest $csr}
            }
            Receive {
                $leaf=[X509Certificate2]::new([Convert]::FromBase64String($Payload.Der))
                try {
                    $cdp=[CertificateRevocationListBuilder]::BuildCrlDistributionPointExtension([string[]]@("http://10.77.0.5/$run.crl"))
                    Assert-HpcDnsNames $leaf.Extensions['2.5.29.17'].RawData $cluster
                    if ([Convert]::ToBase64String($leaf.Extensions['2.5.29.31'].RawData) -cne [Convert]::ToBase64String($cdp.RawData) -or
                        !$leaf.Extensions['2.5.29.19'].Critical -or $leaf.Extensions['2.5.29.19'].CertificateAuthority -or
                        $leaf.Extensions['2.5.29.37'].EnhancedKeyUsages.Count -ne 2) { throw 'Wrong HPC leaf profile.' }
                    $chain=[X509Chain]::new()
                    try {
                        $chain.ChainPolicy.TrustMode='CustomRootTrust'
                        $null=$chain.ChainPolicy.CustomTrustStore.Add($testIssuer)
                        $chain.ChainPolicy.RevocationMode='NoCheck' # Offline signature-only test, CRL checked separately.
                        $chain.ChainPolicy.DisableCertificateDownloads=$true
                        if (!$chain.Build($leaf)) { throw 'Untrusted test signature.' }
                    } finally { $chain.Dispose() }
                    return @{ready=$true;Generation=$Payload.Generation;Leaf=$Payload.Leaf;CFileSha256='f'*64}
                } finally { $leaf.Dispose() }
            }
            Preinstall {
                $cipher='g'*2100
                $start=$Payload.Offset*2000
                return @{ready=$true;Offset=$Payload.Offset;Length=$cipher.Length
                    Digest=Get-Run10PublicDigest ([Text.Encoding]::ASCII.GetBytes($cipher))
                    Block=$cipher.Substring($start,[math]::Min(2000,($cipher.Length-$start)))}
            }
        }
    }
    if ($Action -ceq 'Run10Trust' -and $Node -cin 'CL01','OPS01','CN01','CN02','HN01') {
        switch ($Payload.Mode) {
            Initialize { return @{ready=$true;Node=$Node;RootSha256=$pin;RecipientDer=[Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes($Node))} }
            Verify { return @{ready=$true;Node=$Node;CrlSha256=$Payload.CrlSha256;Revoked=$Payload.Serial;WrongSan=$true
                Valid=Get-Run10PublicDigest ([Convert]::FromBase64String($Payload.ValidDer))} }
            Preinstall {
                if ($Node -cin 'CL01','OPS01' -or $Payload.Envelope.Length -ne 2100) { throw 'Bad E handoff.' }
                return @{ready=$true;Node=$Node;Leaf=$Payload.Leaf}
            }
        }
    }
    throw 'Unexpected route.'
}
try {
    $release=@{Id='1'*32;Cluster=$cluster.Name;Build='6.3.8364.0';Setup=@{Revision='1'*64}
        Management=@{Revision='2'*64};Operations=@{Revision='3'*64}}
    $self=New-HpcSelfSignedCertificate -Cluster $cluster
    try { $plan=New-HpcPlan $cluster $release Install $self -Hours 6 } finally { Clear-HpcGenerationSecret $self }
    $original=$plan.Generation.LeafSha256
    $reply=Get-Run10PlanReply $plan ('b'*64)
    if ($reply.Steps -ne 16 -or $reply.Leaf -cne $original.ToLowerInvariant() -or
        $plan.Generation.LeafSha256 -cne $original -or $reply.Expires -ne $plan.Expires) { throw 'Wrong plan representation.' }
    $plan.Generation.LeafSha256='G'*64
    Expect-Failure { Get-Run10PlanReply $plan ('b'*64) } 'leaf'
    $plan.Generation.LeafSha256='f'*63
    Expect-Failure { Get-Run10PlanReply $plan ('b'*64) } 'leaf'
    Write-HpcOnce "$dir/Client.json" @{Client='CL01'}
    $journal=Get-Run10PublicationPath $dir Client
    if ([IO.File]::Exists($journal) -or [IO.Path]::GetFileName($journal) -cne 'ClientPublication.json') {
        throw 'Publication collides with pre-existing profile.'
    }
    $policy=Initialize-Run10LabPki $ctx ('b'*40) ('c'*64)
    if ($policy.Recipients.Count -ne 3 -or $policy.RootSha256[0] -cne $pin -or $policy.IssuerSha256[0] -cne $pin -or
        $inputsBySlot.Count -ne 5 -or ((Get-Run10Schedule).Source -ne $null) -join ',' -cne 'SelfSigned,LabCA,LabPfx,LabCSR,ExistingStore') { throw 'Wrong policy.' }
    $proof=Read-HpcJson "$dir/LabPki.json"
    if ($proof.Hosts.PSObject.Properties.Name.Count -ne 5) { throw 'Missing PKI preflight.' }
    $bytes=[IO.File]::ReadAllBytes("$dir/$run.crl")
    $number=[bigint]0
    $parsed=[CertificateRevocationListBuilder]::Load($bytes,[ref]$number)
    $probe=[X509Certificate2]::new([IO.File]::ReadAllBytes("$dir/Probe.cer"))
    try {
        $serial=$probe.GetSerialNumber()
        [array]::Reverse($serial)
        if ($number -ne 1 -or $proof.ProbeSerial -cne $probe.SerialNumber -or !$parsed.RemoveEntry($serial)) { throw 'Wrong CRL entry.' }
    } finally { $probe.Dispose() }
    $case=$inputsBySlot.B.Clone(); $case.Generation='D'
    Expect-Failure { Invoke-Run10Signing $dir $testIssuer $run $case } 'Reused key'
    $case=$inputsBySlot.B.Clone(); $case.Mode='Approve'; $case.RequestSha256='0'*64
    Expect-Failure { Invoke-Run10Signing $dir $testIssuer $run $case } 'another request'
    $case=$inputsBySlot.B.Clone(); $case.RootSha256='0'*64
    Expect-Failure { Invoke-Run10Signing $dir $testIssuer $run $case } 'Wrong lab root'
    $case=$inputsBySlot.B.Clone(); $case.Mode='Approve'
    $again=Invoke-Run10Signing $dir $testIssuer $run $case
    if ((Get-Run10PublicDigest ([Convert]::FromBase64String($again.Der))) -cne $policy.BLeaf) { throw 'Repeated issuance.' }
    $wrong=$cluster.PSObject.Copy(); $wrong.Computes=@('CN01','CN03')
    $key=[RSA]::Create(2048)
    try { $badCsr=(New-HpcPkiRequest $wrong $key).CreateSigningRequest() } finally { $key.Dispose() }
    Expect-Failure { New-Run10LabLeaf $testIssuer $run ([Convert]::ToBase64String($badCsr)) (Get-Run10PublicDigest $badCsr) } 'CSR profile'
    $badCsr=[Convert]::FromBase64String($case.Csr);$badCsr[-1]=$badCsr[-1] -bxor 1
    Expect-Failure { New-Run10LabLeaf $testIssuer $run ([Convert]::ToBase64String($badCsr)) (Get-Run10PublicDigest $badCsr) } 'CSR signature'
    'PASS Run 10 standalone root, five signed CSRs, bounded CA replies, CRL serial, changed inputs and scoped E delivery.'
} finally { $testIssuer.Dispose();$issuerKey.Dispose();[IO.Directory]::Delete($dir,$true) }
