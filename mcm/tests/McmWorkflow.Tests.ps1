#requires -Version 7.4
# Cross-component coverage. No real ARM operations, SQL, installer or site.
using namespace System.Security.Cryptography
using namespace System.Security.Cryptography.X509Certificates
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/Fixtures.ps1"
. "$PSScriptRoot/../agent/sandbox/Sandbox.ps1"
. "$PSScriptRoot/../agent/Workflow.ps1"
. "$PSScriptRoot/../agent/Guest.ps1"

if ($IsWindows) {
    # The WSL private file writer uses UnixCreateMode. Exercise the controller
    # with equivalent local I/O here. Linux also runs the real permissions checks.
    function Write-LocalHpcFile($Path,$Content) { [IO.File]::WriteAllText($Path,$Content) }
    function Assert-OperatorPrivate($Path) { if (!(Test-Path $Path)) { throw 'Missing test file.' } }
}
$testRoot=[IO.Directory]::CreateTempSubdirectory('h08-controller-').FullName
$tf=New-TestInventory
$now=[datetimeoffset]::UtcNow
$manifest=@{subscriptionId=$tf.lab.value.subscription_id;labId=$tf.lab.value.lab_id
    runId=[guid]::NewGuid().ToString('N');expiresUtc=$now.AddHours(5).ToUnixTimeSeconds()}
$paths=@{Work=$testRoot;Inventory="$testRoot/inventory.json";Runtime="$testRoot/runtime";Media="$testRoot/media.json"}
$media=@{Schema=1;AcceptLicenseTerms=$true;ApproveTemporarySqlAdmin=$true;AllowUnsignedLabScripts=$true
    Bundle=$null;Blobs=@{};ExerciseRollback=$false;SelfSignedV1=$false;Retire=$false;TrustLabSigner=$false}
