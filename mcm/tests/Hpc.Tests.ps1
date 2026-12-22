# Portable contract tests. No Azure, ConfigMgr, Windows registry or installer calls.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../../src/guest/Main.ps1"
. "$PSScriptRoot/../../src/guest/Setup.ps1"
. "$PSScriptRoot/../common/Plan.ps1"
. "$PSScriptRoot/../guest/Runtime.ps1"
. "$PSScriptRoot/../guest/Cert.ps1"
. "$PSScriptRoot/../guest/Hpc.ps1"

function Assert-True([bool]$Value,[string]$Case) {
    if (!$Value) { throw "FAIL $Case" }
}
function Assert-Rejected([scriptblock]$Block,[string]$Pattern) {
    try { $null = & $Block }
    catch {
        if ($_.Exception.Message -like $Pattern) { return }
        throw
    }
    throw "Expected rejection matching $Pattern."
}
& {
    $fixtureClient=@{waited=$false;timeout=$false}
    function Get-Service($Name) {
        if ($Name -cne 'CcmExec') { throw 'Unexpected service' }
        $mock=[pscustomobject]@{}
        $mock | Add-Member ScriptMethod WaitForStatus {
            param($Status,$Duration)
            if ($Status -cne 'Running' -or $Duration.TotalSeconds -ne 300) { throw 'Wrong wait' }
            $fixtureClient.waited=$true
            if ($fixtureClient.timeout) { throw 'Client timeout' }
        }
        $mock
    }
    Wait-McmClientAfterRestart
    Assert-True $fixtureClient.waited 'Client readiness'
    $fixtureClient.timeout=$true
    Assert-Rejected { Wait-McmClientAfterRestart } '*Client timeout*'
}
$folder = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
$originalName = $env:COMPUTERNAME
$fixture = @{
    boot='100'; cid=0; check=$true; selfSigned=$false; startCount=0; exitCode=3010
    dbReady=$true; block=$false; binding=''; version='6.3.8364.0'; stale=$false; retired=''
    validation=0; switches=@(); clusters=@(); args=''; work=$folder
}
$inputData = [pscustomobject]@{
    node='HN01'; runId=('a'*32); stepId='01-install'; action='Setup'; generation='v1'
    phase='Execute'; lab_id='hpcmcm08-12345678'; packageRoot=$folder
    sql_fqdn='SQL01.hpc.test'; sql_private_ip='10.77.0.7'
}
$vault = [pscustomobject]@{
    admin_password=(ConvertTo-SecureString 'fixture-admin' -AsPlainText -Force)
    job_password=(ConvertTo-SecureString 'fixture-job' -AsPlainText -Force)
}
function Get-GuestWorkPath { $fixture.work }
function Confirm-GuestDomain { param($Config) [pscustomobject]@{ready=$true} }
function Get-McmHpcBoot { $fixture.boot }
function Get-CimInstance { [pscustomobject]@{ LastBootUpTime = [datetime]::UtcNow } }
function Get-ItemProperty { return $null }
function Get-Service { return $null }
function Get-Item {
    param([string]$LiteralPath,[switch]$Force,$ErrorAction)
    if ($LiteralPath -like 'Cert:*') {
        $leaf = [pscustomobject]@{ Thumbprint=$LiteralPath.Split('\')[-1]; HasPrivateKey=$LiteralPath -like '*\My\*' }
        $leaf | Add-Member ScriptMethod Dispose {}
        return $leaf
    }
    Microsoft.PowerShell.Management\Get-Item -LiteralPath $LiteralPath -Force:$Force -ErrorAction Stop
}
function Get-HpcSetupMedia {
    param($Work)
    if ($fixture.block) { Invoke-WebRequest -Uri 'blocked' }
    if ((Get-Content -Raw (Join-Path $Work 'v8364.zip')) -ne 'fixture') { throw 'Invalid fake media.' }
    $dir = New-Item -ItemType Directory -Path (Join-Path $Work 'archive')
    $exe = Join-Path $dir.FullName 'setup.exe'
    [IO.File]::WriteAllText($exe,'fake')
    $exe
}
function Get-LabDbArguments {
    foreach ($flag in 'Mgmt','Schd','Rpt','Diag','Mon','HAStorage','HAWitness') {
        '-{0}DbConStr:"Data Source=SQL01.hpc.test;Integrated Security=True;Encrypt=True;"' -f $flag
    }
}
function Test-LabEmptyDatabases { param($Config) $fixture.dbReady }
function Invoke-McmVerifySql { param($Config) [pscustomobject]@{catalogs=7} }
function Start-Process {
    param($FilePath,$WorkingDirectory,$ArgumentList,[switch]$PassThru,[switch]$Wait)
    Assert-True ($Wait -and $PassThru -and (Get-Content -Raw $FilePath) -eq 'fake') 'local validated setup'
    $fixture.startCount++
    $fixture.args=$ArgumentList
    [pscustomobject]@{ExitCode=$fixture.exitCode}
}
function Read-McmCertRecord {
    param($Config,$Label)
    if ($Label -ne 'revoked') { throw 'Expected the reviewed public certificate pins.' }
    [pscustomobject]@{v1=('1'*40); v2=('2'*40); ca=('3'*40); selfSignedV1=$fixture.selfSigned}
}
function Assert-LabStoredCertificate {
    param($Thumbprint,$Issuer,[switch]$LocalCrl)
    Assert-True ($LocalCrl -and $Issuer.Thumbprint -eq ('3'*40)) 'validate CA before setup'
}
function Confirm-GuestCertificateValidation { param([switch]$Initialize) if ($Initialize) { $fixture.validation++ } }
function Test-McmSqlIsolation {
    param($Address)
    Assert-True ($Address -eq '10.77.0.7') 'SQL01 isolation target'
    'timeout'
}
function Get-GuestHealth {
    param($Config)
    if ($Config.node -ne 'HN01') { $null = Test-GuestSqlIsolation $Config.sql_private_ip }
    if ($fixture.version -ne '6.3.8364.0') { throw 'HPC version drift.' }
    [pscustomobject]@{boot=$fixture.boot; version=$fixture.version}
}
function Invoke-LabCertificate {
    param($Config,$Action)
    if ($Action -eq 'Switch') { $fixture.switches += $Config.generation }
    if ($Action -eq 'Check' -and !$fixture.check) { throw 'Wrong certificate.' }
    [pscustomobject]@{action=$Action; thumbprint=$Config.thumbprint}
}
function Remove-LabPreviousCertificate { param($Previous) $fixture.retired=$Previous }
function Invoke-LabCluster {
    param($Action,$Config,$Secrets)
    $fixture.clusters += $Action
    if ($Action -ne 'Job') { return [pscustomobject]@{action=$Action} }
    if ($Config.PSObject.Properties['workload']) {
        $count = @{Automatic=1;Multi=8;Sweep=32}[$Config.workload]
        if (!$fixture.stale) { $fixture.cid++ }
        return [pscustomobject]@{mode=$Config.workload; scheduler='HN01'; job_id=$fixture.cid
            state='Finished'; identity='HPCLAB\hpcjob'; results=@(1..$count)}
    }
    [pscustomobject]@{jobs=@(foreach ($node in 'CN01','CN02') {
        $fixture.cid++
        [pscustomobject]@{target=$node;hostname=$node;allocated_nodes=$node;identity='HPCLAB\hpcjob'
            state='Finished';exit_code=0;job_id=$fixture.cid}
    })}
}
try {
    $env:COMPUTERNAME='HN01'
    $media = New-Item -Path (Join-Path $folder 'media') -ItemType Directory -Force
    $zip = Join-Path $media.FullName 'v8364.zip'
    [IO.File]::WriteAllText($zip,'fixture')
    $fixture.block=$true
    Assert-Rejected { Get-McmSetupMedia $zip } '*Only the MCM distribution point*'
    $fixture.block=$false
    Assert-Rejected { Invoke-McmHpc $inputData $vault | Out-Null; Invoke-McmHpc $inputData $vault } '*Duplicate or inaccessible*'
    Assert-True ($fixture.startCount -eq 1 -and $fixture.validation -eq 1 -and
        $fixture.args -match '^-Unattend -Quiet -HeadNode' -and
        [regex]::Matches($fixture.args,'DbConStr:').Count -eq 7) 'single full install and seven DBs'
    Assert-True (!$inputData.PSObject.Properties['thumbprint']) 'caller config unchanged'
    $inputData.phase='Verify'
    Assert-Rejected { Invoke-McmHpc $inputData $vault } '*restart*'
    $fixture.boot='200'
    $after=Invoke-McmHpc $inputData $vault
    Assert-True ($after.bootChanged -and $after.code -eq 3010 -and $after.previousBoot -eq '100') 'reboot receipt'
    $inputData.generation='v2'
    Assert-Rejected { Invoke-McmHpc $inputData $vault } '*Invalid MCM*'
    $inputData.generation='v1'
    $inputData.phase='Execute'
    $inputData.stepId='02-new-request'
    $fixture.version='6.3.8363.0'
    Assert-Rejected { Invoke-McmHpc $inputData $vault } '*version drift*'
    $fixture.version='6.3.8364.0'
    $inputData.stepId='03-healthy'
    $again=Invoke-McmHpc $inputData $vault
    Assert-True ($again.reused -and $fixture.startCount -eq 1) 'healthy install reused'
    $inputData.action='Verify'
    Assert-True ((Invoke-McmHpc $inputData $vault).catalogs -eq 7) 'dedicated DB verification'
    foreach ($op in 'Configure','Join','Job','Automatic','Multi','Sweep','Drain') {
        $inputData.action=$op
        $null = Invoke-McmHpc $inputData $vault
    }
    Assert-True ($fixture.cid -eq 5) 'two targeted jobs plus three workloads'
    $fixture.stale=$true
    $inputData.action='Sweep'
    Assert-Rejected { Invoke-McmHpc $inputData $vault } '*Duplicate or inaccessible*'
    $inputData.action='Switch'
    $inputData.generation='v2'
    $inputData.stepId='04-switch'
    $null = Invoke-McmHpc $inputData $vault
    $fixture.boot='300'
    $inputData.phase='Verify'
    $fixture.check=$false
    Assert-Rejected { Invoke-McmHpc $inputData $vault } '*Wrong certificate*'
    $fixture.check=$true
    Assert-True ((Invoke-McmHpc $inputData $vault).bootChanged) 'switch verified after boot'
    $inputData.generation='v1'
    Assert-Rejected { Invoke-McmHpc $inputData $vault } '*receipt*'
    $inputData.generation='v2'
    $inputData.phase='Execute'
    $inputData.action='Resume'
    $null=Invoke-McmHpc $inputData $vault
    $inputData.action='Retire'
    $fixture.selfSigned=$true
    $null=Invoke-McmHpc $inputData $vault
    Assert-True ($fixture.retired -eq ('1'*40)) 'only v1 retired'
    $fixture.selfSigned=$false
    $env:COMPUTERNAME='CN01'
    Assert-Rejected { Invoke-McmHpc $inputData $vault } '*Invalid MCM*'
    $inputData.node='CN01'
    $inputData.action='Verify'
    Assert-Rejected { Invoke-McmHpc $inputData $vault } '*Invalid MCM*'
    $inputData.action='Health'
    $null = Invoke-McmHpc $inputData $vault
    $fixture.work=(New-Item -Path (Join-Path $folder 'cn') -ItemType Directory).FullName
    $inputData.action='Setup'
    $inputData.generation='v1'
    $fixture.exitCode=0
    $result=Invoke-McmHpc $inputData $vault
    Assert-True ($result.code -eq 0 -and $fixture.args -like '*-ComputeNode:"HN01"*' -and
        $fixture.args -notmatch 'DbConStr') 'compute setup has no DB flags'
    $inputData.node='HN01'
    $env:COMPUTERNAME='HN01'
    $fixture.dbReady=$false
    $fixture.work=(New-Item -Path (Join-Path $folder 'failed') -ItemType Directory).FullName
    Assert-Rejected { Invoke-McmHpc $inputData $vault } '*database preflight*'
    Assert-True ($fixture.startCount -eq 2) 'failed preflight blocked setup'
    $fixture.dbReady=$true
    $fixture.exitCode=1603
    $inputData.stepId='05-bad-exit'
    Assert-Rejected { Invoke-McmHpc $inputData $vault } '*setup exit code 1603*'
    $inputData.phase='Verify'
    $fixture.boot='400'
    Assert-Rejected { Invoke-McmHpc $inputData $vault } '*Missing completed operation*'
    $inputData.phase='Execute'
    $inputData.stepId='06-after-failure'
    Assert-Rejected { Invoke-McmHpc $inputData $vault } '*prior installation attempt*'
    Assert-True ($fixture.startCount -eq 3) 'no automatic reinstall on partial setup'
    $fixture.exitCode=0
    # Exercise the actual plan, context builder and generation selection. All
    # machine and cluster effects remain isolated in the mocks above.
    $plan = [pscustomobject]@{
        Schema=1; LabId=$inputData.lab_id; RunId=('d'*32); SiteCode='H08'
        Target=[pscustomobject]@{sql_fqdn=$inputData.sql_fqdn;sql_private_ip=$inputData.sql_private_ip}
        Steps=@(New-McmSteps -ExerciseRollback -Retire)
    }
    $fixture.dbReady=$true
    $fixture.stale=$false
    $fixture.cid=0
    $fixture.switches=@()
    $fixture.startCount=0
    $reboots=0
    foreach ($step in $plan.Steps) {
        if ($step.Action -in 'Preflight','SqlInit','SqlMachine','Stage','Probe','Revoked') { continue }
        foreach ($node in $step.Nodes) {
            $env:COMPUTERNAME=$node
            $fixture.work=Join-Path $folder $node
            $null=New-Item -ItemType Directory -Path $fixture.work -Force
            $config=Get-McmContext $plan $step.Id Execute $node $folder
            $result=Invoke-McmHpc $config $vault
            if ($step.Reboot) {
                $fixture.boot=[string]([long]$fixture.boot+1)
                $config=Get-McmContext $plan $step.Id Verify $node $folder
                $result=Invoke-McmHpc $config $vault
                Assert-True ($result.bootChanged) 'post-boot verification'
                $reboots++
            }
        }
    }
    Assert-True ($reboots -eq 12 -and $fixture.startCount -eq 3) 'three installs plus nine switches'
    Assert-True (($fixture.switches -join ',') -eq 'v2,v2,v2,v1,v1,v1,v2,v2,v2') 'rollback and second rotation'
    Assert-True ($fixture.cid -eq 20) '20 jobs including rollback and retirement'
    Write-Output 'PASS MCM guest setup/SQL guards, restart receipts, certificate checks, cluster and workload dispatch'
} finally {
    $env:COMPUTERNAME=$originalName
    $vault.admin_password.Dispose()
    $vault.job_password.Dispose()
    if (Test-Path -LiteralPath $folder) { Remove-Item -LiteralPath $folder -Recurse -Force }
}
