# Windows PowerShell x64, SYSTEM in the setup sequence or installed command task.
function Assert-HpcOrder {
    param($Cluster,$Order,[string]$OperationId,[string]$Revision,[string]$Kind,[string]$Phase)
    foreach ($field in 'Id','Node','Action','Revision','Cluster','SetupPassword','Pfx','PfxPassword','JobPassword') {
        if ($Order.$field -isnot [string]) { throw 'Expected string field.' }
    }
    foreach ($field in 'Issued','Expires') {
        if ($Order.$field -isnot [int] -and $Order.$field -isnot [long]) { throw 'Expected integer timestamp.' }
    }
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $headOnly = 'Configure','Join','Drain','Resume','SqlMachine','Job','Automatic','Multi','Sweep'
    if ($Order.Id -cne $OperationId -or $Order.Revision -cne $Revision -or
        $Order.Node -ine $env:COMPUTERNAME -or $Order.Cluster -ine $Cluster.Name -or
        $Order.Node -notin (@($Cluster.Head)+$Cluster.Computes) -or
        $Order.Action -cnotin ($headOnly + @('Stage','Test','Check','Switch','Retire','Setup')) -or
        ($Order.Action -in $headOnly -and $Order.Node -ine $Cluster.Head) -or
        (($Order.Action -ceq 'Setup') -ne ($Kind -ceq 'Setup')) -or $Kind -cnotin 'Setup','Operations' -or
        $Phase -cnotin 'Execute','Verify' -or ($Phase -eq 'Verify' -and $Order.Action -notin 'Setup','Switch') -or
        [long]$Order.Issued -gt $now + 60 -or [long]$Order.Expires -le $now -or
        [long]$Order.Expires -le [long]$Order.Issued -or [long]$Order.Expires - [long]$Order.Issued -gt 86400) {
        throw 'Order is not valid for this time, action or host.'
    }
    $g = Get-HpcPublicGeneration $Cluster $Order.Generation
    if ($Order.Action -in 'Switch','Retire') {
        $p = Get-HpcPublicGeneration $Cluster $Order.Previous
        if ($p.Id -eq $g.Id -or $p.Thumbprint -eq $g.Thumbprint -or $p.LeafSha256 -eq $g.LeafSha256) {
            throw 'Invalid transition.'
        }
    } elseif ($Order.Previous) { throw 'Unexpected previous generation.' }
    $key = $Order.Action -eq 'Stage' -and $g.Source -ne 'ExistingStore'
    if ([bool]$Order.Pfx -ne $key -or [bool]$Order.PfxPassword -ne $key -or
        [bool]$Order.SetupPassword -ne ($Order.Action -notin 'Stage','Test','SqlMachine') -or
        [bool]$Order.JobPassword -ne ($Order.Action -in 'Job','Automatic','Multi','Sweep')) { throw 'Invalid order payload.' }
}

function Read-HpcOrder($Cluster,$OperationId) {
    $node = $env:COMPUTERNAME
    $path = [IO.Path]::Combine($Cluster.Exchange,'Orders',$node,"$OperationId.cms")
    $file = [IO.FileInfo]::new($path)
    if (!$file.Exists -or $file.Length -gt 1MB -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Missing or invalid order.'
    }
    $recipient = Find-HpcTransportCertificate -Sha256 $Cluster.Recipients.$node
    try {
        Unprotect-HpcOrder -Envelope ([IO.File]::ReadAllText($path)) -SignerSha256 $Cluster.OrderSignerSha256 -Recipient $recipient
    } finally { $recipient.Dispose() }
}

