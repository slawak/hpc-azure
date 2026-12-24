. "$PSScriptRoot/guest/ClientRuntime.ps1"

function Connect-ClientUser($Context,$Config,[ValidateSet('ClientKey','ClientDenyKey')]$KeyAction) {
    $slot = "CL01/$KeyAction"
    $der = $Context.Transport[$slot]
    $pinned = $Context.Journal.recipients[$slot]
    if ($der -and !$pinned) { throw 'Missing client user transport identity.' }
    if (!$der) { $der = (Invoke-ClientCommand $Context CL01 $KeyAction).der }
    # Check the public DER and document encryption profile before first pinning
    # and on reuse. A failed or expired key must not poison the journal.
    $cert = ConvertFrom-LabPublicDer $der
    try {
        $eku = $cert.Extensions['2.5.29.37']
        $usage = $cert.Extensions['2.5.29.15']
        $now = Get-Date
        if ($cert.Subject -cne "CN=$KeyAction-$($Context.Lab.lab_id)-CL01" -or
            $cert.Issuer -cne $cert.Subject -or $cert.NotBefore -gt $now -or $cert.NotAfter -le $now -or
            $cert.PublicKey.Oid.Value -ne '1.2.840.113549.1.1.1' -or
            !$eku -or $eku.EnhancedKeyUsages.Value -notcontains '1.3.6.1.4.1.311.80.1' -or
            !$usage -or !([int]$usage.KeyUsages -band 0x20) -or
            ($pinned -and $pinned -cne $cert.Thumbprint) -or
            (!$pinned -and $cert.Thumbprint -in $Context.Journal.recipients.Values)) {
            throw 'Unexpected client user transport identity.'
        }
        $rsa = [Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPublicKey($cert)
        try { if ($rsa.ExportParameters($false).Modulus.Length -lt 256) { throw 'Undersized client transport key.' } }
        finally { $rsa.Dispose() }
        if (!$pinned) {
            $Context.Journal.recipients[$slot] = $cert.Thumbprint
            Save-LabJournal $Context
        }
        $Context.Transport[$slot] = $der
    } finally { $cert.Dispose() }
    $Config.recipient = $Context.Journal.recipients[$slot]
    $Config.transportSlot = $slot
}

# Public arguments are action-specific. No arbitrary RunAs, script or PFX.
function Invoke-ClientCommand($Context,[string]$Node,[string]$Action,[hashtable]$Fields=@{}) {
    $route = Get-ClientRoute $Action
    if ($Node -cne $route.node -or $Context.Lab.private_ips.CL01 -cne '10.77.0.20' -or
        !$Context['LocalCrl'] -or $Context['PreparingCa']) { throw 'Wrong Run 09 target or profile.' }
    $allowed = @(switch ($Action) {
        'ClientRoot' { 'ca_der','crl_der','crl_number' }
        { $_ -in 'ClientProbe','ClientRevoked' } { 'generation','leaf_der','leaf_thumbprint','crl_number' }
        'ClientNetwork' { 'processId','startUnix','endUnix' }
        'ClientReject' { 'jobName' }
        { $_ -in 'ClientSubmit','ClientRead','ClientAudit' } { 'jobName','mode','jobId' }
    })
    if ($Fields.Count -ne $allowed.Count -or @($Fields.Keys | Where-Object { $_ -cnotin $allowed }).Count) {
        throw 'Unexpected client arguments.'
    }
    $state = $Context.Journal
    if ($state.client['closing'] -and $Action -cnotin 'ClientDisable','ClientGroups','ClientRemove','ClientCaptureEnd') {
        throw 'Cleanup only.'
    }
    # Revalidate before preparing credentials, including each independent revocation.
    $reserve = if ($Action -in 'ClientCaptureEnd','ClientDisable','ClientGroups','ClientRemove','ClientSeal') { 0 } else { 180 }
    Assert-LabVmIdentity $Context.Lab $Node $Context['ClientExpiresUnix'] $reserve
    if ($Action -in 'ClientRole','ClientAudit','ClientRemove') {
        $groups = Invoke-ClientCommand $Context DC01 ClientGroups
        if (!$groups.groupSids) { throw 'Missing DC group evidence.' }
    }
    $config = Get-PhaseConfig $Context $Node $Action $state.phase
    if ($Action -eq 'ClientTrustDenied') { $config.ca_der = $state.pki.root_der }
    foreach ($name in 'sql_admin','sql_fqdn','head_principal_id','head_client_id','admin_user') { $config.Remove($name) }
    if ($Node -eq 'HN01') { $config.groupSids = @($groups.groupSids) }
    $config.request = [guid]::NewGuid().ToString('N')
    $config.submitSid = $state.client['submitSid']
    $config.denySid = $state.client['denySid']
    foreach ($key in $Fields.Keys) { $config[$key] = $Fields[$key] }
    $properties = @{asyncExecution=$true;timeoutInSeconds=3900}
    $expectedSid = switch ($route.account) {
        'SYSTEM'      { 'S-1-5-18' }
        'hpcsetup'    { '' }
        'hpcsubmit09' { $config.submitSid }
        'hpcdeny09'   { $config.denySid }
    }
    if ($route.account -ne 'SYSTEM') {
        if ($route.account -ne 'hpcsetup' -and $expectedSid -cnotmatch '^S-1-5-21-(\d+-){3}\d+\z') {
            throw 'Client AD identity missing.'
        }
        $credential = @{hpcsetup='setup_password';hpcsubmit09='submit_password';hpcdeny09='deny_password'}[$route.account]
        $properties.runAsUser = "HPCLAB\$($route.account)"
        $properties.runAsPassword = $Context.Credentials.$credential
    }
    $values = @{}
    switch ($Action) {
        { $_ -in 'ClientDirectory','ClientJoin' } {
            Connect-LabGuest $Context $Node $config
            $values.client_join_password = $Context.Credentials.client_join_password
            if ($Action -eq 'ClientDirectory') {
                $values.submit_password = $Context.Credentials.submit_password
                $values.deny_password = $Context.Credentials.deny_password
            }
        }
        { $_ -in 'ClientSubmit','ClientReject' } {
            $keyAction = if ($Action -eq 'ClientReject') { 'ClientDenyKey' } else { 'ClientKey' }
            Connect-ClientUser $Context $config $keyAction
            $values.job_password = $properties.runAsPassword
        }
    }
    if ($values.Count) {
        $values.request = $config.request
        $cipher = Protect-LabPayload $Context.Transport[$config.transportSlot] $values
        $properties.protectedParameters = @(@{name='Envelope';value=$cipher})
    }
    $properties.source = @{script=New-GuestSource $config -HasEnvelope:($values.Count -gt 0)}
    Write-Host "[$($state.phase)] $Node/$Action"
    $reply = Invoke-LabRunCommand $Context $Node $config $properties
    if ($reply.request -cne $config.request -or ($expectedSid -and $reply.sid -cne $expectedSid) -or
        $reply.result.ready -isnot [bool] -or (!$reply.result.ready -and $Action -ne 'ClientSetup')) {
        throw "Unexpected client result for $Action."
    }
    return $reply.result
}
