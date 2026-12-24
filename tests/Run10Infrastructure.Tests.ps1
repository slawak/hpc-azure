#requires -Version 7.4
# No network or provisioning. The four site joins use the real transport builder.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../mcm/tests/Fixtures.ps1"
. "$PSScriptRoot/../mcm/agent/Workflow.ps1"
. "$PSScriptRoot/../src/Workflow.ps1"
. "$PSScriptRoot/../mcm/bootstrap/Controller.ps1"
. "$PSScriptRoot/../run10/Database.ps1"
$tf=New-TestInventory
$lab=$tf.lab.value
$lab|Add-Member -NotePropertyMembers @{sql_admin='';head_principal_id=''}
foreach ($node in 'CL01','OPS01') {
    $lab.vm_names|Add-Member NoteProperty $node "$($lab.lab_id)-$node"
    $lab.vm_ids|Add-Member NoteProperty $node ([guid]::NewGuid().ToString())
    $lab.private_ips|Add-Member NoteProperty $node (@{CL01='10.77.0.8';OPS01='10.77.0.9'}[$node])
    $lab.vm_sizes|Add-Member NoteProperty $node 'Standard_D2s_v5'
}
Assert-McmInventory $lab -Run10
$secret=[guid]::NewGuid().ToString('N')
$tf.credentials.value|Add-Member -NotePropertyMembers @{hpcsubmit_password=$secret;hpcdenied_password=$secret}
$ctx=@{Lab=$lab;Credentials=$tf.credentials.value;HeadClientId='';Run10Deadline=[datetimeoffset]::UtcNow.AddHours(45).ToUnixTimeSeconds()
    Transport=@{};Journal=@{phase='site';restart=@{};done=@();certs=@{};recipients=@{}}}
$events=[Collections.Generic.List[string]]::new()
function Invoke-LabArm($Method,$Uri,$Subscription) {
    if ($Method -ne 'GET' -or $Uri -notmatch '-(CM01|SQL01|CA01|CL01|OPS01)\?') { throw 'Foreign ARM request.' }
    $name=$Matches[1]
    @{properties=@{vmId=$lab.vm_ids.$name;osProfile=@{computerName=$name};provisioningState='Succeeded'}}
}
function Connect-LabGuest($Context,$Node,$Config) { $Config.transportSlot=$Node; $Context.Transport[$Node]='public' }
function Protect-LabPayload($Public,$Values) {
    if ($Values.Contains('admin_password') -and ($Values.submit_password -cne $secret -or $Values.deny_password -cne $secret)) {
        throw 'Missing test users.'
    }
    'sealed'
}
function Save-LabJournal { }
$failOn=''
function Invoke-LabRunCommand($Context,$Node,$Config,$Properties) {
    if ($Properties.source.script.Contains($secret) -or $Config.Run10Deadline -ne $ctx.Run10Deadline) { throw 'Bad transport.' }
    $null=[scriptblock]::Create($Properties.source.script)
    if ($Config.Run10JoinDeadline -gt $ctx.Run10Deadline-135900 -or
        $Config.Run10JoinDeadline -gt [datetimeoffset]::UtcNow.AddHours(6).ToUnixTimeSeconds()) { throw 'Long join.' }
    if ($Config['Emergency']) { $events.Add('DC01/Fallback'); return @{ready=$true} }
    $events.Add("$Node/$($Config.action)")
    if ($events[-1] -eq $failOn) { throw 'Interrupted bootstrap.' }
    if ($failOn -eq 'Restart' -and $Config.action -eq 'DomainJoin') { return @{boot='123';reboot=$true} }
    if ($Config.action -eq 'DomainJoin') { return @{boot='123';reboot=$false} }
    @{ready=$true}
}
Initialize-McmMembers $ctx
if (($events -like '*/DomainJoin').Count -ne 4 -or 'CA01/DomainJoin' -in $events -or $events[-1] -ne 'DC01/Seal') {
    throw 'Incomplete or excessive joins.'
}
function Restart-LabVM { throw 'Interrupted bootstrap.' }
foreach ($failOn in 'DC01/Directory','Restart','OPS01/Member','DC01/Seal') {
    $ctx.Journal=@{phase='site';restart=@{};done=@();certs=@{};recipients=@{}}
    $events.Clear()
    Assert-Blocked { Initialize-McmMembers $ctx } 'Interrupted bootstrap'
    if ($events[-1] -ne 'DC01/Fallback') { throw "No emergency seal for $failOn." }
}

