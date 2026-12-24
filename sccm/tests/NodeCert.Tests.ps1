#requires -Version 7.4
using namespace System.Security.Cryptography
using namespace System.Security.Cryptography.X509Certificates

# In-memory X.509 data and a private temporary directory. Never use a real
# Windows certificate store, machine key, registry, cluster or CA in this suite.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../Operations/Certificate.ps1"

function Assert-Rejected {
    param([string]$Expected,[scriptblock]$Block)
    try { $null = & $Block }
    catch {
        if ($_.Exception.Message -notlike "*$Expected*") { throw }
        return
    }
    throw "Accepted an invalid request, expected $Expected"
}

$profile = [pscustomobject]@{
    Name = 'Research'; Domain = 'compute.example.org'; Head = 'MAIN'
    Computes = @(1..8 | ForEach-Object { 'NODE{0:d2}' -f $_ })
    MinDays = 30; RootSha256 = @(); IssuerSha256 = @()
}
function New-TestLeaf([RSA]$Key,[string]$Variant) {
    $request = [CertificateRequest]::new("CN=$($profile.Head).$($profile.Domain)", $Key, [HashAlgorithmName]::SHA256, [RSASignaturePadding]::Pkcs1)
    $request.CertificateExtensions.Add([X509BasicConstraintsExtension]::new(($Variant -eq 'CA'),$false,0,$true))
    $request.CertificateExtensions.Add([X509KeyUsageExtension]::new('DigitalSignature, KeyEncipherment',$true))
    $oids = [OidCollection]::new()
    $null = $oids.Add([Oid]::new('1.3.6.1.5.5.7.3.1'))
    if ($Variant -ne 'no-client') { $null = $oids.Add([Oid]::new('1.3.6.1.5.5.7.3.2')) }
    $request.CertificateExtensions.Add([X509EnhancedKeyUsageExtension]::new($oids,$false))
    $san = [SubjectAlternativeNameBuilder]::new()
    foreach ($hostName in $profile.Computes + @($profile.Head)) {
        $san.AddDnsName("$hostName.$($profile.Domain)")
        if ($Variant -eq 'missing' -and $hostName -eq $profile.Head) { continue }
        $san.AddDnsName($hostName.ToLowerInvariant())
    }
    if ($Variant -eq 'duplicate') { $san.AddDnsName($profile.Head) }
    if ($Variant -eq 'other-type') { $san.AddIpAddress([ipaddress]'192.0.2.3') }
    if ($Variant -eq 'extra') { $san.AddDnsName('extra') }
    $request.CertificateExtensions.Add($san.Build())
    if ($Variant -eq 'unknown') {
        $request.CertificateExtensions.Add([X509Extension]::new('1.2.3.4',[byte[]](5,0),$true))
    }
    $start = [DateTimeOffset]::UtcNow.AddMinutes(-1)
    $request.CreateSelfSigned($start,$start.AddDays(90))
}

$key = [RSA]::Create(2048)
try {
    $leaf = New-TestLeaf $key normal
    try {
        Assert-HpcLeafProfile $leaf $profile SelfSigned
        Assert-Rejected 'validity' { Assert-HpcLeafProfile $leaf $profile SelfSigned -MinimumDays 91 }
        $raw = $leaf.RawData
        $raw[-1] = $raw[-1] -bxor 1
        $bad = [X509Certificate2]::new($raw)
        try { Assert-Rejected 'self-signature' { Assert-HpcLeafProfile $bad $profile SelfSigned } }
        finally { $bad.Dispose() }
        $pinned = [pscustomobject]@{Thumbprint=$leaf.Thumbprint; LeafSha256=Get-HpcLeafSha256 $leaf; Trust='SelfSigned'}
        Assert-HpcNodeLeaf $leaf $profile $pinned 30
        $onlyPublic = [X509Certificate2]::new($leaf.RawData)
        try { Assert-Rejected 'private key' { Assert-HpcNodeLeaf $onlyPublic $profile $pinned 0 } }
        finally { $onlyPublic.Dispose() }
        $pinned.LeafSha256 = '1'*64
        Assert-Rejected 'identity' { Assert-HpcNodeLeaf $leaf $profile $pinned 0 }
    } finally { $leaf.Dispose() }
    $rejections = @{
        CA='end entity'; 'no-client'='end entity'; missing='Missing HPC DNS'; duplicate='duplicate DNS'
        'other-type'='unexpected certificate field'; extra='Unknown or duplicate'; unknown='critical'
    }
    foreach ($variant in $rejections.Keys) {
        $leaf = New-TestLeaf $key $variant
        try { Assert-Rejected $rejections[$variant] { Assert-HpcLeafProfile $leaf $profile SelfSigned } }
        finally { $leaf.Dispose() }
    }
} finally { $key.Dispose() }
'PASS actual RSA leaf profile, eighteen mixed-case reordered SANs, key presence, signature, EKU and DER checks'

