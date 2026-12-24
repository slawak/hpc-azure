#requires -Version 5.1
using namespace System.Security.Cryptography
using namespace System.Security.Cryptography.X509Certificates

# Shared validation works on the management station and on each node.
# Only Invoke-HpcNodeCertificate needs Windows PowerShell 5.1 / .NET Framework.
# One communication certificate per cluster, separate from the transport identity.
# https://learn.microsoft.com/powershell/high-performance-computing/step-1-prepare-for-your-deployment?view=hpc19-ps
function Get-HpcLeafSha256 {
    param([Parameter(Mandatory)][X509Certificate2]$Certificate)
    $hash = [SHA256]::Create()
    try { [BitConverter]::ToString($hash.ComputeHash($Certificate.RawData)).Replace('-', '') }
    finally { $hash.Dispose() }
}

# Windows PowerShell has no AsnReader. Read only the few definite-length
# fields needed for dNSName and for passing the original signed bytes to .NET.
function Read-HpcDerItem {
    param([byte[]]$Bytes, [ref]$Offset, [int]$Tag, [int]$Limit)
    $start = $Offset.Value
    if ($start + 2 -gt $Limit -or $Limit -gt $Bytes.Length -or $Bytes[$start] -ne $Tag) {
        throw 'Missing or unexpected certificate field.'
    }
    $p = $start + 2
    $length = [int]$Bytes[$start + 1]
    if ($length -ge 128) {
        $size = $length - 128
        if ($size -lt 1 -or $size -gt 3 -or $p + $size -gt $Limit -or !$Bytes[$p]) {
            throw 'Invalid DER length.'
        }
        $length = 0
        for ($i = 0; $i -lt $size; $i++) {
            $length = 256 * $length + $Bytes[$p]
            $p++
        }
        if ($length -lt 128) { throw 'Non-minimal DER length.' }
    }
    if ($p + $length -gt $Limit -or !$length) { throw 'Truncated or empty certificate field.' }
    $Offset.Value = $p + $length
    [pscustomobject]@{ Start = $start; Value = $p; Length = $length; End = $Offset.Value }
}

function Assert-HpcDnsNames {
    param([byte[]]$Bytes, $Cluster)
    $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($node in (@($Cluster.Head) + @($Cluster.Computes))) {
        if (!$names.Add($node) -or !$names.Add("$node.$($Cluster.Domain)")) {
            throw 'Duplicate host name in cluster inventory.'
        }
    }
    $i = 0
    $list = Read-HpcDerItem $Bytes ([ref]$i) 0x30 $Bytes.Length
    if ($list.End -ne $Bytes.Length) { throw 'Trailing SAN fields.' }
    $i = $list.Value
    while ($i -lt $list.End) {
        $item = Read-HpcDerItem $Bytes ([ref]$i) 0x82 $list.End
        $name = [Text.Encoding]::ASCII.GetString($Bytes, $item.Value, $item.Length)
        if ($name -cnotmatch '\A[a-zA-Z0-9.-]{1,253}\z' -or !$names.Remove($name)) {
            throw 'Unknown or duplicate DNS name in HPC certificate.'
        }
    }
    if ($names.Count) { throw 'Missing HPC DNS names.' }
}

function Assert-HpcSelfSignature {
    param([X509Certificate2]$Certificate, [RSA]$PublicKey, [string]$HashName)
    if ([Convert]::ToBase64String($Certificate.SubjectName.RawData) -cne
        [Convert]::ToBase64String($Certificate.IssuerName.RawData)) {
        throw 'Self-signed certificate has a different issuer.'
    }
    $raw = $Certificate.RawData
    $i = 0
    $seq = Read-HpcDerItem $raw ([ref]$i) 0x30 $raw.Length
    $i = $seq.Value
    $tbs = Read-HpcDerItem $raw ([ref]$i) 0x30 $seq.End
    $null = Read-HpcDerItem $raw ([ref]$i) 0x30 $seq.End
    $bits = Read-HpcDerItem $raw ([ref]$i) 0x03 $seq.End
    if ($seq.End -ne $raw.Length -or $bits.End -ne $seq.End -or $raw[$bits.Value] -ne 0 -or
        $bits.Length -ne (1 + $PublicKey.ExportParameters($false).Modulus.Length)) { throw 'Malformed RSA signature.' }
    [byte[]]$signature = $raw[($bits.Value + 1)..($bits.End - 1)]
    if (!$PublicKey.VerifyData($raw, $tbs.Start, ($tbs.End - $tbs.Start), $signature,
            [HashAlgorithmName]::new($HashName), [RSASignaturePadding]::Pkcs1)) {
        throw 'Invalid self-signature.'
    }
}

