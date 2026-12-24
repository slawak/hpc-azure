#requires -Version 7.4
# Exercise real rotation and recovery with a persisted journal, no Azure calls.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../src/Azure.ps1"
. "$PSScriptRoot/../src/Workflow.ps1"
. "$PSScriptRoot/../src/Client.ps1"
function Expect-Stop([scriptblock]$Body,$Pattern) {
    try { & $Body }
    catch {
        if ($_.Exception.Message -like $Pattern) { return }
        throw
    }
    throw "Expected rejection $Pattern"
}

$lab = @{
    vm_ids=@{};vm_names=@{};lab_id='run09-test';subscription_id='test';resource_group='rg-test'
    private_ips=@{CL01='10.77.0.20';CA01='10.77.0.5'};sql_fqdn='example.test';sql_admin='fixture'
    sql_private_ip='10.77.0.6';head_principal_id='fixture';admin_user='fixture'
    domain_fqdn='hpc.test';domain_netbios='HPCLAB'
}
$servers = 'HN01','CN01','CN02'
foreach ($name in $servers) { $lab.vm_names[$name]=$name; $lab.vm_ids[$name]=[guid]::NewGuid().ToString() }
$dir = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
$now = [datetimeoffset]::UtcNow.ToUnixTimeSeconds()
$ctx = @{
    Lab=$lab;Directory=$dir;LocalCrl=$true;HeadClientId='fixture';Run09=$true;ClientExpiresUnix=$now+3600
    Credentials=@{job_password='fixture'}
    Journal=@{
        lab=$lab.lab_id;phase='rotating';drained=$false;restart=@{};jobIds=@();certs=@{v1='A'*40;v2='B'*40}
        done=@($servers | ForEach-Object { "$_/Stage/v2" })
        client=@{domain=$true;install=@{code=0};rounds=@{v2=@{complete=$true}}}
    }
}
$sim = @{
    gets=0;mode='updating';restarts=@();switches=@();boot='638201000000000000'
    after='638202000000000000';sqlMatch=1
}
function Start-Sleep([int]$Seconds) { if ($Seconds -ne 8) { throw 'Unexpected retry interval.' } }
function Invoke-LabArm($Method,$Uri,$Subscription) {
    if ($Method -ne 'GET' -or $Subscription -ne 'test' -or $Uri -notmatch '/virtualMachines/(\w+)\?') {
        throw 'Only VM reads may be retried.'
    }
    $target = $Matches[1]
    $sim.gets++
    $vm = @{vmId=$lab.vm_ids[$target];osProfile=@{computerName=$target};provisioningState='Updating'}
    if ($sim.gets -ge 2) {
        switch ($sim.mode) {
            'replacement' { $vm.vmId='different' }
            'rename' { $vm.osProfile.computerName='different' }
            'failed' { $vm.provisioningState='Failed' }
            'stuck' {}
            default { $vm.provisioningState='Succeeded' }
        }
    }
    @{properties=$vm}
}
function Get-LabGeneration {}
function Connect-LabGuest {}
function Get-OperatorToken { 'fixture' }
function Restart-LabVM($Context,$Node) {
    $sim.restarts += $Node
    if ($sim.restarts.Count -eq 1) { throw 'Lost ARM reply.' }
}
function Invoke-GuestCommand($Context,$Node,$Config) {
    switch ($Config.action) {
        'Switch' { $sim.switches += $Node; return @{boot=$sim.boot} }
        'Boot' { return @{boot=$sim.after} }
        'Job' {
            return @{jobs=@(foreach ($id in 1,2) {
                $target = "CN0$id"
                @{job_id=$id;target=$target;allocated_nodes=$target;hostname=$target
                  state='Finished';identity='HPCLAB\hpcjob';exit_code=0}
            })}
        }
        'SqlSessions' {
            $catalogs='HPCManagement','HPCScheduler','HPCReporting','HPCDiagnostics','HPCMonitoring','HPCHAStorage','HPCHAWitness'
            return @{process_count=2;samples=@(foreach ($catalog in $catalogs) {
                @{catalog=$catalog;sessions=1;sid_matches=$sim.sqlMatch;name_matches=1}
            })}
        }
        'Health' {
            if ($Node -eq 'HN01') {
                return @{role='HN';version='6.3.8364.0';verified_files=@('HpcSchedulerCore.dll','HpcSessionCore.dll','HpcScheduler.exe')}
            }
            return @{role='CN';version='6.3.8364.0';verified_files=@('HpcServerVersion.dll','HpcManagementCore.dll','HpcNodeManager.exe')}
        }
        { $_ -in 'Check','Verify','Drain','Resume' } { return @{ready=$true} }
        default { throw "Unexpected command $($Config.action)" }
    }
}
function Reload-Journal {
    $ctx.Journal = Get-Content "$dir/state.json" -Raw | ConvertFrom-Json -AsHashtable
}
$null = New-Item $dir -ItemType Directory
try {
    foreach ($deadline in @($now-1; $now+120)) {
        Expect-Stop { Assert-LabVmIdentity $lab HN01 $deadline } '*access time*'
    }
    if ($sim.gets) { throw 'Access guard ran too late.' }
    Assert-LabVmIdentity $lab HN01 $ctx.ClientExpiresUnix
    if ($sim.gets -ne 2) { throw 'Did not wait for readiness.' }
    foreach ($mode in 'replacement','rename','failed','stuck') {
        $sim.mode=$mode
        $sim.gets=0
        Expect-Stop { Assert-LabVmIdentity $lab HN01 } '*Terraform machine*'
        $expected = if ($mode -eq 'stuck') { 31 } else { 2 }
        if ($sim.gets -ne $expected) { throw "Unexpected retries for $mode" }
    }
    $sim.mode='ready'
    $ctx.ClientExpiresUnix=$now+600
    Expect-Stop { Switch-LabGeneration $ctx v2 v1 } '*access time*'
    Reload-Journal
    if ($sim.restarts.Count -or $ctx.Journal.client['pendingRestart']) { throw 'Late restart intent.' }
    $ctx.ClientExpiresUnix=$now+3600
    Expect-Stop { Switch-LabGeneration $ctx v2 v1 } '*Lost ARM reply*'
    Reload-Journal
    if ($ctx.Journal.client.pendingRestart.node -ne 'CN01') { throw 'Lost restart intent.' }
    Expect-Stop { Complete-ClientRestart $ctx CN01 Setup } '*Unexpected restart*'
    foreach ($stamp in $sim.boot,'638200000000000000','invalid') {
        $sim.after=$stamp
        Expect-Stop { Switch-LabGeneration $ctx v2 v1 } '*No later boot*'
        Reload-Journal
    }
    $sim.after='638202000000000000'
    Switch-LabGeneration $ctx v2 v1
    Reload-Journal
    $state=$ctx.Journal
    if ($state.phase -ne 'v2' -or $state.client['pendingRestart'] -or $state.restart.Count -or
        ($sim.restarts -join ',') -ne 'CN01,CN02,HN01' -or ($sim.switches -join ',') -ne 'CN01,CN02,HN01') {
        throw 'Restart or switch duplicated, missing or out of order.'
    }
    Invoke-Run09 $ctx SqlSessions
    Reload-Journal
    if ($ctx.Journal.client.rounds.v2.sqlVerified -ne 7) { throw 'Missing durable SQL checkpoint.' }
    $sim.sqlMatch=0
    Expect-Stop { Invoke-Run09 $ctx SqlSessions } '*unverified SQL*'
    Reload-Journal
    if ($ctx.Journal.client.rounds.v2['sqlVerified']) { throw 'Failed read inherited a successful checkpoint.' }
    Write-Host 'PASS bounded VM reads, expiry, lost ARM restart, resumed rotation and SQL invalidation'
} finally { Remove-Item -Recurse -Force -LiteralPath $dir }
