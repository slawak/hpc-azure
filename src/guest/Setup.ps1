# Windows PowerShell 5.1. Full 6.3.8364 media, never the standalone update.
# https://www.microsoft.com/en-us/download/details.aspx?id=108895
# https://github.com/Azure/hpcpack-template/blob/dea762e0b8150a2fcf9788a8226a48e74f9cd366/SharedResources/Src/InstallPrimaryHeadNode/xHpcPack/DSCResources/MSFT_xHpcHeadNodeInstall/MSFT_xHpcHeadNodeInstall.psm1#L127
function Get-HpcSetupArguments {
    param($Config)
    if ($Config.thumbprint -notmatch '^[a-f0-9]{40}$') { throw 'Invalid HPC thumbprint.' }
    $arguments = @('-Unattend','-Quiet')
    if ($Config.node -eq 'HN01') {
        $db = @(Get-LabDbArguments $Config)
        $expected = @('Mgmt','Schd','Rpt','Diag','Mon','HAStorage','HAWitness')
        if ($db.Count -ne 7) { throw 'All seven remote databases are mandatory.' }
        foreach ($flag in $expected) {
            if (@($db | Where-Object { $_ -like "-$($flag)DbConStr:*" }).Count -ne 1) {
                throw "Missing or duplicate database flag $flag."
            }
        }
        # Build 8364's SdmL splits -hasql: on every colon. A tcp: prefix
        # truncates the HA server even after successful direct SQL probes.
        # See docs/experiment-logs/20261221-08/README.md (17:18 UTC).
        if ($db -match '^[^:]*:.*:') {
            throw 'Unexpected colon in an HPC setup connection. Use a host name without a protocol prefix.'
        }
        if (($db -join ' ') -match '(?i)(password|pwd)\s*=|trustservercertificate\s*=\s*true') {
            throw 'Unsafe SQL setup arguments.'
        }
        $arguments += '-HeadNode'
        $arguments += $db
    } elseif ($Config.node -in 'CN01','CN02') {
        $arguments += '-ComputeNode:"HN01"'
    } else { throw 'Unexpected node.' }
    $arguments += "-SSLThumbprint:$($Config.thumbprint)"
    return $arguments
}

function Get-HpcSetupMedia {
    param([string]$Work)
    $url = 'https://download.microsoft.com/download/382cfed8-60e9-49d3-b98f-56e7d7da7dca/HPCPack2019Update3-Full-v8364.zip'
    # Locally established digests, see research/medium.md. Also require Microsoft signatures.
    $digest = '30d5949c3994812d93aeff7dd518f5fb421e9baf1a375f0cdd901831b32fe04f'
    $zip = Join-Path $Work 'v8364.zip'
    if (!(Test-Path $zip)) {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $null = Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile "$zip.partial" -TimeoutSec 1200
        if ((Get-FileHash "$zip.partial" -Algorithm SHA256).Hash -ne $digest) { throw 'Media hash mismatch.' }
        Move-Item "$zip.partial" $zip
    }
    if ((Get-FileHash $zip -Algorithm SHA256).Hash -ne $digest) { throw 'Staged media hash mismatch.' }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $media = Join-Path $Work ([guid]::NewGuid().ToString('N'))
    [IO.Compression.ZipFile]::ExtractToDirectory($zip,$media)
    foreach ($relative in 'setup.exe','setup\HpcSetupChainer.exe','setup\HpcServer_x64.msi',
             'setup\HpcCompute_x64.msi','setup\HpcClient_x64.msi') {
        $file = Join-Path $media $relative
        $signature = Get-AuthenticodeSignature -FilePath $file
        if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(^|, )CN=Microsoft Corporation(,|$)') {
            throw "Authenticode failed for $relative"
        }
    }
    $exe = Join-Path $media 'setup.exe'
    if ((Get-FileHash $exe -Algorithm SHA256).Hash -ne '92b9fb2714f4ff914957e237178511c01fc7dbb93d4b864f7599efd7db9bcc98') {
        throw 'Unexpected setup.exe.'
    }
    return $exe
}

function Install-GuestHpc {
    param($Config)
    $work = Get-GuestWorkPath
    $receipt = Join-Path $work 'installation.json'
    if (Test-Path $receipt) {
        $prior = Get-Content -Raw $receipt | ConvertFrom-Json
        if ($prior -isnot [pscustomobject] -or $prior.lab -cne $Config.lab_id -or $prior.thumbprint -ne $Config.thumbprint -or
            $prior.boot -isnot [string] -or $prior.boot -cnotmatch '^\d{18}\z' -or
            ($prior.code -isnot [int] -and $prior.code -isnot [long]) -or $prior.code -notin 0,3010) {
            throw 'Inspect the existing receipt and setup logs. No automatic reinstallation.'
        }
        return $prior
    }
    # Setup against initialized HPC catalogs can destroy existing data. Stop on any partial run.
    $reg = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\HPC' -ErrorAction SilentlyContinue
    if (($reg -and $reg.PSObject.Properties['InstalledRole']) -or
        (Get-Service HpcScheduler,HpcNodeManager,'MSSQL$COMPUTECLUSTER' -ErrorAction SilentlyContinue)) {
        throw 'An existing installation requires operator review.'
    }
    $certificate = Get-Item "Cert:\LocalMachine\My\$($Config.thumbprint)"
    if (!$certificate.HasPrivateKey) { throw 'Missing HPC private key.' }
    $arguments = Get-HpcSetupArguments $Config
    $setup = Get-HpcSetupMedia $work
    $record = [ordered]@{
        code = -1; lab=$Config.lab_id; thumbprint=$Config.thumbprint
        boot=(Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().Ticks.ToString()
    }
    # Check after the potentially long media download and before recording a setup attempt.
    if ($Config.node -eq 'HN01' -and !(Test-LabEmptyDatabases -Config $Config)) {
        throw 'Final database preflight failed. Setup blocked.'
    }
    # Do not let a concurrent retry overwrite a completed or partial attempt.
    $stream = [IO.File]::Open($receipt,'CreateNew','Write','None')
    try {
        $bytes = [Text.Encoding]::ASCII.GetBytes(($record | ConvertTo-Json -Compress))
        $stream.Write($bytes,0,$bytes.Length)
    } finally { $stream.Dispose() }
    $process = Start-Process -FilePath $setup -WorkingDirectory (Split-Path $setup) `
        -ArgumentList ($arguments -join ' ') -PassThru -Wait
    # Converting a missing ExitCode to [int] would incorrectly record success.
    if ($process.ExitCode -isnot [int]) { throw 'Missing HPC setup exit code.' }
    $record.code = $process.ExitCode
    $record | ConvertTo-Json | Set-Content -Encoding Ascii $receipt
    if ($record.code -notin 0,3010) { throw "HPC setup exit code $($record.code)" }
    return [pscustomobject]$record
}