$until=$now.AddHours(7).ToString('yyyy-MM-ddTHH:mm:ssZ')
foreach ($name in 'Site','Sql','SqlModule','Prerequisites') {
    $media.Blobs[$name]=@{Sha256='a'*64;TreeSha256='b'*64
        Uri="https://example.blob.core.windows.net/isolated/$name.zip?sp=r&sr=b&se=$until&spr=https&sv=2025-01-05&sig=dummy"}
}
$keys=[RSA]::Create(2048)
try {
    $cert=[CertificateRequest]::new("CN=Transport-$($manifest.labId)-CM01",$keys,[HashAlgorithmName]::SHA256,[RSASignaturePadding]::Pkcs1).CreateSelfSigned($now.AddMinutes(-3),$now.AddDays(1))
    $public=[Convert]::ToBase64String($cert.RawData)
    Assert-McmApproval $media $manifest.expiresUtc
    # Synthetic signature blocks test only source binding. Windows validates
    # Authenticode independently on the signing machine, CM01 and the clients.
    $bundle=@{PublicDer=$public;Signer=Get-McmDigest $cert.RawData;Files=@{}}
    foreach ($name in Get-McmFiles | Where-Object { $_.EndsWith('.ps1') }) {
        $script=[IO.File]::ReadAllText((Get-McmScriptPath $name))
        $script+="`r`n# SIG # Begin signature block`r`n# VGVzdA==`r`n# SIG # End signature block`r`n"
        $bundle.Files[$name]=[Convert]::ToBase64String([Text.Encoding]::Unicode.GetPreamble()+[Text.Encoding]::Unicode.GetBytes($script))
    }
    $null=Read-McmScripts $bundle $true
    $bundle.Files['Content.ps1']=$bundle.Files['Invoke-Step.ps1']
    Assert-Blocked { Read-McmScripts $bundle $true } 'differs'
    $source=New-Item -ItemType Directory -Path "$testRoot/input"
    foreach ($name in $media.Blobs.Keys) {
        $null=New-Item -ItemType Directory -Path "$source/$name/sub"
        [IO.File]::WriteAllText("$source/$name/sub/text.txt",$name)
    }
    & "$PSScriptRoot/../agent/New-McmArchives.ps1" -InputDirectory $source.FullName -OutputDirectory "$testRoot/archives"
    . "$PSScriptRoot/../site/Site.Common.ps1"
    $archives=Get-Content -Raw -LiteralPath "$testRoot/archives/blobs.json" | ConvertFrom-Json -AsHashtable
    foreach ($name in $media.Blobs.Keys) {
        $zip="$testRoot/archives/$name.zip"
        [IO.Compression.ZipFile]::ExtractToDirectory($zip,"$testRoot/unpacked/$name")
        if ((Get-FileHash $zip).Hash -cne $archives[$name].Sha256 -or $archives[$name].Uri -or
            (Get-SiteMediaHash "$testRoot/unpacked/$name") -cne $archives[$name].TreeSha256) { throw 'Incorrect media tree binding.' }
    }
    Write-Host 'PASS signed source text binding and four ZIP round trips'
    $sample=$media.Blobs.Sql
    foreach ($mutation in @(
        @{from='sp=r';to='sp=rw'},@{from='sr=b';to='sr=c'},@{from='sp=r';to='sp=w&sp=r'},
        @{from='spr=https';to='spr=http'},@{from='https:';to='http:'},@{from='blob.core.windows.net';to='example.org'},
        @{from=$until;to=$now.AddMinutes(10).ToString('yyyy-MM-ddTHH:mm:ssZ')}
    )) {
        $entry=$sample.Clone()
        $entry.Uri=$entry.Uri.Replace($mutation.from,$mutation.to)
        Assert-Blocked { Assert-McmBlob $entry $manifest.expiresUtc } 'ZIP|SAS|permission'
    }
    $media.ApproveTemporarySqlAdmin=$false
    Assert-Blocked { Assert-McmApproval $media $manifest.expiresUtc } 'approval'
    $media.ApproveTemporarySqlAdmin=$true
    Write-LocalHpcFile $paths.Media ($media | ConvertTo-Json -Depth 6)
    Write-LocalHpcFile $paths.Inventory ($tf | ConvertTo-Json -Depth 8)
    $manifest.mediaSha256=(Get-FileHash $paths.Media).Hash
    $ctx=New-McmRunContext $paths $manifest
    $ctx.State.Transport.CM01=@{Pin=$cert.Thumbprint;Der=$public}
    if ($ctx.Package.Plan.Signed -or $ctx.Package.Files.Count -ne 16 -or
        ($ctx.Package.Files | ConvertTo-Json -Compress).Contains('dummy')) { throw 'Unexpected public package.' }
    & {
        $recovered=@{calls=@()}
        function Invoke-McmRemote {
            param($Context,$Node,$Action,$Payload,[switch]$PollOnly)
            if ($Node -ne 'SQL01' -or ($Action -eq 'EnableSqlInit' -and !$PollOnly)) { throw 'Repeated SQL grant.' }
            $recovered.calls+=@($Action)
            if ($PollOnly) { Remove-Item -LiteralPath "$testRoot/pending-SQL01.json" }
            @{ready=$true;reboot=$false}
        }
        Write-LocalHpcFile "$testRoot/pending-SQL01.json" '{"Node":"SQL01","Action":"EnableSqlInit"}'
        $ctx.State.SqlOpen=$true
        Revoke-McmSql $ctx
        if ($ctx.State.SqlOpen -or ($recovered.calls -join ',') -cne 'EnableSqlInit,RevokeSqlInit') {
            throw 'Pending SQL grant recovery incomplete.'
        }
    }
    $pin=[ordered]@{A=2}
    $index=New-McmIndex $pin @{x='abc'}
    if ($index.Revision.Length -ne 64) { throw 'Digest failure.' }
    # Rebuild representative full guest scripts, parse, decompress and inspect.
    foreach ($hostName in 'CM01','SQL01','HN01','CN01','CN02') {
        $files=Get-McmSupportFiles $hostName
        if ($files.Contains('mcm/agent/rollout/Rollout.ps1') -ne ($hostName -eq 'CM01')) { throw 'Unexpected rollout target.' }
        $code=New-McmGuestSource @{Action='Bootstrap';Payload=@{Files=$files}}
        $null=[scriptblock]::Create($code)
    }
    Assert-Blocked { Get-McmRemoteIdentity DC01 Bootstrap } 'target'
    Assert-Blocked { Get-McmRemoteIdentity HN01 Rollout } 'authorized'
    Assert-Blocked { Get-McmRemoteIdentity CM01 EnableSqlInit } 'authorized'
    $intent=@{Id='aa';Node='CM01';Action='Bootstrap'}
    Assert-Blocked { Read-McmAnswer ([pscustomobject]@{executionState='Succeeded';exitCode=0;output='bad'}) $intent } 'Truncated'
    & {
        $seen=@{puts=0;deletes=0;missing=$true;updates=0;replace=$false}
        function Start-Sleep { param($Seconds) }
        function Invoke-LabArm {
            param($Method,$Uri,$Subscription,$Body,[switch]$AllowMissing)
            if ($Subscription -ne $manifest.subscriptionId -or $Uri -notlike "*/$($manifest.subscriptionId)/resourceGroups/rg-$($manifest.labId)/*") { throw 'Scope.' }
            if ($Uri -notmatch 'runCommands') {
                $state='Succeeded'
                if ($seen.updates -gt 0) { $seen.updates--; $state='Updating' }
                $id=$tf.lab.value.vm_ids.CM01
                if ($seen.replace -and $state -eq 'Succeeded') { $id='replacement' }
                return [pscustomobject]@{properties=@{vmId=$id;osProfile=@{computerName='CM01'};provisioningState=$state}}
            }
            if ($Method -eq 'PUT') {
                $seen.puts++
                $source=$Body.properties.source.script
                if ($source.Contains($sample.Uri) -or $Body.properties.ContainsKey('runAsUser')) { throw 'Unprotected media.' }
                $compressed=[regex]::Match($source,'FromBase64String\("([A-Za-z0-9+/=]+)"\)').Groups[1].Value
                $stream=[IO.MemoryStream]::new([Convert]::FromBase64String($compressed))
                $reader=[IO.StreamReader]::new([IO.Compression.GZipStream]::new($stream,[IO.Compression.CompressionMode]::Decompress))
                try { $json=$reader.ReadToEnd() } finally { $reader.Dispose() }
                if ($json.Contains('dummy')) { throw 'SAS present in script.' }
                $request=$json | ConvertFrom-Json
                $cms=[Pkcs.EnvelopedCms]::new()
                $cms.Decode([Convert]::FromBase64String($request.Payload.Envelope))
                $cms.Decrypt([X509Certificate2Collection]::new($cert))
                $clear=[Text.Encoding]::UTF8.GetString($cms.ContentInfo.Content) | ConvertFrom-Json
                if ($clear.Uri -cne $sample.Uri) { throw 'Media decryption failed.' }
                $seen.id=$request.Id
                throw 'Simulated lost PUT reply'
            }
            if ($Method -eq 'DELETE') { $seen.deletes++;return }
            $data=@{node='CM01';action='Media';id=$seen.id;data=@{ready=$true}} | ConvertTo-Json -Compress
            $reply='MCM_RESULT:'+ [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($data))
            [pscustomobject]@{properties=[pscustomobject]@{
                provisioningState='Succeeded';instanceView=[pscustomobject]@{executionState='Succeeded';exitCode=0;output=$reply}
            }}
        }
        $seen.updates=32
        Assert-Blocked { Invoke-McmRemote $ctx CM01 Media $sample } 'Unready member'
        $seen.updates=1
        $seen.replace=$true
        Assert-Blocked { Invoke-McmRemote $ctx CM01 Media $sample } 'Replaced member'
        $seen.replace=$false
        $seen.updates=2
        Assert-Blocked { Invoke-McmRemote $ctx CM01 Media $sample } 'lost PUT'
        Assert-Blocked { Invoke-McmRemote $ctx CM01 Sql } 'Reconcile'
        $reverse=[ordered]@{Uri=$sample.Uri;TreeSha256=$sample.TreeSha256;Sha256=$sample.Sha256}
        Assert-McmOk (Invoke-McmRemote $ctx CM01 Media $reverse)
        Assert-Blocked { Invoke-McmRemote $ctx CM01 ReadResult -PollOnly } 'recovery target'
        if ($seen.puts -ne 1 -or $seen.deletes -ne 1) { throw 'Repeated or uncleaned guest request.' }
    }
    Write-Host 'PASS isolated media scope, pinned script set, generated guest, recipient encryption and lost ARM reply'
    & {
        # The real coordinator, including all checkpoints, runs over simulated
        # site hosts. Per-command and ledger checks have their own test suites.
        $fixture=@{reboot=0;grant=0;revoke=0;fail=$true;domain=0;tasks=0;install=0;export=0;last=0}
        function Initialize-McmDirectory { param($Context) $fixture.domain++ }
        function Invoke-McmBootstrap { param($Context,$Node) }
        function Send-McmDelivery { param($Context,$Phase)
            if ($Phase -eq 'Issue' -and !$Context.State.ProbeVerified) { throw 'Issued before verification.' }
        }
        function Restart-LabVM { param($Context,$Node) $fixture.reboot++ }
        function Invoke-McmRemote {
            param($Context,$Node,$Action,$Payload)
            $null=Get-McmRemoteIdentity $Node $Action
            $resp=@{ready=$true;reboot=$false}
            switch ($Action) {
                SqlTls { $resp.certificate=$public; $resp.sha256=Get-McmDigest $cert.RawData }
                Boundary { $resp.clientHash='b'*64 }
                Validate { $resp.resourceIds=@{CN01=1;CN02=2;SQL01=3;HN01=4} }
                Shares { $resp.ok=$true;$resp.RunId=$manifest.runId }
                Package { $resp.Revision=$Payload.Revision }
                EnableSqlInit { $fixture.grant++ }
                RevokeSqlInit { $fixture.revoke++ }
                Site {
                    $fixture.install++
                    if (!$fixture.reboot) { $resp.ready=$false; $resp.reboot=$true; $resp.boot='630000000000000000' }
                }
                Boot { $resp.boot='630000000000000001' }
            }
            [pscustomobject]$resp
        }
        function Invoke-McmBarrier {
            param($Context,$StepId,$Revision,$ResourceId,$RuntimePath,[switch]$AllowUnsignedLabScripts)
            if (!$AllowUnsignedLabScripts -or $ResourceId.Count -ne 4 -or $Revision -cne $ctx.Package.Revision) { throw 'Unbound barrier.' }
            if ($StepId -eq '05-sql' -and $fixture.fail) { throw 'Intentional SQL interruption' }
            if ([int]$StepId.Substring(0,2) -ne ($fixture.last+1)) { throw 'Barrier omitted or duplicated.' }
            $fixture.last++
            $fixture.tasks+=$ctx.Package.Plan.Steps[$fixture.last-1].Nodes.Count
        }
        function Export-McmAgentResults { param($Context,$Revision,$OutputDirectory) $fixture.export++ }
        Invoke-McmDeployment $ctx Preflight
        if ($fixture.last -ne 1 -or $fixture.reboot -ne 1 -or $fixture.install -ne 2) { throw 'Preflight or reboot mismatch.' }
        Assert-Blocked { Invoke-McmDeployment $ctx Install } 'Intentional SQL'
        if ($fixture.grant -ne 1 -or $fixture.revoke -ne 1 -or $ctx.State.Index -ne 4 -or $ctx.State.SqlOpen) { throw 'SQL access left open.' }
        $expiry=$ctx.Manifest.expiresUtc
        $ctx.Manifest.expiresUtc=[datetimeoffset]::UtcNow.AddMinutes(80).ToUnixTimeSeconds()
        Assert-Blocked { Invoke-McmDeployment $ctx Install } '85 minutes'
        if ($fixture.grant -ne 1 -or $ctx.State.SqlOpen -or $fixture.last -ne 4) { throw 'Grant near expiry.' }
        $ctx.Manifest.expiresUtc=$expiry
        $fixture.fail=$false
        $ctx=New-McmRunContext $paths $manifest
        Invoke-McmDeployment $ctx Install
        if ($fixture.last -ne 21 -or $fixture.revoke -ne 2) { throw 'Incomplete v1.' }
        $ctx.Manifest.expiresUtc=[datetimeoffset]::UtcNow.AddMinutes(74).ToUnixTimeSeconds()
        Assert-Blocked { Invoke-McmDeployment $ctx Rotate } '75 minutes'
        if ($ctx.State.Index -ne 21 -or $fixture.last -ne 21) { throw 'Deployment near expiry.' }
        $ctx.Manifest.expiresUtc=$expiry
        Invoke-McmDeployment $ctx Rotate
        if ($fixture.last -ne 31) { throw 'Incomplete rotation.' }
        Invoke-McmDeployment $ctx Run
        Invoke-McmDeployment $ctx Run
        if ($fixture.domain -ne 1 -or $fixture.tasks -ne 64 -or $fixture.last -ne 39 -or $fixture.export -ne 1) {
            throw 'Unexpected rerun or incomplete rollout.'
        }
    }
    Write-Host 'PASS WSL workflow, site reboot, SQL finally revoke, checkpoint replay, 39 barriers and export'
} finally {
    $keys.Dispose()
    if (Get-Variable cert -ErrorAction SilentlyContinue) { $cert.Dispose() }
    Remove-Item -Recurse -Force -LiteralPath $testRoot
}
