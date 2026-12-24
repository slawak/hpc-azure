# OPS01 (Windows PowerShell 5.1) and the Linux verifier share a fixed wire
# format. No filenames travel in the compressed data. Each record is one
# little-endian Int32 length and the unmodified public JSON bytes.
function Get-Run10Digest([byte[]]$Bytes) {
    $sha=[Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($sha.ComputeHash($Bytes)).Replace('-','').ToLowerInvariant() }
    finally { $sha.Dispose() }
}

function Assert-Run10LocalPath([string]$Path) {
    $item=Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked archive path.' }
    $item
}

function Copy-Run10Evidence($Root,$Plans,$Reader,$Writer,$Approved) {
    if ($Plans.Count -notin 1,13) { throw 'Require a single checkpoint or the complete 13 plans.' }
    $stats=@{Count=0;Bytes=0}
    $seen=@{}
    $jobs=@{}
    $utf8=[Text.UTF8Encoding]::new($false,$true)
    function Record([string]$Name,[string]$Digest='') {
        if ($seen[$Name]) { throw 'Duplicate archive entry.' }
        $seen[$Name]=$true
        $file=Join-Path $Root $Name
        if ($Writer) {
            $info=Assert-Run10LocalPath $file
            if ($info.PSIsContainer -or $info.Length -gt 256KB) { throw 'Oversized record.' }
            $bytes=[IO.File]::ReadAllBytes($file)
        } else {
            $length=$Reader.ReadInt32()
            if ($length -lt 2 -or $length -gt 256KB) { throw 'Invalid record size.' }
            $bytes=$Reader.ReadBytes($length)
            if ($bytes.Length -ne $length) { throw 'Truncated record.' }
        }
        $stats.Count++
        $stats.Bytes+=$bytes.Length
        if ($stats.Bytes -gt 4MB -or ($Digest -and (Get-Run10Digest $bytes) -cne $Digest)) {
            throw 'Unexpected snapshot size or digest.'
        }
        $data=$utf8.GetString($bytes) | ConvertFrom-Json
        if ($Writer) {
            $Writer.Write([int]$bytes.Length)
            $Writer.Write([byte[]]$bytes)
        } else {
            $output=[IO.File]::Open($file,'CreateNew','Write','None')
            try { $output.Write($bytes,0,$bytes.Length) } finally { $output.Dispose() }
        }
        $data
    }
    foreach ($sub in 'Plans','State') {
        $path=Join-Path $Root $sub
        if ($Writer) { $null=Assert-Run10LocalPath $path } else { New-OperatorDirectory $path }
    }
    $cluster=Record 'Cluster.json' $Approved.Cluster
    $release=Record 'Release.json' $Approved.Release
    Assert-HpcProfile $cluster
    Assert-HpcReceiptShape $cluster @('Name','Head','Computes','Domain','NetBios','SetupUser','JobUser','Addresses','SqlServer',
        'SqlAddress','SqlPort','Management','Recipients','OrderSignerSha256','Exchange','MinDays','RootSha256','IssuerSha256')
    foreach ($map in $cluster.Addresses,$cluster.Recipients) { Assert-HpcReceiptShape $map @('HN01','CN01','CN02') }
    Assert-HpcReceiptShape $release @('Id','Cluster','Build','Setup','Management','Operations')
    foreach ($kind in 'Setup','Management','Operations') { Assert-HpcReceiptShape $release.$kind @('Revision') }
    foreach ($ref in $Plans) {
        $id=$ref.Id
        if ($id -isnot [string] -or $id -cnotmatch '\A[a-f0-9]{32}\z' -or
            $ref.Hash -isnot [string] -or $ref.Hash -cnotmatch '\A[a-f0-9]{64}\z') { throw 'Invalid archive reference.' }
        $journal=Join-Path $Root "State/$id"
        if ($Writer) { $null=Assert-Run10LocalPath $journal } else { New-OperatorDirectory $journal }
        $plan=Record "Plans/$id.json" $ref.Hash
        Assert-HpcReceiptShape $plan @('Id','Cluster','ReleaseId','Issued','Expires','Generation','Previous','Mode','Steps')
        $null=Read-HpcApprovedPlan $cluster $release (Join-Path $Root "Plans/$id.json") $ref.Hash
        $accepted=Record "State/$id/accepted.json"
        Assert-HpcReceiptShape $accepted @('Plan','Hash','Mode','Confirmed','Complete','Generation','JobIds','Checked')
        Assert-HpcReceiptShape $accepted.Generation @('Name','Id','Source','Trust','Thumbprint','LeafSha256')
        Assert-HpcReceiptInteger $accepted.Confirmed $plan.Steps.Count $plan.Steps.Count
        if ($plan.Id -cne $id -or $accepted.Plan -cne $id -or $accepted.Hash -cne $ref.Hash -or
            $accepted.Mode -cne $plan.Mode -or $accepted.Complete -isnot [bool] -or !$accepted.Complete -or
            ($accepted.Checked -isnot [datetime] -and $accepted.Checked -cnotmatch '^[0-9T.:-]+Z\z')) {
            throw 'Unapproved archive plan.'
        }
        $checked=([datetimeoffset]$accepted.Checked).ToUnixTimeSeconds()
        if ($checked -lt $plan.Issued-60 -or $checked -gt $plan.Expires) { throw 'Completion outside plan window.' }
        foreach ($job in $accepted.JobIds) { Assert-HpcReceiptInteger $job 1 }
        foreach ($field in 'Name','Id','Source','Trust','Thumbprint','LeafSha256') {
            if ($accepted.Generation.$field -cne $plan.Generation.$field) { throw 'Foreign generation.' }
        }
        $planJobs=@()
        foreach ($step in $plan.Steps) {
            Assert-HpcReceiptShape $step @('Id','Node','Head','Computes','JobUser','Action','Generation','Previous','Reboot','Kind','Revision','OrderSha256')
            if ($step.Id -isnot [string] -or $step.Id -cnotmatch '\A[0-9a-f]{32}\z') { throw 'Invalid step.' }
            $stem="State/$id/$($step.Id)"
            $seq='Direct'
            $dep=$step.Id
            if ($plan.Mode -ceq 'Install' -and $step.Action -cin 'Stage','Setup') {
                $intent=Record "$stem.intent"
                $assignment=Record "$stem.assignment"
                Assert-HpcReceiptShape $intent @('Sequence','Node','Id')
                Assert-HpcReceiptShape $assignment @('Sequence','Deployment')
                if ($intent.Node -cne $step.Node -or $intent.Id -cne $step.Id -or $intent.Sequence -cne $assignment.Sequence -or
                    $assignment.Sequence -cnotmatch '\A[A-Z0-9]{8}\z' -or $assignment.Deployment -cnotmatch '\A[A-Z0-9]{8}\z') {
                    throw 'Foreign assignment.'
                }
                if ($step.Action -ceq 'Setup') { $seq=$assignment.Sequence; $dep=$assignment.Deployment }
            } elseif ($Writer -and ([IO.File]::Exists((Join-Path $Root "$stem.assignment")) -or
                [IO.File]::Exists((Join-Path $Root "$stem.intent")))) { throw 'Unexpected MCM assignment.' }
            if ($step.Action -cne 'Setup') { Assert-HpcCommand (Record "$stem.command") $step }
            elseif ($Writer -and [IO.File]::Exists((Join-Path $Root "$stem.command"))) { throw 'Unexpected setup command.' }
            $done=Record "$stem.done"
            Assert-HpcReceiptShape $done @('Hash','Receipt')
            if ($done.Hash -cnotmatch '\A[a-f0-9]{64}\z') { throw 'Bad receipt digest.' }
            Assert-HpcReceipt $done.Receipt $step $seq $dep $jobs
            foreach ($job in $done.Receipt.Jobs) { $planJobs += [int]$job.Id }
        }
        if (($accepted.JobIds -join ',') -cne (($planJobs | Sort-Object) -join ',') -or
            ($plan.Mode -eq 'Stage' -and $planJobs.Count) -or ($plan.Mode -ne 'Stage' -and $planJobs.Count -ne 5)) {
            throw 'Unexpected checkpoint job IDs.'
        }
    }
    if ($Plans.Count -eq 13 -and ($stats.Count -ne 365 -or $jobs.Count -ne 45)) { throw 'Incomplete Run 10 archive.' }
}

