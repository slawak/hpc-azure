#requires -Version 7.4
# Runs entirely offline. Real JSON, exclusive claims and evidence files, no
# scheduled task, domain operation, SQL connection or certificate store.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../Common.ps1"
. "$PSScriptRoot/../ConfigMgr/Receipt.ps1"
. "$PSScriptRoot/../Operations/Runtime.ps1"

$profile = Read-HpcJson "$PSScriptRoot/../examples/Cluster.json"
Assert-HpcProfile $profile
$revisionHash = 'f' * 64
$sequence = 'HPC00001'
$deployment = 'HPC10001'
$sim = @{
    Boot = [datetime]::UtcNow.AddHours(-2).Ticks
    Code = 0; Machine = $false; RebootDuringWork = $false
    Workers = 0; CertificateCalls = 0; Jobs = @()
    Buffer = $null; DatabaseCount = 7; Rejections = 0
}

function Expect-Failure([string]$Pattern,[scriptblock]$Block) {
    try { $null = & $Block }
    catch {
        if ($_.Exception.Message -notmatch $Pattern) { throw }
        $sim.Rejections++
        return
    }
    throw "Should have failed with $Pattern"
}

function New-Generation([string]$Digit) {
    [pscustomobject]@{
        Name=$profile.Name; Id=$Digit*32; Source='SelfSigned'; Trust='SelfSigned'
        Thumbprint=$Digit*40; LeafSha256=$Digit*64
    }
}

function New-Order([string]$Action) {
    $time = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $item = [pscustomobject]@{
        Id=[guid]::NewGuid().ToString('N'); Node=$env:COMPUTERNAME; Cluster=$profile.Name
        Revision=$revisionHash; Issued=$time; Expires=$time+3600
        Action=$Action; Generation=New-Generation b; Previous=$null
        Pfx=''; PfxPassword=''; SetupPassword=''; JobPassword=''
    }
    if ($Action -in 'Switch','Retire') { $item.Previous = New-Generation a }
    if ($Action -eq 'Stage') {
        $item.Pfx = [Convert]::ToBase64String([byte[]](3,1,7))
        $item.PfxPassword = 'dummy-pfx'
    }
    if ($Action -notin 'Stage','Test','SqlMachine') { $item.SetupPassword = 'dummy-setup' }
    if ($Action -in 'Job','Automatic','Multi','Sweep') { $item.JobPassword = 'dummy-job' }
    $item
}

function Get-HpcBoot { $sim.Boot }
function Find-HpcTransportCertificate([string]$Sha256) {
    if ($Sha256 -ne $profile.Recipients.$env:COMPUTERNAME) { throw 'Incorrect recipient reference' }
    return [IO.MemoryStream]::new()
}
function Unprotect-HpcOrder($Envelope,$SignerSha256,$Recipient) {
    if ($Envelope -cne 'dummy-cms' -or $SignerSha256 -cne $profile.OrderSignerSha256 -or !$Recipient.CanRead) {
        throw 'Incorrect envelope lookup'
    }
    $sim.Recipient = $Recipient
    'accepted'
}
function Invoke-HpcWorker($Cluster,$Order,$Phase,$Content,$Operations,$Root) {
    if ($Order.Action -in 'Stage','Test','SqlMachine') { throw 'Incorrect worker dispatch' }
    $sim.Workers++
    if ($sim.RebootDuringWork) { $sim.Boot += [timespan]::TicksPerMinute }
    [pscustomobject]@{Machine=$sim.Machine; Code=$sim.Code; Databases=0; Jobs=$sim.Jobs}
}
function Invoke-HpcHealth($Cluster,[switch]$VerifySql) {
    if (!$VerifySql) { throw 'Missing machine SQL test' }
    [pscustomobject]@{Machine=$true; Databases=$sim.DatabaseCount; Thumbprint='b'*40}
}
function Invoke-HpcNodeCertificate($Cluster,$Action,$StateRoot,$Generation,$Pfx,$Password) {
    $sim.CertificateCalls++
    if ($Action -eq 'Stage' -and $Generation.Source -ne 'ExistingStore') {
        if ($Password -isnot [securestring] -or !$Password.Length -or ($Pfx -join ',') -ne '3,1,7') {
            throw 'Invalid key transfer'
        }
        $sim.Buffer = $Pfx
    } elseif ($Pfx -or $Password) { throw 'Unexpected secret transfer' }
}

