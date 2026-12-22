# Offline Run 09 readback, called with the lab lock held. The local journal is
# evidence, not an authenticated log. Only fixed labels and checked numbers may
# cross the export boundary. In particular never serialize a whole guest result.
function Test-ExportInteger($Value,[long]$Min=1) {
    ($Value -is [int] -or $Value -is [long]) -and $Value -ge $Min
}

function Test-ExportTrue($Value) { $Value -is [bool] -and $Value }

function Get-ExportTaskRows($Origin,$Generation,$Id,$Mode,$Rows) {
    $count = @{Pin1=1;Pin2=1;Automatic=1;Multi=8;Sweep=32}[$Mode]
    if (!$count -or $Rows -isnot [array] -or $Rows.Count -ne $count) { throw 'Unexpected task count.' }
    $pin = @{Pin1='CN01';Pin2='CN02'}[$Mode]
    $seen = @{}
    $hosts = @{}
    foreach ($row in $Rows) {
        if ($row -isnot [string] -or $row -cnotmatch '\A([1-9][0-9]?),(CN0[12]),([1-9][0-9]{0,3})\z') {
            throw 'Invalid task row.'
        }
        $i = [int]$Matches[1]
        $node = $Matches[2]
        $square = [int]$Matches[3]
        if ($i -gt $count -or $seen[$i] -or $square -ne $i*$i -or ($pin -and $node -cne $pin)) {
            throw 'Duplicate input, wrong result or placement.'
        }
        $seen[$i] = $true
        $hosts[$node] = $true
        # The original HN01 hostname probes performed no arithmetic.
        $calculated = $Origin -eq 'CL01' -or !$pin
        [pscustomobject][ordered]@{
            origin=$Origin;generation=$Generation;job_id=$Id;scenario=$Mode;requested_node=$pin
            allocated_node=$node;hostname=$node;state='Finished';exit_code=0
            input=if ($calculated) { $i };square=if ($calculated) { $square }
        }
    }
    if ($count -gt 1 -and $hosts.Count -ne 2) { throw 'Work failed to span both computes.' }
}

# Exactly two pinned pairs (installation/rotation and Test) and one set of
# scheduled workloads per generation, matching the original 07B checkpoints.
function Get-ExportControls($State,$Events,$JobIds) {
    $controls = @($Events | Where-Object { $_.action -in 'Job','Workloads' })
    if ($controls.Count -ne 10 -or $State.jobIds -isnot [array] -or $State.jobIds.Count -ne 14) {
        throw 'Expected 14 head control jobs.'
    }
    $checkpoints = @{}
    foreach ($event in $controls) {
        if ($event.node -cne 'HN01') { throw 'Wrong control node.' }
        $data = $event.result
        if ($event.action -ceq 'Job') {
            $gen = $data.generation
            $expected = @{installing='v1';v1='v1';rotating='v2';v2='v2'}[$event.phase]
            if (!$expected -or $gen -cne $expected -or $data.jobs -isnot [array] -or $data.jobs.Count -ne 2) {
                throw 'Invalid pinned checkpoint.'
            }
            $checkpoints.Add("$($event.phase)-Pins",$true)
            $pins = @{}
            foreach ($job in $data.jobs) {
                $id = $job.job_id
                $node = $job.target
                if (!(Test-ExportInteger $id) -or $id -notin $State.jobIds -or $node -cnotin 'CN01','CN02' -or
                    $job.hostname -cne $node -or $job.allocated_nodes -cne $node -or $job.state -cne 'Finished' -or
                    $job.identity -ne 'HPCLAB\hpcjob' -or !(Test-ExportInteger $job.exit_code 0) -or $job.exit_code -ne 0) {
                    throw 'Invalid pinned control.'
                }
                $pins.Add($node,$true)
                $JobIds.Add($id,$true)
                $mode = if ($node -ceq 'CN01') { 'Pin1' } else { 'Pin2' }
                Get-ExportTaskRows HN01 $expected $id $mode @("1,$node,1")
            }
        } else {
            $id = $data.job_id
            $mode = $data.mode
            if ($event.phase -cnotin 'v1','v2' -or $mode -cnotin 'Automatic','Multi','Sweep' -or
                !(Test-ExportInteger $id) -or $id -notin $State.jobIds -or $data.scheduler -cne 'HN01' -or
                $data.identity -ne 'HPCLAB\hpcjob' -or $data.state -cne 'Finished' -or $data.results -isnot [array]) {
                throw 'Invalid control workload.'
            }
            $checkpoints.Add("$($event.phase)-$mode",$true)
            $JobIds.Add($id,$true)
            $rows = @(foreach ($task in $data.results) {
                if (!(Test-ExportInteger $task.input) -or !(Test-ExportInteger $task.square) -or
                    !(Test-ExportInteger $task.exit 0) -or $task.exit -ne 0 -or $task.node -cnotin 'CN01','CN02') {
                    throw 'Invalid control task.'
                }
                $task.input,$task.node,$task.square -join ','
            })
            Get-ExportTaskRows HN01 $event.phase $id $mode $rows
        }
    }
    if ($JobIds.Count -ne 14) { throw 'Incorrect control job count.' }
}

