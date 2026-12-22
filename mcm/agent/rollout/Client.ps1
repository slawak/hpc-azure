# WSL controller. The CM01 endpoint returns compact attestations, never raw SMSTS logs.
function Assert-McmProbeResponse {
    param($Context,$Probe,$RuntimePath)
    $state = Get-Content -LiteralPath "$RuntimePath/pki/state.json" -Raw | ConvertFrom-Json
    $issued = $state.pki.issued.probe
    if ($state.run -cne $Context.Manifest.runId -or $state.lab -cne $Context.Manifest.labId -or
        $issued.revoked -isnot [bool] -or $issued.revoked -or
        $state.pki.pin -cnotmatch '\A[A-F0-9]{40}\z' -or $issued.thumbprint -cnotmatch '\A[A-F0-9]{40}\z' -or
        $issued.thumbprint -ceq $state.pki.pin -or @($Probe).Count -ne 3 -or
        (($Probe.Node | Sort-Object) -join ',') -cne 'CN01,CN02,HN01') {
        throw 'Missing or foreign CA handoff or probe receipt.'
    }
    foreach ($row in $Probe) {
        if ($row.Verdict -cne 'CheckIssued' -or $row.Leaf -cne $issued.thumbprint -or
            $row.Issuer -cne $state.pki.pin -or [long]$row.Crl -lt 1 -or $row.Crl -ne $Probe[0].Crl) {
            throw 'Windows probe results differ from the approved CA record.'
        }
    }
}

function Invoke-McmBarrier {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Context,
        [Parameter(Mandatory)][ValidatePattern('\A[0-9]{2}-[a-z0-9-]{1,48}\z')][string]$StepId,
        [Parameter(Mandatory)][ValidatePattern('\A[a-f0-9]{64}\z')][string]$Revision,
        [Parameter(Mandatory)][hashtable]$ResourceId,
        [switch]$AllowUnsignedLabScripts,
        [string]$RuntimePath=$Context.Paths.Runtime
    )
    $payload = @{
        StepId=$StepId; Revision=$Revision; ResourceId=$ResourceId
        AllowUnsignedLabScripts=$AllowUnsignedLabScripts.IsPresent; ExpiresUtc=$Context.Manifest.expiresUtc
    }
    $reply = Invoke-McmRemote -Context $Context -Node CM01 -Action Rollout -Payload $payload
    if ($reply.ok -isnot [bool] -or !$reply.ok -or $reply.RunId -cne $Context.Manifest.runId -or
        $reply.Revision -cne $Revision -or $reply.StepId -cne $StepId) { throw 'Wrong CM barrier response.' }
    if ($StepId -ceq '02-probe') {
        Assert-McmProbeResponse $Context $reply.Probe $RuntimePath
    }
    $reply
}

function Receive-McmReport {
    param($Context,$Export,$File,$Destination)
    if ($File.Name -cnotin 'summary.json','jobs.csv','reboots.csv' -or
        $File.Length -notmatch '\A[1-9][0-9]{0,4}\z' -or $File.Length -gt 65536 -or
        $File.PackedLength -notmatch '\A[1-9][0-9]{0,5}\z' -or $File.PackedLength -gt 131072 -or
        $File.Sha256 -cnotmatch '\A[0-9A-F]{64}\z') { throw 'Invalid result metadata.' }
    $packed = [IO.MemoryStream]::new()
    try {
        while ($packed.Length -lt $File.PackedLength) {
            $payload = @{ Revision=$Export.Revision; ExportId=$Export.ExportId; Name=$File.Name; Offset=$packed.Length }
            $part = Invoke-McmRemote -Context $Context -Node CM01 -Action ReadResult -Payload $payload
            if ($part.ok -isnot [bool] -or !$part.ok -or $part.RunId -cne $Context.Manifest.runId -or
                $part.Revision -cne $Export.Revision -or $part.ExportId -cne $Export.ExportId -or
                $part.Name -cne $File.Name -or $part.Offset -ne $packed.Length -or
                $part.Data.Length -gt 1800) { throw 'Wrong result chunk.' }
            $bytes = [Convert]::FromBase64String($part.Data)
            if ($bytes.Length -ne [Math]::Min(1350, [int]($File.PackedLength-$packed.Length))) {
                throw 'Truncated or oversized result chunk.'
            }
            $packed.Write($bytes,0,$bytes.Length)
        }
        $packed.Position = 0
        $stream = [IO.Compression.GZipStream]::new($packed,[IO.Compression.CompressionMode]::Decompress)
        try {
            $plain = [byte[]]::new([int]$File.Length)
            $stream.ReadExactly($plain,0,$plain.Length)
            if ($stream.ReadByte() -ne -1) { throw 'Unexpected additional data.' }
        } finally { $stream.Dispose() }
    } finally { $packed.Dispose() }
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($plain))
    if ($hash -cne $File.Sha256) { throw 'Result hash mismatch.' }
    [IO.File]::WriteAllBytes((Join-Path $Destination $File.Name),$plain)
}

