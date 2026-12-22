# Optional sixth VM. Keep the 07B controller and the 3-member scheduler intact.
. "$PSScriptRoot/ClientRemote.ps1"
. "$PSScriptRoot/ClientPki.ps1"
. "$PSScriptRoot/ClientExport.ps1"

# A restart can succeed even if its ARM reply or the next guest check is lost.
# On re-entry read the boot time. Never issue another restart for the same intent.
function Complete-ClientRestart {
    param($Context,[string]$Node,[ValidateSet('Domain','Setup','Switch','ClientSetup')]$Operation)
    $state = $Context.Journal
    $client = $state.client
    $before = $state.restart[$Node]
    if ($before -isnot [string] -or $before -cnotmatch '^[1-9][0-9]{17}\z') {
        throw "Missing or malformed restart marker for $Node."
    }
    $generation = switch ($Operation) { 'Switch' { 'v2' } 'Domain' { 'ad' } default { 'v1' } }
    $intent = $client['pendingRestart']
    if ($intent) {
        if ($intent.node -cne $Node -or $intent.operation -cne $Operation -or $intent.before -cne $before) {
            throw 'Unexpected restart in progress. Reconcile the previous operation.'
        }
    } else {
        if ($Context['Run09']) {
            # Allow for the ARM restart timeout plus the subsequent guest read.
            Assert-LabVmIdentity $Context.Lab $Node $Context['ClientExpiresUnix'] 1080
        }
        $client.pendingRestart = @{node=$Node;operation=$Operation;before=$before}
        Save-LabJournal $Context
        Restart-LabVM $Context $Node
    }
    $config = Get-PhaseConfig $Context $Node Boot $generation
    $observed = Invoke-GuestCommand $Context $Node $config
    if ($observed.boot -isnot [string] -or $observed.boot -cnotmatch '^[1-9][0-9]{17}\z' -or
        [long]$observed.boot -le [long]$before) {
        throw "No later boot observed on $Node. Verify the original restart before resuming."
    }
    $receipt = @{operation=$Operation;generation=$generation;before=$before;after=$observed.boot}
    if ($Operation -ne 'Domain') {
        $receipt.code = if ($Operation -eq 'Switch') { 0 } else { 3010 }
        Write-LabEvent $Context $Node ClientReboot $receipt
    } else { Write-LabEvent $Context $Node Boot @{boot=$observed.boot} }
    if ($Operation -eq 'Switch') { $state.done += "$Node/reboot/$generation" }
    $state.restart.Remove($Node)
    $client.Remove('pendingRestart')
    Save-LabJournal $Context
}

function Confirm-ClientDirectory($Context) {
    $client = $Context.Journal.client
    $dc = Invoke-ClientCommand $Context DC01 ClientDirectoryCheck
    $member = Invoke-ClientCommand $Context CL01 ClientMember
    if ($dc.sealed -ne $true -or $dc.submitSid -ceq $dc.denySid) { throw 'Unsealed or ambiguous client accounts.' }
    foreach ($key in 'submitSid','denySid') {
        if ($dc.$key -cnotmatch '^S-1-5-21-(\d+-){3}\d+\z' -or
            $dc.$key -cne $member.$key -or $dc.$key -cne $client[$key]) { throw 'Changed client AD identity.' }
    }
}

function Initialize-ClientDomain($Context) {
    $state = $Context.Journal
    $client = $state.client
    if (!$client['joined']) {
        if ($client['directoryStarted']) { throw 'Review the interrupted client join and run ClientCleanup before rebuilding.' }
        $client.directoryStarted = $true
        Save-LabJournal $Context
        try {
            $users = Invoke-ClientCommand $Context DC01 ClientDirectory
            $client.submitSid = $users.submitSid
            $client.denySid = $users.denySid
            Save-LabJournal $Context
            $join = Invoke-ClientCommand $Context CL01 ClientJoin
            if ($join.reboot -isnot [bool] -or !$join.boot) { throw 'Invalid client join response.' }
            if ($join.reboot) { $state.restart.CL01 = $join.boot }
            $client.joined = $true
            Save-LabJournal $Context
        } finally {
            # No parallel commands when a VM operation is unresolved.
            if (!(Invoke-ClientCommand $Context DC01 ClientSeal).sealed) { throw 'Client delegation still open.' }
            $client.sealed = $true
            Save-LabJournal $Context
        }
    }
    if (!$client['sealed']) {
        if (!(Invoke-ClientCommand $Context DC01 ClientSeal).sealed) { throw 'Client delegation still open.' }
        $client.sealed = $true
        Save-LabJournal $Context
    }
    Complete-DomainRestart $Context CL01
    Confirm-ClientDirectory $Context
    $client.domain = $true
    Save-LabJournal $Context
    Write-LabEvent $Context CL01 ClientMember @{sealed=$true;domain=$true}
}

