# Standalone offline checks. Optional read-only verification of the full ZIP requires Windows.
[CmdletBinding()]
param([string]$MediaPath)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../Common.ps1')
. (Join-Path $PSScriptRoot '../Operations/Health.ps1')
. (Join-Path $PSScriptRoot '../Setup/Install.ps1')

function Assert-Case([bool]$Test,[string]$Label) {
    if (!$Test) { throw "Failed: $Label" }
}
function Expect-Failure([scriptblock]$Test,[string]$Pattern) {
    try { $null = & $Test } catch {
        if ($_.Exception.Message -like $Pattern) { return }
        throw
    }
    throw "Expected a rejection matching $Pattern."
}
$C = [pscustomobject]@{
    Name='farm'; Head='controller'; Computes=@('w01','w02'); Domain='farm.example.org'
    NetBios='FARM'; SetupUser='FARM\installer'; JobUser='FARM\worker'
    Addresses=[pscustomobject]@{controller='192.0.2.1';w01='192.0.2.2';w02='192.0.2.3'}
    SqlServer='db.farm.example.org'; SqlPort=15433; SqlAddress='192.0.2.200'
}
$G = [pscustomobject]@{Thumbprint='A'*40; LeafSha256='B'*64; Id='d'*32}
$mock = @{
    Starts=0; Queries=@(); Boot=[datetime]'2026-01-01'; Code=3010; System=$false; Bound=$G.Thumbprint
    Role='HN'; Build='6.3.8364.0'; Service=''; LocalSql=$false; L2=$false; Open=$false
    SqlDns=$C.SqlAddress; DomainRole=3; Firewall=$true; Port=443; Socket=321; Empty=$true
    Storage='HPCHAStorage'; Corrupt=''; Occupied=''; Trace=@(); Existing=$false; BrokenChain=$false
}
$original = $env:COMPUTERNAME
$root = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $root
try {
    $env:COMPUTERNAME=$C.Head
    $headArgs = @(Get-HpcInstallArguments $C $G)
    Assert-Case ($headArgs.Count -eq 11 -and ($headArgs[0..2] -join ' ') -ceq '-Unattend -Quiet -HeadNode') 'head switch set'
    $expected = [ordered]@{
        Mgmt='HPCManagement'; Schd='HPCScheduler'; Rpt='HPCReporting'; Diag='HPCDiagnostics'
        Mon='HPCMonitoring'; HAStorage='HPCHAStorage'; HAWitness='HPCHAWitness'
    }
    foreach ($pair in $expected.GetEnumerator()) {
        $conn = "Data Source=db.farm.example.org,15433;Initial Catalog=$($pair.Value);Integrated Security=True;Encrypt=True;TrustServerCertificate=False;"
        Assert-Case (('-{0}DbConStr:"{1}"' -f $pair.Key,$conn) -cin $headArgs) "quoted $($pair.Key) connection without tcp prefix"
        Assert-HpcPersistedConnection $C $pair.Value $conn
    }
    foreach ($bad in @(
        $conn.Replace('Source=db','Source=tcp:db'), $conn.Replace('15433','1433'),
        $conn.Replace('HAWitness','HAStorage'), $conn.Replace('Encrypt=True;',''),
        $conn.Replace('TrustServerCertificate=False','TrustServerCertificate=True'),
        $conn.Replace('Security=True','Security=False'), ($conn+'Application Name=other;'), ''
    )) { Expect-Failure { Assert-HpcPersistedConnection $C HPCHAWitness $bad } '*Invalid persisted*' }
    foreach ($invalid in '10.0.0.1','tcp:db.farm.example.org','db.farm.example.org;bad','db" -NewClusterName:other') {
        $C.SqlServer=$invalid
        Expect-Failure { Get-HpcInstallArguments $C $G } '*Invalid SQL*'
    }
    $C.SqlServer='db.farm.example.org'
    $C.SqlPort=65536
    Expect-Failure { Get-HpcInstallArguments $C $G } '*Invalid SQL*'
    $C.SqlPort=15433
    Expect-Failure { Get-HpcInstallArguments $C @{Thumbprint='bad'} } '*thumbprint*'
    $env:COMPUTERNAME='unknown'
    Expect-Failure { Get-HpcInstallArguments $C $G } '*inventory*'
    $env:COMPUTERNAME=$C.Computes[1]
    $computeArgs = @(Get-HpcInstallArguments $C $G)
    Assert-Case (($computeArgs -join ' ') -ceq ('-Unattend -Quiet -ComputeNode:"controller" -SSLThumbprint:'+$G.Thumbprint)) 'compute arguments without SQL'
    $zip = Join-Path $root 'v8364.zip'
    [IO.File]::WriteAllText($zip,'truncated')
    Expect-Failure { Expand-HpcFullMedia $zip $root } '*local full*'
    'PASS setup arguments, SQL connection round trips and negative inputs, truncated media rejection.'
    if ($MediaPath) {
        if ($env:OS -ne 'Windows_NT') { throw 'Authenticode checks require Windows.' }
        $work = Join-Path $root 'media-check'
        $null = New-Item -ItemType Directory -Path $work
        try {
            $exe = Expand-HpcFullMedia $MediaPath $work
            Assert-Case (Test-Path -LiteralPath $exe -PathType Leaf) 'verified media'
            'PASS real ZIP, five SHA-256 digests and Microsoft signatures. No installer executed.'
        } finally { Remove-Item -LiteralPath $work -Recurse -Force }
    } else { 'SKIP full ZIP and Microsoft signatures. Use -MediaPath on Windows.' }

    # Simulate the OS, SQL client, signed setup process and certificate store.
    function Get-CimInstance {
        param($ClassName,$Filter)
        switch ($ClassName) {
            Win32_OperatingSystem { [pscustomobject]@{LastBootUpTime=$mock.Boot} }
            Win32_ComputerSystem { [pscustomobject]@{ Name=$env:COMPUTERNAME; DomainRole=$mock.DomainRole; Domain=$C.Domain } }
            Win32_Service {
                Assert-Case ($Filter -like "*Hpc%*") 'HPC service filter'
                [pscustomobject]@{ ProcessId=321 }
            }
            default { throw "Unexpected CIM class $ClassName" }
        }
    }
    function Test-ComputerSecureChannel { $true }
    function Get-NetFirewallProfile {
        param($PolicyStore)
        foreach ($i in 1..3) { [pscustomobject]@{Enabled=$mock.Firewall; DisabledInterfaceAliases=@()} }
    }
    function Get-HpcResolvedAddresses($Name) {
        if ($Name -eq $C.SqlServer) { return $mock.SqlDns }
        $C.Addresses.($Name.Split('.')[0])
    }
    function Test-HpcRunAsSystem { $mock.System }
    function Assert-HpcFreshHost { if ($mock.Existing) { throw 'Existing state.' } }
    function Assert-HpcSetupLeaf { if ($mock.BrokenChain) { throw 'Missing staged leaf.' } }
    function Get-ItemProperty {
        param($LiteralPath)
        [pscustomobject]@{InstalledRole=$mock.Role;NonDomainRole=0;SSLThumbprint=$mock.Bound;ClusterConnectionString=$C.Head}
    }
    function Get-Service {
        param($Name)
        if ($Name -eq 'MSSQL$COMPUTECLUSTER' -and !$mock.LocalSql) { return }
        $obj=[pscustomobject]@{}
        $obj | Add-Member -MemberType ScriptMethod -Name WaitForStatus -Value {param($status,$duration)}
        $mock.Trace += $Name
        $obj
    }
    function Get-NetTCPConnection {
        param($State)
        if ($State -eq 'Listen') { return [pscustomobject]@{LocalPort=$mock.Port} }
        [pscustomobject]@{RemoteAddress=$C.SqlAddress;RemotePort=$C.SqlPort;OwningProcess=$mock.Socket}
    }
    function Start-Sleep {}
    function Get-HpcBinaryBuild($Service) { $mock.Service=$Service; $mock.Build }
    function Assert-HpcComputeIsolation { if ($mock.Open) { throw 'SQL reachable.' } }
    function Confirm-HpcValidationLevel {
        param([switch]$Initialize)
        if ($Initialize) { $mock.L2=$true }
        if (!$mock.L2) { throw 'Missing L2.' }
    }
    function Expand-HpcFullMedia($MediaPath,$Workspace) { Join-Path $Workspace 'setup.exe' }
    function Start-Process {
        param($FilePath,$WorkingDirectory,$ArgumentList,[switch]$PassThru,[switch]$Wait)
        Assert-Case ($PassThru -and $Wait -and $FilePath -eq (Join-Path $WorkingDirectory 'setup.exe')) 'synchronous installer'
        $expectedArgs = if ($env:COMPUTERNAME -eq $C.Head) { $headArgs } else { $computeArgs }
        Assert-Case ($ArgumentList -ceq ($expectedArgs -join ' ')) 'exact command'
        $mock.Starts++
        [pscustomobject]@{ExitCode=$mock.Code}
    }
    function Get-HpcStorageConnection { Get-HpcCatalogConnection $C $mock.Storage }
    function Invoke-HpcSqlProbe($Cluster,$Database,$Query,[bool]$Machine) {
        Assert-Case ($Machine -eq $mock.System) 'SQL identity propagation'
        $mock.Queries+=$Database
        if ($Query -match "dkey=N'([a-zA-Z]+)DbConnectionString'") {
            $key=$Matches[1]
            Assert-Case ($Database -eq 'HPCHAStorage' -and $Query.Contains('HAVING COUNT(*)=1')) 'one persisted row'
            $db = Get-HpcCatalogPlan | Where-Object { $_.Key -eq $key }
            if ($mock.Corrupt -eq $db.Name) { return 'bad' }
            return Get-HpcCatalogConnection $C $db.Name
        }
        if ($Query.Contains('sys.objects')) {
            Assert-Case (!$Machine -and $Query.Contains("'ALTER'),-1) <> 1")) 'setup permission check'
            return [int]($mock.Empty -and $Database -ne $mock.Occupied)
        }
        if ($Machine) { Assert-Case ($Query.Contains("'ALTER'),-1) <> 0")) 'machine permission check' }
        Assert-Case ($Query.Contains('OBJECT_ID')) 'expected schema'
        if ($mock['MissingSchema'] -eq $Database) { return 0 }
        return 1
    }
    function Invoke-SetupCase([string]$StateRoot=$root) {
        Invoke-HpcSetup -Cluster $C -Generation $G -MediaPath $zip -StateRoot $StateRoot
    }

    $env:COMPUTERNAME=$C.Head
    foreach ($case in @(
        @('System',$true,'*setup account*'), @('DomainRole',5,'*member server*'), @('Firewall',$false,'*Firewall*'),
        @('Existing',$true,'*Existing state*'), @('BrokenChain',$true,'*Missing staged*'),
        @('SqlDns','192.0.2.223','*approved address*'), @('Empty',$false,'*catalog check*')
    )) {
        $field,$badValue,$pattern=$case
        $saved=$mock[$field]; $mock[$field]=$badValue
        Expect-Failure { Invoke-SetupCase } $pattern
        $mock[$field]=$saved
    }
    $marker=Join-Path $root 'installation.json'
    Assert-Case ($mock.Starts -eq 0 -and !(Test-Path -LiteralPath $marker)) 'no installation on invalid preflight'
    $mock.Queries=@()
    $result=@(Invoke-SetupCase)
    Assert-Case ($result.Count -eq 1 -and $result[0].Code -eq 3010 -and !$result[0].Reused -and $mock.L2) '3010 and level 2'
    Assert-Case (($mock.Queries -join ',') -ceq ($expected.Values -join ',')) 'seven preflight checks'
    Expect-Failure { Invoke-SetupCase } '*reboot incomplete*'
    $mock.Boot=$mock.Boot.AddMinutes(2)
    $repeat=@(Invoke-SetupCase)
    Assert-Case ($repeat.Count -eq 1 -and $repeat[0].Reused -and $repeat[0].Code -eq 0 -and $mock.Starts -eq 1) 'verified reuse after reboot'
    $savedReceipt = [IO.File]::ReadAllText($marker)
    foreach ($case in @(
        @('Code',$false), @('Code',''), @('Code','0'),
        @('Boot',12345678), @('Cluster',$true)
    )) {
        $field,$badValue=$case
        $damaged = $savedReceipt | ConvertFrom-Json
        $damaged.$field = $badValue
        [IO.File]::WriteAllText($marker,($damaged | ConvertTo-Json -Compress))
        Expect-Failure { Invoke-SetupCase } '*installation receipt*'
    }
    [IO.File]::WriteAllText($marker,$savedReceipt)
    Assert-Case ($mock.Starts -eq 1) 'invalid receipts never authorize setup'
    $mock.Bound='F'*40
    Expect-Failure { Invoke-SetupCase } '*drift*'
    $mock.Bound=$G.Thumbprint
    $G.Id='b'*32
    Expect-Failure { Invoke-SetupCase } '*Reinstallation blocked*'
    $G.Id='d'*32
    $mock.System=$true
    $mock.Queries=@()
    $health=@(Invoke-HpcHealth $C -VerifySql)
    Assert-Case ($health.Count -eq 1 -and $health[0].Machine -and $health[0].Databases -eq 7 -and $health[0].Persisted) 'machine SQL checks'
    Assert-Case ($mock.Queries.Count -eq 13 -and $mock.Service -eq 'HpcScheduler' -and 'HpcManagement' -in $mock.Trace) '7 schema and 6 persisted SQL checks, head services'
    foreach ($case in @(
        @('Socket',987,'*service SQL connection*'), @('Port',9093,'*9093*'), @('Build','6.3.8328.0','*binary version*'),
        @('Role','CN','*role or binding*'), @('LocalSql',$true,'*local SQL*'), @('L2',$false,'*Missing L2*'),
        @('Storage','HPCScheduler','*persisted SQL*')
    )) {
        $field,$badValue,$pattern=$case
        $saved=$mock[$field]; $mock[$field]=$badValue
        Expect-Failure { Invoke-HpcHealth $C -VerifySql } $pattern
        $mock[$field]=$saved
    }
    foreach ($db in $expected.Values) {
        if ($db -eq 'HPCHAStorage') { continue }
        $mock.Corrupt=$db
        Expect-Failure { Invoke-HpcHealth $C -VerifySql } "*persisted SQL connection for $db*"
    }
    'PASS head setup, typed receipt, reboot gate, reuse, SYSTEM probe, service ownership and all seven stored catalog mappings.'

    Remove-Item -LiteralPath $marker
    $mock.System=$false
    $env:COMPUTERNAME=$C.Computes[1]
    $mock.Role='CN'
    $mock.Code=0
    $mock.Queries=@()
    $mock.Open=$true
    Expect-Failure { Invoke-SetupCase } '*SQL reachable*'
    $mock.Open=$false
    $compute=@(Invoke-SetupCase)
    Assert-Case ($compute.Count -eq 1 -and $compute[0].Code -eq 0) 'successful compute installation'
    Expect-Failure { Invoke-SetupCase } '*reboot incomplete*'
    $mock.Boot=$mock.Boot.AddMinutes(2)
    Assert-Case ((Invoke-SetupCase).Reused -and $mock.Service -eq 'HpcNodeManager') 'compute reuse'
    Expect-Failure { Invoke-HpcHealth $C -VerifySql } '*requires the head*'
    Assert-Case ($mock.Starts -eq 2 -and !$mock.Queries.Count) 'no compute SQL login'
    Remove-Item -LiteralPath $marker
    $mock.Code=1603
    Expect-Failure { Invoke-SetupCase } '*setup failed*'
    $mock.Boot=$mock.Boot.AddMinutes(2)
    Expect-Failure { Invoke-SetupCase } '*reboot incomplete*'
    Assert-Case ($mock.Starts -eq 3 -and (Get-Content -LiteralPath $marker -Raw | ConvertFrom-Json).Code -eq -1) 'no second installer on failed setup'
    Assert-Case (@(Get-ChildItem -LiteralPath $root -Directory).Count -eq 0) 'media workspace cleaned up'
    'PASS compute isolation, reboot after code 0, setup failure blocks retries, staging cleanup.'

    # Separate head fixtures. A failed server MSI can leave populated remote
    # catalogs even if the local role appears to have been rolled back.
    # https://github.com/slawak/hpc-azure/blob/2717840293c8cf4de9f604dc09ad84215ee70a24/docs/experiment-logs/20261221-08/README.md#L300-L308
    $env:COMPUTERNAME=$C.Head
    $mock.Role='HN'
    $mock.Queries=@()
    $headRoot = Join-Path $root 'failed-head'
    $null = New-Item -ItemType Directory -Path $headRoot
    Expect-Failure { Invoke-SetupCase $headRoot } '*setup failed (1603)*'
    $mock.Boot=$mock.Boot.AddMinutes(2)
    $mock.Occupied='HPCHAStorage'
    Expect-Failure { Invoke-SetupCase $headRoot } '*reboot incomplete*'
    Assert-Case ($mock.Starts -eq 4 -and $mock.Queries.Count -eq 7) 'failed head blocked before preflight'
    $headRoot = Join-Path $root 'replacement-head'
    $null = New-Item -ItemType Directory -Path $headRoot
    $mock.Queries=@()
    Expect-Failure { Invoke-SetupCase $headRoot } '*catalog check failed for HPCHAStorage*'
    Assert-Case ($mock.Starts -eq 4 -and $mock.Queries[-1] -eq 'HPCHAStorage' -and
        !(Test-Path -LiteralPath (Join-Path $headRoot 'installation.json'))) 'partial schema blocks new head'
    'PASS failed head MSI, blocked replay, partial SQL state on replacement head.'
    $G | Add-Member Source 'ExistingStore'
    $restore=@{Cluster=$C;Generation=$G;MediaPath=$zip;StateRoot=$headRoot;Reinstall=$true}
    Expect-Failure { Invoke-HpcSetup @restore } '*recovery target*'
    $C.Domain='hpc.test'
    $mock.MissingSchema='HPCScheduler'
    $mock.Code=0
    Expect-Failure { Invoke-HpcSetup @restore } '*Recovery database absent*'
    Assert-Case ($mock.Starts -eq 4) 'no destructive fresh install fallback'
    $mock.MissingSchema=''
    $mock.Queries=@()
    $headArgs+='-KeepData'
    $recovery=Invoke-HpcSetup @restore
    Assert-Case ($recovery.Code -eq 0 -and !$recovery.Reused -and $mock.Starts -eq 5 -and $mock.Queries.Count -eq 7) 'reinstall'
    'PASS recovery requires isolated existing store and all seven populated catalogs. Head setup preserves data.'
} finally {
    $env:COMPUTERNAME=$original
    Remove-Item -LiteralPath $root -Recurse -Force
}