# A lost final reply can leave a complete private journal on OPS01. Validate
# every receipt under the rollout lock without opening a site or a mailbox.
function Get-Run10CompletedReply($Root,$Plan,$Hash,$Approved,[int]$Through) {
    if ($Through -ne $Plan.Steps.Count) { throw 'Cannot replay a prefix of a completed plan.' }
    Assert-HpcPlanTime $Plan
    $ledger=Join-Path $Root 'State'
    $lock=[IO.File]::Open((Join-Path $ledger 'rollout.lock'),'Open','Read','None')
    try {
        if ([IO.File]::Exists((Join-Path $ledger 'active.json'))) { throw 'Unresolved rollout in progress.' }
        $path=Join-Path $ledger "$($Plan.Id)/accepted.json"
        $pin=Get-HpcDigest $path
        $writer=[IO.BinaryWriter]::new([IO.Stream]::Null)
        try { Copy-Run10Evidence $Root @(@{Id=$Plan.Id;Hash=$Hash}) $null $writer $Approved }
        finally { $writer.Dispose() }
        $accepted=Read-HpcJson $path
        if ((Get-HpcDigest $path) -cne $pin) { throw 'Completion changed during verification.' }
        [pscustomobject]@{ready=$true;Pending=$false;Confirmed=$Through;Complete=$true;Jobs=@($accepted.JobIds)}
    } finally { $lock.Dispose() }
}

