#requires -Version 7.4
# Exercise the real private journal, routes, recovery ordering and interruption
# handling. Replace the ARM boundary in this test process only.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath("$PSScriptRoot/..")
. "$root/mcm/tests/Fixtures.ps1"
. "$root/run10/Schedule.ps1"
. "$root/run10/TrialEvidence.ps1"
$module=Import-Module "$root/run10/Run10Fixtures.psm1" -Force -PassThru
$names=@((Get-Run10Trials).Keys)
if ($names.Count -ne 12 -or 'AgentDown' -in $names -or
    ($module.ExportedFunctions.Keys|Sort-Object) -join ',' -cne
    'InvokeRun10Fixture,RestoreRun10Packages,SaveRun10Baseline,SaveRun10Packages,TestRun10Baseline,TestRun10Fixtures') {
    throw 'Unexpected public recovery surface.'
}
& $module {
    param($names)
    if (($script:Trials -join ',') -cne ($names -join ',')) { throw 'Trial set changed.' }
    $public=@{Action='RestoreSql';Node='SQL01';Nonce='b'*32;Run='a'*32}
    $source=New-FixtureScript $public
    $guest=[scriptblock]::Create($source)
    if ($source -match 'runAsPassword|Invoke-Expression|Start-AzVM' -or
        $source -notmatch 'RESTORE VERIFYONLY' -or $source -notmatch 'COPY_ONLY,CHECKSUM' -or
        $source -notmatch 'Invoke-HpcOperations' -or $source -notmatch 'Wait-HpcAssignment') { throw 'Unexpected guest source.' }
    foreach ($literal in $guest.Ast.FindAll({
        param($item)
        $item -is [Management.Automation.Language.StringConstantExpressionAst] -and $item.StringConstantType -eq 'SingleQuotedHereString'
    },$true)) { $null=[scriptblock]::Create($literal.Value) }
    $wire=$public.Clone()
    $wire.Result=@{OnlineDatabases=7}
    $body='FIXTURE:'+ [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($wire|ConvertTo-Json -Compress)))
    $view=[pscustomobject]@{executionState='Succeeded';exitCode=0;output=$body}
    if ((Read-FixtureAnswer $view $public).OnlineDatabases -ne 7) { throw 'Missing observation.' }
    $view.output=$body.Insert(40,[Environment]::NewLine)
    if ((Read-FixtureAnswer $view $public).OnlineDatabases -ne 7) { throw 'Wrapped ARM result.' }
    foreach ($key in 'Run','Node','Action','Nonce') {
        $other=$public.Clone();$other[$key]='foreign'
        try { $null=Read-FixtureAnswer $view $other;throw 'Accepted replay.' }
        catch { if ($_.Exception.Message -notlike 'Stale*') { throw } }
    }
    foreach ($row in 'SaveSql/HN01','SqlDown/CM01','RestoreSql/OPS01','DamagedSetup/DC01','ReadProbe/HN01',
        'ClientProbe/CA01','ReadQueue/CL01','BeginRotation/CN02','Shell/HN01','Health/../HN01') {
        $action,$target=$row.Split('/',2)
        try { $null=Get-FixtureRoute $action $target;throw 'Unsafe guest selection.' }
        catch { if ($_.Exception.Message -notlike 'Forbidden*') { throw } }
    }
} $names
$run=[guid]::NewGuid().ToString('N')
$end=[datetimeoffset]::UtcNow.ToUnixTimeSeconds()+3600
Assert-Blocked { InvokeRun10Fixture $run AgentDown ('a'*32) $end } 'Unknown trial'
Assert-Blocked { InvokeRun10Fixture $run Rotation ('a'*32) $end } 'Invalid trial'
Assert-Blocked { TestRun10Fixtures $run 'other' $end @{} @{} } 'Wrong Run 10'
if (!$IsLinux) { 'PASS bounded guest source and recovery API. Skip Linux private directories.';return }
. "$root/mcm/agent/sandbox/Sandbox.ps1"
$dir=[IO.Directory]::CreateTempSubdirectory().FullName
try {
    $tf=New-TestInventory
    $lab=$tf.lab.value
    foreach ($node in 'CL01','OPS01') {
        $lab.vm_names|Add-Member NoteProperty $node "$($lab.lab_id)-$node"
        $lab.vm_ids|Add-Member NoteProperty $node ([guid]::NewGuid().ToString())
        $lab.private_ips|Add-Member NoteProperty $node (@{CL01='10.77.0.8';OPS01='10.77.0.9'}[$node])
        $lab.vm_sizes|Add-Member NoteProperty $node 'Standard_D2s_v5'
    }
    Write-LocalHpcFile "$dir/lab.json" ($tf|ConvertTo-Json -Depth 6)
    # Exercise the actual request builder and poller with a local ARM transport.
    New-OperatorDirectory "$dir/src"
    Write-LocalHpcFile "$dir/src/Azure.ps1" @'
function Start-Sleep { param([int]$Seconds) }
function Invoke-LabArm($Subscription,$Method,$Uri,$Body,$DeadlineUtc,[switch]$AllowMissing) {
    $s=$script:F
    $group="https://management.azure.com/subscriptions/$Subscription/resourceGroups/rg-$($s.Lab)"
    $vm="$group/providers/Microsoft.Compute/virtualMachines/$($s.Lab)-ops01"
    if ($Subscription -cne $s.Subscription -or $DeadlineUtc -gt $s.End) { throw 'Wrong ARM scope.' }
    if ($Method -ceq 'GET' -and $Uri -ceq ($group+'?api-version=2022-09-01')) {
        return @{location='swedencentral';tags=@{hpcRun='10';hpcLab=$s.Lab;hpcLease=$s.Lease;hpcCleanup='Agent';hpcImageVersion=$s.Image}}
    }
    if ($Method -ceq 'GET' -and $Uri -ceq ($vm+'?api-version=2025-04-01')) {
        return @{name="$($s.Lab)-ops01";tags=@{lab_id=$s.Lab};location='swedencentral'
            properties=@{vmId=$s.TestId;osProfile=@{computerName='OPS01'};provisioningState='Succeeded'}}
    }
    if (!$Uri.StartsWith("$vm/runCommands/hpc-10-") -or $Uri -cnotmatch '/hpc-10-([a-f0-9]{32})\?api-version=2025-04-01') {
        throw 'Unexpected command URI.'
    }
    $nonce=$Matches[1]
    if ($Method -ceq 'PUT') {
        $s.Sends++
        if ($Body.properties.runAsUser -cne 'HPCLAB\McmAdmin' -or
            $Body.properties.runAsPassword -cne $s.Creds.mcm_admin_password -or
            $Body.properties.source.script.Contains($s.Creds.mcm_admin_password)) { throw 'Secret in script or wrong identity.' }
        if ($s.FailPut) { throw 'Lost PUT.' }
        $s.Last=$Uri
        return
    }
    if ($Method -ceq 'GET' -and $Uri -ceq ($s.Last+'&$expand=instanceView')) {
        $message=@{Nonce=$nonce;Run=$s.Run;Node='OPS01';Action='Approval';Result=@{Pin='a'*40}}
        $bytes=[Text.Encoding]::UTF8.GetBytes(($message|ConvertTo-Json -Compress))
        return @{properties=[pscustomobject]@{provisioningState='Succeeded';instanceView=[pscustomobject]@{
            executionState='Succeeded';exitCode=0;output='FIXTURE:'+ [Convert]::ToBase64String($bytes)}}}
    }
    if ($Method -ceq 'DELETE' -and $Uri -ceq $s.Last) { $s.Cleaned=$true;return }
    throw 'Unexpected transport call.'
}
'@
    & $module {
        param($dir,$root,$run,$lab,$end)
        . "$root/mcm/agent/sandbox/Sandbox.ps1"
        $script:F=@{Run=$run;End=$end;Deadline=$end;Folder=$dir;Source=$dir;Image='1.2.3';Lease=[guid]::NewGuid().ToString()
            Vms=@{OPS01=$lab.vm_ids.OPS01};Station='c'*64;RootSha256='d'*64;Subscription=$lab.subscription_id
            Lab=$lab.lab_id;Creds=@{mcm_admin_password=[guid]::NewGuid().ToString('N')};Token='b'*32;Trace=@()
            Sends=0;FailPut=$false;Cleaned=$false;TestId=[guid]::NewGuid().ToString()}
        try { $null=Invoke-FixtureGuest Approval OPS01;throw 'Accepted replaced VM.' }
        catch { if ($_.Exception.Message -cne 'Recovery VM changed.') { throw } }
        if ($script:F.Sends) { throw 'Write before VM-ID validation.' }
        $script:F.TestId=$lab.vm_ids.OPS01
        $result=Invoke-FixtureGuest Approval OPS01
        if ($result.Pin -cne 'a'*40 -or !$script:F.Cleaned -or $script:F.Trace.Count -ne 1) { throw 'Wrong ARM reply.' }
        $script:F.FailPut=$true
        try { $null=Invoke-FixtureGuest Approval OPS01;throw 'Silently lost response.' }
        catch { if ($_.Exception.Message -cne 'Lost PUT.' -or $script:F.Sends -ne 2) { throw } }
    } $dir $root $run $lab $end
    $state=@{Run=$run;Lab=$lab.lab_id;Subscription=$lab.subscription_id;End=$end+5;Folder=$dir
        Id=[guid]::NewGuid().ToString('N');Inventory="$dir/lab.json";Source=$root}
    & $module {
        param($state)
        $script:F=$state
        $script:Calls=[Collections.Generic.List[string]]::new()
        $script:Fail=''
        $script:R2=$false
        function script:Confirm-FixtureAcceptance($Lab) {
            $script:F.Station='a'*64
            $script:F.RootSha256='b'*64
            Invoke-FixtureGuest Approval OPS01
        }
        function script:Invoke-FixtureGuest($Action,$Node,$Public) {
            $null=Get-FixtureRoute $Action $Node
            $script:Calls.Add($Action)
            $script:F.Trace+=[guid]::NewGuid().ToString('N')
            if ($script:Fail -ceq $Action) { throw 'Injected outage.' }
            switch ($Action) {
                Approval { @{Pin='a'*40;Leaf='b'*64;Cluster='c'*64} }
                {$_ -in 'SaveConfig','Health'} {
                    @{Pin=$Public.Pin;Cluster=$Public.Cluster;Revision=if ($script:R2) {'e'*64} else {'d'*64}
                        Registry='f'*64;Build='6.3.8364.0';Databases=7}
                }
                CheckCluster { @{Healthy=$true} }
                SaveClient { @{Profile='z';Kit='kit'} }
                PauseWrites { @{Paused=$true} }
                ResumeWrites { @{Resumed=$true} }
                SaveSql { @{OnlineDatabases=7;BackupToken=$script:F.Token;Hashes=@{a=0;b=1;c=2;d=3;e=4;f=5;g=6}} }
                RestoreSql { @{OnlineDatabases=7;BackupToken=$Public.BackupToken} }
                BadPfx { @{WrongPassword=$true;Imported=0} }
                WrongSan { @{SanMatches=$false;BindingChanged=$false} }
                ReadProbe { @{Der='a'*2048} }
                Revoked { @{Online=$true;Revoked=$true;Trusted=$false} }
                NoKey { @{HasPrivateKey=$false;BindingChanged=$false} }
                Tampered { @{DigestMatches=$false;Executed=$false} }
                ClientProbe { if ($Public.Deny) { @{AccessDenied=$true} } else { @{JobId=9;Finished=$true} } }
                ReadQueue { if ($Public.Deny) { @{SchedulerJobs=0} } else { @{JobVerified=($Public.JobId -eq 9)} } }
                Slow { @{Stopped=$true} }
                ResumeClient { @{WasStopped=$true;Up=$true} }
                Assign { @{Sequence='H080002A';Nonce='c'*32} }
                VerifyAssignment { @{Assignments=1;Interrupted=$true;Verified=($Public.Sequence -ceq 'H080002A')} }
                BeginRotation { @{Plan='p1';Confirmed=8;Complete=$false;Pin='b'*40} }
                CompleteRotation { @{Plan='p1';Complete=$true;Pin='b'*40} }
                ReturnToE { @{Plan='p2';Complete=$true;Pin='a'*40} }
                DamagedSetup { @{DamageDetected=$true;Restored=$true;SetupVerified=$true} }
                HeadDown { @{Unavailable=$true;Recovered=$true} }
                SqlDown { @{Unavailable=$true;Recovered=$true;OnlineDatabases=7} }
                default { throw "Unmocked transport $Action." }
            }
        }
    } $state
    Assert-Blocked { SaveRun10Packages $run $end } 'Missing predecessor'
    Assert-Blocked { SaveRun10Baseline $run ($end+400) } 'Invalid trial'
    if ((SaveRun10Baseline $run $end) -isnot [bool]) { throw 'Missing baseline.' }
    & $module { $script:R2=$true }
    if (!(SaveRun10Packages $run $end) -or !(RestoreRun10Packages $run $end) -or !(TestRun10Baseline $run $end)) {
        throw 'Missing package recovery.'
    }
    foreach ($name in $names) {
        $token=[guid]::NewGuid().ToString('N')
        $path=InvokeRun10Fixture $run $name $token $end
        Assert-OperatorPrivate $path
        $proof=Read-OperatorJson $path
        if ($proof.RunId -cne $run -or $proof.Name -cne $name -or $proof.Token -cne $token -or !$proof.Isolated -or
            $proof.FixtureId -cne $state.Id -or !$proof.Trace.Count -or $proof.Ended -gt $end) { throw "Unbound $name." }
        $expected=Get-Run10Observation $name
        foreach ($key in $expected.Keys) {
            if (($proof.Observed[$key]|ConvertTo-Json) -cne ($expected[$key]|ConvertTo-Json)) { throw "Wrong $name/$key." }
        }
        Assert-Blocked { InvokeRun10Fixture $run $name $token $end } 'Reconcile'
    }
    & $module {
        if (@($script:Calls | Where-Object { $_ -eq 'Assign' }).Count -ne 2) { throw 'Wrong deployment count.' }
        $script:Fail='Assign'
        try { Invoke-FixtureTrial SlowClient @{}; throw 'Missing failure.' }
        catch { if ($_.Exception.Message -ne 'Injected outage.' -or $script:Calls[-1] -ne 'ResumeClient') { throw } }
        $script:Fail='SaveSql'
        try { Save-FixtureState @{Pin='a'*40;Cluster='c'*64} -Database;throw 'Missing failure.' }
        catch { if ($_.Exception.Message -ne 'Injected outage.' -or $script:Calls[-1] -ne 'ResumeWrites') { throw } }
    }
    if ($null -ne $state.Creds) { throw 'Retained credentials.' }
} finally { Remove-Module $module; [IO.Directory]::Delete($dir,$true) }
'PASS all twelve recovery paths, SQL and package lifecycle ordering, target isolation, replay rejection and compensating actions.'
