#requires -Version 7.4
# Real plans, ephemeral signing/transport keys, CMS, file layout, runtime checks.
# Only the share path and node name are replaced. No Windows stores are changed.
using namespace System.Security.Cryptography
using namespace System.Security.Cryptography.X509Certificates

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../Management/Hpc.Pki.ps1"
. "$PSScriptRoot/../Management/Orders.ps1"
. "$PSScriptRoot/../Operations/Runtime.ps1"

function New-TestIdentity([string]$Name,[switch]$Signer) {
    $key = [RSA]::Create(2048)
    try {
        $request = [CertificateRequest]::new("CN=$Name",$key,'SHA256',[RSASignaturePadding]::Pkcs1)
        $usage = if ($Signer) { 'DigitalSignature' } else { 'KeyEncipherment' }
        $purpose = if ($Signer) { '1.3.6.1.4.1.311.10.3.12' } else { '1.3.6.1.4.1.311.80.1' }
        $eku = [OidCollection]::new()
        $null = $eku.Add([Oid]::new($purpose))
        $request.CertificateExtensions.Add([X509KeyUsageExtension]::new($usage,$true))
        $request.CertificateExtensions.Add([X509EnhancedKeyUsageExtension]::new($eku,$false))
        $request.CertificateExtensions.Add([X509BasicConstraintsExtension]::new($false,$false,0,$true))
        $now = [datetimeoffset]::UtcNow
        $request.CreateSelfSigned($now.AddMinutes(-5),$now.AddDays(10))
    } finally { $key.Dispose() }
}

function Assert-NoSecret([string]$Text) {
    foreach ($value in $script:secrets) {
        if ($Text.Contains($value)) { throw 'Private material in a public result.' }
    }
}

function Assert-Rejection([scriptblock]$Test,[string]$Reason) {
    try { $null = & $Test } catch {
        Assert-NoSecret $_.Exception.Message
        if ($_.Exception.Message -notmatch $Reason) { throw }
        $script:rejected++
        return
    }
    throw "Accepted an invalid order. Expected $Reason"
}

