# No Azure subscription, Pester, Windows stores or HPC tools required.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../src/Certificates.ps1"

function Assert-CertTest([bool] $Actual, [string] $Description) {
    if (!$Actual) { throw "Certificate test failed: $Description" }
}
function Assert-CertFailure([scriptblock] $Operation, [string] $Description, [string] $Expected = '.') {
    try { $null = & $Operation }
    catch {
        if ($_.Exception.Message -notmatch $Expected) {
            throw "Unexpected failure in $Description at line $($_.InvocationInfo.ScriptLineNumber)"
        }
        return
    }
    throw "Expected rejection: $Description"
}

function Test-LabIssuedCertificate {
    param($Template, $LeafKey, $Password)
    # Real ephemeral .NET CA, request and signatures. Keep Windows stores mocked.
    $sha = [Security.Cryptography.HashAlgorithmName]::SHA256
    $padding = [Security.Cryptography.RSASignaturePadding]::Pkcs1
    $now = [datetimeoffset]::UtcNow
    $caKey = [Security.Cryptography.RSA]::Create(3072)
    $caRequest = [Security.Cryptography.X509Certificates.CertificateRequest]::new(
        'CN=HPC Test Root', $caKey, $sha, $padding)
    $caRequest.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new(
        $true, $true, 0, $true))
    $caRequest.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509KeyUsageExtension]::new(
        'KeyCertSign,CrlSign', $true))
    $ca = $caRequest.CreateSelfSigned($now.AddDays(-10),$now.AddYears(1))
    $request = [Security.Cryptography.X509Certificates.CertificateRequest]::new(
        'CN=HN01', $LeafKey, $sha, $padding)
    foreach ($extension in $Template.Extensions) { $request.CertificateExtensions.Add($extension) }
    $request.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509SubjectKeyIdentifierExtension]::new(
        $request.PublicKey, $false))
    $issued = $request.Create($ca,$now.AddMinutes(-1),$now.AddDays(60),[byte[]](3,1))
    $old = $request.Create($ca,$now.AddDays(-5),$now.AddDays(-1),[byte[]](3,2))
    $long = $request.Create($ca,$now.AddMinutes(-1),$now.AddDays(91),[byte[]](3,3))
    $request.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509Extension]::new(
        '1.3.6.1.4.1.311.21.1',[byte[]](2,1,1),$true))
    $critical = $request.Create($ca,$now.AddMinutes(-1),$now.AddDays(60),[byte[]](3,4))
    try {
        Assert-LabCertificateProfile -Certificate $issued -Issuer $ca
        Assert-LabCertificateProfile -Certificate $old -Issuer $ca -AllowExpired
        Assert-CertFailure { Assert-LabCertificateProfile $issued } 'Unpinned CA' 'self-signed'
        Assert-CertFailure { Assert-LabCertificateProfile $issued -Issuer $Template } 'Foreign CA' 'RSA-3072'
        Assert-CertFailure { Assert-LabCertificateProfile $old -Issuer $ca } 'Expired v1' 'validity'
        Assert-CertFailure { Assert-LabCertificateProfile $long -Issuer $ca } 'Too long validity' 'validity'
        Assert-CertFailure { Assert-LabCertificateProfile $critical -Issuer $ca } 'Critical CA metadata' 'extension'

        $store = @{ my = $true; root = $false; chain = 0; removed = 0; imported = 0; reject = $false }
        $caPath = "Cert:\LocalMachine\Root\$($ca.Thumbprint)"
        $oldRoot = "Cert:\LocalMachine\Root\$($old.Thumbprint)"
        $oldMy = "Cert:\LocalMachine\My\$($old.Thumbprint)"
        $newMy = "Cert:\LocalMachine\My\$($issued.Thumbprint)"
        $newRoot = "Cert:\LocalMachine\Root\$($issued.Thumbprint)"
        function Test-Path($LiteralPath) {
            if ($LiteralPath -eq $oldRoot) { return $store.root }
            if ($LiteralPath -eq $oldMy) { return $store.my }
            if ($LiteralPath -eq $newMy -or $LiteralPath -eq $newRoot) { return $false }
            throw 'Unexpected store path.'
        }
        function Get-Item($LiteralPath, $ErrorAction) {
            if ($LiteralPath -eq $caPath) {
                return [Security.Cryptography.X509Certificates.X509Certificate2]::new($ca.RawData)
            }
            $item = if ($LiteralPath -eq $oldMy) { $old } elseif ($LiteralPath -eq $newMy) { $issued }
                    else { throw 'Unexpected store read.' }
            $copy = [Security.Cryptography.X509Certificates.RSACertificateExtensions]::CopyWithPrivateKey($item,$LeafKey)
            $copy | Add-Member -NotePropertyName FriendlyName -NotePropertyValue "HPC8364-lab-$($item.Thumbprint)" -Force
            return $copy
        }
        function Remove-Item($Path,[switch]$DeleteKey,[switch]$Confirm,$ErrorAction) {
            Assert-CertTest ($DeleteKey -and $Path -eq $oldMy) 'Delete only old machine leaf and key'
            $store.my = $false
            $store.removed++
        }
        function Get-LabKeyFile($Key) { return 'lab-key' }
        function Add-LabMachineKey($Source) { $store.imported++ }
        function Add-LabStoreCertificate($Name, $Certificate) { throw 'Must not write Root.' }
        function Assert-LabPkiChain($Certificate, $CaThumbprint) {
            $store.chain++
            if ($store.reject) { throw 'Simulated revocation failure.' }
            Assert-CertTest ($CaThumbprint -eq $ca.Thumbprint) 'CA pin forwarded'
            $builder = [Security.Cryptography.X509Certificates.X509Chain]::new()
            try {
                # Offline unit test only. The Windows guest requires a valid CRL.
                $builder.ChainPolicy.TrustMode = 'CustomRootTrust'
                $builder.ChainPolicy.RevocationMode = 'NoCheck'
                $null = $builder.ChainPolicy.CustomTrustStore.Add($ca)
                Assert-CertTest ($builder.Build($Certificate)) 'Signature and isolated trust chain'
            } finally { $builder.Dispose() }
        }
        $payload = @{ pfx = [Convert]::ToBase64String((Export-LabPfx $issued $LeafKey $Password)); pfx_password = $Password }
        Install-LabCertificate -Thumbprint $issued.Thumbprint -Secrets $payload -Issuer $ca
        Assert-CertTest ($store.chain -eq 1 -and $store.imported -eq 1) 'Chain gating before private key import'
        $store.reject = $true
        function Get-CimInstance($ClassName, $ErrorAction) {
            [pscustomobject]@{ Domain = 'hpc.test'; DomainRole = 3; PartOfDomain = $true }
        }
        $env:COMPUTERNAME = 'HN01'
        $cfg = [pscustomobject]@{ thumbprint = $issued.Thumbprint; previous = $old.Thumbprint; ca_thumbprint = $ca.Thumbprint }
        foreach ($action in 'Stage','Check','Switch','Retire') {
            Assert-CertFailure { Invoke-LabCertificate $action $cfg $payload } "Chain check in $action" 'revocation failure'
        }
        Assert-CertTest ($store.imported -eq 1 -and $store.chain -eq 5) 'Never persist an unverified key'
        $store.root = $true
        Assert-CertFailure { Remove-LabPreviousCertificate $old.Thumbprint -Issuer $ca } 'Foreign trust anchor' 'in Root'
        $store.root = $false
        Assert-CertFailure { Remove-LabPreviousCertificate $ca.Thumbprint -Issuer $ca } 'CA deletion' 'retire a CA'
        Remove-LabPreviousCertificate $old.Thumbprint -Issuer $ca
        Remove-LabPreviousCertificate $old.Thumbprint -Issuer $ca
        Assert-CertTest ($store.removed -eq 1 -and !$store.my) 'Safe leaf retirement and retry'
    } finally {
        foreach ($certificate in $issued,$old,$long,$critical,$ca) { $certificate.Dispose() }
        $caKey.Dispose()
    }
}

