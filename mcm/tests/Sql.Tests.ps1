# No live SQL, Windows, MCM, AD or network access.
param([string]$ScriptDomDll,[string]$MediaPath)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../../src/guest/Database.ps1"
. "$PSScriptRoot/../../src/guest/Setup.ps1"
. "$PSScriptRoot/../guest/Sql.ps1"

function Assert-Test($Condition,$Message) {
    if (!$Condition) { throw $Message }
}
function Expect-Failure([scriptblock]$Test,$Why) {
    try { $null = & $Test } catch {
        if ($_.Exception.Message -like "*$Why*" -and $_.Exception.Message -notlike '*MARKER*') { return }
        throw
    }
    throw "Expected block for $Why"
}

# Same optional, pinned net8.0 dependency as tests/Database.Tests.ps1.
$parser = $null
$batches = [Collections.Generic.HashSet[string]]::new()
if ($ScriptDomDll) {
    if ((Get-FileHash -LiteralPath $ScriptDomDll -Algorithm SHA256).Hash -ne
         '2722a9c67e525bcc2ef6fe6166025e49c5ad8006b9bfc92c81952a1618733036') { throw 'Unexpected ScriptDom.' }
    Add-Type -LiteralPath $ScriptDomDll
    $parser = [Microsoft.SqlServer.TransactSql.ScriptDom.TSql160Parser]::new(
        $true,[Microsoft.SqlServer.TransactSql.ScriptDom.SqlEngineType]::Standalone)
}

# Optional static media check. Never execute the supplied ZIP contents.
if ($MediaPath) {
    $hashes = Get-McmSqlHashes
    $archive = [IO.Compression.ZipFile]::OpenRead((Get-Item -LiteralPath $MediaPath).FullName)
    try {
        foreach ($name in $hashes.Keys) {
            $stream = $archive.GetEntry("setup/$name").Open()
            try {
                if ((Get-FileHash -InputStream $stream -Algorithm SHA256).Hash -ne $hashes[$name]) {
                    throw "Incorrect media digest for $name."
                }
            } finally { $stream.Dispose() }
            if ($name.EndsWith('.sql') -and $parser) {
                $reader = [IO.StreamReader]::new($archive.GetEntry("setup/$name").Open())
                try {
                    $problems = $null
                    $null = $parser.Parse($reader,[ref]$problems)
                    if ($problems.Count) { throw "Invalid source grammar for $name." }
                } finally { $reader.Dispose() }
            }
        }
        'PASS v8364 SetupHpcDatabase.ps1 and four DBA SQL digests'
        if ($parser) { 'PASS SQL Server 2022 ScriptDom syntax of four media SQL files' }
    } finally { $archive.Dispose() }
}

$cfg = [pscustomobject]@{
    node='HN01'; sql_fqdn='SQL01.hpc.test'; sql_private_ip='10.77.0.7'; thumbprint=('a' * 40)
    phase='Execute'; action='SqlInit'; generation='v1'; packageRoot=$PSScriptRoot
}
$connections = @{}
foreach ($arg in Get-HpcSetupArguments $cfg) {
    if ($arg -match '^-(\w+)DbConStr:"([^"]+)"$') {
        $value = $Matches[2]
        Assert-Test ($arg.Split(':').Length -eq 2) 'SdmL would truncate the SQL argument.'
        $db = @(Get-LabDbPlan | Where-Object Flag -eq $Matches[1])
        Assert-Test ($db.Count -eq 1) 'Ambiguous database flag.'
        Assert-McmStoredConnection $value $db[0].Name
        $connections[$db[0].Name] = $value
    }
}
Assert-Test ($connections.Count -eq 7) 'Seven setup arguments required.'
$sample = $connections.HPCScheduler
foreach ($bad in @(
    $sample.Replace('SQL01','tcp:SQL01'), $sample.Replace('SQL01','CM01'), $sample.Replace('1433','1434'), $sample.Replace('HPCScheduler','master'),
    $sample.Replace('Encrypt=True','Encrypt=False'), $sample.Replace('Certificate=False','Certificate=True'),
    $sample.Replace('Integrated Security=True','Integrated Security=False'), ($sample+'Password=MARKER;'),
    ($sample+'Failover Partner=CM01;'), ($sample+'User Id=MARKER;')
)) { Expect-Failure { Assert-McmStoredConnection $bad HPCScheduler } 'Invalid persisted' }