function Get-Run10ArchivePart($Root,$Request) {
    $p=$Request.Payload
    $null=Assert-Run10LocalPath $Root
    $approval=Join-Path $Root 'Approved.json'
    $null=Assert-Run10LocalPath $approval
    if ($Request.Node -cne 'OPS01' -or $Request.Identity -cne 'HPCLAB\McmAdmin' -or
        $p.ApprovalSha256 -cnotmatch '\A[a-f0-9]{64}\z' -or (Get-HpcDigest $approval) -cne $p.ApprovalSha256) {
        throw 'Invalid snapshot approval.'
    }
    $approved=Read-HpcJson $approval
    if ($approved.RunId -cne $Request.RunId -or $approved.Expires -le [datetimeoffset]::UtcNow.ToUnixTimeSeconds() -or
        (Get-HpcDigest $approval) -cne $p.ApprovalSha256 -or $approved.Hashes.Cluster -cnotmatch '\A[0-9a-f]{64}\z' -or
        $approved.Hashes.Release -cnotmatch '\A[0-9a-f]{64}\z') { throw 'Expired or incorrect station approval.' }
    Assert-HpcReceiptInteger $p.Offset 0 196608
    if ($p.Offset -eq 0) {
        $stream=[IO.MemoryStream]::new()
        try {
            $gzip=[IO.Compression.GZipStream]::new($stream,[IO.Compression.CompressionMode]::Compress,$true)
            $writer=[IO.BinaryWriter]::new($gzip)
            try { Copy-Run10Evidence $Root $p.Plans $null $writer $approved.Hashes }
            finally { $writer.Dispose() }
            $bytes=$stream.ToArray()
        } finally { $stream.Dispose() }
        if ($bytes.Length -gt 192KB) { throw 'Snapshot exceeds transport budget.' }
        $hash=Get-Run10Digest $bytes
        Write-McmPinnedBytes (Join-Path $Root "Evidence-$hash.gz") $bytes
    } else {
        $hash=$p.Digest
        if ($hash -isnot [string] -or $hash -cnotmatch '\A[0-9a-f]{64}\z') { throw 'Invalid snapshot hash.' }
        $path=Join-Path $Root "Evidence-$hash.gz"
        $info=Assert-Run10LocalPath $path
        if ($info.Length -gt 192KB) { throw 'Oversized snapshot.' }
        $bytes=[IO.File]::ReadAllBytes($path)
        if ((Get-Run10Digest $bytes) -cne $hash) { throw 'Snapshot drift.' }
    }
    $length=[math]::Min(1728,($bytes.Length-[int]$p.Offset))
    if ($length -lt 1) { throw 'Invalid offset.' }
    [pscustomobject]@{Offset=$p.Offset;Digest=$hash;Size=$bytes.Length;Chunk=[Convert]::ToBase64String($bytes,$p.Offset,$length)}
}