$oldComputer = $env:COMPUTERNAME
$dir = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$null = New-Item -ItemType Directory -Path $dir
try {
    $one = Join-Path $dir 'v1.pfx'
    $two = Join-Path $dir 'v2.pfx'
    $pw = [guid]::NewGuid().ToString()
    $v1 = New-LabCertificate -Path $one -Password $pw
    $v2 = New-LabCertificate -Path $two -Password $pw
    Assert-CertTest ($v1 -cmatch '^[0-9A-F]{40}$' -and $v1 -ne $v2) 'Distinct thumbprints'
    Assert-CertTest ((Get-LabCertificateThumbprint $one $pw) -eq $v1) 'First PFX round trip'
    Assert-CertTest ((Get-LabCertificateThumbprint $two $pw) -eq $v2) 'Second PFX round trip'
    if (!$IsWindows) {
        Assert-CertTest ([int][IO.File]::GetUnixFileMode($one) -eq 384) 'Owner-only creation mode'
    }

    $before = (Get-FileHash $one).Hash
    Assert-CertFailure { New-LabCertificate $one $pw } 'Overwriting an existing PFX'
    Assert-CertTest ((Get-FileHash $one).Hash -eq $before) 'Preserve the previous generation'
    Assert-CertFailure { Get-LabCertificateThumbprint $one ([guid]::NewGuid().ToString()) } 'Invalid PFX password'

    $bytes = [IO.File]::ReadAllBytes($one)
    $consumed = 0
    $info = [Security.Cryptography.Pkcs.Pkcs12Info]::Decode($bytes, [ref]$consumed)
    $keys = @($info.AuthenticatedSafe[0].GetBags() | Where-Object { $_ -is [Security.Cryptography.Pkcs.Pkcs12ShroudedKeyBag] })
    $attr = @($keys[0].Attributes | Where-Object { $_.Oid.Value -eq '1.3.6.1.4.1.311.17.1' })
    Assert-CertTest ($keys.Count -eq 1 -and $attr.Count -eq 1) 'One Windows CSP attribute on the encrypted key'
    $reader = [System.Formats.Asn1.AsnReader]::new($attr[0].Values[0].RawData, 'DER')
    Assert-CertTest ($reader.ReadCharacterString('BMPString') -ceq 'Microsoft Enhanced RSA and AES Cryptographic Provider') 'Windows RSA provider'
    $reader.ThrowIfNotEmpty()
    $leaf = [Security.Cryptography.X509Certificates.X509Certificate2]::new(
        $bytes, $pw, [Security.Cryptography.X509Certificates.X509KeyStorageFlags]::EphemeralKeySet
    )
    $public = [Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPublicKey($leaf)
    $private = [Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($leaf)
    try {
        $test = [Security.Cryptography.RandomNumberGenerator]::GetBytes(32)
        $signature = $private.SignData($test, [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)
        Assert-CertTest ($public.VerifyData($test, $signature, [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)) 'RSA private key possession'
        $san = [Security.Cryptography.X509Certificates.X509SubjectAlternativeNameExtension]::new(
            $leaf.Extensions['2.5.29.17'].RawData, $false)
        $names = @($san.EnumerateDnsNames())
        Assert-CertTest (($names -join ',') -ceq 'HN01,CN01,CN02,hn01.hpc.test,cn01.hpc.test,cn02.hpc.test') 'Three short names and three FQDNs'
        # Issue against a fresh ephemeral key, like the real enrollment. Windows
        # deliberately prevents re-export of the key from our first PFX import.
        $enrollmentKey = [Security.Cryptography.RSA]::Create(2048)
        try {
            Test-LabIssuedCertificate $leaf $enrollmentKey $pw
            foreach ($variant in 'workgroup','foreign') {
                # Real signed certificates with the wrong SAN set must fail the PS 5.1 policy.
                $request = [Security.Cryptography.X509Certificates.CertificateRequest]::new(
                    'CN=HN01', $enrollmentKey, [Security.Cryptography.HashAlgorithmName]::SHA256,
                    [Security.Cryptography.RSASignaturePadding]::Pkcs1)
                foreach ($ext in $leaf.Extensions) {
                    if ($ext.Oid.Value -ne '2.5.29.17') { $request.CertificateExtensions.Add($ext) }
                }
                $alt = [Security.Cryptography.X509Certificates.SubjectAlternativeNameBuilder]::new()
                $otherNames = if ($variant -eq 'workgroup') { $names[0..2] } else { $names + 'dc01.hpc.test' }
                foreach ($name in $otherNames) { $alt.AddDnsName($name) }
                $request.CertificateExtensions.Add($alt.Build())
                $now = [datetimeoffset]::UtcNow
                $other = $request.CreateSelfSigned($now.AddMinutes(-1), $now.AddDays(1))
                try { Assert-CertFailure { Assert-LabCertificateProfile $other } "Reject $variant SANs" 'fixed HPC lab profile' }
                finally { $other.Dispose() }
            }
        } finally { $enrollmentKey.Dispose() }
        $publicOnly = Join-Path $dir 'public.cer'
        [IO.File]::WriteAllBytes($publicOnly, $leaf.RawData)
        Assert-CertFailure { Get-LabCertificateThumbprint $publicOnly $pw } 'No private key'
        $pfxObject = [pscustomobject]@{ pfx = [Convert]::ToBase64String($bytes); pfx_password = $pw }
        Assert-CertFailure { Install-LabCertificate -Thumbprint $v2 -Secrets $pfxObject } 'Guest PFX pin check before store access' 'does not match'
        $bytes[-1] = $bytes[-1] -bxor 1
        $bad = Join-Path $dir 'changed.pfx'
        [IO.File]::WriteAllBytes($bad, $bytes)
        Assert-CertFailure { Get-LabCertificateThumbprint $bad $pw } 'Altered PFX'
    } finally { $private.Dispose(); $public.Dispose(); $leaf.Dispose() }

    # Replace Windows boundaries, keeping the real ordering and transition guards.
    $env:COMPUTERNAME = 'HN01'
    $config = [pscustomobject]@{ thumbprint = $v2; previous = $v1 }
    $member = [pscustomobject]@{ Domain = 'hpc.test'; DomainRole = 3; PartOfDomain = $true }
    function Get-CimInstance($ClassName, $ErrorAction) {
        Assert-CertTest ($ClassName -eq 'Win32_ComputerSystem') 'Member server check'
        $member
    }
    $local = [pscustomobject]@{ InstalledRole = @('CN'); ClusterConnectionString = 'HN01' }
    Assert-CertFailure { Assert-LabCertificateRole $local $false } 'Missing domain mode' 'domain mode'
    $local | Add-Member -NotePropertyName NonDomainRole -NotePropertyValue 0
    Assert-LabCertificateRole $local $false
    foreach ($invalid in 1,'0',$null) {
        $local.NonDomainRole = $invalid
        Assert-CertFailure { Assert-LabCertificateRole $local $false } 'Invalid registry domain mode' 'domain mode'
    }
    $member.Domain = 'unrelated.test'
    Assert-CertFailure { Invoke-LabCertificate -Action Stage -Config $config } 'Foreign domain' 'member server'
    $member.Domain = 'hpc.test'
    $member.DomainRole = 5
    Assert-CertFailure { Invoke-LabCertificate -Action Stage -Config $config } 'Domain controller role' 'member server'
    $member.DomainRole = 3
    $member.PartOfDomain = $false
    Assert-CertFailure { Invoke-LabCertificate -Action Stage -Config $config } 'Workgroup' 'member server'
    $member.PartOfDomain = $true
    $env:COMPUTERNAME = 'DC01'
    Assert-CertFailure { Invoke-LabCertificate -Action Stage -Config $config } 'DC excluded' 'computer name'
    $env:COMPUTERNAME = 'HN01'
    $calls = [Collections.Generic.List[string]]::new()
    $bindings = [ordered]@{ native = $v1; wow = $v1; cluster = $v1 }
    function Assert-LabStoredCertificate($Thumbprint) { Assert-CertTest ($Thumbprint -in $v1,$v2) 'Staged target' }
    function Get-LabCertificateState { return $bindings }
    function Set-HpcClusterRegistry($Scheduler, $PropertyName, $PropertyValue, $ErrorAction) {
        Assert-CertTest ($PropertyName -eq 'SSLThumbprint' -and $Scheduler -eq 'HN01') 'Cluster update'
        $calls.Add('cluster')
        $bindings['cluster'] = $PropertyValue
    }
    function Set-ItemProperty($LiteralPath, $Name, $Value, $ErrorAction) {
        Assert-CertTest ($Name -eq 'SSLThumbprint') 'Local update'
        $calls.Add($LiteralPath)
        $bindings[$LiteralPath] = $Value
    }
    function Remove-LabPreviousCertificate($Previous) {
        Assert-CertTest ($Previous -eq $v1) 'Only the old key can be retired'
        $calls.Add('retire')
    }

    Assert-CertFailure { Invoke-LabCertificate -Action Retire -Config $config } 'Active predecessor' 'Unexpected active'
    $bindings.native = 'A' * 40
    Assert-CertFailure { Invoke-LabCertificate -Action Switch -Config $config } 'Foreign binding' 'Unexpected active'
    Assert-CertTest ($calls.Count -eq 0) 'No modifications on precondition failure'
    $bindings.native = $v1
    $null = Invoke-LabCertificate -Action Switch -Config $config
    Assert-CertTest (($calls -join ',') -eq 'cluster,native,wow') 'Cluster first, both local views'
    $null = Invoke-LabCertificate -Action Switch -Config $config
    $result = Invoke-LabCertificate -Action Check -Config $config
    Assert-CertTest ($calls.Count -eq 3 -and $result.thumbprint -eq $v2) 'Idempotent switch and readback'
    $env:COMPUTERNAME = 'CN01'
    $bindings = [ordered]@{ native = $v2 }
    $reverse = [pscustomobject]@{ thumbprint = $v1; previous = $v2 }
    $null = Invoke-LabCertificate -Action Switch -Config $reverse
    Assert-CertTest ($bindings.native -eq $v1 -and $calls[-1] -eq 'native') 'Compute rollback'
    $null = Invoke-LabCertificate -Action Switch -Config $config
    $null = Invoke-LabCertificate -Action Retire -Config $config
    Assert-CertTest ($calls[-1] -eq 'retire') 'Retirement after switch'
    $config.previous = $v2
    Assert-CertFailure { Invoke-LabCertificate -Action Retire -Config $config } 'Retiring current key' 'distinct'
    $config.previous = 'bad'
    Assert-CertFailure { Invoke-LabCertificate -Action Switch -Config $config } 'Malformed predecessor' 'distinct'
    'PASS Certificates: self-signed PFX, CA-issued leaves, AD membership, SANs, chain gates and retirement'
} finally {
    $env:COMPUTERNAME = $oldComputer
    Remove-Item -LiteralPath $dir -Recurse -Force
}
