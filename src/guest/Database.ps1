# Windows PowerShell 5.1. Dot-source on HN01 only. No Az/SqlServer modules required.
# HPC Pack 2019 schema, including the two HA catalogs in single-head mode:
# https://learn.microsoft.com/en-us/powershell/high-performance-computing/migrate-database-server-step-by-step-guide?view=hpc19-ps
function Get-LabDbPlan {
    # Table names come from setup/*DB.sql on the 6.3.8364 installation media.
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

function Get-LabSqlHost {
    param($Config)
    $fqdn = [string]$Config.sql_fqdn
    if ($fqdn -cnotmatch '\A[a-z0-9][a-z0-9-]{0,61}[a-z0-9]\.database\.windows\.net\z') {
        throw 'Expected the Azure SQL logical server FQDN in the public Azure cloud.'
    }
    return $fqdn
}

function Get-LabSqlAddress {
    param([string]$ServerName)
    [Net.Dns]::GetHostAddresses($ServerName) | ForEach-Object { $_.IPAddressToString }
}

function Assert-LabSqlEndpoint {
    param($Config, [string[]]$Addresses)
    $expected = [string]$Config.sql_private_ip
    if ($expected -notmatch '^(10\.|172\.(1[6-9]|2[0-9]|3[01])\.|192\.168\.)' -or
        $Addresses.Count -ne 1 -or $Addresses[0] -ne $expected) {
        throw 'Azure SQL DNS must resolve only to the Terraform private endpoint.'
    }
}

function Get-LabDbArguments {
    param([Parameter(Mandatory)]$Config)
    $fqdn = Get-LabSqlHost $Config
    foreach ($db in Get-LabDbPlan) {
        # This is the 8364 chainer's *system-assigned* template. Only valid with
        # its SqlAppAuthenticationProvider mapping in HpcSetupChainer.exe.config.
        # The HPC documentation covers the related user-assigned path:
        # https://learn.microsoft.com/en-us/powershell/high-performance-computing/modify-hpcpack-sqlauth-usermanaged-identity?view=hpc19-ps
        $value = "Data Source=$fqdn;Initial Catalog=$($db.Name);UID=AnyString;" +
                 'Authentication=Active Directory Interactive;Encrypt=True;TrustServerCertificate=False;'
        '-{0}DbConStr:"{1}"' -f $db.Flag, $value
    }
}

function Resolve-LabSqlClientId {
    param($Response, [guid]$PrincipalId, [guid]$ExpectedClientId = [guid]::Empty)
    if ($ExpectedClientId -ne [guid]::Empty) { $fromCli = $ExpectedClientId } else { $fromCli = $null }
    $fromImds = $null
    if ($Response.PSObject.Properties['client_id'] -and $Response.client_id) {
        $fromImds = [guid]$Response.client_id
    }

    # Opaque or encrypted SQL access tokens are allowed. A readable JWT is
    # only a consistency check on metadata, never enough to grant privileges.
    $parts = $Response.access_token.Split('.')
    if ($parts.Length -eq 3) {
        $encoded = $parts[1].Replace('-', '+').Replace('_', '/')
        $encoded += '=' * ((4 - $encoded.Length % 4) % 4)
        try {
            $json = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($encoded))
            $claims = $json | ConvertFrom-Json -ErrorAction Stop
        } catch { throw 'Malformed IMDS token metadata.' }
        if ($claims.PSObject.Properties['oid'] -and [guid]$claims.oid -ne $PrincipalId) {
            throw 'Unexpected head object ID.'
        }
        foreach ($claim in 'appid', 'azp') {
            if ($claims.PSObject.Properties[$claim]) {
                $hint = [guid]$claims.$claim
                if (($fromCli -and $hint -ne $fromCli) -or ($fromImds -and $hint -ne $fromImds)) {
                    throw 'Application ID differs from metadata.'
                }
            }
        }
    }
    if ($fromCli -and $fromImds -and $fromCli -ne $fromImds) {
        throw 'IMDS and CLI application IDs disagree.'
    }
    if ($fromCli) { return $fromCli }
    if ($fromImds -and $fromImds -ne [guid]::Empty) { return $fromImds }
    throw 'No application ID in IMDS or operator inventory.'
}

