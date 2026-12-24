#requires -Version 7.4
# No network or provisioning. The five site joins use the real transport builder.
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
function Invoke-LabRunCommand($Context,$Node,$Config,$Properties) {
    if ($Properties.source.script.Contains($secret) -or $Config.Run10Deadline -ne $ctx.Run10Deadline) { throw 'Bad transport.' }
    $null=[scriptblock]::Create($Properties.source.script)
    $events.Add("$Node/$($Config.action)")
    if ($Config.action -eq 'DomainJoin') { return @{boot='123';reboot=$false} }
    @{ready=$true}
}
Initialize-McmMembers $ctx
if (($events -like '*/DomainJoin').Count -ne 5 -or $events[-1] -ne 'DC01/Seal') { throw 'Incomplete joins.' }
$ctx.State=@{SqlOpen=$false;Done=@()}
$ctx.Manifest=@{run10=$true}
$ctx.Media=@{ApproveTemporarySqlAdmin=$true}
function Save-McmProgress { }
function Test-McmPending { $false }
function Invoke-McmRemote($Context,$Node,$Action) {
    $events.Add($Action)
    if ($Node -ne 'SQL01' -or (Get-McmRemoteIdentity $Node $Action) -ne 'SYSTEM') { throw 'SQL scope.' }
    $null=[scriptblock]::Create((New-McmGuestSource @{Action=$Action;Node=$Node;Payload=@{}}))
    if ($Action -eq 'Run10SqlInit') { throw 'Simulated SQL failure.' }
    @{ready=$true}
}
function Invoke-McmSiteStep($Context,$Node,$Action,$Payload) { $events.Add($Action) }
$events.Clear()
Assert-Blocked { Initialize-Run10Databases $ctx } 'Simulated SQL failure'
if ($ctx.State.SqlOpen -or ($events -join ',') -cne 'Run10SqlMedia,EnableSqlInit,Run10SqlInit,RevokeSqlInit') {
    throw 'Failure failed to trigger SQL revocation.'
}
'PASS five domain joins with sealed transport, no private input in scripts, SQL revocation on failure.'
