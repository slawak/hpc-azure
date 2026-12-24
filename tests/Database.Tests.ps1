# Standalone offline checks. The SQL, IMDS and registry adapters are replaced below.
param([string]$ScriptDomDll)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../src/guest/Database.ps1')
. (Join-Path $PSScriptRoot '../src/guest/Setup.ps1')

# Optional Azure SQL grammar check with the pinned Microsoft ScriptDom build.
# https://www.nuget.org/packages/Microsoft.SqlServer.TransactSql.ScriptDom/180.154.0
$sqlParser = $null
$checkedSql = [Collections.Generic.HashSet[string]]::new()
if ($ScriptDomDll) {
    $sha = '2722a9c67e525bcc2ef6fe6166025e49c5ad8006b9bfc92c81952a1618733036'
    if ((Get-FileHash -LiteralPath $ScriptDomDll -Algorithm SHA256).Hash -ne $sha) {
        throw 'Expected Microsoft ScriptDom 180.154.0 for net8.0.'
    }
    Add-Type -LiteralPath $ScriptDomDll
    $sqlParser = [Microsoft.SqlServer.TransactSql.ScriptDom.TSql170Parser]::new(
        $true, [Microsoft.SqlServer.TransactSql.ScriptDom.SqlEngineType]::SqlAzure
    )
}

function Assert-DbTest($Result, $Why) {
    if (!$Result) { throw $Why }
}
function Assert-DbBlock([scriptblock]$Operation, [string]$Reason) {
    try { $null = & $Operation } catch {
        if ($_.Exception.Message -like "*$Reason*" -and $_.Exception.Message -notlike '*MARKER*') { return }
        throw
    }
    throw "Expected a rejection mentioning $Reason."
}

$cfg = [pscustomobject]@{
    sql_fqdn = 'hpc-sql01.database.windows.net'
    sql_private_ip = '10.7.0.4'
    head_principal_id = [guid]'00000000-0000-0000-0000-000000000001'
    head_client_id = [guid]'00112233-4455-6677-8899-aabbccddeeff'
}
$expectedSid = '0x33221100554477668899AABBCCDDEEFF'
Assert-DbTest ((Get-LabSqlSid $cfg.head_client_id) -ceq $expectedSid) 'Bad SID byte order.'
Assert-DbBlock { Get-LabSqlSid ([guid]::Empty) } 'application ID'
Assert-DbBlock { Get-LabSqlHost @{sql_fqdn='hpc.database.windows.net;UID=bad'} } 'FQDN'
Assert-DbBlock { Get-LabSqlHost @{sql_fqdn='hpc.privatelink.database.windows.net'} } 'FQDN'
Assert-LabSqlEndpoint $cfg @('10.7.0.4')
Assert-DbBlock { Assert-LabSqlEndpoint $cfg @('10.7.0.4','192.0.2.1') } 'private endpoint'
Assert-DbBlock { Assert-LabSqlEndpoint $cfg @('10.7.0.6') } 'private endpoint'

$imds = [pscustomobject]@{ client_id = $cfg.head_client_id; access_token = 'opaque' }
Assert-DbTest ((Resolve-LabSqlClientId $imds $cfg.head_principal_id) -eq $cfg.head_client_id) 'Opaque token handling.'
Assert-DbBlock { Resolve-LabSqlClientId $imds $cfg.head_principal_id ([guid]::NewGuid()) } 'disagree'
$claims = @{oid = $cfg.head_principal_id; appid = $cfg.head_client_id} | ConvertTo-Json -Compress
$body = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($claims)).TrimEnd('=').Replace('+','-').Replace('/','_')
$jwt = [pscustomobject]@{ access_token = "test.$body.test" }
$cid = Resolve-LabSqlClientId $jwt $cfg.head_principal_id $cfg.head_client_id
Assert-DbTest ($cid -eq $cfg.head_client_id) 'CLI client ID fallback.'
Assert-DbBlock { Resolve-LabSqlClientId $jwt ([guid]::NewGuid()) $cfg.head_client_id } 'object ID'
Assert-DbBlock { Resolve-LabSqlClientId $jwt $cfg.head_principal_id ([guid]::NewGuid()) } 'differs'
Assert-DbBlock { Resolve-LabSqlClientId $jwt $cfg.head_principal_id } 'No application ID'

