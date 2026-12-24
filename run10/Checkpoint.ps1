# Local immutable-by-convention data plus independently retained phase digests.
function Get-Run10Files([string]$Root) {
    $rootPath=Get-OperatorPath $Root
    $files=[ordered]@{}
    foreach ($entry in Get-ChildItem -LiteralPath $rootPath -Recurse -Force) {
        if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked phase evidence.' }
        if ($entry.PSIsContainer) { continue }
        $path=Get-OperatorPath $entry.FullName
        if ($entry.Extension -cnotin '.json','.command','.intent','.assignment','.done','.csv' -or
            !$entry.Length -or $entry.Length -gt 256KB) { throw 'Unexpected evidence size or type.' }
        $name=[IO.Path]::GetRelativePath($rootPath,$path).Replace('\','/')
        if ($files.Contains($name)) { throw 'Duplicate phase file.' }
        $files[$name]=(Get-FileHash -LiteralPath $path).Hash
    }
    if (!$files.Count) { throw 'Empty checkpoint.' }
    $files
}

function Assert-Run10Files($Path,$Expected) {
    $actual=Get-Run10Files $Path
    if ($Expected.Count -ne $actual.Count) { throw 'Phase evidence set changed.' }
    foreach ($file in $actual.Keys) {
        if ($Expected[$file] -cne $actual[$file]) { throw "Changed phase evidence $file." }
    }
}

function Save-Run10PlanArchive($Context,$Record) {
    # Never redownload the whole history for each plan. Each checkpoint is its own
    # self-contained cluster, release, approved plan and journal.
    $path="$($Context.Results)/Plan-$($Record.Number)"
    $temp="$path.$([guid]::NewGuid().ToString('N')).tmp"
    New-OperatorDirectory $temp
    try {
        Export-Run10Archive $Context $temp -Single
        $data=Read-OperatorJson "$temp/State/$($Record.Id)/accepted.json"
        if (($data.JobIds -join ',') -cne (($Record.JobIds | Sort-Object) -join ',') -or
            $data.Generation.LeafSha256 -ine $Record.Leaf -or $data.Generation.Thumbprint -ine $Record.Thumbprint) {
            throw 'Station approval and completed plan differ.'
        }
        $Record.Files=Get-Run10Files $temp
        if ([IO.Directory]::Exists($path)) { Assert-Run10Files $path $Record.Files }
        else { [IO.Directory]::Move($temp,$path) }
    } finally { if ([IO.Directory]::Exists($temp)) { [IO.Directory]::Delete($temp,$true) } }
}

function Copy-Run10PhaseEvidence($Context,$Phase,$Target) {
    $names=@()
    if ($Phase -eq '10A') { $names+='LabPki' }
    if ($Phase -in '10B','10C','10D') {
        $names+='ServerPublication'
        if ($Phase -ne '10B') { $names+='ClientPublication' }
        foreach ($plan in $Context.Plans) {
            $source="$($Context.Results)/Plan-$($plan.Number)"
            Assert-Run10Files $source $plan.Files
            foreach ($name in $plan.Files.Keys) {
                $dest=Join-Path $Target $name
                $null=[IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dest))
                if ([IO.File]::Exists($dest)) {
                    if ($name -cnotin 'Cluster.json','Release.json') { throw 'Repeated plan evidence.' }
                } else { [IO.File]::Copy((Join-Path $source $name),$dest) }
                if ((Get-FileHash -LiteralPath $dest).Hash -cne $plan.Files[$name]) { throw 'Inconsistent checkpoint.' }
            }
            $names+="Plan-$($plan.Number)"
        }
        foreach ($letter in $Context.Clients.ToCharArray()) { $names+="Client-$letter" }
    }
    if ($Phase -ceq '10E') {
        $names+='Package-Update','Package-Uninstall','Package-Restore','Package-VerifyRestore'
        foreach ($name in (Get-Run10Trials).Keys) {
            foreach ($kind in 'Proof','Trial','Observation') { $names+="$kind-$name" }
        }
    }
    foreach ($name in $names) {
        $file=Get-OperatorPath "$($Context.Results)/$name.json"
        $record=Read-OperatorJson $file
        if ($Phase -eq '10E' -and !$name.StartsWith('Package-')) {
            $kind,$trial=$name.Split('-')
            $approved=Read-OperatorJson "$($Context.Results)/Trial-$trial.json"
            if ($kind -eq 'Proof' -and (Get-FileHash -LiteralPath $file).Hash -ine $approved.hash) { throw 'Changed trial proof.' }
            if ($kind -eq 'Observation') {
                $original=Wait-Run10Observer $Context $trial
                if ($original.LogSha256 -cne $approved.log -or ($original|ConvertTo-Json -Compress -Depth 6) -cne
                    ($record|ConvertTo-Json -Compress -Depth 6)) { throw 'Observer record changed.' }
            }
        }
        [IO.File]::Copy($file,"$Target/$name.json")
    }
}

