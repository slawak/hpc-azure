#requires -Version 7.4
# Dot-source on the protected management station. Keep the node and operator policy identical.
using namespace System.Security.Cryptography
using namespace System.Security.Cryptography.Pkcs
using namespace System.Security.Cryptography.X509Certificates

Add-Type -AssemblyName System.Security.Cryptography.Pkcs -ErrorAction Stop
. (Join-Path $PSScriptRoot '../Operations/Certificate.ps1')

function Assert-HpcPkiInventory {
    param([Parameter(Mandatory)]$Cluster)
    if ($Cluster.Name -notmatch '\A[a-z][a-z0-9-]{0,31}\z' -or
        $Cluster.Domain -notmatch '\A(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}\z' -or
        $Cluster.Computes -isnot [array] -or $Cluster.Computes.Count -notin (1..8) -or
        $Cluster.MinDays -notin (1..365)) {
        throw 'Missing or invalid cluster inventory.'
    }
    $seen = @{}
    foreach ($hostName in @($Cluster.Head) + @($Cluster.Computes)) {
        if ($hostName -notmatch '\A[a-z](?:[a-z0-9-]{0,13}[a-z0-9])?\z' -or
            "$hostName.$($Cluster.Domain)".Length -gt 253 -or $seen[$hostName]) {
            throw 'Invalid or duplicate server name.'
        }
        $seen[$hostName] = $true
    }
}

function Assert-HpcAuthorityPins {
    param($Cluster)
    foreach ($name in 'IssuerSha256','RootSha256') {
        $pins = $Cluster.$name
        if ($pins -isnot [array] -or !$pins.Count) { throw "Missing $name for CA request." }
        foreach ($pin in $pins) {
            if ($pin -notmatch '\A[0-9a-f]{64}\z' -or $pin -match '^0+$') { throw "Invalid $name." }
        }
    }
}

function New-HpcPkiRequest {
    param($Cluster, [RSA]$Key)
    Assert-HpcPkiInventory $Cluster
    $req = [CertificateRequest]::new("CN=$($Cluster.Head)", $Key, 'SHA256', [RSASignaturePadding]::Pkcs1)
    $req.CertificateExtensions.Add([X509BasicConstraintsExtension]::new($false,$false,0,$true))
    $req.CertificateExtensions.Add([X509KeyUsageExtension]::new('DigitalSignature, KeyEncipherment',$true))
    $eku = [OidCollection]::new()
    foreach ($oid in '1.3.6.1.5.5.7.3.1','1.3.6.1.5.5.7.3.2') {
        $null = $eku.Add([Oid]::new($oid))
    }
    $req.CertificateExtensions.Add([X509EnhancedKeyUsageExtension]::new($eku,$false))
    $san = [SubjectAlternativeNameBuilder]::new()
    # Match the strict PKCS#10 policy on CA01. Short names first, then lowercase FQDNs.
    $nodes = @($Cluster.Head) + @($Cluster.Computes)
    foreach ($server in $nodes) { $san.AddDnsName($server) }
    foreach ($server in $nodes) { $san.AddDnsName("$server.$($Cluster.Domain)".ToLowerInvariant()) }
    $req.CertificateExtensions.Add($san.Build())
    return $req
}

# Adapted from the reviewed 8364 transport. Repackage only the selected leaf and
# its matching private key, never externally supplied provider or trust attributes.
# https://learn.microsoft.com/dotnet/api/system.security.cryptography.pkcs.pkcs12builder
function Export-HpcTransportPfx {
    param([X509Certificate2]$Certificate, [RSA]$Key, [string]$Password)
    $sha = [HashAlgorithmName]::SHA256
    $pbe = [PbeParameters]::new('Aes256Cbc',$sha,100000)
    $contents = [Pkcs12SafeContents]::new()
    $keyBag = $contents.AddShroudedKey($Key,$Password,$pbe)
    $provider = [System.Formats.Asn1.AsnWriter]::new('DER')
    $provider.WriteCharacterString('BMPString','Microsoft Enhanced RSA and AES Cryptographic Provider')
    $null = $keyBag.Attributes.Add([AsnEncodedData]::new('1.3.6.1.4.1.311.17.1',$provider.Encode()))
    $leaf = $contents.AddCertificate($Certificate)
    $id = [Pkcs9LocalKeyId]::new($Certificate.GetCertHash($sha))
    $null = $keyBag.Attributes.Add($id)
    $null = $leaf.Attributes.Add($id)
    $builder = [Pkcs12Builder]::new()
    $builder.AddSafeContentsUnencrypted($contents)
    $builder.SealWithMac($Password,$sha,100000)
    return ,$builder.Encode()
}

