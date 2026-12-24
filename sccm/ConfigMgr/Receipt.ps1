#requires -Version 5.1
# Validate a JSON receipt against the approved plan and the independent CM
# assignment. The caller must protect the evidence share and verify provider status.
function Assert-HpcReceiptShape {
    param($Record,[string[]]$Fields)
    if ($Record -isnot [pscustomobject]) { throw 'Expected a JSON object in receipt.' }
    $names = @($Record.PSObject.Properties | ForEach-Object Name)
    if ($names.Count -ne $Fields.Count -or @($names | Where-Object { $_ -cnotin $Fields }).Count) {
        throw 'Missing or unexpected fields in receipt.'
    }
}

# JSON numbers may materialize as Int32 or Int64. Never accept a string,
# floating point number, Boolean or array through PowerShell type coercion.
function Assert-HpcReceiptInteger {
    param($Value,[long]$Minimum=0,[long]$Maximum=[int]::MaxValue)
    if (($Value -isnot [int] -and $Value -isnot [long]) -or $Value -lt $Minimum -or $Value -gt $Maximum) {
        throw 'Invalid integer in receipt.'
    }
}

function Assert-HpcCommand($Command,$Step) {
    Assert-HpcReceiptShape $Command @('Id','Node','Revision','OrderSha256')
    foreach ($name in 'Id','Node','Revision','OrderSha256') {
        if ($Command.$name -isnot [string] -or $Command.$name -cne $Step.$name) { throw 'Mismatched command.' }
    }
}

function Assert-HpcReceiptJobs {
    param($Receipt,$Step,[hashtable]$JobIds)
    $action = $Step.Action
    $tasksPerJob = @{Job=1; Automatic=1; Multi=8; Sweep=32}[$action]
    $count = if ($action -eq 'Job') { $Step.Computes.Count } elseif ($tasksPerJob) { 1 } else { 0 }
    if ($Receipt.Jobs -isnot [array] -or $Receipt.Jobs.Count -ne $count) { throw 'Wrong job count.' }
    if (!$count) { return }

    # Validate the whole batch before registering IDs. A malformed last task
    # must leave all caller-owned state unchanged.
    $pending = @{}
    $targets = @{}
    foreach ($job in $Receipt.Jobs) {
        Assert-HpcReceiptShape $job @('Id','Tasks')
        Assert-HpcReceiptInteger $job.Id 1
        $id = [int]$job.Id
        if ($pending.ContainsKey($id) -or $JobIds.ContainsKey($id) -or
            $JobIds.ContainsKey([long]$id) -or $JobIds.ContainsKey([string]$id)) { throw 'Reused job ID.' }
        $pending[$id] = $Step.Id
        if ($job.Tasks -isnot [array] -or $job.Tasks.Count -ne $tasksPerJob) { throw 'Wrong task count.' }
        $numbers = @{}
        foreach ($task in $job.Tasks) {
            Assert-HpcReceiptShape $task @('Node','ExitCode','Identity','Input','Result')
            Assert-HpcReceiptInteger $task.ExitCode 0 0
            if ($task.Identity -isnot [string] -or $task.Identity -ine $Step.JobUser -or
                $task.Node -isnot [string] -or $task.Node -notin $Step.Computes) {
                throw 'Unexpected task account or machine.'
            }
            $targets[$task.Node] = $true
            if ($action -eq 'Job') {
                if ($null -ne $task.Input -or $null -ne $task.Result) { throw 'Unexpected targeted task payload.' }
                continue
            }
            Assert-HpcReceiptInteger $task.Input 1 $tasksPerJob
            Assert-HpcReceiptInteger $task.Result 1 ($tasksPerJob * $tasksPerJob)
            $number = [int]$task.Input
            if ($numbers.ContainsKey($number) -or $task.Result -ne ($number*$number)) {
                throw 'Duplicate input or invalid task result.'
            }
            $numbers[$number] = $true
        }
    }
    if (($action -eq 'Job' -and $targets.get_Count() -ne $count) -or
        ($tasksPerJob -gt 1 -and $targets.get_Count() -lt 2)) { throw 'Insufficient task placement coverage.' }
    foreach ($id in $pending.Keys) { $JobIds[$id] = $pending[$id] }
}

