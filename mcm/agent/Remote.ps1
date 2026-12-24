# WSL. Site members and the dedicated Run 10 station. Forest and authority have separate
# adapters. No public script, run-as identity, filesystem path or URI parameters.
# https://learn.microsoft.com/azure/virtual-machines/windows/run-command-managed
function Get-McmRemoteIdentity([string]$Node,[string]$Action) {
    if ($Node -ceq 'CA01' -and $Action -cin 'Run10Authority','Run10Tools','Bootstrap') { return 'SYSTEM' }
    if ($Node -cin 'HN01','CN01','CN02','CL01','OPS01' -and $Action -cin 'Run10Trust','Run10Publisher') { return 'SYSTEM' }
    if ($Node -ceq 'OPS01' -and $Action -cin 'Run10Signers','Run10Build','Run10Enrollment') { return 'HPCLAB\McmAdmin' }
    if ($Node -ceq 'OPS01' -and $Action -cin 'Run10Tools','Run10SqlMedia') { return 'SYSTEM' }
    if ($Node -ceq 'SQL01' -and $Action -cin 'Run10SqlMedia','Run10SqlInit') { return 'SYSTEM' }
    if ($Node -cin 'CL01','HN01' -and $Action -cin 'Run10Client','Run10PrepareClient') { return 'SYSTEM' }
    if ($Node -ceq 'CM01' -and $Action -ceq 'Run10Shares') { return 'HPCLAB\McmAdmin' }
    if ($Node -ceq 'OPS01' -and $Action -cin 'Run10Station','Run10Archive') { return 'HPCLAB\McmAdmin' }
    if ($Node -cin 'CL01','OPS01' -and $Action -cin 'Bootstrap','Client','Boot') { return 'SYSTEM' }
    if ($Node -cnotin 'CM01','SQL01','HN01','CN01','CN02') { throw 'Unexpected site target.' }
    if ($Action -cin 'Bootstrap','Boot','Publisher') { return 'SYSTEM' }
    if ($Action -cin 'Media','Acquire' -and $Node -in 'CM01','SQL01') { return 'SYSTEM' }
    if ($Action -ceq 'SignPackage' -and $Node -ceq 'CM01') { return 'SYSTEM' }
    if ($Node -eq 'CM01' -and $Action -cin 'Sql','Prerequisites','Site','Boundary','Validate','Shares',
        'StageInbox','ImportDrop','Package','Rollout','Export','ReadResult') { return 'HPCLAB\McmAdmin' }
    if ($Node -eq 'SQL01' -and $Action -cin 'Sql','SqlTls','EnableSqlInit','RevokeSqlInit') { return 'SQL01\hpclabadmin' }
    if (($Node -ne 'CM01' -and $Action -ceq 'Client') -or ($Node -eq 'HN01' -and $Action -ceq 'PinSqlTls')) { return 'SYSTEM' }
    throw 'Action is not authorized on this host.'
}

function Get-McmMemberUri($Context,[string]$Node) {
    $lab=$Context.Lab
    $run10=[bool]$Context.Manifest['run10']
    Assert-McmInventory $lab -Run10:$run10
    if ($lab.subscription_id -ne $Context.Manifest.subscriptionId -or $lab.lab_id -cne $Context.Manifest.labId -or
        ($Node -cnotin 'CM01','SQL01','HN01','CN01','CN02' -and !($run10 -and $Node -cin 'CL01','OPS01','CA01'))) { throw 'Deployment does not match the lease.' }
    "https://management.azure.com/subscriptions/$($lab.subscription_id)/resourceGroups/$($lab.resource_group)/providers/Microsoft.Compute/virtualMachines/$($lab.vm_names.$Node)"
}

