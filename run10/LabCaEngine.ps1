#requires -Version 7.4
using namespace System.Security.Cryptography
using namespace System.Security.Cryptography.X509Certificates
# CA01 only. A single pinned lab issuer, five fixed slots and no enrollment listener.
# The strict PKCS#10 verifier checks every extension and the signature BEFORE
# loading extensions. Never accept names, permissions or URLs from the requester.
. "$PSScriptRoot/../src/guest/RequestPolicy.ps1"

function Get-Run10PublicDigest([byte[]]$Bytes) {
    [Convert]::ToHexString([SHA256]::HashData($Bytes)).ToLowerInvariant()
}

function New-Run10LabLeaf($Issuer,[string]$RunId,[string]$Csr,[string]$RequestSha256) {
    if ($RunId -cnotmatch '^[a-f0-9]{32}\z' -or $Issuer.Subject -cne "CN=HPC10-$RunId" -or
        $Issuer.Issuer -cne $Issuer.Subject -or !$Issuer.HasPrivateKey -or
        !$Issuer.Extensions['2.5.29.19'].CertificateAuthority) { throw 'Unexpected lab issuer.' }
    Assert-LabHpcCsr -Csr $Csr
    $bytes=[Convert]::FromBase64String($Csr)
    if ((Get-Run10PublicDigest $bytes) -cne $RequestSha256) { throw 'CSR binding changed.' }
    $request=[CertificateRequest]::LoadSigningRequest($bytes,[HashAlgorithmName]::SHA256,
        [CertificateRequestLoadOptions]::UnsafeLoadCertificateExtensions,[RSASignaturePadding]::Pkcs1)
    $cdp=[CertificateRevocationListBuilder]::BuildCrlDistributionPointExtension([string[]]@("http://10.77.0.5/$RunId.crl"))
    $request.CertificateExtensions.Add($cdp)
    $request.CertificateExtensions.Add([X509SubjectKeyIdentifierExtension]::new($request.PublicKey,$false))
    $request.CertificateExtensions.Add([X509AuthorityKeyIdentifierExtension]::CreateFromCertificate($Issuer,$true,$false))
    $now=[datetimeoffset]::UtcNow
    $leaf=$request.Create($Issuer,$now.AddMinutes(-1),$now.AddDays(60),[RandomNumberGenerator]::GetBytes(16))
    try {
        foreach ($extension in $request.CertificateExtensions) {
            $actual=$leaf.Extensions[$extension.Oid.Value]
            if (!$actual -or $actual.Critical -ne $extension.Critical -or
                [Convert]::ToBase64String($actual.RawData) -cne [Convert]::ToBase64String($extension.RawData)) {
                throw 'Issued extension changed.'
            }
        }
        return ,$leaf.RawData
    } finally { $leaf.Dispose() }
}

# Save the immutable request before signing. An existing slot can only be
# retrieved for the same CSR. A second request with the same key is rejected.
function Save-Run10PublicFile($Path,[byte[]]$Bytes) {
    if ([IO.File]::Exists($Path)) {
        if ((Get-Run10PublicDigest ([IO.File]::ReadAllBytes($Path))) -cne (Get-Run10PublicDigest $Bytes)) {
            throw 'Conflicting lab record.'
        }
        return
    }
    $stream=[IO.File]::Open($Path,'CreateNew','Write','None')
    try { $stream.Write($Bytes,0,$Bytes.Length); $stream.Flush($true) } finally { $stream.Dispose() }
}

