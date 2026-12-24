# Windows PowerShell, x64, SYSTEM. No remote administration, Azure or server worker.
function Assert-HpcClientNetwork {
    param($Profile)
    Assert-HpcClientTrust $Profile
    $ips = @(Get-NetIPAddress -AddressFamily IPv4 -AddressState Preferred -ErrorAction Stop)
    if (@($ips | Where-Object IPAddress -eq $Profile.ClientAddress).Count -ne 1) {
        throw 'ClientAddressMismatch'
    }
    $rules = @(Get-NetFirewallProfile -PolicyStore ActiveStore -ErrorAction Stop)
    if ($rules.Count -ne 3 -or (($rules.Name | Sort-Object) -join ',') -ne 'Domain,Private,Public' -or
        @($rules | Where-Object {
        $_.Enabled -ne 'True' -or @($_.DisabledInterfaceAliases | Where-Object { $_ -and $_ -ne 'NotConfigured' }).Count
    }).Count) { throw 'ClientFirewall' }

    if (Get-NetTCPConnection -State Listen -ErrorAction Stop | Where-Object {
        $_.LocalPort -in 5800,5801,5802,5969,5999,9093
    }) { throw 'ClientListener' }

    # Validate exactly the configured SQL endpoint. A DNS failure or offline
    # listener is not proof of isolation. Corroborate with an HN connectivity test.
    Assert-HpcClientDns $Profile.SqlServer $Profile.SqlAddress
    Assert-HpcClientSqlTimeout $Profile.SqlAddress $Profile.SqlPort
}

function Assert-HpcClientSqlTimeout([string]$Address,[int]$Port) {
    $tcp = [Net.Sockets.TcpClient]::new()
    try {
        $op = $tcp.BeginConnect([ipaddress]::Parse($Address),$Port,$null,$null)
        if (!$op.AsyncWaitHandle.WaitOne(5000)) { return }
        try { $tcp.EndConnect($op) }
        catch [Net.Sockets.SocketException] {
            if ($_.Exception.SocketErrorCode -eq 'TimedOut') { return }
            throw 'ClientSqlInconclusive'
        }
        throw 'ClientSqlReachable'
    } finally { $tcp.Dispose() }
}

# Execute and Verify share one immutable intent. Never let a new task sequence
# adopt an unfinished deployment, or a stale TS variable suppress the native reboot.
function Invoke-HpcClientPhase {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Profile,
        [Parameter(Mandatory)][string]$Revision,
        [Parameter(Mandatory)][string]$StateRoot,
        [Parameter(Mandatory)][string]$MediaPath,
        [Parameter(Mandatory)][ValidateSet('Execute','Verify')][string]$Phase,
        [Parameter(Mandatory)][string]$SequenceId,
        [Parameter(Mandatory)][string]$DeploymentId,
        [string]$RebootFlag
    )
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    Assert-HpcClientProfile $Profile
    if ($Revision -cnotmatch '\A[a-f0-9]{64}\z' -or $SequenceId -cnotmatch '\A[A-Z0-9]{8}\z' -or
        $DeploymentId -cnotmatch '\A[A-Z0-9]{8}\z' -or $SequenceId.Substring(0,3) -cne $DeploymentId.Substring(0,3) -or
        $env:COMPUTERNAME -ine $Profile.Client) { throw 'WrongClientAssignment' }
    $intent = Join-Path $StateRoot 'execute.json'
    $result = Join-Path $StateRoot 'accepted.json'
    if ([IO.File]::Exists($result)) { throw 'ClientAlreadyAccepted' }
    $binding = [ordered]@{
        Node=$Profile.Client; Cluster=$Profile.Name; Revision=$Revision
        SequenceId=$SequenceId; DeploymentId=$DeploymentId
    }
    Assert-HpcClientReady -AfterRestart:($Phase -eq 'Verify' -and $RebootFlag -ceq 'Yes')
    Assert-HpcClientMachine $Profile
    if (!(Test-ComputerSecureChannel -ErrorAction Stop)) { throw 'DomainChannelTimeout' }
    Assert-HpcClientNetwork $Profile
    $boot = Get-HpcClientBoot
    if ($Phase -eq 'Execute') {
        if ([IO.File]::Exists((Join-Path $StateRoot 'client-install.json'))) { throw 'ReviewClientState' }
        $binding.BeforeBoot = $boot
        Write-HpcOnce $intent $binding
        $install = Invoke-HpcClientInstall -Profile $Profile -MediaPath $MediaPath -StateRoot $StateRoot -Revision $Revision
        if ($install.Reused -or $install.Boot -ne $boot -or $install.Code -notin 0,3010) { throw 'ReviewClientState' }
        if ($install.Code -eq 3010) { return 'Yes' }
        return 'No'
    }

    $prior = Read-HpcJson $intent
    foreach ($key in $binding.Keys) {
        if ($prior.$key -isnot [string] -or $prior.$key -cne $binding[$key]) { throw 'WrongClientAssignment' }
    }
    $install = Read-HpcClientInstall -Profile $Profile -StateRoot $StateRoot -Revision $Revision
    if (($prior.BeforeBoot -isnot [long] -and $prior.BeforeBoot -isnot [int]) -or
        $prior.BeforeBoot -ne $install.Boot -or
        ($install.Code -eq 3010 -and ($RebootFlag -cne 'Yes' -or $boot -le $install.Boot)) -or
        ($install.Code -eq 0 -and ($RebootFlag -cne 'No' -or $boot -ne $install.Boot))) {
        throw 'ClientBootMismatch'
    }
    Assert-HpcClientInstalled -Profile $Profile
    if ((Get-HpcClientBoot) -ne $boot) { throw 'ClientBootMismatch' }
    $binding.BeforeBoot = $install.Boot
    $binding.Boot = $boot
    $binding.Code = $install.Code
    $binding.Build = '6.3.8364.0'
    $binding.Validation = 2
    $binding.SqlProbe = 'Timeout'
    $binding.VerifiedUtc = [datetime]::UtcNow.ToString('o')
    Write-HpcOnce $result $binding
}
