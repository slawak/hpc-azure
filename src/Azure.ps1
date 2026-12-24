# Operator only: PowerShell 7.4+, Azure CLI (public Azure), Terraform.
# https://learn.microsoft.com/azure/virtual-machines/windows/run-command-managed
# https://learn.microsoft.com/en-us/rest/api/compute/virtual-machine-run-commands/create-or-update?view=rest-compute-2025-04-01
# Never send clear-text secrets in script arguments, even in protectedParameters.
function Get-OperatorToken {
    param([string]$Subscription, [string]$Audience = 'https://management.azure.com/')
    $token = az account get-access-token --subscription $Subscription --resource $Audience --query accessToken -o tsv --only-show-errors
    if ($LASTEXITCODE -ne 0 -or !$token) { throw "Cannot obtain $Audience token. Check az login and the subscription." }
    return $token.Trim()
}

function Invoke-LabArm {
    param([string]$Method, [string]$Uri, [string]$Subscription, [object]$Body, [switch]$AllowMissing, [long]$DeadlineUtc=0)
    $target = [uri]$Uri
    if ($target.Scheme -ne 'https' -or $target.Authority -ne 'management.azure.com' -or
        !$target.AbsolutePath.StartsWith("/subscriptions/$Subscription/", [StringComparison]::OrdinalIgnoreCase)) {
        throw 'Unexpected ARM target.'
    }
    if ($DeadlineUtc -and $DeadlineUtc -le [datetimeoffset]::UtcNow.ToUnixTimeSeconds()+1) {
        throw 'ARM request deadline reached.'
    }
    $request = @{
        Method = $Method; Uri = $Uri; MaximumRedirection = 0; TimeoutSec = 120
        ErrorAction = 'Stop'; SkipHttpErrorCheck = $true; Verbose = $false; Debug = $false
        Headers = @{Authorization = 'Bearer ' + (Get-OperatorToken $Subscription)}
    }
    if ($null -ne $Body) {
        $request.ContentType = 'application/json; charset=utf-8'
        $request.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Compress -Depth 12))
    }
    # Repeating updates or a restart without knowing their state is unsafe.
    for ($i = 0; $i -lt 5; $i++) {
        if ($DeadlineUtc) {
            $remaining=$DeadlineUtc-[datetimeoffset]::UtcNow.ToUnixTimeSeconds()
            if ($remaining -le 1) { throw 'ARM request deadline reached.' }
            $request.TimeoutSec=[math]::Min([long]120,($remaining-1))
        }
        try { $response = Invoke-WebRequest @request }
        catch { throw "ARM $Method transport failure. Inspect resource state before resuming." }
        $status = [int]$response.StatusCode
        if ($status -eq 404 -and $AllowMissing) { return $null }
        if ($status -eq 429 -or ($Method -eq 'GET' -and $status -in 500,502,503,504)) {
            $delay=[math]::Pow(2,$i+1)
            if ($DeadlineUtc -and $DeadlineUtc -le [datetimeoffset]::UtcNow.AddSeconds($delay+1).ToUnixTimeSeconds()) {
                throw 'No time for another ARM request.'
            }
            Start-Sleep -Seconds $delay
            continue
        }
        if ($status -lt 200 -or $status -ge 300) {
            $correlation = $response.Headers['x-ms-correlation-request-id']
            throw "ARM $Method returned HTTP $status. Correlation $correlation. Response body suppressed."
        }
        if ($response.Content) {
            $content = $response.Content
            if ($content -is [byte[]]) { $content = [Text.Encoding]::UTF8.GetString($content) }
            try { return $content | ConvertFrom-Json -Depth 50 -ErrorAction Stop }
            catch { throw 'Malformed ARM response. Body suppressed.' }
        }
        return $null
    }
    throw "ARM retry limit reached ($Method)."
}

function Get-LabVmUri {
    param($Lab, [ValidateSet('HN01','CN01','CN02','DC01','CA01','CL01')][string]$Node)
    $vm = $Lab.vm_names.$Node
    if ($vm -notmatch '^[a-zA-Z0-9-]{1,64}$' -or $Lab.resource_group -notmatch '^[a-zA-Z0-9._-]{1,90}$') {
        throw 'Unexpected VM or resource group name.'
    }
    "https://management.azure.com/subscriptions/$($Lab.subscription_id)/resourceGroups/$($Lab.resource_group)/providers/Microsoft.Compute/virtualMachines/$vm"
}

