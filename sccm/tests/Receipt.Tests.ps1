Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../ConfigMgr/Receipt.ps1')

function New-ReceiptCase([string]$Action,[int]$Size=2,[int]$FirstId=100) {
    $members = @(1..$Size | ForEach-Object { "worker$_" })
    $account = 'CORP\jobuser'
    $generation = [pscustomobject]@{ Id='a'*32; Thumbprint='B'*40; LeafSha256='c'*64 }
    $step = [pscustomobject]@{
        Id=[guid]::NewGuid().ToString('N'); Node='master'; Action=$Action
        Revision='e'*64; Reboot=($Action -in 'Setup','Switch'); Generation=$generation
        Head='master'; Computes=$members; JobUser=$account
    }
    $data = [pscustomobject]@{
        Id=$step.Id; Node=$step.Node; Action=$Action; Revision=$step.Revision
        GenerationId=$generation.Id; Thumbprint=$generation.Thumbprint; LeafSha256=$generation.LeafSha256
        SequenceId='PR100001'; DeploymentId='PR120001'; Code=0
        BeforeBoot=[datetime]::UtcNow.AddHours(-2).Ticks; Boot=0
        Jobs=@(); Databases=0; Machine=($Action -in 'Stage','Test','SqlMachine'); Version='6.3.8364.0'
    }
    if ($Action -ne 'Setup') { $data.SequenceId='Direct'; $data.DeploymentId=$step.Id }
    $data.Boot=$data.BeforeBoot
    if ($step.Reboot) { $data.Boot += [timespan]::TicksPerMinute }
    if ($Action -eq 'SqlMachine') { $data.Databases=7 }
    if ($Action -in 'Stage','Test') { $data.Version='' }
    if ($Action -eq 'Job') {
        foreach ($node in $members) {
            $task=[pscustomobject]@{ Node=$node; ExitCode=0; Identity=$account; Input=$null; Result=$null }
            $data.Jobs += [pscustomobject]@{ Id=$FirstId; Tasks=@($task) }
            $FirstId++
        }
    }
    if ($Action -in 'Automatic','Multi','Sweep') {
        $count=@{ Automatic=1; Multi=8; Sweep=32 }[$Action]
        $tasks=@(foreach ($i in 1..$count) {
            [pscustomobject]@{ Node=$members[$i%2]; ExitCode=0; Identity=$account.ToLowerInvariant(); Input=$i; Result=$i*$i }
        })
        $data.Jobs=@([pscustomobject]@{ Id=$FirstId; Tasks=$tasks })
    }
    # Round-trip real JSON so Int64 tick precision and one-element arrays matter.
    @{
        Receipt=($data | ConvertTo-Json -Depth 10 | ConvertFrom-Json)
        Step=$step; SequenceId=$data.SequenceId; DeploymentId=$data.DeploymentId; JobIds=@{}
    }
}

function Reject-Receipt([string]$Action,[scriptblock]$Mutate,[string]$Message) {
    $case=New-ReceiptCase $Action
    $r=$case.Receipt
    $s=$case.Step
    & $Mutate
    $before=$case.JobIds.Count
    try { Assert-HpcReceipt @case }
    catch {
        if ($case.JobIds.Count -ne $before) { throw 'Partial acceptance of invalid receipt.' }
        if ($_.Exception.Message -like $Message) { return }
        throw
    }
    throw "Accepted malformed receipt $Action - $Message"
}

$actions='Stage','Test','Setup','Switch','Check','Retire','SqlMachine','Configure','Join','Drain','Resume','Job','Automatic','Multi','Sweep'
foreach ($size in 2,8) {
    $ids=@{}
    foreach ($action in $actions) {
        $case=New-ReceiptCase $action $size (100+$ids.Count)
        $case.JobIds=$ids
        if ($action -in 'Stage','Test','Setup','Switch','Check','Retire') {
            $case.Step.Node=$case.Receipt.Node='worker1'
        }
        if (@(Assert-HpcReceipt @case).Count) { throw 'Unexpected validation output.' }
    }
    if ($ids.Count -ne ($size+3) -or $ids[100+$size+2] -ne $case.Step.Id) { throw 'Bad job ledger.' }
    "PASS 1+$size offline receipts for every action and JSON roundtrip."
}
$case=New-ReceiptCase Setup
$case.Receipt.Code=3010
Assert-HpcReceipt @case

