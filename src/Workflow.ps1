. "$PSScriptRoot/Pki.ps1"
# Journal includes public inventory bindings, CA/leaf receipts and phase IDs.
# The separate PFX files are encrypted. Protect the entire directory and TF state.
function Save-LabJournal {
    param($Context)
    $tmp = Join-Path $Context.Directory 'state.new'
    $file = Join-Path $Context.Directory 'state.json'
    [IO.File]::WriteAllText($tmp,($Context.Journal | ConvertTo-Json -Depth 14))
    [IO.File]::Move($tmp,$file,$true)
}

function Set-LabPhase {
    param($Context,[string]$Phase)
    $Context.Journal.phase = $Phase
    $Context.Journal.done = @()
    Save-LabJournal $Context
}

function Get-LabGeneration {
    param($Context,[ValidateSet('v1','v2')]$Generation,[switch]$Create)
    if ($Context.Journal['certificate_mode'] -eq 'Adcs') {
        return Get-AdcsLabGeneration -Context $Context -Generation $Generation -Create:$Create
    }
    $file = Join-Path $Context.Directory "$Generation.pfx"
    $known = $Context.Journal.certs[$Generation]
    $password = $Context.Credentials.pfx_password
    if ($known -and !$Create) { return $known }
    if (!$known -and !$Create) { throw "No recorded $Generation certificate." }
    if (!(Test-Path -LiteralPath $file)) {
        if ($known) { throw "Missing $Generation PFX. Restore local state before resuming." }
        $null = New-LabCertificate -Path $file -Password $password
    }
    $thumb = Get-LabCertificateThumbprint -Path $file -Password $password
    if ($known -and $known -ne $thumb) { throw 'Certificate file and checkpoint do not match.' }
    if ($Generation -eq 'v2' -and $thumb -eq $Context.Journal.certs.v1) { throw 'Reused generation.' }
    $Context.Journal.certs[$Generation] = $thumb
    Save-LabJournal $Context
    return $thumb
}

function Write-LabEvent {
    param($Context,[string]$Node,[string]$Action,$Result)
    $line = @{ utc=[datetime]::UtcNow.ToString('o'); node=$Node; action=$Action
        phase=$Context.Journal.phase; result=$Result } | ConvertTo-Json -Depth 9 -Compress
    Add-Content -Path (Join-Path $Context.Directory 'evidence.jsonl') -Encoding utf8 -Value $line
}

function Get-PhaseConfig {
    param($Context,[string]$Node,[string]$Action,[string]$Generation,[string]$Old)
    $config = @{}
    foreach ($name in 'lab_id','sql_fqdn','sql_admin','sql_private_ip','head_principal_id','admin_user','private_ips','domain_fqdn','domain_netbios') {
        $config[$name] = $Context.Lab.$name
    }
    if ($Context.Journal['pki']) { $config.ca_thumbprint = $Context.Journal.pki.pin }
    # Drain describes the outgoing generation, including v3 during CA-independent rollback.
    if ($Generation -eq 'v3' -and $Action -in 'Stage','Switch','Check') {
        if (!$Context['Issuer'] -or $Context.Issuer.Thumbprint -ne $Context.Journal.caPin) {
            throw 'Missing pinned v3 issuer.'
        }
        $config.ca_thumbprint = $Context.Journal.caPin
    }
    if ($Context['LocalCrl'] -and $config['ca_thumbprint']) { $config.local_crl = $true }
    $config.head_client_id = $Context.HeadClientId
    $config.node = $Node
    $config.action = $Action
    $config.thumbprint = $Context.Journal.certs[$Generation]
    $config.previous = if ($Old) { $Context.Journal.certs[$Old] } else { '' }
    $config.recipient = ''
    return $config
}

function Connect-LabGuest {
    param($Context,[string]$Node,[hashtable]$Config)
    # Provisioning secrets and HPC data are encrypted to separate machine keys.
    $kind = if ($Config.action -in 'Promote','Directory','DomainJoin','ClientDirectory','ClientJoin') { 'Transport' } else { 'HpcTransport' }
    $slot = "$Node/$kind"
    if (!$Context.Transport[$slot]) {
        $request = $Config.Clone()
        $request.action = $kind
        $public = (Invoke-GuestCommand $Context $Node $request).der
        $cert = [Security.Cryptography.X509Certificates.X509Certificate2]::new([Convert]::FromBase64String($public))
        try {
            $pinned = $Context.Journal.recipients[$slot]
            if ($cert.Subject -ne "CN=$kind-$($Context.Lab.lab_id)-$Node" -or
                ($pinned -and $cert.Thumbprint -ne $pinned)) { throw "Changed transport identity on $Node." }
            $Context.Transport[$slot] = $public
            $Context.Journal.recipients[$slot] = $cert.Thumbprint
            Save-LabJournal $Context
        } finally { $cert.Dispose() }
    }
    $Config.recipient = $Context.Journal.recipients[$slot]
    $Config.transportSlot = $slot
}

