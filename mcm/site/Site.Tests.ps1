# Offline PowerShell 7 test. No real network, Windows service, site, PKI store, SQL or role changes.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Site.Common.ps1"
. "$PSScriptRoot/Site.Sql.ps1"
. "$PSScriptRoot/Site.ConfigurationManager.ps1"

function Assert-Fails([scriptblock]$Action) {
    try { & $Action } catch { return }
    throw "Expected a rejection for $Action"
}

& {
    $base = [IO.Directory]::CreateTempSubdirectory('h08-key-').FullName
    try {
        Assert-Fails { Get-SiteClientKey $base }
        foreach ($arch in 'i386','x64') {
            $null = [IO.Directory]::CreateDirectory("$base/bin/$arch")
            $file = "$base/bin/$arch/mobileclient.tcf"
            [IO.File]::WriteAllText($file,'SMSPublicRootKey=public==')
            if ((Get-SiteClientKey $base) -cne 'public==') { throw 'Incorrect site key.' }
        }
        [IO.File]::WriteAllText($file,'SMSPublicRootKey=other')
        Assert-Fails { Get-SiteClientKey $base }
        [IO.File]::WriteAllLines($file,@('SMSPublicRootKey=a','SMSPublicRootKey=b'))
        Assert-Fails { Get-SiteClientKey $base }
    } finally { [IO.Directory]::Delete($base,$true) }
}

& {
    $oldName=$env:COMPUTERNAME
    $part=@{IsBoot=$true;DiskNumber=0;Size=127GB}
    $disk=@{IsBoot=$true;Size=256GB;HealthStatus='Healthy'}
    $bounds=@{SizeMax=256GB-128MB}
    $fixture=@{writes=0}
    function Get-Partition { $part }
    function Get-Disk { $disk }
    function Get-Volume { @{FileSystem='NTFS';HealthStatus='Healthy';Size=$part.Size} }
    function Get-PartitionSupportedSize { $bounds }
    function Resize-Partition($DriveLetter,$Size) {
        if ($DriveLetter -ne 'C' -or $Size -ne $bounds.SizeMax) { throw 'Wrong target.' }
        $fixture.writes++
        $part.Size=$Size
    }
    try {
        $env:COMPUTERNAME='SQL01'
        Assert-Fails { Expand-SiteSystemVolume }
        $env:COMPUTERNAME='CM01'
        $disk.IsBoot=$false
        Assert-Fails { Expand-SiteSystemVolume }
        $disk.IsBoot=$true
        $bounds.SizeMax=128GB
        Assert-Fails { Expand-SiteSystemVolume }
        if ($fixture.writes) { throw 'Unexpected partition change.' }
        $bounds.SizeMax=256GB-128MB
        Expand-SiteSystemVolume
        Expand-SiteSystemVolume
        if ($fixture.writes -ne 1) { throw 'Expected one CM01 expansion.' }
    } finally { $env:COMPUTERNAME=$oldName }
}

& {
    $fixture = @{ profile='Domain'; clients=@('10.77.0.10'); ports=@('1433') }
    function Get-NetFirewallRule {
        param($Name,$PolicyStore)
        if ($PolicyStore -ne 'ActiveStore') { throw 'Expected effective firewall policy.' }
        [pscustomobject]@{Name=$Name;Enabled='True';Direction='Inbound';Profile=$fixture.profile;Action='Allow'}
    }
    function Get-NetFirewallPortFilter {
        param($AssociatedNetFirewallRule)
        [pscustomobject]@{Protocol='TCP';LocalPort=$fixture.ports}
    }
    function Get-NetFirewallAddressFilter {
        param($AssociatedNetFirewallRule)
        [pscustomobject]@{RemoteAddress=$fixture.clients}
    }
    Assert-SiteFirewall H08-SQL
    Assert-Fails { Assert-SiteFirewall H08-MCM }
    $fixture.clients = @('10.77.0.7','10.77.0.11','10.77.0.12','10.77.0.10')
    Assert-Fails { Assert-SiteFirewall H08-SQL }
    $fixture.ports = @('10123','80','443','445')
    Assert-SiteFirewall H08-MCM
    $fixture.profile = 'Any'
    Assert-Fails { Assert-SiteFirewall H08-MCM }
    $fixture.profile = 'Domain'
    $fixture.ports += '3389'
    Assert-Fails { Assert-SiteFirewall H08-MCM }
    function Get-NetFirewallServiceFilter {
        param($AssociatedNetFirewallRule)
        [pscustomobject]@{Service=$fixture.service}
    }
    $fixture.ports=@('135')
    $fixture.service='RpcSs'
    $fixture.clients=@('10.77.0.9')
    Assert-Fails { Assert-SiteFirewall H10-RPCSS }
    Assert-SiteFirewall H10-RPCSS -Run10
    $fixture.ports=@('49152-65535')
    Assert-Fails { Assert-SiteFirewall H10-WMI -Run10 }
    $fixture.service='Winmgmt'
    Assert-SiteFirewall H10-WMI -Run10
    $fixture.clients+='10.77.0.8'
    Assert-Fails { Assert-SiteFirewall H10-WMI -Run10 }
    Write-Host 'PASS effective MCM, SQL and OPS01 DCOM firewall ports, services and clients'
}