foreach ($key in 'Id','Node','Action','Revision','GenerationId','Thumbprint','LeafSha256','SequenceId','DeploymentId') {
    Reject-Receipt Stage { $r.$key='wrong' } "*binding for $key*"
}
Reject-Receipt Switch {
    $case.SequenceId=$r.SequenceId='PR100001'
    $case.DeploymentId=$r.DeploymentId='PR120001'
} '*identifiers*'
Reject-Receipt Setup { $r.PSObject.Properties.Remove('Version') } '*unexpected fields*'
Reject-Receipt Setup { $r | Add-Member -NotePropertyName Secret -NotePropertyValue 'test' } '*unexpected fields*'
Reject-Receipt Setup { $s.Id=$r.Id='B'*32 } '*identifiers*'
Reject-Receipt Stage { $r.Revision=@($s.Revision) } '*binding*'
Reject-Receipt Join { $s.Node=$r.Node='worker1' } '*planned*'
Reject-Receipt SqlMachine { $s.Node=$r.Node='worker2' } '*planned*'
Reject-Receipt Stage { $s.Node=$r.Node='external' } '*planned*'
Reject-Receipt Setup { $s.Reboot=$false } '*planned*'
Reject-Receipt Setup { $r.Boot=$r.BeforeBoot } '*boot*'
Reject-Receipt Switch { $r.Boot=$r.BeforeBoot-1 } '*boot*'
Reject-Receipt Configure { $r.Boot++ } '*boot*'
Reject-Receipt Configure { $r.Boot=[double]$r.BeforeBoot } '*integer*'
Reject-Receipt Check { $r.BeforeBoot=$r.Boot=0 } '*integer*'
Reject-Receipt Check { $r.Code=$false } '*integer*'
Reject-Receipt Setup { $r.Code=1 } '*return code*'
Reject-Receipt Switch { $r.Code=3010 } '*return code*'
Reject-Receipt SqlMachine { $r.Databases=6 } '*integer*'
Reject-Receipt Test { $r.Databases=7 } '*integer*'
Reject-Receipt SqlMachine { $r.Machine=$false } '*context*'
Reject-Receipt Configure { $r.Machine='false' } '*context*'
Reject-Receipt Setup { $r.Version='6.3.8363.0' } '*version*'
Reject-Receipt Test { $r.Version='6.3.8364.0' } '*version*'
Reject-Receipt Resume { $r.Jobs=@([pscustomobject]@{}) } '*job count*'
Reject-Receipt Automatic { $r.Jobs=$r.Jobs[0] } '*job count*'
Reject-Receipt Job { $r.Jobs[1].Id=$r.Jobs[0].Id } '*reused*'
Reject-Receipt Job { $case.JobIds[[long]101]='prior' } '*reused*'
Reject-Receipt Automatic { $case.JobIds['100']='prior' } '*reused*'
Reject-Receipt Sweep { $case.JobIds[100]='prior' } '*reused*'
Reject-Receipt Job { $r.Jobs[0].Id=0 } '*integer*'
Reject-Receipt Job { $r.Jobs[0].Id='100' } '*integer*'
Reject-Receipt Job { $r.Jobs[1].Tasks[0].Node='worker1' } '*coverage*'
Reject-Receipt Job { $r.Jobs[1].Tasks[0].Result=0 } '*payload*'
Reject-Receipt Multi { $r.Jobs[0].Tasks[0].Identity='CORP\setup' } '*account*'
Reject-Receipt Automatic { $r.Jobs[0].Tasks[0].Node='master' } '*machine*'
Reject-Receipt Sweep { $r.Jobs[0].Tasks[31].ExitCode=$null } '*integer*'
Reject-Receipt Sweep { $r.Jobs[0].Tasks[31].ExitCode=1 } '*integer*'
Reject-Receipt Sweep { $r.Jobs[0].Tasks=$r.Jobs[0].Tasks[0..30] } '*task count*'
Reject-Receipt Multi { $r.Jobs[0].Tasks[1]=$r.Jobs[0].Tasks[0] } '*duplicate input*'
Reject-Receipt Sweep { $r.Jobs[0].Tasks[-1].Result=1023 } '*invalid task result*'
Reject-Receipt Multi { foreach ($task in $r.Jobs[0].Tasks) { $task.Node='worker2' } } '*coverage*'
'PASS rejected malformed, unexpected, stale, untrusted or incomplete evidence without partial job registration.'

# Integrate the runtime's real Execute/Verify evidence format with the
# controller. Simulate all endpoint I/O, operations and reboots in memory.
& {
    . (Join-Path $PSScriptRoot '../Operations/Runtime.ps1')
    $store=@{}
    function Write-HpcOnce($Path,$Value) {
        if ($store.ContainsKey($Path)) { throw 'Duplicate mock evidence key.' }
        $store[$Path]=ConvertTo-Json -InputObject $Value -Depth 20 -Compress
    }
    function Send-HpcReceipt($LocalPath,$Proof) { $store[$Proof]=$store[$LocalPath] }
    function Read-HpcJson($Path) { ConvertFrom-Json -InputObject $store[$Path] }
    function Get-HpcBoot { return $clock }
    function Invoke-HpcSystemAction($Cluster,$Order,$Root) {
        [pscustomobject]@{Code=0; Machine=$true; Jobs=@(); Databases=$case.Receipt.Databases}
    }
    function Invoke-HpcWorker($Cluster,$Order,$Phase,$Content,$Operations,$Root) {
        $code=if ($Order.Action -eq 'Setup' -and $Phase -eq 'Execute') { 3010 } else { 0 }
        [pscustomobject]@{Code=$code; Machine=$false; Jobs=$case.Receipt.Jobs; Databases=0}
    }
    $cluster=[pscustomobject]@{Exchange='simulated'}
    $ledger=@{}
    $clock=[datetime]::UtcNow.AddDays(-1).Ticks
    foreach ($action in $actions) {
        $case=New-ReceiptCase $action 8 (100+$ledger.Count)
        $step=$case.Step
        $key=[IO.Path]::Combine($cluster.Exchange,'Evidence',$step.Node,"$($step.Id).json")
        Invoke-HpcOperation $cluster $step simulatedroot content ops $case.SequenceId $case.DeploymentId Execute
        if ($step.Reboot) {
            if ($store.ContainsKey($key)) { throw 'Premature evidence before reboot.' }
            $clock += [timespan]::TicksPerMinute
            Invoke-HpcOperation $cluster $step simulatedroot content ops $case.SequenceId $case.DeploymentId Verify
        }
        $case.Receipt=Read-HpcJson $key
        if ($action -eq 'Setup' -and $case.Receipt.Code -ne 3010) { throw 'Lost installer restart code.' }
        $case.JobIds=$ledger
        Assert-HpcReceipt @case
    }
    if ($ledger.Count -ne 11) { throw 'Wrong number of jobs in integrated evidence.' }
    'PASS runtime Execute/Verify to controller, 1+8, mocked boot, storage and worker results.'
}