function Assert-Run10PackageReply($Result,$RunId,$Action,[switch]$Progress) {
    if ($Result.ready -isnot [bool] -or !$Result.ready -or $Result.RunId -cne $RunId -or
        $Result.Action -cne $Action -or $Result.Digest -cnotmatch '^[a-f0-9]{64}\z' -or
        $Result.Packages -ne 4 -or $Result.Complete -isnot [bool] -or
        $Result.Assignments -notin (0..8) -or $Result.Complete -ne ($Result.Assignments -eq 8) -or
        (!$Progress -and !$Result.Complete) -or $Result.Build -cne '6.3.8364.0' -or
        $Result.Revision -ne 2) { throw "Unconfirmed package lifecycle step $Action." }
    if ($Result.Complete) {
        . "$PSScriptRoot/../sccm/ConfigMgr/LifecycleEvidence.ps1"
        Assert-HpcLifecycleReply $Result
    }
}

function Assert-Run10Snapshot($Root,[string]$Phase,$RunId,$Digest) {
    if ($Phase -cnotin '10A','10B','10C','10D','10E' -or $Digest -cnotmatch '^[a-f0-9]{64}\z') { throw 'Invalid phase or digest.' }
    $file=Get-OperatorPath "$Root/Accepted-$Phase.json"
    if ((Get-FileHash -LiteralPath $file).Hash -ine $Digest) { throw 'Changed phase manifest.' }
    $a=Read-OperatorJson $file
    if ($a.runId -cne $RunId -or $a.phase -cne $Phase -or !$a.files['Summary.json']) { throw 'Foreign phase manifest.' }
    Assert-Run10Files "$Root/$Phase" $a.files
    $s=Read-OperatorJson "$Root/$Phase/Summary.json"
    if ($s.Phase -cne $Phase -or $s.RunId -cne $RunId) { throw 'Foreign summary.' }
    if ($Phase -eq '10E') {
        $packages=@{}
        $unique=@{}
        foreach ($action in 'Update','Uninstall','Restore','VerifyRestore') {
            $result=Read-OperatorJson "$Root/$Phase/Package-$action.json"
            Assert-Run10PackageReply $result $RunId $action
            foreach ($item in $result.Details) {
                $key=$item.PackageId+$item.Revision+$item.SourceVersion
                if ($packages[$item.Kind] -and $packages[$item.Kind] -cne $key) { throw 'Package drift between lifecycle phases.' }
                $packages[$item.Kind]=$key
                foreach ($id in "TS-$($item.Sequence)","AD-$($item.Deployment)") {
                    if ($unique[$id]) { throw 'Reused lifecycle assignment.' }
                    $unique[$id]=$true
                }
            }
            foreach ($job in $result.Jobs) {
                if ($unique["Job-$job"]) { throw 'Reused package verification job.' }
                $unique["Job-$job"]=$true
            }
        }
        foreach ($trial in (Get-Run10Trials).Keys) {
            foreach ($kind in 'Proof','Trial','Observation') {
                if (!$a.files["$kind-$trial.json"]) { throw 'Missing trial evidence.' }
            }
        }
    }
    $s
}