function Confirm-ClientInstallation($Context) {
    $client = $Context.Journal.client
    $health = Invoke-ClientCommand $Context CL01 ClientCheck
    $null = Get-Run09BuildFiles CL01 $health
    if ($health.validation -ne 2 -or $health.setup_code -ne $client.setupCode -or
        $health.boot -cne $client.installBoot -or $health.firewall -isnot [bool] -or !$health.firewall -or
        $health.sql_tcp -cnotin 'timeout','refused-or-timeout' -or !@($health.ports).Count -or
        @($health.ports | Where-Object { $_ -notin 443,5800,5801,5802,5969,5999 }).Count) {
        throw 'Unexpected client binaries, setup receipt, trust or network configuration.'
    }
    Write-LabEvent $Context CL01 ClientCheck $health
    if (!$client['install']) {
        $client.install = @{
            code=$client.setupCode;version=$health.version;role=$health.role;validation=$health.validation
            firewall=$true;sql_tcp=$health.sql_tcp
        }
        Save-LabJournal $Context
    }
}

function Install-LabClient($Context) {
    $state = $Context.Journal
    $client = $state.client
    # A rejected health report must only retry ClientCheck after a completed setup.
    if (!$client['installBoot']) {
        if ($state.restart['CL01']) { Complete-ClientRestart $Context CL01 ClientSetup }
        $setup = Invoke-ClientCommand $Context CL01 ClientSetup
        if ($setup.reboot -isnot [bool] -or !$setup.boot) { throw 'Invalid restart receipt.' }
        if ($setup.reboot) {
            if ($setup.code -ne 3010 -or $setup.ready) { throw 'Unexpected client restart.' }
            $state.restart.CL01 = $setup.boot
            Save-LabJournal $Context
            Complete-ClientRestart $Context CL01 ClientSetup
            $setup = Invoke-ClientCommand $Context CL01 ClientSetup
        }
        if (!$setup.ready -or $setup.reboot -or $setup.code -notin 0,3010 -or !$setup.boot) { throw 'Client setup incomplete.' }
        $client.installBoot = $setup.boot
        $client.setupCode = $setup.code
        Save-LabJournal $Context
    }
    Confirm-ClientInstallation $Context
    $client.roleStarted = $true
    Save-LabJournal $Context
    $null = Invoke-ClientCommand $Context HN01 ClientRole
    if (!$client['untrusted']) {
        $negative = Invoke-ClientCommand $Context CL01 ClientTrustDenied
        if ($negative.trust -cne 'Denied') {
            throw 'Missing untrusted-root failure.'
        }
        $client.untrusted = $true
        Save-LabJournal $Context
        $proof = if ($negative.PSObject.Properties['proof'] -and $negative.proof -ceq 'PeerChain') { 'PeerChain' } else { 'Exception' }
        Write-LabEvent $Context CL01 ClientTrustDenied @{trust='Denied';proof=$proof}
    }
    Invoke-ClientPki $Context
    if ((Invoke-ClientCommand $Context CL01 ClientTrustOk).trust -cne 'Accepted') { throw 'Client trust failed.' }
    $client.installed = $true
    Save-LabJournal $Context
    Write-LabEvent $Context CL01 ClientInstall $client.install
}