function Assert-HpcIssuerChain {
    param([X509Certificate2]$Certificate, $Cluster, [X509Certificate2[]]$ExtraStore)
    # https://learn.microsoft.com/dotnet/api/system.security.cryptography.x509certificates.x509chain.-ctor
    $chain = [X509Chain]::new($true)
    try {
        $chain.ChainPolicy.RevocationMode = 'Online'
        $chain.ChainPolicy.RevocationFlag = 'ExcludeRoot'
        $chain.ChainPolicy.VerificationFlags = 'NoFlag'
        $chain.ChainPolicy.UrlRetrievalTimeout = [TimeSpan]::FromSeconds(15)
        foreach ($usage in '1.3.6.1.5.5.7.3.1','1.3.6.1.5.5.7.3.2') {
            $null = $chain.ChainPolicy.ApplicationPolicy.Add([Oid]::new($usage))
        }
        foreach ($extra in $ExtraStore) { $null = $chain.ChainPolicy.ExtraStore.Add($extra) }
        if (!$chain.Build($Certificate) -or $chain.ChainElements.Count -lt 2) {
            throw 'CA chain, validity or revocation status is not acceptable.'
        }
        $root = $chain.ChainElements[$chain.ChainElements.Count - 1].Certificate
        $issuer = $chain.ChainElements[1].Certificate
        if ((Get-HpcLeafSha256 $issuer) -notin @($Cluster.IssuerSha256) -or
            (Get-HpcLeafSha256 $root) -notin @($Cluster.RootSha256)) {
            throw 'Issuing CA or root is outside the approved cluster policy.'
        }
    } finally { $chain.Dispose() }
}

function Assert-HpcLeafProfile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][X509Certificate2]$Certificate,
        [Parameter(Mandatory)]$Cluster,
        [Parameter(Mandatory)][ValidateSet('CA','SelfSigned')][string]$Trust,
        [X509Certificate2[]]$ExtraStore,
        [ValidateRange(0,36500)][int]$MinimumDays = $Cluster.MinDays
    )
    $now = [DateTime]::UtcNow
    $heads = @("CN=$($Cluster.Head)", "CN=$($Cluster.Head).$($Cluster.Domain)")
    $hashes = @{ '1.2.840.113549.1.1.11'='SHA256'; '1.2.840.113549.1.1.12'='SHA384'; '1.2.840.113549.1.1.13'='SHA512' }
    $algorithm = $hashes[$Certificate.SignatureAlgorithm.Value]
    if (!$algorithm -or $Certificate.PublicKey.Oid.Value -ne '1.2.840.113549.1.1.1' -or
        $Certificate.Subject -notin $heads -or
        $Certificate.NotBefore.ToUniversalTime() -gt $now -or
        $Certificate.NotAfter.ToUniversalTime() -le $now.AddDays($MinimumDays)) {
        throw 'Invalid HPC subject, signature algorithm or validity window.'
    }
    $extensions = $Certificate.Extensions
    $required = @('2.5.29.19','2.5.29.15','2.5.29.37','2.5.29.17')
    $seen = @{}
    foreach ($ext in $extensions) {
        $id = $ext.Oid.Value
        if ($seen[$id] -or ($ext.Critical -and $id -notin $required)) {
            throw 'Duplicate or unsupported critical certificate extension.'
        }
        $seen[$id] = $true
    }
    foreach ($id in $required) {
        if (!$seen[$id]) { throw 'Incomplete HPC certificate extensions.' }
    }
    $eku = @($extensions['2.5.29.37'].EnhancedKeyUsages | ForEach-Object { $_.Value })
    if ($extensions['2.5.29.19'].CertificateAuthority -or $extensions['2.5.29.19'].HasPathLengthConstraint -or
        [int]$extensions['2.5.29.15'].KeyUsages -ne 0xA0 -or $eku.Count -ne 2 -or
        '1.3.6.1.5.5.7.3.1' -notin $eku -or '1.3.6.1.5.5.7.3.2' -notin $eku) {
        throw 'Expected an end entity with the approved HPC KU and EKUs.'
    }
    Assert-HpcDnsNames $extensions['2.5.29.17'].RawData $Cluster
    $public = [RSACertificateExtensions]::GetRSAPublicKey($Certificate)
    try {
        if (!$public) { throw 'Missing HPC public key.' }
        $modulus = $public.ExportParameters($false).Modulus
        if ($modulus.Length -notin 256,384,512 -or $modulus[0] -lt 128) { throw 'Unsupported HPC public key.' }
        if ($Trust -eq 'SelfSigned') { Assert-HpcSelfSignature $Certificate $public $algorithm }
        else { Assert-HpcIssuerChain $Certificate $Cluster $ExtraStore }
    } finally { if ($public) { $public.Dispose() } }
}