function Export-Run10Archive($Context,$Destination,[switch]$Single) {
    . "$PSScriptRoot/../sccm/ConfigMgr/Rollout.ps1"
    $refs=@($Context.Plans)
    if ($Single) { $refs=@($Context.Plans[-1]) }
    if ((!$Single -and $refs.Count -ne 13) -or $Context.ClusterSha256 -cnotmatch '^[0-9a-f]{64}\z' -or
        $Context.ReleaseSha256 -cnotmatch '^[0-9a-f]{64}\z') { throw 'Missing approved archive hashes.' }
    $options=@{ApprovalSha256=$Context.Approval;Plans=@($refs | ForEach-Object { @{Id=$_.Id;Hash=$_.Hash} });Offset=0}
    $payload=[IO.MemoryStream]::new()
    try {
        do {
            if ($Single -and $Context['State'] -and $Context.State['Current']) {
                $Context.State.Current.ArchiveRead=$options.Clone()
                Save-McmProgress $Context
            }
            $reply=Invoke-McmRemote $Context OPS01 Run10Archive $options
            Assert-HpcReceiptInteger $reply.Size 1 196608
            Assert-HpcReceiptInteger $reply.Offset 0 196607
            if ($options.Offset -eq 0) {
                if ($reply.Digest -isnot [string] -or $reply.Digest -cnotmatch '\A[a-f0-9]{64}\z') { throw 'Bad archive digest.' }
                $size=$reply.Size
                $options.Digest=$reply.Digest
                $options.Remove('Plans')
            }
            if ($reply.Offset -ne $payload.Length -or $reply.Size -ne $size -or $reply.Digest -cne $options.Digest -or
                $reply.Chunk -isnot [string] -or $reply.Chunk.Length -gt 2304) { throw 'Archive changed during download.' }
            $part=[Convert]::FromBase64String($reply.Chunk)
            if ($part.Length -ne [math]::Min(1728,([int]$size-[int]$payload.Length))) { throw 'Incomplete archive chunk.' }
            $payload.Write($part,0,$part.Length)
            $options.Offset=$payload.Length
        } while ($payload.Length -lt $size)
        if ((Get-Run10Digest $payload.ToArray()) -cne $options.Digest) { throw 'Archive integrity failure.' }
        $payload.Position=0
        $gzip=[IO.Compression.GZipStream]::new($payload,[IO.Compression.CompressionMode]::Decompress)
        $reader=[IO.BinaryReader]::new($gzip)
        try {
            $null=Assert-Run10LocalPath $Destination
            Copy-Run10Evidence $Destination $refs $reader $null @{Cluster=$Context.ClusterSha256;Release=$Context.ReleaseSha256}
            if ($gzip.ReadByte() -ne -1) { throw 'Trailing snapshot records.' }
        } finally { $reader.Dispose() }
    } finally { $payload.Dispose() }
}
