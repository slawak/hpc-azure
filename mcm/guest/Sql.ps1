# Windows PowerShell 5.1. Load after src/guest/Database.ps1 in the MCM process only.
# Reuse the Run 07 catalog map and storage reader. No Azure SQL tokens on this path.
# https://learn.microsoft.com/en-us/powershell/high-performance-computing/step-1-prepare-the-remote-database-servers?view=hpc19-ps
function Get-LabSqlHost {
    param($Config)
    if ($Config.sql_fqdn -ne 'SQL01.hpc.test' -or $Config.sql_private_ip -ne '10.77.0.7') {
        throw 'Only the dedicated SQL01 endpoint is permitted.'
    }
    'SQL01.hpc.test'
}

function Get-LabDbArguments {
    param($Config)
    $server = Get-LabSqlHost $Config
    if ($Config.node -ne 'HN01') { throw 'Only HN01 receives database arguments.' }
    foreach ($db in Get-LabDbPlan) {
        # SdmL in the server MSI splits -hasql: on every colon and takes
        # element 1. Keep the explicit port and verify TCP in the SQL batch.
        $value = "Data Source=$server,1433;Initial Catalog=$($db.Name);" +
                 'Integrated Security=True;Encrypt=True;TrustServerCertificate=False;'
        '-{0}DbConStr:"{1}"' -f $db.Flag,$value
    }
}

function Assert-McmStoredConnection {
    param([string]$Value,[string]$Database)
    try {
        $parsed = [Data.SqlClient.SqlConnectionStringBuilder]::new($Value)
        foreach ($key in $parsed.Keys) {
            if ($parsed.ShouldSerialize($key) -and $key -notin 'Data Source','Initial Catalog',
                'Integrated Security','Encrypt','TrustServerCertificate') { throw 'Unexpected option.' }
        }
        if ($parsed.DataSource -ne 'SQL01.hpc.test,1433' -or $parsed.InitialCatalog -ne $Database -or
            !$parsed.IntegratedSecurity -or !$parsed.Encrypt -or $parsed.TrustServerCertificate) {
            throw 'Unexpected endpoint or security settings.'
        }
    } catch { throw "Invalid persisted SQL connection for $Database." }
}

function Get-McmSqlText {
    param([string]$Database,[string]$Query)
    # On a domain member SQL can report the machine account as the original
    # NTLM login for local SYSTEM. Require shared memory and effective SYSTEM
    # for every SQL01 batch, including revocation and its fresh connection.
    $identity = if ($env:COMPUTERNAME -eq 'SQL01') {
        @'
ISNULL(CONVERT(nvarchar(40),CONNECTIONPROPERTY('net_transport')),N'') <> N'Shared memory'
 OR ISNULL(SUSER_SNAME(),N'') <> N'NT AUTHORITY\SYSTEM'
 OR ISNULL(ORIGINAL_LOGIN(),N'') NOT IN (N'NT AUTHORITY\SYSTEM',N'HPCLAB\SQL01$')
'@
    } else {
        @'
ORIGINAL_LOGIN() <> SUSER_SNAME()
 OR ISNULL(CONVERT(nvarchar(40),CONNECTIONPROPERTY('net_transport')),N'') <> N'TCP'
 OR ISNULL(CONVERT(int,CONNECTIONPROPERTY('local_tcp_port')),0) <> 1433
'@
    }
    @"
SET NOCOUNT ON;
IF ISNULL(CAST(SERVERPROPERTY('MachineName') AS nvarchar(128)),N'') <> N'SQL01' OR @@SERVICENAME <> N'MSSQLSERVER'
 OR ISNULL(CAST(SERVERPROPERTY('ProductMajorVersion') AS int),0) <> 16
 OR ISNULL(CAST(SERVERPROPERTY('IsIntegratedSecurityOnly') AS int),0) <> 1
 OR DB_NAME() <> N'$Database' OR $identity
    THROW 51100, 'Unexpected SQL target.', 1;
$Query
"@
}

