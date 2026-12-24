# Windows PowerShell 5.1 x64. No SqlServer module, SQL credentials or DDL.
# Table names from the reviewed build 8364 setup scripts.
function Get-HpcCatalogPlan {
    @(
        @{ Name='HPCManagement';  Flag='Mgmt';      Key='Management';  Table='UserAuthorization' }
        @{ Name='HPCScheduler';   Flag='Schd';      Key='Scheduler';   Table='NodeCounter' }
        @{ Name='HPCReporting';   Flag='Rpt';       Key='Reporting';   Table='AggJob' }
        @{ Name='HPCDiagnostics'; Flag='Diag';      Key='Diagnostics'; Table='DiagnosticTests' }
        @{ Name='HPCMonitoring';  Flag='Mon';       Key='Monitoring';  Table='tbhpcmon_MetricDefinitions' }
        @{ Name='HPCHAStorage';   Flag='HAStorage'; Key='HAStorage';   Table='DataTable' }
        @{ Name='HPCHAWitness';   Flag='HAWitness'; Key='HAWitness';   Table='HeartBeatTable' }
    )
}

function Get-HpcSqlEndpoint {
    param($Cluster)
    $fqdn = [string]$Cluster.SqlServer
    $port = [string]$Cluster.SqlPort
    if ($fqdn.Length -gt 253 -or $fqdn -notmatch '\A(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{0,61}[a-z0-9]\z' -or
        $port -notmatch '\A[1-9][0-9]{0,4}\z' -or [int]$port -gt 65535) { throw 'Invalid SQL host or port.' }
    # The server MSI splits -hasql: on colons. A tcp: prefix breaks InstallModels.
    # https://github.com/slawak/hpc-azure/blob/4a2803e5d56b68637cb98c2aa9d1be0e1fcc36d8/mcm/Sql.md#L20
    "$fqdn,$port"
}

function Get-HpcCatalogConnection {
    param($Cluster,[string]$Database)
    if ($Database -notin @((Get-HpcCatalogPlan).Name)) { throw 'Unknown HPC catalog.' }
    $endpoint = Get-HpcSqlEndpoint $Cluster
    "Data Source=$endpoint;Initial Catalog=$Database;Integrated Security=True;Encrypt=True;TrustServerCertificate=False;"
}

function Assert-HpcPersistedConnection {
    param($Cluster,[string]$Database,[string]$Value)
    try {
        $cs = [Data.SqlClient.SqlConnectionStringBuilder]::new($Value)
        $allowed = 'Data Source','Initial Catalog','Integrated Security','Encrypt','TrustServerCertificate'
        $fields = @($cs.Keys | Where-Object { $cs.ShouldSerialize($_) })
        if ($fields.Count -ne $allowed.Count -or @($fields | Where-Object { $_ -notin $allowed }).Count -or
            $cs.get_DataSource() -ne (Get-HpcSqlEndpoint $Cluster) -or $cs.get_InitialCatalog() -ne $Database -or
            !$cs.get_IntegratedSecurity() -or !$cs.get_Encrypt() -or $cs.get_TrustServerCertificate()) {
            throw 'Unexpected SQL settings.'
        }
    } catch { throw "Invalid persisted SQL connection for $Database." }
}

function Get-HpcResolvedAddresses {
    param([string]$Name)
    [Net.Dns]::GetHostAddresses($Name) | ForEach-Object IPAddressToString
}

function Assert-HpcSqlDns {
    param($Cluster)
    $null = Get-HpcSqlEndpoint $Cluster
    $ips = @(Get-HpcResolvedAddresses $Cluster.SqlServer)
    if ($ips.Count -ne 1 -or $ips[0] -ne $Cluster.SqlAddress) {
        throw 'SQL hostname must resolve exclusively to the approved address.'
    }
}