function Invoke-LabStep {
    param($Context,[string]$Node,[string]$Action,[string]$Generation,[string]$Old='',[switch]$Once)
    $id = "$Node/$Action/$Generation"
    if ($Once -and $id -in $Context.Journal.done) { return }
    Write-Host "[$($Context.Journal.phase)] $id"
    $config = Get-PhaseConfig $Context $Node $Action $Generation $Old
    $values = @{}
    if ($Action -in 'Promote','Directory','DomainJoin','Stage','Job','Configure','Prepare','SqlProbe','SqlSessions') {
        Connect-LabGuest $Context $Node $config
        switch ($Action) {
            'Promote' { $values.dsrm_password = $Context.Credentials.dsrm_password }
            'Directory' {
                foreach ($name in 'join_password','setup_password','job_password') {
                    $values[$name] = $Context.Credentials.$name
                }
            }
            'DomainJoin' { $values.join_password = $Context.Credentials.join_password }
            'Stage' {
                $values.pfx_password = $Context.Credentials.pfx_password
                $folder = if ($Generation -eq 'v3') { Join-Path $Context.Directory 'ca' } else { $Context.Directory }
                $file = Join-Path $folder "$Generation.pfx"
                if ((Get-LabCertificateThumbprint -Path $file -Password $values.pfx_password -Issuer $Context['Issuer'] -LocalCrl:([bool]$Context['LocalCrl'])) -ne $config.thumbprint) {
                    throw 'Mismatched lab key.'
                }
                $values.pfx = [Convert]::ToBase64String([IO.File]::ReadAllBytes($file))
            }
            { $_ -in 'Prepare','SqlProbe','SqlSessions' } { $values.sql_token = Get-OperatorToken $Context.Lab.subscription_id 'https://database.windows.net/' }
            'Configure' { $values.admin_password = $Context.Credentials.setup_password }
            'Job' { $values.job_password = $Context.Credentials.job_password }
        }
    }
    if ($Action -eq 'Job' -and $Context.Journal['client']) {
        $Context.Journal.client.controlPending = "$Generation-Pins"
        Save-LabJournal $Context
    }
    $result = Invoke-GuestCommand $Context $Node $config $values
    if ($Action -in 'Promote','DomainJoin') {
        if ($result.reboot -isnot [bool] -or !$result.boot) { throw 'Inconclusive AD deployment result.' }
        if ($result.reboot) {
            $Context.Journal.restart[$Node] = $result.boot
            Save-LabJournal $Context
        }
    }
    if ($Action -in 'Directory','DirectoryCheck','Member','DomainCheck' -and $result.ready -ne $true) {
        throw "$Action verification failed on $Node."
    }
    if ($Action -eq 'SqlProbe' -and ($result.empty -ne 7 -or $result.sql_ip -ne $Context.Lab.sql_private_ip -or
        $result.imds -ne $true)) { throw 'Private SQL preflight failed.' }
    if ($Action -eq 'SqlIsolation' -and $result.isolation -notin 'timeout','refused-or-timeout') {
        throw 'Compute isolation not verified.'
    }
    if ($Action -eq 'Seal' -and $result.sealed -ne $true) { throw 'Temporary join access still open.' }
    if ($Action -eq 'Setup') {
        if (($result.code -isnot [int] -and $result.code -isnot [long]) -or $result.code -notin 0,3010 -or
            ($result.code -eq 3010 -and !$result.boot)) { throw 'Setup did not complete.' }
        if ($result.code -eq 3010) {
            $Context.Journal.restart[$Node] = $result.boot
            Save-LabJournal $Context
        }
    }
    if ($Action -eq 'Switch') {
        if (!$result.boot) { throw 'No boot timestamp before rotation restart.' }
        $Context.Journal.restart[$Node] = $result.boot
        Save-LabJournal $Context
    }
    if ($Action -eq 'Health' -and $Context.Journal['client']) {
        $null = Get-Run09BuildFiles $Node $result
    }
    if ($Action -in 'Boot','Health' -and $Context.Journal.restart[$Node]) {
        if (!$result.boot -or $result.boot -eq $Context.Journal.restart[$Node]) { throw "No reboot observed on $Node." }
        $Context.Journal.restart.Remove($Node)
        Save-LabJournal $Context
    }
    if ($Action -eq 'Job') {
        if (@($result.jobs).Count -ne 2) { throw 'Two hostname jobs required.' }
        foreach ($target in 'CN01','CN02') {
            $match = @($result.jobs | Where-Object { $_.target -eq $target })
            if ($match.Count -ne 1 -or $match[0].hostname -ne $target -or $match[0].allocated_nodes -ne $target -or
                $match[0].identity -ne 'HPCLAB\hpcjob' -or $match[0].exit_code -ne 0 -or $match[0].state -ne 'Finished' -or $match[0].job_id -le 0) {
                throw "No successful job evidence for $target."
            }
        }
        $ids = @($result.jobs | ForEach-Object { [long]$_.job_id })
        if ($ids[0] -eq $ids[1]) { throw 'Duplicate job ID.' }
        if ($Context.Journal['jobIds'] -and @($ids | Where-Object { $_ -in $Context.Journal.jobIds }).Count) {
            throw 'Reused job evidence from a previous checkpoint.'
        }
        if (!$Context.Journal['jobIds']) { $Context.Journal.jobIds = @() }
        $Context.Journal.jobIds += $ids
        Write-LabEvent $Context $Node $Action @{generation=$Generation; jobs=$result.jobs}
        if ($Context.Journal['client']) { $Context.Journal.client.Remove('controlPending') }
        Save-LabJournal $Context
        foreach ($job in $result.jobs) { Write-Host "  $Generation job $($job.job_id) on $($job.target) succeeded." }
    } elseif ($Action -eq 'SqlSessions' -and $Context.Journal['client']) {
        $verified = Get-VerifiedSessionCount $result
        Write-LabEvent $Context $Node $Action $result
        $round = $Context.Journal.client.rounds[$Generation]
        if ($round -and $round['complete']) {
            $round.sqlVerified = $verified
            Save-LabJournal $Context
        }
        Write-Host "Verified $verified active HN01 SQL sessions for $Generation."
    } else { Write-LabEvent $Context $Node $Action $result }
    if ($Once) {
        $Context.Journal.done += $id
        Save-LabJournal $Context
    }
}