function Export-McmAgentResults {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Context,
        [Parameter(Mandatory)][ValidatePattern('\A[a-f0-9]{64}\z')][string]$Revision,
        [Parameter(Mandatory)][string]$OutputDirectory
    )
    $destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
    if (Test-Path -LiteralPath $destination) { throw 'Use an empty new result destination.' }
    $export = Invoke-McmRemote -Context $Context -Node CM01 -Action Export -Payload @{ Revision=$Revision }
    if ($export.ok -isnot [bool] -or !$export.ok -or $export.RunId -cne $Context.Manifest.runId -or
        $export.Revision -cne $Revision -or $export.ExportId -cnotmatch '\A[a-f0-9]{32}\z' -or
        @($export.Files).Count -ne 3 -or
        (($export.Files.Name | Sort-Object) -join ',') -cne 'jobs.csv,reboots.csv,summary.json') {
        throw 'Incorrect result envelope or allowlist.'
    }
    $staging = "$destination.$([guid]::NewGuid().ToString('N'))"
    $null = New-Item -ItemType Directory -Path $staging -ErrorAction Stop
    try {
        foreach ($file in $export.Files) { Receive-McmReport $Context $export $file $staging }
        $summary = Get-Content -LiteralPath "$staging/summary.json" -Raw | ConvertFrom-Json
        $tasks = @(Import-Csv -LiteralPath "$staging/jobs.csv")
        $boots = @(Import-Csv -LiteralPath "$staging/reboots.csv")
        if ($summary.profile -cne 'McmStandard24' -or $summary.rollback -isnot [bool] -or
            $summary.retired -isnot [bool]) { throw 'Unknown result profile.' }
        $rollback = [int]$summary.rollback
        $retired = [int]$summary.retired
        $extra = 4*$rollback + 2*$retired
        if ($summary.steps -ne 39 + 20*$rollback + 3*$retired -or
            $summary.deployments -ne 64 + 28*$rollback + 7*$retired -or
            $summary.jobs -ne 14+$extra -or $summary.tasks -ne 90+$extra -or
            $summary.reboots -ne 6 + 6*$rollback -or $boots.Count -ne $summary.reboots -or
            $tasks.Count -ne $summary.tasks -or @($tasks.job_id | Sort-Object -Unique).Count -ne $summary.jobs -or
            @($tasks | Where-Object allocated_node -eq 'CN01').Count -ne $summary.CN01 -or
            @($tasks | Where-Object allocated_node -eq 'CN02').Count -ne $summary.CN02) {
            throw 'Incomplete Run 08 results.'
        }
        [IO.Directory]::Move($staging,$destination)
        $summary
    } finally {
        if (Test-Path -LiteralPath $staging) { Remove-Item -LiteralPath $staging -Recurse -Force }
    }
}
