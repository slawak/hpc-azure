# Contract tests for the separate interactive kit. No Windows account or scheduler.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../Common.ps1"
. "$PSScriptRoot/../Client/Access.ps1"

function Check($Value,$Label) { if (!$Value) { throw "FAIL $Label" } }
function Reject([scriptblock]$Test,$Pattern) {
    try { $null = & $Test } catch {
        if ($_.Exception.Message -like $Pattern) { return }
        throw
    }
    throw "Accepted an invalid case: $Pattern"
}

# Exercise the signed-kit entry point up to its independent profile check.
# The fixture uses source text, no signature substitute and no HPC commands.
& {
    $folder = [IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))))
    try {
        $kit = $folder.FullName
        $null = [IO.Directory]::CreateDirectory("$kit/Client")
        $files = @(foreach ($name in 'Common.ps1','Client/Test-ClientAccess.ps1','Client/Profile.ps1',
            'Client/Install.ps1','Client/Access.ps1','Client.json') {
            $source = if ($name -eq 'Client.json') { 'examples/Client.json' } else { $name }
            [IO.File]::Copy("$PSScriptRoot/../$source","$kit/$name")
            @{Path=$name; Hash=(Get-HpcDigest "$kit/$name")}
        })
        $path = "$kit/Manifest.json"
        Write-HpcOnce $path @{Id='1'*32; Kind='UserCheck'; Files=$files}
        $entry = "$kit/Client/Test-ClientAccess.ps1"
        $options = @{Account='TEST\submit'; KitSha256=(Get-HpcDigest $path); ProfileSha256='0'*64}
        Reject { & $entry @options } '*independently approved client profile*'
        [IO.File]::WriteAllText("$kit/Client/Access.ps1","throw 'Executed unverified client script.'")
        Reject { & $entry @options } 'Modified Client/Access.ps1*'
        [IO.File]::WriteAllText("$kit/Common.ps1","throw 'Executed unverified helper.'")
        Reject { & $entry @options } 'Invalid user kit or helper digest*'
        $options.KitSha256 = 'f'*64
        Reject { & $entry @options } 'Unapproved user kit*'
        'PASS UserCheck validates approved manifest and helper before loading code, then checks every kit file.'
    } finally { $folder.Delete($true) }
}