function Invoke-HpcSystemAction($Cluster,$Order,$Root) {
    $db = 0
    if ($Order.Action -eq 'SqlMachine') {
        $status = Invoke-HpcHealth -Cluster $Cluster -VerifySql
        if (!$status.Machine -or $status.Databases -ne 7 -or $status.Thumbprint -ine $Order.Generation.Thumbprint) {
            throw 'Unexpected machine SQL or HPC binding.'
        }
        $db = $status.Databases
    } elseif ($Order.Action -in 'Stage','Test') {
        $payload = @{}
        try {
            if ($Order.Pfx) {
                $payload.Pfx = [Convert]::FromBase64String($Order.Pfx)
                $payload.Password = ConvertTo-SecureString $Order.PfxPassword -AsPlainText -Force
            }
            $null = Invoke-HpcNodeCertificate -Cluster $Cluster -Action $Order.Action -StateRoot $Root -Generation $Order.Generation @payload
        } finally {
            if ($payload.ContainsKey('Pfx')) { [array]::Clear($payload.Pfx,0,$payload.Pfx.Length) }
            if ($payload.ContainsKey('Password')) { $payload.Password.Dispose() }
        }
    } else { throw 'Wrong execution account.' }
    [pscustomobject]@{Code=0;Jobs=@();Databases=$db;Machine=$true}
}

# The SYSTEM account holds the CMS key. The task gets only a short-lived,
# machine-DPAPI-protected request under an explicit SYSTEM/Administrators ACL.
# https://learn.microsoft.com/powershell/module/scheduledtasks/register-scheduledtask
function Invoke-HpcWorker($Cluster,$Order,$Phase,$Content,$Operations,$Root) {
    $name = "Hpc-$($Order.Id)-$Phase"
    $ticket = Join-Path $Root "$name.request"
    $receipt = Join-Path $Root "$name.result"
    if ([IO.File]::Exists($receipt) -or (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue)) {
        throw 'Unresolved worker.'
    }
    $worker = Join-Path $Operations 'Operations\Worker.ps1'
    $revision = [IO.Path]::GetFileName($Operations)
    $argsText = '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy AllSigned -File "{0}" -OperationId {1} -Phase {2} -OpsRevision {3}' -f
        $worker,$Order.Id,$Phase,$revision
    $action = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument $argsText
    $settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 35) -MultipleInstances IgnoreNew
    $registered = $false
    $created = $false
    $secret = $Order.SetupPassword
    if ($Order.Action -ne 'Configure') { $Order.SetupPassword='' }
    $request = @{Order=$Order;Content=$Content;Phase=$Phase}
    $plain = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $request -Depth 10 -Compress))
    try {
        $cipher = [Security.Cryptography.ProtectedData]::Protect($plain,$null,'LocalMachine')
        $file = [IO.File]::Open($ticket,'CreateNew','Write','None')
        $created = $true
        try { $file.Write($cipher,0,$cipher.Length) } finally { $file.Dispose() }
        $null = Register-ScheduledTask -TaskName $name -Action $action -Settings $settings -RunLevel Highest -User $Cluster.SetupUser -Password $secret
        $registered = $true
        $secret=$null
        Start-ScheduledTask -TaskName $name
        $until = [datetime]::UtcNow.AddMinutes(36)
        do {
            Start-Sleep -Seconds 3
            $state = Get-ScheduledTask -TaskName $name
            $info = Get-ScheduledTaskInfo -TaskName $name
            if ($state.State -eq 'Ready' -and $info.LastRunTime.Year -gt 2000) {
                if ($info.LastTaskResult -ne 0) { throw 'Worker failed. Inspect the local failure record.' }
                return Read-HpcJson $receipt
            }
        } while ([datetime]::UtcNow -lt $until)
        throw 'Worker timeout. Reconcile manually.'
    } finally {
        [Array]::Clear($plain,0,$plain.Length)
        try { if ($created -and [IO.File]::Exists($ticket)) { [IO.File]::Delete($ticket) } }
        finally { if ($registered) { Unregister-ScheduledTask -TaskName $name -Confirm:$false } }
    }
}