# CA01 is not domain joined. It still needs a private transport key for the Tools SAS.
& {
    . "$PSScriptRoot/../mcm/agent/sandbox/Sandbox.ps1"
    . "$PSScriptRoot/../mcm/agent/Workflow.ps1"
    $lab=@{lab_id='hpcmcm08-01234567'}
    $c=@{Lab=$lab;State=@{Run10Deadline=1;Transport=@{}}}
    $rsa=[Security.Cryptography.RSA]::Create(2048)
    $req=[Security.Cryptography.X509Certificates.CertificateRequest]::new(
        "CN=Transport-$($lab.lab_id)-CA01",$rsa,'SHA256',[Security.Cryptography.RSASignaturePadding]::Pkcs1)
    $cert=$req.CreateSelfSigned([datetimeoffset]::UtcNow.AddMinutes(-5),[datetimeoffset]::UtcNow.AddDays(1))
    try {
        $der=[Convert]::ToBase64String($cert.RawData)
        function Invoke-McmRemote { @{ready=$true;der=$der} }
        Invoke-McmBootstrap $c CA01
        if ($c.State.Transport.CA01.Pin -cne $cert.Thumbprint) { throw 'Unpinned CA01 media target.' }
        $c.State.Transport.CA01.Pin='F'*40
        Assert-Blocked { Invoke-McmBootstrap $c CA01 } 'Changed CMS'
    } finally { $rsa.Dispose();$cert.Dispose() }
}
# Build and re-read the real one-shot command from a simulated DC scheduler.
& {
    . "$PSScriptRoot/../mcm/bootstrap/Join.ps1"
    . "$PSScriptRoot/../src/guest/Forest.ps1"
    $store=@{}
    $expiration=(Get-Date).AddHours(1)
    function Get-ScheduledTask { if ($store['task']) { $store.task } }
    function Get-ScheduledTaskInfo { @{NextRunTime=$expiration} }
    function New-ScheduledTaskAction($Execute,$Argument) { @{Execute=$Execute;Arguments=$Argument} }
    function New-ScheduledTaskTrigger { @{once=$true} }
    function New-ScheduledTaskSettingsSet { @{StartWhenAvailable=$true} }
    function Register-ScheduledTask($TaskName,$TaskPath,$Action,$Trigger,$Settings,$User) {
        $store.task=@{TaskName=$TaskName;Principal=@{UserId=$User};Actions=@($Action)
            Triggers=@($Trigger);Settings=$Settings;State='Ready'}
    }
    function Unregister-ScheduledTask { $store.Remove('task') }
    $marker="Run10 $($lab.lab_id)"
    $sid='S-1-5-21-103-204-309-823'
    Set-McmJoinFailsafe $marker $sid $expiration
    $encoded=($store.task.Actions[0].Arguments -split ' ')[-1]
    $scriptText=[Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($encoded))
    $null=[scriptblock]::Create($scriptText)
    if (!$scriptText.Contains($sid) -or !$scriptText.Contains($marker) -or !$scriptText.Contains('Disable-ADAccount') -or
        !$scriptText.Contains('RemoveAccessRuleSpecific')) { throw 'Incomplete independent join safety task.' }
    Assert-Blocked { Set-McmJoinFailsafe $marker 'S-1-5-21-103-204-309-824' $expiration -Disarm } 'Foreign'
    Set-McmJoinFailsafe $marker $sid $expiration -Disarm
    if ($store['task']) { throw 'Stale join timer.' }
}

$ctx.Manifest=@{run10=$true;runId=('5'*32);mediaUntil=[datetimeoffset]::UtcNow.AddHours(3).ToUnixTimeSeconds()
    expiresUtc=$ctx.Run10Deadline}
$ctx.Media=@{ApproveTemporarySqlAdmin=$true;AcceptLicenseTerms=$true;ApproveOps01Signer=$true
    Schema=3;VmEvaluation=$false;Blobs=@{}}