# Bind the probe to this Windows identity, SQL instance, transport and catalog.
# https://learn.microsoft.com/en-us/sql/t-sql/functions/connectionproperty-transact-sql
function Invoke-HpcSqlProbe {
    param($Cluster,[string]$Database,[string]$Query,[bool]$Machine)
    $login = if ($Machine) { '{0}\{1}$' -f $Cluster.NetBios,$Cluster.Head } else { $Cluster.SetupUser }
    $cs = (Get-HpcCatalogConnection $Cluster $Database) + 'Pooling=False;Connect Timeout=20;'
    $connection = [Data.SqlClient.SqlConnection]::new($cs)
    try {
        $connection.Open()
        $command = $connection.CreateCommand()
        try {
            $command.CommandTimeout = 60
            $command.Parameters.Add('@login',[Data.SqlDbType]::NVarChar,128).Value = $login
            $command.Parameters.Add('@database',[Data.SqlDbType]::NVarChar,128).Value = $Database
            $command.Parameters.Add('@server',[Data.SqlDbType]::NVarChar,128).Value = $Cluster.SqlServer.Split('.')[0]
            $command.Parameters.Add('@port',[Data.SqlDbType]::Int).Value = [int]$Cluster.SqlPort
            $command.CommandText = @"
SET NOCOUNT ON;
IF ISNULL(CAST(SERVERPROPERTY('MachineName') AS nvarchar(128)),N'') <> @server
 OR @@SERVICENAME <> N'MSSQLSERVER'
 OR ISNULL(CAST(SERVERPROPERTY('IsIntegratedSecurityOnly') AS int),0) <> 1
 OR DB_NAME() <> @database
 OR ISNULL(CONVERT(nvarchar(40),CONNECTIONPROPERTY('net_transport')),N'') <> N'TCP'
 OR ISNULL(CONVERT(int,CONNECTIONPROPERTY('local_tcp_port')),0) <> @port
 OR ISNULL(ORIGINAL_LOGIN(),N'') <> @login OR ISNULL(SUSER_SNAME(),N'') <> @login
 OR ISNULL(USER_NAME(),N'') <> @login
 OR ISNULL(IS_SRVROLEMEMBER('sysadmin'),1) <> 0 OR ISNULL(IS_ROLEMEMBER('db_owner'),1) <> 0
    THROW 51100, 'Unexpected SQL target or principal.', 1;
$Query
"@
            $value = $command.ExecuteScalar()
            if ($null -eq $value -or $value -is [DBNull]) { throw 'Missing result.' }
            return $value
        } finally { $command.Dispose() }
    } catch {
        # Never pass server diagnostics or connection strings to smsts.log.
        throw "SQL check failed for $Database. Ask the DBA to inspect the SQL log."
    } finally { $connection.Dispose() }
}

# https://learn.microsoft.com/en-us/powershell/high-performance-computing/migrate-database-server-step-by-step-guide?view=hpc19-ps
function Get-HpcStorageConnection {
    Get-ItemPropertyValue -LiteralPath 'HKLM:\SOFTWARE\Microsoft\HPC\Security' -Name HAStorageDbConnectionString -ErrorAction Stop
}

function Assert-HpcServiceSqlConnection {
    param($Cluster)
    # A successful query as SYSTEM alone does not demonstrate that an HPC service uses SQL.
    # https://github.com/slawak/hpc-azure/blob/4a2803e5d56b68637cb98c2aa9d1be0e1fcc36d8/mcm/guest/Sql.ps1#L286-L297
    foreach ($attempt in 1..6) {
        $sockets = @(Get-NetTCPConnection -State Established -ErrorAction Stop |
            Where-Object { $_.RemoteAddress -eq $Cluster.SqlAddress -and $_.RemotePort -eq $Cluster.SqlPort } |
            ForEach-Object OwningProcess)
        $services = @(Get-CimInstance Win32_Service -Filter "State='Running' AND Name LIKE 'Hpc%'" -ErrorAction Stop |
            Where-Object { $_.ProcessId -gt 0 -and $_.ProcessId -in $sockets })
        if ($services.Count) { return }
        if ($attempt -lt 6) { Start-Sleep -Seconds 5 }
    }
    throw 'No HPC service SQL connection observed.'
}