foreach ($phase in 'Prerequisites','Sql','SqlTls','PinSqlTls','Site','Boundary','Client','Validate','EnableSqlInit','RevokeSqlInit') {
    foreach ($hostName in 'DC01','CA01','CN03') { Assert-Fails { Assert-SiteTarget $phase $hostName 'HPCLAB\McmAdmin' } }
}
foreach ($hostName in 'SQL01','HN01','CN01','CN02') { Assert-SiteTarget Client $hostName 'HPCLAB\operator' }
Assert-Fails { Assert-SiteTarget Client CM01 'HPCLAB\McmAdmin' }
Assert-Fails { Assert-SiteTarget EnableSqlInit CM01 'HPCLAB\McmAdmin' }
Assert-Fails { Assert-SiteTarget EnableSqlInit SQL01 'HPCLAB\McmAdmin' }
Assert-Fails { Assert-SiteTarget Boundary CM01 'HPCLAB\hpcsetup' }
Assert-Fails { Get-SiteSqlArguments SQL01 'SQL01\bad /securitymode=SQL' }
$sqlSite = Get-SiteSqlArguments CM01 'HPCLAB\McmAdmin'
$sqlHpc = Get-SiteSqlArguments SQL01 'SQL01\hpclabadmin'
if ('"HPCLAB\CM01$"' -notin $sqlSite -or '/SQLMINMEMORY=8192' -notin $sqlSite -or
    '/SQLSVCACCOUNT="NT AUTHORITY\NETWORK SERVICE"' -notin $sqlSite -or
    '/SQLSVCACCOUNT="NT Service\MSSQLSERVER"' -notin $sqlHpc -or
    @($sqlSite -like '/SQLSVCACCOUNT=*').Count -ne 1 -or @($sqlHpc -like '/SQLSVCACCOUNT=*').Count -ne 1 -or
    ($sqlHpc -join ' ') -match 'HPCLAB\\|SYSTEM|SA(PWD|PASSWORD)|SECURITYMODE' -or
    '/SQLSYSADMINACCOUNTS="SQL01\hpclabadmin"' -notin $sqlHpc) { throw 'Incorrect SQL separation.' }
$ini = Get-SiteAnswerFile
if ($ini -notmatch 'SQLServerName=CM01.hpc.test' -or $ini -notmatch 'DatabaseName=CM_H08' -or
    $ini -notmatch 'Action=InstallPrimarySite' -or $ini -match 'SQL01|Password|ParentSiteCode') { throw 'Bad site plan.' }
$client = Get-SiteClientArguments
if ('SMSSITECODE=H08' -notin $client -or 'SMSROOTKEYPATH=C:\Hpc08Media\Client\client-root.txt' -notin $client -or
    ($client -join ' ') -match 'NoCRLCheck|forceinstall') { throw 'Bad client plan.' }

