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
        AgentDown    { @{AgentStopped=$true;TimerFired=$true;RemainingResources=0} }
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
    Save-Run10Record $Context "Trial-$Name" @{outcome=$outcome;hash=$hash;fixture=$result.FixtureId;log=$result.LogSha256}
}