function Get-McmSupportFiles($Node,[switch]$Run10) {
    $names=@(
        'site/Initialize-Site.ps1','site/Site.Common.ps1','site/Site.Sql.ps1','site/Site.ConfigurationManager.ps1'
        'agent/site/Site.ps1'
        if ($Node -eq 'CM01') {
            'common/Plan.ps1','common/Content.ps1','agent/rollout/Rollout.ps1','pki/Import-CertDrop.ps1'
            'orchestration/Checks.ps1','orchestration/Export-McmResults.ps1','orchestration/Invoke-McmRollout.ps1'
            'orchestration/Provider.ps1','orchestration/Rollout.ps1','orchestration/Shares.ps1'
        }
    )
    $files=[ordered]@{}
    if ($Node -ceq 'CA01') {
        if (!$Run10) { throw 'CA01 support requires the isolated Run 10 lab.' }
        $names=@()
    }
    foreach ($name in $names) {
        $text=[IO.File]::ReadAllText("$PSScriptRoot/../$name")
        $bytes=[Text.Encoding]::Unicode.GetPreamble() + [Text.Encoding]::Unicode.GetBytes($text)
        $files["mcm/$name"]=[Convert]::ToBase64String($bytes)
    }
    if ($Node -ceq 'OPS01' -or ($Run10 -and $Node -cin 'CM01','HN01','CL01','CN01','CN02','CA01')) {
        $pins = Get-McmPinSet "$PSScriptRoot/sandbox/Mcm.files.json"
    } else { return $files }
    if ($Node -ceq 'OPS01') {
        $station = @('run10/Station.ps1','run10/Schedule.ps1','run10/Archive.ps1','run10/PrepareStation.ps1',
            'run10/Client.ps1','run10/ClientTransport.ps1','run10/LabEnrollment.ps1')
        $packages = @($pins.Keys | Where-Object { $_ -clike 'sccm/*.ps1' -and $_ -cnotlike 'sccm/tests/*' })
        foreach ($required in 'sccm/Build.ps1','sccm/ConfigMgr/Rollout.ps1','sccm/Management/Orders.ps1') {
            if ($required -cnotin $packages) { throw 'Incomplete station runtime.' }
        }
        $additional=$station+$packages
    } elseif ($Node -ceq 'CM01') {
        $additional='run10/PrepareShares.ps1','sccm/Common.ps1','sccm/ConfigMgr/Initialize-Exchange.ps1'
    } elseif ($Node -ceq 'CA01') {
        $additional='run10/LabCaEngine.ps1','src/guest/RequestPolicy.ps1'
    } else {
        $additional=@('sccm/Operations/Envelope.ps1','sccm/Operations/Certificate.ps1')
        if ($Node -cin 'CL01','HN01') { $additional+='run10/PrepareClient.ps1' }
    }
    foreach ($name in $additional) {
        $bytes=[IO.File]::ReadAllBytes("$PSScriptRoot/../../$name")
        if ((Get-McmDigest $bytes) -ine $pins[$name]) { throw "Support pin mismatch for $name." }
        $files[$name]=[Convert]::ToBase64String($bytes)
    }
    $files
}