$temp = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $temp
try {
    Assert-Fails { Get-SiteMediaHash $temp }
    $file = Join-Path $temp 'A.cab'
    [IO.File]::WriteAllText($file,'initial')
    $hash = Get-SiteMediaHash $temp
    Assert-SiteMedia $temp $hash
    [IO.File]::WriteAllText($file,'modified')
    Assert-Fails { Assert-SiteMedia $temp $hash }
    [IO.File]::WriteAllText($file,'initial')
    Rename-Item $file 'B.cab'
    Assert-Fails { Assert-SiteMedia $temp $hash }
} finally { Remove-Item -LiteralPath $temp -Force -Recurse }

$rsa = [Security.Cryptography.RSA]::Create(2048)
try {
    foreach ($name in 'SQL01','HN01') {
        $request = [Security.Cryptography.X509Certificates.CertificateRequest]::new(
            'CN=SQL01.hpc.test',$rsa,[Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $san = [Security.Cryptography.X509Certificates.SubjectAlternativeNameBuilder]::new()
        $san.AddDnsName('SQL01.hpc.test')
        $san.AddDnsName($name)
        $request.CertificateExtensions.Add($san.Build())
        $oids = [Security.Cryptography.OidCollection]::new()
        [void]$oids.Add([Security.Cryptography.Oid]::new('1.3.6.1.5.5.7.3.1'))
        $request.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension]::new($oids,$false))
        $leaf = $request.CreateSelfSigned([datetimeoffset]::Now.AddMinutes(-1),[datetimeoffset]::Now.AddDays(1))
        try {
            if ($name -eq 'SQL01') { Assert-SqlLeaf $leaf } else { Assert-Fails { Assert-SqlLeaf $leaf } }
        } finally { $leaf.Dispose() }
    }
} finally { $rsa.Dispose() }

'PASS H08 site and SQL separation, client trust, media integrity and SQL01 certificate policy'

# Keep the boundary shape and site server checks independent of a live SMS Provider.
& {
    $fixture = @{ Bound=$false; Group=$false; Assigned=$false; Created=0; Path='["Display=\\CM01.hpc.test\"]MSWNET:["SMS_SITE=H08"]\\CM01.hpc.test\' }
    function Set-CMSite {
        param($SiteCode,$UseSmsGeneratedCert,$RequireSigning,$RequireSha256)
        if ($SiteCode -ne 'H08' -or !$UseSmsGeneratedCert -or !$RequireSigning -or !$RequireSha256) { throw 'Site trust' }
    }
    function New-CMBoundary {
        param($DisplayName,$BoundaryType,$Value)
        if ($BoundaryType -ne 'IPRange' -or $Value -ne '10.77.0.7-10.77.0.12') { throw 'Range' }
        $fixture.Bound=$true
        $fixture.Created++
    }
    function Get-CMBoundary {
        param($BoundaryName,$BoundaryGroupName)
        if ($fixture.Bound -and (!$BoundaryGroupName -or $fixture.Assigned)) {
            [pscustomobject]@{ BoundaryID=101; BoundaryType=3; Value='10.77.0.7-10.77.0.12' }
        }
    }
    function New-CMBoundaryGroup {
        param($Name,$DefaultSiteCode,$AddSiteSystemServerName)
        if ($DefaultSiteCode -ne 'H08' -or $AddSiteSystemServerName -ne 'CM01.hpc.test') { throw 'Group' }
        $fixture.Group=$true
        $fixture.Created++
    }
    function Get-CMBoundaryGroup {
        param($Name)
        if ($fixture.Group) { [pscustomobject]@{ GroupID=202; DefaultSiteCode='H08' } }
    }
    function Add-CMBoundaryToGroup {
        param($BoundaryGroupId,$BoundaryId)
        if ($BoundaryGroupId -ne 202 -or $BoundaryId -ne 101) { throw 'IDs' }
        $fixture.Assigned=$true
        $fixture.Created++
    }
    function Get-CMBoundaryGroupSiteSystem {
        param($GroupName)
        [pscustomobject]@{ ServerNALPath=$fixture.Path }
    }
    Initialize-SiteBoundary
    Initialize-SiteBoundary
    if ($fixture.Created -ne 3) { throw 'Duplicate boundary.' }
    $fixture.Path='\\CM01.foreign.test\'
    Assert-Fails { Initialize-SiteBoundary }
}

'PASS H08 boundary first creation, replay and site-drift rejection'
