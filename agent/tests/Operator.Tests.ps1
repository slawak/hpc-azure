#requires -Version 7.4
# Offline fixture and full controller integration. All Azure requests are mocked.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$exporter = "$PSScriptRoot/../access/Export-OperatorHandoff.ps1"
$runner = "$PSScriptRoot/../access/Invoke-OperatorLab.ps1"
$root = [IO.Directory]::CreateTempSubdirectory('operator-').FullName
$trusted = Join-Path $root 'admin'
$repository = Join-Path $root 'agent'
$manifest = Join-Path $root 'manifest.json'
$handoff = Join-Path $root 'handoff'
$id = 'lab-1a2b3c4d'
$credential = [guid]::NewGuid().ToString()
$forbidden = [guid]::NewGuid().ToString()
$work = Join-Path $trusted ".lab/$id"
$ids = @{}
$names = @{}
foreach ($n in 'DC01','HN01','CN01','CN02') {
    $ids[$n] = [guid]::NewGuid().ToString()
    $names[$n] = "$id-$($n.ToLowerInvariant())"
}
$settings = @{profile='Operate';labId=$id;resourceGroup="rg-$id";vmIds=$ids}
foreach ($key in 'tenantId','subscriptionId','clientId','principalId') { $settings[$key]=[guid]::NewGuid().ToString() }
$labFixture = @{
    lab_id=$id;resource_group="rg-$id";subscription_id=$settings.subscriptionId;location='westeurope'
    domain_fqdn='hpc.test';domain_netbios='HPCLAB';vm_ids=$ids;vm_names=$names;sql_fqdn='lab.database.windows.net'
    private_ips=@{DC01='10.77.0.4';HN01='10.77.0.10';CN01='10.77.0.11';CN02='10.77.0.12'}
    admin_user='labuser';sql_admin='operator';head_principal_id=[guid]::NewGuid().ToString()
    sql_private_ip='10.77.1.10';unknown=$forbidden
}
$settings.headId=$labFixture.head_principal_id
$tfFixture = @{lab=@{value=$labFixture}; credentials=@{sensitive=$true;value=@{
    job_password=$credential;setup_password=$credential;pfx_password=$credential
    admin_password=$forbidden;join_password=$forbidden;dsrm_password=$forbidden
}}}
$accountFixture = @{id=$settings.subscriptionId;tenantId=$settings.tenantId;environmentName='AzureCloud'
    user=@{type='servicePrincipal';name=$settings.clientId}}
