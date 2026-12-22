# Shared route table. The controller builds the RunAs request from this list.
# The Windows guest checks the actual token independently before decryption.
function Get-ClientRoute([string]$Action) {
    $hostName = 'CL01'
    $account = 'SYSTEM'
    $modules = switch -CaseSensitive ($Action) {
        { $_ -cin 'ClientDirectory','ClientSeal','ClientDirectoryCheck','ClientGroups','ClientDisable' } {
            $hostName = 'DC01'; 'Forest'; 'Member'; 'ClientDomain'
        }
        { $_ -cin 'ClientJoin','ClientMember' } { 'Forest'; 'Member'; 'ClientDomain' }
        { $_ -cin 'ClientRole','ClientRemove','ClientAudit' } {
            $hostName = 'HN01'; $account = 'hpcsetup'; 'Cluster'; 'ClientJobs'
        }
        { $_ -cin 'ClientSetup','ClientCheck' } { 'Setup'; 'ClientSetup' }
        { $_ -cin 'ClientRoot','ClientProbe','ClientRevoked' } { 'RequestPolicy'; 'Trust'; 'ClientTrust' }
        { $_ -cin 'ClientCapture','ClientNetwork','ClientCaptureEnd' } { 'ClientNetwork' }
        { $_ -cin 'ClientTrustDenied','ClientTrustOk' } { $account = 'hpcsubmit09'; 'Setup'; 'ClientSetup' }
        { $_ -cin 'ClientSubmit','ClientRead','ClientReject' } {
            $account = if ($_ -ceq 'ClientReject') { 'hpcdeny09' } else { 'hpcsubmit09' }
            'Setup'; 'ClientSetup'; 'Cluster'; 'ClientJobs'
        }
        'ClientKey'     { $account = 'hpcsubmit09' }
        'ClientDenyKey' { $account = 'hpcdeny09' }
        default { throw 'Unsupported client request.' }
    }
    @{node=$hostName;account=$account;modules=@($modules)}
}

function Assert-ClientToken($Config,$Route) {
    $token = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $principal = [Security.Principal.WindowsPrincipal]::new($token)
        $admin = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        if ($Route.account -eq 'SYSTEM') {
            if (!$token.IsSystem) { throw 'Local SYSTEM required.' }
        } elseif ($token.Name -ne "HPCLAB\$($Route.account)") { throw 'Wrong RunAs account.' }
        elseif ($Route.account -eq 'hpcsetup') {
            if (!$admin) { throw 'Head administrator required.' }
        } else {
            $sid = if ($Route.account -eq 'hpcsubmit09') { $Config.submitSid } else { $Config.denySid }
            # Check deny-only administrator membership as well as an elevated token.
            if ($admin -or $token.IsSystem -or $token.User.Value -cne $sid -or
                $token.Groups.Value -contains 'S-1-5-32-544' -or
                $token.Groups.Value -match '-(512|518|519)$') { throw 'Expected an ordinary domain user.' }
        }
        $token.User.Value
    } finally { $token.Dispose() }
}

