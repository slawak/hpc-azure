#requires -Version 7.4
# Exercise the exact client verification, with only AD and scheduler responses mocked.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root="$PSScriptRoot/../run10"
. "$root/ClientTransport.ps1"
$problems=$null
$ast=[Management.Automation.Language.Parser]::ParseFile("$root/Client.ps1",[ref]$null,[ref]$problems)
if ($problems) { throw "Client parse failed: $problems" }
foreach ($definition in $ast.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.FunctionDefinitionAst] }) {
    . ([scriptblock]::Create($definition.Extent.Text))
}
function Reject([scriptblock]$Test,$Pattern) {
    try { $null=& $Test } catch {
        if ($_.Exception.Message -like $Pattern) { return }
        throw
    }
    throw "Accepted an invalid case: $Pattern"
}
$runId=[guid]::NewGuid().ToString('N')
$thumb='f'*40
$cases=@(Get-Run10ClientTests $runId B $thumb)
$second=@(Get-Run10ClientTests $runId C $thumb)
if ($cases.Count -ne 6 -or @($cases.Token+$second.Token | Sort-Object -Unique).Count -ne 12 -or
    ($cases.Target -join ',') -cne 'CN01,CN02,,,,' -or
    ($cases.Token -join ',') -cne (@(Get-Run10ClientTests $runId B $thumb).Token -join ',')) { throw 'Broken correlation.' }
