#requires -Version 7.4
# Exercise the real support-file pins and guest command envelope without Azure.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/Fixtures.ps1"
. "$PSScriptRoot/../agent/sandbox/Sandbox.ps1"
. "$PSScriptRoot/../agent/Workflow.ps1"
. "$PSScriptRoot/../agent/Guest.ps1"

$files=Get-McmSupportFiles OPS01
foreach ($required in 'run10/Station.ps1','run10/Schedule.ps1','run10/Archive.ps1','run10/PrepareStation.ps1',
    'run10/Client.ps1','run10/ClientTransport.ps1','run10/LabEnrollment.ps1','sccm/Operations/Invoke-Command.ps1',
    'sccm/ConfigMgr/Rollout.ps1','sccm/Management/Hpc.Pki.ps1','sccm/Client/Access.ps1','sccm/Build.ps1',
    'sccm/ConfigMgr/Lifecycle.ps1','sccm/Invoke-Lifecycle.ps1','sccm/Lifecycle.ps1') {
    if (!$files.Contains($required)) { throw "Missing $required." }
    $bytes=[Convert]::FromBase64String($files[$required])
    if ((Get-McmDigest $bytes) -cne (Get-FileHash "$PSScriptRoot/../../$required").Hash) {
        throw 'Staged support file differs from the original.'
    }
}
foreach ($name in $files.Keys) {
    if (!(Test-McmSupportPath OPS01 $name)) { throw "Rejected prescribed path $name." }
    if ($name -notlike 'mcm/*' -and (Test-McmSupportPath CL01 $name)) { throw 'Scope expansion.' }
}
$trustFiles='sccm/Operations/Envelope.ps1','sccm/Operations/Certificate.ps1'
$support=@{
    CM01=@('run10/PrepareShares.ps1','sccm/Common.ps1','sccm/ConfigMgr/Initialize-Exchange.ps1')
    CL01=$trustFiles+'run10/PrepareClient.ps1'
    HN01=$trustFiles+'run10/PrepareClient.ps1'
    SQL01=@()
    CN01=$trustFiles
    CN02=$trustFiles
    CA01=@('run10/LabCaEngine.ps1','src/guest/RequestPolicy.ps1')
}
foreach ($hostName in $support.Keys) {
    $expected=$support[$hostName]
    $staged=Get-McmSupportFiles $hostName -Run10
    $legacy=if ($hostName -eq 'CA01') { @{} } else { Get-McmSupportFiles $hostName }
    foreach ($path in ($support.CM01+$support.CL01+$support.CA01+'run10/Station.ps1')) {
        $allowed=$path -cin $expected
        if ($legacy.Contains($path) -or (Test-McmSupportPath $hostName $path) -or
            ($staged.Contains($path) -ne $allowed) -or ((Test-McmSupportPath $hostName $path -Run10) -ne $allowed)) {
            throw "Unexpected staging scope on $hostName for $path."
        }
        if ($allowed -and (Get-McmDigest ([Convert]::FromBase64String($staged[$path]))) -cne
            (Get-FileHash "$PSScriptRoot/../../$path").Hash) { throw 'Changed support bytes.' }
    }
    $null=[scriptblock]::Create((New-McmGuestSource @{Action='Bootstrap';Payload=@{Files=$staged;Run10=$true}}))
}
if ((Get-McmSupportFiles CA01 -Run10).Count -ne 2) { throw 'Unexpected site payload on CA01.' }
Assert-Blocked { Get-McmSupportFiles CA01 } 'isolated'
foreach ($action in 'Run10Authority','Run10Tools','Run10Signers','Run10Enrollment','Run10Trust','Run10Publisher','Run10Build') {
    $null=[scriptblock]::Create((New-McmGuestSource @{Action=$action;Payload=@{}}))
    $target=if ($action -in 'Run10Authority','Run10Tools') { 'CA01' } else { 'OPS01' }
    $identity=if ($action -in 'Run10Build','Run10Signers','Run10Enrollment') { 'HPCLAB\McmAdmin' } else { 'SYSTEM' }
    if ((Get-McmRemoteIdentity $target $action) -cne $identity) { throw 'Wrong lab identity.' }
    Assert-Blocked { Get-McmRemoteIdentity SQL01 $action } 'authorized'
}
foreach ($bad in 'sccm/../evil.ps1','sccm/tests/sample.ps1','sccm/Client/probe.ps1.exe',
    'run10/Agent.ps1','run10/Station.ps1:x','../sccm/Build.ps1') {
    if (Test-McmSupportPath OPS01 $bad) { throw 'Unapproved station path.' }
}
$null=[scriptblock]::Create((New-McmGuestSource @{Action='Bootstrap';Payload=@{Files=$files}}))
foreach ($hostName in 'CL01','HN01') {
    if ((Get-McmRemoteIdentity $hostName Run10Client) -cne 'SYSTEM') { throw 'Wrong client task owner.' }
}
$null=[scriptblock]::Create((New-McmGuestSource @{Action='Run10Client';Payload=@{}}))
$identity=Get-McmRemoteIdentity OPS01 Run10Station
if ($identity -cne 'HPCLAB\McmAdmin') { throw 'Invalid station account.' }
foreach ($node in 'CL01','CM01','CA01','HN01','SQL01') {
    Assert-Blocked { Get-McmRemoteIdentity $node Run10Station } 'target|authorized'
}
$request=@{Node='OPS01';Identity=$identity;RunId='1'*32}
foreach ($action in 'Update','Uninstall','Restore','VerifyRestore','Publish','Client','Issue','Dispatch') {
    $payload=@{Action=$action;ApprovalSha256='a'*64}
    if ($action -in 'Issue','Dispatch') { $payload.Number=2 }
    if ($action -eq 'Dispatch') { $payload.PlanSha256='b'*64; $payload.Through=1 }
    $request.Payload=[pscustomobject]$payload
    $argsStation=Get-McmStationArguments $request
    if ($argsStation.Count -ne ($payload.Count+1) -or $argsStation.RunId -cne $request.RunId) {
        throw 'Lost station arguments.'
    }
}
foreach ($bad in @{Action='Other'},@{PlanSha256='x'},@{Number=14},@{Through=0},@{ApprovalSha256='a;exit'},@{Path='test'}) {
    $modified=$payload.Clone()
    foreach ($key in $bad.Keys) { $modified[$key]=$bad[$key] }
    $request.Payload=[pscustomobject]$modified
    Assert-Blocked { Get-McmStationArguments $request } 'station'
}

