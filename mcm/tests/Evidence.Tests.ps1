# Synthetic CM01 ledger. No live client, SQL or Configuration Manager dependency.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../common/Plan.ps1"
. "$PSScriptRoot/../common/Content.ps1"
. "$PSScriptRoot/../orchestration/Rollout.ps1"
$export="$PSScriptRoot/../orchestration/Export-McmResults.ps1"
$base=Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
$ledger="$base/Ledger"
$source="$base/Source"
$ids=@{HN01=1;CN01=2;CN02=3;SQL01=4}
$collections=@{HN01='H0800001';CN01='H0800002';CN02='H0800003';SQL01='H0800004'}
$clock=[datetime]::UtcNow.AddMinutes(-20)

function New-FixtureResult($Step,$Node) {
    $leaf=if ($Step.Generation -eq 'v1') {'C'*40} else {'D'*40}
    $health=@{role=$Node.Substring(0,2);boot=$index+1;thumbprint=$leaf;version='6.3.8364.0'
        domain='hpc.test';validation=2;firewall=$true;sql_tcp='timeout'}
    if ($Step.Reboot) {
        return @{action=$Step.Action;code=0;previousBoot=$index;boot=$index+1;bootChanged=$true;health=$health;reused=$false}
    }
    switch ($Step.Action) {
        Preflight { return @{ready=$true;node=$Node;domain='hpc.test';profile='McmStandard24'} }
        { $_ -in 'Probe','Revoked','Stage' } {
            return @{verdict=@{Probe='CheckIssued';Revoked='CheckRevoked';Stage='Stage'}[$Step.Action]
                ca_thumbprint='A'*40;selfSignedV1=$false;crl_number=if ($Step.Action -eq 'Probe') {2} else {3}
                thumbprint=if ($Step.Action -eq 'Stage') {$leaf} else {'B'*40}}
        }
        { $_ -in 'Check','Retire' } { return @{thumbprint=$leaf;action=$Step.Action;computer=$Node} }
        { $_ -in 'SqlInit','Verify','SqlMachine' } {
            return @{databases=7;windows_auth=$true;empty=$true;dba_revoked=$true
                persisted=$true;machine=($Step.Action -eq 'SqlMachine');service_processes=2}
        }
        Health { return $health }
        Job {
            return @{action='Job';jobs=@(foreach ($target in 'CN01','CN02') {
                $script:jobCounter++
                @{target=$target;allocated_nodes=$target;hostname=$target;exit_code=0
                    identity='HPCLAB\hpcjob';job_id=$script:jobCounter;state='Finished'}
            })}
        }
        { $_ -in 'Automatic','Multi','Sweep' } {
            $count=@{Automatic=1;Multi=8;Sweep=32}[$Step.Action]
            $script:jobCounter++
            return @{
                mode=$Step.Action;job_id=$script:jobCounter;scheduler='HN01';state='Finished'
                identity='HPCLAB\hpcjob';head_state='Offline';head_role='None'
                services=@{HpcScheduler='Running';HpcManagement='Running'}
                computes=@(foreach ($n in 'CN01','CN02') { @{name=$n;state='Online';health='OK'} })
                results=@(foreach ($i in 1..$count) {
                    @{input=$i;square=$i*$i;node=if ($i -eq 1) {'CN01'} else {'CN02'};exit=0}
                })
            }
        }
        default { return @{action=$Step.Action;head='HN01'} }
    }
}

