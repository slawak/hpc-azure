# Exercise the real plan, receipt/export validation and both remote interfaces.
# Only the managed command transport and the site deployment are test doubles.
# No Windows identity, SQL, Azure or Configuration Manager access is required.
#requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Evidence.Tests.ps1"
. "$PSScriptRoot/Fixtures.ps1"
. "$PSScriptRoot/../orchestration/Checks.ps1"
. "$PSScriptRoot/../agent/rollout/Rollout.ps1"
. "$PSScriptRoot/../agent/rollout/Client.ps1"
$mcmRoot = (Get-Item "$PSScriptRoot/..").FullName
$run = 'a'*32
$source = "$base/Source/$run"
$runtime = "$base/runtime"
$ctx = @{
    Manifest=@{runId=$run;labId='hpcmcm08-1234abcd';expiresUtc=[datetimeoffset]::UtcNow.AddHours(3).ToUnixTimeSeconds()}
    Paths=@{Runtime=$runtime}
}
$partial = "$base/partial"
$mockRoot = "$base/scripts"
$mock = @{drift='';calls=0; launches=0}
function Invoke-McmRemote {
    param($Context,$Node,$Action,$Payload)
    if ($Node -cne 'CM01') { throw 'Wrong remote node.' }
    $mock.calls++
    $request = @{RunId=$Context.Manifest.runId;Node=$Node;Action=$Action;Payload=$Payload} |
        ConvertTo-Json -Compress -Depth 7 | ConvertFrom-Json
    $reply = switch ($Action) {
        'Rollout' {
            $r = Invoke-McmAgentBarrier $request $partial $mockRoot
            if ($mock.drift -eq 'probe') { $r.Probe[2].Issuer='F'*40 }
            if ($mock.drift -eq 'duplicate') { $r.Probe[2].Node='HN01' }
            if ($mock.drift -eq 'run') { $r.RunId='c'*32 }
            $r
        }
        'Export' {
            $r = New-McmReportTransfer $base $request $mcmRoot
            if ($mock.drift -eq 'file') { $r.Files[1].Name='../other.txt' }
            if ($mock.drift -eq 'hash') { $r.Files[1].Sha256='F'*64 }
            $r
        }
        'ReadResult' {
            $r = Get-McmReportPart $base $request
            if ($mock.drift -eq 'offset') { $r.Offset++ }
            if ($mock.drift -eq 'short') { $r.Data='' }
            $r
        }
        default { throw 'Unknown remote action.' }
    }
    $response = $reply | ConvertTo-Json -Compress -Depth 7
    if ([Text.Encoding]::UTF8.GetByteCount($response) -gt 2200) { throw 'Result exceeds transport limit.' }
    $response | ConvertFrom-Json
}

