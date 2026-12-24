# HPC Pack 6.3.8364 public cmdlet interfaces, no Windows or cluster needed.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../src/guest/Cluster.ps1"
. "$PSScriptRoot/../src/guest/ClientJobs.ps1"

function Assert-Job($Condition,$Case) { if (!$Condition) { throw "FAIL $Case" } }
function Assert-Rejected([scriptblock]$Test,$Pattern) {
    try { $null = & $Test } catch {
        if ($_.Exception.Message -like $Pattern) { return }
        throw
    }
    throw "Expected rejection matching $Pattern."
}
$script:submit = 'HPCLAB\hpcsubmit09'
$script:deny = 'HPCLAB\hpcdeny09'
$cfg = @{submitSid='S-1-5-21-1-2-3-1200';denySid='S-1-5-21-1-2-3-1201';jobId=0}
$secret = @{job_password=(ConvertTo-SecureString ([guid]::NewGuid().ToString()) -AsPlainText -Force)}
$mock = @{
    principal='';members=@();groups=@();cacheDisabled=$true;healthy=$true;templateSid='S-1-5-11'
    calls=0;created=0;submitted=0;denial='';jobs=@();tasks=@()
}
function Invoke-Probe($Action) {
    $cfg.action = $Action
    if ($Action -in 'ClientRole','ClientAudit','ClientRemove') {
        $env:COMPUTERNAME = 'HN01'
        $mock.principal = 'HPCLAB\hpcsetup'
    } else {
        $env:COMPUTERNAME = 'CL01'
        $mock.principal = if ($Action -eq 'ClientReject') { $script:deny } else { $script:submit }
    }
    Invoke-ClientJobs $cfg $secret
}
function Get-GuestIdentity { $mock.principal }
function Import-LabHpcCommands { Assert-Job ($env:COMPUTERNAME -eq 'HN01') 'admin module loaded on client' }
function Assert-ClientUtilities { Assert-Job ($env:COMPUTERNAME -eq 'CL01') 'missing client installation' }
function Test-LabMembers($Config,$State) { $mock.healthy -and $State -eq 'Online' }
function Test-LabJobCacheDisabled { $mock.cacheDisabled }
function Get-HpcJobTemplate($Scheduler,$Name) { @{Name=$Name} }
function Get-ClientTemplateDescriptor {
    @{Owner=$null;DiscretionaryAcl=@(@{AceQualifier='AccessAllowed';SecurityIdentifier=@{Value=$mock.templateSid}})}
}
function Get-ClientMemberSid($Name) {
    if ($Name -eq $script:submit) { return 'S-1-5-21-1-2-3-1200' }
    if ($Name -eq $script:deny) { return 'S-1-5-21-1-2-3-1201' }
    $Name
}
function Get-ClientGroupSids($Sid) { $mock.groups }
function Get-HpcMember($Scheduler) { $mock.members }
function Add-HpcMember($Scheduler,$Name,$Role) {
    Assert-Job ($Scheduler -eq 'HN01' -and $Name -eq $script:submit -and $Role -eq 'User') 'wrong grant'
    $mock.members += @{Name=$Name;Role=$Role}
}
function Remove-HpcMember($Scheduler,$Name,$Role,$Confirm) {
    Assert-Job ($Scheduler -eq 'HN01' -and $Name -eq $script:submit -and $Role -eq 'User' -and !$Confirm) 'wrong removal'
    $mock.members = @($mock.members | Where-Object Name -ne $Name)
}
function Get-HpcJob($Scheduler,$Name,$Owner,$State,$Id) {
    Assert-Job ($Scheduler -eq 'HN01') 'explicit endpoint'
    if ($cfg.action -eq 'ClientRole') {
        Assert-Job (!$Name -and !$Owner -and !$Id -and $State -eq 'All') 'unfiltered rotation gate'
        return $mock.jobs
    }
    if ($Name) {
        Assert-Job ($Owner -eq $script:submit -and $State -eq 'All' -and $Name -ceq $cfg.jobName) 'reconciliation filters'
    } else { Assert-Job ($Id -eq $mock.jobs[0].Id) 'read by ID' }
    $mock.jobs
}
function Get-HpcTask($Scheduler,$JobId) {
    Assert-Job ($Scheduler -eq 'HN01' -and $JobId -eq $mock.jobs[0].Id) 'task filter'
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
    Assert-Job ($Scheduler -eq 'HN01' -and $TemplateName -eq 'Default' -and $RunTime -eq '0:5:0' -and
        $Name -ceq $cfg.jobName -and $TaskExecutionFailureRetryLimit -eq 0) 'job options'
    if ($mock.denial -eq 'timeout') { throw 'Timeout' }
    if ($mock.denial -eq 'generic') { throw [UnauthorizedAccessException]::new('Access denied') }
    if ($mock.denial -eq 'unknown') { throw [Microsoft.Hpc.Scheduler.Properties.SchedulerException]::new(1) }
    if ($mock.denial -eq 'create') { throw [Microsoft.Hpc.Scheduler.Properties.SchedulerException]::new(-2147220981) }
    $mock.created++
    $mock.jobs = @(@{
        Name=$Name;Owner=$mock.principal;RunAsUser=$mock.principal;Template=$TemplateName;Id=$mock.created
        State='Configuring';SubmitTime=[datetime]::UtcNow;RequeueCount=0;AutoRequeueCount=0
        RequestedNodes=$RequestedNodes;NumNodes=$NumNodes
    })
    $mock.jobs[0]
}
function Add-HpcTask {
    param($Scheduler,$Job,$NumNodes,$RequiredNodes,$CommandLine,$Rerunnable,[switch]$Parametric,$Start,$End,$Increment)
    Assert-Job ($Scheduler -eq 'HN01' -and $NumNodes -eq '1' -and $Rerunnable -eq $false) 'task options'
    if ($mock.principal -eq $script:deny) { Assert-Job ($CommandLine -eq 'hostname.exe') 'denied payload'; return }
    $pin = @{Pin1='CN01';Pin2='CN02'}[$cfg.mode]
    Assert-Job ($RequiredNodes -eq $pin -and $Job.RequestedNodes -eq $pin) 'placement'
    Assert-Job ($CommandLine.Contains("'$($cfg.jobName)'") -and $CommandLine.Contains('hostname.exe; whoami.exe')) 'probe'
    $mock.calls++
    if ($Parametric) {
        Assert-Job ($cfg.mode -eq 'Sweep' -and $Start -eq 1 -and $End -eq 32 -and $Increment -eq 1 -and
            $CommandLine.Contains('$i=*;')) 'sweep parameters'
        $mock.tasks += @{JobId=$Job.Id;State='Finished';Output=''}
        $indices = $Start..$End
    } else {
        Assert-Job ($CommandLine.Contains('$i='+$mock.calls+';')) 'probe input'
        $indices = @($mock.calls)
    }
    foreach ($i in $indices) {
        $node = if ($pin) { $pin } elseif ($i % 2) { 'CN01' } else { 'CN02' }
        $mock.tasks += @{
            JobId=$Job.Id;State='Finished';AllocatedNodes=$node;ExitCode=0
            Output=("$node","hpclab\hpcsubmit09",$i,($i*$i),$Job.Name -join "`r`n")
            RequeueCount=0;AutoRequeueCount=0;ExecutionFailureRetryCount=0
        }
    }
}
function Submit-HpcJob($Scheduler,$Job,$Credential) {
    Assert-Job ($Scheduler -eq 'HN01' -and $Credential -is [pscredential] -and
        $Credential.UserName -eq $mock.principal -and $Credential.Password -eq $secret.job_password) 'explicit credential'
    if ($mock.denial -eq 'template') { throw [Microsoft.Hpc.Scheduler.Properties.SchedulerException]::new(-2147220967) }
    $mock.submitted++
    $Job.State = 'Finished'
}

