#requires -Version 7.4
# Exercise the real client state machine with a journal reload before every action.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../src/Workflow.ps1"
. "$PSScriptRoot/../src/Client.ps1"
$dir = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
$null = New-Item $dir -ItemType Directory
$ctx = @{
    Journal=@{lab='run09-test';phase='joining';certs=@{};restart=@{};jobIds=@();done=@()}
    Lab=@{private_ips=@{CL01='10.77.0.20';CA01='10.77.0.5'}}
    LocalCrl=$true;Directory=$dir
}
$sim = @{calls=@();submitted=@{};fault='';next=100;setup=0}
function Assert-Test($Ok,$Message) { if (!$Ok) { throw $Message } }
function Expect-Stop([scriptblock]$Body,$Pattern) {
    try { & $Body }
    catch {
        if ($_.Exception.Message -like $Pattern) { return }
        throw
    }
    throw "Expected rejection $Pattern"
}
function Step($Action) {
    $file = Join-Path $dir 'state.json'
    if (Test-Path $file) { $ctx.Journal = Get-Content $file -Raw | ConvertFrom-Json -AsHashtable }
    Invoke-Run09 $ctx $Action
}
function Invoke-LabWorkflow($Context,$Action) {
    $state = $Context.Journal
    switch ($Action) {
        'Domain' { $state.phase='domain' }
        'CaTest' { $state.certificate_mode='Adcs';$state.pki=@{probeState='complete';crlNumber=2;pin='F'*40} }
        'Install' { $state.phase='v1';$state.certs.v1='A'*40;$state.jobIds=@(1,2) }
        'Rotate' { $state.phase='v2';$state.certs.v2='B'*40;$state.jobIds+=@(8,9) }
        'Test' { $state.jobIds+=@(($state.jobIds.Count+1)..($state.jobIds.Count+2)) }
        'Workloads' { $state.jobIds+=@(($state.jobIds.Count+1)..($state.jobIds.Count+3)) }
        'SqlSessions' { $state.client.rounds[$state.phase].sqlVerified=1 }
        default { throw 'Unexpected control action.' }
    }
    Save-LabJournal $Context
}
function Invoke-ClientPki($Context) {
    Assert-Test $Context.Journal.client.untrusted 'Trusted before negative test.'
    $Context.Journal.pki.clientProbeState = 'complete'
    $Context.Journal.pki.crlNumber = 3
    Save-LabJournal $Context
}
function Restart-LabVM($Context,$Node) { $sim.calls += "$Node/reboot" }
function Invoke-GuestCommand($Context,$Node,$Config) {
    if ($Node -ne 'CL01' -or $Config.action -ne 'Boot') { throw 'Unexpected legacy request.' }
    @{boot='639333000000000000'}
}
function Invoke-ClientCommand($Context,$Node,$Action,$Fields) {
    if ((Get-ClientRoute $Action).node -cne $Node) { throw 'Wrong target.' }
    $sim.calls += "$Node/$Action"
    switch ($Action) {
        { $_ -in 'ClientDirectory','ClientMember','ClientDirectoryCheck' } {
            @{ready=$true;sealed=$true;submitSid='S-1-5-21-1-2-3-1101';denySid='S-1-5-21-1-2-3-1102'}
        }
        'ClientJoin' {
            if ($sim.fault -eq 'join') { throw 'join failed' }
            @{ready=$true;reboot=$true;boot='639331000000000000'}
        }
        { $_ -in 'ClientSeal','ClientDisable' } { @{ready=$true;sealed=$true;disabled=$true} }
        'ClientSetup' { $sim.setup++;@{ready=($sim.setup -gt 1);code=3010;boot='639332000000000000';reboot=($sim.setup -eq 1)} }
        'ClientCheck' {
            $files = 'job.exe','ccppsh.dll','Microsoft.Hpc.Scheduler.dll','HpcJobManager.exe',
                'HpcClientVersion.dll','HpcCommon.dll','Microsoft.Hpc.Scheduler.Session.dll'
            if ($sim.fault -eq 'partialBuild') { $files = $files[0..3] }
            @{role='Client';version='6.3.8364.0';verified_files=$files;setup_code=3010;boot='639332000000000000';firewall=$true;sql_tcp='timeout';ports=@(5802);validation=2}
        }
        'ClientTrustDenied' { @{trust='Denied'} }
        'ClientTrustOk' { @{trust='Accepted'} }
        'ClientReject' { @{denied=$true;stage='Create';jobName=$Fields.jobName} }
        'ClientSubmit' {
            $sim.next++
            $sim.submitted.Add($Fields.jobName,$sim.next)
            if ($sim.fault -eq 'lost') { throw 'lost reply' }
            @{jobName=$Fields.jobName;jobId=$sim.next;mode=$Fields.mode}
        }
        { $_ -in 'ClientRead','ClientAudit' } {
            $id = $sim.submitted[$Fields.jobName]
            $size = @{Pin1=1;Pin2=1;Automatic=1;Multi=8;Sweep=32}[$Fields.mode]
            $rows = foreach ($i in 1..$size) {
                $cn = if ($Fields.mode -eq 'Pin2' -or $i%2 -eq 0) { 'CN02' } else { 'CN01' }
                "$i,$cn,$($i*$i)"
            }
            $data = @{
                ready=$true;jobName=$Fields.jobName;mode=$Fields.mode;jobId=$id;submittedUnix=10002
                owner='HPCLAB\hpcsubmit09';runAs='HPCLAB\hpcsubmit09';state='Finished';rows=@($rows)
            }
            if ($Action -eq 'ClientRead') {
                return @{receipt=$data;origin=@{jobName=$Fields.jobName;processId=$id;startUnix=10000;endUnix=10003}}
            }
            if ($sim.fault -eq 'owner') { $data.owner='HPCLAB\hpcsetup' }
            if ($sim.fault -eq 'time') { $data.submittedUnix++ }
            if ($sim.fault -eq 'rows') { $data.rows[0]='1,CL01,1' }
            $data
        }
        'ClientNetwork' {
            $target = if ($sim.fault -eq 'host') { '10.77.0.11' } else { '10.77.0.10' }
            @{source='10.77.0.20';destination=$target;port=5802;processId=$Fields.processId;startUnix=10000
                endUnix=10003;eventUnix=10001;recordId=$Fields.processId}
        }
        { $_ -in 'ClientCapture','ClientCaptureEnd','ClientRole','ClientRemove' } { @{ready=$true} }
        default { throw "Unexpected test action $Action." }
    }
}
try {
    foreach ($key in 'lab_id','sql_fqdn','sql_admin','sql_private_ip','head_principal_id','admin_user','domain_fqdn','domain_netbios') {
        $ctx.Lab[$key]='fixture'
    }
    $ctx.HeadClientId=''
    $ctx.LocalCrl=$false
    Expect-Stop { Step Domain } '*local CRLs*'
    $ctx.LocalCrl=$true
    Expect-Stop { Step Install } '*fresh lab*'
    $initial = $ctx.Journal | ConvertTo-Json
    $sim.fault='join'
    Expect-Stop { Step Domain } '*join failed*'
    Assert-Test ($sim.calls[-1] -eq 'DC01/ClientSeal') 'Unclosed join delegation.'
    Step ClientCleanup
    $ctx.Journal = $initial | ConvertFrom-Json -AsHashtable
    Save-LabJournal $ctx
    $sim.fault=''
    Step Domain
    Step Domain
    Expect-Stop { Step Install } '*CaTest*'
    Step CaTest
    Step Install
    Expect-Stop { Step ClientInstall } '*Workloads*'
    Step Test
    $ctx.Journal.client.controlPending='v1-Automatic'
    Save-LabJournal $ctx
    Expect-Stop { Step Workloads } '*Unconfirmed HN01*'
    $ctx.Journal.client.Remove('controlPending')
    Save-LabJournal $ctx
    Step Workloads
    Expect-Stop { Step Workloads } '*both pairs*'
    Expect-Stop { Step Rotate } '*five v1*'
    $sim.fault='partialBuild'
    Expect-Stop { Step ClientInstall } '*build evidence*'
    Assert-Test ('HN01/ClientRole' -notin $sim.calls) 'Granted access before confirming the client build.'
    $sim.fault=''
    Step ClientInstall
    $sim.fault='lost'
    Expect-Stop { Step ClientTest } '*lost reply*'
    Assert-Test ($sim.calls[-1] -eq 'CL01/ClientCaptureEnd') 'Audit baseline not restored.'
    Expect-Stop { Step Rotate } '*five v1*'
    foreach ($case in @('owner','*job receipt*'),@('time','*disagree*'),@('rows','*task output*'),@('host','*matching CL01*')) {
        $sim.fault=$case[0]
        Expect-Stop { Step ClientTest } $case[1]
    }
    $sim.fault=''
    Step ClientTest
    Step ClientTest
    Expect-Stop { Step Rotate } '*SqlSessions*'
    Step SqlSessions
    Step Rotate
    Expect-Stop { Step ClientTest } '*control jobs*'
    Step Test
    Step Workloads
    Step ClientTest
    Step SqlSessions
    Step ClientCleanup
    Expect-Stop { Step ClientTest } '*closed*'
    $state = $ctx.Journal
    Assert-Test ($state.client.cleaned -and $state.jobIds.Count -eq 14 -and $sim.submitted.Count -eq 10) 'Missing or repeated jobs.'
    Assert-Test ($sim.setup -eq 2 -and @($sim.calls -eq 'CL01/reboot').Count -eq 2) 'Wrong reboot or setup count.'
    foreach ($gen in 'v1','v2') {
        $round = $state.client.rounds[$gen]
        $tasks = @($round.jobs.Values | ForEach-Object { $_.client.rows })
        Assert-Test ($round.complete -and $round.denied -and $tasks.Count -eq 43) 'Missing client results.'
    }
    Write-Output 'PASS Run 09 controller, 2 generations, 10 client jobs/86 tasks, interrupted join, lost submission, tamper, cleanup.'
} finally { Remove-Item -Recurse -Force -LiteralPath $dir }