function Get-ClientRecipient($Config) {
    $subject = "CN=$($Config.action)-$($Config.lab_id)-CL01"
    $certs = @(Get-ChildItem Cert:\CurrentUser\My | Where-Object { $_.Subject -ceq $subject })
    if (!$certs.Count) {
        $certs = @(New-SelfSignedCertificate -Subject $subject -Type DocumentEncryptionCertLegacyCsp `
            -KeyUsage KeyEncipherment,DataEncipherment -KeyExportPolicy NonExportable -CertStoreLocation Cert:\CurrentUser\My -NotAfter (Get-Date).AddDays(2))
    }
    if ($certs.Count -ne 1 -or !$certs[0].HasPrivateKey) { throw 'Invalid user transport key.' }
    [pscustomobject]@{ready=$true;der=[Convert]::ToBase64String($certs[0].RawData)}
}

# A new RunAs process reads the origin even if ARM lost the submit response.
# Keep the marker in the submitting user's profile. It contains no credentials.
function Invoke-ClientUserJob($Config,$Secrets) {
    if ($Config.jobName -cnotmatch '\Arun09-v[12]-(Pin1|Pin2|Automatic|Multi|Sweep|Reject)-[0-9a-f]{32}\z') {
        throw 'Invalid client job name.'
    }
    $profile = [Environment]::GetFolderPath('LocalApplicationData')
    if (!$profile -or !(Test-Path -LiteralPath $profile -PathType Container)) { throw 'User profile required.' }
    $file = Join-Path $profile ($Config.jobName + '.json')
    if ($Config.action -ne 'ClientRead') {
        $stream = [IO.File]::Open($file,'CreateNew','Write','None')
        try {
            $start = [datetimeoffset]::UtcNow.ToUnixTimeSeconds()
            $result = Invoke-ClientJobs $Config $Secrets
            $origin = @{jobName=$Config.jobName;processId=$PID;startUnix=$start;endUnix=[datetimeoffset]::UtcNow.ToUnixTimeSeconds()}
            $bytes = [Text.Encoding]::UTF8.GetBytes(($origin | ConvertTo-Json -Compress))
            $stream.Write($bytes,0,$bytes.Length)
        } finally { $stream.Dispose() }
        return $result
    }
    $origin = [IO.File]::ReadAllText($file) | ConvertFrom-Json
    if ($origin.jobName -cne $Config.jobName) { throw 'Missing original submit process.' }
    $receipt = Invoke-ClientJobs $Config $Secrets
    [pscustomobject]@{ready=$true;receipt=$receipt;origin=$origin}
}

function Get-ClientErrorSummary($Action,$Failure) {
    # Emit only allowlisted diagnostics. Never forward exception text to ARM.
    $detail = '{0} line={1} type={2} hresult={3}' -f $Action,
        $Failure.InvocationInfo.ScriptLineNumber,$Failure.Exception.GetBaseException().GetType().Name,$Failure.Exception.GetBaseException().HResult
    if ($Action -ceq 'ClientCheck' -and $Failure.Exception.Message -cin
        'Secondary Logon readiness timeout.','Secondary Logon configuration invalid.') {
        $detail += ' readiness=seclogon'
    }
    if ($Action -ceq 'ClientSetup' -and $Failure.Exception.Message -cmatch '^HPC setup exit code (-?[0-9]{1,10})\z') {
        $detail += " setup=$($Matches[1])"
    }
    if ($Action -in 'ClientTrustDenied','ClientTrustOk','ClientReject') {
        $parts = foreach ($ex in $Failure.Exception) {
            for ($item=$ex; $null -ne $item; $item=$item.InnerException) {
                $item.GetType().Name
                foreach ($term in 'certificate','chain','root','trust','valid','authority','SSL','TLS','security','denied','permission','authentication','credential','refused','timeout','unreachable','endpoint','remote','Kerberos','NTLM','name','principal','SSPI','scheduler','connection','failed') {
                    if ($item.Message -match $term) { $term }
                }
            }
        }
        $summary = ($parts | Select-Object -Unique) -join '_'
        $detail = '{0} line={1} type={2} hresult={3}' -f $Action,$Failure.InvocationInfo.ScriptLineNumber,
            $summary.Substring(0,[Math]::Min(155,$summary.Length)),$Failure.Exception.GetBaseException().HResult
    }
    return $detail
}

function Start-ClientRequest($Config,[string]$Envelope) {
    try {
        $route = Get-ClientRoute $Config.action
        if ($PSVersionTable.PSEdition -ne 'Desktop' -or ![Environment]::Is64BitProcess -or
            $Config.node -cne $route.node -or $env:COMPUTERNAME -cne $route.node -or
            $Config.domain_fqdn -cne 'hpc.test' -or $Config.domain_netbios -cne 'HPCLAB' -or
            $Config.private_ips.CL01 -cne '10.77.0.20') { throw 'Wrong client target.' }
        $sid = Assert-ClientToken $Config $route
        $personal = $Config.action -cin 'ClientSubmit','ClientReject'
        $needsSecret = $personal -or $Config.action -cin 'ClientDirectory','ClientJoin'
        if ([bool]$Envelope -ne $needsSecret) { throw 'Unexpected credential transport.' }
        $secrets = Read-GuestEnvelope $Envelope $Config.recipient -CurrentUser:$personal
        try {
            if ($needsSecret -and $secrets.request -cne $Config.request) { throw 'Stale envelope.' }
            $data = switch ($Config.action) {
                { $_ -in 'ClientKey','ClientDenyKey' } { Get-ClientRecipient $Config }
                { $_ -in 'ClientSubmit','ClientRead','ClientReject' } { Invoke-ClientUserJob $Config $secrets }
                default {
                    switch ($route.modules[-1]) {
                        'ClientDomain'  { Invoke-ClientDirectory $Config $secrets }
                        'ClientSetup'   { Invoke-ClientSetup $Config }
                        'ClientNetwork' { Invoke-ClientNetwork $Config }
                        'ClientTrust'   { Invoke-ClientTrust $Config }
                        'ClientJobs'    { Invoke-ClientJobs $Config $secrets }
                        default { throw 'Invalid guest handler.' }
                    }
                }
            }
        } finally {
            foreach ($field in $secrets.PSObject.Properties) {
                if ($field.Value -is [securestring]) { $field.Value.Dispose() }
            }
        }
        if ($null -eq $data -or $data -is [array]) { throw 'Invalid client response.' }
        $response = @{node=$env:COMPUTERNAME;action=$Config.action;data=@{request=$Config.request;sid=$sid;result=$data}}
        $json = $response | ConvertTo-Json -Compress -Depth 8
        $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json))
        if ($encoded.Length -gt 3700) { throw 'Client response too long.' }
        Write-Output "LAB_RESULT:$encoded"
    } catch {
        Write-Output ('LAB_ERROR:' + (Get-ClientErrorSummary $Config.action $_))
        exit 1
    }
}