function Test-Plan($Mode,$Active,$Prior,[int]$Expected) {
    $arguments = $script:base.Clone()
    $arguments.Generation = $Active
    $arguments.Mode = $Mode
    if ($Prior) { $arguments.Previous = $Prior }
    if ($Mode -ne 'Stage') {
        $arguments.SetupCredential = $script:setup
        $arguments.JobCredential = $script:job
    }
    $result = New-HpcOrders @arguments
    if ($result -is [array] -or $result.Mode -ne $Mode -or $result.Steps -ne $Expected -or
        $result.PlanSha256 -cne (Get-HpcDigest $result.PlanPath)) { throw "Invalid plan output for $Mode" }
    Assert-NoSecret ($result | ConvertTo-Json -Depth 20)
    $text = [IO.File]::ReadAllText($result.PlanPath)
    Assert-NoSecret $text
    if ($text -match '"[^"]*(Pfx|Password|PrivateKey|SecureString|Credential)[^"]*"\s*:') { throw 'Forbidden public field.' }
    $plan = Read-HpcJson $result.PlanPath
    if ($plan.Generation.Id -ne $Active.Id -or $plan.Steps.Count -ne $Expected) { throw 'Plan metadata mismatch.' }

    foreach ($step in $plan.Steps) {
        if (!$script:ids.Add($step.Id)) { throw 'Step identifier reused.' }
        $node = $step.Node
        $env:COMPUTERNAME = $node
        $sharePath = [IO.Path]::Combine($script:cluster.Exchange,'Orders',$node,"$($step.Id).cms")
        if ([IO.File]::Exists($sharePath)) { throw 'Order published before dispatch.' }
        $file = [IO.Path]::Combine($script:base.Directory,"$($step.Id).cms")
        if ((Get-HpcDigest $file) -cne $step.OrderSha256) { throw 'Unexpected order digest.' }
        $envelope = [IO.File]::ReadAllText($file)
        Assert-NoSecret $envelope
        $order = Unprotect-HpcOrder $envelope $script:cluster.OrderSignerSha256 $script:devices[$node]
        $check = @{
            Cluster=$script:cluster; Order=$order; OperationId=$step.Id
            Revision=$step.Revision; Kind=$step.Kind; Phase='Execute'
        }
        Assert-HpcOrder @check
        if ($step.Reboot) {
            $check.Phase = 'Verify'
            Assert-HpcOrder @check
            $check.Phase = 'Execute'
        }
        if ($order.Action -cne $step.Action -or $order.Generation.Id -cne $step.Generation.Id -or
            $order.Issued -ne $plan.Issued -or $order.Expires -ne $plan.Expires) { throw 'Wrong order metadata.' }
        Assert-NoSecret ($order.Generation | ConvertTo-Json -Depth 10)
        if ($order.Previous) { Assert-NoSecret ($order.Previous | ConvertTo-Json -Depth 10) }

        # Check both inclusion and absence independently of the runtime validator.
        $sendKey = $step.Action -eq 'Stage' -and $Active.Source -ne 'ExistingStore'
        $needsSetup = $step.Action -notin 'Stage','Test','SqlMachine'
        $needsJob = $step.Action -in 'Job','Automatic','Multi','Sweep'
        $cms = [Security.Cryptography.Pkcs.SignedCms]::new()
        $cms.Decode([Convert]::FromBase64String($envelope))
        $header = [Text.Encoding]::UTF8.GetString($cms.ContentInfo.Content) | ConvertFrom-Json
        $private = $sendKey -or $needsSetup -or $needsJob
        if (($header.Format -ceq 'HPC-Order-1') -ne $private) { throw "Wrong confidentiality for $($step.Action)." }
        if (!$private) {
            $unknown=$order.PSObject.Copy()
            $unknown|Add-Member NoteProperty AdditionalSecret 'test'
            if (Test-HpcPublicOrder $unknown) { throw 'Unknown payload was declassified.' }
        }
        $expectedKey = if ($sendKey) { [Convert]::ToBase64String($Active.Pfx) } else { '' }
        $expectedPassword = if ($sendKey) { [Net.NetworkCredential]::new('', $Active.Password).Password } else { '' }
        $setupValue = if ($needsSetup) { $script:setup.GetNetworkCredential().Password } else { '' }
        $jobValue = if ($needsJob) { $script:job.GetNetworkCredential().Password } else { '' }
        if ($order.Pfx -cne $expectedKey -or $order.PfxPassword -cne $expectedPassword -or
            $order.SetupPassword -cne $setupValue -or $order.JobPassword -cne $jobValue) {
            throw "Unexpected secret selection for $($step.Action)."
        }

        # A valid signature alone cannot authorize an unexpected secret or phase.
        foreach ($field in 'Pfx','PfxPassword','SetupPassword','JobPassword') {
            $mutated = $order.PSObject.Copy()
            $mutated.$field = if ($order.$field) { '' } else { $script:secrets[0] }
            $check.Order = $mutated
            Assert-Rejection { Assert-HpcOrder @check } 'order payload'
        }
        $check.Order = $order
        $check.OperationId = [guid]::NewGuid().ToString('N')
        Assert-Rejection { Assert-HpcOrder @check } 'not valid'
    }
    "PASS $Mode ($($Active.Source)), $Expected signed orders with payload-dependent encryption."
}