function New-McmGuestSource($Request) {
    $bytes=[Text.Encoding]::UTF8.GetBytes(($Request | ConvertTo-Json -Compress -Depth 12))
    $buffer=[IO.MemoryStream]::new()
    try {
        $zip=[IO.Compression.GZipStream]::new($buffer,[IO.Compression.CompressionMode]::Compress,$true)
        try { $zip.Write($bytes) } finally { $zip.Dispose() }
        $encoded=[Convert]::ToBase64String($buffer.ToArray())
    } finally { $buffer.Dispose() }
    # The only private payloads here are already encrypted for a pinned guest key.
    $source=@(
        'Set-StrictMode -Version Latest'
        '$ErrorActionPreference="Stop"'
        '$WarningPreference=$ProgressPreference=$InformationPreference="SilentlyContinue"'
        if ($Request.Action -in 'Bootstrap','Media','Run10PrepareClient') { [IO.File]::ReadAllText("$PSScriptRoot/../../src/guest/Main.ps1") }
        [IO.File]::ReadAllText("$PSScriptRoot/Guest.ps1")
        if ($Request.Action -cin 'Run10SqlInit','Run10SqlMedia') {
            foreach ($part in 'src/guest/Main','src/guest/Setup','src/guest/Database','mcm/guest/Sql','mcm/guest/Hpc','run10/Database') {
                [IO.File]::ReadAllText("$PSScriptRoot/../../$part.ps1")
            }
        }
        if ($Request.Action -ceq 'Run10Authority') { [IO.File]::ReadAllText("$PSScriptRoot/../../run10/LabAuthority.ps1") }
        if ($Request.Action -cin 'Run10Tools','Run10Publisher','Run10Signers','Run10Build') {
            [IO.File]::ReadAllText("$PSScriptRoot/../../src/guest/Main.ps1")
            [IO.File]::ReadAllText("$PSScriptRoot/../../run10/LabGuest.ps1")
        }
        if ($Request.Action -ceq 'Run10Enrollment') { [IO.File]::ReadAllText("$PSScriptRoot/../../run10/LabEnrollment.ps1") }
        if ($Request.Action -ceq 'Run10Trust') { [IO.File]::ReadAllText("$PSScriptRoot/../../run10/LabTrust.ps1") }
        if ($Request.Action -ceq 'Run10PrepareClient') { [IO.File]::ReadAllText("$PSScriptRoot/../../run10/Provision.ps1") }
        if ($Request.Action -ceq 'Run10Client') { [IO.File]::ReadAllText("$PSScriptRoot/../../run10/ClientTransport.ps1") }
        if ($Request.Action -in 'Acquire','SignPackage') { [IO.File]::ReadAllText("$PSScriptRoot/Online.ps1") }
        '$packed=[IO.MemoryStream]::new([Convert]::FromBase64String("'+$encoded+'"))'
        @'
try {
    $stream=[IO.Compression.GZipStream]::new($packed,[IO.Compression.CompressionMode]::Decompress)
    $reader=[IO.StreamReader]::new($stream,[Text.Encoding]::UTF8)
    try { $req=$reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() }
    $result=Invoke-McmGuest $req
    if ($null -eq $result -or $result -is [array]) { throw 'Missing or ambiguous response.' }
    $json=@{id=$req.Id;node=$req.Node;action=$req.Action;data=$result} | ConvertTo-Json -Compress -Depth 10
    $encoded=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json))
    if ($encoded.Length -gt 3850) { throw 'Result exceeds Run Command limit.' }
    Write-Output ("MCM_RESULT:"+$encoded)
} catch {
    Write-Output ("MCM_ERROR:line={0} type={1}" -f $_.InvocationInfo.ScriptLineNumber,$_.Exception.GetType().Name)
    exit 1
} finally { $packed.Dispose() }
'@
    ) -join [Environment]::NewLine
    if ([Text.Encoding]::UTF8.GetByteCount($source) -gt 1MB) { throw 'Review oversized Run Command.' }
    $source
}

function Read-McmAnswer($View,$Intent) {
    $text=[string]$View.PSObject.Properties['output']?.Value
    if ($View.executionState -ne 'Succeeded' -or $View.exitCode -ne 0) {
        $reason=[regex]::Match($text,'MCM_ERROR:line=\d+ type=\w+').Value
        throw "Command failed on $($Intent.Node) in $($Intent.Action). $reason Inspect private logs."
    }
    $match=[regex]::Match($text,'(?m)^MCM_RESULT:([A-Za-z0-9+/]+(?:\r?\n[A-Za-z0-9+/]+)*={0,2})\s*\z')
    if (!$match.Success) { throw 'Truncated Run Command result.' }
    try { $message=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($match.Groups[1].Value)) | ConvertFrom-Json }
    catch { throw 'Malformed Run Command result.' }
    if ($message.id -cne $Intent.Id -or $message.node -cne $Intent.Node -or $message.action -cne $Intent.Action -or
        $null -eq $message.data -or $message.data -is [array]) { throw 'Foreign Run Command result.' }
    $message.data
}

