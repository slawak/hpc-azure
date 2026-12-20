# Local state-machine integration, real ephemeral PFX and CMS, no network/Windows calls.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../src/Certificates.ps1"
. "$PSScriptRoot/../src/Azure.ps1"
. "$PSScriptRoot/../src/Workflow.ps1"
. "$PSScriptRoot/../src/guest/Database.ps1"
. "$PSScriptRoot/../src/guest/Setup.ps1"
. "$PSScriptRoot/../src/guest/Main.ps1"
function Assert-True($ok,[string]$message) { if (!$ok) { throw $message } }
function Expect-Error([scriptblock]$Block,[string]$Pattern) {
    try { & $Block } catch { if ($_.Exception.Message -like $Pattern) { return }; throw }
    throw "Expected error $Pattern"
}
$root = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$null = New-Item -ItemType Directory $root
$lab = [pscustomobject]@{
    lab_id = 'hpc-test'; sql_admin='operator'; sql_private_ip='10.77.1.10'; head_principal_id='head'
    domain_fqdn='hpc.test';domain_netbios='HPCLAB'
    admin_user='labadmin'; private_ips=@{DC01='10.77.0.4';HN01='10.77.0.10';CN01='10.77.0.11';CN02='10.77.0.12'}
    resource_group='rg-test'; vm_names=@{DC01='hpc-test-dc01';HN01='hpc-test-hn01';CN01='hpc-test-cn01';CN02='hpc-test-cn02'}
    sql_fqdn = 'sql-lab.database.windows.net'; subscription_id=[guid]::NewGuid().ToString()
}
$sentinel = [guid]::NewGuid().ToString()
$ctx = @{
    Directory=$root; Lab=$lab; Transport=@{}; HeadClientId=''
    Credentials=@{setup_password=$sentinel;dsrm_password=$sentinel;join_password=$sentinel;job_password=$sentinel;pfx_password=$sentinel}
    Journal=@{ phase='joining'; done=@(); certs=@{}; recipients=@{}; restart=@{}; drained=$false }
}
$rsa = [Security.Cryptography.RSA]::Create(2048)
$recipients = @{}
$events = [Collections.Generic.List[string]]::new()
$fake = @{ fail='CN02/DomainJoin'; reboot=0; invalid=$false; badJob=$false; wrongIdentity=$false; nextJob=1 }
try {
    foreach ($slot in 'DC01/Transport','HN01/Transport','CN01/Transport','CN02/Transport',
            'HN01/HpcTransport','CN01/HpcTransport','CN02/HpcTransport') {
        $n,$kind = $slot.Split('/')
        $req = [Security.Cryptography.X509Certificates.CertificateRequest]::new(
            "CN=$kind-hpc-test-$n",$rsa,[Security.Cryptography.HashAlgorithmName]::SHA256,
            [Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $recipients[$slot] = $req.CreateSelfSigned([datetimeoffset]::UtcNow.AddMinutes(-2),[datetimeoffset]::UtcNow.AddDays(1))
    }
    function Get-OperatorToken { return $sentinel }
    function Restart-LabVM($Context,$Node) { $events.Add("$Node/restart"); $fake.reboot++ }
    function Invoke-GuestCommand($Context,$Node,$Config,$Values=@{}) {
        $action = $Config.action
        $events.Add("$Node/$action")
        $hasEnvelope = $Values.Count -gt 0
        $source = New-GuestSource $Config -HasEnvelope:$hasEnvelope
        $errors = $null
        $scriptAst = [Management.Automation.Language.Parser]::ParseInput($source,[ref]$null,[ref]$errors)
        Assert-True (($null -ne $scriptAst.ParamBlock) -eq $hasEnvelope) "Unexpected parameter binding for $action"
        Assert-True ($source.EndsWith(' -Envelope $Envelope') -eq $hasEnvelope) "Wrong envelope forwarding for $action"
        Assert-True (!$errors) "Parse error in combined $action source: $errors"
        Assert-True (!$source.Contains($sentinel)) 'Plaintext in guest source.'
        if ($fake.fail -eq "$Node/$action") { throw 'injected interruption' }
        if ($Node -eq 'DC01' -and $action -notin 'Transport','Promote','Directory','Seal','DirectoryCheck','Boot') {
            throw 'Unexpected HPC operation on the DC'
        }
        if ($Values.Count) {
            $expected = switch ($action) {
                'Promote' {'dsrm_password'}
                'Directory' {'job_password,join_password,setup_password'}
                'DomainJoin' {'join_password'}
                'Job' {'job_password'}
                'Configure' {'admin_password'}
                { $_ -in 'Prepare','SqlProbe' } {'sql_token'}
                'Stage' {'pfx,pfx_password'}
                default { throw 'Unexpected secret transfer.' }
            }
            Assert-True (($Values.Keys | Sort-Object) -join ',' -eq $expected) 'Overbroad secret transfer'
            $kind = if ($action -in 'Promote','Directory','DomainJoin') { 'Transport' } else { 'HpcTransport' }
            $slot = "$Node/$kind"
            Assert-True ($slot -ceq $Config.transportSlot) 'Wrong transport identity'
            $envelope = Protect-LabPayload $Context.Transport[$slot] $Values
            $cms = [Security.Cryptography.Pkcs.EnvelopedCms]::new()
            $cms.Decode([Convert]::FromBase64String($envelope))
            $store = [Security.Cryptography.X509Certificates.X509Certificate2Collection]::new()
            $null = $store.Add($recipients[$slot])
            $cms.Decrypt($store)
            $decoded = [Text.Encoding]::UTF8.GetString($cms.ContentInfo.Content)
            Assert-True ($decoded.Contains($sentinel) -and !$envelope.Contains($sentinel)) 'Secret transport failed.'
            $buffer = $cms.ContentInfo.Content
            $guest = ConvertFrom-GuestPayload $buffer
            Assert-True ($null -eq ($buffer | Where-Object { $_ -ne 0 } | Select-Object -First 1)) 'Payload buffer retained'
            foreach ($key in $Values.Keys) {
                if ($key -like '*_password' -and $key -ne 'pfx_password') {
                    Assert-True ($guest.$key -is [securestring] -and $guest.$key.IsReadOnly()) 'Expected secure guest credential'
                    $guest.$key.Dispose()
                }
            }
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
            { $_ -in 'Transport','HpcTransport' } {
                return @{der=[Convert]::ToBase64String($recipients["$Node/$action"].RawData)}
            }
            { $_ -in 'Promote','DomainJoin' } { return @{reboot=$true;boot="$($fake.reboot)"} }
            { $_ -in 'Directory','Member','DomainCheck','DirectoryCheck' } { return @{ready=$true} }
            'SqlIsolation' { return @{isolation='timeout'} }
            'SqlProbe' { return @{empty=7;imds=$true;sql_ip=$lab.sql_private_ip} }
            'Seal' { return @{sealed=$true} }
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
                    @{identity='HPCLAB\hpcjob';target=$target; hostname=$target; allocated_nodes=$target; exit_code=0; state='Finished'; job_id=$fake.nextJob}
                }
                if ($fake.wrongIdentity) { $jobs[0].identity='HPCLAB\hpcsetup' }
                if ($fake.badJob) { $jobs[1].hostname='CN01' }
                return @{jobs=$jobs}
            }
        }
        @{ok=$true}
    }
    Expect-Error { Invoke-LabWorkflow $ctx Test } '*stable generation*'
    Expect-Error { Invoke-LabWorkflow $ctx Domain } '*interruption*'
    Assert-True ($ctx.Journal.phase -eq 'joining' -and $fake.reboot -eq 3) 'Domain interruption'
    Assert-True ($events -notcontains 'DC01/Seal' -and !(Test-Path "$root/v1.pfx")) 'Early setup or seal'
    $ctx.Journal = Get-Content -Raw "$root/state.json" | ConvertFrom-Json -AsHashtable
    $ctx.Transport=@{}
    $fake.fail='HN01/DomainCheck'
    Expect-Error { Invoke-LabWorkflow $ctx Domain } '*interruption*'
    Assert-True ($events -contains 'DC01/Seal' -and $events -notcontains 'HN01/Setup') 'HPC started too early'
    $fake.fail=''
    Invoke-LabWorkflow $ctx Domain
    Invoke-LabWorkflow $ctx Domain
    foreach ($marker in 'DC01/Promote','DC01/Directory','DC01/Seal','HN01/DomainJoin','CN01/DomainJoin') {
        Assert-True (@($events | Where-Object { $_ -eq $marker }).Count -eq 1) "Repeated $marker"
    }
    Assert-True ($ctx.Journal.phase -eq 'domain' -and $fake.reboot -eq 4) 'Wrong AD milestone'
    $lab.private_ips.CA01='10.77.0.5'
    $ctx.RequestedMode='SelfSigned'
    $fake.fail='HN01/SqlProbe'
    Expect-Error { Invoke-LabWorkflow $ctx Install } '*interruption*'
    Assert-True ($ctx.Journal.phase -eq 'domain' -and $events -notcontains 'HN01/Stage') 'SQL failure allowed staging'
    $fake.fail='CN02/Setup'
    Expect-Error { Invoke-LabWorkflow $ctx Install } '*interruption*'
    Assert-True ($ctx.Journal.phase -eq 'installing' -and $fake.reboot -eq 5) 'Setup/3010 recovery'
    $ctx.Journal = Get-Content -Raw "$root/state.json" | ConvertFrom-Json -AsHashtable
    $fake.fail = ''
    $ctx.Transport=@{}
    Invoke-LabWorkflow $ctx Install
    Assert-True (($events | Where-Object { $_ -eq 'HN01/Setup' } | Measure-Object).Count -eq 1) 'Head was reinstalled'
    $ctx.RequestedMode=''
    Assert-True ($ctx.Journal.phase -eq 'v1' -and $ctx.Journal.certificate_mode -eq 'SelfSigned' -and
        $events -contains 'CN01/SqlIsolation' -and $events -contains 'CN02/SqlIsolation' -and
        $events -notcontains 'CA01/CaInstall') 'Self-signed install failed or required AD CS'
    $fake.nextJob=1
    Expect-Error { Invoke-LabStep $ctx HN01 Job v1 } '*Reused job evidence*'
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
    $fake.wrongIdentity=$true
    Expect-Error { Invoke-LabWorkflow $ctx Retire } '*successful job evidence*'
    $fake.wrongIdentity=$false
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
    Write-Host 'PASS AD, join/seal, identity, workflow, 3010, resume, rollback, retirement gate, rerun and CMS round trips'
} finally {
    foreach ($item in $recipients.Values) { $item.Dispose() }
    $rsa.Dispose()
    Remove-Item -LiteralPath $root -Recurse -Force
}
