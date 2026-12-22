# Synthetic Run 09 with the real state and JSONL serializers, no Azure credentials.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../src/Workflow.ps1"
. "$PSScriptRoot/../src/ClientExport.ps1"
. "$PSScriptRoot/../src/guest/Main.ps1"

function Assert-Export($Condition,$Case) { if (!$Condition) { throw "FAIL $Case" } }
function Assert-NoExport([scriptblock]$Change,[string]$Expected='*') {
    $backup = [IO.File]::ReadAllText("$dir/state.json")
    $log = [IO.File]::ReadAllText("$dir/evidence.jsonl")
    try {
        $state = $backup | ConvertFrom-Json -AsHashtable
        & $Change
        Save-LabJournal @{Journal=$state;Directory=$dir}
        try { Export-ClientEvidence $dir $lab }
        catch { if ($_.Exception.Message -like $Expected) { return }; throw }
        throw "Expected blocked export for $Change."
    } finally {
        [IO.File]::WriteAllText("$dir/state.json",$backup)
        [IO.File]::WriteAllText("$dir/evidence.jsonl",$log)
    }
}

function Assert-BadCheckpoint([scriptblock]$Mutate,[string]$Expected) {
    Assert-NoExport {
        $events = @(Get-Content "$dir/evidence.jsonl" | ForEach-Object { $_ | ConvertFrom-Json -AsHashtable })
        $boots = @($events | Where-Object action -ceq ClientReboot)
        $reads = @($events | Where-Object action -ceq SqlSessions)
        $builds = @($events | Where-Object { $_.action -cin 'Health','ClientCheck' })
        & $mutate
        $events | ForEach-Object { $_ | ConvertTo-Json -Depth 9 -Compress } | Set-Content "$dir/evidence.jsonl"
    } $Expected
}