# https://learn.microsoft.com/en-us/rest/api/compute/virtual-machines/get?view=rest-compute-2025-04-01
# A name may refer to a replacement VM after a portal operation. Compare platform IDs.
function Assert-LabAzureInventory {
    param($Lab,[long]$ExpiresUnix=0)
    $nodes = @('DC01','HN01','CN01','CN02')
    foreach ($optional in 'CA01','CL01') {
        if ($Lab.vm_names.PSObject.Properties[$optional] -or
            ($Lab.vm_names -is [Collections.IDictionary] -and $Lab.vm_names.Contains($optional))) {
            $nodes += $optional
        }
    }
    foreach ($node in $nodes) { Assert-LabVmIdentity $Lab $node $ExpiresUnix }
}

# The local controller gets the original absolute expiry, never a new duration.
# Keep collecting results of pending commands. Reserve the last minutes for
# revocation rather than starting an operation whose outcome could be lost.
function Assert-LabAccessTime([long]$ExpiresUnix,[int]$ReserveSeconds=180) {
    if ($ExpiresUnix -and $ExpiresUnix -le [datetimeoffset]::UtcNow.ToUnixTimeSeconds()+$ReserveSeconds) {
        throw 'Insufficient Run 09 access time. Stop new work and verify cleanup.'
    }
}

function Assert-LabVmIdentity($Lab,[string]$Node,[long]$ExpiresUnix=0,[int]$ReserveSeconds=180) {
    $endpoint = (Get-LabVmUri -Lab $Lab -Node $node) + '?api-version=2025-04-01'
    # Run 08, 11:23 UTC. Removing a completed Run Command can briefly leave
    # its VM Updating. Only repeat this GET. A changed identity always fails.
    $deadline = [datetimeoffset]::UtcNow.AddMinutes(4)
    for ($attempt=0; ; $attempt++) {
        Assert-LabAccessTime $ExpiresUnix $ReserveSeconds
        $resource = Invoke-LabArm -Method GET -Uri $endpoint -Subscription $Lab.subscription_id
        if (!$Lab.vm_ids.$Node -or $resource.properties.vmId -ne $Lab.vm_ids.$Node -or
            $resource.properties.osProfile.computerName -ne $Node) {
            throw "VM $Node is not the expected Terraform machine. Reconcile inventory."
        }
        Assert-LabAccessTime $ExpiresUnix $ReserveSeconds
        if ($resource.properties.provisioningState -eq 'Succeeded') { return }
        if ($resource.properties.provisioningState -ne 'Updating' -or
            $attempt -ge 30 -or [datetimeoffset]::UtcNow -ge $deadline) {
            throw "VM $Node is not the ready Terraform machine. Reconcile inventory."
        }
        Assert-LabAccessTime $ExpiresUnix ($ReserveSeconds+8)
        Start-Sleep -Seconds 8
    }
}

function Protect-LabPayload {
    param([string]$PublicDer,[hashtable]$Values)
    $cert = [Security.Cryptography.X509Certificates.X509Certificate2]::new([Convert]::FromBase64String($PublicDer))
    try {
        if ($cert.HasPrivateKey -or $cert.NotAfter -lt (Get-Date) -or $cert.NotBefore -gt (Get-Date)) {
            throw 'Invalid transport certificate.'
        }
        $bytes = [Text.Encoding]::UTF8.GetBytes(($Values | ConvertTo-Json -Compress -Depth 5))
        $content = [Security.Cryptography.Pkcs.ContentInfo]::new($bytes)
        $aes = [Security.Cryptography.Oid]::new('2.16.840.1.101.3.4.1.42')
        $algorithm = [Security.Cryptography.Pkcs.AlgorithmIdentifier]::new($aes)
        $message = [Security.Cryptography.Pkcs.EnvelopedCms]::new($content,$algorithm)
        try {
            $message.Encrypt([Security.Cryptography.Pkcs.CmsRecipient]::new($cert))
            [Convert]::ToBase64String($message.Encode())
        } finally { [Array]::Clear($bytes,0,$bytes.Length) }
    } finally { $cert.Dispose() }
}

