# The site bootstrap does not create HPC databases. Only the SQL01 task sequence can do that.
function Invoke-SiteAdminSql {
    param([string]$Statement, [switch]$VerifyTls)
    $source = "lpc:$env:COMPUTERNAME"
    if ($VerifyTls) { $source = 'tcp:SQL01.hpc.test,1433' }
    $options = "Server=$source;Integrated Security=SSPI;Database=master;Connect Timeout=10;Encrypt=$([bool]$VerifyTls)"
    $connection = [Data.SqlClient.SqlConnection]::new($options)
    try {
        $connection.Open()
        $command = $connection.CreateCommand()
        try {
            $command.CommandText = $Statement
            return $command.ExecuteScalar()
        } finally { $command.Dispose() }
    } finally { $connection.Dispose() }
}

function Assert-SiteSqlEngine {
    param([switch]$VerifyTls)
    $sql = @'
IF @@SERVICENAME <> 'MSSQLSERVER' OR CONVERT(int,SERVERPROPERTY('ProductMajorVersion')) <> 16
 OR SERVERPROPERTY('IsIntegratedSecurityOnly') <> 1
 OR CONVERT(nvarchar(128),SERVERPROPERTY('Collation')) <> N'SQL_Latin1_General_CP1_CI_AS'
 OR ISNULL(IS_SRVROLEMEMBER('sysadmin'),0) <> 1
 THROW 51000, 'Expected SQL 2022 default instance, Windows only and a local DBA', 1;
IF CONVERT(nvarchar(128),SERVERPROPERTY('MachineName')) = N'CM01' AND (
 ISNULL(IS_SRVROLEMEMBER('sysadmin',N'HPCLAB\CM01$'),0) <> 1
 OR (SELECT CONVERT(int,value_in_use) FROM sys.configurations WHERE name = 'min server memory (MB)') < 8192)
 THROW 51000, 'Check site computer membership and SQL memory', 1;
SELECT CAST(SERVERPROPERTY('MachineName') AS nvarchar(128));
'@
    $result = Invoke-SiteAdminSql $sql -VerifyTls:$VerifyTls
    if ($result -ne $env:COMPUTERNAME) { throw 'Unexpected SQL Server.' }
}

function Install-SiteSql {
    param([string]$MediaHash,[string]$Identity)
    if (!(Get-Service -Name MSSQLSERVER -ErrorAction SilentlyContinue)) {
        if (Get-Service -Name 'MSSQL$*' -ErrorAction SilentlyContinue) { throw 'Unexpected SQL instance.' }
        # https://learn.microsoft.com/en-us/troubleshoot/sql/azure-sql/sql-installation-fails-sector-size-error-azure-vm
        $sectors = & "$env:SystemRoot\System32\fsutil.exe" fsinfo sectorinfo C:
        $sizes = @($sectors | ForEach-Object {
            if ($_ -match '^\s*PhysicalBytesPerSectorFor(?:Atomicity|Performance)\s*:\s*([0-9]+)') { [int]$Matches[1] }
        })
        if ($LASTEXITCODE -ne 0 -or $sizes.Count -ne 2 -or @($sizes | Where-Object { $_ -notin 512,4096 }).Count) {
            throw 'Cannot verify 512/4096-byte sectors on C:. Use an en-US guest and inspect fsutil.'
        }
        Assert-SiteMedia 'C:\Hpc08Media\Sql' $MediaHash
        Invoke-SiteInstaller 'C:\Hpc08Media\Sql\setup.exe' (Get-SiteSqlArguments $env:COMPUTERNAME $Identity)
    }
    Assert-SiteSqlEngine
}