function Assert-ExportTrust($State,$Events) {
    $pki = $State.pki
    if ($State.certificate_mode -cne 'Adcs' -or $pki.probeState -cne 'complete' -or
        $pki.clientProbeState -cne 'complete' -or !(Test-ExportTrue $pki.issued.probe.revoked) -or
        !(Test-ExportTrue $pki.issued.clientprobe.revoked) -or !(Test-ExportTrue $State.client.untrusted) -or
        !(Test-ExportInteger $pki.clientBeforeRevocation 0) -or !(Test-ExportInteger $pki.crlNumber) -or
        $State.certs.v1 -eq $State.certs.v2) { throw 'Missing CA, rotation or negative trust test.' }
    $probe = $pki.issued.clientprobe.thumbprint
    foreach ($pin in $pki.pin,$probe,$State.certs.v1,$State.certs.v2) {
        if ($pin -isnot [string] -or $pin -notmatch '\A[0-9A-F]{40}\z') { throw 'Invalid public certificate binding.' }
    }
    if (@($pki.pin,$probe,$State.certs.v1,$State.certs.v2 | Sort-Object -Unique).Count -ne 4) {
        throw 'Reused client probe, root or HPC certificate.'
    }
    $denied = $false
    $issued = $false
    $revoked = $false
    $checks = @{}
    foreach ($event in $Events) {
        if ($event.node -ceq 'CL01' -and $event.action -ceq 'ClientTrustDenied') {
            if ($issued -or $event.result.trust -cne 'Denied') { throw 'Unexpected untrusted-root test.' }
            $denied = $true
        }
        if ($event.node -cne 'CL01' -or $event.action -cnotin 'ClientProbe','ClientRevoked') { continue }
        $receipt = $event.result
        $gen = $receipt.generation
        $crl = $receipt.crl_number
        if (!(Test-ExportInteger $crl 0) -or $crl -gt $pki.crlNumber -or $gen -cnotin 'clientprobe','v1','v2' -or
            $receipt.thumbprint -cne $pki.issued[$gen].thumbprint) { throw 'Invalid client PKI receipt.' }
        if ($event.action -ceq 'ClientRevoked') {
            if (!$issued -or $gen -cne 'clientprobe' -or $receipt.verdict -cne 'Revoked' -or
                $crl -le $pki.clientBeforeRevocation) { throw 'Missing revocation transition.' }
            $revoked = $true
        } elseif ($receipt.verdict -cne 'Issued') { throw 'Expected a positive client chain verdict.' }
        elseif ($gen -ceq 'clientprobe') {
            if (!$denied -or $revoked -or $crl -gt $pki.clientBeforeRevocation) { throw 'Unexpected client probe order.' }
            $issued = $true
        } elseif ($revoked) { $checks["$gen-$crl"] = $true }
    }
    $prior = $pki.clientBeforeRevocation + 1
    foreach ($gen in 'v1','v2') {
        $round = $State.client.rounds[$gen]
        if (!(Test-ExportTrue $round.trusted) -or !(Test-ExportTrue $round.denied) -or
            $round.leaf -cne $State.certs[$gen] -or $round.leaf -cne $pki.issued[$gen].thumbprint -or
            $pki.issued[$gen].revoked -isnot [bool] -or ($gen -eq 'v2' -and $pki.issued[$gen].revoked) -or
            !(Test-ExportInteger $round.crl $prior) -or !$checks["$gen-$($round.crl)"]) {
            throw 'Missing positive trust, fresh CRL or authorization denial.'
        }
        foreach ($node in 'HN01','CN01','CN02','CL01') {
            $action = if ($node -eq 'CL01') { 'ClientRoot' } else { 'TrustCa' }
            if (!($Events | Where-Object { $_.action -ceq $action -and $_.node -ceq $node -and
                    $_.result.issuer -ceq $pki.pin -and $_.result.crl_number -eq $round.crl })) {
                throw 'Missing matching CA and CRL acknowledgement.'
            }
        }
        $prior = $round.crl
    }
}