$mock.cacheDisabled = $false
Assert-Rejected { Invoke-Probe ClientRole } '*cache enabled*'
$mock.cacheDisabled = $true
$mock.healthy = $false
Assert-Rejected { Invoke-Probe ClientRole } '*cluster*'
$mock.healthy = $true
$mock.templateSid = $cfg.denySid
Assert-Rejected { Invoke-Probe ClientRole } '*template grant*'
$mock.templateSid = 'S-1-5-11'
foreach ($unfinished in 'Configuring','Submitted','Validating','ExternalValidation','Queued','Running','Finishing','Canceling','Unknown') {
    $mock.jobs = @(@{State=$unfinished})
    Assert-Rejected { Invoke-Probe ClientRole } '*Unfinished scheduler job*'
}
$mock.jobs = @(@{State='Finished'},@{State='Failed'},@{State='Canceled'})
$mock.members = @(@{Name='Domain Users';Role='User'})
$mock.groups = @('Domain Users')
Assert-Rejected { Invoke-Probe ClientRole } '*inherited*'
$mock.members = @(@{Name=$script:deny;Role='User'})
Assert-Rejected { Invoke-Probe ClientRole } '*negative account*'
$mock.members = @(@{Name=$script:submit;Role='Administrator'})
Assert-Rejected { Invoke-Probe ClientRole } '*Unexpected client role*'
$mock.members = @()
$cfg.submitSid += '0'
Assert-Rejected { Invoke-Probe ClientRole } '*identity*'
$cfg.submitSid = Get-ClientMemberSid $script:submit
$null = Invoke-Probe ClientRole
Assert-Job ((Invoke-Probe ClientRole).ready -and $mock.members.Count -eq 1) 'idempotent user grant'
$env:COMPUTERNAME = 'CL01'
Assert-Rejected { Invoke-ClientJobs $cfg $secret } '*HN01 administrator*'