function Invoke-StepTest($Item,[string]$StepPhase='Execute',[string]$SequenceId=$(if ($Item.Action -eq 'Setup') { $sequence } else { 'Direct' }),[string]$DeploymentId=$(if ($Item.Action -eq 'Setup') { $deployment } else { $Item.Id })) {
    $kind = if ($Item.Action -eq 'Setup') { 'Setup' } else { 'Operations' }
    Assert-HpcOrder $profile $Item $Item.Id $revisionHash $kind $StepPhase
    Invoke-HpcOperation $profile $Item $stateDir $temporary $temporary $SequenceId $DeploymentId $StepPhase
}

function Confirm-Proof($Item) {
    $filename = "$($Item.Id).json"
    $evidence = [IO.Path]::Combine($profile.Exchange,'Evidence',$Item.Node,$filename)
    if ((Get-HpcDigest $evidence) -ne (Get-HpcDigest (Join-Path $stateDir $filename))) {
        throw 'Evidence mismatch'
    }
    $step = [pscustomobject]@{
        Id=$Item.Id; Node=$Item.Node; Action=$Item.Action; Generation=$Item.Generation
        Revision=$Item.Revision; Reboot=$Item.Action -in 'Setup','Switch'
        Head=$profile.Head; Computes=$profile.Computes; JobUser=$profile.JobUser
    }
    $receipt = Read-HpcJson $evidence
    if ($Item.Action -eq 'Setup') { Assert-HpcReceipt $receipt $step $sequence $deployment @{} }
    else { Assert-HpcReceipt $receipt $step Direct $Item.Id @{} }
    if ([IO.File]::ReadAllText($evidence) -match 'dummy-|password') { throw 'Credential in evidence' }
    return $receipt
}

# The TS can reach Verify while the client or domain is still starting.
# Use a service double and simulated sleeps, no Windows service changes.
& {
    $gate = @{ Service='Running'; Waits=0; Sleeps=0; Attempts=0; ReadyAt=3; Timeout=$false }
    function Get-Service([string]$Name,$ErrorAction) {
        if ($Name -cne 'CcmExec' -or $ErrorAction -ne 'Stop') { throw 'Unexpected service query' }
        if ($gate.Service -eq 'Missing') { throw 'Service query failed' }
        $client = [pscustomobject]@{Status=$gate.Service; State=$gate}
        $client | Add-Member -MemberType ScriptMethod -Name WaitForStatus -Value {
            param($Status,$Duration)
            $this.State.Waits++
            if ($Status -ne 'Running' -or $Duration.TotalSeconds -ne 300) { throw 'Invalid client wait' }
            if ($this.State.Timeout) {
                if ($IsWindows) { throw [System.ServiceProcess.TimeoutException]::new() }
                throw [System.TimeoutException]::new()
            }
            $this.State.Service='Running'
        }
        $client
    }
    function Test-ComputerSecureChannel($ErrorAction) {
        $gate.Attempts++
        if ($gate.Attempts -eq 1) { throw 'Netlogon still starting' }
        if ($gate.StopClient) { $gate.Service='Stopped' }
        $gate.Attempts -ge $gate.ReadyAt
    }
    function Start-Sleep([int]$Seconds) {
        if ($Seconds -ne 5) { throw 'Wrong retry interval' }
        $gate.Sleeps++
    }
    $gate.StopClient=$false
    Assert-HpcClientReady
    $gate.Service='Stopped'
    Expect-Failure '^CcmExecUnavailable$' { Assert-HpcClientReady }
    if ($gate.Waits -or $gate.Attempts) { throw 'Execute must not use the reboot wait' }
    $gate.Timeout=$true
    Expect-Failure '^CcmExecTimeout$' { Assert-HpcClientReady -AfterRestart }
    if ($gate.Attempts -or $gate.Waits -ne 1) { throw 'Domain probe before client readiness' }
    $gate.Timeout=$false
    $gate.Service='Missing'
    Expect-Failure '^CcmExecUnavailable$' { Assert-HpcClientReady -AfterRestart }
    $gate.Service='StartPending'
    Assert-HpcClientReady -AfterRestart
    if ($gate.Waits -ne 2 -or $gate.Sleeps -ne 2 -or $gate.Attempts -ne 3) { throw 'Wrong boot gate' }
    $gate.StopClient=$true
    Expect-Failure '^CcmExecUnavailable$' { Assert-HpcClientReady -AfterRestart }
    $gate.StopClient=$false
    $gate.Attempts=0
    $gate.Sleeps=0
    $gate.ReadyAt=25
    Expect-Failure '^DomainChannelTimeout$' { Assert-HpcClientReady -AfterRestart }
    if ($gate.Attempts -ne 24 -or $gate.Sleeps -ne 23) { throw 'Unbounded domain wait' }
    'PASS delayed CcmExec and domain recovery, timeout diagnostics and live service recheck'
}

