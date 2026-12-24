# Reviewed lab adapter. Register-Run10Integration copies these exact bytes as Run10.psm1.
# The only writable interface with the independent fixture runner consists of
# fixed-name requests and one-time challenges. No commands, credentials or paths.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'

function Test-Run10Dependencies($Manifest,$Paths) {
    $root=$Paths.Source
    . "$root/mcm/agent/sandbox/Sandbox.ps1"
    . "$root/mcm/agent/Workflow.ps1"
    . "$root/run10/Schedule.ps1"
    $pins=Get-McmPinSet "$root/mcm/agent/sandbox/Mcm.files.json"
    foreach ($name in 'LabGuest','LabPki','LabCaEngine','Schedule','Station','PrepareStation','PrepareShares','PrepareClient','Archive') {
        $path="run10/$name.ps1"
        if ($pins[$path] -ine (Get-FileHash -LiteralPath "$root/$path").Hash) { throw "Missing or changed $name dependency." }
    }
    if (($pins['run10/LabIntegration.ps1'] -ine (Get-FileHash -LiteralPath $PSCommandPath).Hash) -or
        (@((Get-Run10Schedule).Source | Where-Object { $_ }) -join ',') -cne 'SelfSigned,LabCA,LabPfx,LabCSR,ExistingStore') {
        throw 'Unapproved Run 10 source or issuer profile.'
    }
    $observer="$($Paths.Handoff)/$($Manifest.runId)-observer.json"
    Assert-McmReadOnlyFile $observer
    Assert-OperatorPrivate $observer
    $o=Read-OperatorJson $observer
    if ($o.RunId -cne $Manifest.runId -or $o.LabId -cne $Manifest.labId -or
        $o.Expires -ne $Manifest.expiresUtc -or ($o.Trials -join ',') -cne ((Get-Run10Trials).Keys -join ',') -or
        $o.FixtureId -cnotmatch '^[a-f0-9]{32}\z' -or $o.FixtureId -ceq $Manifest.runId -or
        $o.RecoveryLab -cne $Manifest.labId) {
        throw 'No approved isolated recovery in the main lab.'
    }
    [pscustomobject]@{ready=$true;FixtureId=$o.FixtureId}
}

function Initialize-Run10Dependencies($Context) {
    $root=$Context.Paths.Source
    . "$root/mcm/agent/sandbox/Sandbox.ps1"
    . "$root/mcm/agent/Workflow.ps1"
    . "$root/run10/LabPki.ps1"
    $run=$Context.Manifest.runId
    foreach ($node in 'CA01','OPS01') {
        $tools=Invoke-McmRemote $Context $node Run10Tools @{
            Node=$node;RunId=$run;Uri=$Context.Media.Blobs.Tools.Uri;Sha256=$Context.Media.Blobs.Tools.Sha256
        }
        Assert-McmOk $tools
        if ($tools.RunId -cne $run -or $tools.Node -cne $node -or [version]$tools.Version -lt [version]'7.4.13') {
            throw 'PowerShell prerequisite not confirmed.'
        }
    }
    $s=Invoke-McmRemote $Context OPS01 Run10Signers @{Kind='Signing'}
    $t=Invoke-McmRemote $Context OPS01 Run10Signers @{Kind='Transport'}
    Assert-McmOk $s
    Assert-McmOk $t
    if ($s.RunId -cne $run -or $t.RunId -cne $run -or $s.OrderSignerSha256 -cnotmatch '^[0-9a-f]{64}\z') {
        throw 'Unbound station keys.'
    }
    $code=[Security.Cryptography.X509Certificates.X509Certificate2]::new([Convert]::FromBase64String($s.CodeDer))
    $build=[Security.Cryptography.X509Certificates.X509Certificate2]::new([Convert]::FromBase64String($t.BuildDer))
    try {
        if ($code.HasPrivateKey -or $build.HasPrivateKey -or $code.Subject -cne "CN=Hpc10-Code-$run" -or
            $build.Subject -cne "CN=Hpc10-Build-$run" -or $code.Thumbprint -cne $s.CodeSigner -or
            $build.Thumbprint -in $s.CodeSigner,$s.OrderSigner) { throw 'Unexpected public keys.' }
        $digest=Get-McmDigest $code.RawData
        foreach ($node in 'OPS01','HN01','CN01','CN02','CL01') {
            $trust=Invoke-McmRemote $Context $node Run10Publisher @{Signer=$digest;PublicDer=$s.CodeDer;TrustLabSigner=$true}
            Assert-McmOk $trust
            if ($trust.signer -cne $digest) { throw 'Wrong publisher on guest.' }
        }
        $pki=Initialize-Run10LabPki -Context $Context -OrderSigner $s.OrderSigner -OrderSignerSha256 $s.OrderSignerSha256
        $policy=@{RunId=$run;Expires=$Context.Manifest.expiresUtc;ApproveRetireA=$true;DeviceIds=$Context.State.Site.Ids
            CodeSigner=$s.CodeSigner;OrderSigner=$s.OrderSigner;OrderSignerSha256=$s.OrderSignerSha256
            SourceRoot='\\CM01.hpc.test\HpcPackages$'}
        foreach ($name in 'RootSha256','IssuerSha256','Recipients','BLeaf','CLeaf','CFileSha256','DLeaf','ELeaf','EThumbprint') {
            $policy[$name]=$pki.$name
        }
        $Context.LabRoot=$policy.RootSha256[0]
        $envelope=Protect-LabPayload $t.BuildDer @{Policy=$policy;setup_password=$Context.Credentials.setup_password
            job_password=$Context.Credentials.job_password}
        Invoke-McmRemote $Context OPS01 Run10Build @{Envelope=$envelope;Recipient=$build.Thumbprint}
    } finally { $build.Dispose();$code.Dispose() }
}

function Invoke-Run10Trial($Context,$Name) {
    $root=$Context.Paths.Source
    . "$root/mcm/agent/sandbox/Sandbox.ps1"
    . "$root/run10/Schedule.ps1"
    . "$root/run10/TrialEvidence.ps1"
    if ($Name -cnotin (Get-Run10Trials).Keys) { throw 'Unknown trial.' }
    $response=Wait-Run10Observer $Context $Name
    if ($response.FixtureId -cne $Context.FixtureId) { throw 'Different fixture.' }
    $proof=@{RunId=$Context.Manifest.runId;Name=$Name;Observed=$response.Observed;FixtureId=$response.FixtureId
        LogSha256=$response.LogSha256}
    $file="$($Context.Results)/Proof-$Name.json"
    if (Test-Path -LiteralPath $file) { throw 'Prior trial result.' }
    Write-LocalHpcFile $file ($proof | ConvertTo-Json -Compress -Depth 5)
    @{ready=$true;Isolated=$true;Name=$Name;RunId=$proof.RunId;Outcome=(Get-Run10Trials)[$Name]
        EvidenceSha256=(Get-FileHash -LiteralPath $file).Hash.ToLowerInvariant()}
}

Export-ModuleMember -Function Test-Run10Dependencies,Initialize-Run10Dependencies,Invoke-Run10Trial