function Confirm-HpcCatalogs {
    param($Cluster,[switch]$Empty,[switch]$Machine)
    if ($env:COMPUTERNAME -ne $Cluster.Head -or ($Empty -and $Machine)) {
        throw 'Only the head setup identity can perform database preflight.'
    }
    Assert-HpcSqlDns $Cluster
    $plan = @(Get-HpcCatalogPlan)
    if ($plan.Count -ne 7) { throw 'Incomplete HPC database plan.' }
    foreach ($db in $plan) {
        $query = ''
        if ($Empty -or $Machine) {
            # VIEW DEFINITION is essential so hidden objects cannot look like empty databases.
            $alter = if ($Machine) { 0 } else { 1 }
            $query = @"
IF ISNULL(HAS_PERMS_BY_NAME(DB_NAME(),'DATABASE','VIEW DEFINITION'),0) <> 1
 OR ISNULL(HAS_PERMS_BY_NAME(DB_NAME(),'DATABASE','EXECUTE'),0) <> 1
 OR ISNULL(HAS_PERMS_BY_NAME(DB_NAME(),'DATABASE','ALTER'),-1) <> $alter
 OR ISNULL(IS_ROLEMEMBER('db_datareader'),0) <> 1 OR ISNULL(IS_ROLEMEMBER('db_datawriter'),0) <> 1
 OR ISNULL(IS_ROLEMEMBER('db_ddladmin'),0) <> 1
    THROW 51101, 'Unexpected HPC grants.', 1;

"@
        }
        if ($Empty) {
            $query += @'
IF EXISTS (SELECT 1 FROM sys.objects WHERE is_ms_shipped=0)
    THROW 51102, 'Nonempty database.', 1;
SELECT 1;
'@
        } else {
            $query += "SELECT CASE WHEN OBJECT_ID(N'dbo.$($db.Table)',N'U') IS NULL THEN 0 ELSE 1 END;"
        }
        $result = Invoke-HpcSqlProbe $Cluster $db.Name $query $Machine.IsPresent
        if ($result -isnot [int] -or $result -ne 1) { throw "HPC catalog check failed for $($db.Name)." }
        if ($Empty) { continue }

        if ($db.Name -eq 'HPCHAStorage') { $stored = Get-HpcStorageConnection }
        else {
            $query = @"
SELECT MAX(CONVERT(nvarchar(max), dvalue)) FROM dbo.DataTable
WHERE dpath=N'HKEY_LOCAL_MACHINE\Software\Microsoft\HPC\Security'
 AND dkey=N'$($db.Key)DbConnectionString'
HAVING COUNT(*)=1;
"@
            $stored = Invoke-HpcSqlProbe $Cluster 'HPCHAStorage' $query $Machine.IsPresent
        }
        Assert-HpcPersistedConnection $Cluster $db.Name $stored
    }
    if ($Machine) { Assert-HpcServiceSqlConnection $Cluster }
}

function Get-HpcLocalRole {
    param($Cluster)
    if ($Cluster.Head -notmatch '\A[a-z0-9][a-z0-9-]{0,14}\z' -or $Cluster.Head -in $Cluster.Computes) {
        throw 'Invalid head identity.'
    }
    if ($env:COMPUTERNAME -eq $Cluster.Head) { return 'HN' }
    if ($env:COMPUTERNAME -in $Cluster.Computes) { return 'CN' }
    throw 'Host is not in the approved HPC inventory.'
}

function Test-HpcRunAsSystem {
    param($Cluster)
    if (![Environment]::Is64BitProcess -or $PSVersionTable.PSEdition -ne 'Desktop' -or
        $PSVersionTable.PSVersion.Major -ne 5 -or $PSVersionTable.PSVersion.Minor -ne 1) {
        throw 'Native Windows PowerShell 5.1 x64 required.'
    }
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $principal = [Security.Principal.WindowsPrincipal]::new($id)
        if ((!$id.IsSystem -and $id.Name -ne $Cluster.SetupUser) -or
            !$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
            throw 'Expected LocalSystem or the elevated domain setup account.'
        }
        return $id.IsSystem
    } finally { $id.Dispose() }
}