function Assert-SqlLeaf {
    param($Leaf)
    # Match the two short dNSName GeneralNames in DER, independent of OS locale.
    $latin1 = [Text.Encoding]::GetEncoding(28591)
    $san = $latin1.GetString($Leaf.Extensions['2.5.29.17'].RawData)
    $prefix = $latin1.GetString([byte[]](0x30,0x17))
    $fqdn = $latin1.GetString([byte[]](0x82,14)) + 'SQL01.hpc.test'
    $short = $latin1.GetString([byte[]](0x82,5)) + 'SQL01'
    if ($Leaf.Subject -ne 'CN=SQL01.hpc.test' -or
        $san -notin @("$prefix$fqdn$short","$prefix$short$fqdn") -or
        $Leaf.NotBefore -gt (Get-Date) -or $Leaf.NotAfter -lt (Get-Date).AddHours(12) -or
        '1.3.6.1.5.5.7.3.1' -notin @($Leaf.Extensions['2.5.29.37'].EnhancedKeyUsages | ForEach-Object { $_.Value }) -or
        @($Leaf.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.19' -and $_.CertificateAuthority }).Count) {
        throw 'Not the expected SQL01 server leaf.'
    }
}

# Only a pinned, self-signed SQL endpoint certificate. Never trust an arbitrary CA from this transport.
function Install-SqlLeafPin {
    param([string]$Path,[string]$ExpectedSha256)
    if ($ExpectedSha256 -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Expected independent public certificate SHA-256.' }
    $bytes = [IO.File]::ReadAllBytes($Path)
    $hasher = [Security.Cryptography.SHA256]::Create()
    try { $actual = [BitConverter]::ToString($hasher.ComputeHash($bytes)).Replace('-','') }
    finally { $hasher.Dispose() }
    if ($actual -ne $ExpectedSha256) { throw 'Unexpected SQL TLS pin.' }
    $leaf = [Security.Cryptography.X509Certificates.X509Certificate2]::new($bytes)
    try {
        if ($leaf.HasPrivateKey -or $leaf.Subject -ne $leaf.Issuer -or
            [Convert]::ToBase64String($leaf.RawData) -cne [Convert]::ToBase64String($bytes)) {
            throw 'Only the public lab leaf in DER format is accepted.'
        }
        Assert-SqlLeaf $leaf
        $store = [Security.Cryptography.X509Certificates.X509Store]::new('Root','LocalMachine')
        try {
            $store.Open('ReadWrite')
            if (!(Test-Path "Cert:\LocalMachine\Root\$($leaf.Thumbprint)")) { $store.Add($leaf) }
        } finally { $store.Close() }
    } finally { $leaf.Dispose() }
}

# https://learn.microsoft.com/en-us/sql/database-engine/configure-windows/configure-sql-server-encryption
function Set-SiteSqlTls {
    param([string]$Thumbprint)
    Assert-SiteSqlEngine
    $net = 'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\MSSQL16.MSSQLSERVER\MSSQLServer\SuperSocketNetLib'
    $current = (Get-ItemProperty $net -Name Certificate -ErrorAction SilentlyContinue)
    $bound = if ($null -ne $current) { $current.Certificate } else { '' }
    if ($Thumbprint) {
        if ($Thumbprint -notmatch '^[a-f0-9]{40}$') { throw 'Expected store thumbprint.' }
        $leaf = Get-Item "Cert:\LocalMachine\My\$Thumbprint"
        Assert-SqlLeaf $leaf
        if ($leaf.Subject -eq $leaf.Issuer -or !$leaf.Verify()) { throw 'Untrusted supplied SQL TLS certificate.' }
    } else {
        $matchesSql = @(Get-ChildItem Cert:\LocalMachine\My | Where-Object FriendlyName -eq 'H08 SQL TLS')
        if ($matchesSql.Count -gt 1) { throw 'Ambiguous SQL certificates.' }
        if (!$matchesSql.Count) {
            if ($bound) { throw 'Unexpected existing SQL certificate.' }
            $leaf = New-SelfSignedCertificate -DnsName 'SQL01.hpc.test','SQL01' -Type SSLServerAuthentication `
                -KeySpec KeyExchange -KeyLength 3072 -KeyExportPolicy NonExportable -HashAlgorithm SHA256 `
                -Provider 'Microsoft RSA SChannel Cryptographic Provider' -NotAfter (Get-Date).AddDays(7) `
                -CertStoreLocation Cert:\LocalMachine\My -FriendlyName 'H08 SQL TLS'
        } else { $leaf = $matchesSql[0] }
        Assert-SqlLeaf $leaf
        $public = 'C:\ProgramData\Hpc08Site\SQL01.cer'
        [IO.File]::WriteAllBytes($public,$leaf.RawData)
        $pin = (Get-FileHash $public -Algorithm SHA256).Hash
        Install-SqlLeafPin $public $pin
        Write-Output "Verify public SQL01.cer on HN01 against SHA-256 $pin"
    }
    if ($bound -and $bound -ne $leaf.Thumbprint) { throw 'Refusing to replace existing SQL binding.' }
    if (!$leaf.HasPrivateKey -or $leaf.PrivateKey -isnot [Security.Cryptography.RSACryptoServiceProvider] -or
        $leaf.PrivateKey.CspKeyContainerInfo.KeyNumber -ne 'Exchange' -or
        (Get-CimInstance Win32_Service -Filter "Name='MSSQLSERVER'").StartName -ne 'NT Service\MSSQLSERVER') {
        throw 'Expected machine CSP key exchange certificate and SQL virtual service account.'
    }
    $key = Join-Path "$env:ProgramData\Microsoft\Crypto\RSA\MachineKeys" $leaf.PrivateKey.CspKeyContainerInfo.UniqueKeyContainerName
    $acl = Get-Acl -LiteralPath $key
    $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new('NT SERVICE\MSSQLSERVER','Read','Allow'))
    Set-Acl -LiteralPath $key -AclObject $acl
    if (!$bound -or (Get-ItemPropertyValue $net ForceEncryption) -ne 1) {
        Set-ItemProperty $net Certificate $leaf.Thumbprint.ToLowerInvariant()
        Set-ItemProperty $net ForceEncryption 1
        Restart-Service MSSQLSERVER -Force
        Start-Service SQLSERVERAGENT
    }
    Assert-SiteSqlEngine -VerifyTls
    if (!(Get-NetFirewallRule -Name 'H08-SQL' -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -Name H08-SQL -DisplayName 'H08 SQL from HN01' -Direction Inbound -Profile Domain `
            -Action Allow -Protocol TCP -LocalPort 1433 -RemoteAddress 10.77.0.10 | Out-Null
    }
    Assert-SiteFirewall H08-SQL
}

# Just-in-time, lab-only grant. Never grant this on CM01.
function Set-SiteSqlInit {
    param([bool]$Enable)
    if ($env:COMPUTERNAME -ne 'SQL01') { throw 'Wrong database server.' }
    Assert-SiteSqlEngine
    if ($Enable) {
        Assert-SiteFirewall H08-SQL
        Assert-SiteSqlEngine -VerifyTls
        $null = Invoke-SiteAdminSql @'
IF EXISTS (SELECT 1 FROM sys.databases WHERE database_id > 4)
 THROW 51000, 'Not a clean application SQL instance', 1;
IF SUSER_ID(N'NT AUTHORITY\SYSTEM') IS NULL CREATE LOGIN [NT AUTHORITY\SYSTEM] FROM WINDOWS;
IF IS_SRVROLEMEMBER('sysadmin',N'NT AUTHORITY\SYSTEM') <> 1
 ALTER SERVER ROLE [sysadmin] ADD MEMBER [NT AUTHORITY\SYSTEM];
'@
    } else {
        $null = Invoke-SiteAdminSql @'
IF IS_SRVROLEMEMBER('sysadmin',N'NT AUTHORITY\SYSTEM') = 1
 ALTER SERVER ROLE [sysadmin] DROP MEMBER [NT AUTHORITY\SYSTEM];
'@
    }
    $active = Invoke-SiteAdminSql "SELECT ISNULL(IS_SRVROLEMEMBER('sysadmin',N'NT AUTHORITY\SYSTEM'),0)"
    if ($active -ne [int]$Enable) { throw 'Unexpected SQL init privilege.' }
}