function New-HpcGenerationRecord {
    param($Cluster, $Source, $Trust, $Thumbprint, $LeafSha256, $Pfx, $Password)
    Assert-HpcPkiInventory $Cluster
    $record = [pscustomobject]@{
        PSTypeName = 'Hpc.CertificateGeneration'
        Name = $Cluster.Name
        Id = [guid]::NewGuid().ToString('N')
        Source = $Source
        Trust = $Trust
        Thumbprint = $Thumbprint.ToUpperInvariant()
        LeafSha256 = $LeafSha256.ToUpperInvariant()
        Pfx = $Pfx
        Password = $Password
    }
    # Standard formatting omits secrets. Never serialize the object itself.
    $fields = [string[]]@('Name','Id','Source','Trust','Thumbprint','LeafSha256')
    $display = [System.Management.Automation.PSPropertySet]::new('DefaultDisplayPropertySet',$fields)
    $record | Add-Member -MemberType MemberSet -Name PSStandardMembers -Value @($display)
    return $record
}

function Clear-HpcGenerationSecret {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Generation)
    if ($null -ne $Generation.Pfx) {
        [Array]::Clear($Generation.Pfx,0,$Generation.Pfx.Length)
        $Generation.Pfx = $null
    }
    if ($null -ne $Generation.Password) {
        $Generation.Password.Dispose()
        $Generation.Password = $null
    }
}

function ConvertTo-HpcGeneration {
    param($Cluster, $Source, $Trust, [X509Certificate2]$Certificate, [RSA]$Key, $ExpectedLeafSha256, [X509Certificate2[]]$ExtraStore)
    $pin = Get-HpcLeafSha256 -Certificate $Certificate
    if ($ExpectedLeafSha256 -and $pin -ne $ExpectedLeafSha256) { throw 'Unapproved leaf SHA-256.' }
    if (!$Key) { throw 'RSA private key required.' }
    $public = [RSACertificateExtensions]::GetRSAPublicKey($Certificate)
    try {
        # Verify possession instead of trusting a matching bag identifier.
        $challenge = [RandomNumberGenerator]::GetBytes(32)
        $signature = $Key.SignData($challenge,'SHA256',[RSASignaturePadding]::Pkcs1)
        if (!$public -or !$public.VerifyData($challenge,$signature,'SHA256',[RSASignaturePadding]::Pkcs1)) {
            throw 'Certificate does not match the key.'
        }
    } finally { if ($public) { $public.Dispose() } }
    Assert-HpcLeafProfile -Certificate $Certificate -Cluster $Cluster -Trust $Trust -ExtraStore $ExtraStore
    $password = [Convert]::ToBase64String([RandomNumberGenerator]::GetBytes(32))
    try {
        $pfx = Export-HpcTransportPfx $Certificate $Key $password
        $secure = ConvertTo-SecureString $password -AsPlainText -Force
        New-HpcGenerationRecord $Cluster $Source $Trust $Certificate.Thumbprint $pin $pfx $secure
    } finally { $password = $null }
}

function New-HpcSelfSignedCertificate {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Cluster,[ValidateRange(1,3650)][int]$ValidityDays=90)
    $ErrorActionPreference = 'Stop'
    $key = [RSA]::Create(2048)
    $cert = $null
    try {
        $req = New-HpcPkiRequest $Cluster $key
        $start = [DateTimeOffset]::UtcNow.AddMinutes(-5)
        $cert = $req.CreateSelfSigned($start,$start.AddDays($ValidityDays))
        ConvertTo-HpcGeneration $Cluster SelfSigned SelfSigned $cert $key
    } finally {
        if ($cert) { $cert.Dispose() }
        $key.Dispose()
    }
}

# ExistingStore is only an intent. Every target validates its local certificate,
# private key, provider, ACLs and trust chain before the coordinator can switch.
function Register-HpcExistingCertificate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Cluster,
        [Parameter(Mandatory)][ValidatePattern('\A[0-9a-f]{40}\z')][string]$Thumbprint,
        [Parameter(Mandatory)][ValidatePattern('\A[0-9a-f]{64}\z')][string]$LeafSha256,
        [Parameter(Mandatory)][ValidateSet('CA','SelfSigned')][string]$Trust
    )
    $ErrorActionPreference = 'Stop'
    if ($Trust -eq 'CA') { Assert-HpcAuthorityPins $Cluster }
    $mode = if ($Trust -eq 'CA') { 'CA' } else { 'SelfSigned' }
    New-HpcGenerationRecord $Cluster ExistingStore $mode $Thumbprint $LeafSha256 $null $null
}

