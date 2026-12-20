# Windows PowerShell 5.1. SYSTEM reads the per-machine CMS on CM01.
# The shared Run 07 trust and key routines run locally inside the task sequence.
function Assert-McmCertScope($Config) {
    if ($Config.node -cnotin 'HN01','CN01','CN02' -or $Config.node -ine $env:COMPUTERNAME -or
        $Config.runId -cnotmatch '\A[a-f0-9]{32}\z' -or $Config.lab_id -cnotmatch '\Ahpcmcm08-[a-f0-9]{8}\z') {
        throw 'Unexpected certificate target or run.'
    }
}

function Assert-McmCertMessage($Config,$Message,$Purpose,$Recipient) {
    $age = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [long]$Message.issued
    if ($Message.run -cne $Config.runId -or $Message.lab -cne $Config.lab_id -or
        $Message.node -cne $Config.node -or $Message.purpose -cne $Purpose -or
        $Message.recipient -cne $Recipient -or $age -lt -60 -or $age -gt 28800) {
        throw 'Expired or mismatched certificate handoff.'
    }
    $pins = @($Message.ca,$Message.probe)
    if ($Purpose -ne 'probe') {
        if ($Message.selfSignedV1 -isnot [bool]) { throw 'No explicit v1 profile.' }
        $pins += @($Message.v1,$Message.v2)
    }
    if ($pins.Count -ne @($pins | Sort-Object -Unique).Count -or
        @($pins | Where-Object { $_ -isnot [string] -or $_ -cnotmatch '\A[0-9A-F]{40}\z' }).Count) {
        throw 'Missing, duplicate or invalid certificate pins.'
    }
}

function Read-McmCertEnvelope($Config,$Purpose) {
    $path = '\\CM01.hpc.test\Hpc08$\private\{0}\{1}.cms.json' -f $Config.node,$Purpose
    $file = Get-Item -LiteralPath $path -Force
    if ($file.PSIsContainer -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        $file.Length -gt 65536) { throw 'Unexpected certificate handoff file.' }
    $item = Get-Content -Raw -LiteralPath $path | ConvertFrom-Json
    if ($item.recipient -cnotmatch '\A[0-9A-F]{40}\z') { throw 'Unexpected CMS recipient.' }
    $cert = Get-Item -LiteralPath "Cert:\LocalMachine\My\$($item.recipient)"
    try {
        if (!$cert.HasPrivateKey -or $cert.Thumbprint -cne $item.recipient -or
            $cert.Subject -cne "CN=Transport-$($Config.lab_id)-$($Config.node)") {
            throw 'Unexpected transport certificate.'
        }
    } finally { $cert.Dispose() }
    $message = Read-GuestEnvelope $item.envelope $item.recipient
    Assert-McmCertMessage $Config $message $Purpose $item.recipient
    return $message
}

# These local records contain public pins only. Their parent has the same
# SYSTEM + local Administrators ACL as the host's CRL and setup state.
function Get-McmCertRecordPath($Config,$Label) {
    Join-Path (Get-GuestWorkPath) "mcm-$($Config.runId)-$Label.json"
}

function Read-McmCertRecord($Config,$Label) {
    $path = Get-McmCertRecordPath $Config $Label
    $file = Get-Item -LiteralPath $path -Force -ErrorAction Stop
    if ($file.PSIsContainer -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        $file.Length -gt 4096) { throw 'Invalid certificate record.' }
    $record = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    if ($record.node -cne $Config.node -or $record.lab -cne $Config.lab_id -or
        $record.run -cne $Config.runId -or $record.label -cne $Label) { throw 'Foreign certificate record.' }
    return $record
}

function Save-McmCertRecord($Config,$Record) {
    $path = Get-McmCertRecordPath $Config $Record.label
    if (Test-Path -LiteralPath $path) {
        $old = Read-McmCertRecord $Config $Record.label
        foreach ($key in $Record.Keys) {
            if ($old.$key -cne $Record[$key]) { throw 'Certificate receipt drift.' }
        }
        return
    }
    $bytes = [Text.Encoding]::UTF8.GetBytes(($Record | ConvertTo-Json -Compress))
    $stream = [IO.File]::Open($path,'CreateNew','Write','None')
    try { $stream.Write($bytes,0,$bytes.Length) } finally { $stream.Dispose() }
}