$lab=(New-TestInventory).lab.value
foreach ($name in 'CL01','OPS01') {
    $ip=if ($name -eq 'CL01') { '10.77.0.8' } else { '10.77.0.9' }
    $lab.private_ips | Add-Member -NotePropertyName $name -NotePropertyValue $ip
    $lab.vm_names | Add-Member -NotePropertyName $name -NotePropertyValue "$($lab.lab_id)-$($name.ToLowerInvariant())"
    $lab.vm_ids | Add-Member -NotePropertyName $name -NotePropertyValue ([guid]::NewGuid().ToString())
    $lab.vm_sizes | Add-Member -NotePropertyName $name -NotePropertyValue 'Standard_D2s_v5'
}
Assert-McmInventory $lab -Run10
Assert-Blocked { Assert-McmInventory $lab } 'inventory keys'
$binding=Get-McmDomainBinding $lab $request.RunId
if (!$binding.Contains($lab.vm_ids.OPS01) -or !$binding.Contains($lab.vm_ids.CL01)) { throw 'Incomplete binding.' }
$work=[IO.Directory]::CreateTempSubdirectory('station-').FullName
try {
    $ctx=@{Lab=$lab;Paths=@{Work=$work};Credentials=@{mcm_admin_password=[guid]::NewGuid().ToString()}
        Manifest=@{run10=$true;labId=$lab.lab_id;subscriptionId=$lab.subscription_id
            runId=$request.RunId;expiresUtc=[datetimeoffset]::UtcNow.AddHours(12).ToUnixTimeSeconds()}}
    $state=@{puts=0;deletes=0;polls=0;missing=$false}
    function Start-Sleep($Seconds) { }
    function Invoke-LabArm {
        param($Method,$Uri,$Subscription,$Body,[switch]$AllowMissing)
        if ($Uri -notlike "*/virtualMachines/$($lab.vm_names.OPS01)*") { throw 'Unexpected target.' }
        if ($Uri -notlike '*/runCommands/*') {
            return @{properties=@{vmId=$lab.vm_ids.OPS01;osProfile=@{computerName='OPS01'};provisioningState='Succeeded'}}
        }
        if ($Method -eq 'PUT') {
            $state.puts++
            $props=$Body.properties
            if ($props.runAsUser -cne $identity -or $props.runAsPassword -cne $ctx.Credentials.mcm_admin_password -or
                $props.source.script.Contains($props.runAsPassword)) { throw 'Unexpected RunAs binding.' }
            $null=[scriptblock]::Create($props.source.script)
            throw 'Lost station reply'
        }
        if ($Method -eq 'DELETE') { $state.deletes++; return }
        $state.polls++
        if ($state.missing -or $state.polls -eq 1) { return }
        if ($state.polls -eq 2) { throw 'Transient GET fault.' }
        $intent=Get-Content -Raw "$work/pending-OPS01.json" | ConvertFrom-Json
        $data=@{node='OPS01';action=$intent.Action;id=$intent.Id;data=@{ready=$true}} | ConvertTo-Json -Compress
        $reply='MCM_RESULT:'+ [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($data))
        [pscustomobject]@{properties=[pscustomobject]@{
            provisioningState='Succeeded';instanceView=[pscustomobject]@{executionState='Succeeded';exitCode=0;output=$reply}
        }}
    }
    $result=Invoke-McmRemote $ctx OPS01 Run10Station $payload
    if (!$result.ready -or $state.puts -ne 1 -or $state.deletes -ne 1 -or $state.polls -ne 3) {
        throw 'Automatic reconciliation duplicated or lost the station call.'
    }
    $state.missing=$true
    Assert-Blocked { Invoke-McmRemote $ctx OPS01 Run10Station $payload } 'missing'
    Assert-Blocked { Invoke-McmRemote $ctx OPS01 Run10Station @{Action='Publish'} } 'pending'
    $state.missing=$false
    $result=Invoke-McmRemote $ctx OPS01 Run10Station $payload
    if (!$result.ready -or $state.puts -ne 2 -or $state.deletes -ne 2) { throw 'Duplicated station call.' }
    $read=@{ApprovalSha256='1'*64;Offset=1728;Digest='2'*64}
    Assert-Blocked { Invoke-McmRemote $ctx OPS01 Run10Archive $read -PollOnly } 'recovery target'
    $state.missing=$true
    Assert-Blocked { Invoke-McmRemote $ctx OPS01 Run10Archive $read } 'missing'
    $state.missing=$false
    $wrong=$read.Clone()
    $wrong.Offset=3456
    Assert-Blocked { Invoke-McmRemote $ctx OPS01 Run10Archive $wrong -PollOnly } 'pending'
    $result=Invoke-McmRemote $ctx OPS01 Run10Archive $read -PollOnly
    if (!$result.ready -or $state.puts -ne 3 -or $state.deletes -ne 3) { throw 'Repeated archive request.' }
} finally { [IO.Directory]::Delete($work,$true) }
Write-Host 'PASS Run 10 station pins, target, ACL scope, arguments, VM identity and lost response recovery.'
