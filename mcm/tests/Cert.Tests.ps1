#requires -Version 7.4
using namespace System.Security.Cryptography
using namespace System.Security.Cryptography.X509Certificates
# Real CMS recipients and lab PFXs. Windows stores, AD CS, Azure and MCM stay offline.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../../src/Azure.ps1"
. "$PSScriptRoot/../../src/Certificates.ps1"
. "$PSScriptRoot/../../src/Workflow.ps1"
. "$PSScriptRoot/../guest/Cert.ps1"
. "$PSScriptRoot/../pki/Bridge.ps1"

function Reject($Block,$Pattern) {
    try { $null = & $Block }
    catch { if ($_.Exception.Message -like $Pattern) { return }; throw }
    throw "Expected rejection matching $Pattern."
}
function Get-GuestWorkPath { $folder }
function Invoke-LabTrust($Action,$Config) {
    $thumb = if ($Action -eq 'TrustCa') { $Config.ca_thumbprint }
        elseif ($Action -eq 'CheckIssued') { $Config.issued_thumbprint }
        elseif ($Action -eq 'CheckRevoked') { $Config.revoke_thumbprint }
        else { throw 'Unexpected operation.' }
    [pscustomobject]@{ready=$true; crl_number=[int]$Config.crl_der; thumbprint=$thumb}
}
function Invoke-LabCertificate($Action,$Config,$Secrets) {
    if ($Action -ne 'Stage' -or $Secrets.pfx_password -cne $sentinel) { throw 'Wrong key payload.' }
    $bytes = [Convert]::FromBase64String($Secrets.pfx)
    $leaf = [X509Certificate2]::new($bytes,$sentinel,[X509KeyStorageFlags]::EphemeralKeySet)
    try {
        if (!$leaf.HasPrivateKey -or $leaf.Thumbprint -ne $Config.thumbprint) { throw 'Wrong PFX.' }
        [pscustomobject]@{computer=$env:COMPUTERNAME;thumbprint=$leaf.Thumbprint}
    } finally { $leaf.Dispose() }
}
function Read-Fixture($Name,$Device='HN01') {
    $json = [IO.File]::ReadAllText("$folder/out/HN01/$Name.cms.json")
    $info = $json | ConvertFrom-Json
    # Random base64 ciphertext can contain "pfx". Constrain the outer schema
    # and check the actual secret marker before attempting CMS decryption.
    if ($json.Contains($sentinel) -or
        (($info.PSObject.Properties.Name | Sort-Object) -join ',') -cne 'envelope,recipient') {
        throw 'Cleartext key data or unexpected metadata.'
    }
    $cms = [Pkcs.EnvelopedCms]::new()
    $cms.Decode([Convert]::FromBase64String($info.envelope))
    $cms.Decrypt([X509Certificate2Collection]::new($devices[$Device]))
    $data = [Text.Encoding]::UTF8.GetString($cms.ContentInfo.Content) | ConvertFrom-Json
    Assert-McmCertMessage $config $data $Name $info.recipient
    $data
}