# Only dictionary order is insignificant. Keep array order, spelling and types.
function ConvertTo-McmStableValue($Value) {
    if ($Value -is [System.Collections.IDictionary]) {
        $ordered=[ordered]@{}
        $keys=[string[]]@($Value.Keys)
        [array]::Sort($keys,[StringComparer]::Ordinal)
        foreach ($key in $keys) { $ordered[$key]=ConvertTo-McmStableValue $Value[$key] }
        return $ordered
    }
    if ($Value -is [array]) {
        $items=@(foreach ($entry in $Value) { ConvertTo-McmStableValue $entry })
        return ,$items
    }
    return $Value
}

# A bounded command never consumes the two hours reserved for teardown.
# Cleanup and reconciliation of an existing SQL grant use a separate short window.
function Get-McmRemoteDeadline($Context,$Action,[bool]$PollOnly) {
    $end=[long]$Context.Manifest.expiresUtc
    if ($Context.Manifest['run10']) {
        $now=[datetimeoffset]::UtcNow.ToUnixTimeSeconds()
        if ($Action -ceq 'RevokeSqlInit' -or ($PollOnly -and $Action -cin 'Run10SqlInit','EnableSqlInit')) {
            return [math]::Min($end,($now+900))
        }
        $end-=7200
        if ($Context['Run10PlanEnd']) { $end=[math]::Min($end,[long]$Context.Run10PlanEnd) }
        if ($Action -cin 'Media','Acquire','Run10SqlMedia','Run10Tools') {
            $end=[math]::Min($end,[long]$Context.Manifest.mediaUntil)
        }
    }
    $end
}