function Get-LabSqlIdentity {
    param([guid]$PrincipalId, [guid]$ExpectedClientId = [guid]::Empty)
    # https://learn.microsoft.com/en-us/entra/identity/managed-identities-azure-resources/how-to-use-vm-token
    if ($PrincipalId -eq [guid]::Empty) { throw 'Missing head identity.' }
    $uri = 'http://169.254.169.254/metadata/identity/oauth2/token?api-version=2018-02-01' +
           "&resource=https%3A%2F%2Fdatabase.windows.net%2F&object_id=$PrincipalId"
    for ($try = 1; $try -le 5; $try++) {
        $request = [Net.HttpWebRequest]::Create($uri)
        $request.Proxy = $null
        $request.AllowAutoRedirect = $false
        $request.Timeout = 10000
        $request.ReadWriteTimeout = 10000
        $request.Headers.Add('Metadata', 'true')
        try {
            $response = $request.GetResponse()
            try {
                $reader = [IO.StreamReader]::new($response.GetResponseStream())
                try { $identity = $reader.ReadToEnd() | ConvertFrom-Json -ErrorAction Stop }
                finally { $reader.Dispose() }
            } finally { $response.Dispose() }
            if ($identity.token_type -ne 'Bearer' -or !$identity.access_token) {
                throw 'IMDS omitted identity metadata.'
            }
            break
        } catch {
            if ($try -eq 5) { throw 'Cannot obtain the selected head identity and SQL token from IMDS.' }
            Start-Sleep -Seconds ([math]::Pow(2, $try-1))
        }
    }
    $clientId = Resolve-LabSqlClientId -Response $identity -PrincipalId $PrincipalId -ExpectedClientId $ExpectedClientId
    return [pscustomobject]@{ client_id = $clientId; access_token = $identity.access_token }
}

function Get-LabSqlSid {
    param([guid]$ClientId)
    # Azure SQL expects the application/client ID, NOT the principal/object ID.
    # https://learn.microsoft.com/en-us/sql/t-sql/statements/create-user-transact-sql?view=azuresqldb-current
    if ($ClientId -eq [guid]::Empty) { throw 'Missing application ID.' }
    '0x' + [BitConverter]::ToString($ClientId.ToByteArray()).Replace('-', '')
}

function Invoke-LabSqlScalar {
    param([string]$ServerName, [string]$Database, [string]$Token, [string]$Query, [string]$Phase)
    if ([string]::IsNullOrWhiteSpace($Token)) { throw "Missing SQL token during $Phase." }
    $endpoint = "Data Source=tcp:$ServerName,1433;Initial Catalog=$Database;" +
                'Encrypt=True;TrustServerCertificate=False;Pooling=False;Connect Timeout=20;'
    $connection = [System.Data.SqlClient.SqlConnection]::new($endpoint)
    try {
        $connection.AccessToken = $Token
        $connection.Open()
        $command = $connection.CreateCommand()
        try {
            $command.CommandTimeout = 30
            $command.CommandText = $Query
            $value = $command.ExecuteScalar()
            if ($null -eq $value -or $value -is [DBNull]) { throw 'Missing result.' }
            return $value
        } finally { $command.Dispose() }
    } catch {
        # Raw connection strings and SQL exceptions must not reach Run Command output.
        $number = 'no-result'
        $cause = $_.Exception.GetBaseException()
        if ($cause -is [System.Data.SqlClient.SqlException]) { $number = $cause.Number }
        throw "Azure SQL $Database / $Phase failed ($number). See research/database.md."
    } finally { $connection.Dispose() }
}

function Assert-LabHpcConnection {
    param([string]$Value, [string]$ServerName, [string]$Database)
    # Parse key order and UID aliases independently of the HPC-only auth provider.
    $builder = [System.Data.Common.DbConnectionStringBuilder]::new()
    try {
        $builder.set_ConnectionString($Value)
        $keys = @('data source','initial catalog','user id','uid','authentication','encrypt','trustservercertificate')
        foreach ($key in $builder.Keys) {
            if ($key -notin $keys) { throw 'Unexpected SQL setting.' }
        }
        $userKey = if ($builder.ContainsKey('uid')) { 'uid' } else { 'user id' }
        if ($builder.Count -ne 6 -or $builder['data source'] -ne $ServerName -or
            $builder['initial catalog'] -ne $Database -or $builder[$userKey] -ne 'AnyString' -or
            $builder['authentication'] -ne 'Active Directory Interactive' -or
            $builder['encrypt'] -ne 'True' -or $builder['trustservercertificate'] -ne 'False') {
            throw 'Unexpected SQL configuration.'
        }
    } catch {
        throw "HPC connection for $Database differs from the lab policy. Inspect locally without printing credentials."
    }
}