$oldComputer = $env:COMPUTERNAME
$env:COMPUTERNAME = 'HN01'
$folder = [IO.Directory]::CreateTempSubdirectory('hpc08-cert-').FullName
$config = [pscustomobject]@{node='HN01';lab_id='hpcmcm08-12345678';runId=[guid]::NewGuid().ToString('N');generation='v1'}
$devices = @{}
$recipients = @{}
$sentinel = [guid]::NewGuid().ToString('N')
$state = @{
    lab=$config.lab_id; run=$config.runId; certs=@{}
    pki=@{pin='A'*40; root_der='public'; deliveryCrl='2'; issued=@{probe=@{thumbprint='B'*40; der='probe'}}}
}
$ctx = @{Directory=$folder; Journal=$state; Credentials=@{pfx_password=$sentinel}}
try {
    foreach ($node in 'HN01','CN01','CN02') {
        $key = [RSA]::Create(2048)
        try {
            $request = [CertificateRequest]::new("CN=Transport-$($config.lab_id)-$node",$key,
                [HashAlgorithmName]::SHA256,[RSASignaturePadding]::Pkcs1)
            $devices[$node] = $request.CreateSelfSigned([DateTimeOffset]::UtcNow.AddMinutes(-1),[DateTimeOffset]::UtcNow.AddDays(1))
            $recipients[$node] = [Convert]::ToBase64String($devices[$node].RawData)
        } finally { $key.Dispose() }
    }
    $expectedPins = @{}
    foreach ($node in $devices.Keys) { $expectedPins["$node/Transport"] = $devices[$node].Thumbprint }
    $null = Get-McmTransportPins $recipients $config.lab_id $expectedPins
    Reject { Get-McmTransportPins $recipients $config.lab_id @{} } '*Wrong transport*'
    $wrong = $recipients.Clone()
    $wrong.CN01 = $wrong.HN01
    Reject { Get-McmTransportPins $wrong $config.lab_id $expectedPins } '*Wrong transport*'
    Export-McmEnvelopes $ctx Probe $recipients
    Reject { Read-Fixture probe CN01 } '*'
    $probe = Read-Fixture probe
    if ($probe.PSObject.Properties['pfx']) { throw 'Probe must never have a PFX.' }
    $receipt = Invoke-McmCertOperation $config $probe probe
    if ($receipt.verdict -ne 'CheckIssued') { throw 'Wrong initial verdict.' }
    $probe.issued -= 29000
    Reject { Assert-McmCertMessage $config $probe probe $probe.recipient } '*expired*'
    foreach ($label in 'v1','v2') {
        $state.certs[$label] = New-LabCertificate -Path "$folder/$label.pfx" -Password $sentinel
    }
    # The mock above validates PFX transport and key association only. The real
    # issuer, CA profile and signatures have separate tests in tests/Pki.Tests.ps1.
    $state.pki.selfSignedV1 = $true
    $state.pki.deliveryCrl = '3'
    Export-McmEnvelopes $ctx Issue $recipients
    $drop = "$PSScriptRoot/../pki/Import-CertDrop.ps1"
    $digest = & $drop -SourcePath "$folder/out" -Phase Issue -Measure
    if ($digest -cnotmatch '^[A-F0-9]{64}\z') { throw 'Invalid handoff digest.' }
    Reject { & $drop -SourcePath "$folder/out" -Phase Probe -ExpectedSha256 $digest } '*digest mismatch*'
    foreach ($node in $devices.Keys) {
        $dest = "$folder/out/$node/access.cms.json"
        @{node=$node; lab=$config.lab_id; runId=$config.runId; recipient=$devices[$node].Thumbprint; envelope='YQ=='} |
            ConvertTo-Json | Set-Content -LiteralPath $dest
    }
    $null = & $drop -SourcePath "$folder/out" -Phase Access -Measure
    $altered = Get-Content -Raw -LiteralPath $dest | ConvertFrom-Json
    $altered | Add-Member -NotePropertyName pfx_password -NotePropertyValue $sentinel
    $altered | ConvertTo-Json | Set-Content -LiteralPath $dest
    Reject { & $drop -SourcePath "$folder/out" -Phase Access -Measure } '*Invalid handoff*'
    $revoked = Read-Fixture revoked
    $stage = Read-Fixture stage-v1
    Reject { Invoke-McmCertOperation $config $stage stage-v1 } '*revoked.json*'
    $revoked.crl = '2'
    Reject { Invoke-McmCertOperation $config $revoked revoked } '*advance*'
    $revoked.crl = '3'
    $receipt = Invoke-McmCertOperation $config $revoked revoked
    if ($receipt.verdict -ne 'CheckRevoked') { throw 'Wrong negative verdict.' }
    $null = Invoke-McmCertOperation $config $stage stage-v1
    $stage.selfSignedV1 = $false
    Reject { Invoke-McmCertOperation $config $stage stage-v1 } '*changed after*'
    $config.generation = 'v2'
    $null = Invoke-McmCertOperation $config (Read-Fixture stage-v2) stage-v2
    $one = Get-McmCertificateConfig $config v1
    $two = Get-McmCertificateConfig $config v2
    if ($one.ca_thumbprint -or $two.ca_thumbprint -ne $state.pki.pin -or !$two.local_crl -or
        $one.previous -ne $two.thumbprint -or $two.previous -ne $one.thumbprint) { throw 'Wrong migration pins.' }
    $config.node='SQL01'
    Reject { Get-McmCertificateConfig $config v1 } '*target*'
    Write-Host 'PASS MCM CMS recipient, probe, CRL advance, stage, receipt binding and migration'
} finally {
    $env:COMPUTERNAME = $oldComputer
    foreach ($cert in $devices.Values) { $cert.Dispose() }
    Remove-Item -LiteralPath $folder -Recurse -Force
}