function Invoke-McmSqlScalar {
    param([string]$Database,[string]$Query,[string]$Phase)
    if ($Database -ne 'master' -and $Database -notin @((Get-LabDbPlan).Name)) { throw 'Unexpected catalog.' }
    # Keep the temporary DBA token local. HN uses only TCP with certificate validation.
    $endpoint = switch ($env:COMPUTERNAME) {
        'SQL01' { 'lpc:SQL01' }
        'HN01'  { 'SQL01.hpc.test,1433' }
        default { throw 'Unexpected SQL caller.' }
    }
    $cs = "Data Source=$endpoint;Initial Catalog=$Database;Integrated Security=True;" +
          'Encrypt=True;TrustServerCertificate=False;Pooling=False;Connect Timeout=20;'
    $connection = [Data.SqlClient.SqlConnection]::new($cs)
    try {
        $connection.Open()
        $command = $connection.CreateCommand()
        try {
            $command.CommandTimeout = 60
            $command.CommandText = Get-McmSqlText $Database $Query
            $result = $command.ExecuteScalar()
            if ($null -eq $result -or $result -is [DBNull]) { throw 'No result.' }
            return $result
        } finally { $command.Dispose() }
    } catch {
        $cause = $_.Exception.GetBaseException()
        $number = if ($cause -is [Data.SqlClient.SqlException]) { $cause.Number } else { 'unknown' }
        throw "SQL01 $Database / $Phase failed ($number)."
    } finally { $connection.Dispose() }
}

# The Microsoft script calls Invoke-Sqlcmd four ways. Pin the script and every input
# in addition to the signed, hash-checked full v8364 archive. No reporting group.
function Get-McmSqlHashes {
    @{
        'SetupHpcDatabase.ps1'        = '7420921b140641ed3f78798c51753920c05cdfa6111183c02d6cf76f2e043177'
        'CreateHpcDatabase.sql'       = 'dc63cdec69da167403afbf8c055ad8e3e7530b21fbd9742ffbb90aeca08b029c'
        'AddDbUserForHpcSetupUser.sql'= '7343fa2af982d4062b42b98c189d3383b1408f8c0451d6a30855bb2494db77da'
        'AddDbUserForHpcService.sql'  = 'aff6e41acab5be81a5a10662c4e6e8079858e7632c3b949319e21a985d716495'
        'DefineErrorMessages.sql'     = 'a5904f09445d462cc7229197e05d09cb0e1f71d7c2499779bff0c7b6f06d9103'
    }
}