function Assert-ClientReceipt($Receipt,$Job,$Mode) {
    $count = @{Pin1=1;Pin2=1;Automatic=1;Multi=8;Sweep=32}[$Mode]
    if ($Receipt.ready -isnot [bool] -or !$Receipt.ready -or $Receipt.jobName -cne $Job.jobName -or
        $Receipt.mode -cne $Mode -or $Receipt.jobId -le 0 -or ($Job.jobId -and $Receipt.jobId -ne $Job.jobId) -or
        $Receipt.state -cne 'Finished' -or $Receipt.owner -cne 'HPCLAB\hpcsubmit09' -or
        $Receipt.runAs -cne $Receipt.owner -or @($Receipt.rows).Count -ne $count) { throw 'Invalid client job receipt.' }
    $nodes = @{}
    foreach ($i in 1..$count) {
        if ($Receipt.rows[$i-1] -cnotmatch "^$i,(CN0[12]),$($i*$i)\z") { throw 'Invalid client task output.' }
        $nodes[$Matches[1]] = $true
    }
    if (($count -gt 1 -and $nodes.Count -ne 2) -or ($Mode -eq 'Pin1' -and !$nodes.CN01) -or
        ($Mode -eq 'Pin2' -and !$nodes.CN02)) { throw 'Wrong task placement.' }
}

function Read-ClientConnection($Context,$Origin,$Receipt) {
    if ($Origin.jobName -cne $Receipt.jobName -or $Origin.processId -le 0 -or $Origin.startUnix -le 0 -or
        $Origin.endUnix -lt $Origin.startUnix -or ($Origin.endUnix - $Origin.startUnix) -gt 3600 -or
        $Receipt.submittedUnix -lt ($Origin.startUnix-120) -or $Receipt.submittedUnix -gt ($Origin.endUnix+120)) {
        throw 'Submission process or time does not match scheduler.'
    }
    $fields = @{processId=$Origin.processId;startUnix=$Origin.startUnix;endUnix=$Origin.endUnix}
    $net = Invoke-ClientCommand $Context CL01 ClientNetwork $fields
    if ($net.source -cne '10.77.0.20' -or $net.destination -cne '10.77.0.10' -or
        $net.port -notin 443,5800,5801,5802,5969,5999 -or $net.processId -ne $Origin.processId -or
        $net.startUnix -ne $Origin.startUnix -or $net.endUnix -ne $Origin.endUnix -or $net.recordId -le 0 -or
        $net.eventUnix -lt $Origin.startUnix -or $net.eventUnix -gt $Origin.endUnix) {
        throw 'Missing matching CL01 to HN01 connection.'
    }
    foreach ($key in 'source','destination','port','eventUnix','recordId') { $fields[$key] = $net.$key }
    return $fields
}

function Invoke-ClientScenario($Context,$Round,[string]$Mode) {
    $state = $Context.Journal
    $job = $Round.jobs[$Mode]
    if (!$job) {
        # Durable intent precedes the only submission. Re-entry always reads by name.
        $name = "run09-$($state.phase)-$Mode-" + [guid]::NewGuid().ToString('N')
        $job = @{jobName=$name;jobId=0}
        $Round.jobs[$Mode] = $job
        Save-LabJournal $Context
        $sent = Invoke-ClientCommand $Context CL01 ClientSubmit @{jobName=$name;mode=$Mode;jobId=0}
        if ($sent.jobName -cne $name -or $sent.mode -cne $Mode -or $sent.jobId -le 0) { throw 'Invalid submission ID.' }
        $job.jobId = [long]$sent.jobId
        Save-LabJournal $Context
    }
    if ($job['network']) { return }
    $fields = @{jobName=$job.jobName;mode=$Mode;jobId=$job.jobId}
    $read = Invoke-ClientCommand $Context CL01 ClientRead $fields
    $receipt = $read.receipt
    Assert-ClientReceipt $receipt $job $Mode
    $fields.jobId = [long]$receipt.jobId
    $head = Invoke-ClientCommand $Context HN01 ClientAudit $fields
    Assert-ClientReceipt $head $fields $Mode
    if ($head.submittedUnix -ne $receipt.submittedUnix -or ($head.rows -join ';') -cne ($receipt.rows -join ';')) {
        throw 'Head and client disagree on the job.'
    }
    $network = Read-ClientConnection $Context $read.origin $receipt
    if ($fields.jobId -in $state.jobIds) { throw 'Reused head job.' }
    foreach ($otherRound in $state.client.rounds.Values) {
        foreach ($other in $otherRound.jobs.Values) {
            if ($other.jobName -ceq $job.jobName) { continue }
            if ($other.jobId -eq $fields.jobId -or ($other['network'] -and $other.network.recordId -eq $network.recordId)) {
                throw 'Duplicate client job or WFP event.'
            }
        }
    }
    $job.jobId = $fields.jobId
    $job.client = $receipt
    $job.head = $head
    $job.network = $network
    Write-LabEvent $Context CL01 ClientJob @{jobId=$job.jobId;mode=$Mode;tasks=$receipt.rows.Count;port=$network.port}
    Save-LabJournal $Context
}