function New-TestGeneration([string]$Tag,[string]$Source) {
    [pscustomobject]@{
        Id=($Tag*32); Trust='SelfSigned'; Source=$Source
        Thumbprint=($Tag*40); LeafSha256=($Tag*64); Name=$profile.Name
    }
}

# Bind the mocks to this invocation, so no commands are shadowed in the parent session.
$folder = [IO.Directory]::CreateTempSubdirectory('hpc-cert-').FullName
$savedComputer = $env:COMPUTERNAME
try {
    & {
        $env:COMPUTERNAME = $profile.Head
        $current = New-TestGeneration a SelfSigned
        $next = New-TestGeneration b ExternalPfx
        $local = New-TestGeneration c ExistingStore
        $main = 'HKLM:\SOFTWARE\Microsoft\HPC'
        $wow = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\HPC'
        $settings = @{ $main=$current.Thumbprint; $wow=$current.Thumbprint; cluster=$current.Thumbprint; domainRole=0 }
        $writes = [Collections.Generic.List[string]]::new()
        $removals = [Collections.Generic.List[string]]::new()
        $checks = [Collections.Generic.List[int]]::new()
        $imports = [Collections.Generic.List[string]]::new()
        function Assert-HpcMachineContext {}
        function Import-HpcNodePfx($Cluster,$Generation) { $imports.Add($Generation.Id) }
        function Get-HpcInstalledLeaf($Cluster,$Generation,$Days) {
            $checks.Add($Days)
            [pscustomobject]@{MachineKey="key-$($Generation.Id)";NotAfterUtc='2035-01-01T00:00:00Z'}
        }
        function Test-Path([string]$LiteralPath) {
            if ($LiteralPath.StartsWith('Cert:')) { return $false }
            if ($LiteralPath.StartsWith('HKLM:')) { return $settings.Contains($LiteralPath) }
            [IO.File]::Exists($LiteralPath)
        }
        function Get-Item {
            [CmdletBinding()]param([string]$LiteralPath,[switch]$Force)
            if ($LiteralPath.StartsWith('HKLM:')) {
                $obj = [pscustomobject]@{Pin=$settings[$LiteralPath]}
                $obj | Add-Member ScriptMethod GetValue { param($Name) if ($Name -eq 'SSLThumbprint') { $this.Pin } }
                return $obj
            }
            return [IO.FileInfo]::new($LiteralPath)
        }
        function Get-ItemProperty {
            [CmdletBinding()]param([string]$LiteralPath)
            $role = if ($env:COMPUTERNAME -eq $profile.Head) { 'HN' } else { 'CN' }
            [pscustomobject]@{InstalledRole=$role; NonDomainRole=$settings.domainRole; ClusterConnectionString=$profile.Head}
        }
        function Get-HpcClusterRegistry {
            [CmdletBinding()]param($Scheduler)
            if ($Scheduler -ne $profile.Head) { throw 'Wrong scheduler' }
            [pscustomobject]@{Name='SSLThumbprint';Value=$settings.cluster}
            if ($settings.Contains('multi')) {
                [pscustomobject]@{Name='TrustedClusterCertThumbprints';Value=$settings.multi}
            }
        }
        function Set-HpcClusterRegistry {
            [CmdletBinding()]param($Scheduler,$PropertyName,$PropertyValue)
            if ($Scheduler -ne $profile.Head -or $PropertyName -ne 'SSLThumbprint') { throw 'Wrong cluster operation' }
            $settings.cluster = $PropertyValue
            $writes.Add('cluster')
        }
        function Set-ItemProperty {
            [CmdletBinding()]param([string]$LiteralPath,[string]$Name,[string]$Value)
            if ($Name -ne 'SSLThumbprint') { throw 'Bad registry operation' }
            $settings[$LiteralPath] = $Value
            $writes.Add($LiteralPath)
        }
        function Remove-Item {
            [CmdletBinding(SupportsShouldProcess)]param([string]$LiteralPath,[switch]$DeleteKey)
            if ($LiteralPath -like '*\My\*' -and !$DeleteKey) { throw 'Missing DeleteKey flag' }
            $removals.Add($LiteralPath)
        }
        $params = @{Cluster=$profile; StateRoot=$folder}
        $invalid = New-TestGeneration d SelfSigned
        $invalid.Id = @($invalid.Id,$invalid.Id)
        Assert-Rejected 'certificate generation' { Invoke-HpcNodeCertificate @params -Action Stage -Generation $invalid }
        $invalid = New-TestGeneration d ExternalCSR
        Assert-Rejected 'certificate generation' { Invoke-HpcNodeCertificate @params -Action Stage -Generation $invalid }
        $invalid = New-TestGeneration d EnterpriseCA
        $invalid.Trust = 'CA'
        $invalid.Name = 'Foreign'
        Assert-Rejected 'certificate generation' { Invoke-HpcNodeCertificate @params -Action Stage -Generation $invalid }
        foreach ($g in $current,$next,$local,$next) {
            $status = Invoke-HpcNodeCertificate @params -Action Stage -Generation $g
            if ($status.Thumbprint -ne $g.Thumbprint) { throw 'Wrong generation in stage result' }
        }
        if ($writes.Count -or $imports.Count -ne 2) { throw 'Repeated or unexpected key import' }
        $null = Invoke-HpcNodeCertificate @params -Action Test -Generation $next
        $null = Invoke-HpcNodeCertificate @params -Action Check -Generation $current
        if ($checks[-2] -ne 30 -or $checks[-1] -ne 0) { throw 'Unexpected expiry gates' }
        Assert-Rejected 'private key payload' { Invoke-HpcNodeCertificate @params -Action Stage -Generation $local -Pfx @(1) }
        Assert-Rejected 'mixed bindings' { Invoke-HpcNodeCertificate @params -Action Check -Generation $next }
        Assert-Rejected 'distinct' { Invoke-HpcNodeCertificate @params -Action Switch -Generation $current -Previous $current }
        $settings[$wow] = $next.Thumbprint
        Assert-Rejected 'mixed bindings' { Invoke-HpcNodeCertificate @params -Action Switch -Generation $next -Previous $current }
        $settings[$wow] = $current.Thumbprint
        $settings.multi = $next.Thumbprint
        Assert-Rejected 'single cluster certificate' { Invoke-HpcNodeCertificate @params -Action Switch -Generation $next -Previous $current }
        $settings.Remove('multi')
        $settings.domainRole = '0'
        Assert-Rejected 'domain mode' { Invoke-HpcNodeCertificate @params -Action Switch -Generation $next -Previous $current }
        $settings.domainRole = 0
        if ($writes.Count) { throw 'Invalid cluster or partial binding was silently overwritten' }
        $null = Invoke-HpcNodeCertificate @params -Action Switch -Generation $next -Previous $current
        if (($writes -join ',') -ne "cluster,$main,$wow") { throw 'Wrong head switch order' }
        $null = Invoke-HpcNodeCertificate @params -Action Check -Generation $next
        Assert-Rejected 'mixed bindings' { Invoke-HpcNodeCertificate @params -Action Retire -Generation $local -Previous $next }
        $null = Invoke-HpcNodeCertificate @params -Action Switch -Generation $current -Previous $next
        Assert-Rejected 'retired by their owner' { Invoke-HpcNodeCertificate @params -Action Retire -Generation $current -Previous $next }
        $next.Source = 'SelfSigned'
        Assert-Rejected 'ownership' { Invoke-HpcNodeCertificate @params -Action Retire -Generation $current -Previous $next }
        if ($removals.Count) { throw 'Attempt to remove an external certificate' }
        $next.Source = 'ExternalPfx'
        $null = Invoke-HpcNodeCertificate @params -Action Switch -Generation $next -Previous $current
        $null = Invoke-HpcNodeCertificate @params -Action Retire -Generation $next -Previous $current
        if ($removals.Count -ne 2 -or $checks[-1] -ne -1) { throw 'Did not retire previous owned generation' }
        $env:COMPUTERNAME = $profile.Computes[0]
        Assert-Rejected 'ownership' { Invoke-HpcNodeCertificate @params -Action Check -Generation $next }
        $settings.Remove($wow)
        $writes.Clear()
        $state = Get-HpcNodeBindings $profile
        Set-HpcNodeBindings $profile $state $local.Thumbprint
        if (($writes -join ',') -ne $main) { throw 'Compute wrote an extra binding' }
    }
} finally {
    $env:COMPUTERNAME = $savedComputer
    [IO.Directory]::Delete($folder,$true)
}
'PASS simulated stage, ownership, replay, binding order, reverse switch, compute role and retirement guards'