# Keep a separate allowlist for the public report. Never forward a guest path.
# These names match Get-HpcFullInstallHashes in src/guest/Main.ps1.
function Get-Run09BuildFiles($Node,$Result) {
    $expected = switch -CaseSensitive ($Node) {
        'HN01' {
            $role = 'HN'
            'HpcSchedulerCore.dll','HpcSessionCore.dll','HpcScheduler.exe'
        }
        { $_ -cin 'CN01','CN02' } {
            $role = 'CN'
            'HpcServerVersion.dll','HpcManagementCore.dll','HpcNodeManager.exe'
        }
        'CL01' {
            $role = 'Client'
            'HpcClientVersion.dll','HpcCommon.dll','Microsoft.Hpc.Scheduler.Session.dll',
            'job.exe','ccppsh.dll','Microsoft.Hpc.Scheduler.dll','HpcJobManager.exe'
        }
        default { throw 'Unexpected Run 09 build target.' }
    }
    $files = $Result.verified_files
    if ($Result.role -isnot [string] -or $Result.role -cne $role -or
        $Result.version -isnot [string] -or $Result.version -cne '6.3.8364.0' -or
        $files -isnot [array] -or $files.Count -ne $expected.Count -or
        @($files | Where-Object { $_ -isnot [string] -or $_ -cnotin $expected }).Count -or
        @($expected | Where-Object { $_ -cnotin $files }).Count) {
        throw "Missing or inconsistent full 8364 build evidence for $Node."
    }
    $expected
}

function Get-ExportBuildRows($Events) {
    foreach ($generation in 'v1','v2') {
        foreach ($node in 'HN01','CN01','CN02','CL01') {
            $action = if ($node -eq 'CL01') { 'ClientCheck' } else { 'Health' }
            $checks = @($Events | Where-Object {
                $_.node -ceq $node -and $_.action -ceq $action -and $_.phase -ceq $generation
            })
            if (!$checks.Count) { throw "Missing $generation build check for $node." }
            # CL01 is checked during ClientInstall and again before each round.
            # Accept repeated checks only if every one passed the same contract.
            foreach ($check in $checks) {
                $files = @(Get-Run09BuildFiles $node $check.result)
            }
            foreach ($name in $files) {
                [pscustomobject][ordered]@{
                    generation=$generation;node=$node;role=$check.result.role;file=$name
                    version=$check.result.version;sha256_verified=$true
                }
            }
        }
    }
}

# SQL returns aggregate counts from the seven fixed catalogs. Empty catalogs
# are permitted. A display-name match alone cannot replace a matching SID.
function Get-VerifiedSessionCount($Data) {
    if (!(Test-ExportInteger $Data.process_count) -or $Data.samples -isnot [array] -or $Data.samples.Count -ne 7) {
        throw 'Incomplete SQL readback.'
    }
    $total = 0
    foreach ($catalog in 'HPCManagement','HPCScheduler','HPCReporting','HPCDiagnostics','HPCMonitoring','HPCHAStorage','HPCHAWitness') {
        $sample = @($Data.samples | Where-Object { $_.catalog -is [string] -and $_.catalog -ceq $catalog })
        if ($sample.Count -ne 1 -or !(Test-ExportInteger $sample[0].sessions 0) -or $sample[0].sessions -gt [int]::MaxValue -or
            !(Test-ExportInteger $sample[0].sid_matches 0) -or $sample[0].sessions -ne $sample[0].sid_matches) {
            throw 'Incomplete catalog or unverified SQL session.'
        }
        $total += $sample[0].sessions
    }
    if (!$total) { throw 'No SQL sessions observed.' }
    $total
}

function Get-ExportSql($Events,[ValidateSet('v1','v2')]$Generation) {
    $readbacks = @($Events | Where-Object {
        $_.action -ceq 'SqlSessions' -and $_.phase -ceq $Generation -and $_.node -ceq 'HN01'
    })
    if (!$readbacks.Count) { throw "Missing $Generation SQL session readback." }
    Get-VerifiedSessionCount $readbacks[-1].result
}