function Read-HpcPkiFile {
    [CmdletBinding()]
    param([string]$Path)
    $file = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($file -isnot [IO.FileInfo] -or $file.Length -le 0 -or
        $file.Length -gt 1MB -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Expected a regular file of at most 1 MiB.'
    }
    return ,[IO.File]::ReadAllBytes($file.FullName)
}

function Write-HpcPkiFile {
    param([string]$Path,[byte[]]$Data)
    $options = [IO.FileStreamOptions]::new()
    $options.Mode = 'CreateNew'
    $options.Access = 'Write'
    $options.Share = 'None'
    if (!$IsWindows) { $options.UnixCreateMode = 'UserRead, UserWrite' }
    $stream = [IO.FileStream]::new($Path,$options)
    try { $stream.Write($Data,0,$Data.Length) } finally { $stream.Dispose() }
}

# https://learn.microsoft.com/dotnet/api/system.security.cryptography.pkcs.pkcs12info
# Count bags too. An X509Certificate2Collection alone can hide orphan key bags.
function Assert-HpcInputPfx {
    param([byte[]]$Data,[string]$Password)
    $length = 0
    $pfx = [Pkcs12Info]::Decode([ReadOnlyMemory[byte]]::new($Data),[ref]$length,$true)
    if ($length -ne $Data.Length -or $pfx.IntegrityMode -ne 'Password' -or !$pfx.VerifyMac($Password)) {
        throw 'Invalid PKCS#12 integrity.'
    }
    $keys = 0
    foreach ($contents in $pfx.AuthenticatedSafe) {
        if ($contents.ConfidentialityMode -eq 'Password') { $contents.Decrypt($Password) }
        foreach ($bag in $contents.GetBags()) {
            if ($bag -is [Pkcs12ShroudedKeyBag]) { $keys++ }
            elseif ($bag -isnot [Pkcs12CertBag]) { throw 'Unexpected PKCS#12 bag or unencrypted private key.' }
        }
    }
    if ($keys -ne 1) { throw 'Exactly one encrypted key is required.' }
}

# Lab sources require a direct, explicitly pinned issuer. The chain gate
# independently verifies that the certificate was issued by this exact root.
function Assert-HpcLabIssuer($Cluster,$Leaf) {
    if ($Cluster.RootSha256.Count -ne 1 -or $Cluster.IssuerSha256.Count -ne 1 -or
        $Cluster.IssuerSha256[0] -ine $Cluster.RootSha256[0] -or
        $Leaf.Issuer -cnotmatch '^CN=HPC10-[a-f0-9]{32}\z' -or
        !$Leaf.Extensions['2.5.29.31']) { throw 'Expected a direct lab issuer with revocation information.' }
}

function Import-HpcExternalCertificate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Cluster,
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][securestring]$Password,
        [Parameter(Mandatory)][ValidateSet('CA','SelfSigned')][string]$Trust,
        [Parameter(Mandatory)][ValidatePattern('\A[0-9a-f]{64}\z')][string]$ExpectedLeafSha256,
        [ValidateSet('ExternalPfx','LabPfx')][string]$Source='ExternalPfx'
    )
    $ErrorActionPreference = 'Stop'
    Assert-HpcPkiInventory $Cluster
    if ($Trust -eq 'CA') { Assert-HpcAuthorityPins $Cluster }
    if (!$Password.Length) { throw 'Password-protected PFX required.' }
    $data = Read-HpcPkiFile $Path
    $certs = [X509Certificate2Collection]::new()
    $key = $null
    try {
        $plain = [Net.NetworkCredential]::new('', $Password).Password
        try {
            Assert-HpcInputPfx $data $plain
            $certs.Import($data,$plain,[X509KeyStorageFlags]'EphemeralKeySet,Exportable')
        } finally { $plain = $null }
        $leaves = @($certs | Where-Object HasPrivateKey)
        if ($leaves.Count -ne 1) { throw 'Exactly one certificate with a matching key is required.' }
        foreach ($other in $certs) {
            if (!$other.HasPrivateKey -and !$other.Extensions['2.5.29.19'].CertificateAuthority) {
                throw 'Unexpected extra end certificate in PFX.'
            }
        }
        # Extra chain entries are ignored. Provision trusted chains separately.
        $mode = if ($Trust -eq 'CA') { 'CA' } else { 'SelfSigned' }
        $key = [RSACertificateExtensions]::GetRSAPrivateKey($leaves[0])
        if ($Source -eq 'LabPfx') {
            if ($mode -ne 'CA') { throw 'The lab PFX requires CA trust.' }
            Assert-HpcLabIssuer $Cluster $leaves[0]
        }
        ConvertTo-HpcGeneration $Cluster $Source $mode $leaves[0] $key $ExpectedLeafSha256
    } finally {
        if ($key) { $key.Dispose() }
        foreach ($cert in $certs) { $cert.Dispose() }
        [Array]::Clear($data,0,$data.Length)
    }
}

