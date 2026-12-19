# Local state-machine integration, real ephemeral PFX and CMS, no network/Windows calls.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../src/Certificates.ps1"
. "$PSScriptRoot/../src/Azure.ps1"
. "$PSScriptRoot/../src/Workflow.ps1"
. "$PSScriptRoot/../src/guest/Database.ps1"
. "$PSScriptRoot/../src/guest/Setup.ps1"
function Assert-True($ok,[string]$message) { if (!$ok) { throw $message } }
function Expect-Error([scriptblock]$Block,[string]$Pattern) {
    try { & $Block } catch { if ($_.Exception.Message -like $Pattern) { return }; throw }
    throw "Expected error $Pattern"
}
$root = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$null = New-Item -ItemType Directory $root
$lab = [pscustomobject]@{
    lab_id = 'hpc-test'; sql_admin='operator'; sql_private_ip='10.77.1.10'; head_principal_id='head'
    admin_user='labadmin'; private_ips=@{HN01='10.77.0.10';CN01='10.77.0.11';CN02='10.77.0.12'}
    resource_group='rg-test'; vm_names=@{HN01='hpc-test-hn01';CN01='hpc-test-cn01';CN02='hpc-test-cn02'}
    sql_fqdn = 'sql-lab.database.windows.net'; subscription_id=[guid]::NewGuid().ToString()
}
$sentinel = [guid]::NewGuid().ToString()
$ctx = @{
    Directory=$root; Lab=$lab; Transport=@{}; HeadClientId=''
    Credentials=@{vm_passwords=@{HN01=$sentinel;CN01=$sentinel;CN02=$sentinel};job_password=$sentinel;pfx_password=$sentinel}
    Journal=@{ phase='installing'; done=@(); certs=@{}; recipients=@{}; restart=@{}; drained=$false }
}
$rsa = [Security.Cryptography.RSA]::Create(2048)
$recipients = @{}
$events = [Collections.Generic.List[string]]::new()
$fake = @{ fail='CN02/Setup'; reboot=0; invalid=$false; badJob=$false; nextJob=1 }
try {
    foreach ($n in 'HN01','CN01','CN02') {
        $req = [Security.Cryptography.X509Certificates.CertificateRequest]::new(
            "CN=HpcTransport-hpc-test-$n",$rsa,[Security.Cryptography.HashAlgorithmName]::SHA256,
            [Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $recipients[$n] = $req.CreateSelfSigned([datetimeoffset]::UtcNow.AddMinutes(-2),[datetimeoffset]::UtcNow.AddDays(1))
    }
    function Get-OperatorToken { return $sentinel }
    function Restart-LabVM($Context,$Node) { $events.Add("$Node/restart"); $fake.reboot++ }
    function Invoke-GuestCommand($Context,$Node,$Config,$Values=@{}) {
        $action = $Config.action
        $events.Add("$Node/$action")
        $source = New-GuestSource $Config
        $errors = $null
        $null = [Management.Automation.Language.Parser]::ParseInput($source,[ref]$null,[ref]$errors)
        Assert-True (!$errors) "Parse error in combined $action source: $errors"
        Assert-True (!$source.Contains($sentinel)) 'Plaintext in guest source.'
        if ($fake.fail -eq "$Node/$action") { throw 'injected interruption' }
        if ($Values.Count) {
            $envelope = Protect-LabPayload $Context.Transport[$Node] $Values
            $cms = [Security.Cryptography.Pkcs.EnvelopedCms]::new()
            $cms.Decode([Convert]::FromBase64String($envelope))
            $store = [Security.Cryptography.X509Certificates.X509Certificate2Collection]::new()
            $null = $store.Add($recipients[$Node])
            $cms.Decrypt($store)
            $decoded = [Text.Encoding]::UTF8.GetString($cms.ContentInfo.Content)
            Assert-True ($decoded.Contains($sentinel) -and !$envelope.Contains($sentinel)) 'Secret transport failed.'
            if ($action -eq 'Stage') {
                $obj = $decoded | ConvertFrom-Json
                $pfx = [Security.Cryptography.X509Certificates.X509Certificate2]::new(
                    [Convert]::FromBase64String($obj.pfx),$obj.pfx_password,
                    [Security.Cryptography.X509Certificates.X509KeyStorageFlags]::EphemeralKeySet)
                try { Assert-True ($pfx.Thumbprint -eq $Config.thumbprint) 'Wrong generation in envelope.' }
                finally { $pfx.Dispose() }
            }
        }
        switch ($action) {
            'Transport' { return @{der=[Convert]::ToBase64String($recipients[$Node].RawData)} }
            'Setup' {
                $cmd = (Get-HpcSetupArguments $Config) -join ' '
                Assert-True ($cmd -notmatch 'password|SkipFirewall|EnableBuiltinHA|KeepData') 'Unsafe arguments'
                if ($Node -eq 'HN01') {
                    Assert-True (([regex]::Matches($cmd,'DbConStr:')).Count -eq 7) 'Seven databases required.'
                    return @{code=3010;boot='0'}
                }
                Assert-True ($cmd.Contains('-ComputeNode:"HN01"') -and !$cmd.Contains('DbConStr')) 'Bad CN flags'
                return @{code=0;boot='0'}
            }
            { $_ -in 'Health','Boot','Switch' } { return @{boot="$($fake.reboot)"} }
            'Job' {
                $jobs = foreach ($target in 'CN01','CN02') {
                    $fake.nextJob++
                    @{target=$target; hostname=$target; allocated_nodes=$target; exit_code=0; state='Finished'; job_id=$fake.nextJob}
                }
                if ($fake.badJob) { $jobs[1].hostname='CN01' }
                return @{jobs=$jobs}
            }
        }
        @{ok=$true}
    }
    Expect-Error { Invoke-LabWorkflow $ctx Test } '*stable generation*'
    Expect-Error { Invoke-LabWorkflow $ctx Install } '*interruption*'
    Assert-True ($ctx.Journal.phase -eq 'installing' -and $fake.reboot -eq 1) 'Setup/3010 recovery'
    $ctx.Journal = Get-Content -Raw "$root/state.json" | ConvertFrom-Json -AsHashtable
    $fake.fail = ''
    $ctx.Transport=@{}
    Invoke-LabWorkflow $ctx Install
    Assert-True (($events | Where-Object { $_ -eq 'HN01/Setup' } | Measure-Object).Count -eq 1) 'Head was reinstalled'
    Assert-True ($ctx.Journal.phase -eq 'v1') 'v1 not installed'
    $ctx.Journal.restart['CN01'] = "$($fake.reboot)"
    Expect-Error { Invoke-LabStep $ctx CN01 Boot v1 } '*No reboot observed*'
    $ctx.Journal.restart.Remove('CN01')
    $fake.fail='CN02/Switch'
    Expect-Error { Invoke-LabWorkflow $ctx Rotate } '*interruption*'
    Assert-True ($ctx.Journal.phase -eq 'rotating' -and $events -notcontains 'HN01/Switch') 'Head switched early'
    $fake.fail=''
    Invoke-LabWorkflow $ctx Rollback
    Assert-True ($ctx.Journal.phase -eq 'v1') 'Rollback failed'
    $events.Clear()
    $fake.fail='HN01/Resume'
    Expect-Error { Invoke-LabWorkflow $ctx Rotate } '*interruption*'
    Assert-True (!$ctx.Journal.drained) 'Lost Resume leaves invalid drain assumption'
    $fake.fail=''
    Invoke-LabWorkflow $ctx Rotate
    Assert-True (@($events | Where-Object { $_ -eq 'HN01/Drain' }).Count -eq 2) 'Missing second Drain'
    $order = ($events | Where-Object { $_ -match '/Switch$' }) -join ','
    Assert-True ($order -eq 'CN01/Switch,CN02/Switch,HN01/Switch') 'Invalid order'
    $fake.badJob=$true
    Expect-Error { Invoke-LabWorkflow $ctx Retire } '*successful job evidence*'
    Assert-True ((Test-Path "$root/v1.pfx") -and $events -notcontains 'HN01/Retire') 'Premature key deletion'
    $fake.badJob=$false
    Invoke-LabWorkflow $ctx All
    Assert-True ($ctx.Journal.phase -eq 'done' -and !(Test-Path "$root/v1.pfx")) 'Retirement failed'
    Expect-Error { Invoke-LabWorkflow $ctx Rollback } '*retained v1*'
    $events.Clear()
    Invoke-LabWorkflow $ctx All
    Assert-True (!(($events -join ',') -match 'Setup|Switch|Retire')) 'Second run modified resources'
    foreach ($file in 'state.json','evidence.jsonl') {
        Assert-True (!(Get-Content -Raw "$root/$file").Contains($sentinel)) 'Sensitive log entry'
    }
    Write-Host 'PASS workflow, 3010, resume, rollback, retirement gate, rerun and CMS round trips'
} finally {
    foreach ($item in $recipients.Values) { $item.Dispose() }
    $rsa.Dispose()
    Remove-Item -LiteralPath $root -Recurse -Force
}

