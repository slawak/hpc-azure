# Guest support. No Azure credentials, IP-based remoting, or software fallback.
function Get-McmContext {
    param($Plan,$StepId,$Phase,$Node,$Root)
    $found = @($Plan.Steps | Where-Object { $_.Id -ceq $StepId })
    if ($StepId -cnotmatch '^[0-9]{2}-[a-z0-9-]+\z' -or $Plan.Schema -ne 1 -or $Plan.SiteCode -cne 'H08' -or
        $Plan.RunId -cnotmatch '^[a-f0-9]{32}\z' -or $Plan.LabId -cnotmatch '^hpcmcm08-[a-f0-9]{8}\z' -or
        $Node -cnotin 'HN01','CN01','CN02','SQL01' -or $found.Count -ne 1 -or $Node -cnotin $found[0].Nodes -or
        $Phase -cnotin 'Execute','Verify' -or ($Phase -eq 'Verify' -and !$found[0].Reboot)) {
        throw 'Task does not match the device or phase.'
    }
    $step = $found[0]
    $config = $Plan.Target.PSObject.Copy()
    $fields = @{
        lab_id=$Plan.LabId; node=$Node; action=$step.Action; generation=$step.Generation
        runId=$Plan.RunId; stepId=$StepId; phase=$Phase; packageRoot=$Root; reboot=$step.Reboot
    }
    $config | Add-Member -NotePropertyMembers $fields
    return $config
}

function Wait-McmClientAfterRestart {
    # SMS Agent Host is a delayed automatic service. The task sequence
    # manager can resume well before the client is running.
    (Get-Service -Name CcmExec -ErrorAction Stop).WaitForStatus('Running',[timespan]::FromMinutes(5))
}

function Assert-McmMachine {
    param($Config)
    $node = $Config.node
    # https://learn.microsoft.com/azure/virtual-machines/instance-metadata-service
    $request = [Net.HttpWebRequest]::Create('http://169.254.169.254/metadata/instance/compute?api-version=2021-12-13')
    $request.Proxy=$null
    $request.AllowAutoRedirect=$false
    $request.Headers.Add('Metadata','true')
    $request.Timeout=10000
    $response = $request.GetResponse()
    try {
        $reader = [IO.StreamReader]::new($response.GetResponseStream())
        try { $vm = $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() }
    } finally { $response.Dispose() }
    if ($Config.phase -eq 'Verify') {
        Wait-McmClientAfterRestart
        # The task sequence may resume before DNS and Netlogon after reboot.
        for ($i=0; $i -lt 24; $i++) {
            try { if (Test-ComputerSecureChannel -Server 'DC01.hpc.test') { break } } catch { }
            Start-Sleep -Seconds 5
        }
    }
    $computer = Get-CimInstance Win32_ComputerSystem
    if ($vm.vmId -ne $Config.vm_ids.$node -or $vm.vmSize -ne $Config.vm_sizes.$node -or
        $vm.name -ne "$($Config.lab_id)-$node" -or $vm.resourceGroupName -ne "rg-$($Config.lab_id)" -or
        $computer.Name -ne $node -or $computer.DomainRole -ne 3 -or $computer.Domain -ne 'hpc.test' -or
        !(Test-ComputerSecureChannel -Server 'DC01.hpc.test') -or
        (Get-Service CcmExec).Status -ne 'Running') { throw 'Unexpected guest, membership or client.' }
}

function Assert-McmRecipient {
    param([ValidatePattern('^[0-9a-f]{40}\z')][string]$Thumb,[string]$Kind,$Config)
    $cert = Get-Item -LiteralPath "Cert:\LocalMachine\My\$Thumb"
    try {
        if (!$cert.HasPrivateKey -or $cert.Thumbprint -cne $Thumb -or
            $cert.Subject -cne "CN=$Kind-$($Config.lab_id)-$($Config.node)") { throw 'Foreign transport identity.' }
    } finally { $cert.Dispose() }
}

function Get-McmAccess {
    param($Config)
    $path = '\\CM01.hpc.test\Hpc08$\private\' + $Config.node + '\access.cms.json'
    $access = Get-Content -Raw -LiteralPath $path -Encoding UTF8 | ConvertFrom-Json
    if ($access.node -cne $Config.node -or $access.runId -cne $Config.runId -or
        $access.lab -cne $Config.lab_id -or $access.recipient -notmatch '^[A-F0-9]{40}\z') {
        throw 'Access delivery belongs to another device or deployment.'
    }
    Assert-McmRecipient $access.recipient 'Transport' $Config
    $values = Read-GuestEnvelope $access.envelope $access.recipient
    if ($values.setup_password -isnot [securestring] -or $values.runId -cne $Config.runId -or
        $values.node -cne $Config.node -or $values.lab -cne $Config.lab_id) { throw 'Invalid secret delivery.' }
    return $values
}