function Assert-HpcGenerationMetadata {
    param($Generation, $Cluster)
    foreach ($field in 'Name','Id','Thumbprint','LeafSha256','Source','Trust') {
        if ($Generation.$field -isnot [string]) { throw 'Invalid HPC certificate generation.' }
    }
    if ($Generation.Name -ine $Cluster.Name -or
        $Generation.Id -notmatch '\A[0-9a-f]{32}\z' -or
        $Generation.Thumbprint -notmatch '\A[0-9a-f]{40}\z' -or
        $Generation.LeafSha256 -notmatch '\A[0-9a-f]{64}\z' -or
        $Generation.Source -notin 'SelfSigned','EnterpriseCA','ExternalPfx','ExternalCSR','ExistingStore','LabCA','LabPfx','LabCSR' -or
        $Generation.Trust -notin 'SelfSigned','CA' -or
        ($Generation.Source -eq 'SelfSigned' -and $Generation.Trust -ne 'SelfSigned') -or
        ($Generation.Source -in 'EnterpriseCA','ExternalCSR','LabCA','LabPfx','LabCSR' -and $Generation.Trust -ne 'CA')) {
        throw 'Invalid HPC certificate generation.'
    }
}

function Assert-HpcNodeLeaf {
    param($Certificate, $Cluster, $Generation, [int]$Days)
    if (!$Certificate.HasPrivateKey -or $Certificate.Thumbprint -ne $Generation.Thumbprint -or
        (Get-HpcLeafSha256 $Certificate) -ne $Generation.LeafSha256) {
        throw 'Missing private key or mismatched certificate identity.'
    }
    # Negative days is internal to Retire. The receipt pins the exact DER bytes
    # already validated at Stage, even when the previous generation has expired.
    if ($Days -ge 0) {
        Assert-HpcLeafProfile $Certificate $Cluster $Generation.Trust -MinimumDays $Days
    }
}

function Add-HpcMachineCertificate {
    param([string]$StoreName, [X509Certificate2]$Certificate, [string]$Label)
    $store = [X509Store]::new($StoreName, 'LocalMachine')
    try {
        $store.Open('ReadWrite')
        $Certificate.FriendlyName = $Label
        $store.Add($Certificate)
    } finally { $store.Dispose() }
}

function Get-HpcMachineKeyPath {
    param($Key)
    if ($Key -isnot [RSACryptoServiceProvider]) { throw 'Expected legacy RSA CSP.' }
    $info = $Key.CspKeyContainerInfo
    if (!$info.MachineKeyStore -or $info.Exportable -or [int]$info.KeyNumber -ne 1 -or
        $info.ProviderType -ne 24 -or
        $info.ProviderName -ne 'Microsoft Enhanced RSA and AES Cryptographic Provider' -or
        $info.UniqueKeyContainerName -notmatch '\A[a-z0-9_-]+\z') {
        throw 'Expected a non-exportable machine key with AT_KEYEXCHANGE on the HPC CSP.'
    }
    Join-Path "$env:ProgramData\Microsoft\Crypto\RSA\MachineKeys" $info.UniqueKeyContainerName
}