function Test-LabClient($Context) {
    $state = $Context.Journal
    $client = $state.client
    $generation = $state.phase
    if (!$client['installed']) { throw 'Run ClientInstall first.' }
    Confirm-ClientInstallation $Context
    $null = Invoke-ClientCommand $Context HN01 ClientRole
    Invoke-ClientPki $Context
    if ((Invoke-ClientCommand $Context CL01 ClientTrustOk).trust -cne 'Accepted') { throw 'Client trust failed.' }
    if (!$client.rounds[$generation]) {
        $client.rounds[$generation] = @{
            leaf=$state.certs[$generation];crl=$state.pki.crlNumber;trusted=$true;denied=$false;jobs=@{}
        }
    }
    $round = $client.rounds[$generation]
    if ($round.leaf -cne $state.certs[$generation] -or $round.crl -gt $state.pki.crlNumber) {
        throw 'Changed client generation.'
    }
    if (!$round.denied) {
        if ($round['negative']) { throw 'Unresolved negative job. Inspect HN01 before cleanup.' }
        $round.negative = "run09-$generation-Reject-" + [guid]::NewGuid().ToString('N')
        Save-LabJournal $Context
        $denial = Invoke-ClientCommand $Context CL01 ClientReject @{jobName=$round.negative}
        if ($denial.denied -isnot [bool] -or !$denial.denied -or $denial.jobName -cne $round.negative -or
            $denial.stage -cnotin 'Create','Task','Submit') { throw 'No scheduler authorization denial.' }
        $round.denied = $true
        Write-LabEvent $Context CL01 ClientReject @{denied=$true;stage=$denial.stage}
        Save-LabJournal $Context
    }
    $client.capture = $true
    Save-LabJournal $Context
    try {
        $null = Invoke-ClientCommand $Context CL01 ClientCapture
        foreach ($mode in 'Pin1','Pin2','Automatic','Multi','Sweep') { Invoke-ClientScenario $Context $round $mode }
    } finally { Stop-ClientCapture $Context }
    $round.complete = $true
    Save-LabJournal $Context
}

function Stop-ClientCapture($Context) {
    if ($Context.Journal.client['capture']) {
        $null = Invoke-ClientCommand $Context CL01 ClientCaptureEnd
        $Context.Journal.client.capture = $false
        Save-LabJournal $Context
    }
}

function Close-LabClient($Context) {
    $client = $Context.Journal.client
    $client.closing = $true
    Save-LabJournal $Context
    # Attempt each independent revocation even after a guest-side error.
    try {
        if ($client['directoryStarted']) {
            $result = Invoke-ClientCommand $Context DC01 ClientDisable
            if (!$result.disabled -or !$result.sealed) { throw 'Client users still active.' }
        }
    } finally {
        try {
            if ($client['roleStarted']) { $null = Invoke-ClientCommand $Context HN01 ClientRemove }
        } finally { Stop-ClientCapture $Context }
    }
    $client.cleaned = $true
    Save-LabJournal $Context
    Write-LabEvent $Context DC01 ClientCleanup @{disabled=$true;roleRemoved=$true}
}