$savedComputer = $env:COMPUTERNAME
$temporary = [IO.Directory]::CreateTempSubdirectory('hpc-runtime-').FullName
try {
    $profile.Exchange = $temporary
    $stateDir = [IO.Directory]::CreateDirectory((Join-Path $temporary 'State')).FullName
    foreach ($node in (@($profile.Head) + $profile.Computes)) {
        $null = [IO.Directory]::CreateDirectory([IO.Path]::Combine($temporary,'Evidence',$node))
    }
    $env:COMPUTERNAME = $profile.Head
    $lookup = [guid]::NewGuid().ToString('N')
    $orders = [IO.Directory]::CreateDirectory([IO.Path]::Combine($temporary,'Orders',$profile.Head)).FullName
    $orderFile = Join-Path $orders "$lookup.cms"
    Expect-Failure 'Missing or invalid order' { Read-HpcOrder $profile $lookup }
    [IO.File]::WriteAllBytes($orderFile,[byte[]]::new(1MB+1))
    Expect-Failure 'Missing or invalid order' { Read-HpcOrder $profile $lookup }
    [IO.File]::WriteAllText($orderFile,'dummy-cms')
    if ((Read-HpcOrder $profile $lookup) -ne 'accepted' -or $sim.Recipient.CanRead) {
        throw 'Envelope not consumed or recipient handle still valid'
    }
    foreach ($action in 'Setup','Configure','Join','Drain','Resume','SqlMachine','Stage','Test','Check',
                         'Switch','Retire','Job','Automatic','Multi','Sweep') {
        $item = New-Order $action
        $kind = if ($action -eq 'Setup') { 'Setup' } else { 'Operations' }
        Assert-HpcOrder $profile $item $item.Id $revisionHash $kind Execute
    }

    $item = New-Order Test
    Expect-Failure 'not valid' { Assert-HpcOrder $profile $item ('a'*32) $revisionHash Operations Execute }
    Expect-Failure 'not valid' { Assert-HpcOrder $profile $item $item.Id ('0'*64) Operations Execute }
    Expect-Failure 'not valid' { Assert-HpcOrder $profile $item $item.Id $revisionHash Setup Execute }
    Expect-Failure 'not valid' { Invoke-StepTest $item Verify }
    foreach ($modify in @(
        { $item.Issued += 180 }, { $item.Expires = $item.Issued - 1 },
        { $item.Expires = $item.Issued + 86401 }, { $item.Cluster='Foreign' },
        { $item.Node=$profile.Computes[0] }, { $item.Action='Restart' }
    )) {
        $item = New-Order Test
        & $modify
        Expect-Failure 'not valid' { Invoke-StepTest $item }
    }
    $item = New-Order Test
    $item.Pfx = 'AQ=='
    Expect-Failure 'payload' { Invoke-StepTest $item }
    $item = New-Order Job
    $item.JobPassword = ''
    Expect-Failure 'payload' { Invoke-StepTest $item }
    $item = New-Order Check
    $item.SetupPassword = ''
    Expect-Failure 'payload' { Invoke-StepTest $item }
    $item = New-Order Stage
    $item.Generation.Source = 'ExistingStore'
    Expect-Failure 'payload' { Invoke-StepTest $item }
    $item = New-Order Switch
    $item.Previous.Thumbprint = $item.Generation.Thumbprint
    Expect-Failure 'transition' { Invoke-StepTest $item }
    $item = New-Order Configure
    $item.Previous = New-Generation a
    Expect-Failure 'previous' { Invoke-StepTest $item }
    # Avoid comparisons that silently coerce arrays, string times or booleans.
    foreach ($field in 'Id','Node','Cluster','Revision','Action','Pfx','PfxPassword','SetupPassword','JobPassword') {
        $item = New-Order Test
        $expectedId = $item.Id
        $item.$field = @($item.$field)
        Expect-Failure 'type|string|order|field|invalid' {
            Assert-HpcOrder $profile $item $expectedId $revisionHash Operations Execute
        }
    }
    foreach ($field in 'Issued','Expires') {
        $item = New-Order Test
        $item.$field = [string]$item.$field
        Expect-Failure 'type|integer|time|order|field|invalid' {
            Assert-HpcOrder $profile $item $item.Id $revisionHash Operations Execute
        }
    }
    $item = New-Order Test
    $item.Generation.LeafSha256 = @($item.Generation.LeafSha256)
    Expect-Failure 'generation' { Invoke-StepTest $item }

    $env:COMPUTERNAME = $profile.Computes[0]
    foreach ($action in 'Configure','Join','Drain','Resume','SqlMachine','Job','Automatic','Multi','Sweep') {
        Expect-Failure 'not valid' { Invoke-StepTest (New-Order $action) }
    }
    if ($sim.Workers -or $sim.CertificateCalls -or [IO.Directory]::GetFiles($stateDir).Count) {
        throw 'Dispatched or claimed an invalid order'
    }
    'PASS order validity, host, role, time, transition and credential checks'

    foreach ($action in 'Stage','Test') {
        $item = New-Order $action
        Invoke-StepTest $item
        $null = Confirm-Proof $item
    }
    if (($sim.Buffer -join ',') -ne '0,0,0') { throw 'PFX byte buffer retained' }
    $item = New-Order Stage
    $item.Generation.Source='ExistingStore'
    $item.Pfx=''
    $item.PfxPassword=''
    Invoke-StepTest $item
    $null = Confirm-Proof $item
    if ($sim.CertificateCalls -ne 3 -or $sim.Workers) { throw 'Unexpected dispatch' }
    Expect-Failure 'Wrong execution account' { Invoke-HpcSystemAction $profile (New-Order Check) $stateDir }

    $env:COMPUTERNAME = $profile.Head
    $item = New-Order SqlMachine
    Invoke-StepTest $item
    $null = Confirm-Proof $item
    $sim.DatabaseCount = 6
    Expect-Failure 'Unexpected machine SQL' { Invoke-StepTest (New-Order SqlMachine) }
    'PASS SYSTEM dispatch, PFX buffer clearing, external store and SQL evidence'

    foreach ($action in 'Setup','Switch') {
        $item = New-Order $action
        $initialBoot = $sim.Boot
        $sim.Code = if ($action -eq 'Setup') { 3010 } else { 0 }
        $expectedCode = $sim.Code
        $proof = [IO.Path]::Combine($temporary,'Evidence',$item.Node,"$($item.Id).json")
        $pending = Join-Path $stateDir "$($item.Id).restart"
        $initialWorkers = $sim.Workers
        Invoke-StepTest $item
        if ([IO.File]::Exists($proof) -or ![IO.File]::Exists($pending)) { throw 'Premature or missing evidence' }
        Expect-Failure 'already exists|CreateNew|Open' { Invoke-StepTest $item }
        Expect-Failure 'Unverified reboot' { Invoke-StepTest $item Verify }
        $sim.Boot -= [timespan]::TicksPerMinute
        Expect-Failure 'Unverified reboot' { Invoke-StepTest $item Verify }
        $sim.Boot = $initialBoot + [timespan]::TicksPerMinute
        $claimPath = Join-Path $stateDir "$($item.Id).Execute"
        $claimBytes = [IO.File]::ReadAllBytes($claimPath)
        $claim = Read-HpcJson $claimPath
        [IO.File]::Delete($claimPath)
        Expect-Failure 'Missing or invalid JSON file' { Invoke-StepTest $item Verify }
        Expect-Failure 'Local evidence' { Invoke-StepTest $item }
        $claim.DeploymentId = 'HPC10002'
        Write-HpcOnce $claimPath $claim
        Expect-Failure 'restart context' { Invoke-StepTest $item Verify }
        [IO.File]::WriteAllBytes($claimPath,$claimBytes)
        Expect-Failure 'restart context' { Invoke-StepTest $item Verify 'HPC00002' }
        Expect-Failure 'restart context' { Invoke-StepTest $item Verify $sequence 'HPC10002' }
        $item.Generation.Id = 'c'*32
        Expect-Failure 'restart context' { Invoke-StepTest $item Verify }
        $item.Generation.Id = 'b'*32
        $pendingBytes = [IO.File]::ReadAllBytes($pending)
        $pendingItem = Read-HpcJson $pending
        $pendingItem.SequenceId = @($sequence)
        [IO.File]::WriteAllText($pending, ($pendingItem | ConvertTo-Json -Depth 8))
        Expect-Failure 'restart context' { Invoke-StepTest $item Verify }
        $pendingItem.SequenceId = if ($action -eq 'Setup') { $sequence } else { 'Direct' }
        $pendingItem.BeforeBoot = 0
        [IO.File]::WriteAllText($pending, ($pendingItem | ConvertTo-Json -Depth 8))
        Expect-Failure 'reboot|restart' { Invoke-StepTest $item Verify }
        [IO.File]::WriteAllBytes($pending,$pendingBytes)
        $sim.Code = 0
        Invoke-StepTest $item Verify
        $receipt = Confirm-Proof $item
        if ($receipt.Code -ne $expectedCode -or $receipt.BeforeBoot -ne $initialBoot -or $receipt.Boot -ne $sim.Boot) {
            throw 'Incorrect restart evidence'
        }
        Expect-Failure 'Existing receipt' { Invoke-StepTest $item Verify }
        Expect-Failure 'Existing receipt' { Invoke-StepTest $item }
        # A missing share receipt must not defeat the independent local claim.
        [IO.File]::Delete($proof)
        Expect-Failure 'already exists|CreateNew|Open' { Invoke-StepTest $item Verify }
        [IO.File]::Delete((Join-Path $stateDir "$($item.Id).Verify"))
        Expect-Failure 'Local evidence' { Invoke-StepTest $item Verify }
        if ($sim.Workers -ne $initialWorkers+2) { throw 'Duplicate worker after replay' }
    }
    'PASS setup and switch execution, reboot, context, replay and provider receipt contract'

    Expect-Failure 'Missing or invalid JSON file' { Invoke-StepTest (New-Order Switch) Verify }
    $sim.Machine = $true
    $item = New-Order Check
    Expect-Failure 'Invalid local result' { Invoke-StepTest $item }
    $sim.Machine = $false
    Expect-Failure 'already exists|CreateNew|Open' { Invoke-StepTest $item }
    $sim.Machine = 'False'
    Expect-Failure 'Invalid local result' { Invoke-StepTest (New-Order Check) }
    $sim.Machine = $false
    $sim.Code = '0'
    Expect-Failure 'Invalid local result' { Invoke-StepTest (New-Order Check) }
    $sim.Code = 3010
    Expect-Failure 'Invalid local result' { Invoke-StepTest (New-Order Switch) }
    $sim.Code = 0
    $sim.RebootDuringWork = $true
    Expect-Failure 'Invalid local result' { Invoke-StepTest (New-Order Check) }
    $sim.RebootDuringWork = $false
    $jobNumber = 100
    $sim.Jobs = @(foreach ($member in $profile.Computes) {
        $task = [pscustomobject]@{Node=$member; Identity=$profile.JobUser; ExitCode=0; Input=$null; Result=$null}
        [pscustomobject]@{Id=$jobNumber; Tasks=@($task)}
        $jobNumber++
    })
    $item = New-Order Job
    Invoke-StepTest $item
    $null = Confirm-Proof $item
    $sim.Jobs = @([pscustomobject]@{ConnectionString='dummy'})
    Expect-Failure 'Unsafe evidence' { Invoke-StepTest (New-Order Job) }
    "PASS $($sim.Rejections) rejected cases, including wrong account, unexpected restart and sensitive evidence"
} finally {
    $env:COMPUTERNAME = $savedComputer
    [IO.Directory]::Delete($temporary,$true)
}