function Assert-HpcReceipt {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Receipt,
        [Parameter(Mandatory)]$Step,
        [Parameter(Mandatory)][string]$SequenceId,
        [Parameter(Mandatory)][string]$DeploymentId,
        [Parameter(Mandatory)][hashtable]$JobIds
    )
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    Assert-HpcReceiptShape $Receipt @(
        'Id','Node','Action','Revision','GenerationId','Thumbprint','LeafSha256',
        'SequenceId','DeploymentId','Code','BeforeBoot','Boot','Jobs','Databases','Machine','Version'
    )

    $onHead = @('SqlMachine','Configure','Join','Drain','Resume','Job','Automatic','Multi','Sweep')
    $onAny = @('Stage','Test','Setup','Switch','Check','Retire')
    $members = @($Step.Head) + @($Step.Computes)
    if ($Step.Computes -isnot [array] -or $Step.Computes.Count -lt 2 -or $Step.Computes.Count -gt 8 -or
        @($members | Sort-Object -Unique).Count -ne $members.Count -or
        $Step.Node -notin $members -or $Step.Action -cnotin ($onHead + $onAny) -or
        ($Step.Action -in $onHead -and $Step.Node -ne $Step.Head) -or
        $Step.Reboot -isnot [bool] -or $Step.Reboot -ne ($Step.Action -in 'Setup','Switch')) {
        throw 'Invalid planned action, inventory or reboot.'
    }

    $expected = @{
        Id=$Step.Id; Node=$Step.Node; Action=$Step.Action; Revision=$Step.Revision
        GenerationId=$Step.Generation.Id; Thumbprint=$Step.Generation.Thumbprint
        LeafSha256=$Step.Generation.LeafSha256; SequenceId=$SequenceId; DeploymentId=$DeploymentId
    }
    foreach ($key in $expected.Keys) {
        if ($Receipt.$key -isnot [string] -or $Receipt.$key -cne $expected[$key]) {
            throw "Unexpected receipt binding for $key."
        }
    }
    if ($Receipt.Id -cnotmatch '\A[0-9a-f]{32}\z' -or $Receipt.Revision -cnotmatch '\A[0-9a-f]{64}\z' -or
        $Receipt.GenerationId -cnotmatch '\A[0-9a-f]{32}\z' -or $Receipt.Thumbprint -notmatch '\A[0-9a-f]{40}\z' -or
        $Receipt.LeafSha256 -notmatch '\A[0-9a-f]{64}\z' -or (
        ($Step.Action -ceq 'Setup' -and ($SequenceId -cnotmatch '\A[A-Z0-9]{8}\z' -or $DeploymentId -cnotmatch '\A[A-Z0-9]{8}\z')) -or
        ($Step.Action -cne 'Setup' -and ($SequenceId -cne 'Direct' -or $DeploymentId -cne $Step.Id)))) { throw 'Invalid receipt identifiers.' }

    Assert-HpcReceiptInteger $Receipt.Code
    if ($Receipt.Code -ne 0 -and !($Step.Action -eq 'Setup' -and $Receipt.Code -eq 3010)) {
        throw 'Unapproved return code.'
    }
    Assert-HpcReceiptInteger $Receipt.BeforeBoot 1 ([datetime]::MaxValue.Ticks)
    Assert-HpcReceiptInteger $Receipt.Boot 1 ([datetime]::MaxValue.Ticks)
    if (($Step.Reboot -and $Receipt.Boot -le $Receipt.BeforeBoot) -or
        (!$Step.Reboot -and $Receipt.Boot -ne $Receipt.BeforeBoot)) { throw 'Unexpected boot evidence.' }

    $machine = $Step.Action -in 'Stage','Test','SqlMachine'
    $databases = if ($Step.Action -eq 'SqlMachine') { 7 } else { 0 }
    Assert-HpcReceiptInteger $Receipt.Databases $databases $databases
    if ($Receipt.Machine -isnot [bool] -or $Receipt.Machine -ne $machine) { throw 'Wrong execution context.' }
    if ($Step.Action -in 'Stage','Test') {
        if ($null -ne $Receipt.Version -and ($Receipt.Version -isnot [string] -or $Receipt.Version.Length)) {
            throw 'Unexpected HPC version before setup.'
        }
    } elseif ($Receipt.Version -isnot [string] -or $Receipt.Version -cne '6.3.8364.0') {
        throw 'Wrong HPC version.'
    }

    Assert-HpcReceiptJobs $Receipt $Step $JobIds
}