function Confirm-LabNode {
    param($Context,$Node,$Generation)
    Invoke-LabStep $Context $Node Health $Generation
    Invoke-LabStep $Context $Node Check $Generation
}

function Test-LabDeployment {
    param($Context,$Generation)
    Invoke-LabStep $Context DC01 DirectoryCheck ad
    foreach ($node in 'HN01','CN01','CN02') { Confirm-LabNode $Context $node $Generation }
    Invoke-LabStep $Context HN01 Verify $Generation
    Invoke-LabStep $Context HN01 Job $Generation
}

# https://github.com/Azure/hpcpack-template/blob/dea762e0b8150a2fcf9788a8226a48e74f9cd366/Bicep/new-1hn-wincn-ad.bicep
function Complete-DomainRestart {
    param($Context,[string]$Node)
    if ($Context.Journal.restart[$Node]) {
        if ($Context.Journal['client']) { Complete-ClientRestart $Context $Node Domain; return }
        Restart-LabVM $Context $Node
        Invoke-LabStep $Context $Node Boot ad
    }
}

function Confirm-LabDomain {
    param($Context)
    Invoke-LabStep $Context DC01 DirectoryCheck ad
    foreach ($node in 'HN01','CN01','CN02') {
        # Probe the same elevated domain token that will later execute setup.
        Invoke-LabStep $Context $node DomainCheck ad
    }
}

function Initialize-LabDomain {
    param($Context)
    Invoke-LabStep $Context DC01 Promote ad -Once
    Complete-DomainRestart $Context DC01
    Invoke-LabStep $Context DC01 Directory ad -Once
    foreach ($node in 'HN01','CN01','CN02') {
        Invoke-LabStep $Context $node Bootstrap ad -Once
        Invoke-LabStep $Context $node DomainJoin ad -Once
        Complete-DomainRestart $Context $node
        Invoke-LabStep $Context $node Member ad -Once
    }
    # Disable the temporary account before using the HPC setup identity.
    Invoke-LabStep $Context DC01 Seal ad -Once
    Confirm-LabDomain $Context
    Set-LabPhase $Context 'domain'
}