function Assert-HpcServerContext {
    param($Cluster)
    $machine = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
    if ($machine.Name -ne $env:COMPUTERNAME -or $machine.DomainRole -ne 3 -or
        $machine.Domain -ne $Cluster.Domain -or !(Test-ComputerSecureChannel -ErrorAction Stop)) {
        throw 'Expected a domain member server with a healthy secure channel.'
    }
    foreach ($name in @($Cluster.Head) + @($Cluster.Computes)) {
        $expected = $Cluster.Addresses.$name
        $addresses = @(Get-HpcResolvedAddresses "$name.$($Cluster.Domain)")
        $short = @(Get-HpcResolvedAddresses $name)
        if ($addresses.Count -ne 1 -or $addresses[0] -ne $expected -or
            $short.Count -ne 1 -or $short[0] -ne $expected) {
            throw "Unexpected DNS response for $name."
        }
    }
    $profiles = @(Get-NetFirewallProfile -PolicyStore ActiveStore -ErrorAction Stop)
    if ($profiles.Count -ne 3 -or @($profiles | Where-Object {
        $_.Enabled -ne 'True' -or @($_.DisabledInterfaceAliases | Where-Object { $_ -and $_ -ne 'NotConfigured' }).Count
    }).Count) { throw 'Firewall disabled or interface excluded.' }
}

# CheckCACN = 2. Reject overrides in the account that executes the worker.
# https://github.com/Azure/hpcpack/blob/25374c26eadcbc6a206c5db89bee4aa3271a596b/CHANGELOG.md#L190-L203
function Confirm-HpcValidationLevel {
    param([switch]$Initialize)
    $name = 'CertificateValidationType'
    foreach ($scope in 'Machine','User','Process') {
        if ($null -ne [Environment]::GetEnvironmentVariable("CCP_CONFIG_$name",$scope)) {
            throw 'Unexpected certificate validation override.'
        }
    }
    foreach ($view in 'Registry64','Registry32') {
        $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey('LocalMachine',$view)
        try {
            $path = 'SOFTWARE\Microsoft\HPC'
            $key = if ($Initialize -and $view -eq 'Registry32') { $base.CreateSubKey($path) }
                   else { $base.OpenSubKey($path,$Initialize.IsPresent) }
            if (!$key) { throw "Missing HPC key in $view." }
            try {
                if ($Initialize) { $key.SetValue($name,2,[Microsoft.Win32.RegistryValueKind]::DWord) }
                if ($key.GetValue($name) -ne 2 -or $key.GetValueKind($name) -ne 'DWord') {
                    throw "Expected strict CA and name validation in $view."
                }
            } finally { $key.Dispose() }
        } finally { $base.Dispose() }
    }
}

function Assert-HpcComputeIsolation {
    param($Cluster)
    Assert-HpcSqlDns $Cluster
    $client = [Net.Sockets.TcpClient]::new()
    try {
        $attempt = $client.BeginConnect([Net.IPAddress]::Parse($Cluster.SqlAddress),[int]$Cluster.SqlPort,$null,$null)
        if (!$attempt.AsyncWaitHandle.WaitOne(5000)) { return }
        try { $client.EndConnect($attempt) }
        catch [Net.Sockets.SocketException] {
            if ($_.Exception.SocketErrorCode -in 'ConnectionRefused','TimedOut') { return }
            throw
        }
        throw 'Compute has unexpected TCP connectivity to the SQL endpoint.'
    } finally { $client.Dispose() }
}

# Fingerprints of the 8364 full install. A patch can leave the service EXE unchanged.
# https://github.com/slawak/hpc-azure/blob/fdf0097f2dd1716642852295bc6e8ed489f76986/src/guest/Main.ps1#L197-L258
function Get-HpcServerBuildHashes {
    param([Parameter(Mandatory)][ValidateSet('HN','CN')][string]$Role)
    if ($Role -eq 'HN') {
        return @{
            'HpcSchedulerCore.dll' = '4816be2ec8cba6934b7af784fc21fe31952b48126ee2c482fe80a355a0e8fda2'
            'HpcSessionCore.dll'   = 'd1d1c82c03e014ba83af79c75c53bed0dc555bee9d0d288f2a0a9359a5b7dea2'
            'HpcScheduler.exe'     = 'e64795ce4d6ff1d2573b3d62602b6d79f634c0c5173d84eda9b6ddae3da08df9'
        }
    }
    return @{
        'HpcServerVersion.dll'  = '2170148312d51e08a28e208f16d82bd7707fb76b37011e2b81ab5e18c12aa982'
        'HpcManagementCore.dll' = 'ba339483a2c486bac7ff48d60c95a3bcfd1947d06dd991f824f300151d315f05'
        'HpcNodeManager.exe'    = '2cd0b032783e3fe54ce8ae33b225777f1a5069281cfe7dc6e3694b9c9e743778'
    }
}

