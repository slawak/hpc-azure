#requires -Version 5.1
# Dot-source on the head in native Windows PowerShell. No Azure resource or CM site dependency.
# https://learn.microsoft.com/en-us/powershell/high-performance-computing/step-3-configure-the-cluster?view=hpc19-ps
function Import-HpcHeadCommands {
    param($Cluster)
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $principal = [Security.Principal.WindowsPrincipal]::new($identity)
        if (![Environment]::Is64BitProcess -or $PSVersionTable.PSEdition -ne 'Desktop' -or
            $identity.Name -ne $Cluster.SetupUser -or
            !$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
            throw 'Use an elevated x64 Windows PowerShell session under the configured setup identity.'
        }
    } finally { $identity.Dispose() }

    $root = [Environment]::GetEnvironmentVariable('CCP_HOME','Machine')
    if (!$root -or $root -notmatch '^[a-z]:\\') { throw 'Missing local HPC installation.' }
    Import-Module (Join-Path $root 'Bin\ccppsh.dll') -Global -ErrorAction Stop
}

function Wait-HpcHeadCondition {
    param([string]$Label,[scriptblock]$Ready,[int]$Seconds=180)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        if (& $Ready) { return }
        if ($clock.Elapsed.TotalSeconds -ge $Seconds) { throw "Timeout waiting for $Label." }
        Start-Sleep -Seconds 5
    } while ($true)
}

function Assert-HpcHeadRequest {
    param($Cluster,$Action,$SetupCredential,$JobCredential)
    if ($env:COMPUTERNAME -ne $Cluster.Head) { throw 'Run this action on the configured head.' }
    $expected = @($Cluster.Head) + @($Cluster.Computes)
    if ($Cluster.Name -notmatch '\A[a-z][a-z0-9-]{0,31}\z' -or
        $Cluster.NetBios -notmatch '\A[a-z][a-z0-9-]{0,14}\z' -or
        $Cluster.Computes -isnot [array] -or $expected.Count -lt 3 -or $expected.Count -gt 9 -or
        @($expected | Sort-Object -Unique).Count -ne $expected.Count) { throw 'Invalid cluster inventory.' }
    $addresses = @()
    foreach ($node in $expected) {
        if ($node -notmatch '\A[a-z][a-z0-9-]{0,14}\z') { throw 'Invalid node name.' }
        $ip = [Net.IPAddress]::Parse($Cluster.Addresses.$node)
        if ($ip.AddressFamily -ne 'InterNetwork' -or $ip.ToString() -ne $Cluster.Addresses.$node -or
            [Net.IPAddress]::IsLoopback($ip) -or $ip.ToString() -in ($addresses + '0.0.0.0')) {
            throw 'Expected a distinct IPv4 address per node.'
        }
        $addresses += $ip.ToString()
    }
    $account = '\A' + [regex]::Escape($Cluster.NetBios) + '\\[a-z0-9._-]{1,20}\z'
    if ($Cluster.SetupUser -eq $Cluster.JobUser -or $Cluster.SetupUser -notmatch $account -or
        $Cluster.JobUser -notmatch $account) { throw 'Expected two distinct domain identities.' }
    if ($Action -eq 'Configure' -and (!$SetupCredential -or
        $SetupCredential.UserName -ne $Cluster.SetupUser -or !$SetupCredential.Password.Length)) {
        throw 'Missing or wrong setup credential.'
    }
    if ($Action -in 'Job','Automatic','Multi','Sweep' -and (!$JobCredential -or
        $JobCredential.UserName -ne $Cluster.JobUser -or !$JobCredential.Password.Length)) {
        throw 'Missing or wrong job credential.'
    }
}

# Always read the entire scheduler inventory, including unsolicited members.
function Get-HpcHeadInventory {
    param($Cluster)
    $all = @($Cluster.Head) + @($Cluster.Computes)
    $nodes = @{}
    foreach ($node in (Get-HpcNode -Scheduler $Cluster.Head)) {
        $name = [string]$node.NetBiosName
        if ($name -notin $all -or $nodes.ContainsKey($name)) { throw 'Unexpected or duplicate cluster node.' }
        if ($node.IsHeadNode -ne ($name -eq $Cluster.Head)) { throw "Wrong head role for $name." }
        if ($node.ManagementIpAddress -and [string]$node.ManagementIpAddress -ne $Cluster.Addresses.$name) {
            throw "Unexpected management address for $name."
        }
        $nodes[$name] = $node
    }
    if (!$nodes.ContainsKey($Cluster.Head)) { throw 'Head missing in scheduler inventory.' }
    return $nodes
}

