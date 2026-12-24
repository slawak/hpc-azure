#requires -Version 7.4
# Exercise the WSL controller with actual plan compilation and no Azure credentials.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../mcm/tests/Fixtures.ps1"
. "$PSScriptRoot/../mcm/agent/sandbox/Sandbox.ps1"
. "$PSScriptRoot/../mcm/agent/Workflow.ps1"
. "$PSScriptRoot/../sccm/Common.ps1"
. "$PSScriptRoot/../sccm/ConfigMgr/Plan.ps1"
. "$PSScriptRoot/../run10/Controller.ps1"
. "$PSScriptRoot/Run10PackageFixture.ps1"
$now=[datetimeoffset]::UtcNow.ToUnixTimeSeconds()
$m=@{run10=$true;expiresUnix=$now+172800;expiresUtc=$now+171900;mediaUntil=$now+36000
    imageVersion='26100.1234.250101';timerGrant=$null;runId=('c'*32);labId='hpcmcm08-01234567'}
Assert-Run10Budget $m 10A $now
foreach ($minutes in 119,120,121,209) {
    Assert-Blocked { Assert-Run10Budget $m 10E ($m.expiresUtc-$minutes*60) -Step } 'fit'
}
Assert-Run10Budget $m 10E ($m.expiresUtc-210*60) -Step
Assert-Blocked { Assert-Run10Budget $m 10A ($now+5*3600) } 'fit'
Assert-Blocked { Assert-Run10Budget $m 10D ($now+32*3600) } 'fit'
Assert-Blocked { Assert-Run10Budget $m 10E ($now+46*3600) -Step } 'fit'
Assert-Blocked { Assert-Run10Budget ($m+@{manualCleanup=$true}) 10A } 'timed'
Assert-Run10Budget $m 10A # No billing inputs required.
$site=@(Get-McmSiteSchedule -Run10)
if ('CL01/Client' -notin $site -or 'OPS01/Bootstrap' -notin $site -or 'CM01/Package' -in $site -or
    $site[-1] -ne 'CM01/Validate' -or ($site | Sort-Object -Unique).Count -ne $site.Count) { throw 'Site schedule.' }
$cluster=Read-HpcJson "$PSScriptRoot/../sccm/examples/Cluster.json"
$release=@{Id='1'*32;Cluster=$cluster.Name;Build='6.3.8364.0';Setup=@{Revision='1'*64}
    Management=@{Revision='2'*64};Operations=@{Revision='3'*64}}
