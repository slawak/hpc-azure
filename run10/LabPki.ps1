# PowerShell 7 controller. Only public PKI records and signed ciphertext cross ARM.
function Initialize-Run10LabPki($Context,[string]$OrderSigner,[string]$OrderSignerSha256) {
    $run=$Context.Manifest.runId
    if (!$Context.Manifest.run10 -or $run -cnotmatch '^[a-f0-9]{32}\z' -or
        $OrderSigner -notmatch '^[a-f0-9]{40}\z' -or $OrderSignerSha256 -cnotmatch '^[a-f0-9]{64}\z') {
        throw 'Missing Run 10 signing approval.'
    }
    function Digest([byte[]]$Bytes) {
        [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)).ToLowerInvariant()
    }
    function Invoke-PkiStep($HostName,$Action,$Data) {
        $reply=Invoke-McmRemote $Context $HostName $Action $Data
        Assert-McmOk $reply
        $reply
    }
    $issuer=Invoke-PkiStep CA01 Run10Authority @{Mode='Initialize'}
    $root=[Security.Cryptography.X509Certificates.X509Certificate2]::new([Convert]::FromBase64String($issuer.Der))
    try {
        if ($root.HasPrivateKey -or $root.Subject -cne "CN=HPC10-$run" -or $root.Subject -cne $root.Issuer -or
            !$root.Extensions['2.5.29.19'].CertificateAuthority) { throw 'Unapproved workgroup CA.' }
        $pin=Digest $root.RawData
    } finally { $root.Dispose() }
    $recipients=@{}
    $policy=@{RootSha256=@($pin);IssuerSha256=@($pin);Recipients=@{}}
    $nodes='HN01','CN01','CN02','CL01','OPS01'
    foreach ($node in $nodes) {
        $answer=Invoke-PkiStep $node Run10Trust @{Mode='Initialize';RootSha256=$pin;RootDer=$issuer.Der}
        if ($answer.Node -cne $node -or $answer.RootSha256 -cne $pin) { throw 'Wrong root installation.' }
        if ($node -cin 'CL01','OPS01') { continue }
        $recipients[$node]=$answer.RecipientDer
        $policy.Recipients[$node]=Digest ([Convert]::FromBase64String($answer.RecipientDer))
    }
    $issued=@{}
    $evidence=[ordered]@{RunId=$run;RootSha256=$pin;Requests=@{};Leaves=@{};Hosts=@{}}
    foreach ($slot in 'Probe','B','C','D','E') {
        $binding=@{Generation=$slot;RootSha256=$pin}
        $request=Invoke-PkiStep OPS01 Run10Enrollment ($binding+@{Mode='Request'})
        $requestHash=Digest ([Convert]::FromBase64String($request.Csr))
        if ($request.Generation -cne $slot -or $requestHash -cne $request.RequestSha256 -or
            $requestHash -cin $evidence.Requests.Values) { throw 'Reused or unexpected CSR.' }
        $evidence.Requests[$slot]=$requestHash
        $binding.RequestSha256=$requestHash
        $pending=Invoke-PkiStep CA01 Run10Authority ($binding+@{Mode='Submit';Csr=$request.Csr})
        if ($pending.Generation -cne $slot -or $pending.RequestSha256 -cne $requestHash) { throw 'Wrong pending request.' }
        $leaf=Invoke-PkiStep CA01 Run10Authority ($binding+@{Mode='Approve'})
        if ($leaf.Generation -cne $slot -or $leaf.RequestSha256 -cne $requestHash) { throw 'Wrong lab response.' }
        $cert=[Security.Cryptography.X509Certificates.X509Certificate2]::new([Convert]::FromBase64String($leaf.Der))
        try {
            $hash=Digest $cert.RawData
            if ($hash -cin $evidence.Leaves.Values -or $cert.HasPrivateKey -or $cert.Issuer -cne "CN=HPC10-$run" -or
                $cert.Subject -cne 'CN=HN01' -or !$cert.Extensions['2.5.29.31']) { throw 'Wrong issued certificate.' }
            $issued[$slot]=$leaf.Der
            $evidence.Leaves[$slot]=$hash
            if ($slot -eq 'Probe') { $evidence.ProbeSerial=$cert.SerialNumber }
            else { $policy[$slot+'Leaf']=$hash }
            if ($slot -eq 'E') { $policy.EThumbprint=$cert.Thumbprint }
        } finally { $cert.Dispose() }
    }
    $crl=Invoke-PkiStep CA01 Run10Authority @{Mode='RevokeProbe';RootSha256=$pin}
    if ($crl.Serial -cne $evidence.ProbeSerial -or $crl.CrlSha256 -cnotmatch '^[a-f0-9]{64}\z') { throw 'Wrong probe CRL.' }
    $evidence.CrlSha256=$crl.CrlSha256
    foreach ($node in $nodes) {
        $audit=Invoke-PkiStep $node Run10Trust @{Mode='Verify';RootSha256=$pin;CrlSha256=$crl.CrlSha256
            Serial=$crl.Serial;ValidDer=$issued.B;ProbeDer=$issued.Probe}
        if ($audit.Node -cne $node -or $audit.CrlSha256 -cne $crl.CrlSha256 -or $audit.Revoked -cne $crl.Serial -or
            $audit.Valid -ine $policy.BLeaf -or $audit.WrongSan -isnot [bool] -or !$audit.WrongSan) {
            throw 'Incomplete independent PKI preflight.'
        }
        $evidence.Hosts[$node]=@{Revoked=$audit.Revoked;Valid=$audit.Valid;WrongSan=$audit.WrongSan;CrlSha256=$audit.CrlSha256}
    }
    foreach ($slot in 'B','C','D','E') {
        $answer=Invoke-PkiStep OPS01 Run10Enrollment @{Mode='Receive';RootSha256=$pin;Generation=$slot
            RequestSha256=$evidence.Requests[$slot];Der=$issued[$slot];Leaf=$evidence.Leaves[$slot]}
        if ($answer.Generation -cne $slot -or $answer.Leaf -cne $evidence.Leaves[$slot]) { throw 'Wrong OPS01 leaf.' }
        if ($slot -eq 'C') { $policy.CFileSha256=$answer.CFileSha256 }
    }
    foreach ($node in 'HN01','CN01','CN02') {
        $target=@{Mode='Preinstall';RootSha256=$pin;Leaf=$policy.ELeaf
            RecipientSha256=$policy.Recipients[$node];OrderSignerSha256=$OrderSignerSha256}
        $message=''
        for ($i=0;$i -lt 16;$i++) {
            $part=Invoke-PkiStep OPS01 Run10Enrollment ($target+@{Target=$node;Offset=$i
                RecipientDer=$recipients[$node];OrderSigner=$OrderSigner})
            if (!$i) { $size=$part.Length;$digest=$part.Digest }
            if ($part.Offset -ne $i -or $part.Length -ne $size -or $size -lt 1 -or $size -gt 32000 -or
                $part.Digest -cne $digest -or $part.Block.Length -ne [math]::Min(2000,([int]$size-$message.Length))) {
                throw 'Malformed encrypted E handoff.'
            }
            $message+=$part.Block
            if ($message.Length -eq $size) { break }
        }
        if ($message.Length -ne $size -or (Digest ([Text.Encoding]::ASCII.GetBytes($message))) -cne $digest) {
            throw 'Incomplete encrypted E handoff.'
        }
        $answer=Invoke-PkiStep $node Run10Trust ($target+@{Envelope=$message;Thumbprint=$policy.EThumbprint})
        if ($answer.Node -cne $node -or $answer.Leaf -cne $policy.ELeaf) { throw 'Unconfirmed E installation.' }
        $evidence.Hosts[$node].Preinstalled=$answer.Leaf
    }
    Write-LocalHpcFile "$($Context.Results)/LabPki.json" ($evidence|ConvertTo-Json -Depth 6 -Compress)
    $policy
}
