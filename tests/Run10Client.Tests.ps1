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
$pair=Compress-Run10ClientResult @{Positive=@{Account=$account;Reports=$reports;SqlProbe='Timeout'};Negative=$negative}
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
    return @{ready=$true;Evidence=Compress-Run10ClientResult @{Reports=$script:checked;Jobs=5;Tasks=43}}
}
function Assert-McmOk($Result) { if (!$Result.ready) { throw 'Unready.' } }
$result=Invoke-Run10ClientCheck @{} B $thumb
if ($result.Reports.Count -ne 5 -or ($requests -join ',') -ne 'HN01,CL01,HN01') { throw 'Wrong transport.' }
'PASS Run 10 client, typed denial, roles, 5 jobs, 43 tasks, evidence correlation and compressed transport.'