$events=[Collections.Generic.List[string]]::new()
$records=@{}
$generations=@{}
$plans=@{}
$counts=@{operations=0;job=0}
function Save-TestProof($Path,$Content) {
    if (!$IsWindows) { Write-LocalHpcFile $Path $Content; return }
    # Windows hosted runners may give new files to the Administrators group.
    # Set the same private owner and DACL used by the handoff checker.
    [IO.File]::WriteAllText($Path,$Content)
    $acl=[Security.AccessControl.FileSecurity]::new()
    $owner=[Security.Principal.WindowsIdentity]::GetCurrent().User
    $acl.SetOwner($owner)
    $acl.SetAccessRuleProtection($true,$false)
    $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($owner,'FullControl','Allow'))
    [IO.FileSystemAclExtensions]::SetAccessControl([IO.FileInfo]::new($Path),$acl)
    Assert-OperatorPrivate $Path
}
function Save-McmProgress($Context) { }
function Read-OperatorJson($Path) {
    if ($Path -like '*/10A/LabPki.json') {
        $leaves=@{}
        foreach ($g in $generations.Keys) { $leaves[$g]=$generations[$g].LeafSha256 }
        return @{RunId=$m.runId;RootSha256='b'*64;Leaves=$leaves}
    }
    Get-Content -Raw -LiteralPath $Path | ConvertFrom-Json -AsHashtable
}
function Save-Run10Record($Context,$Name,$Content) { $records[$Name]=$Content }
function Assert-McmAgentBoundary($Manifest) { $events.Add('Boundary') }
function Initialize-McmDirectory($Context) { $events.Add('Directory') }
function Initialize-Run10Databases($Context) { $events.Add('SQL') }
function Initialize-McmAgentSite($Context) { $events.Add('Site') }
function Save-Run10PlanArchive($Context,$Record) { $events.Add("Archived-$($Record.Number)") }
function Wait-Run10Observer($Context,$Name) { $records["Log-$Name"] }
function Save-Run10Snapshot($Context,$Phase) { $events.Add("Snapshot-$Phase") }
function Protect-LabPayload($PublicDer,$Values) {
    if ($PublicDer -cne $Values.Node -or $Values.RunId -cne $m.runId -or $Values.Approval -cne ('e'*64)) { throw 'Wrong key.' }
    if ($Values.Node -eq 'CL01') {
        if ($Values.submit_password -ne 'S' -or $Values.deny_password -ne 'D' -or $Values['setup_password']) { throw 'Wrong account.' }
    } elseif ($Values.setup_password -ne 'V' -or $Values['deny_password'] -or $Values['submit_password']) { throw 'Wrong verifier.' }
    'encrypted'
}
function Invoke-McmRemote($Context,$Node,$Action,$Payload) {
    if ($Action -ceq 'Run10Shares' -and $Node -ceq 'CM01') {
        $events.Add("Share-$($Payload.Action)")
        if ($Payload.Action -eq 'Exchange' -and $Payload.ClusterSha256 -cne ('a'*64)) { throw 'Wrong profile.' }
        return @{ready=$true;RunId=$m.runId;Mode=$Payload.Action;SourceRoot='\\CM01.hpc.test\HpcPackages$'}
    }
    if ($Action -ceq 'Run10PrepareClient' -and $Node -cin 'CL01','HN01') {
        if ($Payload.Count -ne 2 -or $Payload.Recipient -ne $Node -or $Payload.Envelope -cne 'encrypted') { throw 'Cleartext credentials.' }
        $events.Add("Probe-$Node")
        return @{ready=$true;RunId=$m.runId;Node=$Node;ApprovalSha256='e'*64}
    }
    if ($Node -ne 'OPS01' -or $Action -ne 'Run10Station' -or $Payload.ApprovalSha256 -cne ('d'*64)) {
        throw 'Unexpected dispatch.'
    }
    if ($Payload.Action -in 'Client','Publish') {
        $events.Add($Payload.Action)
        return @{ready=$true;Digest='a'*64}
    }
    if ($Payload.Action -in 'Update','Uninstall','Restore','VerifyRestore') {
        $events.Add($Payload.Action)
        return New-TestRun10PackageReply $m.runId $Payload.Action
    }
    $i=$Payload.Number
    if ($Payload.Action -eq 'Issue') {
        $events.Add("Plan-$i")
        $row=@(Get-Run10Schedule)[$i-1]
        if ($row.Source) {
            $id=[guid]::NewGuid().ToString('N')
            $generations[$row.Target]=[pscustomobject]@{
                Name=$cluster.Name;Id=$id;Source=$row.Source;LeafSha256=$id+$id;Thumbprint=$id+$id.Substring(0,8)
                Trust=if ($row.Target -eq 'A') { 'SelfSigned' } else { 'CA' }
            }
        }
        $old=if ($row.Previous) { $generations[$row.Previous] }
        $g=$generations[$row.Target]
        $plan=New-HpcPlan $cluster $release $row.Mode $g $old -Hours $row.Hours
        $plans.Add($i,$plan)
        return @{ready=$true;Id=$plan.Id;Hash=$plan.Id+$plan.Id;Steps=$plan.Steps.Count;Expires=$plan.Expires;Leaf=$g.LeafSha256;Thumbprint=$g.Thumbprint}
    }
    $plan=$plans[$i]
    if ($Payload.PlanSha256 -cne ($plan.Id+$plan.Id)) { throw 'Unapproved hash.' }
    if ($i -eq 1 -and $Payload.Through -le 3 -and !$Payload['ContinueStage']) {
        $events.Add("First-$($Payload.Through)")
        return @{ready=$true;Pending=$true;Confirmed=$Payload.Through-1;Complete=$false;Jobs=@()}
    }
    $counts.operations++
    $end=$Payload.Through -eq $plan.Steps.Count
    $ids=@(if ($end -and $plan.Mode -ne 'Stage') { 1..5 | ForEach-Object { $counts.job++; $counts.job } })
    @{ready=$true;Pending=$false;Complete=$end;Confirmed=$Payload.Through;Jobs=$ids}
}
function Invoke-Run10ClientCheck($Context,$Generation,$Thumbprint) {
    $events.Add("Client-$Generation")
    $reports=@(foreach ($i in 0..4) {
        $counts.job++
        $size=@(1,1,1,8,32)[$i]
        $rows=@(foreach ($j in 1..$size) {
            @{Input=$j;Result=$j*$j;Node=if ($i -eq 1 -or $j%2 -eq 0) { 'CN02' } else { 'CN01' };ExitCode=0}
        })
        [pscustomobject]@{JobId=$counts.job;Tasks=$rows;Scenario=@('Pinned','Pinned','Automatic','Multi','Sweep')[$i];State='Finished'}
    })
    @{ready=$true;RunId=$m.runId;Generation=$Generation;Thumbprint=$Thumbprint;Client='CL01';Head='HN01'
        Chain='Online';Peer=@{Chain='Online';LeafSha256=$Context.Leaves[$Generation];RootSha256='b'*64};SqlProbe='Timeout';LeafSha256=$Context.Leaves[$Generation]
        Account='HPCLAB\hpcsubmit';DeniedAccount='HPCLAB\hpcdenied';Denied=$true;SchedulerCode=-2147220981
        Jobs=5;Tasks=43;Reports=$reports;JobIds=@($reports.JobId)}
}
$hooks=@{
    'Initialize-Run10Dependencies'={param($Context) @{ready=$true;RunId=$m.runId;ApprovalSha256='d'*64;ClusterSha256='a'*64;ReleaseSha256='c'*64;ClientApprovalSha256='e'*64}}
    'Invoke-Run10Trial'={param($Context,$Name)
        if ('Snapshot-10D' -notin $events) { throw 'Unsafe fault order.' }
        $events.Add("Trial-$Name")
        $path="$($Context.Results)/Proof-$Name.json"
        $data=@{RunId=$m.runId;Name=$Name;FixtureId='7'*32;LogSha256=([guid]::NewGuid().ToString('N')*2);Observed=Get-Run10Observation $Name}
        $records["Log-$Name"]=$data
        Save-TestProof $path ($data|ConvertTo-Json)
        @{ready=$true;RunId=$m.runId;Isolated=$true;Name=$Name;Outcome=(Get-Run10Trials)[$Name]
            EvidenceSha256=(Get-FileHash -LiteralPath $path).Hash.ToLowerInvariant()}
    }
}
$ctx=@{Manifest=$m;Integration=$hooks;Results='fake';Record='fake';Credentials=@{hpcsubmit_password='S';hpcdenied_password='D';setup_password='V'}
    LabRoot='b'*64;State=@{Finished=@();Done=@();Transport=@{HN01=@{Pin='HN01';Der='HN01'};CL01=@{Pin='CL01';Der='CL01'}}};Leaves=@{};Clients='';ClientTasks=0
    Jobs=[Collections.Generic.HashSet[int]]::new();Plans=[Collections.Generic.List[object]]::new()}