function Assert-HpcMachineKeyAcl {
    param([string]$Path)
    if ((Get-Item -LiteralPath $Path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw 'The machine key path is redirected.'
    }
    $acl = Get-Acl -LiteralPath $Path
    $rules = $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])
    $ids = @($rules | ForEach-Object { $_.IdentityReference.Value })
    if ($acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin 'S-1-5-18','S-1-5-32-544' -or
        !$acl.AreAccessRulesProtected -or $ids.Count -ne 2 -or 'S-1-5-18' -notin $ids -or
        'S-1-5-32-544' -notin $ids) { throw 'Unexpected machine key ACL.' }
    foreach ($rule in $rules) {
        if ($rule.AccessControlType -ne 'Allow' -or
            $rule.FileSystemRights -ne [Security.AccessControl.FileSystemRights]::FullControl) {
            throw 'Unexpected machine key access rule.'
        }
    }
}

function Add-HpcNodeKey {
    param([X509Certificate2]$Source, [string]$Label)
    # A unique, non-exportable local key. Reusing an existing container could
    # overwrite the active credential on a failed or repeated deployment.
    # https://learn.microsoft.com/dotnet/api/system.security.cryptography.cspproviderflags
    $container = "$Label-$([guid]::NewGuid().ToString('N'))"
    $options = [CspParameters]::new(24, 'Microsoft Enhanced RSA and AES Cryptographic Provider', $container)
    $options.KeyNumber = 1
    $options.Flags = 'UseMachineKeyStore,UseNonExportableKey,NoPrompt'
    $sourceKey = [RSACertificateExtensions]::GetRSAPrivateKey($Source)
    $localKey = [RSACryptoServiceProvider]::new($options)
    $leaf = [X509Certificate2]::new($Source.RawData)
    try {
        $localKey.PersistKeyInCsp = $false
        $private = $sourceKey.ExportParameters($true)
        try { $localKey.ImportParameters($private) }
        finally {
            foreach ($part in 'D','P','Q','DP','DQ','InverseQ') {
                [Array]::Clear($private.$part, 0, $private.$part.Length)
            }
        }
        $file = Get-HpcMachineKeyPath $localKey
        $acl = Get-Acl -LiteralPath $file
        if ($acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin 'S-1-5-18','S-1-5-32-544') {
            $acl.SetOwner([Security.Principal.SecurityIdentifier]::new('S-1-5-32-544'))
        }
        $acl.SetSecurityDescriptorSddlForm('D:P(A;;FA;;;SY)(A;;FA;;;BA)', 'Access')
        Set-Acl -LiteralPath $file -AclObject $acl
        Assert-HpcMachineKeyAcl $file
        # This setter requires .NET Framework. Do not run node steps in PowerShell Core.
        $leaf.PrivateKey = $localKey
        Add-HpcMachineCertificate My $leaf $Label
        $localKey.PersistKeyInCsp = $true
    } finally {
        $leaf.Dispose()
        $localKey.Dispose()
        $sourceKey.Dispose()
    }
}