# A DER PKCS#10 and a distinct encrypted PKCS#8 key let the operator close the
# console while waiting for the CA. Only the PKCS#10 leaves the private directory.
function New-HpcCertificateRequest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Cluster,
        [Parameter(Mandatory)][string]$RequestPath,
        [Parameter(Mandatory)][securestring]$KeyPassword
    )
    $ErrorActionPreference = 'Stop'
    Assert-HpcAuthorityPins $Cluster
    if ($KeyPassword.Length -lt 20) { throw 'Use a random request-key secret of at least 20 characters.' }
    $path = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($RequestPath)
    if ([IO.File]::Exists($path) -or [IO.File]::Exists("$path.submitted")) { throw 'Use a fresh request path.' }
    $key = [RSA]::Create(2048)
    try {
        $request = New-HpcPkiRequest $Cluster $key
        $data = $request.CreateSigningRequest()
        $pbe = [PbeParameters]::new('Aes256Cbc',[HashAlgorithmName]::SHA256,300000)
        $secret = [Net.NetworkCredential]::new('', $KeyPassword).Password
        $encrypted = $key.ExportEncryptedPkcs8PrivateKey($secret,$pbe)
        Write-HpcPkiFile "$path.pk8" $encrypted
        Write-HpcPkiFile $path $data
        [pscustomobject]@{
            Name=$Cluster.Name; RequestPath=$path
            RequestSha256=[Convert]::ToHexString([SHA256]::HashData($data))
        }
    } finally { $secret = $null; $key.Dispose() }
}

# The request uses deterministic PKCS#1 v1.5 signing. Rebuild the public request
# instead of trusting an adjacent metadata file or copying unverified SANs.
function Open-HpcRequestKey {
    param($Cluster,[string]$RequestPath,[securestring]$KeyPassword)
    $csr = Read-HpcPkiFile $RequestPath
    $data = Read-HpcPkiFile "$RequestPath.pk8"
    $key = [RSA]::Create()
    try {
        $secret = [Net.NetworkCredential]::new('', $KeyPassword).Password
        $count = 0
        $key.ImportEncryptedPkcs8PrivateKey($secret,$data,[ref]$count)
        $expected = (New-HpcPkiRequest $Cluster $key).CreateSigningRequest()
        if ($count -ne $data.Length -or
            [Convert]::ToBase64String($expected) -cne [Convert]::ToBase64String($csr)) {
            throw 'Request, encrypted key and current cluster inventory do not agree.'
        }
        return $key
    } catch { $key.Dispose(); throw }
    finally { $secret = $null }
}

function Read-HpcResponseCertificate {
    param([string]$CertificatePath)
    $data = Read-HpcPkiFile $CertificatePath
    if ($data[0] -eq 45) {
        $text = [Text.Encoding]::ASCII.GetString($data)
        if ($text -cnotmatch '\A-----BEGIN CERTIFICATE-----\s+([A-Za-z0-9+/=\r\n]+)\s+-----END CERTIFICATE-----\s*\z') {
            throw 'Expected one PEM-encoded X.509 certificate.'
        }
        $data = [Convert]::FromBase64String($Matches[1])
    }
    if ([X509Certificate2]::GetCertContentType($data) -ne 'Cert') {
        throw 'Expected a public X.509 response.'
    }
    $cert = [X509Certificate2]::new($data)
    if ($cert.HasPrivateKey -or
        [Convert]::ToBase64String($cert.RawData) -cne [Convert]::ToBase64String($data)) {
        $cert.Dispose()
        throw 'Unexpected certificate response format or trailing bytes.'
    }
    return $cert
}