# Setup reboots only follow 3010. The v2 rotation always restarts the computes
# before the scheduler. Never export raw boot times, lab IDs or certificate pins.
function Get-ExportReboots($Client,$Events) {
    $expected = @()
    $servers = 'CN01','CN02','HN01'
    $setupNodes = @{}
    foreach ($event in $Events) {
        if ($event.action -cne 'Setup') { continue }
        $result = $event.result
        if ($event.phase -cne 'installing' -or $event.node -isnot [string] -or $event.node -cnotin $servers -or
            !(Test-ExportInteger $result.code 0) -or $result.code -notin 0,3010) { throw 'Invalid server setup receipt.' }
        $setupNodes.Add($event.node,$true)
        if ($result.code -eq 3010) {
            $expected += @{phase='installing';node=$event.node;operation='Setup';generation='v1';code=3010;boot=$result.boot}
        }
    }
    if ($setupNodes.Count -ne $servers.Count) { throw 'Missing server setup receipt.' }
    if ($Client.install.code -eq 3010) {
        $expected += @{phase='v1';node='CL01';operation='ClientSetup';generation='v1';code=3010;boot=$Client.installBoot}
    }
    foreach ($node in $servers) {
        $expected += @{phase='rotating';node=$node;operation='Switch';generation='v2';code=0}
    }
    $reboots = @($Events | Where-Object { $_.action -ceq 'ClientReboot' })
    if ($reboots.Count -ne $expected.Count) { throw 'Unexpected number of client or cluster reboots.' }
    $lastBoot = @{}
    for ($i=0; $i -lt $expected.Count; $i++) {
        $planned = $expected[$i]
        $event = $reboots[$i]
        $data = $event.result
        $node = $planned.node
        if ($event.phase -isnot [string] -or $event.phase -cne $planned.phase -or
            $event.node -isnot [string] -or $event.node -cne $node -or
            $data.operation -isnot [string] -or $data.operation -cne $planned.operation -or
            $data.generation -isnot [string] -or $data.generation -cne $planned.generation -or
            !(Test-ExportInteger $data.code 0) -or $data.code -ne $planned.code) { throw 'Unexpected reboot or sequence.' }
        if ($data.before -isnot [string] -or $data.before -cnotmatch '\A[1-9][0-9]{17}\z' -or
            $data.after -isnot [string] -or $data.after -cnotmatch '\A[1-9][0-9]{17}\z' -or
            [long]$data.after -le [long]$data.before -or [long]$data.before -lt $lastBoot[$node] -or
            ($planned.code -eq 3010 -and $data.before -cne $planned.boot)) { throw 'Missing or inconsistent boot change.' }
        $lastBoot[$node] = [long]$data.after
        [pscustomobject][ordered]@{
            generation=$planned.generation;node=$node;operation=$planned.operation;code=$planned.code;boot_changed=$true
        }
    }
}

function Assert-ExportClientJob($Job,$Generation,$Mode,$NetworkIds) {
    $id = $Job.jobId
    $net = $Job.network
    if (!(Test-ExportInteger $id) -or $Job.jobName -isnot [string] -or
        $Job.jobName -cnotmatch "\Arun09-$Generation-$Mode-[0-9a-f]{32}\z") { throw 'Invalid client job key.' }
    foreach ($receipt in $Job.client,$Job.head) {
        if (!(Test-ExportTrue $receipt.ready) -or !(Test-ExportInteger $receipt.jobId) -or $receipt.jobId -ne $id -or
            $receipt.jobName -cne $Job.jobName -or $receipt.mode -cne $Mode -or $receipt.state -cne 'Finished' -or
            $receipt.owner -cne 'HPCLAB\hpcsubmit09' -or $receipt.runAs -cne 'HPCLAB\hpcsubmit09' -or
            !(Test-ExportInteger $receipt.submittedUnix) -or $receipt.rows -isnot [array]) {
            throw 'Invalid scheduler evidence.'
        }
    }
    if ($Job.client.submittedUnix -ne $Job.head.submittedUnix -or $Job.head.rows.Count -ne $Job.client.rows.Count) {
        throw 'Divergent job readback.'
    }
    for ($i=0; $i -lt $Job.client.rows.Count; $i++) {
        if ($Job.head.rows[$i] -isnot [string] -or $Job.head.rows[$i] -cne $Job.client.rows[$i]) {
            throw 'Divergent task readback.'
        }
    }
    foreach ($field in 'processId','recordId','port','eventUnix','startUnix','endUnix') {
        if (!(Test-ExportInteger $net[$field])) { throw 'Missing process or network evidence.' }
    }
    if ($net.source -cne '10.77.0.20' -or $net.destination -cne '10.77.0.10' -or
        $net.port -notin 443,5800,5801,5802,5969,5999 -or $net.processId -gt [int]::MaxValue -or
        $net.eventUnix -lt $net.startUnix -or $net.eventUnix -gt $net.endUnix -or
        $net.endUnix - $net.startUnix -gt 3600 -or $Job.client.submittedUnix -lt $net.startUnix-120 -or
        $Job.client.submittedUnix -gt $net.endUnix+120) { throw 'Uncorrelated submission and WFP evidence.' }
    $NetworkIds.Add($net.recordId,$true)
}

