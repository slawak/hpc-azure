# Run 09 only. CL01 is a consumer of public DER and signed CRLs, never an HPC node.
# Keep the issuer, CSR policy, CA ledger and Windows verifier shared with run 07B.
function Sync-ClientTrust($Context) {
    $pki = $Context.Journal.pki
    $der = Sync-LabTrust $Context -PassThru
    if ($pki['clientProbeState'] -in 'revoking','complete' -and
        $pki.crlNumber -le $pki.clientBeforeRevocation) { throw 'Expected a newer CRL after client probe revocation.' }
    $fields = @{ca_der=$pki.root_der; crl_der=$der; crl_number=$pki.crlNumber}
    $result = Invoke-ClientCommand -Context $Context -Node CL01 -Action ClientRoot -Fields $fields
    if ($result.ready -isnot [bool] -or !$result.ready -or $result.thumbprint -cne $pki.pin -or
        ($result.crl_number -isnot [long] -and $result.crl_number -isnot [int]) -or
        $result.crl_number -ne $pki.crlNumber) { throw 'Client CA or CRL acknowledgement mismatch.' }
    Write-LabEvent $Context CL01 ClientRoot @{issuer=$pki.pin; crl_number=$pki.crlNumber}
}

function Confirm-ClientPublicLeaf {
    param($Context,[ValidateSet('clientprobe','v1','v2')]$Generation,[switch]$Revoked)
    $pki = $Context.Journal.pki
    $record = $pki.issued[$Generation]
    if ($record.revoked -isnot [bool] -or $record.revoked -ne $Revoked.IsPresent) {
        throw 'Unexpected client certificate state.'
    }
    $action = if ($Revoked) { 'ClientRevoked' } else { 'ClientProbe' }
    $expected = if ($Revoked) { 'Revoked' } else { 'Issued' }
    $fields = @{
        generation=$Generation; leaf_der=$record.der; leaf_thumbprint=$record.thumbprint
        crl_number=$pki.crlNumber
    }
    $result = Invoke-ClientCommand -Context $Context -Node CL01 -Action $action -Fields $fields
    if ($result.ready -isnot [bool] -or !$result.ready -or $result.thumbprint -cne $record.thumbprint -or
        ($result.crl_number -isnot [long] -and $result.crl_number -isnot [int]) -or
        $result.verdict -cne $expected -or $result.crl_number -ne $pki.crlNumber) {
        throw 'Unexpected client chain verdict or CRL number.'
    }
    Write-LabEvent $Context CL01 $action @{
        generation=$Generation; thumbprint=$record.thumbprint; verdict=$expected; crl_number=$pki.crlNumber
    }
}

function Assert-ClientProbeReceipt($Context) {
    $pki = $Context.Journal.pki
    $record = $pki.issued['clientprobe']
    if (!$record -or !$pki.requests['clientprobe'] -or $record.request_id -le 0 -or
        $record.thumbprint -in $Context.Journal.certs.Values) { throw 'Missing or unsafe client probe receipt.' }
    $leaf = ConvertFrom-LabPublicDer $record.der
    try {
        Assert-IssuedLabCertificate $leaf $Context.Issuer -LocalCrl
        if ($leaf.Thumbprint -cne $record.thumbprint) { throw 'Unexpected client probe pin.' }
        foreach ($other in $pki.issued.Keys) {
            if ($other -eq 'clientprobe') { continue }
            $prior = ConvertFrom-LabPublicDer $pki.issued[$other].der
            try {
                if ($prior.SerialNumber -eq $leaf.SerialNumber -or
                    $prior.GetPublicKeyString() -ceq $leaf.GetPublicKeyString() -or
                    $pki.issued[$other].request_id -eq $record.request_id) { throw 'Client probe must be independent.' }
            } finally { $prior.Dispose() }
        }
    } finally { $leaf.Dispose() }
}

function Invoke-ClientPki($Context) {
    $state = $Context.Journal
    $pki = $state['pki']
    $active = if ($state.phase -ceq 'v1') { 'v1' } else { 'v2' }
    if ($state.phase -cnotin 'v1','v2','done' -or $state.certificate_mode -cne 'Adcs' -or
        $Context['LocalCrl'] -isnot [bool] -or !$Context.LocalCrl -or !(Test-LabWorkgroupCa $Context.Lab) -or
        $Context.Lab.private_ips.CA01 -cne '10.77.0.5' -or $Context.Lab.private_ips.CL01 -cne '10.77.0.20' -or
        !$pki -or !$pki.pin -or !$pki.root_der -or $pki.probeState -cne 'complete' -or
        $pki.issued.probe.revoked -isnot [bool] -or !$pki.issued.probe.revoked -or
        !$state.certs[$active] -or $state.certs[$active] -cne $pki.issued[$active].thumbprint -or
        $pki.issued[$active].revoked -or ($active -eq 'v2' -and $pki['clientProbeState'] -cne 'complete')) {
        throw 'Client PKI requires run 09 with completed 07B revocation and an active HPC generation.'
    }
    Initialize-LabCertificateMode $Context ClientTest -PrepareOnly
    # Validate the journal on the controller before sending any bytes to CL01,
    # including when the issuer is already cached by the enclosing workflow.
    if ($pki.pin -cne $Context.Issuer.Thumbprint -or
        $pki.root_der -cne [Convert]::ToBase64String($Context.Issuer.RawData)) { throw 'Changed client CA binding.' }
    $current = ConvertFrom-LabPublicDer $pki.issued[$active].der
    try {
        Assert-IssuedLabCertificate $current $Context.Issuer -LocalCrl
        if ($current.Thumbprint -cne $state.certs[$active]) { throw 'Changed active certificate pin.' }
    } finally { $current.Dispose() }
    if (!$pki.Contains('clientProbeState')) {
        if ($pki.issued['clientprobe'] -or $pki.requests['clientprobe']) { throw 'Orphaned client probe.' }
        $pki.clientProbeState = 'started'
        Save-LabJournal $Context
    }
    if ($pki.clientProbeState -cnotin 'started','revoking','complete') { throw 'Unknown client probe state.' }
    if ($pki.clientProbeState -ceq 'started') {
        Sync-ClientTrust $Context
        $null = Get-AdcsLabGeneration $Context clientprobe -Create
        Assert-ClientProbeReceipt $Context
        Confirm-ClientPublicLeaf $Context clientprobe
        # Persist the positive check before revocation. A retry must not repeat it.
        $pki.clientBeforeRevocation = $pki.crlNumber
        $pki.clientProbeState = 'revoking'
        Save-LabJournal $Context
    } else {
        Assert-ClientProbeReceipt $Context
    }
    if ($pki.clientProbeState -ceq 'revoking') { Revoke-LabGeneration $Context clientprobe }
    Sync-ClientTrust $Context
    Confirm-ClientPublicLeaf $Context clientprobe -Revoked
    Confirm-ClientPublicLeaf $Context $active
    if ($pki.clientProbeState -ne 'complete') {
        $pki.clientProbeState = 'complete'
        Save-LabJournal $Context
    }
}