$lab = 'test-client-09'
$dir = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($dir)
try {
    $client = @{
        sealed=$true;installed=$true;untrusted=$true;capture=$false;rounds=@{};installBoot='638203000000000000'
        install=@{role='Client';version='6.3.8364.0';code=3010;validation=2;firewall=$true;sql_tcp='timeout'}
    }
    $pki = @{
        pin='A'*40;probeState='complete';clientProbeState='complete';clientBeforeRevocation=5;crlNumber=7
        issued=@{probe=@{revoked=$true};clientprobe=@{thumbprint='B'*40;revoked=$true}}
    }
    $state = @{
        lab=$lab;phase='v1';client=$client;certs=@{v1='C'*40;v2='D'*40};jobIds=@();pki=$pki
        certificate_mode='Adcs';subscription='do-not-export';private='=SUM(1,2)'
    }
    $ctx = @{Journal=$state;Directory=$dir}
    $state.phase = 'installing'
    Write-LabEvent $ctx HN01 Setup @{code=0;boot='638201000000000000'}
    Write-LabEvent $ctx CN01 Setup @{code=3010;boot='638201000000000000'}
    Write-LabEvent $ctx CN01 ClientReboot @{
        operation='Setup';generation='v1';code=3010;before='638201000000000000';after='638202000000000000'
    }
    Write-LabEvent $ctx CN02 Setup @{code=0;boot='638201000000000000'}
    $state.phase = 'v1'
    Write-LabEvent $ctx CL01 ClientReboot @{
        operation='ClientSetup';generation='v1';code=3010;before=$client.installBoot;after='638204000000000000'
    }
    Write-LabEvent $ctx CL01 ClientTrustDenied @{trust='Denied'}
    Write-LabEvent $ctx CL01 ClientProbe @{generation='clientprobe';verdict='Issued';thumbprint='B'*40;crl_number=5}
    Write-LabEvent $ctx CL01 ClientRevoked @{generation='clientprobe';verdict='Revoked';thumbprint='B'*40;crl_number=6}
    $id = 0
    $catalogs = 'HPCManagement','HPCScheduler','HPCReporting','HPCDiagnostics','HPCMonitoring','HPCHAStorage','HPCHAWitness'
    foreach ($gen in 'v1','v2') {
        $crl = if ($gen -eq 'v1') { 6 } else { 7 }
        $first = if ($gen -eq 'v1') { 'installing' } else { 'rotating' }
        if ($gen -eq 'v2') {
            $state.phase = $first
            foreach ($node in 'CN01','CN02','HN01') {
                Write-LabEvent $ctx $node ClientReboot @{
                    operation='Switch';generation='v2';code=0;before='638202000000000000';after='638205000000000000'
                    raw='do-not-export'
                }
            }
        }
        foreach ($phase in $first,$gen) {
            $state.phase = $phase
            $pair = @(foreach ($node in 'CN01','CN02') {
                $id++; $state.jobIds += $id
                @{target=$node;hostname=$node;allocated_nodes=$node;identity='hpclab\hpcjob'
                  job_id=$id;state='Finished';exit_code=0}
            })
            Write-LabEvent $ctx HN01 Job @{generation=$gen;jobs=$pair}
        }
        foreach ($node in 'HN01','CN01','CN02','CL01') {
            $role = if ($node -eq 'CL01') { 'Client' } else { $node.Substring(0,2) }
            $action = if ($role -eq 'Client') { 'ClientCheck' } else { 'Health' }
            $data = @{role=$role;version='6.3.8364.0';verified_files=@((Get-HpcFullInstallHashes $role).Keys)}
            Write-LabEvent $ctx $node $action $data
            if ($node -eq 'CL01' -and $gen -eq 'v1') { Write-LabEvent $ctx $node $action $data }
        }
        foreach ($mode in 'Automatic','Multi','Sweep') {
            $id++; $state.jobIds += $id
            $count = @{Automatic=1;Multi=8;Sweep=32}[$mode]
            $results = @(foreach ($i in 1..$count) {
                @{node=if ($i%2) { 'CN01' } else { 'CN02' };input=$i;square=$i*$i;exit=0}
            })
            Write-LabEvent $ctx HN01 Workloads @{
                mode=$mode;job_id=$id;identity='HPCLAB\hpcjob';scheduler='HN01';state='Finished';results=$results
            }
        }
        $pki.issued[$gen] = @{thumbprint=$state.certs[$gen];revoked=$false}
        foreach ($node in 'HN01','CN01','CN02') {
            Write-LabEvent $ctx $node TrustCa @{issuer=$pki.pin;crl_number=$crl}
        }
        Write-LabEvent $ctx CL01 ClientRoot @{issuer=$pki.pin;crl_number=$crl}
        Write-LabEvent $ctx CL01 ClientProbe @{generation=$gen;thumbprint=$state.certs[$gen];verdict='Issued';crl_number=$crl}
        Write-LabEvent $ctx CL01 ClientReject @{denied=$true;stage='Submit'}
        $round = @{leaf=$state.certs[$gen];crl=$crl;trusted=$true;denied=$true;complete=$true;jobs=@{}}
        $client.rounds[$gen] = $round
        foreach ($mode in 'Pin1','Pin2','Automatic','Multi','Sweep') {
            $id++
            $name = "run09-$gen-$mode-" + [guid]::NewGuid().ToString('N')
            $count = @{Pin1=1;Pin2=1;Automatic=1;Multi=8;Sweep=32}[$mode]
            $rows = @(foreach ($i in 1..$count) {
                $node = if ($mode -eq 'Pin2' -or !($i%2)) { 'CN02' } else { 'CN01' }
                "$i,$node,$($i*$i)"
            })
            $receipt = @{
                ready=$true;jobId=$id;jobName=$name;owner='HPCLAB\hpcsubmit09';runAs='HPCLAB\hpcsubmit09'
                state='Finished';mode=$mode;submittedUnix=1770000001;rows=$rows;raw='do-not-export'
            }
            $net = @{
                source='10.77.0.20';destination='10.77.0.10';port=5801;processId=812;recordId=$id+2000
                startUnix=1770000000;endUnix=1770000010;eventUnix=1770000001
            }
            $round.jobs[$mode] = @{jobId=$id;jobName=$name;client=$receipt;head=$receipt;network=$net}
            Write-LabEvent $ctx CL01 ClientJob @{jobId=$id;mode=$mode;tasks=$count;port=$net.port}
        }
        $sql = @{process_count=2;samples=@(foreach ($catalog in $catalogs) {
            $sessions = [int]($catalog -ne 'HPCHAWitness' -or $gen -eq 'v1')
            @{catalog=$catalog;sessions=$sessions;sid_matches=$sessions;name_matches=0}
        })}
        Write-LabEvent $ctx HN01 SqlSessions $sql
        $round.sqlVerified = if ($gen -eq 'v1') { 7 } else { 6 }
    }
    $reply = $sql | ConvertTo-Json -Depth 4 | ConvertFrom-Json
    Assert-Export ((Get-VerifiedSessionCount $reply) -eq 6) 'live session response shape'
    Save-LabJournal $ctx

    Export-ClientEvidence $dir $lab
    $out = Join-Path $dir export
    $files = @(Get-ChildItem -LiteralPath $out)
    $summary = Get-Content "$out/client-install.json" -Raw | ConvertFrom-Json
    $jobs = @(Import-Csv "$out/jobs.csv")
    Assert-Export ($files.Count -eq 7 -and $summary.head_sql_sessions_sid_verified -eq 6 -and
        $summary.head_sql_sessions_sid_verified_v1 -eq 7 -and $summary.head_sql_sessions_sid_verified_v2 -eq 6 -and
        !$summary.cleaned) 'summary and separate session checks'
    $versions = @(Import-Csv "$out/versions.csv")
    Assert-Export ($versions.Count -eq 32 -and @($versions | Where-Object generation -eq v1).Count -eq 16 -and
        @($versions | Where-Object node -eq CL01).Count -eq 14 -and
        @($versions | Where-Object file -ceq HpcSchedulerCore.dll).Count -eq 2 -and
        !@($versions | Where-Object { $_.version -cne '6.3.8364.0' -or $_.sha256_verified -cne 'True' }).Count) 'file evidence'
    $reboots = @(Import-Csv "$out/reboots.csv")
    Assert-Export (($reboots.node -join ',') -ceq 'CN01,CL01,CN01,CN02,HN01' -and
        ($reboots.operation -join ',') -ceq 'Setup,ClientSetup,Switch,Switch,Switch' -and
        ($reboots.generation -join ',') -ceq 'v1,v1,v2,v2,v2' -and ($reboots.code -join ',') -ceq '3010,3010,0,0,0' -and
        !@($reboots | Where-Object boot_changed -ne 'True').Count) 'setup and ordered certificate rotation restarts'
    Assert-Export ($jobs.Count -eq 176 -and @($jobs.job_id | Sort-Object -Unique).Count -eq 24 -and
        @($jobs | Where-Object origin -eq 'CL01').Count -eq 86) 'task and job counts'
    Assert-Export (@(Import-Csv "$out/submissions.csv").Count -eq 10 -and
        @(Import-Csv "$out/network.csv").Count -eq 10) 'client receipts'
    foreach ($file in $files) {
        $text = Get-Content -Raw -LiteralPath $file.FullName
        Assert-Export ($text -notmatch 'HPCLAB|10\.77\.|do-not-export|=SUM|run09-|[A-F0-9]{32}|[0-9]{18}') 'redaction'
    }

    $onlyRotation = @(Get-Content "$dir/evidence.jsonl" | ForEach-Object { $_ | ConvertFrom-Json -AsHashtable } |
        Where-Object { $_.action -ceq 'Setup' -or ($_.action -ceq 'ClientReboot' -and $_.phase -ceq 'rotating') })
    foreach ($event in $onlyRotation) { if ($event.action -eq 'Setup') { $event.result.code=0 } }
    Assert-BadCheckpoint { ($events | Where-Object action -ceq Setup)[0].action='Other' } '*Missing server setup*'
    Assert-Export (@(Get-ExportReboots @{install=@{code=0}} $onlyRotation).Count -eq 3) 'no setup restart after code zero'
    Assert-BadCheckpoint { $builds[0].action='Other' } '*Missing v1 build check for HN01*'
    Assert-BadCheckpoint { $builds[-1].action='Other' } '*Missing v2 build check for CL01*'
    Assert-BadCheckpoint { $builds[3].result.version='6.3.8363.0' } '*build evidence*'
    Assert-BadCheckpoint { $builds[1].result.role='HN' } '*build evidence*'
    Assert-BadCheckpoint { $builds[2].result.verified_files[0]=$builds[2].result.verified_files[1] } '*build evidence*'
    Assert-BadCheckpoint { $builds[-1].result.verified_files[2]='=SUM(1,1)' } '*build evidence*'
    Assert-BadCheckpoint { $reads[0].action='Other' } '*Missing v1 SQL*'
    Assert-BadCheckpoint { $reads[1].node='CN01' } '*Missing v2 SQL*'
    Assert-BadCheckpoint { $reads[0].result.samples[1].sid_matches=0 } '*unverified SQL*'
    Assert-BadCheckpoint { $reads[0].result.samples[0].catalog='HPCScheduler' } '*unverified SQL*'
    Assert-BadCheckpoint { $reads[1].result.process_count=0 } '*Incomplete SQL*'
    Assert-NoExport { $state.client.rounds.v1.Remove('sqlVerified') } '*final SQL checkpoint*'
    Assert-NoExport { $state.client.rounds.v2.sqlVerified=7 } '*final SQL checkpoint*'
    Assert-BadCheckpoint {
        foreach ($sample in $reads[1].result.samples) { $sample.sessions=0; $sample.sid_matches=0 }
    } '*No SQL sessions*'
    Assert-BadCheckpoint { $boots[0].action='Other' } '*number*reboots*'
    Assert-BadCheckpoint { $boots[1].action='Other' } '*number*reboots*'
    Assert-BadCheckpoint { $boots[2].action='Other' } '*number*reboots*'
    Assert-BadCheckpoint { $boots[2].node='CN02'; $boots[3].node='CN01' } '*sequence*'
    Assert-BadCheckpoint { $boots[2].node='CL01' } '*sequence*'
    Assert-BadCheckpoint { $boots[3].phase='v2' } '*sequence*'
    Assert-BadCheckpoint { $boots[3].result.generation='v1' } '*sequence*'
    Assert-BadCheckpoint { $boots[3].result.code=3010 } '*sequence*'
    Assert-BadCheckpoint { $boots[0].result.code=0 } '*sequence*'
    Assert-BadCheckpoint { $boots[1].result.operation='Setup' } '*sequence*'
    Assert-BadCheckpoint { $boots[1].result.before='638201000000000000' } '*boot change*'
    Assert-BadCheckpoint { $boots[2].result.before='638201000000000000' } '*boot change*'
    Assert-BadCheckpoint { $boots[3].result.after=$boots[3].result.before } '*boot change*'
    Assert-BadCheckpoint { $boots[3].result.after='638200000000000000' } '*boot change*'
    Assert-BadCheckpoint { $boots[4].result.before=638202000000000000 } '*boot change*'
    Assert-BadCheckpoint { $boots[4].result.before='=SUM(1,2)' } '*boot change*'
    Assert-NoExport { $state.client.install.code=0 } '*number*reboots*'
    Assert-NoExport { Write-LabEvent $ctx CL01 ClientReboot @{operation='ClientSetup'} } '*number*reboots*'

    Assert-NoExport { $state.lab = 'another-lab' }
    Assert-NoExport { $state.client.install.validation = 0 }
    Assert-NoExport { $state.client.untrusted = 'true' }
    Assert-NoExport { $state.client.capture = $true }
    Assert-NoExport { $state.client.rounds.v2.denied = $false }
    Assert-NoExport { $state.client.rounds.v2.crl = 5 }
    Assert-NoExport { $state.pki.issued.clientprobe.revoked = $false }
    Assert-NoExport { $state.pki.issued.v2.revoked = $true }
    Assert-NoExport { $state.jobIds[0] = 1001 }
    Assert-NoExport { $state.client.rounds.v2.jobs.Multi.head.owner = 'HPCLAB\hpcsetup' }
    Assert-NoExport { $state.client.rounds.v2.jobs.Multi.head.rows[0] = '1,CN02,1' }
    Assert-NoExport { $state.client.rounds.v2.jobs.Sweep.network.port = 1433 }
    Assert-NoExport { $state.client.rounds.v2.jobs.Pin1.network.recordId = $state.client.rounds.v1.jobs.Pin1.network.recordId }
    Assert-NoExport { $state.client.rounds.v2.jobs.Multi.network.eventUnix = 100 }
    Assert-NoExport {
        $job = $state.client.rounds.v1.jobs.Multi
        $job.head.rows[0] = $job.client.rows[0] = '1,CN01,12'
    }
    Assert-NoExport {
        $job = $state.client.rounds.v1.jobs.Pin1
        $job.head.jobId = $job.client.jobId = $job.jobId = '=SUM(0,1)'
    }
    Assert-NoExport {
        $sql.samples[0].sid_matches = 0
        Write-LabEvent $ctx HN01 SqlSessions $sql
    }
    Assert-NoExport { Write-LabEvent $ctx HN01 Job @{jobs=@()} }
    $client.cleaned = $true
    Save-LabJournal $ctx
    Export-ClientEvidence $dir $lab
    Assert-Export ((Get-Content "$out/client-install.json" -Raw | ConvertFrom-Json).cleaned) 'post-cleanup export'
    Set-Content "$out/unexpected" 'keep'
    Assert-NoExport { }
    Assert-Export ((Get-Content "$out/unexpected") -eq 'keep') 'unrelated output preserved'
    Write-Host 'PASS offline Run 09 export, redaction, 24 jobs, 176 tasks, two SQL checkpoints and ordered boot changes'
} finally { Remove-Item -LiteralPath $dir -Recurse -Force }