function Test-McmPrerequisites {
    param($Config,$Plan)
    $node = $Config.node
    foreach ($name in 'DC01','CM01','SQL01','HN01','CN01','CN02') {
        $ips = @(Resolve-DnsName "$name.hpc.test" -Type A -DnsOnly -NoHostsFile |
            Where-Object Type -eq A | ForEach-Object IPAddress)
        if ($ips.Count -ne 1 -or $ips[0] -ne $Config.private_ips.$name) { throw 'AD DNS mismatch.' }
    }
    $existing = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\HPC' -ErrorAction SilentlyContinue
    if ((Get-CimInstance Win32_OperatingSystem).Caption -notmatch 'Windows Server 2025' -or
        (Get-PSDrive C).Free -lt 12GB -or
        (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending' -ErrorAction SilentlyContinue) -or
        (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Installer\InProgress') -or
        ($existing -and $existing.PSObject.Properties['InstalledRole']) -or
        (Get-Service HpcScheduler,HpcNodeManager,'MSSQL$COMPUTECLUSTER' -ErrorAction SilentlyContinue)) {
        throw 'Review OS, disk space, pending restart or competing setup.'
    }
    $firewall = @(Get-NetFirewallProfile -PolicyStore ActiveStore)
    if ($firewall.Count -ne 3 -or @($firewall | Where-Object Enabled -ne 'True').Count) { throw 'Firewall is not active.' }
    if ($node -eq 'SQL01') {
        if ((Get-Service MSSQLSERVER).Status -ne 'Running') { throw 'Missing dedicated SQL service.' }
    } else {
        $worker = Invoke-McmWorker $Config $Plan
        if (!$worker.ready -or $worker.identity -ine 'HPCLAB\hpcsetup') { throw 'Setup account preflight failed.' }
        if ($node -in 'CN01','CN02') { $null = Test-McmSqlIsolation $Config.sql_private_ip }
    }
    [pscustomobject]@{ready=$true; node=$node; domain='hpc.test'; profile='McmStandard24'}
}

# A short-lived local task obtains an elevated domain token. Site policies and
# smsts.log see only script identifiers. No password in the action arguments.
# https://learn.microsoft.com/powershell/module/scheduledtasks/register-scheduledtask
function Invoke-McmWorker {
    param($Config,$Plan)
    $payload = Get-McmAccess $Config
    $user = 'HPCLAB\hpcsetup'
    $name = "Hpc08-$($Config.runId)-$($Config.stepId)-$($Config.phase)"
    $work = Get-GuestWorkPath
    $ticket = Join-Path $work "$name.request"
    $receipt = Join-Path $work "$name.result"
    if ((Test-Path -LiteralPath (Join-Path $work "$name.failure")) -or
        (Test-Path -LiteralPath $ticket) -or (Test-Path -LiteralPath $receipt) -or
        (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue)) {
        throw 'Unresolved previous local task. Inspect locally.'
    }
    # The inner envelope is encrypted to a second identity created under hpcsetup.
    $payload.worker | ConvertTo-Json -Compress | Set-Content -Encoding ASCII -LiteralPath $ticket
    $policy = if ($Plan.Signed) { 'AllSigned' } else { 'Bypass' }
    $worker = Join-Path $Config.packageRoot 'Invoke-Worker.ps1'
    $argsText = '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy {0} -File "{1}" -StepId {2} -Phase {3} -ExpectedRevision {4}' -f
        $policy,$worker,$Config.stepId,$Config.phase,$Plan.Revision
    $action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument $argsText
    $settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 40) -MultipleInstances IgnoreNew
    $registered = $false
    $credential = [pscredential]::new($user,$payload.setup_password)
    try {
        $null = Register-ScheduledTask -TaskName $name -Action $action -Settings $settings -RunLevel Highest -User $user -Password $credential.GetNetworkCredential().Password
        $registered = $true
        Start-ScheduledTask -TaskName $name
        $until = [datetime]::UtcNow.AddMinutes(41)
        do {
            Start-Sleep -Seconds 3
            $state = Get-ScheduledTask -TaskName $name
            $info = Get-ScheduledTaskInfo -TaskName $name
            if ($state.State -eq 'Ready' -and $info.LastRunTime.Year -gt 2000) {
                if ($info.LastTaskResult -ne 0 -or !(Test-Path -LiteralPath $receipt)) { throw 'Worker failed. Inspect private failure record.' }
                $result = Get-Content -LiteralPath $receipt -Raw -Encoding UTF8 | ConvertFrom-Json
                Remove-Item -LiteralPath $receipt
                return $result
            }
        } while ([datetime]::UtcNow -lt $until)
        throw 'Worker timed out. Reconcile locally before resuming.'
    } finally {
        $payload.setup_password.Dispose()
        if ($registered) { Unregister-ScheduledTask -TaskName $name -Confirm:$false }
        Remove-Item -LiteralPath $ticket -Force -ErrorAction SilentlyContinue
    }
}