function Assert-Run10JobSet($Context,$Check,$Target) {
    $ids=[Collections.Generic.HashSet[int]]::new()
    foreach ($job in $Check.ClusterJobIds) {
        if (!$ids.Add([int]$job)) { throw 'Duplicate cluster job.' }
    }
    if ($ids.Count -ne 45) { throw 'Missing cluster jobs.' }
    foreach ($g in 'B','C','D','E') {
        $client=Read-OperatorJson "$Target/Client-$g.json"
        if ($client.RunId -cne $Context.Manifest.runId -or $client.Generation -cne $g -or
            $client.LeafSha256 -ine $Context.Leaves[$g] -or $client.JobIds.Count -ne 5 -or
            ($client.JobIds -join ',') -cne ($client.Reports.JobId -join ',')) { throw 'Foreign client report.' }
        foreach ($job in $client.JobIds) {
            if (!$ids.Add([int]$job)) { throw 'Duplicate client or cluster job.' }
        }
    }
    if (!$ids.SetEquals($Context.Jobs)) { throw 'Job IDs differ from original receipts.' }
}

function Save-Run10Cursor($Context) {
    $Context.State.Cursor=@{
        Approval=$Context.Approval;Release=$Context.ReleaseSha256;Cluster=$Context.ClusterSha256
        LabRoot=$Context.LabRoot;Plans=@($Context.Plans.ToArray());Clients=$Context.Clients
        Jobs=@($Context.Jobs|Sort-Object);ClientTasks=$Context.ClientTasks
    }
    Save-McmProgress $Context
}

