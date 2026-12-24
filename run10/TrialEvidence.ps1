# The site retains its original logs. Only the run-bound, sanitized observations
# below enter the controller's results. No paths or arbitrary text from a guest.
function Get-Run10Observation([string]$Name) {
    switch -CaseSensitive ($Name) {
        BadPfx       { @{WrongPassword=$true;Imported=0} }
        WrongSan     { @{SanMatches=$false;BindingChanged=$false} }
        Revoked      { @{Online=$true;Revoked=$true;Trusted=$false} }
        NoKey        { @{HasPrivateKey=$false;BindingChanged=$false} }
        Tampered     { @{DigestMatches=$false;Executed=$false} }
        Unauthorized { @{AccessDenied=$true;SchedulerJobs=0} }
        Controller   { @{Interrupted=$true;Assignments=1;Verified=$true} }
        SlowClient   { @{Delayed=$true;Assignments=1;Verified=$true} }
        Rotation     { @{Interrupted=$true;MatchingBindings=3;Healthy=$true} }
        DamagedSetup { @{DamageDetected=$true;Restored=$true;SetupVerified=$true} }
        HeadDown     { @{Unavailable=$true;Recovered=$true;JobVerified=$true} }
        SqlDown      { @{Unavailable=$true;Recovered=$true;OnlineDatabases=7;JobVerified=$true} }
        default      { throw 'Unknown trial.' }
    }
}

function Confirm-Run10Trial($Context,[string]$Name,$Evidence) {
    Assert-McmOk $Evidence
    $expected=Get-Run10Observation $Name
    $outcome=(Get-Run10Trials)[$Name]
    if ($Evidence.Name -cne $Name -or $Evidence.Outcome -cne $outcome -or
        $Evidence.RunId -cne $Context.Manifest.runId -or $Evidence.Isolated -isnot [bool] -or
        !$Evidence.Isolated -or $Evidence.EvidenceSha256 -cnotmatch '^[a-f0-9]{64}\z') {
        throw "Unconfirmed recovery trial $Name."
    }
    $path=Get-OperatorPath "$($Context.Results)/Proof-$Name.json"
    Assert-OperatorPrivate $path
    $file=Get-Item -LiteralPath $path -Force
    if ($file.PSIsContainer -or $file.Length -gt 8192 -or !$file.Length) { throw 'Invalid trial evidence file.' }
    $bytes=[IO.File]::ReadAllBytes($path)
    $hash=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
    if ($hash -cne $Evidence.EvidenceSha256) { throw 'Trial evidence digest mismatch.' }
    $result=[Text.UTF8Encoding]::new($false,$true).GetString($bytes) | ConvertFrom-Json -AsHashtable -Depth 4
    if ($result -isnot [Collections.IDictionary] -or $result.Count -ne 5 -or $result.Name -cne $Name -or
        $result.RunId -cne $Context.Manifest.runId -or $result.LogSha256 -cnotmatch '^[a-f0-9]{64}\z' -or
        $result.FixtureId -cnotmatch '^[a-f0-9]{32}\z' -or $result.FixtureId -ceq $result.RunId -or
        $result.Observed -isnot [Collections.IDictionary] -or $result.Observed.Count -ne $expected.Count) {
        throw 'Unbound or unexpected proof fields.'
    }
    foreach ($key in $expected.Keys) {
        $value=$result.Observed[$key]
        if (($expected[$key] -is [bool] -and $value -isnot [bool]) -or
            ($expected[$key] -is [int] -and $value -isnot [long] -and $value -isnot [int]) -or
            $value -ne $expected[$key]) { throw "Unexpected observation for $Name/$key." }
    }
    Assert-Run10Original $Context $Name $result
    Save-Run10Record $Context "Trial-$Name" @{outcome=$outcome;hash=$hash;fixture=$result.FixtureId;log=$result.LogSha256}
}

function Wait-Run10Observer($Context,[string]$Name,[string]$Digest='') {
    $run=$Context.Manifest.runId
    $phase=$Name -cmatch '^10[A-E]\z'
    $barrier=$Name -cin 'SavePackages','RestorePackages','CheckBaseline'
    if ((!$phase -and !$barrier -and $Name -cnotin (Get-Run10Trials).Keys) -or
        ($phase -and $Digest -cnotmatch '^[a-f0-9]{64}\z')) { throw 'Unexpected request for observer.' }
    $path="$($Context.Results)/Request-$Name.json"
    $answer="$($Context.Paths.Handoff)/$run-$Name.json"
    if (![IO.File]::Exists($path)) {
        $request=@{RunId=$run;Name=$Name;Token=[guid]::NewGuid().ToString('N');Digest=$Digest}
        Write-LocalHpcFile $path ($request|ConvertTo-Json -Compress)
    }
    $request=Read-OperatorJson $path
    if ($request.RunId -cne $run -or $request.Name -cne $Name -or $request.Digest -cne $Digest -or
        $request.Token -cnotmatch '^[a-f0-9]{32}\z') { throw 'Changed observer request.' }
    $seconds=if ($phase -and $Name -ne '10D') { 300 } else { 5400 }
    $deadline=[math]::Min([long]$Context.Manifest.expiresUtc-7200,[datetimeoffset]::UtcNow.ToUnixTimeSeconds()+$seconds)
    while (![IO.File]::Exists($answer)) {
        if ([IO.File]::Exists("$($Context.Paths.Handoff)/$run-$Name.failed.json")) { throw "Observer failed for $Name." }
        if ([datetimeoffset]::UtcNow.ToUnixTimeSeconds() -ge $deadline) { throw "Missing independent observation for $Name." }
        Start-Sleep -Seconds 2
    }
    Assert-McmReadOnlyFile $answer
    Assert-OperatorPrivate $answer
    if ((Get-Item -LiteralPath $answer).Length -gt 8192) { throw 'Oversized observation.' }
    $reply=Read-OperatorJson $answer
    if ($reply.RunId -cne $run -or $reply.Name -cne $Name -or $reply.Token -cne $request.Token -or
        $reply.Digest -cne $Digest -or $reply.FixtureId -cne $Context.FixtureId) { throw 'Foreign or stale observation.' }
    $reply
}

function Assert-Run10Original($Context,$Name,$Proof) {
    $reply=Wait-Run10Observer $Context $Name
    if ($reply.LogSha256 -cne $Proof.LogSha256 -or $reply.FixtureId -cne $Proof.FixtureId -or
        $reply.Observed.Count -ne $Proof.Observed.Count) { throw 'Original trial log mismatch.' }
    foreach ($key in $Proof.Observed.Keys) {
        if (!$reply.Observed.Contains($key) -or ($reply.Observed[$key] | ConvertTo-Json -Compress) -cne
            ($Proof.Observed[$key] | ConvertTo-Json -Compress)) { throw 'Original trial observation changed.' }
    }
    if (!$Context.ContainsKey('LogHashes')) { $Context.LogHashes=[Collections.Generic.HashSet[string]]::new() }
    if (!$Context.LogHashes.Add($Proof.LogSha256)) { throw 'Repeated original log.' }
    Save-Run10Record $Context "Observation-$Name" $reply
}