$cluster = [pscustomobject]@{
    Client='DESK1'; Head='MASTER'; NetBios='TEST'; Domain='test.example'; SqlServer='db.test.example'
}
$user = 'TEST\submit'
$denied = 'TEST\noaccess'
$key = ConvertTo-SecureString ([guid]::NewGuid().ToString()) -AsPlainText -Force
$cred = [pscredential]::new($user,$key)
$badCred = [pscredential]::new($denied,$key)
$mock = @{jobs=@(); tasks=@(); count=0; connects=0; fault=''; actor=$user; empty=$false}
$dir = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
function Get-HpcClientProbeDirectory { $dir }
function Confirm-HpcClientConnection([string]$Head) {
    Check ($Head -eq 'MASTER') 'wrong COM endpoint'
    $mock.connects++
}
function Get-HpcJob {
    [CmdletBinding()]param($Scheduler,$Owner,$Name,$State,$Id)
    Check ($Scheduler -eq 'MASTER') 'wrong scheduler'
    if ($Id) { return $mock.jobs }
    Check ($Owner -eq $user -and $State -eq 'All') 'unbounded job query'
    if ($mock.empty) {
        $errorRecord = [Management.Automation.ErrorRecord]::new(
            [Exception]::new('Cannot find any job.'),'HPCNoJob','ObjectNotFound',$null)
        $PSCmdlet.ThrowTerminatingError($errorRecord)
    }
    if ($mock.fault -eq 'tls') { throw 'TLS connection failed' }
    $mock.jobs | Where-Object { !$Name -or $_.Name -ceq $Name }
}
function Get-HpcTask($Scheduler,$JobId) {
    Check ($Scheduler -eq 'MASTER' -and $JobId -eq $mock.jobs[0].Id) 'wrong task filter'
    $mock.tasks
}
Add-Type -TypeDefinition @'
namespace Microsoft.Hpc.Scheduler.Properties {
    public class SchedulerException : System.Exception {
        public int Code { get; set; }
        public SchedulerException(int code) { Code = code; }
    }
}
'@
function New-HpcJob($Scheduler,$Name,$TemplateName,$NumNodes,$RequestedNodes,$RunTime,$TaskExecutionFailureRetryLimit) {
    Check ($Scheduler -eq 'MASTER' -and $TemplateName -eq 'Default' -and $RunTime -eq '0:5:0' -and
        $Name -cmatch '^HpcClient-[a-f0-9]{32}\z' -and $TaskExecutionFailureRetryLimit -eq 0) 'unexpected job options'
    if ($mock.fault -eq 'timeout') { throw 'Timeout.' }
    if ($mock.fault -eq 'ambiguous') { throw 'You may not be authorized or the scheduler is unavailable.' }
    if ($mock.fault -eq 'local') { throw [UnauthorizedAccessException]::new('Permission denied.') }
    if ($mock.fault -eq 'other') { throw [Microsoft.Hpc.Scheduler.Properties.SchedulerException]::new(1) }
    if ($mock.fault -eq 'create') { throw [Microsoft.Hpc.Scheduler.Properties.SchedulerException]::new(-2147220981) }
    $mock.count++
    $mock.tasks=@()
    $mock.jobs=@([pscustomobject]@{
        Id=$mock.count; Owner=$mock.actor; RunAsUser=$mock.actor; State='Configuring'; SubmitTime=[datetime]::UtcNow
        Name=$Name; Template=$TemplateName; RequestedNodes=$RequestedNodes; NumNodes=$NumNodes
        RequeueCount=0; AutoRequeueCount=0
    })
    $mock.jobs[0]
}
function Add-HpcTask($Scheduler,$NumNodes,$Job,$RequiredNodes,$CommandLine,$Rerunnable,[switch]$Parametric,$Start,$End,$Increment) {
    Check ($Scheduler -eq 'MASTER' -and $NumNodes -eq '1' -and $Rerunnable -eq $false) 'task options'
    if ($mock.actor -eq $denied) { Check ($CommandLine -eq 'hostname.exe') 'negative test command'; return }
    Check ($RequiredNodes -eq $Job.RequestedNodes -and $CommandLine.Contains("'$($Job.Name)-$($script:probe.Scenario)'")) 'bad probe'
    if ($Parametric) {
        Check ($Start -eq 1 -and $End -eq 32 -and $Increment -eq 1 -and $CommandLine.Contains('$i=*;')) 'sweep options'
        $mock.tasks += @{JobId=$Job.Id; Output=''; State='Finished'}
        $inputs = $Start..$End
    } else {
        $inputs = @($mock.tasks.Count + 1)
        Check ($CommandLine.Contains('$i='+$inputs[0]+';')) 'input sequence'
    }
    foreach ($i in $inputs) {
        $node = if ($RequiredNodes) { $RequiredNodes } elseif ($i % 2 -eq 1) { 'W1' } else { 'W2' }
        $mock.tasks += @{
            JobId=$Job.Id; State='Finished'; AllocatedNodes=$node; ExitCode=0
            Output=($node,$mock.actor,$i,($i*$i),"$($Job.Name)-$($script:probe.Scenario)" -join [Environment]::NewLine)
            RequeueCount=0; AutoRequeueCount=0; ExecutionFailureRetryCount=0
        }
    }
}
function Submit-HpcJob($Scheduler,$Job,$Credential) {
    Check ($Scheduler -eq 'MASTER' -and $Credential.UserName -eq $mock.actor -and
        $Credential.Password -eq $key) 'wrong job credential'
    if ($mock.fault -eq 'template') { throw [Microsoft.Hpc.Scheduler.Properties.SchedulerException]::new(-2147220967) }
    $Job.State = 'Finished'
    if ($mock.fault -eq 'lost') { throw 'Response lost.' }
}
function New-Token { [guid]::NewGuid().ToString('N') }