function Invoke-Run10Signing($Root,$Issuer,$RunId,$Payload) {
    $slots='Probe','B','C','D','E'
    if ($Payload.RootSha256 -cne (Get-Run10PublicDigest $Issuer.RawData) -or
        $Issuer.Subject -cne "CN=HPC10-$RunId") { throw 'Wrong lab root.' }
    $lock=[IO.File]::Open((Join-Path $Root 'issue.lock'),'OpenOrCreate','Write','None')
    try {
        if ($Payload.Mode -ceq 'RevokeProbe') {
            # No input serial or certificate is accepted. Only the disposable probe is revocable.
            $probe=[X509Certificate2]::new([IO.File]::ReadAllBytes((Join-Path $Root 'Probe.cer')))
            try {
                if ($probe.Issuer -cne $Issuer.Subject -or $probe.Subject -cne 'CN=HN01') { throw 'Wrong probe.' }
                $path=Join-Path $Root "$RunId.crl"
                if (![IO.File]::Exists($path)) {
                    $builder=[CertificateRevocationListBuilder]::new()
                    $now=[datetimeoffset]::UtcNow
                    $builder.AddEntry($probe,$now.AddSeconds(-1),[X509RevocationReason]::Superseded)
                    $crl=$builder.Build($Issuer,[bigint]1,$now.AddDays(3),[HashAlgorithmName]::SHA256,
                        [RSASignaturePadding]::Pkcs1,$now.AddSeconds(-30))
                    Save-Run10PublicFile $path $crl
                }
                return @{ready=$true;Serial=$probe.SerialNumber;CrlSha256=(Get-FileHash -LiteralPath $path).Hash.ToLowerInvariant()}
            } finally { $probe.Dispose() }
        }
        $slot=$Payload.Generation
        if ($slot -isnot [string] -or $slot -cnotin $slots -or $Payload.Mode -cnotin 'Submit','Approve') {
            throw 'Unexpected issuance operation.'
        }
        $pending=Join-Path $Root "$slot.req"
        $issued=Join-Path $Root "$slot.cer"
        if ($Payload.Mode -ceq 'Submit') {
            Assert-LabHpcCsr -Csr $Payload.Csr
            $bytes=[Convert]::FromBase64String($Payload.Csr)
            if ((Get-Run10PublicDigest $bytes) -cne $Payload.RequestSha256) { throw 'Request digest mismatch.' }
            foreach ($other in $slots) {
                if ($slot -ceq $other) { continue }
                $path=Join-Path $Root "$other.req"
                if ([IO.File]::Exists($path) -and (Get-FileHash -LiteralPath $path).Hash -ieq $Payload.RequestSha256) {
                    throw 'Reused key across generations.'
                }
            }
            Save-Run10PublicFile $pending $bytes
            return @{ready=$true;Generation=$slot;RequestSha256=$Payload.RequestSha256}
        }
        $bytes=[IO.File]::ReadAllBytes($pending)
        if ((Get-Run10PublicDigest $bytes) -cne $Payload.RequestSha256) { throw 'Approval for another request.' }
        if (![IO.File]::Exists($issued)) {
            $der=New-Run10LabLeaf $Issuer $RunId ([Convert]::ToBase64String($bytes)) $Payload.RequestSha256
            Save-Run10PublicFile $issued $der
        }
        $der=[IO.File]::ReadAllBytes($issued)
        @{ready=$true;Generation=$slot;RequestSha256=$Payload.RequestSha256;Der=[Convert]::ToBase64String($der)}
    } finally { $lock.Dispose() }
}

function Invoke-Run10CaEngine($Request) {
    Set-StrictMode -Version Latest
    $ErrorActionPreference='Stop'
    $run=$Request.RunId
    if ($run -cnotmatch '^[a-f0-9]{32}\z' -or $env:COMPUTERNAME -cne 'CA01' -or
        ![Security.Principal.WindowsIdentity]::GetCurrent().IsSystem -or
        [IO.File]::ReadAllText('C:\Program Files\Hpc08Agent\run.txt') -cne $run) { throw 'Wrong signing context.' }
    $issuers=@(Get-ChildItem Cert:\LocalMachine\My | Where-Object Subject -CEQ "CN=HPC10-$run")
    if ($issuers.Count -ne 1) { throw 'Ambiguous lab CA.' }
    $ca=$issuers[0]
    try {
        $key=[RSACertificateExtensions]::GetRSAPrivateKey($ca)
        try {
            if ($key -isnot [RSACng] -or !$key.Key.IsMachineKey -or $key.Key.ExportPolicy -ne 0) {
                throw 'A non-exportable machine CA key is required.'
            }
        } finally { if ($key) { $key.Dispose() } }
        Invoke-Run10Signing "C:\Hpc08Media\Issuer-$run" $ca $run $Request.Payload
    } finally { $ca.Dispose() }
}