function Export-ClientEvidence {
    param([Parameter(Mandatory)][string]$Directory,[Parameter(Mandatory)][string]$LabId)
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    $source = Join-Path $Directory state.json
    $journal = Join-Path $Directory evidence.jsonl
    foreach ($file in $Directory,$source,$journal) {
        if ((Get-Item -LiteralPath $file -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw 'Refusing links to external evidence.'
        }
    }
    try {
        $state = Get-Content -LiteralPath $source -Raw | ConvertFrom-Json -AsHashtable
        $events = @(Get-Content -LiteralPath $journal | ForEach-Object { ConvertFrom-Json -InputObject $_ -AsHashtable })
    } catch { throw 'Cannot parse local evidence.' }
    $client = $state.client
    $setup = $client.install
    if ($state.lab -cne $LabId -or $state.phase -cnotin 'v2','done' -or
        !(Test-ExportTrue $client.installed) -or !(Test-ExportTrue $client.sealed) -or
        $client['capture'] -or $client.rounds.Count -ne 2 -or !(Test-ExportInteger $setup.code 0) -or
        $setup.code -notin 0,3010 -or $setup.version -cne '6.3.8364.0' -or $setup.role -cne 'Client' -or
        !(Test-ExportInteger $setup.validation) -or $setup.validation -ne 2 -or !(Test-ExportTrue $setup.firewall) -or
        $setup.sql_tcp -cnotin 'timeout','refused-or-timeout') { throw 'Incomplete Run 09 installation.' }

    Assert-ExportTrust $state $events
    $sessionsV1 = Get-ExportSql $events v1
    $sessionsV2 = Get-ExportSql $events v2
    # A failed or interrupted repeat invalidates the previously logged readback.
    if (!(Test-ExportInteger $client.rounds.v1['sqlVerified']) -or $client.rounds.v1.sqlVerified -ne $sessionsV1 -or
        !(Test-ExportInteger $client.rounds.v2['sqlVerified']) -or $client.rounds.v2.sqlVerified -ne $sessionsV2) {
        throw 'Missing or inconsistent final SQL checkpoint.'
    }
    $reboots = @(Get-ExportReboots $client $events)
    $versions = @(Get-ExportBuildRows $events)
    $ids = @{}
    $controls = @(Get-ExportControls $state $events $ids)
    $networkIds = @{}
    $network = @()
    $submissions = @()
    $rows = @()
    $jobEvents = @($events | Where-Object { $_.node -ceq 'CL01' -and $_.action -ceq 'ClientJob' })
    if ($jobEvents.Count -ne 10) { throw 'Missing or duplicate client job event.' }
    foreach ($gen in 'v1','v2') {
        $round = $client.rounds[$gen]
        $negative = @($events | Where-Object { $_.node -ceq 'CL01' -and $_.action -ceq 'ClientReject' -and $_.phase -ceq $gen })
        if (!(Test-ExportTrue $round.complete) -or $round.jobs.Count -ne 5 -or $negative.Count -ne 1 -or
            !(Test-ExportTrue $negative[0].result.denied) -or $negative[0].result.stage -cnotin 'Create','Task','Submit') {
            throw 'Incomplete client round or negative control.'
        }
        foreach ($mode in 'Pin1','Pin2','Automatic','Multi','Sweep') {
            $job = $round.jobs[$mode]
            Assert-ExportClientJob $job $gen $mode $networkIds
            $id = $job.jobId
            $ids.Add($id,$true)
            $net = $job.network
            $tasks = @(Get-ExportTaskRows CL01 $gen $id $mode $job.client.rows)
            $match = @($jobEvents | Where-Object { $_.phase -ceq $gen -and $_.result.mode -ceq $mode -and
                    $_.result.jobId -eq $id -and $_.result.port -eq $net.port -and $_.result.tasks -eq $tasks.Count })
            if ($match.Count -ne 1) { throw 'Unmatched client job checkpoint.' }
            $rows += $tasks
            $submissions += [pscustomobject][ordered]@{
                generation=$gen;job_id=$id;scenario=$mode;submitted_unix=$job.client.submittedUnix
                origin='CL01';scheduler='HN01';owner='submitter';run_as='submitter'
                independent_readback=$true;tasks=$tasks.Count;state='Finished'
            }
            $network += [pscustomobject][ordered]@{
                generation=$gen;job_id=$id;source='CL01';destination='HN01';tcp_port=$net.port
                event_id=5156;event_unix=$net.eventUnix;start_unix=$net.startUnix;end_unix=$net.endUnix
            }
        }
    }
    if ($controls.Count -ne 90 -or $rows.Count -ne 86 -or $ids.Count -ne 24) { throw 'Invalid Run 09 totals.' }

    $install = [ordered]@{
        role='Client';version='6.3.8364.0';code=$setup.code;validation=2;firewall=$true;sql_tcp=$setup.sql_tcp
        head_sql_sessions_sid_verified=$sessionsV2
        head_sql_sessions_sid_verified_v1=$sessionsV1
        head_sql_sessions_sid_verified_v2=$sessionsV2
        control_jobs=14;control_tasks=90;client_jobs=10;client_tasks=86
        cleaned=(Test-ExportTrue $client['cleaned'])
    }
    $trust = [ordered]@{
        initial_untrusted_root_denied=$true;issuer='CA01';probe_before='Issued';probe_after='Revoked'
        crl_before_revocation=$state.pki.clientBeforeRevocation
        rounds=@(foreach ($gen in 'v1','v2') {
            [ordered]@{leaf=$gen;crl=$client.rounds[$gen].crl;trusted=$true;unauthorized_submission_denied=$true}
        })
    }

    # Validate everything before writing. Stage clean files under the lock.
    # Never follow an output link or mix arbitrary existing files into a bundle.
    $out = Join-Path $Directory export
    $stage = Join-Path $Directory ('.export-' + [guid]::NewGuid().ToString('N'))
    $null = [IO.Directory]::CreateDirectory($stage)
    try {
        $install | ConvertTo-Json | Set-Content -LiteralPath "$stage/client-install.json" -Encoding utf8
        $trust | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath "$stage/trust.json" -Encoding utf8
        $submissions | Export-Csv -LiteralPath "$stage/submissions.csv" -NoTypeInformation -Encoding utf8
        $network | Export-Csv -LiteralPath "$stage/network.csv" -NoTypeInformation -Encoding utf8
        $versions | Export-Csv -LiteralPath "$stage/versions.csv" -NoTypeInformation -Encoding utf8
        $reboots | Export-Csv -LiteralPath "$stage/reboots.csv" -NoTypeInformation -Encoding utf8
        ($controls + $rows) | Export-Csv -LiteralPath "$stage/jobs.csv" -NoTypeInformation -Encoding utf8
        if (!(Test-Path -LiteralPath $out)) {
            [IO.Directory]::Move($stage,$out)
        } else {
            if ((Get-Item -LiteralPath $out -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw 'Refusing a linked output directory.'
            }
            $files = @(Get-ChildItem -LiteralPath $stage)
            foreach ($old in Get-ChildItem -LiteralPath $out -Force) {
                if ($old.Name -cnotin $files.Name -or $old.PSIsContainer -or
                    ($old.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    throw 'Unexpected content in export directory.'
                }
            }
            foreach ($file in $files) { [IO.File]::Move($file.FullName,(Join-Path $out $file.Name),$true) }
        }
    } finally {
        if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
    }
    Write-Host "Validated 14 control jobs (90 tasks), 10 client jobs (86 tasks). Sanitized files in $out."
}
