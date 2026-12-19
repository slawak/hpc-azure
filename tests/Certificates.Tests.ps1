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
        foreach ($variant in 'workgroup','foreign') {
            # Real signed certificates with the wrong SAN set must fail the PS 5.1 policy.
            $request = [Security.Cryptography.X509Certificates.CertificateRequest]::new(
                'CN=HN01', $private, [Security.Cryptography.HashAlgorithmName]::SHA256,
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
    'PASS Certificates: two encrypted PFXs, possession, AD member and DNS checks, simulated transitions'
} finally {
    $env:COMPUTERNAME = $oldComputer
    Remove-Item -LiteralPath $dir -Recurse -Force
}