$trace = [Collections.Generic.List[string]]::new()
$reject = ''
$caller = 'NT AUTHORITY\SYSTEM'
function Get-GuestIdentity { $caller }
function Get-LabSqlAddress($ServerName) { '10.77.0.7' }
function Get-LabStorageConnection { $connections.HPCHAStorage }
function New-McmSqlLock { [Threading.Mutex]::new($false) }
function Get-NetTCPConnection($RemoteAddress,$RemotePort,$State) { [pscustomobject]@{OwningProcess=72} }
function Get-CimInstance($ClassName,$Filter) { [pscustomobject]@{ProcessId=72} }
function Invoke-McmDatabaseMedia($Zip) {
    Assert-Test ($Zip -match 'media[\\/]v8364.zip$') 'Media path mismatch.'
    $trace.Add('Media')
    if ($reject -eq 'Media') { throw 'Media error.' }
}
function Invoke-McmSqlScalar($Database,$Query,$Phase) {
    $trace.Add($Phase)
    $text = Get-McmSqlText $Database $Query
    if ($env:COMPUTERNAME -eq 'SQL01') {
        Assert-Test ($text.Contains("CONNECTIONPROPERTY('net_transport')") -and $text.Contains("N'Shared memory'") -and
            $text.Contains("ISNULL(SUSER_SNAME(),N'') <> N'NT AUTHORITY\SYSTEM'") -and
            $text.Contains('NOT IN (N''NT AUTHORITY\SYSTEM'',N''HPCLAB\SQL01$'')')) 'Missing local identity constraints.'
    } else {
        Assert-Test ($text.Contains('ORIGINAL_LOGIN() <> SUSER_SNAME()') -and $text.Contains("N'TCP'") -and
            $text.Contains("CONNECTIONPROPERTY('local_tcp_port')") -and !$text.Contains('HPCLAB\SQL01$')) 'Unexpected remote identity exception.'
    }
    if ($parser -and $batches.Add($text)) {
        $problems = $null
        $null = $parser.Parse([IO.StringReader]::new($text),[ref]$problems)
        if ($problems.Count) { throw "SQL syntax at $Phase in $Database : $($problems[0].Message)" }
    }
    if ($reject -eq $Phase) { throw "Simulated $Phase error." }
    switch ($Phase) {
        Guard {
            Assert-Test ($Query -match 'sys.databases' -and $Query -match 'sys.messages' -and
                         $Query -match 'sys.server_principals') 'SQL preflight incomplete.'
        }
        VerifyGrant {
            Assert-Test ($Query -match 'ALTER AUTHORIZATION' -and $Query -match 'EXECUTE AS LOGIN' -and
                         $Query.Contains('HPCLAB\HN01$')) 'Identity checks missing.'
        }
        Revoke { Assert-Test ($Query.Contains('DROP MEMBER [NT AUTHORITY\SYSTEM]')) 'Missing revocation.' }
        ConfirmRevoke { return 0 }
        Probe {
            if ($cfg.action -eq 'SqlMachine') { Assert-Test ($Query.Contains('HPCLAB\HN01$')) 'Wrong SQL identity.' }
            else { Assert-Test ($Query.Contains('HPCLAB\hpcsetup')) 'Wrong SQL identity.' }
            if ($reject -eq 'LastDb' -and $Database -eq 'HPCHAWitness') { throw 'Existing schema.' }
        }
        Readback {
            foreach ($db in Get-LabDbPlan) {
                if ($Query.Contains("'$($db.Key)DbConnectionString'")) { return $connections[$db.Name] }
            }
            throw 'Unexpected binding.'
        }
    }
    return 1
}

$previous = $env:COMPUTERNAME
try {
    $env:COMPUTERNAME = $cfg.node = 'CM01'
    Expect-Failure { Invoke-McmSql $cfg } 'SQL01'
    $env:COMPUTERNAME = $cfg.node = 'SQL01'
    $cfg.generation = 'v2'
    Expect-Failure { Invoke-McmSql $cfg } 'SQL01'
    $cfg.generation = 'v1'
    $cfg.sql_fqdn = 'CM01.hpc.test'
    Expect-Failure { Invoke-McmSql $cfg } 'dedicated'
    $cfg.sql_fqdn = 'SQL01.hpc.test'
    $caller = 'HPCLAB\hpcsetup'
    Expect-Failure { Invoke-McmSql $cfg } 'context'
    $caller = 'NT AUTHORITY\SYSTEM'
    Assert-Test (!$trace.Count) 'SQL touched before scope guard.'
    foreach ($reject in 'Guard','Media','VerifyGrant') {
        $trace.Clear()
        Expect-Failure { Invoke-McmSql $cfg } $reject
        Assert-Test (($trace -join ',').EndsWith('Revoke,ConfirmRevoke')) 'DBA privilege leaked.'
        if ($reject -eq 'Guard') { Assert-Test ('Media' -notin $trace) 'Media ran despite failed guard.' }
    }
    $reject = ''
    $trace.Clear()
    $init = Invoke-McmSql $cfg
    Assert-Test ($init.databases -eq 7 -and $init.dba_revoked -and
        ($trace -join '') -eq ('GuardMediaVerifyInstance' + ('VerifyGrant' * 7) + 'RevokeConfirmRevoke')) 'SQL setup ordering.'
    $trace.Clear()
    $env:COMPUTERNAME = $cfg.node = 'HN01'
    $reject = 'LastDb'
    Expect-Failure { Test-LabEmptyDatabases $cfg } 'Existing schema'
    $reject = ''
    Assert-Test (Test-LabEmptyDatabases $cfg) 'Fresh preflight failed.'
    Assert-Test ((Invoke-McmVerifySql $cfg).persisted) 'Setup readback failed.'
    $cfg.action = 'SqlMachine'
    $machine = Invoke-McmSql $cfg
    Assert-Test ($machine.machine -and $machine.service_processes -eq 1 -and $machine.persisted) 'Machine probe incomplete.'
    $connections.HPCManagement = $sample
    Expect-Failure { Invoke-McmSql $cfg } 'Invalid persisted'
    Assert-Test (($trace -join '') -eq ('Probe' * 14 + (('Probe' * 7 + 'Readback' * 6) * 2) +
                'Probe' * 7 + 'Readback')) 'Readback changed state.'
} finally { $env:COMPUTERNAME=$previous }
if ($parser) { "PASS SQL Server 2022 ScriptDom syntax of $($batches.Count) distinct batches" }
'PASS MCM SQL guard, grant, revocation, seven catalogs, setup and machine identities, TLS and readback'