Assert-Blocked { Assert-Run10Media $ctx.Media $ctx.Manifest } 'Hpc blob'
$hpcHash='30d5949c3994812d93aeff7dd518f5fb421e9baf1a375f0cdd901831b32fe04f'
$until=[datetimeoffset]::UtcNow.AddHours(4).ToString('yyyy-MM-ddTHH:mm:ssZ')
$ctx.Media.Blobs.Hpc=@{Sha256=$hpcHash;Uri="https://example.blob.core.windows.net/isolated/Hpc.zip?sp=r&sr=b&se=$until&spr=https&sv=2025-01-05&sig=dummy"}
foreach ($name in 'Site','Sql','SqlModule','Prerequisites') {
    $ctx.Media.Blobs[$name]=@{Sha256='e'*64;TreeSha256='d'*64
        Uri=$ctx.Media.Blobs.Hpc.Uri.Replace('Hpc.zip',"$name.zip")}
}
$ctx.Media.Blobs.Tools=@{Sha256='B5C32EC7902748648624F97C70A6D5637D93E9DB4F21F9713868D7933E419EFB'
    Uri=$ctx.Media.Blobs.Hpc.Uri.Replace('Hpc.zip','Tools.msi')}
Assert-Run10Media $ctx.Media $ctx.Manifest
$evaluation=$ctx.Media.Clone()
$evaluation.Remove('Blobs')
$evaluation.VmEvaluation=$true
$evaluation.Recipe=(Get-FileHash "$PSScriptRoot/../mcm/agent/Online.ps1").Hash
Assert-Blocked { Assert-Run10Media $evaluation $ctx.Manifest } 'private blobs'
$evaluation.ApproveOps01Signer=$false
Assert-Blocked { Assert-Run10Media $evaluation $ctx.Manifest } 'Incomplete'
$ctx.Media.Blobs.Hpc.Sha256='0'*64
Assert-Blocked { Assert-Run10Media $ctx.Media $ctx.Manifest } 'ZIP'
$ctx.Media.Blobs.Hpc.Sha256=$hpcHash
if ((Get-McmRemoteDeadline $ctx Run10SqlMedia $false) -ne $ctx.Manifest.mediaUntil -or
    (Get-McmRemoteDeadline $ctx Run10Station $false) -ne $ctx.Manifest.expiresUtc-7200) { throw 'Work deadline drift.' }
