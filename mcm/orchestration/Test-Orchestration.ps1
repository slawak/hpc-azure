# No Configuration Manager provider or Azure access required.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Checks.ps1"
. "$PSScriptRoot/Provider.ps1"
. "$PSScriptRoot/Rollout.ps1"
. "$PSScriptRoot/../common/Plan.ps1"
function Expect-Failure([scriptblock]$Block, $Reason) {
    try { & $Block }
    catch {
        if ($_.Exception.Message -notmatch $Reason) { throw }
        return
    }
    throw "Negative test failed for $Reason"
}

$plan = [pscustomobject]@{
    Schema=1; LabId='hpcmcm08-1234abcd'; SiteCode='H08'; RunId='a'*32; Revision='b'*64
    Signed=$true; Steps=@(New-McmSteps)
}
$ids = @{HN01=1;CN01=2;CN02=3;SQL01=4}
Assert-Run08Plan $plan $ids $plan.Revision '01-preflight'
$bad = $ids.Clone()
$bad.SQL01 = 1
Expect-Failure { Assert-Run08Plan $plan $bad $plan.Revision '01-preflight' } 'distinct'
$bad.DC01 = 5
Expect-Failure { Assert-Run08Plan $plan $bad $plan.Revision '01-preflight' } 'precisely'
Expect-Failure { Assert-Run08Plan $plan $ids $plan.Revision '99-invalid' } 'stop step'
Expect-Failure { Assert-Run08Id 'SMS00001' } 'external'
$member = @{Name='HN01';ResourceID=1}
Assert-Run08Members @($member) HN01 1
Expect-Failure { Assert-Run08Members @($member,$member) HN01 1 } 'membership'
Expect-Failure { Assert-Run08Members @($member) HN01 77 } 'membership'
$sample = @{CollectionId='H0800001';TaskSequenceId='H080001A'; DeploymentId='H082000A';ResourceId=1;Node='HN01'
    StartedUtc=[datetime]::UtcNow.AddMinutes(-1); ExpiresUtc=[datetime]::UtcNow.AddMinutes(2)}
$row = @{DeploymentID=$sample.DeploymentId; PackageID=$sample.TaskSequenceId; DeviceID=1
    CollectionID=$sample.CollectionId; DeviceName='HN01'; StatusType=1}
if (!(Test-Run08Completion @($row) $sample)) { throw 'Expected final success.' }
if (Test-Run08Completion @() $sample) { throw 'No completion yet.' }
Expect-Failure { Test-Run08Completion @($row,$row) $sample } 'Multiple executions'
$row.DeviceID=2
Expect-Failure { Test-Run08Completion @($row) $sample } 'Unexpected target'
$row.DeviceID=1
$row.StatusType=2
if (Test-Run08Completion @($row) $sample) { throw 'In progress is not complete.' }
$row.StatusType=5
Expect-Failure { Test-Run08Completion @($row) $sample } 'failed'
$receipt = @{
    RunId=$plan.RunId;StepId='01-preflight';Action='Preflight';Generation='v1'
    Node='HN01';Revision=$plan.Revision;Success=$true;CompletedUtc=[datetime]::UtcNow;Result=@{ok=$true}
    TaskSequenceId=$sample.TaskSequenceId;DeploymentId=$sample.DeploymentId
}
Assert-Run08Receipt $receipt $plan $plan.Steps[0] $sample
foreach ($field in 'RunId','StepId','Node','Revision','TaskSequenceId','Generation','DeploymentId','Success') {
    $changed = $receipt.Clone()
    $changed[$field] = 'stale'
    Expect-Failure { Assert-Run08Receipt $changed $plan $plan.Steps[0] $sample } 'Foreign'
}
$receipt.CompletedUtc=[datetime]::UtcNow.AddHours(-2)
Expect-Failure { Assert-Run08Receipt $receipt $plan $plan.Steps[0] $sample } 'window'

# Check the actual publisher options with a narrowly scoped provider simulation.
$sequenceNames = @(foreach ($step in $plan.Steps) {
    foreach ($node in $step.Nodes) { Get-Run08SequenceName $plan $step $node }
})
if (@($sequenceNames | Sort-Object -Unique).Count -ne 64 -or
    @($sequenceNames | Where-Object { $_.Length -gt 50 }).Count) { throw 'Invalid CM sequence names.' }