# Shared with Setup, Switch and Check. A local file never replaces validation
# of the live key ACL, chain, registry, cluster property or SQL state.
function Get-McmCertificateConfig {
    param($Context,[ValidateSet('v1','v2')][string]$Generation)
    Assert-McmCertScope $Context
    $record = Read-McmCertRecord $Context 'revoked'
    $previous = if ($Generation -eq 'v1') { 'v2' } else { 'v1' }
    $issued = $Generation -eq 'v2' -or !$record.selfSignedV1
    $pin = if ($issued) { $record.ca } else { '' }
    [pscustomobject]@{
        thumbprint=$record.$Generation; previous=$record.$previous; ca_thumbprint=$pin
        local_crl=$issued; selfSignedV1=$record.selfSignedV1
    }
}

function Get-McmThumbprint($Config) {
    (Get-McmCertificateConfig $Config $Config.generation).thumbprint
}

function Invoke-McmCert($Config,$Payload) {
    Assert-McmCertScope $Config
    if (![Security.Principal.WindowsIdentity]::GetCurrent().IsSystem -or $Config.phase -ne 'Execute') {
        throw 'Certificate distribution requires a SYSTEM task sequence.'
    }
    $purpose = switch ($Config.action) {
        'Probe'   { 'probe' }
        'Revoked' { 'revoked' }
        'Stage'   {
            if ($Config.generation -cnotin 'v1','v2') { throw 'Unknown generation.' }
            "stage-$($Config.generation)"
        }
        default { throw 'Unsupported certificate operation.' }
    }
    $message = Read-McmCertEnvelope $Config $purpose
    try { Invoke-McmCertOperation $Config $message $purpose }
    finally { $message = $null }
}

function Invoke-McmCertOperation($Config,$Message,$Purpose) {
    $trust = [pscustomobject]@{
        node=$Config.node; domain_fqdn='hpc.test'; lab_id=$Config.lab_id; local_crl=$true
        ca_thumbprint=$Message.ca; ca_der=$Message.caDer; crl_der=$Message.crl
        issued_der=$Message.probeDer; issued_thumbprint=$Message.probe
        revoked_der=$Message.probeDer; revoke_thumbprint=$Message.probe
    }
    $record = @{
        lab=$Config.lab_id; node=$Config.node; run=$Config.runId; label=$Purpose
        ca=$Message.ca; probe=$Message.probe; selfSignedV1=$false
    }
    $thumb = $Message.probe
    $prior = $null
    if ($Purpose -ne 'probe') {
        $prior = Read-McmCertRecord $Config 'probe'
        if ($prior.ca -cne $Message.ca -or $prior.probe -cne $Message.probe) { throw 'Probe or root changed.' }
        $record.v1 = $Message.v1
        $record.v2 = $Message.v2
        $record.selfSignedV1 = $Message.selfSignedV1
    }
    if ($Purpose -in 'probe','revoked') {
        $installed = Invoke-LabTrust TrustCa $trust
        if (!$installed.ready -or $installed.thumbprint -cne $Message.ca -or $null -eq $installed.crl_number -or
            ($prior -and [long]$installed.crl_number -le [long]$prior.crl)) { throw 'CRL did not advance.' }
        $record.crl = $installed.crl_number
        $verdict = if ($prior) { 'CheckRevoked' } else { 'CheckIssued' }
        $check = Invoke-LabTrust $verdict $trust
        if (!$check.ready -or $check.thumbprint -cne $thumb) { throw 'Unexpected probe verdict.' }
        Save-McmCertRecord $Config $record
    } else {
        $accepted = Read-McmCertRecord $Config 'revoked'
        foreach ($field in 'ca','probe','v1','v2','selfSignedV1') {
            if ($accepted.$field -cne $record[$field]) { throw 'Certificate changed after revocation check.' }
        }
        $record.crl = $accepted.crl
        $binding = Get-McmCertificateConfig $Config $Config.generation
        $result = Invoke-LabCertificate Stage $binding $Message
        if ($result.thumbprint -cne $binding.thumbprint -or $result.computer -ine $Config.node) {
            throw 'Unexpected key import receipt.'
        }
        $thumb = $binding.thumbprint
        $verdict = 'Stage'
    }
    [pscustomobject]@{
        thumbprint=$thumb; ca_thumbprint=$record.ca; crl_number=$record.crl
        verdict=$verdict; selfSignedV1=$record.selfSignedV1
    }
}