$arguments = @(Get-LabDbArguments $cfg)
Assert-DbTest ($arguments.Count -eq 7) 'Expected exactly seven setup switches.'
$map = @{
    Mgmt='HPCManagement'; Schd='HPCScheduler'; Rpt='HPCReporting'; Diag='HPCDiagnostics'
    Mon='HPCMonitoring'; HAStorage='HPCHAStorage'; HAWitness='HPCHAWitness'
}
$storedValues = @{}
foreach ($arg in $arguments) {
    Assert-DbTest ($arg -cmatch '^-(\w+)DbConStr:"([^"]+)"$') 'Invalid setup flag.'
    $target = $map[$Matches[1]]
    $storedValues[$target] = $Matches[2]
    Assert-LabHpcConnection $storedValues[$target] $cfg.sql_fqdn $target
}
Assert-DbTest ($storedValues.Count -eq 7) 'Duplicate SQL target.'
# Run 08 reproduced MSI 1603 when an otherwise valid TCP endpoint was
# truncated by SdmL. Only the server setup flags need this restriction.
Assert-DbTest ($storedValues.HPCHAStorage.StartsWith("Data Source=$($cfg.sql_fqdn);")) 'Unexpected HA setup server.'
& {
    $dbWithProtocol = foreach ($arg in $arguments) {
        if ($arg -like '-HAStorageDbConStr:*') { $arg.Replace('Data Source=', 'Data Source=tcp:') }
        else { $arg }
    }
    function Get-LabDbArguments { $dbWithProtocol }
    Assert-DbBlock { Get-HpcSetupArguments @{node='HN01';thumbprint='a'*40} } 'protocol prefix'
}
$s = $storedValues.HPCManagement
Assert-LabHpcConnection ($s.Replace('UID=', 'User ID=')) $cfg.sql_fqdn 'HPCManagement'
foreach ($bad in @(
    $s.Replace('Encrypt=True','Encrypt=False'), $s.Replace('Certificate=False','Certificate=True'),
    $s.Replace('HPCManagement','master'), $s.Replace('hpc-sql01','wrong-server'),
    $s.Replace('AnyString','other'), ($s + 'Password=MARKER;'), 'Not a connection=MARKER'
)) {
    Assert-DbBlock { Assert-LabHpcConnection $bad $cfg.sql_fqdn 'HPCManagement' } 'lab policy'
}

# Exercise the real control flow, replacing the I/O adapters with deterministic doubles.
function Get-LabSqlAddress($ServerName) { $cfg.sql_private_ip }
function Get-LabSqlIdentity($PrincipalId, $ExpectedClientId) { $imds }
function Get-LabStorageConnection {
    return $storedValues.HPCHAStorage
}
$trace = [Collections.Generic.List[string]]::new()
$denyLast = $false
function Invoke-LabSqlScalar($ServerName, $Database, $Token, $Query, $Phase) {
    $trace.Add($Phase)
    if ($sqlParser -and $checkedSql.Add($Query)) {
        $errors = $null
        $reader = [IO.StringReader]::new($Query)
        try { $null = $sqlParser.Parse($reader, [ref]$errors) }
        finally { $reader.Dispose() }
        if ($errors.Count) { throw "SQL syntax error in $Phase / $Database. $($errors[0].Message)" }
    }
    if ($Query.Contains('sys.dm_exec_sessions')) {
        Assert-DbTest ($Phase -eq 'Readback' -and $Token -eq 'admin-MARKER') 'Expected read-only admin observation'
        Assert-DbTest ($Query.Contains('host_process_id IN (45)') -and $Query.Contains("original_security_id=$expectedSid")) 'Missing PID or identity filter'
        Assert-DbTest ($Query -notmatch '(?i)GRANT |ALTER |DROP |CREATE |INSERT |DELETE |UPDATE ') 'Unexpected SQL write'
        return '3:3:3'
    }
    if ($Phase -in 'Guard','Provision') {
        Assert-DbTest ($Token -eq 'admin-MARKER') 'Expected Entra admin token.'
        Assert-DbTest ($Query.Contains('sys.objects')) 'Missing empty database guard.'
        if ($denyLast -and $Database -eq 'HPCHAWitness') { throw 'Existing schema.' }
        if ($Phase -eq 'Provision') {
            Assert-DbTest ($Query.Contains("WITH SID = $expectedSid, TYPE = E")) 'Unexpected SQL SID.'
            Assert-DbTest ($Query -notmatch '(?i)db_owner ADD MEMBER|DROP |TRUNCATE |DELETE ') 'Unsafe SQL.'
        }
    } else {
        Assert-DbTest ($Token -eq $imds.access_token) 'Expected a separate VM token.'
        if ($Phase -eq 'Probe') {
            Assert-DbTest ($Query.Contains("DB_NAME() <> N'$Database'")) 'Missing database identity guard.'
            if ($Query.Contains('sys.objects')) {
                Assert-DbTest ($Query -notmatch '(?im)^\s*(GRANT|ALTER|DROP|CREATE|INSERT|DELETE|UPDATE)\b') 'Probe must be read only.'
                if ($denyLast -and $Database -eq 'HPCHAWitness') { throw 'Existing schema.' }
            } elseif (!$Query.Contains('OBJECT_ID(')) { throw 'Missing schema check.' }
        }
        if ($Phase -eq 'Readback') {
            Assert-DbTest ($Database -eq 'HPCHAStorage') 'Where is HAStorage?'
            foreach ($entry in Get-LabDbPlan) {
                if ($Query.Contains("'$($entry.Key)DbConnectionString'")) { return $storedValues[$entry.Name] }
            }
            throw 'Unexpected persisted key.'
        }
    }
    return 1
}