try {
    $fixture = New-Fixture $false $false
    $plan = Read-Run08Record "$source/Plan.json"
    foreach ($path in 'Inbox','runtime/pki','partial/Ledger',"partial/Source/$run",'scripts/orchestration') {
        $null = [IO.Directory]::CreateDirectory("$base/$path")
    }
    Save-Run08Record "$runtime/pki/state.json" @{
        run=$run;lab=$ctx.Manifest.labId;pki=@{pin='A'*40;issued=@{probe=@{thumbprint='B'*40;revoked=$false}}}
    }
    Copy-Item -LiteralPath "$source/Plan.json" -Destination "$partial/Source/$run"
    # Stand in for the existing MCM coordinator. Copy the completed fixture
    # only for this one step, recording whether the bridge passed -Resume.
    [IO.File]::WriteAllText("$mockRoot/orchestration/Invoke-McmRollout.ps1",@'
param($ResourceId,$ThroughStepId,$ExpectedRevision,$SourcePath,[switch]$Execute,
      [switch]$Resume,[switch]$AllowUnsignedLabScripts)
if (!$Execute -or $AllowUnsignedLabScripts -or $ResourceId.Count -ne 4 -or
    $ExpectedRevision -cne $fixture.ExpectedRevision -or
    $Resume.IsPresent -ne (Test-Path -LiteralPath "$partial/Ledger/site.json")) {
    throw 'Unexpected site invocation.'
}
if (!$Resume) { Copy-Item -LiteralPath "$ledger/site.json" -Destination "$partial/Ledger" }
if (!(Test-Path -LiteralPath "$partial/Ledger/$ThroughStepId-complete.json")) {
    $mock.launches++
    Get-ChildItem -LiteralPath $ledger -Filter "$ThroughStepId-*.json" | Copy-Item -Destination "$partial/Ledger"
}
'@)
    $barrier = @{ Context=$ctx;Revision=$fixture.ExpectedRevision;ResourceId=$ids }
    Assert-Blocked { Invoke-McmBarrier @barrier -StepId '02-probe' } 'consecutive'
    Assert-Blocked { Get-McmRolloutPosition $plan $partial '01-preflight' 1 } 'time'
    $null = Invoke-McmBarrier @barrier -StepId '01-preflight'
    $null = Invoke-McmBarrier @barrier -StepId '02-probe'
    $null = Invoke-McmBarrier @barrier -StepId '02-probe'
    Assert-Blocked { Invoke-McmBarrier @barrier -StepId '01-preflight' } 'consecutive'
    Assert-Blocked { Invoke-McmBarrier @barrier -StepId '04-stage' } 'consecutive'
    foreach ($drift in 'duplicate','probe','run') {
        $mock.drift=$drift
        Assert-Blocked { Invoke-McmBarrier @barrier -StepId '02-probe' } 'probe|barrier response'
    }
    $mock.drift=''
    if ($mock.launches -ne 2) { throw 'Unexpected relaunch of completed deployment.' }
    Remove-Item -LiteralPath "$partial/Ledger/01-preflight-HN01-assigned.json"
    Assert-Blocked { Invoke-McmBarrier @barrier -StepId '02-probe' } 'assignment journal'
    Write-Host 'PASS one MCM barrier per command, expiry, journal gaps, replay and pinned three-device probe'
    $params = @{ Context=$ctx;Revision=$fixture.ExpectedRevision;OutputDirectory="$base/result" }
    $s = Export-McmAgentResults @params
    if ($s.jobs -ne 14 -or $s.tasks -ne 90 -or $s.reboots -ne 6) { throw 'Bad result.' }
    & {
        $base = "$base/optional"
        $source = "$base/Source/$run"
        $ledger = "$base/Ledger"
        $null = [IO.Directory]::CreateDirectory("$base/Inbox")
        $withBoth = New-Fixture $true $true
        $result = Export-McmAgentResults -Context $ctx -Revision $withBoth.ExpectedRevision -OutputDirectory "$base/ok"
        if ($result.jobs -ne 20 -or $result.tasks -ne 96 -or $result.reboots -ne 12) { throw 'Optional profile.' }
    }
    Assert-Blocked { Export-McmAgentResults @params } 'destination'
    $params.OutputDirectory="$base/invalid"
    foreach ($drift in 'file','hash','short','offset') {
        $mock.drift=$drift
        Assert-Blocked { Export-McmAgentResults @params } 'allowlist|hash|chunk'
        if (Get-ChildItem -LiteralPath $base -Filter 'invalid*') { throw 'Partial export escaped validation.' }
    }
    # Force a multi-command transfer even if all synthetic CSVs compress well.
    $mock.drift=''
    $data = [Security.Cryptography.RandomNumberGenerator]::GetBytes(10000)
    $id = [guid]::NewGuid().ToString('N')
    $folder="$base/Inbox/Results-$id"
    $null = [IO.Directory]::CreateDirectory($folder)
    $out = [IO.File]::Create("$folder/jobs.csv.gz")
    $zip = [IO.Compression.GZipStream]::new($out,[IO.Compression.CompressionMode]::Compress)
    try { $zip.Write($data,0,$data.Length) } finally { $zip.Dispose(); $out.Dispose() }
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($data))
    $meta = @{RunId=$run;Revision=$params.Revision;ExportId=$id}
    Save-Run08Record "$folder.json" $meta
    $file = @{Name='jobs.csv';Length=$data.Length;PackedLength=(Get-Item "$folder/jobs.csv.gz").Length;Sha256=$hash}
    $mock.calls=0
    Receive-McmReport $ctx $meta $file $base
    if ($mock.calls -lt 7 -or (Get-FileHash "$base/jobs.csv").Hash -cne $hash) { throw 'Chunk reassembly.' }
    Write-Host 'PASS real sanitized CM export, bounded report transfer, tampering and truncated result rejection'
} finally {
    if (Test-Path -LiteralPath $base) { Remove-Item -LiteralPath $base -Recurse -Force }
}