function Get-HpcServerBin {
    $dir = [Environment]::GetEnvironmentVariable('CCP_HOME','Machine')
    if ($dir -notmatch '^[a-z]:\\') { throw 'Expected a local HPC installation.' }
    $bin = Join-Path $dir 'Bin'
    foreach ($path in $dir,$bin) {
        $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
        if (!$item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Invalid HPC server directory.'
        }
    }
    return $bin
}

function Get-HpcBinaryBuild {
    param([Parameter(Mandatory)][ValidateSet('HpcScheduler','HpcNodeManager')][string]$Service)
    $role = if ($Service -eq 'HpcScheduler') { 'HN' } else { 'CN' }
    $hashes = Get-HpcServerBuildHashes $role
    $bin = Get-HpcServerBin
    foreach ($name in $hashes.Keys) {
        $path = Join-Path $bin $name
        $file = Get-Item -LiteralPath $path -Force -ErrorAction Stop
        if ($file.PSIsContainer -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Invalid HPC binary path for $name."
        }
        $v = $file.VersionInfo
        $version = '{0}.{1}.{2}.{3}' -f $v.FileMajorPart,$v.FileMinorPart,$v.FileBuildPart,$v.FilePrivatePart
        if ($version -cne '6.3.8364.0' -or
            (Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash -ne $hashes[$name]) {
            throw "Unexpected full-install build or hash for $name."
        }
        $signature = Get-AuthenticodeSignature -LiteralPath $path -ErrorAction Stop
        if ($signature.Status -ne 'Valid' -or
            $signature.SignerCertificate.Subject -notmatch '(^|, )CN=Microsoft Corporation(,|$)') {
            throw "Invalid Microsoft signature for $name."
        }
    }
    return $version
}

function Invoke-HpcHealth {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Cluster,[switch]$VerifySql)
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    $role = Get-HpcLocalRole $Cluster
    $machineToken = Test-HpcRunAsSystem $Cluster
    if ($VerifySql -and $role -ne 'HN') { throw 'Database verification requires the head.' }
    Assert-HpcServerContext $Cluster
    $hpc = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\HPC'
    if ($role -notin $hpc.InstalledRole -or $hpc.NonDomainRole -isnot [int] -or $hpc.NonDomainRole -ne 0 -or
        $hpc.SSLThumbprint -notmatch '\A[a-f0-9]{40}\z') { throw 'Unexpected HPC role or binding.' }
    if ($role -eq 'CN' -and $hpc.ClusterConnectionString -ne $Cluster.Head) { throw 'Wrong HPC head.' }
    $service = if ($role -eq 'HN') { 'HpcScheduler' } else { 'HpcNodeManager' }
    # MSI ProductVersion can still be 6.3.8328.0. Check both DLLs and the service EXE.
    $version = Get-HpcBinaryBuild $service
    if ($version -ne '6.3.8364.0') { throw 'Wrong HPC binary version.' }
    if (Get-Service -Name 'MSSQL$COMPUTECLUSTER' -ErrorAction SilentlyContinue) { throw 'Unexpected local SQL instance.' }
    Confirm-HpcValidationLevel
    $services = @($service)
    if ($role -eq 'HN') { $services += 'HpcManagement' }
    foreach ($name in $services) {
        (Get-Service -Name $name).WaitForStatus('Running',[timespan]::FromMinutes(4))
    }
    if (Get-NetTCPConnection -State Listen | Where-Object { $_.LocalPort -eq 9093 }) { throw 'Unexpected TCP 9093 listener.' }
    if ($role -eq 'CN') { Assert-HpcComputeIsolation $Cluster }
    if ($VerifySql) { Confirm-HpcCatalogs $Cluster -Machine:$machineToken }
    [pscustomobject]@{
        Version=$version; Role=$role; Thumbprint=$hpc.SSLThumbprint; Validation=2; Firewall=$true
        Boot=(Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().Ticks.ToString()
        Databases=$(if ($VerifySql) { 7 } else { 0 }); Persisted=$VerifySql.IsPresent; Machine=$machineToken
    }
}