function Assert-HpcJobRole {
    param($Cluster,[switch]$AddIfAbsent)
    $upn = $Cluster.JobUser.Split('\')[1] + '@' + $Cluster.Domain
    $members = @(Get-HpcMember -Scheduler $Cluster.Head | Where-Object { $_.Name -in $Cluster.JobUser,$upn })
    if ($members.Count -eq 0 -and $AddIfAbsent) {
        $null = Add-HpcMember -Scheduler $Cluster.Head -Name $Cluster.JobUser -Role User
        $members = @(Get-HpcMember -Scheduler $Cluster.Head | Where-Object { $_.Name -in $Cluster.JobUser,$upn })
    }
    if ($members.Count -ne 1 -or $members[0].Role -ne 'User') {
        throw 'Expected the configured job account in the HPC User role only.'
    }
}

function Test-HpcReuseDisabled {
    param($Cluster)
    $item = Get-HpcClusterProperty -Scheduler $Cluster.Head -Parameter -Name DisableCredentialReuse
    return ($null -ne $item -and [string]$item.Value -in '1','True')
}

function Initialize-HpcHeadConfiguration {
    param($Cluster,[pscredential]$Credential)
    $head = $Cluster.Head
    $nic = @(Get-CimInstance -ClassName Win32_NetworkAdapterConfiguration |
        Where-Object { $_.IPEnabled -and $_.IPAddress -contains $Cluster.Addresses.$head })
    if ($nic.Count -ne 1 -or !$nic[0].Description) { throw 'No unique enterprise adapter.' }
    $nodes = Get-HpcHeadInventory $Cluster
    # Fresh 8364 installations report an unset topology as a terminating error.
    try { $topology = Get-HpcNetworkTopology -Scheduler $head }
    catch {
        if ($_.Exception.Message -cne 'Network topology has not been set.') { throw }
        $topology = $null
    }
    if ($topology -and $topology -ne 'Enterprise') { throw 'Refusing to replace an existing topology.' }
    $install = Get-HpcClusterProperty -Scheduler $head -InstallCredential
    $upn = $Cluster.SetupUser.Split('\')[1] + '@' + $Cluster.Domain
    if ($install -and $install.Value -and $install.Value -notin $Cluster.SetupUser,$upn) {
        throw 'Unexpected installation account. Reconcile before continuing.'
    }
    if (!$topology) {
        $null = Set-HpcNetwork -Scheduler $head -Topology Enterprise -Enterprise $nic[0].Description -EnterpriseFirewall $true
        Wait-HpcHeadCondition 'enterprise topology' { (Get-HpcNetworkTopology -Scheduler $head) -eq 'Enterprise' }
    }

    # The SQL-privileged head never accepts user jobs.
    if ($nodes[$head].NodeState -eq 'Online') {
        $null = Set-HpcNodeState -Scheduler $head -Name $head -State Offline -Async -Confirm:$false
    }
    Wait-HpcHeadCondition 'offline head' { (Get-HpcHeadInventory $Cluster)[$head].NodeState -eq 'Offline' }
    if ((Get-HpcHeadInventory $Cluster)[$head].NodeRole -ne 'None') {
        $null = Set-HpcNode -Scheduler $head -Name $head -Role None
    }
    Wait-HpcHeadCondition 'head role removal' { (Get-HpcHeadInventory $Cluster)[$head].NodeRole -eq 'None' }

    # https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/set-hpcclusterproperty?view=hpc19-ps
    if (!$install -or !$install.Value) {
        $null = Set-HpcClusterProperty -Scheduler $head -InstallCredential $Credential
        Wait-HpcHeadCondition 'installation account' {
            (Get-HpcClusterProperty -Scheduler $head -InstallCredential).Value -in $Cluster.SetupUser,$upn
        }
    }
    $naming = Get-HpcClusterProperty -Scheduler $head -NodeNamingSeries
    if (!$naming -or !$naming.Value) {
        $null = Set-HpcClusterProperty -Scheduler $head -NodeNamingSeries 'CN%03%'
    }
    if (!(Test-HpcReuseDisabled $Cluster)) {
        $null = Set-HpcClusterProperty -Scheduler $head -DisableCredentialReuse $true
        Wait-HpcHeadCondition 'disabled job credential cache' { Test-HpcReuseDisabled $Cluster }
    }
    Assert-HpcJobRole $Cluster -AddIfAbsent
}

# Some enterprise-only nodes have no management IP in HPC. In that case check
# both the full machine name from the scheduler and the single AD DNS A record.
function Test-HpcMemberInventory {
    param($Cluster,$Nodes,[ValidateSet('Discovered','Registered','Online','Offline')]$State)
    if ($Nodes.get_Count() -ne (1 + $Cluster.Computes.Count)) { return $false }
    $head = $Nodes[$Cluster.Head]
    if ($head.NodeState -ne 'Offline' -or $head.NodeRole -ne 'None') {
        throw 'Head must be offline for scheduling and without secondary roles.'
    }
    $suffix = [regex]::Escape('DC=' + ($Cluster.Domain.Split('.') -join ',DC='))
    $templatePrefix = [regex]::Escape("HPC8364-$($Cluster.Name)-")
    foreach ($name in $Cluster.Computes) {
        $node = $Nodes[$name]
        $fqdn = "$name.$($Cluster.Domain)"
        $domain = [string]$node.DomainName
        $dns = ([string]$node.FullyQualifiedDnsName).TrimEnd('.')
        # DomainName can be the short or DNS domain or the computer's AD DN.
        $dn = '\ACN=' + [regex]::Escape($name) + ',(?:(?:OU|CN)=[^,]+,)*' + $suffix + '\z'
        if (($dns -and $dns -ne $fqdn) -or
            ($domain -and $domain -notin $Cluster.NetBios,$Cluster.Domain -and $domain -notmatch $dn)) {
            throw "Unexpected AD identity for $name."
        }
        if (!$dns -and !$domain) { return $false }
        if (!$node.ManagementIpAddress) {
            if (!$dns) { return $false }
            $records = @(Resolve-DnsName -Name $fqdn -Type A -DnsOnly -ErrorAction Stop |
                Where-Object Type -eq 'A' | ForEach-Object { $_.IPAddress })
            if ($records.Count -ne 1 -or $records[0] -ne $Cluster.Addresses.$name) {
                throw "Unexpected DNS management address for $name."
            }
        }
        if ($node.NodeState -in 'Rejected','Removing','NotDeployed') { throw "Invalid state on $name." }
        if (!$node.Template) {
            if ($State -ne 'Discovered') { return $false }
            if ($node.NodeRole -notin 'None','ComputeNode' -or $node.NodeState -notin 'Unknown','Offline') {
                throw "Unsafe unassigned node $name."
            }
            continue
        }
        if ($node.Template -ne 'Default ComputeNode Template' -and
            $node.Template -notmatch ("\A" + $templatePrefix + '[0-9a-f]{32}\z')) {
            throw "Unrecognized compute template for $name."
        }
        if ($node.NodeRole -ne 'ComputeNode') {
            if ($node.NodeRole -eq 'None' -and $node.NodeState -in 'Unknown','Provisioning') { return $false }
            throw "Unexpected compute role for $name."
        }
        if ($State -eq 'Discovered') { continue }
        if ($State -eq 'Registered') {
            if ($node.NodeState -notin 'Offline','Online','Draining') { return $false }
        } elseif ($node.NodeState -ne $State) { return $false }
        if ($State -eq 'Online' -and $node.HealthState -ne 'OK') { return $false }
    }
    return $true
}

function Register-HpcMemberNodes {
    param($Cluster)
    Wait-HpcHeadCondition 'AD nodes' {
        Test-HpcMemberInventory $Cluster (Get-HpcHeadInventory $Cluster) Discovered
    }
    $nodes = Get-HpcHeadInventory $Cluster
    if (!(Test-HpcMemberInventory $Cluster $nodes Discovered)) { throw 'Registration changed.' }
    $pending = @($Cluster.Computes | Where-Object { !$nodes[$_].Template })
    if (!$pending.Count) { return }

    # No Image or WIM. Never reassign a node or reuse a pre-existing template.
    # https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/new-hpcnodetemplate?view=hpc19-ps
    $name = "HPC8364-$($Cluster.Name)-" + [guid]::NewGuid().ToString('N')
    $null = New-HpcNodeTemplate -Scheduler $Cluster.Head -Name $name -Type ComputeNode
    $templates = @(Get-HpcNodeTemplate -Scheduler $Cluster.Head -Name $name)
    if ($templates.Count -ne 1 -or $templates[0].Name -ne $name) { throw 'Missing fresh template.' }
    $nodes = Get-HpcHeadInventory $Cluster
    if (!(Test-HpcMemberInventory $Cluster $nodes Discovered)) { throw 'Registration changed.' }
    $targets = @(foreach ($id in $pending) { if (!$nodes[$id].Template) { $nodes[$id] } })
    if ($targets.Count) {
        $null = Assign-HpcNodeTemplate -Scheduler $Cluster.Head -Node $targets -Template $templates[0] -Async -Confirm:$false
    }
}

function Set-HpcMemberState {
    param($Cluster,[ValidateSet('Online','Offline')]$State)
    Wait-HpcHeadCondition 'registered compute nodes' {
        Test-HpcMemberInventory $Cluster (Get-HpcHeadInventory $Cluster) Registered
    } -Seconds 600
    $nodes = Get-HpcHeadInventory $Cluster
    if (!(Test-HpcMemberInventory $Cluster $nodes Registered)) { throw 'Registration changed.' }
    if ($State -eq 'Online' -and @($nodes.get_Values() | Where-Object NodeState -eq 'Draining').Count) {
        throw 'Wait for every compute node to finish draining before resuming.'
    }
    foreach ($name in $Cluster.Computes) {
        if ($nodes[$name].NodeState -in $State,'Draining') { continue }
        # https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/set-hpcnodestate?view=hpc19-ps
        $null = Set-HpcNodeState -Scheduler $Cluster.Head -Name $name -State $State -Async -Confirm:$false
    }
    Wait-HpcHeadCondition "all compute nodes $State" {
        Test-HpcMemberInventory $Cluster (Get-HpcHeadInventory $Cluster) $State
    } -Seconds 600
}

function Confirm-HpcTaskRows {
    param($Cluster,$Tasks,[int]$Count,[string]$Target)
    if ($Tasks.Count -ne $Count) { throw 'Unexpected task count.' }
    $seen = @{}
    $hosts = @{}
    foreach ($task in $Tasks) {
        $lines = @(([string]$task.Output).Trim() -split '\r?\n')
        $expected = if ($Target) { 2 } else { 4 }
        if ($task.State -ne 'Finished' -or [string]$task.ExitCode -cne '0' -or
            $lines.Count -ne $expected -or $lines[0] -notin $Cluster.Computes -or
            $lines[1] -ne $Cluster.JobUser -or ([string]$task.AllocatedNodes).Trim() -ne $lines[0] -or
            ($Target -and $lines[0] -ne $Target)) { throw 'Invalid task completion, identity or placement.' }
        $index = $null
        $value = $null
        if (!$Target) {
            if ($lines[2] -notmatch '\A[1-9][0-9]?\z') { throw 'Invalid input.' }
            $index = [int]$lines[2]
            if ($index -gt $Count -or $seen[$index] -or $lines[3] -ne [string]($index*$index)) {
                throw 'Invalid calculation or duplicate input.'
            }
            $seen[$index] = $true
            $value = [int]$lines[3]
        }
        $hosts[$lines[0]] = $true
        [pscustomobject]@{
            Node=$lines[0]; ExitCode=[int]$task.ExitCode; Identity=$lines[1]; Input=$index; Result=$value
        }
    }
    if ($Count -gt 1 -and $hosts.get_Count() -lt 2) { throw 'Work did not span two or more compute nodes.' }
}

# https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/add-hpctask?view=hpc19-ps
# https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/submit-hpcjob?view=hpc19-ps
function Invoke-HpcWorkProbe {
    param($Cluster,[pscredential]$Credential,$Mode,[string]$Target,[int]$TimeoutSeconds=320,[hashtable]$Ids=@{})
    $head = $Cluster.Head
    if (!(Test-HpcMemberInventory $Cluster (Get-HpcHeadInventory $Cluster) Online)) { throw 'Cluster not ready.' }
    foreach ($service in 'HpcScheduler','HpcManagement') {
        if ((Get-Service $service).Status -ne 'Running') { throw 'Head service stopped.' }
    }
    $count = @{ Job=1; Automatic=1; Multi=8; Sweep=32 }[$Mode]
    if ($Mode -eq 'Job') {
        if ($Target -notin $Cluster.Computes) { throw 'Unexpected test target.' }
        $job = New-HpcJob -Scheduler $head -Name "HPC-test-$Target" -RequestedNodes $Target -NumNodes '1' -RunTime '0:2:0'
        $command = 'cmd.exe /d /c "hostname.exe && whoami.exe"'
        $null = Add-HpcTask -Scheduler $head -Job $job -RequiredNodes $Target -CommandLine $command
    } else {
        $size = if ($count -eq 1) { '1' } else { '2' }
        $job = New-HpcJob -Scheduler $head -Name "HPC-test-$Mode" -NumNodes $size -RunTime '0:5:0'
        $command = 'powershell.exe -NoLogo -NoProfile -NonInteractive -Command "$i=INDEX; hostname.exe; whoami.exe; $i; [math]::Pow($i,2)"'
        if ($Mode -eq 'Sweep') {
            $null = Add-HpcTask -Scheduler $head -Job $job -NumNodes '1' -Parametric -Start 1 -End $count -Increment 1 -CommandLine ($command.Replace('INDEX','*'))
        } else {
            foreach ($i in 1..$count) {
                $null = Add-HpcTask -Scheduler $head -Job $job -NumNodes '1' -CommandLine ($command.Replace('INDEX',[string]$i))
            }
        }
    }
    $null = Submit-HpcJob -Scheduler $head -Job $job -Credential $Credential
    if ([string]$job.Id -notmatch '\A[1-9][0-9]*\z') { throw 'Missing positive HPC job ID.' }
    $id = [int]$job.Id
    if ($Ids.ContainsKey($id)) { throw 'Duplicate probe job ID.' }
    $Ids[$id] = $true
    try {
        Wait-HpcHeadCondition "test job $id" {
            (Get-HpcJob -Scheduler $head -Id $id).State -in 'Finished','Failed','Canceled'
        } -Seconds $TimeoutSeconds
    } catch {
        # Only the just-submitted test job. Drain never stops existing work.
        $null = Stop-HpcJob -Scheduler $head -Id $id -Confirm:$false -ErrorAction SilentlyContinue
        throw
    }
    $finished = Get-HpcJob -Scheduler $head -Id $id
    $upn = $Cluster.JobUser.Split('\')[1] + '@' + $Cluster.Domain
    if ($finished.Id -ne $id -or $finished.State -ne 'Finished' -or
        $finished.RunAsUser -notin $Cluster.JobUser,$upn) { throw "Unexpected state or account for job $id." }
    $tasks = @(Get-HpcTask -Scheduler $head -JobId $id)
    # HPC may return one additional parent with no process output.
    if ($Mode -eq 'Sweep' -and $tasks.Count -eq ($count+1)) {
        $tasks = @($tasks | Where-Object { [string]$_.Output -match '\S' })
    }
    $rows = @(Confirm-HpcTaskRows $Cluster $tasks $count $Target)
    [pscustomobject]@{ Id=$id; Tasks=$rows }
}

function Invoke-HpcClusterAction {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Configure','Join','Drain','Resume','Job','Automatic','Multi','Sweep')][string]$Action,
        [Parameter(Mandatory)]$Cluster,
        [pscredential]$SetupCredential,
        [pscredential]$JobCredential
    )
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    Assert-HpcHeadRequest $Cluster $Action $SetupCredential $JobCredential
    Import-HpcHeadCommands $Cluster
    Wait-HpcHeadCondition 'HPC management service' {
        try {
            $null = Get-HpcClusterRegistry -Scheduler $Cluster.Head -ErrorAction Stop
            return $true
        } catch { return $false }
    }

    $jobs = @()
    switch ($Action) {
        Configure { Initialize-HpcHeadConfiguration $Cluster $SetupCredential }
        Join {
            Register-HpcMemberNodes $Cluster
            Set-HpcMemberState $Cluster Online
        }
        Drain  { Set-HpcMemberState $Cluster Offline }
        Resume { Set-HpcMemberState $Cluster Online }
        default {
            Assert-HpcJobRole $Cluster
            if (!(Test-HpcReuseDisabled $Cluster)) { throw 'Job credential cache enabled.' }
            if ($Action -eq 'Job') {
                $ids = @{}
                $jobs = @(foreach ($name in $Cluster.Computes) {
                    Invoke-HpcWorkProbe $Cluster $JobCredential $Action -Target $name -TimeoutSeconds 180 -Ids $ids
                })
            } else {
                $jobs = @(Invoke-HpcWorkProbe $Cluster $JobCredential $Action)
            }
        }
    }
    [pscustomobject]@{ Action=$Action; Head=$Cluster.Head; Jobs=$jobs }
}
