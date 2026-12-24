# Windows PowerShell, SYSTEM on the specific lab recipients. No CA key on any recipient.
function Test-Run10LabRevocation($Probe,$RootSha256) {
    $chain=[Security.Cryptography.X509Certificates.X509Chain]::new($true)
    try {
        $chain.ChainPolicy.RevocationMode='Online'
        $chain.ChainPolicy.RevocationFlag='ExcludeRoot'
        $chain.ChainPolicy.UrlRetrievalTimeout=[timespan]::FromSeconds(15)
        if ($chain.Build($Probe) -or $chain.ChainElements.Count -ne 2 -or
            (Get-HpcLeafSha256 $chain.ChainElements[1].Certificate) -ine $RootSha256 -or
            $chain.ChainStatus.Count -ne 1 -or $chain.ChainStatus[0].Status -ne 'Revoked') {
            throw 'The probe must fail solely for a confirmed revocation.'
        }
    } finally { $chain.Dispose() }
}

function Invoke-Run10Trust($Request) {
    $node=$Request.Node
    $run=$Request.RunId
    $p=$Request.Payload
    if ($node -cnotin 'HN01','CN01','CN02','OPS01','CL01' -or $Request.Identity -cne 'SYSTEM' -or
        $env:COMPUTERNAME -cne $node -or $run -cnotmatch '^[a-f0-9]{32}\z' -or
        $p.RootSha256 -cnotmatch '^[a-f0-9]{64}\z') { throw 'Invalid trust target.' }
    . 'C:\Program Files\Hpc08Agent\sccm\Operations\Certificate.ps1'
    . 'C:\Program Files\Hpc08Agent\sccm\Operations\Envelope.ps1'
    $cluster=@{Name='HPC8364';Head='HN01';Computes=@('CN01','CN02');Domain='hpc.test'
        RootSha256=@($p.RootSha256);IssuerSha256=@($p.RootSha256);MinDays=30}
    if ($p.Mode -ceq 'Initialize') {
        $root=[Security.Cryptography.X509Certificates.X509Certificate2]::new([Convert]::FromBase64String($p.RootDer))
        try {
            $bc=$root.Extensions['2.5.29.19']
            if ($root.HasPrivateKey -or (Get-HpcLeafSha256 $root) -ine $p.RootSha256 -or
                $root.Subject -cne "CN=HPC10-$run" -or $root.Subject -cne $root.Issuer -or
                !$bc.CertificateAuthority -or !$bc.HasPathLengthConstraint -or $bc.PathLengthConstraint -ne 0 -or
                [int]$root.Extensions['2.5.29.15'].KeyUsages -ne 6 -or $root.NotAfter -le (Get-Date).AddDays(60)) {
                throw 'Unexpected lab issuer.'
            }
            $key=[Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPublicKey($root)
            try { Assert-HpcSelfSignature $root $key SHA256 } finally { $key.Dispose() }
            Add-HpcMachineCertificate Root $root "HPC10-$run"
        } finally { $root.Dispose() }
        $result=@{ready=$true;Node=$node;RootSha256=$p.RootSha256}
        if ($node -cin 'HN01','CN01','CN02') {
            $subject="CN=Hpc10-Recipient-$node-$run"
            $keys=@(Get-ChildItem Cert:\LocalMachine\My | Where-Object Subject -CEQ $subject)
            if (!$keys.Count) {
                $keys=@(New-SelfSignedCertificate -Subject $subject -Type DocumentEncryptionCertLegacyCsp `
                    -KeyExportPolicy NonExportable -HashAlgorithm SHA256 -KeyLength 2048 -NotAfter (Get-Date).AddDays(7) `
                    -CertStoreLocation Cert:\LocalMachine\My)
            }
            if ($keys.Count -ne 1) { throw 'Ambiguous device recipient.' }
            Assert-HpcEnvelopeKey $keys[0] Encrypt -RequirePrivate
            $result.RecipientDer=[Convert]::ToBase64String($keys[0].RawData)
        }
        return $result
    }
    if ($p.Mode -ceq 'Verify') {
        $url="http://10.77.0.5/$run.crl"
        $web=[Net.WebClient]::new()
        $sha=[Security.Cryptography.SHA256]::Create()
        try {
            $web.Proxy=$null
            $crl=$web.DownloadData($url)
            if ([BitConverter]::ToString($sha.ComputeHash($crl)).Replace('-','') -ine $p.CrlSha256) {
                throw 'Stale or changed lab CRL.'
            }
        } finally { $web.Dispose();$sha.Dispose() }
        $valid=[Security.Cryptography.X509Certificates.X509Certificate2]::new([Convert]::FromBase64String($p.ValidDer))
        $probe=[Security.Cryptography.X509Certificates.X509Certificate2]::new([Convert]::FromBase64String($p.ProbeDer))
        try {
            if ($probe.SerialNumber -cne $p.Serial -or $valid.Thumbprint -eq $probe.Thumbprint) { throw 'Wrong probe.' }
            Assert-HpcLeafProfile $valid $cluster CA
            Test-Run10LabRevocation $probe $p.RootSha256
            $wrong=$cluster.Clone()
            $wrong.Computes=@('CN01','CN03')
            $rejected=$false
            try { Assert-HpcDnsNames $valid.Extensions['2.5.29.17'].RawData $wrong }
            catch { if ($_.Exception.Message -cne 'Unknown or duplicate DNS name in HPC certificate.') { throw };$rejected=$true }
            if (!$rejected) { throw 'Unexpected SAN acceptance.' }
            return @{ready=$true;Node=$node;CrlSha256=$p.CrlSha256;Revoked=$probe.SerialNumber;WrongSan=$true;Valid=(Get-HpcLeafSha256 $valid)}
        } finally { $valid.Dispose();$probe.Dispose() }
    }
    if ($p.Mode -cne 'Preinstall' -or $node -cnotin 'HN01','CN01','CN02') { throw 'Forbidden E target.' }
    $key=Find-HpcTransportCertificate $p.RecipientSha256
    try { $item=Unprotect-HpcOrder $p.Envelope $p.OrderSignerSha256 $key }
    finally { $key.Dispose() }
    if ($item.RunId -cne $run -or $item.Node -cne $node -or $item.Action -cne 'PreinstallE' -or
        $item.Root -cne $p.RootSha256 -or $item.Leaf -cne $p.Leaf) { throw 'Foreign E preinstallation.' }
    $gen=@{Name=$cluster.Name;Id=$run;Source='ExistingStore';Trust='CA';Thumbprint=$p.Thumbprint;LeafSha256=$p.Leaf}
    Assert-HpcGenerationMetadata $gen $cluster
    if (!(Test-Path -LiteralPath "Cert:\LocalMachine\My\$($gen.Thumbprint)")) {
        $bytes=[Convert]::FromBase64String($item.Pfx)
        $password=ConvertTo-SecureString $item.Password -AsPlainText -Force
        try { Import-HpcNodePfx $cluster $gen $bytes $password }
        finally { [array]::Clear($bytes,0,$bytes.Length);$password.Dispose() }
    }
    $null=Get-HpcInstalledLeaf $cluster $gen $cluster.MinDays
    @{ready=$true;Node=$node;Leaf=$p.Leaf}
}