function Get-LabStorageConnection {
    Get-ItemPropertyValue 'HKLM:\SOFTWARE\Microsoft\HPC\Security' -Name 'HAStorageDbConnectionString' -ErrorAction Stop
}

function Test-LabEmptyDatabases {
    param([Parameter(Mandatory)]$Config)
    # Re-acquire IMDS credentials and check DNS, catalog names, VIEW DEFINITION
    # and empty schemas. A previous Prepare receipt cannot establish current state.
    $result = Invoke-LabDatabase -Action PreSetup -Config $Config
    return ($result.databases -eq 7 -and $result.managed_identity)
}

function Invoke-LabDatabase {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('SqlSessions','SqlProbe','Prepare','PreSetup','Verify')][string]$Action,
        [Parameter(Mandatory)]$Config,
        $Secrets
    )
    if ($env:COMPUTERNAME -ne 'HN01') { throw 'Database operations require HN01.' }
    $server = Get-LabSqlHost $Config
    $ips = @(Get-LabSqlAddress $server)
    Assert-LabSqlEndpoint $Config $ips
    $clientId = [guid]::Empty
    if ($Config.PSObject.Properties['head_client_id'] -and $Config.head_client_id) {
        $clientId = [guid]$Config.head_client_id
    }
    $identity = Get-LabSqlIdentity -PrincipalId $Config.head_principal_id -ExpectedClientId $clientId
    $sid = Get-LabSqlSid -ClientId $identity.client_id
    $plan = Get-LabDbPlan
    if ($Action -eq 'SqlSessions') {
        # Read only aggregated counts. Correlate SQL-reported IDs with running
        # service processes that already have a connection to this private endpoint.
        $tcp = @(Get-NetTCPConnection -RemoteAddress $Config.sql_private_ip -RemotePort 1433 -State Established |
            ForEach-Object { [int]$_.OwningProcess })
        $processes = @(Get-CimInstance Win32_Service -Filter "State='Running' AND Name LIKE 'Hpc%'" |
            Where-Object { $_.ProcessId -gt 0 -and $_.ProcessId -in $tcp } |
            ForEach-Object { [int]$_.ProcessId } | Sort-Object -Unique)
        if (!$processes.Count) { throw 'No HPC service SQL connections to correlate.' }
        $ids = $processes -join ','
        $samples = foreach ($db in $plan) {
            $query = @"
IF ISNULL(HAS_PERMS_BY_NAME(DB_NAME(), 'DATABASE', 'VIEW DATABASE STATE'),0) <> 1
    THROW 51007, 'Incomplete session visibility.', 1;
IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name=N'hpc_head' AND type='E' AND sid=$sid)
    THROW 51008, 'Unexpected managed identity.', 1;
SELECT CONCAT(COUNT(*), ':',
 COUNT(CASE WHEN security_id=$sid AND original_security_id=$sid THEN 1 END), ':',
 COUNT(CASE WHEN login_name=N'hpc_head' AND original_login_name=N'hpc_head' THEN 1 END))
FROM sys.dm_exec_sessions
WHERE database_id=DB_ID() AND is_user_process=1 AND session_id<>@@SPID
  AND host_name=N'HN01' AND host_process_id IN ($ids);
"@
            $value = Invoke-LabSqlScalar -ServerName $server -Token $Secrets.sql_token -Database $db.Name -Query $query -Phase Readback
            if ($value -notmatch '^(\d+):(\d+):(\d+)$') { throw 'Invalid session counts.' }
            [pscustomobject]@{catalog=$db.Name; sessions=[int]$Matches[1]; sid_matches=[int]$Matches[2]; name_matches=[int]$Matches[3]}
        }
        return [pscustomobject]@{process_count=$processes.Count; samples=@($samples)}
    }
    $emptyGuard = @"
IF SERVERPROPERTY('EngineEdition') <> 5 THROW 51000, 'Not Azure SQL Database', 1;
IF EXISTS (SELECT 1 FROM sys.objects WHERE is_ms_shipped = 0)
    THROW 51001, 'Existing schema. Installation blocked.', 1;