$ctx.Run10PlanEnd=$ctx.Manifest.mediaUntil-600
if ((Get-McmRemoteDeadline $ctx Run10Station $false) -ne $ctx.Run10PlanEnd) { throw 'Lease overrides plan deadline.' }
$ctx.Remove('Run10PlanEnd')
$ctx.State=@{SqlOpen=$false;Done=@()}
if ($IsLinux) {
    # Persist a lost SQL command across a controller lifetime. Only ARM is stubbed.
    & {
        . "$PSScriptRoot/../mcm/agent/sandbox/Sandbox.ps1"
        $work=[IO.Directory]::CreateTempSubdirectory('run10-sql-').FullName
        try {
            $paths=@{Work=$work;Inventory="$work/inventory.json"}
            $manifest=$ctx.Manifest.Clone()
            $manifest.subscriptionId=$lab.subscription_id
            $manifest.labId=$lab.lab_id
            $tf.credentials.value | Add-Member NoteProperty vm_passwords @{SQL01=$secret}
            Write-LocalHpcFile $paths.Inventory ($tf|ConvertTo-Json -Depth 10)
            $record=@{Binding=Get-McmDomainBinding $lab $manifest.runId;SqlOpen=$true;Boot=@{};Run10Deadline=$manifest.expiresUtc}
            Write-LocalHpcFile "$work/workflow.json" ($record | ConvertTo-Json)
            $armCalls=@{puts=0;reads=0;missing=$true}
            function Start-Sleep($Seconds) { }
            function Invoke-LabArm($Method,$Uri,$Subscription,$Body,$DeadlineUtc,[switch]$AllowMissing) {
                if ($Uri -notlike "*/virtualMachines/$($lab.vm_names.SQL01)*") { throw 'Incorrect SQL target.' }
                if ($Uri -notlike '*/runCommands/*') {
                    return @{properties=@{vmId=$lab.vm_ids.SQL01;osProfile=@{computerName='SQL01'};provisioningState='Succeeded'}}
                }
                if ($Method -eq 'DELETE') { return }
                $intent=Read-OperatorJson "$work/pending-SQL01.json"
                if ($Uri -notlike "*/hpc-mcm-$($intent.Id)?*") { throw 'Replaced pending operation.' }
                if ($Method -eq 'PUT') {
                    $armCalls.puts++
                    $armCalls["put$($armCalls.puts)"]=$intent.Action
                    if ($intent.Action -ceq 'Run10SqlInit') { throw 'Simulated lost ARM response.' }
                    return
                }
                $armCalls.reads++
                if ($armCalls.missing) { return }
                $data=@{node='SQL01';action=$intent.Action;id=$intent.Id;data=@{ready=$true;reboot=$false}} | ConvertTo-Json -Compress
                $reply='MCM_RESULT:'+ [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($data))
                [pscustomobject]@{properties=[pscustomobject]@{
                    provisioningState='Succeeded';instanceView=[pscustomobject]@{executionState='Succeeded';exitCode=0;output=$reply}
                }}
            }
            $original=@{Manifest=$manifest;Paths=$paths;Lab=$lab}
            Assert-Blocked { Invoke-McmRemote $original SQL01 Run10SqlInit @{} } 'missing'
            Assert-Blocked { Invoke-McmRemote $original SQL01 Run10SqlInit @{changed=$true} -PollOnly } 'pending'
            $wrong=$manifest.Clone()
            $wrong.runId='6'*32
            Assert-Blocked { Restore-Run10Sql $paths $wrong } 'Unbound'
            if ($armCalls.puts -ne 1 -or $armCalls.reads -ne 7) { throw 'Unbounded or repeated SQL attempt.' }
            $armCalls.missing=$false
            Restore-Run10Sql $paths $manifest
            Restore-Run10Sql $paths $manifest
            if ($armCalls.puts -ne 2 -or $armCalls.put1 -cne 'Run10SqlInit' -or
                $armCalls.put2 -cne 'RevokeSqlInit' -or (Read-OperatorJson "$work/workflow.json").SqlOpen -or
                (Test-Path "$work/pending-SQL01.json")) { throw 'SQL recovery resubmitted or failed to revoke.' }
        } finally { [IO.Directory]::Delete($work,$true) }
    }
}

function Save-McmProgress { }
$pending=@{sql=$false}
function Test-McmPending($Context,$Node,$Action) { return ($Action -ceq 'Run10SqlInit' -and $pending.sql) }
function Invoke-McmRemote($Context,$Node,$Action,$Payload,[switch]$PollOnly) {
    $events.Add("$Node/$Action")
    if ($Node -notin 'SQL01','OPS01' -or (Get-McmRemoteIdentity $Node $Action) -ne 'SYSTEM') { throw 'SQL scope.' }
    $null=[scriptblock]::Create((New-McmGuestSource @{Action=$Action;Node=$Node;Payload=@{}}))
    if ($Action -eq 'Run10SqlInit') {
        if ($PollOnly) { $pending.sql=$false;return @{ready=$true} }
        if ($pending.sql) { throw 'Duplicate SQL initialization.' }
        $pending.sql=$true
        throw 'Simulated SQL failure.'
    }
    if ($Payload.Mode -ne 'Blob' -or $Payload.Node -cne $Node -or $Payload.Uri -cne $ctx.Media.Blobs.Hpc.Uri) {
        throw 'HPC ZIP did not use the approved blob.'
    }
    @{ready=$true;node=$Node;sha256=$hpcHash}
}
function Invoke-McmSiteStep($Context,$Node,$Action,$Payload) { $events.Add($Action) }
$events.Clear()
Assert-Blocked { Initialize-Run10Databases $ctx } 'Simulated SQL failure'
if ($ctx.State.SqlOpen -or $pending.sql -or
    ($events -join ',') -cne 'SQL01/Run10SqlMedia,OPS01/Run10SqlMedia,EnableSqlInit,SQL01/Run10SqlInit,SQL01/Run10SqlInit,RevokeSqlInit') {
    throw 'Failure failed to trigger SQL reconciliation and revocation.'
}
'PASS four domain joins, emergency seal, DC timer, pinned media on SQL01 and OPS01, SQL poll and revoke.'