# Exercise the real operator workflow, including persistence across processes.
# Only the isolated DC audit and calls on CA01 are allowed at this boundary.
function Invoke-GuestCommand($Context,$Node,$Config,$Values=@{}) {
    if ($Values.Count) { throw 'Private data crossed the CA boundary.' }
    if ($Node -eq 'DC01' -and $Config.action -eq 'PkiAudit') { return @{publications=0} }
    if ($Node -ne 'CA01') { throw 'Operator attempted to configure an HPC node.' }
    $result = @{thumbprint=$issuerCert.Thumbprint;der=[Convert]::ToBase64String($issuerCert.RawData)}
    switch ($Config.action) {
        'CaInstall' { $counter.installs++; return $result }
        'CaCheck' { return $result }
        'CaCrl' { $result.der = "CRL-$($counter.revokes)"; return $result }
        'CaIssue' {
            Assert-LabHpcCsr -Csr $Config.csr
            $counter.issued++
            $request = [CertificateRequest]::LoadSigningRequest([Convert]::FromBase64String($Config.csr),$hash,
                [CertificateRequestLoadOptions]::UnsafeLoadCertificateExtensions,$padding)
            $url = "file:///C:/ProgramData/Hpc8364Lab/pki/HPC8364-$($Context.Lab.lab_id).crl"
            $request.CertificateExtensions.Add([CertificateRevocationListBuilder]::BuildCrlDistributionPointExtension(
                [string[]]@($url),$false))
            $leaf = $request.Create($issuerCert,$time.AddMinutes(-1),$time.AddDays(10),[byte[]](42,$counter.issued))
            try {
                return @{request_id=$counter.issued; thumbprint=$leaf.Thumbprint; der=[Convert]::ToBase64String($leaf.RawData)}
            } finally { $leaf.Dispose() }
        }
        'CaRevoke' {
            if ($Config.generation -ne 'probe') { throw 'Unexpected production revocation.' }
            $counter.revokes++
            return @{revoked=$true;request_id=1;thumbprint=$Config.revoke_thumbprint}
        }
        default { throw 'Unexpected CA operation.' }
    }
}

$hash = [HashAlgorithmName]::SHA256
$padding = [RSASignaturePadding]::Pkcs1
$time = [DateTimeOffset]::UtcNow
$issuerKey = [RSA]::Create(3072)
$issuerRequest = [CertificateRequest]::new("CN=HPC8364-$($config.lab_id)",$issuerKey,$hash,$padding)
$issuerRequest.CertificateExtensions.Add([X509BasicConstraintsExtension]::new($true,$false,0,$true))
$issuerRequest.CertificateExtensions.Add([X509KeyUsageExtension]::new(6,$true))
$issuerCert = $issuerRequest.CreateSelfSigned($time.AddHours(-2),$time.AddYears(1))
$dir = [IO.Directory]::CreateTempSubdirectory('hpc08-authority-').FullName
try {
    $counter = @{installs=0;issued=0;revokes=0}
    $ctx = @{
        Directory=$dir; Journal=@{phase='domain';certs=@{}}; SeparateCa=$true; LocalCrl=$true
        RequestedMode='Adcs'; HeadClientId=''; Credentials=@{pfx_password=$sentinel}
        Lab=[pscustomobject]@{
            lab_id=$config.lab_id; private_ips=[pscustomobject]@{CA01='10.77.0.5'}
            head_principal_id=''; sql_admin=''; sql_fqdn='SQL01.hpc.test'; sql_private_ip='10.77.0.7'
            admin_user='lab'; domain_fqdn='hpc.test'; domain_netbios='HPCLAB'
        }
    }
    foreach ($phase in 'Probe','Probe','Issue','Issue') {
        Invoke-McmAuthority $ctx $phase
        $ctx.Issuer.Dispose()
        $ctx.Remove('Issuer')
        $ctx.Journal = Get-Content -Raw -LiteralPath "$dir/state.json" | ConvertFrom-Json -AsHashtable
    }
    if ($counter.installs -ne 1 -or $counter.issued -ne 3 -or $counter.revokes -ne 1 -or
        (Test-Path -LiteralPath "$dir/probe.pfx") -or $ctx.Journal.certs.Count -ne 2) {
        throw 'Unexpected CA replay or probe material.'
    }
    Reject { Invoke-McmAuthority $ctx Issue -SelfSignedV1 } '*Cannot change v1 mode*'
    Reject { Invoke-McmAuthority $ctx Probe } '*Cannot reset*'
    Write-Host 'PASS MCM operator CA bridge, CSR, real issued keys, isolated targets and journal replay'
} finally {
    if ($ctx['Issuer']) { $ctx.Issuer.Dispose() }
    $issuerCert.Dispose()
    $issuerKey.Dispose()
    Remove-Item -LiteralPath $dir -Recurse -Force
}