function Invoke-Run09($Context,[string]$Action) {
    $state = $Context.Journal
    if (!$Context['LocalCrl'] -or $Context['ParallelCa'] -or $Context['RequestedMode'] -eq 'SelfSigned' -or
        $state['certificate_mode'] -eq 'SelfSigned' -or !(Test-LabWorkgroupCa $Context.Lab) -or
        $Context.Lab.private_ips.CL01 -cne '10.77.0.20') { throw 'Run 09 requires CA01 with local CRLs.' }
    if (!$state['client']) {
        if ($Action -ne 'Domain' -or $state.phase -ne 'joining') { throw 'Start Run 09 with Domain in a fresh lab.' }
        $state.client = @{rounds=@{};controls=@{};cleaned=$false}
        Save-LabJournal $Context
    }
    $client = $state.client
    if ($Action -eq 'ClientCleanup') { Close-LabClient $Context; return }
    if ($client['closing']) { throw 'Client access has been closed.' }
    if ($client['controlPending']) {
        throw 'Unconfirmed HN01 control job. Reconcile before continuing. Never resubmit blindly.'
    }
    if ($Action -eq 'Domain' -and $state.phase -in 'joining','domain') {
        Invoke-LabWorkflow $Context Domain
        Initialize-ClientDomain $Context
        return
    }
    if (!$client['domain']) { throw 'Complete Domain before continuing.' }
    $count = if ($state['jobIds']) { $state.jobIds.Count } else { 0 }
    $phase = $state.phase
    $stable = $phase -in 'v1','v2'
    $base = if ($phase -eq 'v1') { 0 } else { 7 }
    switch ($Action) {
        'CaTest' { if ($phase -ne 'domain') { throw 'Run CaTest before Install.' } }
        'Install' {
            if ($phase -notin 'domain','installing' -or $count -ne 0 -or !$state['pki'] -or
                $state.pki.probeState -ne 'complete') { throw 'Run CaTest first. Install is only for v1.' }
        }
        'Test' { if (!$stable -or $count -ne ($base+2)) { throw 'Expected initial pair of head jobs.' } }
        'Workloads' {
            $modes = @('Automatic','Multi','Sweep')
            $completed = @($modes | Where-Object { $client.controls["$phase-$_"] })
            if (!$stable -or $completed.Count -ge 3 -or $count -ne ($base+4+$completed.Count)) {
                throw 'Expected both pairs of head jobs and an unfinished workload set.'
            }
            for ($i=0; $i -lt $completed.Count; $i++) {
                if ($completed[$i] -cne $modes[$i] -or
                    $client.controls["$phase-$($modes[$i])"] -ne $state.jobIds[$base+4+$i]) {
                    throw 'Unexpected head workload checkpoint.'
                }
            }
        }
        'ClientInstall' {
            if ($phase -ne 'v1' -or $count -ne 7 -or $client['installed']) { throw 'ClientInstall follows v1 Workloads once.' }
            Confirm-ClientDirectory $Context
            Install-LabClient $Context
            return
        }
        'ClientTest' {
            if (!$stable -or $count -ne ($base+7)) { throw 'Finish the control jobs for this generation first.' }
            Confirm-ClientDirectory $Context
            Test-LabClient $Context
            return
        }
        'Rotate' {
            $round = $client.rounds['v1']
            if ($phase -notin 'v1','rotating' -or $count -ne 7 -or !$round -or !$round['complete'] -or
                !$round.denied -or !$round.trusted -or $round.jobs.Count -ne 5 -or $client['capture'] -or
                $round.leaf -cne $state.certs.v1 -or $state.pki.clientProbeState -ne 'complete') {
                throw 'Rotation requires all five v1 client receipts and completed trust checks.'
            }
            foreach ($mode in 'Pin1','Pin2','Automatic','Multi','Sweep') {
                $job = $round.jobs[$mode]
                if (!$job -or !$job['network'] -or !$job['head'] -or !$job['client']) { throw 'Incomplete client round.' }
            }
            if (!$round['sqlVerified']) { throw 'Verify v1 SQL sessions with SqlSessions before rotation.' }
            if ($phase -eq 'v1') { $null = Invoke-ClientCommand $Context HN01 ClientRole }
        }
        'SqlSessions' {
            if (!$stable) { throw 'SQL checks require a stable cluster.' }
            # A failed second observation must not inherit the previous success.
            if ($client.rounds[$phase]) {
                $client.rounds[$phase].Remove('sqlVerified')
                Save-LabJournal $Context
            }
        }
        default { throw 'Unsupported Run 09 action. Follow docs/Run09.md.' }
    }
    Invoke-LabWorkflow $Context $Action
}