function Install-LabNodes {
    param($Context)
    $null = Get-LabGeneration $Context v1 -Create
    foreach ($node in 'HN01','CN01','CN02') {
        Invoke-LabStep $Context $node Stage v1 -Once
        if ($node -eq 'HN01') { Invoke-LabStep $Context HN01 Prepare v1 -Once }
        Invoke-LabStep $Context $node Setup v1 -Once
        if ($Context.Journal.restart[$node]) {
            if ($Context.Journal['client']) { Complete-ClientRestart $Context $node Setup }
            else { Restart-LabVM $Context $node }
        }
        Confirm-LabNode $Context $node v1
        if ($node -eq 'HN01') {
            Invoke-LabStep $Context HN01 Verify v1
            Invoke-LabStep $Context HN01 Configure v1 -Once
        }
    }
    Invoke-LabStep $Context HN01 Join v1
    Invoke-LabStep $Context HN01 Job v1
    Set-LabPhase $Context 'v1'
}

function Switch-LabGeneration {
    param($Context,[string]$Target,[string]$Previous)
    if ($Target -ne 'v3') { $null = Get-LabGeneration $Context $Target -Create }
    foreach ($node in 'HN01','CN01','CN02') {
        Invoke-LabStep $Context $node Stage $Target $Previous -Once
    }
    # Drain before changing anything. A partially rotated cluster may be offline.
    if (!$Context.Journal.drained) {
        Invoke-LabStep $Context HN01 Drain $Previous
        $Context.Journal.drained = $true
        Save-LabJournal $Context
    }
    # https://learn.microsoft.com/powershell/high-performance-computing/manage-hpc-pack-certificates?view=hpc19-ps
    # Change compute bindings first. The admin path is independent of HPC trust.
    foreach ($node in 'CN01','CN02','HN01') {
        $id = "$node/reboot/$Target"
        if ($id -notin $Context.Journal.done) {
            Invoke-LabStep $Context $node Switch $Target $Previous -Once
            if ($Context.Journal['client']) {
                Complete-ClientRestart $Context $node Switch
                continue
            }
            Restart-LabVM $Context $node
            Invoke-LabStep $Context $node Boot $Target
            $Context.Journal.done += $id
            Save-LabJournal $Context
        }
    }
    foreach ($node in 'HN01','CN01','CN02') { Confirm-LabNode $Context $node $Target }
    Invoke-LabStep $Context HN01 Verify $Target
    # A lost Resume reply may have already put one or both nodes online.
    $Context.Journal.drained = $false
    Save-LabJournal $Context
    Invoke-LabStep $Context HN01 Resume $Target
    Invoke-LabStep $Context HN01 Job $Target
    Set-LabPhase $Context $Target
}