function Invoke-McmRemote {
    param($Context,[string]$Node,[string]$Action,[System.Collections.IDictionary]$Payload=@{},[switch]$PollOnly)
    if ($Action -clike 'Run10*' -and !$Context.Manifest['run10']) { throw 'Run 10 lease required.' }
    $identity=Get-McmRemoteIdentity $Node $Action
    $vmUri=Get-McmMemberUri $Context $Node
    $arm=@{Subscription=$Context.Manifest.subscriptionId}
    $until=Get-McmRemoteDeadline $Context $Action $PollOnly.IsPresent
    if ($Context.Manifest['run10']) { $arm.DeadlineUtc=$until-10 }
    $ttl=$until-[datetimeoffset]::UtcNow.ToUnixTimeSeconds()
    if ($ttl -lt 180) { throw 'Access expiry too close for a guest command.' }
    # Deleting a completed Run Command can leave its parent VM Updating.
    # Retry only the read and check identity on every observation.
    for ($attempt=0; ; $attempt++) {
        $vm=Invoke-LabArm @arm -Method GET -Uri ($vmUri+'?api-version=2025-04-01')
        if ($vm.properties.vmId -ne $Context.Lab.vm_ids.$Node -or $vm.properties.osProfile.computerName -ine $Node) {
            throw 'Replaced member.'
        }
        $ttl=$until-[datetimeoffset]::UtcNow.ToUnixTimeSeconds()
        if ($ttl -lt 180) { throw 'Access expiry too close for a guest command.' }
        if ($vm.properties.provisioningState -eq 'Succeeded') { break }
        if ($vm.properties.provisioningState -ne 'Updating' -or $attempt -ge 30) { throw 'Unready member.' }
        Start-Sleep -Seconds 8
    }
    $pending=Join-Path $Context.Paths.Work "pending-$Node.json"
    $request=[ordered]@{RunId=$Context.Manifest.runId;LabId=$Context.Manifest.labId;Node=$Node;Action=$Action;Identity=$identity;Payload=$Payload}
    $digest=Get-McmDigest ([Text.Encoding]::UTF8.GetBytes((ConvertTo-McmStableValue $request | ConvertTo-Json -Depth 12 -Compress)))
    $existing=Test-Path -LiteralPath $pending
    if ($PollOnly -and (!$existing -or $Action -cnotin 'EnableSqlInit','Run10SqlInit','ReadResult','Run10Archive')) {
        throw 'Missing or invalid recovery target.'
    }
    if ($existing) {
        $intent=Get-Content -Raw -LiteralPath $pending | ConvertFrom-Json
        # The result of an interrupted read is discarded. Export will request new metadata.
        $discardRead=$PollOnly -and $Action -ceq 'ReadResult'
        if ((!$discardRead -and $intent.Hash -cne $digest) -or $intent.Id -cnotmatch '^[0-9a-f]{32}\z' -or
            $intent.Node -cne $Node -or $intent.Action -cne $Action) { throw "Reconcile pending command on $Node." }
    } else {
        $intent=@{Id=[guid]::NewGuid().ToString('N');Node=$Node;Action=$Action;Hash=$digest}
    }
    $uri="$vmUri/runCommands/hpc-mcm-$($intent.Id)?api-version=2025-04-01"
    if (!$existing) {
        $request.Id=$intent.Id
        if ($Action -cin 'Media','Run10SqlMedia','Run10Tools') {
            $recipient=$Context.State.Transport[$Node]
            $request.Payload=@{Envelope=Protect-LabPayload $recipient.Der $Payload;Recipient=$recipient.Pin}
        }
        $props=@{
            source=@{script=New-McmGuestSource $request}
            asyncExecution=$true;timeoutInSeconds=[math]::Min([long]5400,($ttl-60))
        }
        if ($identity -ne 'SYSTEM') {
            $props.runAsUser=$identity
            $props.runAsPassword=if ($identity -ceq 'HPCLAB\McmAdmin') { $Context.Credentials.mcm_admin_password } else { $Context.Credentials.vm_passwords.SQL01 }
            if ($props.runAsPassword.Length -lt 20) { throw 'Invalid RunAs credential.' }
        }
        $file=[IO.File]::Open($pending,'CreateNew','Write','None')
        try { $file.Write([Text.Encoding]::UTF8.GetBytes(($intent | ConvertTo-Json -Compress))) } finally { $file.Dispose() }
        try {
            $null=Invoke-LabArm @arm -Method PUT -Uri $uri -Body @{location='swedencentral';properties=$props}
        } catch {
            if (!$Context.Manifest['run10']) { throw }
            # A failed client call is not a failed guest. Poll the original URI,
            # never resubmit its payload or issue the next step on uncertainty.
            Write-Warning "Checking the original $Action command on $Node after an unconfirmed submission."
            $existing=$true
        }
    }
    # Reconciliation polls only this named command, including after a lost PUT response.
    $deadline=[datetimeoffset]::FromUnixTimeSeconds([math]::Min([datetimeoffset]::UtcNow.AddSeconds(5500).ToUnixTimeSeconds(),$until-30))
    $unconfirmed=0
    do {
        if ([datetimeoffset]::UtcNow.AddSeconds(8) -ge $deadline) { break }
        Start-Sleep -Seconds 8
        try { $entry=Invoke-LabArm @arm -Method GET -Uri ($uri+'&$expand=instanceView') -AllowMissing }
        catch {
            if (!$Context.Manifest['run10'] -or (++$unconfirmed) -gt 6) { throw }
            continue
        }
        if (!$entry) {
            if ($Context.Manifest['run10'] -and (++$unconfirmed) -le 6) { continue }
            if ($existing -or $Context.Manifest['run10']) { throw 'Recorded Run Command is missing. Check activity log before continuing.' }
            continue
        }
        $unconfirmed=0
        if ($entry.properties.provisioningState -in 'Failed','Canceled') { throw 'Command provisioning failed. Check identity and Secondary Logon.' }
        $view=$entry.properties.PSObject.Properties['instanceView']?.Value
        if (!$view -or $view.executionState -in 'Pending','Creating','Running','Unknown') { continue }
        if ($view.executionState -notin 'Succeeded','Failed') { throw 'Unconfirmed guest completion. Preserve pending record.' }
        try { return Read-McmAnswer $view $intent }
        finally {
            Remove-Item -LiteralPath $pending -Force
            try { $null=Invoke-LabArm @arm -Method DELETE -Uri $uri -AllowMissing }
            catch { Write-Warning "Review remaining completed Run Command on $Node." }
        }
    } while ([datetimeoffset]::UtcNow -lt $deadline)
    throw 'Command timed out. Pending record retained.'
}