function Import-HpcNodePfx {
    param($Cluster, $Generation, [byte[]]$Pfx, [securestring]$Password)
    if (!$Pfx -or !$Password -or !$Password.Length -or $Pfx.Length -gt 1048576) {
        throw 'Missing, empty or oversized PFX handoff.'
    }
    $pin = $Generation.Thumbprint
    if (Test-Path -LiteralPath "Cert:\LocalMachine\My\$pin") { throw 'Use ExistingStore for a preinstalled certificate.' }
    $rootPath = "Cert:\LocalMachine\Root\$pin"
    if (Test-Path -LiteralPath $rootPath) { throw 'The leaf already exists in machine Root.' }

    # The management package re-exports only the single, approved leaf. Never
    # promote a PFX-supplied root or intermediate to a trusted machine store.
    $all = [X509Certificate2Collection]::new()
    try {
        $flags = [X509KeyStorageFlags]::EphemeralKeySet
        $all.Import($Pfx, [Net.NetworkCredential]::new('', $Password).Password, $flags)
        if ($all.Count -ne 1) { throw 'Expected one normalized leaf in the PFX handoff.' }
        $source = $all[0]
        Assert-HpcNodeLeaf $source $Cluster $Generation $Cluster.MinDays
        $label = "HpcOps-$($Generation.Id)"
        # .NET Framework needs a temporary machine key to bridge to the legacy
        # provider. Dispose without PersistKeySet immediately after copying.
        $transfer = [X509Certificate2]::new($Pfx, $Password,
            [X509KeyStorageFlags]'MachineKeySet,Exportable')
        try {
            Assert-HpcNodeLeaf $transfer $Cluster $Generation $Cluster.MinDays
            Add-HpcNodeKey $transfer $label
        } finally { $transfer.Dispose() }
        if ($Generation.Trust -eq 'SelfSigned') {
            # Explicitly approved and self-verified end entity only, no CA key.
            $public = [X509Certificate2]::new($source.RawData)
            try { Add-HpcMachineCertificate Root $public $label }
            finally { $public.Dispose() }
        }
    } finally { foreach ($cert in $all) { $cert.Dispose() } }
}

function Get-HpcInstalledLeaf {
    param($Cluster, $Generation, [int]$Days)
    $pin = $Generation.Thumbprint
    $label = "HpcOps-$($Generation.Id)"
    $imported = $Generation.Source -ne 'ExistingStore'
    $rootPath = "Cert:\LocalMachine\Root\$pin"
    $leaf = Get-Item -LiteralPath "Cert:\LocalMachine\My\$pin" -ErrorAction Stop
    $public = $null
    $key = $null
    try {
        Assert-HpcNodeLeaf $leaf $Cluster $Generation $Days
        $key = $leaf.PrivateKey
        $file = Get-HpcMachineKeyPath $key
        if ($imported -and ($leaf.FriendlyName -cne $label -or
                $key.CspKeyContainerInfo.KeyContainerName -notlike "$label-*")) {
            throw 'Unexpected key ownership or label.'
        }
        Assert-HpcMachineKeyAcl $file
        # Compare actual machine key and leaf, also when the key was installed by a third party.
        if ($key.ToXmlString($false) -cne $leaf.PublicKey.Key.ToXmlString($false)) {
            throw 'Machine key does not match the certificate.'
        }
        if ($Generation.Trust -eq 'CA') {
            if (Test-Path -LiteralPath $rootPath) { throw 'CA-issued leaf must not be trusted directly.' }
        } else {
            $public = Get-Item -LiteralPath $rootPath -ErrorAction Stop
            if ($public.HasPrivateKey -or (Get-HpcLeafSha256 $public) -ne $Generation.LeafSha256 -or
                ($imported -and $public.FriendlyName -cne $label)) {
                throw 'Expected the pinned public self-signed leaf in machine Root.'
            }
        }
        [pscustomobject]@{
            MachineKey = [IO.Path]::GetFileName($file)
            NotAfterUtc = $leaf.NotAfter.ToUniversalTime().ToString('o')
        }
    } finally {
        if ($key) { $key.Dispose() }
        if ($public) { $public.Dispose() }
        $leaf.Dispose()
    }
}