function Invoke-McmDatabaseMedia {
    param([string]$Zip)
    $exe = Get-McmSetupMedia -ZipPath $Zip
    $media = Split-Path -Parent $exe
    try {
        $hashes = Get-McmSqlHashes
        $folder = Join-Path $media 'setup'
        foreach ($key in $hashes.Keys) {
            if ((Get-FileHash -LiteralPath (Join-Path $folder $key) -Algorithm SHA256).Hash -ne $hashes[$key]) {
                throw 'Unexpected HPC DBA input.'
            }
        }
        $scriptPath = Join-Path $folder 'SetupHpcDatabase.ps1'
        $sig = Get-AuthenticodeSignature -LiteralPath $scriptPath
        if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch '(^|, )CN=Microsoft Corporation(,|$)') {
            throw 'Unexpected DBA signature.'
        }
        # Noninteractive AllSigned cannot answer an unknown-publisher prompt.
        # Trust only the leaf of the hash-pinned, valid Microsoft script, for
        # this client identity. Leave pre-existing publisher trust untouched.
        # https://learn.microsoft.com/powershell/module/microsoft.powershell.core/about/about_signing
        $store = [Security.Cryptography.X509Certificates.X509Store]::new('TrustedPublisher','CurrentUser')
        $added = @()
        try {
            if ((Get-ExecutionPolicy) -eq 'AllSigned') {
                $store.Open('ReadWrite')
                # The reviewed 22.4.5.1 module has two Microsoft publishers.
                # AllSigned validates both, including the nested postscript.
                $publishers = @($sig.SignerCertificate)
                $folder = 'C:\Program Files\WindowsPowerShell\Modules\SqlServer\22.4.5.1'
                $pins = @(
                    'E4AB39116A7DC57D073164EB1C840B1FB8334A8C920B92EFAFEA19112DCE643B'
                    '4466ED9AEBC11CA869C22F056DF40297AB3FA8E0A3A12B3698F7E90AF7EF596D'
                )
                if (Test-Path -LiteralPath $folder) {
                    $sha = [Security.Cryptography.SHA256]::Create()
                    try {
                        foreach ($file in Get-ChildItem -LiteralPath $folder -Recurse -File) {
                            if ($file.Extension -notin '.ps1','.psd1','.psm1','.ps1xml') { continue }
                            $signed = Get-AuthenticodeSignature -LiteralPath $file.FullName
                            if ($signed.Status -ne 'Valid' -or
                                [BitConverter]::ToString($sha.ComputeHash($signed.SignerCertificate.RawData)).Replace('-','') -cnotin $pins) {
                                throw 'Unexpected SQL module publisher.'
                            }
                            $publishers += $signed.SignerCertificate
                        }
                    } finally { $sha.Dispose() }
                }
                foreach ($leaf in $publishers) {
                    if (!$store.Certificates.Contains($leaf)) {
                        $store.Add($leaf)
                        $added += $leaf
                    }
                }
            }
            # https://learn.microsoft.com/en-us/powershell/module/sqlserver/invoke-sqlcmd?view=sqlserver-ps
            Import-Module SqlServer -MinimumVersion '22.0' -MaximumVersion '22.999.999.999' -ErrorAction Stop
            if ((Get-Command Invoke-Sqlcmd).Source -ne 'SqlServer') { throw 'SQL module mismatch.' }
            $PSDefaultParameterValues = @{
                'Invoke-Sqlcmd:Encrypt'='Mandatory'
                'Invoke-Sqlcmd:AbortOnError'=$true
                'Invoke-Sqlcmd:QueryTimeout'=180
            }
            & $scriptPath -ServerInstance 'lpc:SQL01' -HpcSetupUser 'HPCLAB\hpcsetup' `
                -HeadNodeList @('HPCLAB\HN01$') -Force -Confirm:$false *> $null
        } finally {
            try { foreach ($leaf in $added) { $store.Remove($leaf) } }
            finally { $store.Close() }
        }
    } catch { throw 'HPC SQL media, module or DBA execution failed. Inspect SQL01 locally.' }
    finally { Remove-Item -LiteralPath $media -Recurse -Force -ErrorAction Stop }
}

function Get-McmRightsQuery {
    param([switch]$Machine)
    $login = if ($Machine) { 'HPCLAB\HN01$' } else { 'HPCLAB\hpcsetup' }
    $alter = if ($Machine) { 0 } else { 1 }
    @"
IF SUSER_SNAME() <> N'$login' OR USER_NAME() <> N'$login'
 OR ISNULL(IS_SRVROLEMEMBER('sysadmin'),1) <> 0 OR ISNULL(IS_ROLEMEMBER('db_owner'),1) <> 0
 OR ISNULL(IS_ROLEMEMBER('db_datareader'),0) <> 1 OR ISNULL(IS_ROLEMEMBER('db_datawriter'),0) <> 1
 OR ISNULL(IS_ROLEMEMBER('db_ddladmin'),0) <> 1
 OR ISNULL(HAS_PERMS_BY_NAME(DB_NAME(), 'DATABASE', 'EXECUTE'),0) <> 1
 OR ISNULL(HAS_PERMS_BY_NAME(DB_NAME(), 'DATABASE', 'VIEW DEFINITION'),0) <> 1
 OR ISNULL(HAS_PERMS_BY_NAME(DB_NAME(), 'DATABASE', 'ALTER'),-1) <> $alter
    THROW 51101, 'Unexpected database principal or permissions.', 1;
"@
}

function Initialize-McmDatabases {
    param($Config)
    # Reject existing state before the official script can replace users or server messages.
    $guard = @'
IF SUSER_SNAME() <> N'NT AUTHORITY\SYSTEM' OR ISNULL(IS_SRVROLEMEMBER('sysadmin'),0) <> 1
 OR SUSER_SNAME(0x01) <> N'sa'
    THROW 51102, 'Temporary DBA grant required on SQL01.', 1;
IF EXISTS (SELECT 1 FROM sys.databases WHERE database_id > 4)
 OR EXISTS (SELECT 1 FROM sys.server_principals WHERE name IN (N'HPCLAB\HN01$',N'HPCLAB\hpcsetup',N'HPCLAB\CN01$',N'HPCLAB\CN02$'))
 OR EXISTS (SELECT 1 FROM sys.messages WHERE message_id >= 50001)
    THROW 51103, 'Dedicated empty SQL instance required.', 1;
SELECT 1;
'@
    $null = Invoke-McmSqlScalar master $guard Guard
    Invoke-McmDatabaseMedia (Join-Path $Config.packageRoot 'media\v8364.zip')
    $checkInstance = @'
IF (SELECT COUNT(*) FROM sys.databases WHERE database_id > 4 AND state = 0) <> 7
 OR (SELECT COUNT(*) FROM sys.databases WHERE database_id > 4) <> 7
 OR (SELECT COUNT(*) FROM sys.messages WHERE message_id >= 50001 AND language_id=1033) <> 23
    THROW 51104, 'Unexpected HPC catalog or message set.', 1;
SELECT 1;
'@
    $null = Invoke-McmSqlScalar master $checkInstance VerifyInstance
    # SQL Server makes the caller owner. Remove that residual access before revoking sysadmin.
    $setup = Get-McmRightsQuery
    $machine = Get-McmRightsQuery -Machine
    foreach ($db in Get-LabDbPlan) {
        $query = @"
ALTER AUTHORIZATION ON DATABASE::[$($db.Name)] TO [sa];
IF EXISTS (SELECT 1 FROM sys.objects WHERE is_ms_shipped=0)
 OR EXISTS (SELECT 1 FROM sys.databases WHERE name=DB_NAME() AND owner_sid<>0x01)
    THROW 51105, 'Unexpected schema or owner.', 1;
EXECUTE AS LOGIN = N'HPCLAB\hpcsetup';
$setup
REVERT;
EXECUTE AS LOGIN = N'HPCLAB\HN01`$';
$machine
REVERT;
SELECT 1;
"@
        $null = Invoke-McmSqlScalar $db.Name $query VerifyGrant
    }
}