function Invoke-LabWorkflow {
    param($Context,[ValidateSet('Domain','CaTest','All','Install','Test','Workloads','SqlSessions','Rotate','Rollback','Retire','RotateCa','RollbackCa')][string]$Action)
    $state = $Context.Journal
    if ($Action -eq 'SqlSessions') {
        if ($state.phase -notin 'v1','v2','v3','done') { throw 'Session readback requires a stable installation.' }
        Invoke-LabStep $Context HN01 SqlSessions $state.phase
        return
    }
    if ($Action -eq 'Workloads') {
        if ($state.phase -notin 'v1','v2','v3') { throw 'Workloads requires a stable installation.' }
        foreach ($mode in 'Automatic','Multi','Sweep') {
            $slot = "$($state.phase)-$mode"
            if ($state['client'] -and $state.client.controls[$slot]) { continue }
            $config = Get-PhaseConfig $Context HN01 Job $state.phase
            $config.workload = $mode
            Write-Host "[$($state.phase)] HN01/Workloads/$mode"
            Connect-LabGuest $Context HN01 $config
            if ($state['client']) {
                $state.client.controlPending = $slot
                Save-LabJournal $Context
            }
            $result = Invoke-GuestCommand $Context HN01 $config @{job_password=$Context.Credentials.job_password}
            $count = @{Automatic=1; Multi=8; Sweep=32}[$mode]
            if ($result.mode -ne $mode -or $result.scheduler -ne 'HN01' -or
                $result.job_id -le 0 -or $result.job_id -in $state.jobIds -or $result.state -ne 'Finished' -or
                $result.identity -ne 'HPCLAB\hpcjob' -or @($result.results).Count -ne $count) {
                throw 'Invalid workload evidence.'
            }
            $state.jobIds += [long]$result.job_id
            if ($state['client']) {
                $state.client.controls[$slot] = [long]$result.job_id
                $state.client.Remove('controlPending')
            }
            Write-LabEvent $Context HN01 Workloads $result
            Save-LabJournal $Context
            Write-Host "$mode job $($result.job_id) passed with $count results."
        }
        return
    }
    if ($Action -in 'Domain','Install','All' -and $state.phase -eq 'joining') {
        Initialize-LabDomain $Context
        if ($Action -eq 'Domain') { return }
    } elseif ($Action -eq 'Domain') {
        Confirm-LabDomain $Context
        return
    } elseif ($Action -in 'Install','All' -and $state.phase -in 'domain','installing') {
        Confirm-LabDomain $Context
    }
    $workgroup = Test-LabWorkgroupCa $Context.Lab
    if ($Context['ParallelCa'] -and !$workgroup) { throw 'Parallel CA preparation requires CA01.' }
    if ($Action -in 'RotateCa','RollbackCa' -or $state.phase -in 'rotatingCa','rollbackCa','v3' -or
        ($Action -eq 'CaTest' -and $state['certificate_mode'] -eq 'SelfSigned')) {
        Invoke-LabAdditionalRotation $Context $Action
        return
    }
    if ($workgroup -and $state.phase -eq 'domain') {
        $selfSigned = $Context['RequestedMode'] -eq 'SelfSigned' -and !$state['pki']
        if ($Action -in 'Install','All' -and !$selfSigned -and
            (!$state['pki'] -or $state.pki.probeState -ne 'complete')) {
            throw 'Run CaTest to verify SQL and the workgroup CA before installing HPC.'
        }
        if ($Action -eq 'CaTest' -or ($Action -eq 'Install' -and $selfSigned)) {
            foreach ($node in 'CN01','CN02') { Invoke-LabStep $Context $node SqlIsolation ad }
            Invoke-LabStep $Context HN01 SqlProbe ad
        } elseif ($selfSigned -and $Action -eq 'All') {
            throw 'Use Install for the self-signed workgroup lab.'
        }
    }
    if ($Action -eq 'CaTest') {
        if ($state.phase -ne 'domain') { throw 'Run CaTest after Domain and before Install.' }
        Confirm-LabDomain $Context
    }
    Initialize-LabCertificateMode -Context $Context -Action $Action
    if ($Action -eq 'CaTest') { Invoke-LabCaProbe $Context; return }
    if ($Action -in 'Install','All' -and $state.phase -eq 'domain') { Set-LabPhase $Context 'installing' }
    if ($Action -eq 'All') {
        if ($state.phase -eq 'rollback') { throw 'Finish Rollback explicitly before continuing.' }
        if ($state.phase -eq 'installing') { Install-LabNodes $Context }
        if ($state.phase -in 'v1','rotating') { Invoke-LabWorkflow $Context Rotate }
        if ($state.phase -in 'v2','retiring') { Invoke-LabWorkflow $Context Retire }
        elseif ($state.phase -eq 'done') { Test-LabDeployment $Context v2 }
        else { throw 'Unexpected journal phase.' }
        return
    }
    switch ($Action) {
        'Install' {
            if ($state.phase -eq 'installing') {
                $job = $null
                if ($Context['ParallelCa']) {
                    try { $job = Start-LabCaPreparation $Context }
                    catch { Write-Warning "Optional CA worker could not start. $($_.Exception.Message)" }
                }
                try { Install-LabNodes $Context }
                finally { if ($job) { Complete-LabCaPreparation $job } }
            }
            elseif ($state.phase -in 'v1','v2','done') { Invoke-LabWorkflow $Context Test }
            else { throw 'Finish the pending operation first.' }
        }
        'Test' {
            if ($state.phase -notin 'v1','v2','done') { throw 'No stable generation to test.' }
            $gen = if ($state.phase -eq 'v1') { 'v1' } else { 'v2' }
            Test-LabDeployment $Context $gen
        }
        'Rotate' {
            if ($state.phase -eq 'v1') { Set-LabPhase $Context 'rotating' }
            if ($state.phase -ne 'rotating') { throw 'Rotate requires a healthy v1 installation.' }
            Switch-LabGeneration $Context v2 v1
        }
        'Rollback' {
            if ($state.phase -in 'v2','rotating' -and $state.certs['v2']) { Set-LabPhase $Context 'rollback' }
            if ($state.phase -ne 'rollback') { throw 'Rollback requires a staged v2 and retained v1.' }
            Switch-LabGeneration $Context v1 v2
        }
        'Retire' {
            if ($state.phase -eq 'v2') {
                Test-LabDeployment $Context v2
                Set-LabPhase $Context 'retiring'
            }
            if ($state.phase -ne 'retiring') { throw 'Retire requires successful v2 testing.' }
            foreach ($node in 'CN01','CN02','HN01') { Invoke-LabStep $Context $node Retire v2 v1 -Once }
            if ($state['certificate_mode'] -eq 'Adcs') { Revoke-LabGeneration $Context v1 }
            Test-LabDeployment $Context v2
            $file = Join-Path $Context.Directory 'v1.pfx'
            if (Test-Path -LiteralPath $file) {
                $null = Get-LabGeneration $Context v1 -Create
                Remove-Item -LiteralPath $file -Force
            }
            Set-LabPhase $Context 'done'
        }
    }
}