function Confirm-HpcStageRecord {
    param($Cluster, $Generation, $StateRoot, [int]$Days, [switch]$Create)
    $installed = Get-HpcInstalledLeaf $Cluster $Generation $Days
    $record = [ordered]@{
        Cluster=$Cluster.Name; Node=$env:COMPUTERNAME; Id=$Generation.Id
        Thumbprint=$Generation.Thumbprint; LeafSha256=$Generation.LeafSha256
        Source=$Generation.Source; Trust=$Generation.Trust; MachineKey=$installed.MachineKey
    }
    $path = Join-Path $StateRoot "certificate-$($Generation.Id).json"
    if ($Create) {
        # CreateNew makes accidental reuse of an identifier fail closed.
        $bytes = [Text.Encoding]::UTF8.GetBytes(($record | ConvertTo-Json -Compress))
        $stream = [IO.File]::Open($path, 'CreateNew', 'Write', 'None')
        try { $stream.Write($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
    }
    $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
    if ($item.Length -gt 4096 -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Invalid certificate receipt.'
    }
    $stored = Get-Content -Raw -Encoding UTF8 -LiteralPath $path | ConvertFrom-Json
    foreach ($field in $record.Keys) {
        if ($stored.$field -isnot [string] -or $stored.$field -ne $record[$field]) {
            throw 'Different certificate ownership, generation or key.'
        }
    }
    return $installed
}

# Read both registry views, and the cluster settings only on the head.
# https://github.com/Azure/hpcpack-template/blob/dea762e0b8150a2fcf9788a8226a48e74f9cd366/Scripts/Update-HpcNodeCertificate.ps1#L317-L326
function Get-HpcNodeBindings {
    param($Cluster)
    $paths = @('HKLM:\SOFTWARE\Microsoft\HPC', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\HPC')
    $isHead = $env:COMPUTERNAME -eq $Cluster.Head
    $role = if ($isHead) { 'HN' } else { 'CN' }
    $local = Get-ItemProperty -LiteralPath $paths[0] -ErrorAction Stop
    if ($local.InstalledRole -notcontains $role -or $local.NonDomainRole -isnot [int] -or
        $local.NonDomainRole -ne 0 -or (!$isHead -and $local.ClusterConnectionString -ne $Cluster.Head)) {
        throw 'Unexpected node role, domain mode or HPC cluster.'
    }
    $values = [ordered]@{}
    foreach ($path in $paths) {
        if ($path -ne $paths[0] -and !(Test-Path -LiteralPath $path)) { continue }
        $key = Get-Item -LiteralPath $path -ErrorAction Stop
        if ($key.GetValue('TrustedClusterCertThumbprints')) { throw 'Multi-certificate binding is unsupported.' }
        $pin = $key.GetValue('SSLThumbprint')
        if ($path -eq $paths[0] -or $pin) { $values[$path] = $pin }
    }
    if ($isHead) {
        if (!(Get-Command Get-HpcClusterRegistry -ErrorAction SilentlyContinue)) {
            $root = [Environment]::GetEnvironmentVariable('CCP_HOME', 'Machine')
            if ($root -notmatch '\A[A-Za-z]:\\') { throw 'Missing local HPC installation.' }
            Import-Module (Join-Path $root 'Bin\ccppsh.dll') -Global -ErrorAction Stop
        }
        $properties = @(Get-HpcClusterRegistry -Scheduler $Cluster.Head -ErrorAction Stop)
        $active = @($properties | Where-Object { $_.Name -eq 'SSLThumbprint' })
        if ($active.Count -ne 1 -or ($properties | Where-Object {
                $_.Name -eq 'TrustedClusterCertThumbprints' -and $_.Value
            })) { throw 'Expected a single cluster certificate.' }
        $values['cluster'] = $active[0].Value
    }
    return $values
}

function Set-HpcNodeBindings {
    param($Cluster, $Bindings, [string]$Pin)
    # Set the cluster first while the head can still use its old local binding.
    if ($Bindings.Contains('cluster')) {
        $null = Set-HpcClusterRegistry -Scheduler $Cluster.Head -PropertyName SSLThumbprint -PropertyValue $Pin -ErrorAction Stop
    }
    foreach ($path in $Bindings.Keys) {
        if ($path -eq 'cluster') { continue }
        Set-ItemProperty -LiteralPath $path -Name SSLThumbprint -Value $Pin -ErrorAction Stop
        if ((Get-Item -LiteralPath $path).GetValue('SSLThumbprint') -ne $Pin) {
            throw 'Unexpected local binding after switch. Reconcile manually.'
        }
    }
}

function Remove-HpcOwnedLeaf {
    param($Cluster, $Previous, $StateRoot)
    if ($Previous.Source -notin 'SelfSigned','EnterpriseCA') {
        throw 'External certificates are retired by their owner.'
    }
    # Even an expired previous generation must still match its original
    # machine key, protected local ownership record and exact certificate.
    $null = Confirm-HpcStageRecord $Cluster $Previous $StateRoot -1
    $pin = $Previous.Thumbprint
    $my = "Cert:\LocalMachine\My\$pin"
    $root = "Cert:\LocalMachine\Root\$pin"
    if ($Previous.Trust -eq 'SelfSigned') { Remove-Item -LiteralPath $root -Confirm:$false -ErrorAction Stop }
    Remove-Item -LiteralPath $my -DeleteKey -Confirm:$false -ErrorAction Stop
    if ((Test-Path -LiteralPath $root) -or (Test-Path -LiteralPath $my)) {
        throw 'Retirement incomplete. Inspect the machine stores.'
    }
}

function Assert-HpcMachineContext {
    param($Cluster, [string]$StateRoot)
    if ($PSVersionTable.PSEdition -ne 'Desktop' -or ![Environment]::Is64BitProcess) {
        throw 'Use x64 Windows PowerShell 5.1 for machine certificate operations.'
    }
    $computer = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
    if (!$computer.PartOfDomain -or $computer.DomainRole -ne 3 -or
        $computer.Domain -ne $Cluster.Domain -or $computer.Name -ne $env:COMPUTERNAME -or
        $computer.Name -notin (@($Cluster.Head) + @($Cluster.Computes))) {
        throw 'Expected the approved domain member server.'
    }
    $item = Get-Item -LiteralPath $StateRoot -Force -ErrorAction Stop
    if (!$item.PSIsContainer -or $item.FullName -notmatch '\A[A-Za-z]:\\' -or
        ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Expected a protected local state directory.'
    }
}

function Invoke-HpcNodeCertificate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Stage','Test','Check','Switch','Retire')][string]$Action,
        [Parameter(Mandatory)]$Cluster,
        [Parameter(Mandatory)]$Generation,
        $Previous,
        [byte[]]$Pfx,
        [securestring]$Password,
        [Parameter(Mandatory)][string]$StateRoot
    )
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    Assert-HpcMachineContext $Cluster $StateRoot
    Assert-HpcGenerationMetadata $Generation $Cluster
    if ($Action -in 'Switch','Retire') {
        Assert-HpcGenerationMetadata $Previous $Cluster
        if ($Previous.Id -eq $Generation.Id -or $Previous.Thumbprint -eq $Generation.Thumbprint -or
            $Previous.LeafSha256 -eq $Generation.LeafSha256) { throw 'Expected two distinct generations.' }
    }
    if (($Pfx -or $Password) -and ($Action -ne 'Stage' -or $Generation.Source -eq 'ExistingStore')) {
        throw 'Unexpected private key payload.'
    }
    $create = $false
    if ($Action -eq 'Stage') {
        $record = Join-Path $StateRoot "certificate-$($Generation.Id).json"
        $create = !(Test-Path -LiteralPath $record)
        if ($create -and $Generation.Source -ne 'ExistingStore') {
            Import-HpcNodePfx $Cluster $Generation $Pfx $Password
        }
    }
    $days = if ($Action -eq 'Check') { 0 } else { $Cluster.MinDays }
    $installed = Confirm-HpcStageRecord $Cluster $Generation $StateRoot $days -Create:$create
    if ($Action -notin 'Stage','Test') {
        $expected = $Generation.Thumbprint
        if ($Action -eq 'Switch') {
            $null = Confirm-HpcStageRecord $Cluster $Previous $StateRoot 0
            $expected = $Previous.Thumbprint
        }
        $bindings = Get-HpcNodeBindings $Cluster
        if (!$bindings.Count) { throw 'Missing HPC binding.' }
        foreach ($pin in $bindings.Values) {
            if ($pin -isnot [string] -or $pin -ne $expected) {
                throw 'Unexpected or mixed bindings. Reconcile before continuing.'
            }
        }
        if ($Action -eq 'Switch') { Set-HpcNodeBindings $Cluster $bindings $Generation.Thumbprint }
        if ($Action -eq 'Retire') { Remove-HpcOwnedLeaf $Cluster $Previous $StateRoot }
    }
    # Switch is a pending change until SCCM restarts the server and Check succeeds.
    [pscustomobject]@{
        Action = $Action; Computer = $env:COMPUTERNAME; Id = $Generation.Id
        Thumbprint = $Generation.Thumbprint; Source = $Generation.Source
        NotAfterUtc = $installed.NotAfterUtc
    }
}