function Invoke-McmVerifySql {
    param($Config,[switch]$Empty,[switch]$Machine)
    if ($Config.node -ne 'HN01' -or $env:COMPUTERNAME -ne 'HN01') { throw 'Expected HN01.' }
    $server = Get-LabSqlHost $Config
    $addresses = @(Get-LabSqlAddress $server)
    if ($addresses.Count -ne 1 -or $addresses[0] -ne $Config.sql_private_ip) { throw 'Unexpected SQL01 DNS response.' }
    $rights = Get-McmRightsQuery -Machine:$Machine
    $plan = Get-LabDbPlan
    foreach ($db in $plan) {
        $schema = if ($Empty) { 'EXISTS (SELECT 1 FROM sys.objects WHERE is_ms_shipped=0)' }
                  else { "OBJECT_ID(N'dbo.$($db.Table)',N'U') IS NULL" }
        $query = "$rights`nIF $schema THROW 51106, 'Unexpected HPC schema.', 1;`nSELECT 1;"
        $null = Invoke-McmSqlScalar $db.Name $query Probe
    }
    if (!$Empty) {
        # https://learn.microsoft.com/en-us/powershell/high-performance-computing/migrate-database-server-step-by-step-guide?view=hpc19-ps
        foreach ($db in $plan) {
            if ($db.Name -eq 'HPCHAStorage') { $stored = Get-LabStorageConnection }
            else {
                $read = @"
SELECT dvalue FROM dbo.DataTable
WHERE dpath=N'HKEY_LOCAL_MACHINE\Software\Microsoft\HPC\Security' AND dkey=N'$($db.Key)DbConnectionString';
"@
                $stored = Invoke-McmSqlScalar HPCHAStorage $read Readback
            }
            Assert-McmStoredConnection $stored $db.Name
        }
    }
    [pscustomobject]@{ databases=$plan.Count; persisted=(!$Empty); machine=[bool]$Machine; windows_auth=$true }
}