# A successful self-signed v2 remains the recovery target. No CA state is
# required to check v2 or to restore it after a partial v3 switch.
function Invoke-LabAdditionalRotation($Context,[string]$Action) {
    $state = $Context.Journal
    if (!(Test-LabWorkgroupCa $Context.Lab) -or $state.certificate_mode -ne 'SelfSigned' -or
        $state['pki'] -or !$state.certs['v2'] -or !$state.certs['v1']) {
        throw 'CA migration requires the self-signed v2 deployment.'
    }
    if ($Action -eq 'RollbackCa') {
        if ($state.phase -in 'v3','rotatingCa' -and $state.certs['v3']) { Set-LabPhase $Context rollbackCa }
        if ($state.phase -ne 'rollbackCa') { throw 'RollbackCa requires staged v3 and retained v2.' }
        Switch-LabGeneration $Context v2 v3
        return
    }
    if (!(($Action -eq 'CaTest' -and $state.phase -eq 'v2') -or
          ($Action -eq 'RotateCa' -and $state.phase -in 'v2','rotatingCa') -or
          ($Action -eq 'Test' -and $state.phase -eq 'v3'))) {
        throw 'Use CaTest on v2, RotateCa, Test on v3 or RollbackCa.'
    }
    $ca = Open-LabCaContext $Context
    try {
        if ($state['caPin'] -and (!$ca.Journal['pki'] -or $state.caPin -ne $ca.Journal.pki.pin)) {
            throw 'Missing or changed migration CA.'
        }
        if ($Action -eq 'CaTest') {
            Initialize-LabCertificateMode $ca CaTest
            Invoke-LabCaProbe $ca
            $state.caPin = $ca.Journal.pki.pin
            Save-LabJournal $Context
            return
        }
        if (!$state['caPin'] -or
            $ca.Journal.pki.probeState -ne 'complete' -or !$ca.Journal.pki.issued.probe.revoked) {
            throw 'Finish CaTest before RotateCa.'
        }
        Initialize-LabCertificateMode $ca CaTest
        Confirm-LabPublicLeaf $ca probe -Revoked
        $create = $Action -eq 'RotateCa' -and $state.phase -eq 'v2' -and !$state.certs['v3']
        $pin = Get-AdcsLabGeneration $ca v3 -Create:$create
        if (!$pin -or $pin -in $state.certs.v1,$state.certs.v2 -or (!$create -and $state.certs['v3'] -ne $pin)) {
            throw 'Changed or reused v3 certificate.'
        }
        $Context.Issuer = $ca.Issuer
        if ($Action -eq 'Test') { Test-LabDeployment $Context v3; return }
        if ($state.phase -eq 'v2') {
            $state.certs.v3 = $pin
            Set-LabPhase $Context rotatingCa
        }
        Switch-LabGeneration $Context v3 v2
    } finally {
        if ($ca['Issuer']) { $ca.Issuer.Dispose() }
        $Context.Remove('Issuer')
    }
}
