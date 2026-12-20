# Operator-only bridge to Run 07. No Arm guest operation runs on an HPC member.
function Get-McmTransportPins($Recipients,$LabId,$Expected) {
    if ($Recipients.Count -ne 3) { throw 'Expected three transport certificates.' }
    $pins = foreach ($node in 'HN01','CN01','CN02') {
        $cert = ConvertFrom-LabPublicDer $Recipients[$node]
        try {
            if ($cert.Thumbprint -cne $Expected["$node/Transport"] -or
                $cert.Subject -cne "CN=Transport-$LabId-$node" -or $cert.NotAfter -le (Get-Date) -or
                $cert.NotBefore -gt (Get-Date)) { throw "Wrong transport certificate for $node." }
            "$node=$($cert.GetCertHashString('SHA256'))"
        } finally { $cert.Dispose() }
    }
    $pins -join ','
}

function Invoke-McmAuthority($Context,$Phase,[switch]$SelfSignedV1) {
    # -PrepareOnly keeps trust distribution and all leaf checks in MCM.
    Initialize-LabCertificateMode $Context CaTest -PrepareOnly
    $pki = $Context.Journal.pki
    if ($Phase -eq 'Probe') {
        if ($pki.probeState -ne 'started') { throw 'Cannot reset a revocation.' }
        $null = Get-AdcsLabGeneration $Context probe -Create
    } else {
        if (!$pki.issued['probe'] -or !$pki['initialCrl']) { throw 'Missing probe.' }
        if ($pki.Contains('selfSignedV1') -and $pki.selfSignedV1 -ne [bool]$SelfSignedV1) {
            throw 'Cannot change v1 mode for this run.'
        }
        $pki.selfSignedV1 = [bool]$SelfSignedV1
        # The Run 07 Revoke-LabGeneration helper also installs trust by Run Command.
        # Only the approval and public CRL readback belong on the operator here.
        $probe = $pki.issued.probe
        if (!$probe.revoked) {
            $pki.probeState = 'revoking'
            Save-LabJournal $Context
            $config = Get-PhaseConfig $Context CA01 CaRevoke probe
            $config.generation = 'probe'
            $config.revoke_thumbprint = $probe.thumbprint
            $reply = Invoke-GuestCommand $Context CA01 $config
            if ($reply.revoked -isnot [bool] -or !$reply.revoked -or $reply.thumbprint -cne $probe.thumbprint -or
                $reply.request_id -ne $probe.request_id) { throw 'Probe revocation mismatch.' }
            $probe.revoked = $true
            $pki.probeState = 'revoked'
            Save-LabJournal $Context
        }
        if ($SelfSignedV1) {
            # Preserve the ordinary certificate journal and avoid adopting any stray PFX.
            $path = Join-Path $Context.Directory 'v1.pfx'
            if (!$Context.Journal.certs['v1']) {
                $Context.Journal.certs.v1 = New-LabCertificate -Path $path -Password $Context.Credentials.pfx_password
                Save-LabJournal $Context
            }
            $thumb = Get-LabCertificateThumbprint -Path $path -Password $Context.Credentials.pfx_password
            if ($thumb -ne $Context.Journal.certs.v1) { throw 'Wrong self-signed v1 key.' }
        } else { $null = Get-AdcsLabGeneration $Context v1 -Create }
        $null = Get-AdcsLabGeneration $Context v2 -Create
        if ($Context.Journal.certs.v1 -eq $Context.Journal.certs.v2) { throw 'Duplicate leaf.' }
    }
    $crl = Invoke-GuestCommand $Context CA01 (Get-PhaseConfig $Context CA01 CaCrl ad)
    Confirm-LabPkiDirectory $Context
    if (!$crl.der -or $crl.thumbprint -cne $pki.pin) { throw 'Wrong CRL issuer.' }
    if ($Phase -eq 'Probe') { $pki.initialCrl = $crl.der }
    elseif ($pki.initialCrl -ceq $crl.der) { throw 'No new CRL after revocation.' }
    $pki.deliveryCrl = $crl.der
    Save-LabJournal $Context
}

function Export-McmEnvelopes($Context,$Phase,$Recipients) {
    $state = $Context.Journal
    $pki = $state.pki
    $files = if ($Phase -eq 'Probe') { 'probe' } else { 'revoked','stage-v1','stage-v2' }
    foreach ($node in 'HN01','CN01','CN02') {
        $dir = [IO.Directory]::CreateDirectory((Join-Path $Context.Directory "out/$node")).FullName
        $cert = ConvertFrom-LabPublicDer $Recipients[$node]
        try { $recipient = $cert.Thumbprint } finally { $cert.Dispose() }
        foreach ($file in $files) {
            $message = @{
                run=$state.run; lab=$state.lab; node=$node; purpose=$file; recipient=$recipient
                issued=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
                ca=$pki.pin; caDer=$pki.root_der; crl=$pki.deliveryCrl
                probe=$pki.issued.probe.thumbprint; probeDer=$pki.issued.probe.der
            }
            if ($Phase -eq 'Issue') {
                $message.v1 = $state.certs.v1
                $message.v2 = $state.certs.v2
                $message.selfSignedV1 = $pki.selfSignedV1
            }
            if ($file -in 'stage-v1','stage-v2') {
                $generation = $file.Substring(6)
                $path = Join-Path $Context.Directory "$generation.pfx"
                $message.pfx = [Convert]::ToBase64String([IO.File]::ReadAllBytes($path))
                $message.pfx_password = $Context.Credentials.pfx_password
            }
            # CMS only protects confidentiality. The operator-only writer ACL and
            # authenticated SMB channel are mandatory for origin and integrity.
            $envelope = Protect-LabPayload $Recipients[$node] $message
            $message.Clear()
            $json = @{recipient=$recipient; envelope=$envelope} | ConvertTo-Json -Compress
            $path = Join-Path $dir "$file.cms.json"
            [IO.File]::WriteAllText("$path.tmp",$json)
            [IO.File]::Move("$path.tmp",$path,$true)
        }
    }
}