$cfg.jobName = 'run09-v1-Deny-' + [guid]::NewGuid().ToString('N')
foreach ($mockError in 'unknown','timeout','generic') {
    $mock.denial = $mockError
    Assert-Rejected { Invoke-Probe ClientReject } '*Unconfirmed scheduler*'
}
$mock.denial = 'create'
Assert-Job ((Invoke-Probe ClientReject).stage -eq 'Create') 'create denied'
$mock.denial = 'template'
Assert-Job ((Invoke-Probe ClientReject).stage -eq 'Submit') 'submission denied'
$mock.denial = ''
Assert-Rejected { Invoke-Probe ClientReject } '*Unauthorized account submitted*'
$cfg.jobName = "run09-v1-';hostname"
Assert-Rejected { Invoke-Probe ClientSubmit } '*correlation*'

foreach ($mode in 'Pin1','Pin2','Automatic','Multi','Sweep') {
    $cfg.mode = $mode
    $cfg.jobName = "run09-v1-$mode-" + [guid]::NewGuid().ToString('N')
    $mock.jobs = @(); $mock.tasks = @(); $mock.calls = 0
    $issued = Invoke-Probe ClientSubmit
    $job = $mock.jobs[0]
    $count = @{Pin1=1;Pin2=1;Automatic=1;Multi=8;Sweep=32}[$mode]
    Assert-Job ($issued.ready -and $issued.jobId -eq $job.Id -and $job.NumNodes -eq (1+[int]($count -gt 1))) 'submission'
    Assert-Rejected { Invoke-Probe ClientSubmit } '*Existing job*'
    $cfg.jobId = 0
    $read = Invoke-Probe ClientRead
    $cfg.jobId = $job.Id
    $audit = Invoke-Probe ClientAudit
    $json = $read | ConvertTo-Json -Compress
    Assert-Job ($json.Length -lt 1900 -and $json -ceq ($audit | ConvertTo-Json -Compress) -and
        $read.rows.Count -eq $count -and $read.submittedUnix -gt 0) 'independent scheduler readback'
    $node = if ($mode -eq 'Pin2' -or $count -gt 1) { 'CN02' } else { 'CN01' }
    Assert-Job ($read.rows[-1] -ceq "$count,$node,$($count*$count)") 'wire format'
}
Assert-Job ($mock.created -eq 7 -and $mock.submitted -eq 6) 'no replay'
$cfg.jobId++
Assert-Rejected { Invoke-Probe ClientRead } '*unexpected scheduler job ID*'
$cfg.jobId = $job.Id
$mock.jobs += $job
Assert-Rejected { Invoke-Probe ClientRead } '*duplicate job*'
$mock.jobs = @($job)
$job.State = 'Configuring'
Assert-Rejected { Invoke-Probe ClientRead } '*Unconfirmed job*'
foreach ($bad in @(@{State='Failed'},@{Owner=$script:deny},@{RunAsUser=$script:deny},@{Template='X'},@{RequeueCount=1})) {
    $job.State = 'Finished'
    $mock.jobs = @($job.Clone())
    foreach ($key in $bad.Keys) { $mock.jobs[0][$key] = $bad[$key] }
    Assert-Rejected { Invoke-Probe ClientAudit } '*Unexpected client job*'
}
$mock.jobs = @($job)
$task = $mock.tasks[1]
foreach ($bad in @(@{JobId=0},@{ExitCode=1},@{AutoRequeueCount=1},@{AllocatedNodes='CN02'},
    @{Output=$task.Output.Replace($cfg.jobName,'old')},@{Output=$task.Output.Replace('submit09','deny09')})) {
    $mock.tasks[1] = $task.Clone()
    foreach ($key in $bad.Keys) { $mock.tasks[1][$key] = $bad[$key] }
    Assert-Rejected { Invoke-Probe ClientRead } '*Invalid client task*'
}
$mock.tasks[1] = $mock.tasks[2]
Assert-Rejected { Invoke-Probe ClientAudit } '*duplicate input*'
$null = Invoke-Probe ClientRemove
Assert-Job ((Invoke-Probe ClientRemove).ready -and !$mock.members.Count) 'idempotent cleanup'
Assert-Rejected { Invoke-Probe ClientAudit } '*Missing client role*'
Write-Host 'PASS client role, explicit authorization denial, 5 workloads, independent audit, replay and corruption checks'