function New-GuestSource {
    param([hashtable]$Config,[switch]$HasEnvelope)
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($Config | ConvertTo-Json -Depth 6 -Compress)))
    $client = $Config.action -clike 'Client*'
    $modules = switch ($Config.action) {
        { $client } { 'ClientRuntime'; (Get-ClientRoute $Config.action).modules }
        { $_ -in 'Promote','Directory','Seal','DirectoryCheck' } { 'Forest' }
        { $_ -in 'DomainJoin','Member' } { 'Member' }
        { $_ -in 'SqlSessions','SqlProbe','Prepare','Verify','Setup' } { 'Database' }
        { $_ -in 'CaInstall','CaCheck','CaCrl','PkiAudit' } { 'Authority' }
        { $_ -in 'CaIssue','CaRevoke' } { 'Authority'; 'RequestPolicy'; 'Issuance' }
        { $_ -in 'TrustCa','CheckIssued','CheckRevoked' } { 'RequestPolicy'; 'Trust' }
        { $_ -in 'Stage','Check','Switch','Retire' } {
            if ($Config['ca_thumbprint']) { 'RequestPolicy'; 'Trust' }
            'Certificates'
        }
        { $_ -in 'Configure','Join','Job','Drain','Resume' } { 'Cluster' }
        'Setup' { 'Setup' }
    }
    $parts = @(
        # A RunAs invocation can supply a positional argument even when the
        # request has no parameters. Bind an envelope only when one was sent.
        if ($HasEnvelope) { 'param([string]$Envelope = "")' }
        'Set-StrictMode -Version Latest'
        '$ErrorActionPreference = "Stop"'
        '$ProgressPreference = "SilentlyContinue"'
        '$WarningPreference = "SilentlyContinue"'
        '$config = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String("' + $encoded + '")) | ConvertFrom-Json'
        foreach ($module in @($modules) + 'Main') {
            if ($module) { Get-Content -Raw -Encoding utf8 -LiteralPath "$PSScriptRoot/guest/$module.ps1" }
        }
        $entry = if ($client) { 'Start-ClientRequest' } else { 'Start-GuestRequest' }
        if ($HasEnvelope) { "$entry -Config " + '$config -Envelope $Envelope' }
        else { "$entry -Config " + '$config' }
    )
    $parts -join [Environment]::NewLine
}

function Invoke-GuestCommand {
    param($Context, [string]$Node, [hashtable]$Config, [hashtable]$Values = @{})
    if ($Config.action -like 'Client*' -or ($Node -eq 'CL01' -and $Config.action -notin 'Transport','Boot')) {
        throw 'Use the dedicated client dispatcher.'
    }
    if ($Context['PreparingCa'] -and !(($Node -eq 'DC01' -and $Config.action -eq 'PkiAudit') -or
        ($Node -eq 'CA01' -and $Config.action -in 'CaInstall','CaCheck','CaIssue'))) {
        throw 'Unexpected parallel CA preparation command.'
    }
    $lab = $Context.Lab
    if ($Context['Run09']) {
        $reserve = if ($Config.action -eq 'Seal') { 0 } else { 180 }
        Assert-LabVmIdentity $lab $Node $Context['ClientExpiresUnix'] $reserve
    }
    $properties = @{
        source = @{script = New-GuestSource $Config -HasEnvelope:($Values.Count -gt 0)}
        asyncExecution = $true
        timeoutInSeconds = 3900
    }
    # No DC administrator password leaves the Terraform state through this controller.
    # Forest, member provisioning, and transport identity run as the guest SYSTEM.
    $pkiActions = @('PkiAudit','CaInstall','CaCheck','CaCrl','CaIssue','CaRevoke','TrustCa','CheckIssued','CheckRevoked')
    $systemActions = @('Bootstrap','Transport','Boot','Promote','Directory','Seal','DirectoryCheck','DomainJoin','Member') + $pkiActions
    $dcActions = @('Promote','Directory','Seal','DirectoryCheck','PkiAudit')
    $issuer = if ($lab.vm_names.PSObject.Properties['CA01'] -or ($lab.vm_names -is [hashtable] -and $lab.vm_names['CA01'])) { 'CA01' } else { 'DC01' }
    if ($Config.action -in 'CaInstall','CaCheck','CaCrl','CaIssue','CaRevoke') {
        if ($Node -ne $issuer) { throw 'Wrong VM for this action.' }
    } elseif ($Node -eq 'CA01' -or ($Node -eq 'DC01' -and $Config.action -notin ($dcActions + 'Transport' + 'Boot')) -or
        ($Node -ne 'DC01' -and $Config.action -in $dcActions)) { throw 'Wrong VM for this action.' }
    if ($Values.Count -and $Config.action -in $pkiActions) {
        throw 'PKI actions only accept public data.'
    }
    if ($Config.action -notin $systemActions) {
        # https://learn.microsoft.com/en-us/powershell/high-performance-computing/step-1-prepare-for-your-deployment?view=hpc19-ps
        $properties.runAsUser = 'HPCLAB\hpcsetup'
        $properties.runAsPassword = $Context.Credentials.setup_password
    }
    if ($Values.Count) {
        $public = $Context.Transport[$Config.transportSlot]
        if (!$public) { throw "No transport certificate for $Node." }
        $properties.protectedParameters = @(@{name='Envelope'; value=(Protect-LabPayload $public $Values)})
    }
    Invoke-LabRunCommand $Context $Node $Config $properties
}