function az {
    if ($args[0] -eq 'account' -and $args[1] -eq 'get-access-token' -and
        $args[3] -eq $settings.subscriptionId -and $args[5] -eq 'https://management.azure.com/') {
        $global:LASTEXITCODE=0
        return 'dummy'
    }
    if (($args -join ' ') -ne 'account show --only-show-errors --output json') { throw 'Unexpected Azure command.' }
    $global:LASTEXITCODE=0
    $accountFixture | ConvertTo-Json
}
function terraform {
    if ($args.Count -ne 3 -or $args[0] -ne "-chdir=$trusted/infra" -or $args[1] -ne 'output' -or
        $args[2] -ne '-json') { throw 'Real Terraform called by agent.' }
    $global:LASTEXITCODE=0
    $tfFixture | ConvertTo-Json -Depth 10
}
function Expect-Failure($Block,$Pattern) {
    try { & $Block } catch {
        if ($_.Exception.Message -like $Pattern -and !$_.Exception.Message.Contains($credential)) { return }
        throw
    }
    throw "Missing rejection: $Pattern"
}
$key = [Security.Cryptography.RSA]::Create(2048)
try {
    $null = [IO.Directory]::CreateDirectory($work)
    foreach ($path in $trusted,$repository) {
        $null = [IO.Directory]::CreateDirectory("$path/infra")
        Set-Content -LiteralPath "$path/Invoke-Lab.ps1" -Value @'
param($LabId,$Action)
$raw = terraform "-chdir=$PSScriptRoot/infra" output -json
$tf = ($raw -join [Environment]::NewLine) | ConvertFrom-Json
if ($LASTEXITCODE -or $tf.lab.value.lab_id -ne $LabId -or
    @($tf.credentials.value.PSObject.Properties.Name).Count -ne 3 -or
    !$tf.credentials.sensitive -or !$tf.credentials.value.setup_password -or
    !$tf.credentials.value.job_password -or !$tf.credentials.value.pfx_password) { throw 'Bad shim.' }
"accepted $Action"
'@
    }
    [IO.File]::WriteAllText($manifest,($settings | ConvertTo-Json -Depth 6))
    $req = [Security.Cryptography.X509Certificates.CertificateRequest]::new(
        'CN=HN01',$key,[Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)
    $cert = $req.CreateSelfSigned([datetimeoffset]::UtcNow.AddMinutes(-2),[datetimeoffset]::UtcNow.AddDays(1))
    try {
        $journal = @{phase='v1';drained=$false;done=@();restart=@{};lab=$id;group="rg-$id";sql=$labFixture.sql_fqdn
            identity=$labFixture.head_principal_id;subscription=$settings.subscriptionId
            machines=(@('DC01','HN01','CN01','CN02') | ForEach-Object {"$_=$($ids[$_])"}) -join ','
            extra=$forbidden;certs=@{v1=$cert.Thumbprint};certificate_mode='SelfSigned'
            recipients=@{'DC01/Transport'=$forbidden; 'HN01/HpcTransport'='a'*40
                'CN01/HpcTransport'='b'*40; 'CN02/HpcTransport'='c'*40}}
        [IO.File]::WriteAllBytes("$work/v1.pfx",$cert.Export('Pfx',$credential))
    } finally { $cert.Dispose() }
    [IO.File]::WriteAllText("$work/state.json",($journal | ConvertTo-Json -Depth 6))
    [IO.File]::WriteAllText("$work/evidence.jsonl",$forbidden)
    $exportArgs=@{Manifest=$manifest;Repository=$trusted;Handoff=$handoff}
    $runArgs=@{Manifest=$manifest;Repository=$repository;Handoff=$handoff;Action='Test'}
    Expect-Failure { & $exporter -Manifest $manifest -Repository $trusted -Handoff "$trusted/tmp" } '*separate*'
    Set-Content "$work/pending.json" '{}'
    Expect-Failure { & $exporter @exportArgs } '*pending*'
    Remove-Item "$work/pending.json"
    $all = & $exporter @exportArgs *>&1
    $json = [IO.File]::ReadAllText("$handoff/operator.json")
    if ([IO.File]::ReadAllText("$handoff/checkpoint/state.json").Contains($forbidden)) { throw 'Journal projection failed.' }
    if ("$all".Contains($credential) -or $json.Contains($forbidden) -or !$json.Contains($credential) -or
        (Test-Path "$handoff/checkpoint/evidence.jsonl")) { throw 'Handoff field reduction or log failure.' }
    Expect-Failure { & $exporter @exportArgs } '*new private*'
    $accountFixture.user.type='user'
    Expect-Failure { & $runner @runArgs } '*workload identity*'
    $accountFixture.user.type='servicePrincipal'
    if (!$IsWindows) {
        $null = New-Item -ItemType SymbolicLink -Path "$handoff/checkpoint/link" -Target "$work/v1.pfx"
        Expect-Failure { & $runner @runArgs } '*Linked checkpoint*'
        Remove-Item "$handoff/checkpoint/link"
        [IO.File]::SetUnixFileMode($handoff,[IO.UnixFileMode]'UserRead,UserWrite,UserExecute,OtherRead')
        Expect-Failure { & $runner @runArgs } '*Restrict private*'
        [IO.File]::SetUnixFileMode($handoff,[IO.UnixFileMode]'UserRead,UserWrite,UserExecute')
    }
    foreach ($action in 'Test','Rotate','Rollback','Retire') {
        $runArgs.Action = $action
        $out = & $runner @runArgs
        if ("$out" -ne "accepted $action") { throw 'Expected reusable operator journal.' }
    }
    if (Test-Path "$handoff/checkpoint") { throw 'Initial checkpoint was not consumed.' }
    Set-Content "$repository/.lab/$id/pending.json" '{}'
    Expect-Failure { & $runner @runArgs } '*pending*'
    Remove-Item "$repository/.lab/$id/pending.json"
    $journal.certificate_mode = 'Adcs'
    $journal.pki = @{pin='a'*40;root_der='synthetic';probeState='complete';requests=@{v1='sha256'}
        issued=@{v1=@{thumbprint=$journal.certs.v1;request_id=1;der='public';revoked=$false;extra=$forbidden}}}
    Set-Content "$work/state.json" ($journal | ConvertTo-Json -Depth 10)
    $exportArgs.Handoff = "$root/ca-export"
    $null = & $exporter @exportArgs 6>$null
    $public = [IO.File]::ReadAllText("$root/ca-export/checkpoint/state.json")
    $saved = $public | ConvertFrom-Json
    if ($saved.pki.issued.v1.request_id -ne 1 -or $saved.pki.issued.v1.revoked -or $public.Contains($forbidden)) {
        throw 'Public CA metadata projection failed.'
    }
    $journal.identity = [guid]::NewGuid().ToString()
    Set-Content "$repository/.lab/$id/state.json" ($journal | ConvertTo-Json -Depth 6)
    Expect-Failure { & $runner @runArgs } '*Stale*'
    [IO.File]::WriteAllText("$handoff/operator.json","$json ")
    Expect-Failure { & $runner @runArgs } '*another handoff*'
    Write-Host 'PASS Operate handoff reduced credentials, real PFX, VM binding, command shim, checkpoint move and rejection tests'
    # Execute the unmodified controller and guest composer in a fresh directory.
    # The mock CLI allows ARM tokens only. All HTTP requests terminate below.
    $source = [IO.Path]::GetFullPath("$PSScriptRoot/../..")
    $labRepo = "$root/full"
    $null = [IO.Directory]::CreateDirectory("$labRepo/infra")
    Copy-Item -LiteralPath "$source/Invoke-Lab.ps1" -Destination $labRepo
    Copy-Item -LiteralPath "$source/src" -Destination $labRepo -Recurse
    . "$labRepo/src/Certificates.ps1"
    $simOp = @{transport=@{};boots=1;ready=0;jobRuns=0;reads=0;pending=@{}}
    $journal.head_client_id = [guid]::NewGuid().ToString()
    $journal.identity = $labFixture.head_principal_id
    $journal.certificate_mode = 'SelfSigned'
    $journal.Remove('pki')
    Remove-Item -LiteralPath "$work/v1.pfx"
    $journal.certs.v1 = New-LabCertificate -Path "$work/v1.pfx" -Password $credential
    foreach ($member in 'HN01','CN01','CN02') {
        $req = [Security.Cryptography.X509Certificates.CertificateRequest]::new(
            "CN=HpcTransport-$id-$member",$key,[Security.Cryptography.HashAlgorithmName]::SHA256,
            [Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $recipient = $req.CreateSelfSigned([datetimeoffset]::UtcNow.AddMinutes(-1),[datetimeoffset]::UtcNow.AddDays(1))
        try {
            $simOp.transport[$member] = [Convert]::ToBase64String($recipient.RawData)
            $journal.recipients["$member/HpcTransport"] = $recipient.Thumbprint
        } finally { $recipient.Dispose() }
    }
    Set-Content "$work/state.json" ($journal | ConvertTo-Json -Depth 10)
    $exportArgs.Handoff = "$root/full-export"
    $null = & $exporter @exportArgs 6>$null
    $runArgs.Handoff = $exportArgs.Handoff
    $runArgs.Repository = $labRepo
    function Start-Sleep($Seconds) {
        # The real restart loop waits for >=55s. Simulate elapsed time only.
        if ($Seconds -eq 20) { Set-Variable -Name before -Scope 1 -Value ([datetimeoffset]::UtcNow.AddMinutes(-1)) }
    }
    function Invoke-WebRequest {
        param($Method,$Uri,$MaximumRedirection,$TimeoutSec,$ErrorAction,$SkipHttpErrorCheck,$Verbose,$Debug,$Headers,$ContentType,$Body)
        $prefix = "https://management.azure.com/subscriptions/$($settings.subscriptionId)/resourceGroups/$($settings.resourceGroup)/providers/Microsoft.Compute/virtualMachines/$($settings.labId)-"
        if ($Headers.Authorization -ne 'Bearer dummy' -or !$Uri.StartsWith($prefix) -or
            $Uri.Substring($prefix.Length) -notmatch '^(dc01|hn01|cn01|cn02)(/[^?]+)?\?api-version=2025-04-01') {
            throw 'Unexpected target.'
        }
        $vm = $Matches[1].ToUpperInvariant()
        $suffix = $Matches[2]
        $res = @{StatusCode=200;Content='';Headers=@{}}
        if (!$suffix -and $Method -eq 'GET') {
            $simOp.reads++
            $data = @{properties=@{vmId=$settings.vmIds[$vm];osProfile=@{computerName=$vm};provisioningState='Succeeded'}}
        } elseif ($suffix -eq '/restart' -and $Method -eq 'POST') {
            $simOp.boots++
            return $res
        } elseif ($suffix -eq '/instanceView' -and $Method -eq 'GET') {
            $simOp.ready++
            $data = @{vmAgent=@{statuses=@(@{code='ProvisioningState/succeeded'})}
                statuses=@(@{code='PowerState/running'},@{code='ProvisioningState/succeeded'})}
        } elseif ($suffix -match '^/runCommands/hpc-') {
            if ($Method -eq 'DELETE') { $simOp.pending.Remove($suffix);return $res }
            if ($Method -eq 'PUT') {
                $prop = ([Text.Encoding]::UTF8.GetString($Body) | ConvertFrom-Json).properties
                if ($prop.source.script -notmatch 'FromBase64String\("([a-z0-9+/=]+)"\)') { throw 'Missing request.' }
                $cfg = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Matches[1])) | ConvertFrom-Json
                if ($cfg.node -ne $vm -or $cfg.lab_id -ne $settings.labId) { throw 'Wrong VM.' }
                $reply = @{ready=$true;boot="$($simOp.boots)"}
                if ($cfg.action -eq 'HpcTransport') { $reply.der = $simOp.transport[$vm] }
                if ($cfg.action -in 'Stage','Job' -and !$prop.protectedParameters[0].value) { throw 'No envelope.' }
                if ($cfg.action -eq 'Job') {
                    $simOp.jobRuns++
                    $reply.jobs = foreach ($target in 'CN01','CN02') {
                        @{target=$target;hostname=$target;allocated_nodes=$target;state='Finished';identity='HPCLAB\hpcjob'
                          exit_code=0;job_id=($simOp.jobRuns*2 + [int]$target.Substring(2))}
                    }
                }
                $jsonReply = @{action=$cfg.action;node=$vm;data=$reply} | ConvertTo-Json -Depth 6 -Compress
                $simOp.pending[$suffix] = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($jsonReply))
                return $res
            }
            if ($Method -ne 'GET') { throw 'Unexpected HTTP method.' }
            if (!$simOp.pending[$suffix]) { $res.StatusCode=404;return $res }
            $data = @{properties=@{provisioningState='Succeeded';instanceView=@{
                executionState='Succeeded';exitCode=0;output="LAB_RESULT:$($simOp.pending[$suffix])"}}}
        } else { throw 'Unexpected request.' }
        $res.Content = $data | ConvertTo-Json -Depth 8
        return $res
    }
    foreach ($step in 'Test','Rotate','Rollback','Rotate','Retire','Test') {
        $runArgs.Action = $step
        $log = & $runner @runArgs *>&1
        if ("$log".Contains($credential) -or "$log" -notlike "*Completed $step.*") { throw 'Bad controller completion.' }
    }
    $final = Get-Content -Raw "$labRepo/.lab/$id/state.json" | ConvertFrom-Json
    if ($simOp.jobRuns -ne 7 -or $simOp.ready -ne 9 -or $simOp.reads -ne 24 -or $simOp.pending.Count -or
        $final.phase -ne 'done' -or (Test-Path "$labRepo/.lab/$id/v1.pfx") -or !(Test-Path "$labRepo/.lab/$id/v2.pfx")) {
        throw 'Controller sequence did not complete.'
    }
    Write-Host 'PASS real Invoke-Lab controller: Test, Rotate, Rollback, Rotate, Retire, Test with simulated HTTP and jobs'
} finally {
    $key.Dispose()
    Remove-Item -LiteralPath $root -Recurse -Force
}