& {
    function Get-CMPackage {
        param($Id)
        if ($Id -ne 'H080001A') { throw 'Incorrect package.' }
        @{ Name="H08-$($plan.RunId)";Description=$plan.Revision;SourceVersion=4
            PkgSourcePath=('\\CM01.hpc.test\Hpc08Source$\' + $plan.RunId) }
    }
    function Get-CimInstance {
        param($ClassName,$Namespace,$Filter)
        if ($Namespace -ne 'root\SMS\site_H08' -or $Filter -ne "PackageID='H080001A'") {
            throw 'Unexpected SMS query scope.'
        }
        switch ($ClassName) {
            'SMS_PackageStatusDistPointsSummarizer' {
                @{ State=0; SiteCode='H08'; SourceVersion=4; ServerNALPath=$server }
            }
            'SMS_Advertisement' {
                @{ CollectionID=$collection; AdvertisementID='H082000A' }
            }
            default { throw 'Unexpected provider class.' }
        }
    }
    function Get-CMTaskSequence {
        param($TaskSequencePackageId)
        @{PackageID=$TaskSequencePackageId}
    }
    function New-CMTaskSequenceDeployment {
        [CmdletBinding(SupportsShouldProcess)]
        param($InputObject,$CollectionId,$Availability,$DeployPurpose,$ScheduleEvent,$DeadlineDateTime,
            $RerunBehavior,$DeploymentOption,$AllowFallback,$AllowSharedContent,$RunFromSoftwareCenter,
            $ShowTaskSequenceProgress,$InternetOption)
        if ($InputObject.PackageID -ne 'H080001A' -or $CollectionId -ne 'H0800001' -or
            $Availability -ne 'Clients' -or $DeployPurpose -ne 'Required' -or
            $ScheduleEvent -ne 'AsSoonAsPossible' -or $DeadlineDateTime -le (Get-Date) -or
            $RerunBehavior -ne 'NeverRerunDeployedProgram' -or
            $DeploymentOption -ne 'DownloadAllContentLocallyBeforeStartingTaskSequence' -or
            $AllowFallback -or $AllowSharedContent -or $RunFromSoftwareCenter -or $InternetOption) {
            throw 'Unexpected deployment parameters.'
        }
    }
    $server='["Display=\\CM01.hpc.test\"]MSWNET:["SMS_SITE=H08"]\\CM01.hpc.test\'
    if ((Wait-Run08Distribution $plan 'H080001A') -ne 4) { throw 'Invalid source version.' }
    $server='\\CM01\'
    if ((Wait-Run08Distribution $plan 'H080001A') -ne 4) { throw 'Unexpected short site name.' }
    $server='["Display=\\CM01.hpc.test\"]MSWNET:["SMS_SITE=H08"]\\other.hpc.test\'
    Expect-Failure { Wait-Run08Distribution $plan 'H080001A' } 'distribution point'
    $server='\\other.hpc.test\'
    Expect-Failure { Wait-Run08Distribution $plan 'H080001A' } 'distribution point'
    $collection='H0800001'
    Start-Run08Assignment $sample
    if ((Get-Run08DeploymentId $sample) -ne 'H082000A') { throw 'Wrong deployment ID.' }
    $collection='SMS00001'
    Expect-Failure { Get-Run08DeploymentId $sample } 'wrong deployment'
}

# Model only the provider boundary. Real script controls the order, status gates,
# receipt correlation, restart actions, pause, recovery and immutable ledger.
function Get-CMTaskSequence { param($Name) }
function New-CMTaskSequence {
    param($Name,[switch]$CustomTaskSequence,$Description)
    if (!$CustomTaskSequence -or $Description -cne $plan.Revision) { throw 'Wrong task sequence.' }
    $script:index++
    return @{PackageID=('H08{0:D5}' -f $script:index)}
}
function New-CMTSStepRunPowerShellScript {
    param($PackageId,$ScriptName,$Name,$Parameter,$ExecutionPolicy,$TimeoutMins,$SuccessCode)
    if ($ScriptName -ne 'Invoke-Step.ps1' -or $ExecutionPolicy -ne 'AllSigned' -or
        $Parameter -notlike "*-ExpectedRevision $($plan.Revision) *") { throw 'Unexpected execution policy or script.' }
    if ($Parameter -like '*-Phase Verify') { return 'Verify' }
    return 'Execute'
}
function New-CMTSStepReboot {
    param($Name,$RunAfterRestart)
    if ($RunAfterRestart -ne 'HardDisk') { throw 'Invalid reboot.' }
    'Restart'
}
function Add-CMTaskSequenceStep {
    param($InputObject,$Step)
    $script:lastActions = $Step -join ','
}
function Wait-Run08Distribution { return 1 }
function Assert-Run08Collection { }
function Get-Run08DeploymentId { param($Assignment) $Assignment.TaskSequenceId.Replace('H080','H082') }
function Start-Run08Assignment {
    param($Assignment)
    $script:issued.Add("$($Assignment.StepId)-$($Assignment.Node)")
    $stepNow = $plan.Steps | Where-Object Id -eq $Assignment.StepId
    $expected = if ($stepNow.Reboot) { 'Execute,Restart,Verify' } else { 'Execute' }
    if ($script:lastActions -ne $expected) { throw 'Incorrect sequence authoring.' }
    $advert = Get-Run08DeploymentId $Assignment
    $status[$advert] = @{
        PackageID=$Assignment.TaskSequenceId;DeploymentID=$advert;CollectionID=$Assignment.CollectionId
        DeviceID=$Assignment.ResourceId;DeviceName=$Assignment.Node;StatusType=1
    }
    $leaf = if ($stepNow.Generation -eq 'v1') { 'C'*40 } else { 'D'*40 }
    $payload = @{ready=$true;node=$Assignment.Node;domain='hpc.test';profile='McmStandard24'}
    if ($stepNow.Action -in 'Probe','Revoked','Stage') {
        $payload = @{
            verdict=@{Probe='CheckIssued';Revoked='CheckRevoked';Stage='Stage'}[$stepNow.Action]
            ca_thumbprint='A'*40; selfSignedV1=$false; crl_number=3; thumbprint='B'*40
        }
        if ($stepNow.Action -eq 'Probe') { $payload.crl_number=2 }
        if ($stepNow.Action -eq 'Stage') { $payload.thumbprint=$leaf }
    }
    if ($stepNow.Action -eq 'Check') { $payload.thumbprint=$leaf }
    if ($stepNow.Action -in 'SqlInit','Verify','SqlMachine') {
        $payload=@{databases=7; windows_auth=$true; empty=$true; dba_revoked=$true
            persisted=$true; machine=($stepNow.Action -eq 'SqlMachine'); service_processes=2}
    }
    if ($stepNow.Reboot) { $payload=@{code=3010;boot=2;previousBoot=1;bootChanged=$true} }
    $out = @{
        DeploymentId=$advert;TaskSequenceId=$Assignment.TaskSequenceId
        Node=$Assignment.Node;RunId=$plan.RunId;StepId=$stepNow.Id;Action=$stepNow.Action
        Revision=$plan.Revision;Generation=$stepNow.Generation;CompletedUtc=[datetime]::UtcNow.ToString('o')
        Result=$payload;Success=$true
    }
    Save-Run08Record "$testRoot/Evidence/$($Assignment.Node)/$($plan.RunId)-$($stepNow.Id).json" $out
}
function Get-CimInstance {
    param($Namespace,$ClassName,$Filter,$Property)
    if ($ClassName -ne 'SMS_ClassicDeploymentAssetDetails' -or $Filter -notmatch "^DeploymentID='(H08[0-9]{5})'$") {
        throw 'Unexpected provider call.'
    }
    $status[$Matches[1]]
}

$testRoot = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
$script:index=0
$script:issued=[Collections.Generic.List[string]]::new()
$status = @{}
$site = [pscustomobject]@{
    PackageId='H08001FF'; SourceVersion=1; ResourceId=$ids
    Collections=@{HN01='H0800001';CN01='H0800002';CN02='H0800003';SQL01='H0800004'}
}
try {
    [void][IO.Directory]::CreateDirectory("$testRoot/Ledger")
    foreach ($node in $ids.Keys) { [void][IO.Directory]::CreateDirectory("$testRoot/Evidence/$node") }
    $stop = $plan.Steps[-1].Id
    Invoke-Run08Barriers $plan $site $testRoot 60 $stop 6>$null
    if ($issued.Count -ne 4) { throw 'Preflight pause skipped.' }
    Invoke-Run08Barriers $plan $site $testRoot 60 $stop 6>$null
    if ($issued.Count -ne 7) { throw 'Probe pause skipped or deployment replayed.' }
    $bad = Read-Run08Record "$testRoot/Ledger/02-probe-complete.json"
    $bad.CN01.Result.thumbprint='E'*40
    Expect-Failure { Assert-Run08Results $plan $plan.Steps[1] @{HN01=$bad.HN01;CN01=$bad.CN01;CN02=$bad.CN02} $testRoot } 'different or invalid'
    Invoke-Run08Barriers $plan $site $testRoot 60 $stop 6>$null
    if ($issued.Count -ne 13) { throw 'SQL authorization pause skipped.' }
    Invoke-Run08Barriers $plan $site $testRoot 60 $stop 6>$null
    if ($issued.Count -ne 14) { throw 'Post-SQL authorization pause skipped.' }
    Invoke-Run08Barriers $plan $site $testRoot 60 $stop 6>$null
    Invoke-Run08Barriers $plan $site $testRoot 60 $stop 6>$null
    $expected = foreach ($s in $plan.Steps) { foreach ($n in $s.Nodes) { "$($s.Id)-$n" } }
    if (($expected -join ',') -cne ($issued -join ',')) { throw 'Omitted, reordered or repeated deployment.' }
    $badSql = Read-Run08Record "$testRoot/Ledger/05-sql-complete.json"
    $badSql.SQL01.Result.dba_revoked = $false
    Expect-Failure { Assert-Run08Results $plan $plan.Steps[4] @{SQL01=$badSql.SQL01} $testRoot } 'withdrawal'
    Remove-Item -LiteralPath "$testRoot/Evidence/HN01/$($plan.RunId)-01-preflight.json"
    Expect-Failure { Invoke-Run08Barriers $plan $site $testRoot 60 $stop 6>$null } 'No confirmed success'
    Write-Output "PASS Run 08 coordinator, $($issued.Count) simulated assignments, replay and negative cases"
} finally {
    if ([IO.Directory]::Exists($testRoot)) { [IO.Directory]::Delete($testRoot,$true) }
}