function Test-LabEmptyDatabases {
    param($Config)
    (Invoke-McmVerifySql -Config $Config -Empty).databases -eq 7
}

function New-McmSqlLock {
    [Threading.Mutex]::new($false,'Global\Mcm08SqlInit')
}

function Invoke-McmSql {
    param($Config,$Payload)
    $ErrorActionPreference = 'Stop'
    if ($Config.phase -ne 'Execute' -or $env:COMPUTERNAME -ne $Config.node -or
        (Get-GuestIdentity) -ne 'NT AUTHORITY\SYSTEM') { throw 'Wrong SQL task context.' }
    if ($Config.action -eq 'SqlMachine') {
        $evidence = Invoke-McmVerifySql $Config -Machine
        # The login test and this live process sample provide separate evidence.
        $sockets = @(Get-NetTCPConnection -RemoteAddress $Config.sql_private_ip -RemotePort 1433 -State Established |
            ForEach-Object OwningProcess)
        $services = @(Get-CimInstance Win32_Service -Filter "State='Running' AND Name LIKE 'Hpc%'" |
            Where-Object { $_.ProcessId -gt 0 -and $_.ProcessId -in $sockets } |
            ForEach-Object ProcessId | Sort-Object -Unique)
        if (!$services.Count) { throw 'No HPC service SQL connections in the process sample.' }
        $evidence | Add-Member -NotePropertyName service_processes -NotePropertyValue $services.Count -PassThru
        return
    }
    if ($Config.action -ne 'SqlInit' -or $Config.node -ne 'SQL01' -or $Config.generation -ne 'v1') {
        throw 'SQL initialization is only allowed on fresh SQL01.'
    }
    $null = Get-LabSqlHost $Config
    $lock = New-McmSqlLock
    try {
        if (!$lock.WaitOne(0)) { throw 'Another SQL initialization is active.' }
        try {
            Initialize-McmDatabases $Config
        } finally {
            try {
                $remove = @'
IF SUSER_SNAME() <> N'NT AUTHORITY\SYSTEM' THROW 51107, 'Wrong local identity.', 1;
IF IS_SRVROLEMEMBER('sysadmin')=1
    ALTER SERVER ROLE [sysadmin] DROP MEMBER [NT AUTHORITY\SYSTEM];
SELECT 1;
'@
                $null = Invoke-McmSqlScalar master $remove Revoke
                # A fresh connection must prove that the provisional grant is gone.
                $role = Invoke-McmSqlScalar master "SELECT ISNULL(IS_SRVROLEMEMBER('sysadmin'),-1);" ConfirmRevoke
                if ($role -ne 0) { throw 'Temporary DBA grant remains active.' }
            } finally { $lock.ReleaseMutex() }
        }
    } finally { $lock.Dispose() }
    [pscustomobject]@{ databases=7; empty=$true; windows_auth=$true; dba_revoked=$true }
}
