#requires -Version 7.4
# Synthetic controller interface. Authoritative Windows and Azure tests need the lab.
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
} finally {
    $key.Dispose()
    Remove-Item -LiteralPath $root -Recurse -Force
}