try {
    $ordinary = @('"Authenticated Users","Well-known group","S-1-5-11","Enabled group"')
    $filtered = $ordinary + @('"Administrators","Alias","S-1-5-32-544","Deny only"')
    Assert-HpcClientTokenGroups $ordinary 0
    Reject { Assert-HpcClientTokenGroups $filtered 0 } '*ordinary authenticated*'
    Reject { Assert-HpcClientTokenGroups $ordinary 1 } '*ordinary authenticated*'
    Reject { Assert-HpcClientTokenGroups @() 0 } '*ordinary authenticated*'
    $argsRead = @{Profile=$cluster; Account=$user; Mode='Connect'}
    Check ((Invoke-HpcClientProbe @argsRead).JobCount -eq 0) 'empty queue'
    $mock.empty=$true
    Check ((Invoke-HpcClientProbe @argsRead).Outcome -eq 'Connected') '8364 empty queue exception'
    Check ($mock.connects -eq 2) 'second read-only connection missing'
    $mock.empty=$false
    $mock.fault='tls'
    Reject { Invoke-HpcClientProbe @argsRead } '*TLS connection*'
    Reject { Invoke-HpcClientProbe @argsRead -Token (New-Token) } '*Unexpected connection*'
    $mock.fault=''
    $probe = @{Profile=$cluster; Account=$user; Scenario='Automatic'; Computes=@('W1','W2'); Token=New-Token}
    Reject { Invoke-HpcClientProbe @probe -Mode Submit -Credential $badCred } '*current domain account*'
    Reject { Invoke-HpcClientProbe @probe -Mode Submit -Target W1 -Credential $cred } '*Pinned*'
    $probe.Token = "';echo"
    Reject { Invoke-HpcClientProbe @probe -Mode Submit -Credential $cred } '*correlation*'
    Reject { Get-HpcClientTaskCount $cluster Pinned W1,W1 W1 } '*inventory*'
    Reject { Get-HpcClientTaskCount $cluster Pinned W1,MASTER W1 } '*Invalid compute*'
    Reject { Get-HpcClientTaskCount $cluster Pinned W1,W2 W3 } '*Pinned*'
    Check ($mock.count -eq 0) 'unexpected submission'

    foreach ($scenario in 'Pinned','Pinned','Automatic','Multi','Sweep') {
        $probe.Token=New-Token
        $probe.Scenario=$scenario
        if ($scenario -eq 'Pinned') { $probe.Target=$probe.Computes[$mock.count] }
        else { $null=$probe.Remove('Target') }
        $report=Invoke-HpcClientProbe @probe -Mode Submit -Credential $cred
        $count=@{Pinned=1;Automatic=1;Multi=8;Sweep=32}[$scenario]
        Check ($report.Tasks.Count -eq $count -and $report.JobId -eq $mock.count -and
            $report.Tasks[-1].Result -eq ($count*$count)) 'workload failed'
        if ($scenario -eq 'Pinned') { Check ($report.Tasks[0].Node -eq $probe.Target) 'pinned target' }
        $byId=Get-HpcClientJobReport @probe -ExpectedId $report.JobId
        Check (($report | ConvertTo-Json -Depth 5) -ceq ($byId | ConvertTo-Json -Depth 5)) 'head audit mismatch'
        Reject { Get-HpcClientJobReport @probe -ExpectedId ($report.JobId+1) } '*ambiguous*'
        Reject { Invoke-HpcClientProbe @probe -Mode Submit -Credential $cred } '*already exists*'
    }
    $task=$mock.tasks[-1]
    foreach ($bad in @(@{ExitCode=1},@{JobId=1},@{AllocatedNodes='MASTER'},@{RequeueCount=1},
        @{Output=$task.Output.Replace('1024','1023')},@{Output=$task.Output.Replace($probe.Token,'old')})) {
        $mock.tasks[-1]=$task.Clone()
        foreach ($k in $bad.Keys) { $mock.tasks[-1][$k]=$bad[$k] }
        Reject { Invoke-HpcClientProbe @probe -Mode ReadJob } 'Invalid*'
    }
    $mock.tasks[-1]=$task
    $mock.jobs[0].Owner=$denied
    Reject { Invoke-HpcClientProbe @probe -Mode ReadJob } '*execution account*'
    $mock.jobs[0].Owner=$user
    $mock.jobs += $mock.jobs[0]
    Reject { Invoke-HpcClientProbe @probe -Mode ReadJob } '*ambiguous*'

    $probe.Token=New-Token
    $probe.Scenario='Automatic'
    $mock.fault='lost'
    Reject { Invoke-HpcClientProbe @probe -Mode Submit -Credential $cred } '*Unconfirmed Submit*'
    Check ((Invoke-HpcClientProbe @probe -Mode ReadJob).JobId -eq 6 -and $mock.count -eq 6) 'lost response recovery'
    $probe.Scenario='Pinned'
    Reject { Invoke-HpcClientProbe @probe -Mode ReadJob -Target W1 } '*Invalid task*'
    $probe.Scenario='Automatic'
    $mock.jobs=@()
    Reject { Invoke-HpcClientProbe @probe -Mode Submit -Credential $cred } '*already exists*'
    Check ($mock.count -eq 6) 'local replay marker ignored'

    $mock.actor=$denied
    $neg=@{Mode='ExpectDenied';Profile=$cluster;Account=$denied;Credential=$badCred}
    foreach ($mockError in 'ambiguous','local','timeout','other') {
        $mock.fault=$mockError
        Reject { Invoke-HpcClientProbe @neg -Token (New-Token) } '*Unconfirmed Create*'
    }
    foreach ($mockError in 'create','template') {
        $mock.fault=$mockError
        $result=Invoke-HpcClientProbe @neg -Token (New-Token)
        Check ($result.Outcome -eq 'DeniedPendingHeadReview' -and $result.SchedulerCode -in -2147220981,-2147220967) 'rejection type'
    }
    $mock.fault=''
    Reject { Invoke-HpcClientProbe @neg -Token (New-Token) } '*Negative account submitted*'
    'PASS client access: read-only connection, five scenarios, head readback, typed denial, replay and lost response (mock scheduler).'
} finally {
    if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force }
}