function Get-HpcBoot { (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().Ticks }

function Invoke-HpcOperation {
    param($Cluster,$Order,$Root,$Content,$Operations,$SequenceId,$DeploymentId,$Phase)
    $id = $Order.Id
    $boot = Get-HpcBoot
    $proof = [IO.Path]::Combine($Cluster.Exchange,'Evidence',$Order.Node,"$id.json")
    $reboot = $Order.Action -in 'Switch','Setup'
    $generation = $Order.Generation
    if ([IO.File]::Exists($proof)) { throw 'Existing receipt.' }
    $record = [ordered]@{
        Id=$id; Node=$Order.Node; Action=$Order.Action; Revision=$Order.Revision
        GenerationId=$generation.Id; Thumbprint=$generation.Thumbprint; LeafSha256=$generation.LeafSha256
        SequenceId=$SequenceId; DeploymentId=$DeploymentId
    }
    $pending = Join-Path $Root "$id.restart"
    $localProof = Join-Path $Root "$id.json"
    # Missing phase markers never authorize replay over surviving results.
    if ([IO.File]::Exists($localProof) -or ($Phase -eq 'Execute' -and
        ([IO.File]::Exists($pending) -or [IO.File]::Exists((Join-Path $Root "$id.Verify"))))) {
        throw 'Local evidence already exists. Reconcile manually.'
    }
    $before = $boot
    if ($Phase -eq 'Verify') {
        $prior = Read-HpcJson $pending
        $claim = Read-HpcJson (Join-Path $Root "$id.Execute")
        foreach ($key in $record.Keys) {
            if ($prior.$key -isnot [string] -or $prior.$key -cne $record[$key] -or
                $claim.$key -isnot [string] -or $claim.$key -cne $record[$key]) { throw 'Wrong restart context.' }
        }
        if (($prior.BeforeBoot -isnot [long] -and $prior.BeforeBoot -isnot [int]) -or $prior.BeforeBoot -le 0 -or
            ($prior.Code -isnot [int] -and $prior.Code -isnot [long])) { throw 'Invalid reboot evidence.' }
        $before = [long]$prior.BeforeBoot
        if (!$reboot -or $before -ge $boot -or $prior.Code -notin 0,3010 -or
            ($Order.Action -ne 'Setup' -and $prior.Code -ne 0)) { throw 'Unverified reboot.' }
    }
    # Local, exclusive claim. A crash or uncertain outcome requires reconciliation.
    Write-HpcOnce (Join-Path $Root "$id.$Phase") $record
    $system = $Order.Action -in 'Stage','Test','SqlMachine'
    $result = if ($system) { Invoke-HpcSystemAction $Cluster $Order $Root }
              else { Invoke-HpcWorker $Cluster $Order $Phase $Content $Operations $Root }
    if (!$result -or $result -is [array] -or $result.Machine -isnot [bool] -or $result.Machine -ne $system -or
        ($result.Code -isnot [int] -and $result.Code -isnot [long]) -or
        ($result.Code -ne 0 -and !($Order.Action -eq 'Setup' -and $Phase -eq 'Execute' -and $result.Code -eq 3010)) -or
        (Get-HpcBoot) -ne $boot) { throw 'Invalid local result.' }
    $record.BeforeBoot=$before
    $record.Code=$result.Code
    if ($reboot -and $Phase -eq 'Execute') {
        Write-HpcOnce $pending $record
        return
    }
    if ($reboot) { $record.Code=$prior.Code }
    $record.Boot=$boot
    $record.Machine=$system
    $record.Databases=$result.Databases
    $record.Version=if ($Order.Action -in 'Stage','Test') { '' } else { '6.3.8364.0' }
    $record.Jobs=@($result.Jobs)
    if (($record | ConvertTo-Json -Depth 12 -Compress) -match '(?i)password|privatekey|secret|connectionstring|bearer ') {
        throw 'Unsafe evidence.'
    }
    Write-HpcOnce $localProof $record
    Write-HpcOnce $proof $record
}

# The only writable pointer lives under the existing operator ACL. It selects
# a signed, encrypted order, never a program or script path. Claims and reboot
# markers are private on the target and survive loss of the controller.
function Invoke-HpcMailbox($Cluster,$Revision,$Root,$Operations) {
    $node = $env:COMPUTERNAME
    if ($node -notin (@($Cluster.Head)+$Cluster.Computes)) { throw 'Unexpected node.' }
    $orders = [IO.Path]::Combine($Cluster.Exchange,'Orders',$node)
    $pointer = [IO.Path]::Combine($orders,'command.json')
    if (![IO.File]::Exists($pointer)) { return }
    $command = Read-HpcJson $pointer
    $id = $command.Id
    if ($id -isnot [string] -or $id -cnotmatch '\A[0-9a-f]{32}\z' -or
        $command.Revision -isnot [string] -or $command.Revision -cne $Revision -or
        $command.Node -isnot [string] -or $command.Node -ine $node -or
        $command.OrderSha256 -isnot [string] -or $command.OrderSha256 -cnotmatch '\A[0-9a-f]{64}\z') {
        throw 'Unexpected direct command.'
    }
    $proof = [IO.Path]::Combine($Cluster.Exchange,'Evidence',$node,"$id.json")
    if ([IO.File]::Exists($proof)) { return }
    $path = [IO.Path]::Combine($orders,"$id.cms")
    if ((Get-HpcDigest $path) -cne $command.OrderSha256) { throw 'Unexpected CMS command.' }
    $order = Read-HpcOrder $Cluster $id
    if ((Get-HpcDigest $path) -cne $command.OrderSha256) { throw 'CMS changed during read.' }
    $pending = Join-Path $Root "$id.restart"
    $phase = if ([IO.File]::Exists($pending)) { 'Verify' } else { 'Execute' }
    Assert-HpcOrder $Cluster $order $id $Revision Operations $phase
    Assert-HpcServerContext $Cluster
    $local = Join-Path $Root "$id.json"
    if ([IO.File]::Exists($local)) {
        # Resume a lost transfer only. Never invoke the worker a second time.
        $result = Read-HpcJson $local
        if ($result.Id -cne $id -or $result.Node -ine $node -or $result.Revision -cne $Revision -or
            $result.SequenceId -cne 'Direct' -or $result.DeploymentId -cne $id) { throw 'Unexpected local receipt.' }
        $bytes = [IO.File]::ReadAllBytes($local)
        $stream = [IO.File]::Open($proof,'CreateNew','Write','None')
        try { $stream.Write($bytes,0,$bytes.Length); $stream.Flush($true) } finally { $stream.Dispose() }
        return
    }
    if ($phase -eq 'Execute') {
        Invoke-HpcOperation $Cluster $order $Root $Operations $Operations Direct $id Execute
        if ($order.Action -ne 'Switch') { return }
    }
    # Re-check the binding before initiating a reboot, even after a crash.
    $marker = Read-HpcJson $pending
    $claim = Read-HpcJson (Join-Path $Root "$id.Execute")
    foreach ($item in $marker,$claim) {
        if ($item.Action -cne 'Switch' -or $item.Id -cne $id -or $item.Node -ine $node -or
            $item.Revision -cne $Revision -or $item.SequenceId -cne 'Direct' -or $item.DeploymentId -cne $id -or
            $item.GenerationId -cne $order.Generation.Id -or $item.Thumbprint -cne $order.Generation.Thumbprint -or
            $item.LeafSha256 -cne $order.Generation.LeafSha256) { throw 'Wrong direct restart context.' }
    }
    if ($marker.Code -ne 0 -or $marker.BeforeBoot -isnot [long]) { throw 'Invalid switch result.' }
    if ($marker.BeforeBoot -eq (Get-HpcBoot)) {
        # Only one request per operation. An ambiguous shutdown must fail closed.
        if ($order.Expires -le [datetimeoffset]::UtcNow.ToUnixTimeSeconds()) { throw 'Order expired before reboot.' }
        Write-HpcOnce (Join-Path $Root "$id.reboot") @{BeforeBoot=$marker.BeforeBoot}
        Restart-Computer -Force -ErrorAction Stop
        return
    }
    Invoke-HpcOperation $Cluster $order $Root $Operations $Operations Direct $id Verify
}