function Complete-HpcCertificateRequest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Cluster,
        [Parameter(Mandatory)][string]$RequestPath,
        [Parameter(Mandatory)][securestring]$KeyPassword,
        [Parameter(Mandatory)][string]$CertificatePath,
        [Parameter(Mandatory)][ValidatePattern('\A[0-9a-f]{64}\z')][string]$ExpectedLeafSha256,
        [string]$ChainPath,
        [ValidateSet('ExternalCSR','LabCA','LabCSR')][string]$Source='ExternalCSR'
    )
    $ErrorActionPreference = 'Stop'
    Assert-HpcAuthorityPins $Cluster
    $key = Open-HpcRequestKey $Cluster $RequestPath $KeyPassword
    $leaf = $null
    $chain = [X509Certificate2Collection]::new()
    try {
        $leaf = Read-HpcResponseCertificate $CertificatePath
        if ($ChainPath) {
            $bytes = Read-HpcPkiFile $ChainPath
            if ([X509Certificate2]::GetCertContentType($bytes) -ne 'Pkcs7') { throw 'Expected DER PKCS#7.' }
            $chain.Import($bytes)
            if (!$chain.Count) { throw 'Empty PKCS#7 file.' }
            foreach ($cert in $chain) {
                if ($cert.HasPrivateKey -or !$cert.Extensions['2.5.29.19'].CertificateAuthority) {
                    throw 'Supply only public CA certificates in the optional chain file.'
                }
            }
        }
        if ($Source -ne 'ExternalCSR') { Assert-HpcLabIssuer $Cluster $leaf }
        ConvertTo-HpcGeneration $Cluster $Source CA $leaf $key $ExpectedLeafSha256 -ExtraStore @($chain)
    } finally {
        if ($leaf) { $leaf.Dispose() }
        foreach ($cert in $chain) { $cert.Dispose() }
        $key.Dispose()
    }
}

# Separate this seam for mock tests. In production use only the system utility.
# https://learn.microsoft.com/windows-server/administration/windows-commands/certreq_1
function Invoke-HpcCertReq {
    param([string[]]$Arguments)
    if (!$IsWindows -or ![Environment]::Is64BitProcess) { throw 'certreq requires Windows x64.' }
    $exe = Join-Path ([Environment]::SystemDirectory) 'certreq.exe'
    & $exe @Arguments | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'Review disposition on the CA before retrying.' }
}

function Request-HpcCaCertificate {
    [CmdletBinding(DefaultParameterSetName='Submit')]
    param(
        [Parameter(Mandatory)]$Cluster,
        [Parameter(Mandatory)][string]$RequestPath,
        [Parameter(Mandatory)][securestring]$KeyPassword,
        [Parameter(Mandatory)][string]$CertificatePath,
        [Parameter(Mandatory)][ValidatePattern('\A[a-z0-9][a-z0-9.-]*\\[a-z0-9][a-z0-9 ._()-]{0,127}\z')][string]$CA,
        [Parameter(Mandatory,ParameterSetName='Submit')][ValidatePattern('\A[a-z0-9][a-z0-9._-]{0,63}\z')][string]$Template,
        [Parameter(Mandatory,ParameterSetName='Retrieve')][ValidateRange(1,2147483647)][int]$RetrieveId
    )
    $ErrorActionPreference = 'Stop'
    Assert-HpcAuthorityPins $Cluster
    $path = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($RequestPath)
    $response = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($CertificatePath)
    if ([IO.File]::Exists($response) -or $response -in $path,"$path.pk8","$path.submitted") {
        throw 'Choose a fresh output file for the CA response.'
    }
    if ($PSCmdlet.ParameterSetName -eq 'Submit' -and ![IO.File]::Exists($path)) {
        $null = New-HpcCertificateRequest -Cluster $Cluster -RequestPath $path -KeyPassword $KeyPassword
    }
    $key = Open-HpcRequestKey $Cluster $path $KeyPassword
    $cert = $null
    try {
        $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        $identity = [Text.Encoding]::UTF8.GetBytes("$CA`n$hash")
        if ($PSCmdlet.ParameterSetName -eq 'Submit') {
            # Reserve before submission. A timeout is not permission to issue twice.
            if ([IO.File]::Exists("$path.submitted")) { throw 'Submission already exists. Review the CA disposition.' }
            Write-HpcPkiFile "$path.submitted" $identity
            Invoke-HpcCertReq @('-submit','-q','-binary','-config',$CA,'-attrib',"CertificateTemplate:$Template",$path,$response)
        } else {
            $saved = Read-HpcPkiFile "$path.submitted"
            if ([Convert]::ToBase64String($saved) -cne [Convert]::ToBase64String($identity)) {
                throw 'Authority or request differs from the original submission.'
            }
            Invoke-HpcCertReq @('-retrieve','-q','-binary','-config',$CA,"$RetrieveId",$response)
        }
        if (![IO.File]::Exists($response)) {
            throw 'No certificate returned. Check the request ID and use -RetrieveId after approval.'
        }
        $cert = Read-HpcResponseCertificate $response
        ConvertTo-HpcGeneration $Cluster EnterpriseCA CA $cert $key
    } finally {
        if ($cert) { $cert.Dispose() }
        $key.Dispose()
    }
}
