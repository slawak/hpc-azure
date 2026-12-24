#requires -Version 7.4
# WSL boundary. The VM transport, Windows stores, site and isolated CA are
# doubles. Registration, module invocation, public certificate serialization,
# CMS encryption/decryption, station policy and target checks are real.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if (!$IsLinux) { 'SKIP WSL lab adapter file modes on other systems.'; return }
$repo=[IO.Path]::GetFullPath("$PSScriptRoot/..")
. "$repo/mcm/tests/Fixtures.ps1"
. "$repo/mcm/agent/sandbox/Sandbox.ps1"
. "$repo/mcm/agent/Workflow.ps1"
. "$repo/run10/Controller.ps1"
. "$repo/run10/PrepareStation.ps1"
. "$repo/run10/LabGuest.ps1"
. "$repo/src/guest/Main.ps1"

function Assert-McmReadOnlyFile($Path) { Assert-OperatorPrivate $Path }
function New-AdapterKey($Name) {
    $rsa=[Security.Cryptography.RSA]::Create(2048)
    try {
        $request=[Security.Cryptography.X509Certificates.CertificateRequest]::new(
            "CN=Hpc10-$Name-$run",$rsa,'SHA256',[Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $request.CreateSelfSigned([datetimeoffset]::UtcNow.AddMinutes(-1),[datetimeoffset]::UtcNow.AddDays(7))
    } finally { $rsa.Dispose() }
}

# The signer, publisher and build entry points are called with the same
# deserialized request shape as Managed Run Command. No Windows store writes.
function Invoke-TestGuest($Context,$Node,$Action,$Payload) {
    $Context.Calls.Add("$Node/$Action")
    $identity=Get-McmRemoteIdentity $Node $Action
    $json=@{RunId=$Context.Manifest.runId;Node=$Node;Identity=$identity;Payload=$Payload} | ConvertTo-Json -Depth 10
    foreach ($secret in $Context.Credentials.setup_password,$Context.Credentials.job_password) {
        if ($json.Contains($secret) -or $json -match 'setup_password|job_password|PrivateKey') {
            throw 'Plaintext secret or private key in VM request.'
        }
    }
    $request=$json | ConvertFrom-Json
    switch ($Action) {
        Run10Tools {
            if ($identity -cne 'SYSTEM' -or $Node -cnotin 'CA01','OPS01') { throw 'Wrong tools target.' }
            @{ready=$true;Node=$Node;RunId=$request.RunId;Version='7.4.13'}
        }
        Run10Signers {
            function Test-Path($LiteralPath) { $LiteralPath -like '*ConfigurationManager.psd1' }
            function Get-ChildItem($Path) {
                if ($Path -cne 'Cert:\CurrentUser\My') { throw 'Unexpected signer store.' }
                $Context.Keys.Values
            }
            $response=New-Run10Signers $request
            if ($request.Payload.Kind -eq 'Transport') {
                if ($Context.Fault -eq 'KeySwap') { $response.BuildDer=[Convert]::ToBase64String($Context.Keys.Code.RawData) }
                if ($response.BuildDer -cne [Convert]::ToBase64String($Context.Keys.Build.RawData) -and !$Context.Fault) {
                    throw 'Non-public transport material.'
                }
            } elseif ($response.CodeDer -cne [Convert]::ToBase64String($Context.Keys.Code.RawData) -or
                $response.OrderSignerSha256 -cne (Get-McmDigest $Context.Keys.Order.RawData).ToLowerInvariant()) {
                throw 'Wrong station public material.'
            }
            $response
        }
        Run10Publisher {
            function Install-McmPublisher($Request) {
                $digest=Get-McmDigest $Context.Keys.Code.RawData
                if ($Request.Payload.Signer -cne $digest -or
                    $Request.Payload.PublicDer -cne [Convert]::ToBase64String($Context.Keys.Code.RawData)) {
                    throw 'Wrong guest publisher payload.'
                }
                if ($Context.Fault -eq 'Publisher') { $digest='f'*64 }
                @{ready=$true;signer=$digest}
            }
            Install-Run10Publisher $request
        }
        Run10Build {
            if ($request.Payload.Recipient -cne $Context.Keys.Build.Thumbprint -or
                ($request.Payload.PSObject.Properties.Name | Sort-Object) -join ',' -cne 'Envelope,Recipient') {
                throw 'Unexpected build transport.'
            }
            function Get-Item($LiteralPath,$ErrorAction) {
                if ($LiteralPath -cne "Cert:\CurrentUser\My\$($Context.Keys.Build.Thumbprint)") { throw 'Wrong CMS store.' }
                $Context.Keys.Build
            }
            Start-Run10Build $request
        }
        default { throw 'Unexpected VM action.' }
    }
}

$dir=[IO.Directory]::CreateTempSubdirectory().FullName
$run=[guid]::NewGuid().ToString('N')
$oldConsole=$env:SMS_ADMIN_UI_PATH
$keys=@{}
$mounted=$false
try {
    foreach ($name in 'Build','Order','Code') { $keys[$name]=New-AdapterKey $name }
    $env:SMS_ADMIN_UI_PATH='fixture'
    $source="$dir/source"
    foreach ($name in 'handoff','source','source/run10','source/mcm','source/mcm/agent','source/mcm/agent/access',
        'source/mcm/agent/sandbox','drive','drive/Program Files','drive/Program Files/Hpc08Agent','drive/Program Files/Hpc08Agent/run10') {
        New-OperatorDirectory "$dir/$name"
    }
    $null=New-PSDrive -Name C -PSProvider FileSystem -Root "$dir/drive" -Scope Local
    $mounted=$true
    # Keep the actual guest build entry point, replacing the Windows package
    # build with a station-profile check after the real CMS boundary.
    Write-LocalHpcFile "$dir/drive/Program Files/Hpc08Agent/run10/PrepareStation.ps1" @'
function Write-HpcOnce($Path,$Value) {
    if ($Path -cne 'C:\Hpc08Media\LabInput\Station.json') { throw 'Unexpected station output.' }
    $Context.Policy=$Value
}
function Get-HpcDigest($Path) { 'a'*64 }
function Initialize-Run10Station {
    param($InputDirectory,$InputSha256,$RunId,$MediaPath,$SetupCredential,$JobCredential)
    if ($InputDirectory -cne 'C:\Hpc08Media\LabInput' -or $InputSha256 -cne 'a'*64 -or
        $MediaPath -cne 'C:\Hpc08Media\media\v8364.zip' -or
        $SetupCredential.UserName -cne 'HPCLAB\hpcsetup' -or $JobCredential.UserName -cne 'HPCLAB\hpcjob' -or
        $SetupCredential.GetNetworkCredential().Password -cne $Context.Credentials.setup_password -or
        $JobCredential.GetNetworkCredential().Password -cne $Context.Credentials.job_password) { throw 'Wrong build credentials.' }
    $null=New-Run10Profiles $Context.Policy $RunId ([datetimeoffset]::UtcNow.ToUnixTimeSeconds())
    @{ready=$true;RunId=$RunId}
}
'@
    foreach ($file in Get-ChildItem "$repo/run10/*.ps1" -File) {
        [IO.File]::Copy($file.FullName,"$source/run10/$($file.Name)")
    }
    $literalRepo=$repo.Replace("'","''")
    Write-LocalHpcFile "$source/mcm/agent/sandbox/Sandbox.ps1" (@'
. 'REPO/mcm/agent/sandbox/Sandbox.ps1'
function Get-McmSandboxPaths {
    $dir=[IO.Path]::GetFullPath("$PSScriptRoot/../../../..")
    @{Source="$dir/source";Handoff="$dir/handoff";Manifest="$dir/handoff/agent.json";Media="$dir/handoff/media.json"}
}
function Assert-McmReadOnlyFile($Path) { Assert-OperatorPrivate $Path }
'@.Replace('REPO',$literalRepo))
    Write-LocalHpcFile "$source/mcm/agent/access/Agent.ps1" (@'
. 'REPO/mcm/agent/AccessMode.ps1'
function Assert-McmAgentManifest($Manifest) { if (!$Manifest.run10) { throw 'Not Run 10.' } }
'@.Replace('REPO',$literalRepo))
    Write-LocalHpcFile "$source/mcm/agent/Workflow.ps1" (@'
. 'REPO/mcm/agent/Workflow.ps1'
function Invoke-McmRemote($Context,$Node,$Action,$Payload) { & $Context.Dispatch $Context $Node $Action $Payload }
'@.Replace('REPO',$literalRepo))
    Write-LocalHpcFile "$source/run10/LabPki.ps1" @'
function Initialize-Run10LabPki($Context,$OrderSigner,$OrderSignerSha256) {
    if ($OrderSigner -cne $Context.Keys.Order.Thumbprint -or
        $OrderSignerSha256 -cne (Get-McmDigest $Context.Keys.Order.RawData).ToLowerInvariant()) { throw 'Wrong order signer.' }
    @{RootSha256=@('a'*64);IssuerSha256=@('a'*64);Recipients=@{HN01='b'*64;CN01='c'*64;CN02='d'*64}
        BLeaf='1'*64;CLeaf='2'*64;DLeaf='3'*64;ELeaf='4'*64;CFileSha256='5'*64;EThumbprint='6'*40}
}
'@
    $pins=Read-OperatorJson "$repo/mcm/agent/sandbox/Mcm.files.json"
    foreach ($file in Get-ChildItem "$source/run10/*.ps1") {
        $pins["run10/$($file.Name)"]=(Get-FileHash -LiteralPath $file.FullName).Hash.ToLowerInvariant()
    }
    Write-LocalHpcFile "$source/mcm/agent/sandbox/Mcm.files.json" ($pins|ConvertTo-Json -Compress)
    $paths=@{Source=$source;Handoff="$dir/handoff";Manifest="$dir/handoff/agent.json";Media="$dir/handoff/media.json"}
    $now=[datetimeoffset]::UtcNow.ToUnixTimeSeconds()
    $m=@{run10=$true;expiresUnix=$now+172800;expiresUtc=$now+171900;mediaUntil=$now+36000
        imageVersion='26100.1234.250101';timerGrant=$null;runId=$run;labId='hpcmcm08-01234567'}
    Write-LocalHpcFile $paths.Manifest ($m|ConvertTo-Json)
    Write-LocalHpcFile $paths.Media '{"Schema":2,"VmEvaluation":true}'
    $register=@{ModuleSha256=$pins['run10/LabIntegration.ps1'];ConfirmLab=$m.labId
        RetireSelfSignedA=$true;IsolatedFailureTests=$true;DestroyOnExit=$true}
    & "$source/run10/Register-Run10Integration.ps1" @register
    Assert-Blocked { & "$source/run10/Register-Run10Integration.ps1" @register } 'prior handoff'
    $api=Get-Run10Integration $paths $m
    $o=@{RunId=$run;LabId=$m.labId;Expires=$m.expiresUtc;Trials=@((Get-Run10Trials).Keys)
        FixtureId='b'*32;RecoveryLab='hpcmcm08-87654321'}
    $observer="$dir/handoff/$run-observer.json"
    Write-LocalHpcFile $observer ($o|ConvertTo-Json)
    Assert-Blocked { & $api['Test-Run10Dependencies'] $m $paths } 'isolated recovery'
    $o.RecoveryLab=$m.labId
    Write-LocalHpcFile $observer ($o|ConvertTo-Json)
    $preflight=& $api['Test-Run10Dependencies'] $m $paths
    Assert-McmOk $preflight
    if ($preflight.FixtureId -cne $o.FixtureId) { throw 'Wrong fixture.' }
    $ctx=@{Paths=$paths;Manifest=$m;Media=@{Blobs=@{Tools=@{Uri='private';Sha256='f'*64}}};Keys=$keys;Credentials=(New-TestInventory).credentials.value
        State=@{Site=@{Ids=@{HN01=1;CN01=2;CN02=3;OPS01=4;CL01=5;SQL01=6}}}
        Dispatch=(Get-Command Invoke-TestGuest).ScriptBlock;Calls=[Collections.Generic.List[string]]::new();Fault=''}
    $initialize={ & $api['Initialize-Run10Dependencies'] $ctx }
    $ctx.Fault='KeySwap'
    Assert-Blocked $initialize 'Unexpected public keys'
    $ctx.Fault='Publisher'
    Assert-Blocked $initialize 'Wrong publisher'
    $ctx.Fault=''
    $ctx.Calls.Clear()
    $answer=& $initialize
    Assert-McmOk $answer
    $targets=@('CA01/Run10Tools','OPS01/Run10Tools','OPS01/Run10Signers','OPS01/Run10Signers',
        'OPS01/Run10Publisher','HN01/Run10Publisher','CN01/Run10Publisher','CN02/Run10Publisher','CL01/Run10Publisher','OPS01/Run10Build')
    if ($answer.RunId -cne $run -or ($ctx.Calls -join ',') -cne ($targets -join ',') -or
        $ctx.LabRoot -cne 'a'*64 -or $ctx.Policy.DeviceIds.CL01 -ne 5) { throw 'Station target or policy mismatch.' }
    Assert-Blocked { & $api['Invoke-Run10Trial'] $ctx 'Unapproved' } 'Unknown trial'
    $ctx.FixtureId=$preflight.FixtureId
    $ctx.Results="$dir/results"
    New-OperatorDirectory $ctx.Results
    $challenge=@{RunId=$run;Name='WrongSan';Token=[guid]::NewGuid().ToString('N');Digest=''}
    Write-LocalHpcFile "$dir/results/Request-WrongSan.json" ($challenge|ConvertTo-Json)
    $reply=$challenge+@{FixtureId=$ctx.FixtureId;Observed=(Get-Run10Observation WrongSan);LogSha256='7'*64}
    $reply.Token='0'*32
    $file="$dir/handoff/$run-WrongSan.json"
    Write-LocalHpcFile $file ($reply|ConvertTo-Json)
    Assert-Blocked { & $api['Invoke-Run10Trial'] $ctx WrongSan } 'Foreign or stale'
    $reply.Token=$challenge.Token
    Write-LocalHpcFile $file ($reply|ConvertTo-Json)
    $proof=& $api['Invoke-Run10Trial'] $ctx WrongSan
    Confirm-Run10Trial $ctx WrongSan $proof
    Assert-Blocked { & $api['Invoke-Run10Trial'] $ctx WrongSan } 'Prior trial'
    if ($proof.Outcome -cne 'BindingRejected' -or
        $proof.EvidenceSha256 -ine (Get-FileHash "$dir/results/Proof-WrongSan.json").Hash) {
        throw 'Trial not bound to retained proof.'
    }
    [IO.File]::AppendAllText("$source/run10/LabGuest.ps1",' ')
    Assert-Blocked { & $api['Test-Run10Dependencies'] $m $paths } 'changed LabGuest'
} finally {
    $env:SMS_ADMIN_UI_PATH=$oldConsole
    if ($mounted) { Remove-PSDrive C -Scope Local }
    foreach ($key in $keys.Values) { $key.Dispose() }
    [IO.Directory]::Delete($dir,$true)
}
'PASS registered lab adapter, pinned preflight, signer and guest boundaries, live in-memory CMS round trip and station policy.'