$account='HPCLAB\hpcsubmit'
$denied='HPCLAB\hpcdenied'
$members=@([pscustomobject]@{Name='HPCLAB\hpcsetup';Role='Administrator'})
function Get-HpcMember($Scheduler) { $script:members }
function Add-HpcMember($Scheduler,$Name,$Role) {
    if ($Name -cne $script:account -or $Role -cne 'User' -or $Scheduler -cne 'HN01') { throw 'Broad permission.' }
    $script:members+=[pscustomobject]@{Name=$Name;Role=$Role}
}
function Get-Run10Sid($Name) { $Name }
function Get-Run10Groups($Sam,$Sid) { 'Domain Users'; "Nested-$Sam" }
$script:templatePrincipal='Domain Users'
function Get-Run10TemplateAcl {
    @{Owner=@{Value='Administrator'};DiscretionaryAcl=@(
        @{AceQualifier='AccessAllowed';SecurityIdentifier=@{Value=$script:templatePrincipal}}
    )}
}
Reject { Assert-Run10EffectiveAccess @(@{Name='Nested-hpcdenied';Role='User'}) } '*inherited*'
Reject { Assert-Run10EffectiveAccess @(@{Name='Nested-hpcsubmit';Role='Administrator'}) } '*inherited*'
$script:templatePrincipal='Nested-hpcdenied'
Reject { Assert-Run10EffectiveAccess $members } '*template grant*'
$script:templatePrincipal='Domain Users'
$names=[Security.Cryptography.X509Certificates.SubjectAlternativeNameBuilder]::new()
foreach ($node in 'HN01','CN01','CN02') {
    $names.AddDnsName($node)
    $names.AddDnsName("$node.hpc.test")
}
Assert-Run10PeerNames $names.Build().RawData
$names.AddDnsName('other.hpc.test')
Reject { Assert-Run10PeerNames $names.Build().RawData } '*unexpected scheduler name*'
Reject { Assert-Run10PeerNames ([byte[]](48,0)) } '*missing scheduler DNS names*'
Initialize-Run10ClientAccount
Initialize-Run10ClientAccount
if ($members.Count -ne 2) { throw 'Repeated membership grant.' }
$members+=[pscustomobject]@{Name=$denied;Role='User'}
Reject { Initialize-Run10ClientAccount } '*negative account*'
$members=$members[0..1]
$profileData=[pscustomobject]@{Head='HN01';Domain='hpc.test'}
$reports=@(for ($i=0;$i -lt 5;$i++) {
    $count=@(1,1,1,8,32)[$i]
    [pscustomobject]@{
        JobId=100+$i; Name="HpcClient-$($cases[$i].Token)"; Head='HN01'; Owner=$account; RunAsUser=$account
        State='Finished'; Scenario=$cases[$i].Scenario; SubmittedUtc=[datetime]::UtcNow.ToString('o')
        Id=100+$i
        Tasks=@(foreach ($iTask in 1..$count) {
            $node=if ($i -lt 2) { $cases[$i].Target } else { 'CN0'+(1+$iTask%2) }
            [pscustomobject]@{Input=$iTask;Node=$node;Result=$iTask*$iTask;ExitCode=0}
        })
    }
})
$negative=[pscustomobject]@{
    Account=$denied; Name="HpcClient-$($cases[5].Token)"; Head='HN01'
    Stage='Submit'; Outcome='DeniedPendingHeadReview'; SchedulerCode=-2147220981
}
$jobs=$reports
function Get-HpcJob($Scheduler,$State) { $script:jobs }
function Get-HpcClientJobReport($Profile,$Account,$Token,$Scenario,$Computes,$Target,$ExpectedId) {
    $row=$script:reports[$ExpectedId-100]
    if ($row.Scenario -cne $Scenario -or $row.Name -cne "HpcClient-$Token") { throw 'Wrong reference.' }
    $row
}
$peer=@{Host='HN01.hpc.test';Port=443;RootSha256='1'*64;LeafSha256='e'*64;Chain='Online'}
$pair=Compress-Run10ClientResult @{Positive=@{Peer=$peer;Account=$account;Reports=$reports;SqlProbe='Timeout'};Negative=$negative}
$restored=Expand-Run10ClientResult $pair
$positive=$restored.Positive
$review={ Confirm-Run10ClientJobs $profileData $cases $account $denied $positive $negative }
$checked=@(& $review)
if ($checked.Count -ne 5 -or @($checked | ForEach-Object Tasks).Count -ne 43) { throw 'Missing jobs or tasks.' }
$jobs=$reports+@($negative)
Reject $review '*denied account isolation*'
$jobs=$reports
$positive.Reports[4].Tasks[31].Result=0
Reject $review '*results differ*'
$positive.Reports[4].Tasks[31].Result=1024
$positive.SqlProbe='Connected'
Reject $review '*unconfirmed*'
$positive.SqlProbe='Timeout'
$negative.SchedulerCode=-1
Reject $review '*unconfirmed*'
$negative.SchedulerCode=-2147220981
$requests=[Collections.Generic.List[string]]::new()
function Invoke-McmRemote($Context,$Node,$Action,$Payload) {
    if ($Action -ne 'Run10Client') { throw 'Unexpected action.' }
    $script:requests.Add($Node)
    if ($Node -eq 'CL01') { return @{ready=$true;Evidence=$script:pair} }
    if ($Payload.ContainsKey('Authorize')) {
        return @{ready=$true;Evidence=Compress-Run10ClientResult @{ready=$true;Generation='B';Account=$script:account;Thumbprint=$script:thumb}}
    }
    if ($Payload.Evidence -cne $script:pair) { throw 'Wrong evidence.' }
    return @{ready=$true;Evidence=Compress-Run10ClientResult @{Reports=$script:checked;Jobs=5;Tasks=43;Peer=$script:peer}}
}
function Assert-McmOk($Result) { if (!$Result.ready) { throw 'Unready.' } }
$result=Invoke-Run10ClientCheck @{Leaves=@{B=$peer.LeafSha256}} B $thumb
if ($result.Reports.Count -ne 5 -or ($requests -join ',') -ne 'HN01,CL01,HN01') { throw 'Wrong transport.' }
Reject { Invoke-Run10ClientCheck @{Leaves=@{B='d'*64}} B $thumb } '*approved peer*'
$peer.RootSha256='f'*64
Reject { Invoke-Run10ClientCheck @{Leaves=@{B=$peer.LeafSha256}} B $thumb } '*in transit*'
$dir=[IO.Directory]::CreateTempSubdirectory('probe-')
try {
    function Get-HpcClientProbeDirectory { $dir.FullName }
    function Read-HpcJson($Path) { [IO.File]::ReadAllText($Path) | ConvertFrom-Json }
    $null=[IO.Directory]::CreateDirectory("$dir/HPC-ClientProbes")
    $intent="$dir/HPC-ClientProbes/$($cases[0].Token).json"
    $entry=@{Name="HpcClient-$($cases[0].Token)";Head='HN01';Scenario='Pinned';Target='CN01';Negative=$false}
    [IO.File]::WriteAllText($intent,($entry | ConvertTo-Json))
    $modes=@(foreach ($case in $cases[0..4]) { Get-Run10JobMode $case $profileData 'fixture' })
    if ($modes[0].ContainsKey('Credential') -or ($modes.Mode -join ',') -cne 'ReadJob,Submit,Submit,Submit,Submit') {
        throw 'Interrupted first submission was not recovered read-only.'
    }
    $entry.Name="HpcClient-$($cases[1].Token)"
    [IO.File]::WriteAllText($intent,($entry | ConvertTo-Json))
    Reject { Get-Run10JobMode $cases[0] $profileData 'fixture' } '*changed client job intent*'
    $request=Get-Run10ProbeInput $runId Submit @{Thumbprint=$thumb;Generation='B'}
    [IO.File]::WriteAllText("$dir/Input.json",$request)
    $changed=Get-Run10ProbeInput $runId Submit @{Thumbprint=$thumb;Generation='C'}
    Reject { Get-Run10SavedProbe $dir.FullName $changed } '*changed client task*'
    if (Get-Run10SavedProbe $dir.FullName $request) { throw 'Interrupted task accepted.' }
    $script:poll=0
    function Start-Sleep { param($Seconds) }
    function Get-ScheduledTask {
        $script:poll++
        if ($script:poll -eq 1) { return @{State='Running'} }
        @{State='Ready'}
    }
    function Get-ScheduledTaskInfo {
        if ($script:poll -lt 2) { throw 'Stale outcome queried.' }
        @{LastTaskResult=0; LastRunTime=[datetime]::Now}
    }
    [IO.File]::WriteAllText("$dir/Result.json",($positive|ConvertTo-Json -Depth 12))
    $result=Wait-Run10Probe 'test' $dir.FullName ([datetime]::UtcNow.AddSeconds(5))
    $again=Get-Run10SavedProbe $dir.FullName $request
    if ($result.Reports.Count -ne 5 -or $again.Reports[0].JobId -ne 100) { throw 'Wrong retained task result.' }
} finally { $dir.Delete($true) }
'PASS Run 10 client, typed denial, roles, 5 jobs, 43 tasks, evidence correlation and compressed transport.'