"@

    if ($Action -in 'SqlProbe','Prepare') {
        # The SQL admin is the deploying Entra principal, never the head identity.
        # Preflight ALL catalogs before the first change. Recheck inside each transaction.
        $guard = @"
$emptyGuard
IF EXISTS (SELECT 1 FROM sys.database_principals WHERE
    (name = N'hpc_head' AND (type <> 'E' OR sid <> $sid)) OR
    (name <> N'hpc_head' AND sid = $sid))
    THROW 51002, 'Unexpected identity mapping.', 1;
IF IS_ROLEMEMBER('db_owner', 'hpc_head') = 1 THROW 51003, 'Unexpected db_owner.', 1;
"@
        # Microsoft Learn's HPC SQL grants and setup/AddDbUserForHpcSetupUser.sql.
        # Explicit SID avoids Graph name resolution. No server login or db_owner.
        $provision = @"
SET XACT_ABORT ON;
BEGIN TRANSACTION;
$guard
IF DATABASE_PRINCIPAL_ID('hpc_head') IS NULL
    CREATE USER [hpc_head] WITH SID = $sid, TYPE = E;
ALTER USER [hpc_head] WITH DEFAULT_SCHEMA = dbo;
IF IS_ROLEMEMBER('db_datareader', 'hpc_head') = 0 ALTER ROLE db_datareader ADD MEMBER [hpc_head];
IF IS_ROLEMEMBER('db_datawriter', 'hpc_head') = 0 ALTER ROLE db_datawriter ADD MEMBER [hpc_head];
IF IS_ROLEMEMBER('db_ddladmin', 'hpc_head') = 0 ALTER ROLE db_ddladmin ADD MEMBER [hpc_head];
GRANT ALTER, EXECUTE, VIEW DEFINITION TO [hpc_head];
COMMIT;
SELECT 1;
"@
        $admin = @{ ServerName = $server; Token = $Secrets.sql_token }
        foreach ($db in $plan) {
            $null = Invoke-LabSqlScalar @admin -Database $db.Name -Query "$guard`nSELECT 1;" -Phase Guard
        }
        if ($Action -eq 'SqlProbe') {
            return [pscustomobject]@{empty=$plan.Count;sql_ip=$ips[0];imds=[bool]$identity.access_token}
        }
        foreach ($db in $plan) {
            $null = Invoke-LabSqlScalar @admin -Database $db.Name -Query $provision -Phase Provision
        }
    }

    # Always authenticate as the VM via its own token. Never infer service access
    # from the administrator's ability to modify the database.
    $machine = @{ ServerName = $server; Token = $identity.access_token }
    foreach ($db in $plan) {
        $probe = @"
IF DB_NAME() <> N'$($db.Name)' OR USER_NAME() <> N'hpc_head'
    THROW 51004, 'Unexpected database or principal.', 1;
IF ISNULL(IS_ROLEMEMBER('db_owner'), 1) <> 0 OR
   ISNULL(IS_ROLEMEMBER('db_datareader'), 0) <> 1 OR
   ISNULL(IS_ROLEMEMBER('db_datawriter'), 0) <> 1 OR
   ISNULL(IS_ROLEMEMBER('db_ddladmin'), 0) <> 1 OR
   ISNULL(HAS_PERMS_BY_NAME(DB_NAME(), 'DATABASE', 'ALTER'), 0) <> 1 OR
   ISNULL(HAS_PERMS_BY_NAME(DB_NAME(), 'DATABASE', 'EXECUTE'), 0) <> 1 OR
   ISNULL(HAS_PERMS_BY_NAME(DB_NAME(), 'DATABASE', 'VIEW DEFINITION'), 0) <> 1
    THROW 51005, 'Unexpected database rights.', 1;
"@
        if ($Action -eq 'Verify') {
            $probe += "`nIF OBJECT_ID('dbo.$($db.Table)', 'U') IS NULL THROW 51006, 'Missing HPC table.', 1;"
        } else {
            $probe += "`n$emptyGuard"
        }
        $null = Invoke-LabSqlScalar @machine -Database $db.Name -Query "$probe`nSELECT 1;" -Phase Probe
    }

    if ($Action -eq 'Verify') {
        foreach ($db in $plan) {
            $key = $db.Key + 'DbConnectionString'
            if ($db.Name -eq 'HPCHAStorage') {
                $stored = Get-LabStorageConnection
            } else {
                $query = @"
SELECT dvalue FROM dbo.DataTable
WHERE dpath = N'HKEY_LOCAL_MACHINE\Software\Microsoft\HPC\Security' AND dkey = N'$key';
"@
                $stored = Invoke-LabSqlScalar @machine -Database HPCHAStorage -Query $query -Phase Readback
            }
            Assert-LabHpcConnection -Value $stored -ServerName $server -Database $db.Name
        }
    }
    [pscustomobject]@{
        action = $Action
        databases = $plan.Count
        managed_identity = $true
        persisted = ($Action -eq 'Verify')
    }
}
