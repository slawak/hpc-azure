# Windows PowerShell 5.1. Dot-source after the Run 07 guest functions and Sql.ps1.
# Only the MCM entry point supplies this configuration, never the Run Command controller.
# https://www.microsoft.com/en-us/download/details.aspx?id=108895

function Get-McmSetupMedia {
    param([Parameter(Mandatory)][string]$ZipPath)
    # Copy from the package to a new, private work directory. Keep the original ZIP
    # hash, executable hash and Microsoft signature checks from src/guest/Setup.ps1.
    # Never allow its fallback download, even if the staged copy disappears.
    function Invoke-WebRequest { throw 'Only the MCM distribution point may supply media.' }
    $source = Get-Item -LiteralPath $ZipPath -Force -ErrorAction Stop
    if ($source.PSIsContainer -or $source.Name -cne 'v8364.zip' -or
        ($source.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        $source.FullName.StartsWith('\\')) { throw 'Expected a local v8364.zip from MCM.' }
    $work = Get-GuestWorkPath
    $stage = Join-Path $work ([guid]::NewGuid().ToString('N'))
    $destination = Join-Path $work ([guid]::NewGuid().ToString('N'))
    $null = New-Item -Path $stage -ItemType Directory -ErrorAction Stop
    try {
        [IO.File]::Copy($source.FullName,(Join-Path $stage 'v8364.zip'))
        $setup = Get-HpcSetupMedia -Work $stage
        [IO.Directory]::Move((Split-Path -Parent $setup),$destination)
        return (Join-Path $destination 'setup.exe')
    } finally {
        Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction Stop
    }
}

# The Run 07 probe is pinned to the Azure SQL private endpoint. Supply this local
# equivalent only while calling Get-GuestHealth for the SQL01 variant.
function Test-McmSqlIsolation {
    param([string]$Address)
    if ($Address -ne '10.77.0.7' -or $env:COMPUTERNAME -notin 'CN01','CN02') {
        throw 'Only computes may test the dedicated SQL target.'
    }
    $client = [Net.Sockets.TcpClient]::new()
    try {
        $pending = $client.BeginConnect([Net.IPAddress]::Parse($Address),1433,$null,$null)
        if (!$pending.AsyncWaitHandle.WaitOne(5000)) { return 'timeout' }
        try { $client.EndConnect($pending) }
        catch [Net.Sockets.SocketException] {
            if ($_.Exception.SocketErrorCode -in 'ConnectionRefused','TimedOut') { return 'refused-or-timeout' }
            throw
        }
        throw 'Compute has TCP access to SQL01.'
    } finally { $client.Dispose() }
}

function Get-McmHpcHealth {
    param($Config)
    function Test-GuestSqlIsolation { param($Address) Test-McmSqlIsolation $Address }
    Get-GuestHealth -Config $Config
}

function Install-McmHpc {
    param($Config)
    # Validate the staged leaf, private key ACL, pinned root and chain before
    # allowing setup to use it. There are no PFX files in the MCM package.
    $issuer = $null
    try {
        if ($Config.ca_thumbprint) {
            $issuer = Get-Item -LiteralPath "Cert:\LocalMachine\Root\$($Config.ca_thumbprint)" -ErrorAction Stop
            if ($issuer.Thumbprint -ne $Config.ca_thumbprint -or $issuer.HasPrivateKey) {
                throw 'Expected public HPC CA.'
            }
        }
        Assert-LabStoredCertificate -Thumbprint $Config.thumbprint -Issuer $issuer -LocalCrl:$Config.local_crl
    } finally { if ($issuer) { $issuer.Dispose() } }

    $work = Get-GuestWorkPath
    $record = Join-Path $work 'installation.json'
    if (Test-Path -LiteralPath $record) {
        # The receipt is never sufficient to establish installation health.
        # An incomplete setup, role change or rotated binding must not launch setup again.
        $prior = Get-Content -Raw -LiteralPath $record | ConvertFrom-Json
        if ($prior.lab -ne $Config.lab_id -or $prior.thumbprint -ne $Config.thumbprint -or
            $prior.code -notin 0,3010) { throw 'Review the prior installation attempt.' }
        $null = Get-McmHpcHealth $Config
        $null = Invoke-LabCertificate -Action Check -Config $Config
        return [pscustomobject]@{code=0; reused=$true}
    }

    $localSetup = Get-McmSetupMedia -ZipPath (Join-Path $Config.packageRoot 'media\v8364.zip')
    try {
        # Local to this invocation. Install-GuestHpc still owns the partial-install
        # guard, DB preflight, seven setup flags, receipt and process exit checks.
        function Get-HpcSetupMedia { param([string]$Work) return $localSetup }
        $receipt = Install-GuestHpc -Config $Config
        if ($receipt.code -notin 0,3010) { throw 'Unexpected full setup return code.' }
        Confirm-GuestCertificateValidation -Initialize
        return [pscustomobject]@{code=[int]$receipt.code; reused=$false}
    } finally {
        Remove-Item -LiteralPath (Split-Path -Parent $localSetup) -Recurse -Force -ErrorAction Stop
    }
}

function Get-McmHpcBoot {
    (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().Ticks.ToString()
}

function New-McmHpcMarker {
    param([string]$Path,[string]$Content)
    # Exclusive initial create. A crashed step or repeated job ID cannot be replayed.
    try { $stream = [IO.File]::Open($Path,'CreateNew','Write','None') }
    catch [IO.IOException] { throw 'Duplicate or inaccessible local HPC marker.' }
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes($Content)
        $stream.Write($bytes,0,$bytes.Length)
    } finally { $stream.Dispose() }
}

# MCM owns all reboots. A new task sequence step verifies the SAME operation
# against an earlier boot. Do not retry a half-finished switch or setup silently.
function Invoke-McmHpcRestartStep {
    param($Config)
    $journal = Join-Path (Get-GuestWorkPath) "mcm-$($Config.runId)-$($Config.stepId).json"
    $boot = Get-McmHpcBoot
    if ($Config.phase -eq 'Verify') {
        $receipt = Get-Content -Raw -LiteralPath $journal -ErrorAction Stop | ConvertFrom-Json
        foreach ($name in 'runId','stepId','node','action','generation','thumbprint','lab_id') {
            if ($receipt.$name -cne $Config.$name) { throw 'Restart receipt does not match the step.' }
        }
        if ($receipt.code -notin 0,3010 -or $receipt.boot -notmatch '^[1-9][0-9]+$' -or
            [long]$boot -le [long]$receipt.boot) { throw 'Missing completed operation or restart.' }
        $health = Get-McmHpcHealth $Config
        if ($health.boot -ne $boot) { throw 'Boot changed during verification.' }
        $null = Invoke-LabCertificate -Action Check -Config $Config
        return [pscustomobject]@{action=$Config.action; code=$receipt.code; boot=$boot
            previousBoot=$receipt.boot; bootChanged=$true; health=$health; reused=$receipt.reused}
    }

    $record = [ordered]@{
        runId=$Config.runId; stepId=$Config.stepId; node=$Config.node; action=$Config.action
        generation=$Config.generation; thumbprint=$Config.thumbprint; lab_id=$Config.lab_id
        boot=$boot; code=-1; reused=$false
    }
    New-McmHpcMarker $journal ($record | ConvertTo-Json -Compress)
    if ($Config.action -eq 'Setup') {
        $result = Install-McmHpc $Config
        $record.code = $result.code
        $record.reused = $result.reused
    } else {
        $null = Invoke-LabCertificate -Action Switch -Config $Config
        $record.code = 0
    }
    $record | ConvertTo-Json -Compress | Set-Content -Encoding Ascii -LiteralPath $journal
    return [pscustomobject]$record
}

function Assert-McmJobEvidence {
    param($Config,$Result)
    if ($Config.action -eq 'Job') {
        if (@($Result.jobs).Count -ne 2) { throw 'Expected one job per compute.' }
        foreach ($name in 'CN01','CN02') {
            $match = @($Result.jobs | Where-Object { $_.target -eq $name })
            if ($match.Count -ne 1 -or $match[0].hostname -ne $name -or $match[0].allocated_nodes -ne $name -or
                $match[0].identity -ne 'HPCLAB\hpcjob' -or $match[0].state -ne 'Finished' -or
                $null -eq $match[0].exit_code -or $match[0].exit_code -ne 0) { throw 'Targeted job failed.' }
        }
        $ids = @($Result.jobs | ForEach-Object { [long]$_.job_id })
    } else {
        # Cluster.ps1 verifies task identity, allocation, unique inputs and squares.
        $count = @{Automatic=1; Multi=8; Sweep=32}[$Config.action]
        if (!$count -or $Result.mode -ne $Config.action -or $Result.scheduler -ne 'HN01' -or
            $Result.state -ne 'Finished' -or $Result.identity -ne 'HPCLAB\hpcjob' -or
            @($Result.results).Count -ne $count) { throw 'Invalid scheduled workload.' }
        $ids = @([long]$Result.job_id)
    }
    # Job IDs are unique across all checkpoints including v1, v2 and rollback.
    foreach ($jobId in $ids) {
        if ($jobId -le 0) { throw 'Missing job ID.' }
        $path = Join-Path (Get-GuestWorkPath) "mcm-$($Config.runId)-job-$jobId.txt"
        New-McmHpcMarker $path $Config.stepId
    }
}

function Invoke-McmHpc {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Config, $Payload)
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    $action = $Config.action
    $local = @('Setup','Switch','Health','Check','Retire')
    $head = @('Verify','Configure','Join','Job','Automatic','Multi','Sweep','Drain','Resume')
    if ($Config.node -notin 'HN01','CN01','CN02' -or $Config.node -ne $env:COMPUTERNAME -or
        $action -notin ($local + $head) -or ($action -in $head -and $Config.node -ne 'HN01') -or
        $Config.runId -cnotmatch '\A[a-f0-9]{32}\z' -or $Config.stepId -cnotmatch '\A[0-9]{2}-[a-z0-9-]{1,48}\z' -or
        $Config.generation -notin 'v1','v2' -or $Config.phase -notin 'Execute','Verify' -or
        ($Config.phase -eq 'Verify' -and $action -notin 'Setup','Switch') -or
        ($action -eq 'Setup' -and $Config.generation -ne 'v1') -or
        ($action -eq 'Retire' -and $Config.generation -ne 'v2') -or
        $Config.sql_private_ip -ne '10.77.0.7' -or $Config.sql_fqdn -ne 'SQL01.hpc.test') {
        throw 'Invalid MCM HPC role, phase, generation or SQL target.'
    }
    $null = Confirm-GuestDomain -Config $Config
    $binding = Get-McmCertificateConfig -Context $Config -Generation $Config.generation
    $selfSigned = $binding.selfSignedV1 -eq $true -and $Config.generation -eq 'v1'
    if ($binding.thumbprint -notmatch '\A[0-9a-f]{40}\z' -or
        (!$selfSigned -and ($binding.ca_thumbprint -notmatch '\A[0-9a-f]{40}\z' -or !$binding.local_crl)) -or
        ($selfSigned -and ($binding.ca_thumbprint -or $binding.local_crl)) -or
        ($action -in 'Switch','Retire' -and
            ($binding.previous -notmatch '\A[0-9a-f]{40}\z' -or $binding.previous -eq $binding.thumbprint))) {
        throw 'Unapproved HPC certificate configuration.'
    }
    # Avoid accidental workload injection and mutation of the caller's evidence context.
    $Config = $Config.PSObject.Copy()
    $Config.PSObject.Properties.Remove('workload')
    foreach ($field in 'thumbprint','previous','ca_thumbprint','local_crl') {
        $Config | Add-Member -NotePropertyName $field -NotePropertyValue $binding.$field -Force
    }

    switch ($action) {
        { $_ -in 'Setup','Switch' } { return Invoke-McmHpcRestartStep $Config }
        'Health' { return Get-McmHpcHealth $Config }
        'Check' { return Invoke-LabCertificate -Action Check -Config $Config }
        'Retire' {
            if ($binding.selfSignedV1) {
                # Migration uses different issuers. Check active CA v2, then remove
                # only the lab-generated v1 self-signed leaf and its local anchor.
                $null = Invoke-LabCertificate -Action Check -Config $Config
                Remove-LabPreviousCertificate -Previous $Config.previous
                return [pscustomobject]@{action='Retire'; thumbprint=$Config.thumbprint; computer=$Config.node}
            }
            return Invoke-LabCertificate -Action Retire -Config $Config
        }
        'Verify' { return Invoke-McmVerifySql -Config $Config }
        default {
            $null = Invoke-LabCertificate -Action Check -Config $Config
            if ($action -eq 'Configure' -and $Payload.admin_password -isnot [securestring]) {
                throw 'Missing protected installation credential.'
            }
            if ($action -in 'Job','Automatic','Multi','Sweep') {
                if ($Payload.job_password -isnot [securestring]) { throw 'Missing protected job credential.' }
                if ($action -ne 'Job') { $Config | Add-Member -NotePropertyName workload -NotePropertyValue $action }
                $result = Invoke-LabCluster -Action Job -Config $Config -Secrets $Payload
                Assert-McmJobEvidence $Config $result
                return $result
            }
            return Invoke-LabCluster -Action $action -Config $Config -Secrets $Payload
        }
    }
}