function Restore-Run10Cursor($Context) {
    # Never re-enter Apply, an open grant or an ambiguous destructive probe.
    Assert-OperatorPrivate $Context.Record
    $state=Read-OperatorJson $Context.Record
    if ($state.Binding -cne $Context.State.Binding -or $state.Run10Deadline -ne $Context.Manifest.expiresUtc -or
        $state.SqlOpen -isnot [bool] -or $state.SqlOpen -or
        ($state.Finished -join ',') -cnotin '','10A','10A,10B','10A,10B,10C','10A,10B,10C,10D' -or
        (Get-ChildItem -LiteralPath $Context.Results -Filter 'Request-*.json' | Where-Object Name -NotMatch '^Request-(10[A-D]|SavePackages|RestorePackages|CheckBaseline)\.json$')) {
        throw 'No safe automatic continuation for this checkpoint.'
    }
    if (!$state.Finished.Count) {
        if ($state['Cursor'] -or $state['Current'] -or $state['PackageSteps'] -or
            [IO.File]::Exists("$($Context.Results)/Accepted-10A.json")) { throw 'Ambiguous bootstrap cursor.' }
        $Context.State=$state
        return
    }
    if ($state['PackageSteps']) {
        $prefix=(@('Update','Uninstall','Restore','VerifyRestore')|Select-Object -First $state.PackageSteps.Count) -join ','
        if ($state.Finished[-1] -cne '10D' -or ($state.PackageSteps -join ',') -cne $prefix) { throw 'Lifecycle cursor drift.' }
    }
    $c=$state.Cursor
    foreach ($phase in $state.Finished) {
        $pin=(Get-FileHash -LiteralPath "$($Context.Results)/Accepted-$phase.json").Hash.ToLowerInvariant()
        $null=Wait-Run10Observer $Context $phase $pin
        $s=Assert-Run10Snapshot $Context.Results $phase $Context.Manifest.runId $pin
        if ($s.Binding -cne $state.Binding -or $s.StationApproval -cne $c.Approval -or $s.Cluster -cne $c.Cluster -or
            $s.Release -cne $c.Release -or $s.LabRoot -cne $c.LabRoot -or $s.Devices.Count -ne 6 -or
            $s.Plans.Count -ne @{'10A'=0;'10B'=5;'10C'=8;'10D'=13}[$phase] -or $s.Plans.Count -gt $c.Plans.Count) {
            throw 'Phase approval drift.'
        }
        foreach ($node in 'CL01','OPS01','CN01','CN02','HN01','SQL01') {
            if (!$s.Devices[$node] -or $s.Devices[$node] -ne $state.Site.Ids[$node]) { throw 'Site identity drift.' }
        }
        for ($i=0;$i -lt $s.Plans.Count;$i++) {
            if ($s.Plans[$i].Id -cne $c.Plans[$i].Id -or $s.Plans[$i].Hash -cne $c.Plans[$i].Hash) { throw 'Changed plan order.' }
        }
    }
    $Context.Approval=$c.Approval
    $Context.ReleaseSha256=$c.Release
    $Context.ClusterSha256=$c.Cluster
    $Context.LabRoot=$c.LabRoot
    $rules=@(Get-Run10Schedule)
    $max=@{'10A'=5;'10B'=8;'10C'=13;'10D'=13}[$state.Finished[-1]]
    if ($c.Plans.Count -gt $max -or $c.Clients -cnotin '','B','BC','BCD','BCDE') { throw 'Invalid plan cursor.' }
    foreach ($p in $c.Plans) {
        $n=$Context.Plans.Count+1
        $dir="$($Context.Results)/Plan-$n"
        if ($p.Number -ne $n -or $p.Id -cnotmatch '^[0-9a-f]{32}\z' -or
            $p.Files["Plans/$($p.Id).json"] -ine $p.Hash -or $p.Files['Release.json'] -ine $c.Release -or
            $p.Files['Cluster.json'] -ine $c.Cluster) { throw 'Invalid saved plan.' }
        Assert-Run10Files $dir $p.Files
        $accepted=Read-OperatorJson "$dir/State/$($p.Id)/accepted.json"
        $rule=$rules[$n-1]
        if ($accepted.Hash -cne $p.Hash -or $accepted.Plan -cne $p.Id -or $accepted.Mode -cne $rule.Mode -or
            $accepted.Generation.LeafSha256 -ine $p.Leaf -or !$accepted.Complete -or
            ($accepted.JobIds -join ',') -cne (($p.JobIds|Sort-Object) -join ',')) { throw 'Invalid accepted plan.' }
        if ($rule.Source) { $Context.Leaves[$rule.Target]=$p.Leaf }
        if ($Context.Leaves[$rule.Target] -cne $p.Leaf) { throw 'Changed generation.' }
        foreach ($id in $p.JobIds) { if (!$Context.Jobs.Add([int]$id)) { throw 'Reused job on resume.' } }
        $Context.Plans.Add($p)
    }
    foreach ($key in 'ServerPublication','ClientPublication') {
        if ($state[$key] -and (Read-OperatorJson "$($Context.Results)/$key.json").sha256 -cne $state[$key]) {
            throw 'Publication changed.'
        }
    }
    foreach ($letter in $c.Clients.ToCharArray()) {
        $g=[string]$letter
        $r=Read-OperatorJson "$($Context.Results)/Client-$g.json"
        if ($r.RunId -cne $Context.Manifest.runId -or $r.Generation -cne $g -or
            $r.LeafSha256 -ine $Context.Leaves[$g] -or $r.Peer.RootSha256 -ine $Context.LabRoot -or
            $r.JobIds.Count -ne 5 -or $r.Tasks -ne 43) { throw 'Client proof drift.' }
        foreach ($id in $r.JobIds) { if (!$Context.Jobs.Add([int]$id)) { throw 'Repeated job on resume.' } }
        $Context.Clients+=$g
        $Context.ClientTasks+=43
    }
    if ($Context.ClientTasks -ne $c.ClientTasks -or ($c.Jobs -join ',') -cne (($Context.Jobs|Sort-Object) -join ',')) {
        throw 'Invalid job cursor.'
    }
    if ($state['Current'] -and ($state.Current.Number -ne $c.Plans.Count+1 -or $state.Current.Number -gt $max -or
        $state.Current.Approval.Expires -le [datetimeoffset]::UtcNow.ToUnixTimeSeconds()+120)) { throw 'Invalid pending plan.' }
    $Context.State=$state
}