$ctx.Results=Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
New-OperatorDirectory $ctx.Results
try {
    Invoke-Run10Phases $ctx
    $proof="$($ctx.Results)/Proof-Controller.json"
    $answer=@{ready=$true;RunId=$m.runId;Isolated=$true;Name='Controller';Outcome='SingleAssignment';EvidenceSha256='1'*64}
    Assert-Blocked { Confirm-Run10Trial $ctx Controller $answer } 'digest'
    $o=Read-OperatorJson $proof
    foreach ($badCount in 2,'1',$true) {
        $o.Observed.Assignments=$badCount
        Save-TestProof $proof ($o|ConvertTo-Json)
        $answer.EvidenceSha256=(Get-FileHash -LiteralPath $proof).Hash.ToLowerInvariant()
        Assert-Blocked { Confirm-Run10Trial $ctx Controller $answer } 'observation'
    }
} finally { [IO.Directory]::Delete($ctx.Results,$true) }
$ctx.Results='fake'
if (($events -like 'Archived-*').Count -ne 13 -or ($events -like 'First-*').Count -ne 3 -or $counts.operations -ne 164 -or $ctx.Jobs.Count -ne 65 -or $ctx.Clients -cne 'BCDE' -or $ctx.ClientTasks -ne 172 -or
    ($events -like 'Snapshot-*').Count -ne 5 -or ($events -like 'Trial-*').Count -ne 12 -or
    ($events -join ',') -cnotlike '*,Snapshot-10D,Boundary,Update,Uninstall,Restore,VerifyRestore,Trial-BadPfx,*' -or
    $events[-1] -cne 'Snapshot-10E') { throw 'Run 10 counts or ordering.' }
if (($events -join ',') -cnotlike '*,Share-Open,Share-Seal,Share-Exchange,Probe-CL01,Probe-HN01,Snapshot-10A,*') {
    throw 'Invalid provisioning sequence.'
}
$ctx.Integration['Initialize-Run10Dependencies']={throw 'Build failed.'}
Assert-Blocked { Initialize-Run10Workstations $ctx } 'Build failed'
if ($events[-1] -ne 'Share-Seal') { throw 'Build permissions not removed.' }
Assert-Blocked { Invoke-Run10ClientAcceptance $ctx E } 'generation'
Assert-Blocked { Invoke-Run10Plan $ctx @(Get-Run10Schedule)[0] } 'sequence'
function Get-Run10Integration($Paths,$Manifest) { @{'Test-Run10Dependencies'={@{ready=$true}}} }
function Assert-McmMedia { }
function Assert-Run10Media { }
function Read-OperatorJson { @{} }
function New-OperatorDirectory { }
function Write-LocalHpcFile($Path,$Content) { $records[$Path]=$Content }
function Invoke-McmTerraform($Paths,$Manifest,$Action) {
    $events.Add($Action)
    if ($Action -eq 'Apply') { throw 'Interrupted apply.' }
}
$events.Clear()
Assert-Blocked { Invoke-Run10Lab @{Work='fake';Media='fake';Handoff='fake'} $m } 'Interrupted apply'
if (($events -join ',') -cne 'Plan,Apply,Boundary,Destroy') { throw 'Missing controlled teardown after failure.' }
$events.Clear()
function Get-Run10Integration { throw 'Missing approved integration.' }
Assert-Blocked { Invoke-Run10Lab @{Work='fake';Media='fake';Handoff='fake'} $m } 'approved integration'
if ($events.Count) { throw 'Terraform started despite missing prerequisites.' }
'PASS 10A-E, 13 compiled plans, 164 steps, four client gates, 65 jobs, 12 fault gates, package lifecycle, deadlines and teardown.'