$cluster = Read-HpcJson "$PSScriptRoot/../examples/Cluster.json"
Assert-HpcProfile $cluster
$share = $cluster.Exchange
$validateProfile = (Get-Command Assert-HpcProfile).ScriptBlock
$originalNode = $env:COMPUTERNAME
$root = [IO.Directory]::CreateTempSubdirectory('HpcOrderTest')
$devices = @{}
$ids = [Collections.Generic.HashSet[string]]::new()
$rejected = 0
$generations = @()
$signer = $setup = $job = $null
try {
    $cluster.Exchange = $root.FullName
    function Assert-HpcProfile($Cluster) {
        if ($Cluster.Exchange -cne $script:root.FullName) { throw 'Unexpected test exchange path.' }
        $copy = $Cluster.PSObject.Copy()
        $copy.Exchange = $script:share
        & $script:validateProfile $copy
    }
    $signer = New-TestIdentity Operator -Signer
    $cluster.OrderSignerSha256 = Get-HpcEnvelopeSha256 $signer
    foreach ($node in @($cluster.Head) + $cluster.Computes) {
        $devices[$node] = New-TestIdentity $node
        $cluster.Recipients.$node = Get-HpcEnvelopeSha256 $devices[$node]
        [IO.File]::WriteAllBytes("$root/$node.cer",$devices[$node].RawData)
        $null = [IO.Directory]::CreateDirectory("$root/Orders/$node")
    }
    $release = [pscustomobject]@{
        Id=[guid]::NewGuid().ToString('N'); Cluster=$cluster.Name; Build='6.3.8364.0'
        Management=@{Revision='a'*64}; Operations=@{Revision='b'*64}; Setup=@{Revision='c'*64}
    }
    $base = @{
        Cluster=$cluster; Release=$release; Directory=$root.FullName
        RecipientDirectory=$root.FullName; Signer=$signer
    }
    $secrets = @([guid]::NewGuid().ToString('N'),[guid]::NewGuid().ToString('N'))
    $setup = [pscredential]::new($cluster.SetupUser,(ConvertTo-SecureString $secrets[0] -AsPlainText -Force))
    $job = [pscredential]::new($cluster.JobUser,(ConvertTo-SecureString $secrets[1] -AsPlainText -Force))
    $first = New-HpcSelfSignedCertificate -Cluster $cluster
    $generations += $first
    $second = New-HpcSelfSignedCertificate -Cluster $cluster
    $generations += $second
    $pfx = Join-Path $root.FullName 'incoming.p12'
    [IO.File]::WriteAllBytes($pfx,$second.Pfx)
    $external = Import-HpcExternalCertificate $cluster $pfx $second.Password SelfSigned $second.LeafSha256
    $generations += $external
    [IO.File]::Delete($pfx)
    foreach ($generation in $generations) {
        $secrets += [Net.NetworkCredential]::new('', $generation.Password).Password
        $secrets += [Convert]::ToBase64String($generation.Pfx)
    }
    $store = Register-HpcExistingCertificate $cluster $second.Thumbprint $second.LeafSha256 SelfSigned
    $old = Get-HpcPublicGeneration $cluster $first
    $new = Get-HpcPublicGeneration $cluster $second
    $n = 1 + $cluster.Computes.Count
    Test-Plan Install $first $null (3*$n+7)
    Test-Plan Stage $second $null $n
    Test-Plan Stage $external $null $n
    Test-Plan Stage $store $null $n
    Test-Plan Rotate $new $old (4*$n+7)
    Test-Plan Rollback $old $new (4*$n+7)
    Test-Plan Validate $new $null ($n+5)
    Test-Plan Retire $new $old (3*$n+5)
    Assert-Rejection { New-HpcOrders @base -Mode Install -Generation $first } 'credentials'
    Assert-Rejection {
        New-HpcOrders @base -Mode Validate -Generation $new -SetupCredential $job -JobCredential $setup
    } 'credentials'
    Assert-Rejection { New-HpcOrders @base -Mode Rotate -Generation $old -Previous $old } 'distinct'
    Assert-Rejection { New-HpcOrders @base -Mode Retire -Generation $old -Previous $store } 'external'
    Assert-Rejection { New-HpcOrders @base -Mode Stage -Generation $old } 'private transport'
    $tampered = $base.Clone()
    $tampered.Signer = $devices[$cluster.Head]
    Assert-Rejection { New-HpcOrders @tampered -Mode Stage -Generation $second } 'wrong order signer'
    Clear-HpcGenerationSecret $first
    Assert-Rejection { New-HpcOrders @base -Mode Stage -Generation $first } 'private transport'
    "PASS $($ids.Count) end-to-end orders, $rejected rejected inputs. No ConfigMgr or SMB."
} finally {
    $env:COMPUTERNAME = $originalNode
    foreach ($generation in $generations) { Clear-HpcGenerationSecret $generation }
    foreach ($device in $devices.Values) { $device.Dispose() }
    if ($signer) { $signer.Dispose() }
    if ($setup) { $setup.Password.Dispose() }
    if ($job) { $job.Password.Dispose() }
    $root.Delete($true)
}