function Invoke-LabRunCommand($Context,$Node,$Config,$Properties) {
    $lab = $Context.Lab
    $vmUri = Get-LabVmUri $lab $Node
    $command = 'hpc-' + $Config.action.ToLowerInvariant() + '-' + [guid]::NewGuid().ToString('N').Substring(0,12)
    $endpoint = "$vmUri/runCommands/$command" + '?api-version=2025-04-01'
    $payload = @{location=$lab.location; properties=$properties}
    $arm = @{ Subscription=$lab.subscription_id }
    # A lost PUT response does not imply the VM stopped. Never start overlapping work.
    $pending = Join-Path $Context.Directory 'pending.json'
    # Allow only the specific DC seal while a member join is unresolved.
    # Preserve both ARM receipts and never overlap two commands on the DC.
    $seal = Join-Path $Context.Directory 'pending-seal.json'
    if (Test-Path -LiteralPath $seal) { throw 'Unresolved DC command. Reconcile pending-seal.json first.' }
    if ($Node -ceq 'DC01' -and $Config.action -ceq 'ClientSeal' -and (Test-Path -LiteralPath $pending)) {
        $other = Get-Content -Raw -LiteralPath $pending | ConvertFrom-Json
        if ($other.node -ceq 'CL01' -and $other.action -cin 'Transport','ClientJoin') { $pending = $seal }
    }
    if ($Node -ceq 'DC01' -and $Config.action -ceq 'Seal' -and $Context['Run10Deadline'] -and
        $Config['Emergency'] -and (Test-Path -LiteralPath $pending)) {
        $other=Get-Content -Raw -LiteralPath $pending | ConvertFrom-Json
        if ($other.node -cin 'CM01','SQL01','OPS01','CL01' -and
            $other.action -cin 'Transport','DomainJoin','Member','Boot') { $pending=$seal }
    }
    if (Test-Path -LiteralPath $pending) {
        throw 'Unresolved previous Run Command. Reconcile pending.json as described in README.md.'
    }
    if ($Context['ClientExpiresUnix']) {
        $closing = $Config.action -in 'ClientCaptureEnd','ClientDisable','ClientRemove','ClientSeal','Seal'
        $reserve = if ($closing) { 0 } else { 180 }
        Assert-LabAccessTime $Context.ClientExpiresUnix $reserve
    }
    $entry = @{ node=$Node; action=$Config.action; command=$command; endpoint=$endpoint }
    [IO.File]::WriteAllText($pending,($entry | ConvertTo-Json))
    $null = Invoke-LabArm @arm -Method PUT -Uri $endpoint -Body $payload
    $deadline = [DateTime]::UtcNow.AddMinutes(70)
    $terminal = $false
    try {
        do {
            Start-Sleep -Seconds 8
            $status = Invoke-LabArm @arm -Method GET -Uri ($endpoint + '&$expand=instanceView') -AllowMissing
            if (!$status) { continue }
            $props = $status.properties
            $instance = $props.PSObject.Properties['instanceView']
            if ($props.provisioningState -in 'Failed','Canceled') {
                # A provisioning failure alone cannot attest to the guest process state.
                throw "Run Command $command provisioning failed. Check VM agent, Secondary Logon and account."
            }
            if (!$instance -or !$instance.Value) { continue }
            $view = $instance.Value
            if ($view.executionState -in 'Unknown','Running','Pending','Creating') { continue }
            $terminal = $view.executionState -in 'Succeeded','Failed','Canceled','TimedOut'
            if (!$terminal) { throw "Unexpected execution state for $command." }
            $output = [string]$view.PSObject.Properties['output']?.Value
            if ($view.executionState -ne 'Succeeded' -or $view.exitCode -ne 0) {
                $reason = [regex]::Match($output,'(?m)^LAB_ERROR:[A-Za-z]+ line=\d+ type=\w+ hresult=-?\d+( setup=-?\d+| readiness=seclogon| leaf=(pin|issuer|subject|privatekey|missingBC|constraints|publickey|receipt|database)| publication=(baseline|feature|setup|policy|restart|crl|check)\.\d+| sql=HPC\w+\.\w+\.(-?\d+|no-result))?\s*$').Value
                throw "Run Command $command failed on $Node. $reason See protected guest logs."
            }
            # RunAs can insert a line break after column 256. Decode all
            # contiguous Base64 lines as one value and retain response binding.
            $match = [regex]::Match($output,'(?m)^LAB_RESULT:([A-Za-z0-9+/]+(?:\r?\n[A-Za-z0-9+/]+)*={0,2})\s*$')
            if (!$match.Success) { throw "Missing or truncated guest result for $command." }
            $result = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($match.Groups[1].Value)) | ConvertFrom-Json
            if ($result.node -ne $Node -or $result.action -ne $Config.action) { throw 'Guest response mismatch.' }
            return $result.data
        } while ([DateTime]::UtcNow -lt $deadline)
        throw "Timeout for $command. Check its actual state before any retry."
    } finally {
        if ($terminal -and $view.executionState -in 'Succeeded','Failed') {
            Remove-Item -LiteralPath $pending -Force
            # Never cancel a potentially active installer just because polling failed.
            try {
                $null = Invoke-LabArm @arm -Method DELETE -Uri $endpoint -AllowMissing
                for ($i=0; $i -lt 45; $i++) {
                    if ($null -eq (Invoke-LabArm @arm -Method GET -Uri $endpoint -AllowMissing)) { break }
                    Start-Sleep -Seconds 4
                }
                if ($i -eq 45) { throw 'Cleanup is pending.' }
            } catch { Write-Warning "Review remaining Run Command resource $command before teardown." }
        }
    }
}

function Restart-LabVM {
    param($Context,[string]$Node)
    $lab = $Context.Lab
    $vmUri = Get-LabVmUri $lab $Node
    $subscription = $lab.subscription_id
    $before = [datetimeoffset]::UtcNow
    $null = Invoke-LabArm -Method POST -Uri "$vmUri/restart?api-version=2025-04-01" -Subscription $subscription
    $deadline = $before.AddMinutes(15)
    do {
        Start-Sleep -Seconds 20
        $view = Invoke-LabArm -Method GET -Uri "$vmUri/instanceView?api-version=2025-04-01" -Subscription $subscription
        if (!$view.PSObject.Properties['vmAgent'] -or !$view.vmAgent) { continue }
        $ready = @($view.vmAgent.statuses | Where-Object { $_.code -eq 'ProvisioningState/succeeded' })
        if ($ready.Count -and $view.statuses.code -contains 'PowerState/running' -and
            ($view.statuses.code -contains 'ProvisioningState/succeeded') -and [datetimeoffset]::UtcNow -gt $before.AddSeconds(55)) {
            return
        }
    } while ([datetimeoffset]::UtcNow -lt $deadline)
    throw "VM agent did not recover on $Node."
}
