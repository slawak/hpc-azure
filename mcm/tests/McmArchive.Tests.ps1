#requires -Version 7.4
# Run the pinned synthetic 1+2 fixture through OPS01 and the Linux verifier.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/Fixtures.ps1"
. "$PSScriptRoot/../agent/sandbox/Sandbox.ps1"
. "$PSScriptRoot/../agent/Guest.ps1"
. "$PSScriptRoot/../agent/Remote.ps1"
. "$PSScriptRoot/../../run10/Archive.ps1"
$testRun=@{Verified=$false}
$verify= {
    param($Fixture)
    $source=[IO.Directory]::CreateTempSubdirectory('station').FullName
    $dest=[IO.Directory]::CreateTempSubdirectory('evidence').FullName
    try {
        $state=@{Calls=0;Fault='';Root=$source}
        $plans=Join-Path $source 'Plans'
        $ledger=Join-Path $source 'State'
        New-OperatorDirectory $plans
        New-OperatorDirectory $ledger
        $ref=@(foreach ($file in $Fixture.PlanPaths) {
            $id=[IO.Path]::GetFileNameWithoutExtension($file)
            Copy-Item -LiteralPath $file -Destination $plans
            Copy-Item -LiteralPath "$($Fixture.JournalRoot)/$id" -Destination $ledger -Recurse
            @{Id=$id;Hash=Get-HpcDigest $file}
        })
        Copy-Item -LiteralPath $Fixture.ClusterPath,$Fixture.ReleasePath -Destination $source
        $approved=@{
            RunId='a'*32;Expires=[datetimeoffset]::UtcNow.AddHours(1).ToUnixTimeSeconds()
            Hashes=@{Cluster=Get-HpcDigest $Fixture.ClusterPath;Release=Get-HpcDigest $Fixture.ReleasePath}
        }
        Write-HpcOnce "$source/Approved.json" $approved
        [IO.File]::WriteAllText("$plans/private.cms",'forbidden')
        [IO.File]::WriteAllText("$ledger/private.pfx",'forbidden')
        $ctx=@{Approval=Get-HpcDigest "$source/Approved.json";Plans=$ref;ClusterSha256=$approved.Hashes.Cluster;ReleaseSha256=$approved.Hashes.Release}
        function Invoke-McmRemote($Context,$Node,$Action,$Payload) {
            if ($Node -cne 'OPS01' -or $Action -cne 'Run10Archive') { throw 'Wrong station.' }
            $state.Calls++
            $request=[pscustomobject]@{
                Node=$Node;Identity='HPCLAB\McmAdmin';RunId=$approved.RunId
                Payload=($Payload | ConvertTo-Json -Depth 10 | ConvertFrom-Json)
            }
            $part=Get-Run10ArchivePart $state.Root $request
            $json=@{id='a'*32;node=$Node;action=$Action;data=$part}|ConvertTo-Json -Depth 10 -Compress
            if ([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json)).Length -gt 3850) { throw 'Oversized reply.' }
            if ($state.Fault -eq 'changed' -and $part.Offset -gt 0) { $part.Digest='a'*64 }
            $part
        }
        $early=Join-Path $source 'early'
        New-OperatorDirectory $early
        $ctx.Plans=@($ref[0])
        Export-Run10Archive $ctx $early -Single
        if (!(Test-Path -LiteralPath "$early/State/$($ref[0].Id)/accepted.json") -or
            @(Get-ChildItem "$early/Plans").Count -ne 1) { throw 'Early plan checkpoint missing.' }
        $ctx.Plans=$ref
        $firstId=$ref[0].Id
        $ref[0].Id='../foreign'
        Assert-Blocked { Export-Run10Archive $ctx $dest } 'reference'
        $ref[0].Id=$firstId
        $state.Fault='changed'
        Assert-Blocked { Export-Run10Archive $ctx $dest } 'changed during download'
        if (Get-ChildItem -LiteralPath $dest -Recurse -File) { throw 'Published unverified bytes.' }
        $state.Fault=''
        $state.Calls=0
        Export-Run10Archive $ctx $dest
        if (@(Get-ChildItem -Recurse -LiteralPath $dest -File).Count -ne 365 -or $state.Calls -lt 2) {
            throw 'Unexpected public evidence set.'
        }
        $argsConfirm=@{
            ClusterPath="$dest/Cluster.json";ReleasePath="$dest/Release.json";JournalRoot="$dest/State"
            PlanPaths=@($ref | ForEach-Object { "$dest/Plans/$($_.Id).json" });PlanSha256=$Fixture.PlanSha256
        }
        $results=& "$PSScriptRoot/../../sccm/tests/Confirm-Run10.ps1" @argsConfirm -Extended
        if ($results.Receipts -ne 164 -or $results.Tasks -ne 387) { throw 'Invalid extracted evidence.' }
        & {
            # The historical fixture is expired. Simulate the original clock
            # only after verifying that today's clock rejects that plan.
            $first=Read-HpcJson "$plans/$firstId.json"
            $params=@{Root=$source;Plan=$first;Hash=$ref[0].Hash;Approved=$approved.Hashes;Through=$first.Steps.Count}
            Assert-Blocked { Get-Run10CompletedReply @params } 'time window'
            function Assert-HpcPlanTime($Plan) { }
            [IO.File]::WriteAllText("$ledger/rollout.lock",'')
            $answer=Get-Run10CompletedReply @params
            if (!$answer.Complete -or $answer.Pending -or $answer.Confirmed -ne 16 -or $answer.Jobs.Count -ne 5) { throw 'Lost completion.' }
            $params.Through=15
            Assert-Blocked { Get-Run10CompletedReply @params } 'prefix'
            $params.Through=16
            $params.Hash='0'*64
            Assert-Blocked { Get-Run10CompletedReply @params } 'digest'
            $params.Hash=$ref[0].Hash
            [IO.File]::WriteAllText("$ledger/active.json",'{}')
            Assert-Blocked { Get-Run10CompletedReply @params } 'Unresolved'
            [IO.File]::Delete("$ledger/active.json")
        }
        if ($IsLinux) {
            . "$PSScriptRoot/../../run10/Controller.ps1"
            $ctx.Results=Join-Path $source 'phases'
            New-OperatorDirectory $ctx.Results
            $ctx.Manifest=@{runId=$approved.RunId}
            $ctx.State=@{Binding='test';Site=@{Ids=@{}}}
            $ctx.Jobs=[Collections.Generic.HashSet[int]]::new()
            $ctx.Leaves=@{}
            $ctx.Plans=[Collections.Generic.List[object]]::new()
            $ctx.Clients='BCDE'
            $ctx.ClientTasks=172
            $ctx.LabRoot=(Read-OperatorJson "$dest/Cluster.json").RootSha256[0]
            $rules=@(Get-Run10Schedule)
            function Wait-Run10Observer($Context,$Phase,$Digest) { }
            function Save-McmProgress($Context) {
                if (!$Context.State.Current.ArchiveRead) { throw 'Missing interrupted read cursor.' }
                $state.LastRead=$Context.State.Current.ArchiveRead
            }
            foreach ($plan in $ref) {
                $n=$ctx.Plans.Count+1
                $p=Read-OperatorJson "$dest/State/$($plan.Id)/accepted.json"
                $item=@{Number=$n;Id=$plan.Id;Hash=$plan.Hash;Leaf=$p.Generation.LeafSha256
                    Thumbprint=$p.Generation.Thumbprint;JobIds=$p.JobIds}
                $ctx.Plans.Add($item)
                $ctx.Leaves[$rules[$n-1].Target]=$item.Leaf
                foreach ($id in $item.JobIds) { $null=$ctx.Jobs.Add([int]$id) }
                $ctx.State.Current=@{Number=$n}
                Save-Run10PlanArchive $ctx $item
                Save-Run10Record $ctx "Plan-$n" $item
                if ($n -eq 1) {
                    if ($state.LastRead.Offset -lt 1 -or !$state.LastRead.Digest) { throw 'No saved archive read.' }
                    Save-Run10PlanArchive $ctx $item
                    Save-Run10Record $ctx "Plan-$n" $item
                    Assert-Blocked { Save-Run10Record $ctx "Plan-$n" @{Id='other'} } 'overwrite'
                }
                $ctx.State.Remove('Current')
            }
            $i=2000
            foreach ($g in 'B','C','D','E') {
                $ids=@(1..5|ForEach-Object { $i++;$i })
                foreach ($id in $ids) { $null=$ctx.Jobs.Add($id) }
                Save-Run10Record $ctx "Client-$g" @{RunId=$approved.RunId;Generation=$g;LeafSha256=$ctx.Leaves[$g]
                    JobIds=$ids;Reports=@($ids | ForEach-Object { @{JobId=$_} })}
            }
            Save-Run10Record $ctx ClientPublication @{sha256='2'*64}
            Save-Run10Record $ctx ServerPublication @{sha256='3'*64}
            Save-Run10Snapshot $ctx '10D'
            $manifest=Read-OperatorJson "$($ctx.Results)/Accepted-10D.json"
            if ($manifest.files.Count -ne 386) { throw "Unexpected snapshot size $($manifest.files.Count)" }
            $wrong=$results.PSObject.Copy()
            $wrong.ClusterJobIds[0]=3000
            Assert-Blocked { Assert-Run10JobSet $ctx $wrong "$($ctx.Results)/10D" } 'differ'
            Write-Host 'PASS 13 incremental checkpoints, 386 files, 65 job identities and interrupted export recovery.'
        }
        $testRun.Verified=$true
        Write-Host "PASS constrained station evidence, $($state.Calls) chunks, 365 files, 13 approved plans."
    } finally { [IO.Directory]::Delete($source,$true); [IO.Directory]::Delete($dest,$true) }
}
$null=& "$PSScriptRoot/../../sccm/tests/Run10.Tests.ps1" -TestSnapshot $verify
if (!$testRun.Verified) { throw 'Missing Run 10 archive fixture.' }