function Assert-Refused($Name,[scriptblock]$Mutation) {
    $path="$ledger/$Name.json"
    $original=[IO.File]::ReadAllText($path)
    $changed=Read-Run08Record $path
    & $Mutation $changed
    [IO.File]::WriteAllText($path,($changed | ConvertTo-Json -Depth 10))
    try {
        try { $null=& $export @params -OutputDirectory "$base/bad" }
        catch {
            if ($_.Exception.Message -notlike 'Run 08 audit failed*' -or (Test-Path "$base/bad")) { throw }
            return
        }
        throw "Expected rejection for $Name"
    } finally { [IO.File]::WriteAllText($path,$original) }
}
function New-Fixture([bool]$Rollback, [bool]$Retire) {
    [void][IO.Directory]::CreateDirectory($ledger)
    [void][IO.Directory]::CreateDirectory($source)
    $plan=[ordered]@{
        Schema=1;SiteCode='H08';RunId=('a'*32);LabId='hpcmcm08-1234abcd'
        Signed=$true;Steps=@(New-McmSteps -ExerciseRollback:$Rollback -Retire:$Retire)
    }
    $body=$plan | ConvertTo-Json -Depth 10 -Compress
    Save-Run08Record "$source/Manifest.json" @{Body=$body}
    $revision=(Get-FileHash "$source/Manifest.json").Hash.ToLowerInvariant()
    [IO.File]::WriteAllText("$source/Plan.json",(Get-McmPlanText $body $revision))
    Save-Run08Record "$ledger/site.json" @{PackageId='H08001FF';SourceVersion=1
        ResourceId=$ids;Collections=$collections;Revision=$revision}
    $script:jobCounter=0
    $index=0
    foreach ($step in $plan.Steps) {
        $complete=@{}
        foreach ($node in $step.Nodes) {
            $index++
            $ts='H081{0:d4}' -f $index
            $advert='H082{0:d4}' -f $index
            $prefix="$ledger/$($step.Id)-$node"
            Save-Run08Record "$prefix-intent.json" @{
                StepId=$step.Id;Revision=$revision;RunId=$plan.RunId;TaskSequenceId=$ts;Node=$node
                CollectionId=$collections[$node];ResourceId=$ids[$node];StartedUtc=$clock.ToString('o')
                ExpiresUtc=$clock.AddMinutes(60).ToString('o')
            }
            Save-Run08Record "$prefix-assigned.json" @{DeploymentId=$advert}
            $complete[$node]=@{Node=$node;RunId=$plan.RunId;StepId=$step.Id;Revision=$revision
                DeploymentId=$advert;TaskSequenceId=$ts;CompletedUtc=$clock.AddSeconds($index).ToString('o')
                Action=$step.Action;Generation=$step.Generation;Success=$true
                Result=(New-FixtureResult $step $node);private='do-not-export'}
        }
        Save-Run08Record "$ledger/$($step.Id)-complete.json" $complete
    }
    return @{SourcePath=$source;LedgerPath=$ledger;ExpectedRevision=$revision}
}
if ($MyInvocation.InvocationName -eq '.') { return } # Also used by the agent transfer tests.
try {
    foreach ($case in @(
        @{rollback=$true;retire=$false;jobs=18;tasks=94;boots=12}
        @{rollback=$false;retire=$true;jobs=16;tasks=92;boots=6}
        @{rollback=$true;retire=$true;jobs=20;tasks=96;boots=12}
    )) {
        $params=New-Fixture $case.rollback $case.retire
        $s=& $export @params -OutputDirectory "$base/optional"
        if ($s.jobs -ne $case.jobs -or $s.tasks -ne $case.tasks -or $s.reboots -ne $case.boots -or
            $s.retired -ne $case.retire -or $s.rollback -ne $case.rollback) { throw 'Wrong optional workload totals.' }
        Remove-Item -LiteralPath $base -Recurse -Force
    }
    $params=New-Fixture $false $false
    $plan=Read-Run08Record "$source/Plan.json"
    $s=& $export @params -OutputDirectory "$base/ok"
    if ($s.jobs -ne 14 -or $s.tasks -ne 90 -or $s.reboots -ne 6 -or $s.CN01 -ne 10 -or $s.CN02 -ne 80 -or
        @(Import-Csv "$base/ok/jobs.csv").Count -ne 90 -or @(Import-Csv "$base/ok/reboots.csv").Count -ne 6) {
        throw 'Incorrect result count or distribution.'
    }
    # Compare against published 07B evidence, independently of the plan builder.
    # Keep scheduler placement and timestamps free. Synthetic IDs count from one
    # like the fresh reference cluster. Live acceptance only requires unique IDs.
    $ref = "$PSScriptRoot/../../docs/experiment-logs/20261220-07/B"
    $reference = @(Import-Csv "$ref/jobs.csv")
    $actual = @(Import-Csv "$base/ok/jobs.csv")
    if ($reference.Count -ne $actual.Count) { throw 'Reference task count differs.' }
    foreach ($i in 0..($reference.Count-1)) {
        foreach ($field in 'generation','job_id','scenario','requested_node','identity','state','exit_code','input','square') {
            if ($reference[$i].$field -cne $actual[$i].$field) { throw "07B row $i differs in $field." }
        }
    }
    $actions = @('Setup','Configure','Join','Job','Drain','Switch','Resume','Workloads')
    $observed = foreach ($event in Import-Csv "$ref/events.csv") {
        if ($event.action -notin $actions) { continue }
        $action = if ($event.action -eq 'Workloads') { $event.mode } else { $event.action }
        "$action/$($event.node)"
    }
    $scheduled = foreach ($item in $plan.Steps) {
        if ($item.Action -in ($actions + @('Automatic','Multi','Sweep'))) {
            foreach ($node in $item.Nodes) { "$($item.Action)/$node" }
        }
    }
    if (($observed -join ',') -cne ($scheduled -join ',')) { throw 'HPC action order differs from 07B.' }
    Write-Host 'PASS 07B HPC action order and 90 task rows against published reference evidence'
    if (Get-ChildItem "$base/ok" | Select-String 'HPCLAB|H08[0-9]{5}|[0-9a-f]{32}|do-not-export|thumbprint') {
        throw 'Internal identifier exposed.'
    }
    Assert-Refused '13-jobs-complete' { param($v) $v.HN01.Result.jobs[1].job_id=1 }
    Assert-Refused '06-head-complete' { param($v) $v.HN01.Result.bootChanged=$false }
    Assert-Refused '05-sql-complete' { param($v) $v.SQL01.Result.dba_revoked=$false }
    Assert-Refused '01-preflight-CN01-intent' { param($v) $v.ResourceId=99 }
    $last=($plan.Steps | Where-Object { $_.Action -eq 'Sweep' -and $_.Generation -eq 'v2' }).Id+'-complete'
    Assert-Refused $last { param($v) $v.HN01.Result.results[0].node='CN02' }
    Assert-Refused $last { param($v) $v.HN01.Result.results[1].square=5 }
    Assert-Refused $last { param($v) $v.HN01.Result.results[0].node='=bad' }
    Remove-Item -LiteralPath "$ledger/$last.json"
    try { $null=& $export @params -OutputDirectory "$base/bad"; throw 'Partial ledger accepted.' }
    catch { if ($_.Exception.Message -notlike 'Run 08 audit failed*' -or (Test-Path "$base/bad")) { throw } }
    'PASS offline evidence audit, four profiles, baseline 14 simulated jobs / 90 tasks, 6 boots, negative cases and output allowlist'
} finally {
    if (Test-Path -LiteralPath $base) { Remove-Item -LiteralPath $base -Recurse -Force }
}