$previousHost = $env:COMPUTERNAME
try {
    $env:COMPUTERNAME = 'CN01'
    Assert-DbBlock { Invoke-LabDatabase Verify $cfg } 'HN01'
    Assert-DbBlock { Test-LabEmptyDatabases $cfg } 'HN01'
    $env:COMPUTERNAME = 'HN01'
    $credentialMock = [pscustomobject]@{sql_token='admin-MARKER'}
    function Get-NetTCPConnection($RemoteAddress,$RemotePort,$State) {
        Assert-DbTest ($RemoteAddress -eq $cfg.sql_private_ip -and $RemotePort -eq 1433 -and $State -eq 'Established') 'Wrong socket filter'
        [pscustomobject]@{OwningProcess=45}
    }
    function Get-CimInstance($ClassName,$Filter) {
        [pscustomobject]@{ProcessId=45}
        [pscustomobject]@{ProcessId=999}
    }
    $sessions = Invoke-LabDatabase SqlSessions $cfg $credentialMock
    Assert-DbTest ($sessions.samples.Count -eq 7 -and $sessions.process_count -eq 1 -and $sessions.samples[0].sid_matches -eq 3) 'Incomplete session readback'
    $trace.Clear()
    $denyLast = $true
    Assert-DbBlock { Invoke-LabDatabase Prepare $cfg $credentialMock } 'Existing schema'
    Assert-DbTest (($trace -join '') -eq ('Guard' * 7)) 'Provision ran before all guards had passed.'
    $denyLast = $false
    $trace.Clear()
    $probe = Invoke-LabDatabase SqlProbe $cfg $credentialMock
    Assert-DbTest ($probe.empty -eq 7 -and $probe.imds -and ($trace -join '') -eq ('Guard' * 7)) 'SQL preflight must only read'
    $trace.Clear()
    $prepared = Invoke-LabDatabase Prepare $cfg $credentialMock
    Assert-DbTest (($trace -join '') -eq ('Guard' * 7 + 'Provision' * 7 + 'Probe' * 7)) 'Bad prepare order.'
    Assert-DbTest (!$prepared.persisted -and $prepared.databases -eq 7) 'Unexpected prepare result.'
    $trace.Clear()
    Assert-DbTest (Test-LabEmptyDatabases -Config $cfg) 'Pre-setup check failed.'
    Assert-DbTest (($trace -join '') -eq ('Probe' * 7)) 'Expected seven read-only probes.'
    $trace.Clear()
    $denyLast = $true
    Assert-DbBlock { Test-LabEmptyDatabases -Config $cfg } 'Existing schema'
    Assert-DbTest (($trace -join '') -eq ('Probe' * 7)) 'Missed a newly populated catalog.'
    $denyLast = $false
    $trace.Clear()
    $verified = Invoke-LabDatabase Verify $cfg
    Assert-DbTest (($trace -join '') -eq ('Probe' * 7 + 'Readback' * 6)) 'Verify changed the database.'
    Assert-DbTest ($verified.persisted -and $verified.databases -eq 7) 'Unexpected verify result.'
    $storedValues.HPCScheduler = $s
    Assert-DbBlock { Invoke-LabDatabase Verify $cfg } 'lab policy'
    Assert-DbTest ((@($prepared,$verified) | ConvertTo-Json) -notmatch 'MARKER|opaque') 'Secret in output.'

    # A stale Prepare checkpoint must never reach setup.exe or write an attempt receipt.
    & {
        $workPath = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
        function Get-GuestWorkPath { $workPath }
        function Get-NoPriorInstallation { }
        function Get-FakeCertificate { [pscustomobject]@{HasPrivateKey=$true} }
        function Get-FakeBootTime { [pscustomobject]@{LastBootUpTime=[datetime]::UtcNow} }
        function Get-HpcSetupMedia { $trace.Add('Media'); Join-Path $workPath 'setup.exe' }
        $processResult = @{code=0}
        function Get-FakeSetupResult { $trace.Add('Start'); [pscustomobject]@{ExitCode=$processResult.code} }
        Set-Alias -Scope Local -Name Get-ItemProperty -Value Get-NoPriorInstallation
        Set-Alias -Scope Local -Name Get-Service -Value Get-NoPriorInstallation
        Set-Alias -Scope Local -Name Get-Item -Value Get-FakeCertificate
        Set-Alias -Scope Local -Name Get-CimInstance -Value Get-FakeBootTime
        Set-Alias -Scope Local -Name Start-Process -Value Get-FakeSetupResult
        $setupConfig = [pscustomobject]@{
            lab_id='demo'; node='HN01'; thumbprint=('a' * 40); sql_fqdn=$cfg.sql_fqdn
            sql_private_ip=$cfg.sql_private_ip; head_principal_id=$cfg.head_principal_id
        }
        $null = [IO.Directory]::CreateDirectory($workPath)
        try {
            $script:denyLast = $true
            $trace.Clear()
            Assert-DbBlock { Install-GuestHpc $setupConfig } 'Existing schema'
            Assert-DbTest (($trace -join '') -eq ('Media' + 'Probe' * 7)) 'Incorrect preflight order.'
            $script:denyLast = $false
            $trace.Clear()
            $null = Install-GuestHpc $setupConfig
            Assert-DbTest (($trace -join '') -eq ('Media' + 'Probe' * 7 + 'Start')) 'Unexpected head setup sequence.'
            $trace.Clear()
            $null = Install-GuestHpc $setupConfig
            Assert-DbTest ($trace.Count -eq 0) 'A completed head must skip checks and setup.'
            $receipt = Join-Path $workPath 'installation.json'
            $prior = Get-Content -Raw -LiteralPath $receipt | ConvertFrom-Json
            $prior.code = '0'
            $prior | ConvertTo-Json | Set-Content -LiteralPath $receipt
            Assert-DbBlock { Install-GuestHpc $setupConfig } 'receipt'
            Assert-DbTest ($trace.Count -eq 0) 'Malformed receipt must not repeat setup.'
            Remove-Item -LiteralPath $receipt
            $setupConfig.node = 'CN01'
            $null = Install-GuestHpc $setupConfig
            Assert-DbTest (($trace -join '') -eq 'MediaStart') 'A compute node must skip database checks.'
            foreach ($code in $null,1603) {
                Remove-Item -LiteralPath $receipt
                $processResult.code=$code
                $trace.Clear()
                Assert-DbBlock { Install-GuestHpc $setupConfig } 'setup exit code'
                Assert-DbBlock { Install-GuestHpc $setupConfig } 'receipt'
                Assert-DbTest (($trace -join '') -eq 'MediaStart') 'Partial installation must not run twice.'
                $recorded = Get-Content -Raw -LiteralPath $receipt | ConvertFrom-Json
                Assert-DbTest ($recorded.code -eq $(if ($null -eq $code) { -1 } else { $code })) 'Invalid failure receipt.'
            }
        } finally { Remove-Item -LiteralPath $workPath -Recurse -Force }
    }
} finally { $env:COMPUTERNAME = $previousHost }
if ($sqlParser) { "PASS ScriptDom SqlAzure parser ($($checkedSql.Count) distinct batches)" }
'PASS Database (offline mappings, identity, guard, grants, verification and redaction)'
