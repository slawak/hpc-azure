# Windows PowerShell 5.1 as HPCLAB\hpcsetup on HN01. See research/domain-cluster.md.
# https://learn.microsoft.com/en-us/powershell/high-performance-computing/step-3-configure-the-cluster?view=hpc19-ps
function Import-LabHpcCommands {
    $root = [Environment]::GetEnvironmentVariable('CCP_HOME', 'Machine')
    if (-not $root) { throw 'Missing HPC installation path.' }
    $dll = Join-Path $root 'Bin\ccppsh.dll'
    Import-Module $dll -Global -ErrorAction Stop
}

function Wait-LabHpc {
    param([string]$For, [scriptblock]$Ready, [int]$Seconds = 180)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        if (& $Ready) { return }
        if ($clock.Elapsed.TotalSeconds -ge $Seconds) { throw "Timeout waiting for $For." }
        Start-Sleep -Seconds 5
    } while ($true)
}

# In 8364 the public HpcNode properties are NetBiosName, NodeRole and NodeState.
# Query the whole inventory. Name filters could conceal an unsolicited fourth member.
function Get-LabInventory {
    param($Config)
    $nodes = @{}
    foreach ($node in (Get-HpcNode -Scheduler HN01)) {
        $name = [string]$node.NetBiosName
        if ($name -notin 'HN01','CN01','CN02' -or $nodes.ContainsKey($name)) {
            throw 'Unexpected or duplicate cluster node.'
        }
        if ($node.IsHeadNode -ne ($name -eq 'HN01')) { throw "Wrong head role for $name." }
        $address = [string]$node.ManagementIpAddress
        if ($address -and $address -ne $Config.private_ips.$name) {
            throw "Unexpected management address for $name."
        }
        $nodes[$name] = $node
    }
    return $nodes
}

function Assert-LabJobMember {
    param([switch]$AddIfAbsent)
    $account = 'HPCLAB\hpcjob'
    $members = @(Get-HpcMember -Scheduler HN01 | Where-Object { $_.Name -in $account,'hpcjob@hpc.test' })
    if ($members.Count -eq 0 -and $AddIfAbsent) {
        # https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/add-hpcmember?view=hpc19-ps
        $null = Add-HpcMember -Scheduler HN01 -Name $account -Role User
        $members = @(Get-HpcMember -Scheduler HN01 | Where-Object { $_.Name -in $account,'hpcjob@hpc.test' })
    }
    if ($members.Count -ne 1 -or $members[0].Role -ne 'User') {
        throw 'Expected hpcjob in the HPC User role only.'
    }
}

function Test-LabJobCacheDisabled {
    # https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/set-hpcclusterproperty?view=hpc19-ps#-disablecredentialreuse
    $item = Get-HpcClusterProperty -Scheduler HN01 -Parameter -Name DisableCredentialReuse
    return ($null -ne $item -and [string]$item.Value -in '1','True')
}

function Initialize-LabHead {
    param($Config, $Secrets)
    # Pin the enterprise NIC to Terraform's address, not the first DHCP adapter.
    # https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/set-hpcnetwork?view=hpc19-ps
    $nic = @(Get-CimInstance -ClassName Win32_NetworkAdapterConfiguration |
        Where-Object { $_.IPEnabled -and $_.IPAddress -contains $Config.private_ips.HN01 })
    if ($nic.Count -ne 1) { throw 'Expected exactly one head NIC matching Terraform.' }
    $nodes = Get-LabInventory $Config
    if (-not $nodes.ContainsKey('HN01')) { throw 'Missing head in HPC inventory.' }
    # A fresh 8364 head reports the unset topology as a terminating error.
    try { $topology = Get-HpcNetworkTopology -Scheduler HN01 }
    catch {
        if ($_.Exception.Message -cne 'Network topology has not been set.') { throw }
        $topology = $null
    }
    if ($topology -ne 'Enterprise') {
        $null = Set-HpcNetwork -Scheduler HN01 -Topology Enterprise -Enterprise $nic[0].Description -EnterpriseFirewall $true
        Wait-LabHpc 'enterprise topology' { (Get-HpcNetworkTopology -Scheduler HN01) -eq 'Enterprise' }
    }

    # Never schedule user work on the SQL-privileged VM.
    # https://learn.microsoft.com/en-us/powershell/high-performance-computing/understanding-node-roles-in-microsoft-hpc-pack?view=hpc19-ps
    if ($nodes.HN01.NodeState -eq 'Online') {
        $null = Set-HpcNodeState -Scheduler HN01 -Name HN01 -State Offline -Async -Confirm:$false
    }
    Wait-LabHpc 'offline head' { (Get-LabInventory $Config).HN01.NodeState -eq 'Offline' }
    if ((Get-LabInventory $Config).HN01.NodeRole -ne 'None') {
        $null = Set-HpcNode -Scheduler HN01 -Name HN01 -Role None
    }
    Wait-LabHpc 'head role removal' { (Get-LabInventory $Config).HN01.NodeRole -eq 'None' }

    # All computer accounts already exist. Never give HPC the DC or join credentials.
    # https://github.com/Azure/hpcpack-template/blob/dea762e0b8150a2fcf9788a8226a48e74f9cd366/SharedResources/Src/InstallPrimaryHeadNode/xHpcPack/DSCResources/MSFT_xHpcClusterInit/MSFT_xHpcClusterInit.psm1#L291-L313
    # https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/set-hpcclusterproperty?view=hpc19-ps
    # Get-HpcClusterProperty yields HpcVariable objects even for an empty value.
    $install = Get-HpcClusterProperty -Scheduler HN01 -InstallCredential
    if (-not $install -or $install.Value -notin 'HPCLAB\hpcsetup','hpcsetup@hpc.test') {
        $password = $Secrets.admin_password
        $cred = [pscredential]::new('HPCLAB\hpcsetup', $password)
        $null = Set-HpcClusterProperty -Scheduler HN01 -InstallCredential $cred
    }
    $naming = Get-HpcClusterProperty -Scheduler HN01 -NodeNamingSeries
    if (-not $naming -or -not $naming.Value) {
        $null = Set-HpcClusterProperty -Scheduler HN01 -NodeNamingSeries 'CN%03%'
    }
    if (-not (Test-LabJobCacheDisabled)) {
        $null = Set-HpcClusterProperty -Scheduler HN01 -DisableCredentialReuse $true
        Wait-LabHpc 'disabled job credential cache' { Test-LabJobCacheDisabled }
    }
    Assert-LabJobMember -AddIfAbsent
}

# Check the complete inventory before assigning anything. An unassigned AD node can
# initially be Unknown. A previously assigned node must never be given a new template.
function Test-LabComputeInventory {
    param($Config, $Nodes, [switch]$AllowUnassigned)
    if ($Nodes.Count -ne 3) { return $false }
    if ($Nodes.HN01.NodeState -ne 'Offline' -or $Nodes.HN01.NodeRole -ne 'None') {
        throw 'Head must be offline for scheduling and without secondary roles.'
    }
    $prefix = [regex]::Escape("HPC8364-AD-$($Config.lab_id)-")
    foreach ($name in 'CN01','CN02') {
        $node = $Nodes[$name]
        if ($node.NodeState -in 'Rejected','Removing','NotDeployed') { throw "Invalid state on $name." }
        $fqdn = [string]$node.FullyQualifiedDnsName
        $domain = [string]$node.DomainName
        if (($fqdn -and $fqdn.TrimEnd('.') -ne "$name.hpc.test") -or
            ($domain -and $domain -notin 'HPCLAB','hpc.test',"CN=$name,OU=HPC,DC=hpc,DC=test")) {
            throw "Unexpected AD identity on $name."
        }
        if (!$fqdn -and !$domain) { return $false }
        # Enterprise-only 8364 nodes can have no management network address.
        # Require the scheduler FQDN and independently verify its sole A record.
        if (!$node.ManagementIpAddress) {
            if (!$fqdn) { return $false }
            $addresses = @(Resolve-DnsName -Name "$name.hpc.test" -Type A -DnsOnly -ErrorAction Stop |
                Where-Object { $_.Type -eq 'A' } | ForEach-Object { $_.IPAddress })
            if ($addresses.Count -ne 1 -or $addresses[0] -ne $Config.private_ips.$name) {
                throw "Unexpected DNS management address for $name."
            }
        }
        if (!$node.Template) {
            if (!$AllowUnassigned) { return $false }
            if ($node.NodeRole -notin 'None','ComputeNode') { throw "Unexpected role on unassigned $name." }
            if ($node.NodeState -notin 'Unknown','Offline') { return $false }
        } elseif ($node.Template -ne 'Default ComputeNode Template' -and
                  $node.Template -notmatch "^$prefix[0-9a-f]{32}$") {
            throw "Unexpected compute role or template for $name."
        } elseif ($node.NodeRole -ne 'ComputeNode') {
            if ($node.NodeRole -eq 'None' -and $node.NodeState -in 'Unknown','Provisioning') { return $false }
            throw "Unexpected compute role or template for $name."
        }
    }
    return $true
}

function Register-LabComputeNode {
    param($Config)
    Wait-LabHpc 'expected AD nodes' {
        Test-LabComputeInventory -Config $Config -Nodes (Get-LabInventory $Config) -AllowUnassigned
    }
    $inventory = Get-LabInventory $Config
    if (!(Test-LabComputeInventory $Config $inventory -AllowUnassigned)) { throw 'Registration changed.' }
    $pending = @('CN01','CN02' | Where-Object { !$inventory[$_].Template })
    if (!$pending.Count) { return }

    # Use a fresh NoImage template. Never run tasks from a template found by a
    # predictable name, nor reapply an existing binding (equivalent to rebuild).
    # https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/new-hpcnodetemplate?view=hpc19-ps
    $name = "HPC8364-AD-$($Config.lab_id)-" + [guid]::NewGuid().ToString('N')
    $null = New-HpcNodeTemplate -Scheduler HN01 -Name $name -Type ComputeNode
    $templates = @(Get-HpcNodeTemplate -Scheduler HN01 -Name $name)
    if ($templates.Count -ne 1 -or $templates[0].Name -ne $name) { throw 'Cannot identify fresh template.' }

    # https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/assign-hpcnodetemplate?view=hpc19-ps
    $inventory = Get-LabInventory $Config
    if (!(Test-LabComputeInventory $Config $inventory -AllowUnassigned)) { throw 'Registration changed.' }
    $targets = @(foreach ($id in $pending) {
        if (!$inventory[$id].Template) { $inventory[$id] }
    })
    if ($targets.Count) {
        $null = Assign-HpcNodeTemplate -Scheduler HN01 -Node $targets -Template $templates[0] -Async -Confirm:$false
    }
}

function Test-LabMembers {
    param($Config, [ValidateSet('Registered','Online','Offline')]$State, $Nodes = (Get-LabInventory $Config))
    if (!(Test-LabComputeInventory $Config $Nodes)) { return $false }
    foreach ($name in 'CN01','CN02') {
        $node = $nodes[$name]
        if ($State -eq 'Registered') {
            if ($node.NodeState -notin 'Offline','Online','Draining') { return $false }
        } elseif ($node.NodeState -ne $State) { return $false }
        if ($State -eq 'Online' -and $node.HealthState -ne 'OK') { return $false }
    }
    return $true
}

function Set-LabComputeState {
    param($Config, [ValidateSet('Online','Offline')]$State)
    Wait-LabHpc 'registration of CN01 and CN02' { Test-LabMembers $Config Registered } -Seconds 600
    $nodes = Get-LabInventory $Config
    if (-not (Test-LabMembers $Config Registered $nodes)) { throw 'Registration changed.' }
    if ($State -eq 'Online' -and 'Draining' -in $nodes.CN01.NodeState,$nodes.CN02.NodeState) {
        throw 'Wait for both nodes to finish draining before resuming.'
    }
    foreach ($name in 'CN01','CN02') {
        # A retry after partial Resume may encounter all three states.
        if ($nodes[$name].NodeState -in $State,'Draining') { continue }
        # Async plus a bounded poll avoids waiting indefinitely on an active task.
        # https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/set-hpcnodestate?view=hpc19-ps
        $null = Set-HpcNodeState -Scheduler HN01 -Name $name -State $State -Async -Confirm:$false
    }
    Wait-LabHpc "both compute nodes $State" { Test-LabMembers $Config $State }
}

function Invoke-LabHostnameJob {
    param([ValidateSet('CN01','CN02')]$Target, [pscredential]$Credential, [int]$TimeoutSeconds = 180)
    # https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/add-hpctask?view=hpc19-ps
    # https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/submit-hpcjob?view=hpc19-ps
    $job = New-HpcJob -Scheduler HN01 -Name "lab-hostname-$Target" -RequestedNodes $Target -NumNodes '1' -RunTime '0:2:0'
    # Verify both placement and the process token. Scheduler RunAsUser alone cannot establish the latter.
    # https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/whoami
    $probe = 'cmd.exe /d /c "hostname.exe && whoami.exe"'
    $null = Add-HpcTask -Scheduler HN01 -Job $job -RequiredNodes $Target -CommandLine $probe
    $null = Submit-HpcJob -Scheduler HN01 -Job $job -Credential $Credential
    $jobId = [int]$job.Id
    if ($jobId -le 0) { throw 'No HPC job ID was returned.' }
    try {
        Wait-LabHpc "job $jobId on $Target" -Seconds $TimeoutSeconds -Ready {
            $current = Get-HpcJob -Scheduler HN01 -Id $jobId
            $current.State -in 'Finished','Failed','Canceled'
        }
    } catch {
        # Stop just this lab probe. Never cancel existing jobs during Drain.
        $null = Stop-HpcJob -Scheduler HN01 -Id $jobId -Confirm:$false -ErrorAction SilentlyContinue
        throw
    }
    $finished = Get-HpcJob -Scheduler HN01 -Id $jobId
    if ($finished.State -ne 'Finished') { throw "Job $jobId ended in $($finished.State)." }
    if ($finished.RunAsUser -notin 'HPCLAB\hpcjob','hpcjob@hpc.test') {
        throw "Unexpected execution account for job $jobId."
    }
    $tasks = @(Get-HpcTask -Scheduler HN01 -JobId $jobId)
    if ($tasks.Count -ne 1) { throw "Expected one task for job $jobId." }
    $task = $tasks[0]
    $output = ([string]$task.Output).Trim() -split '\r?\n'
    if ($output.Count -ne 2 -or $output[1].Trim() -ne 'HPCLAB\hpcjob') {
        throw "Unexpected Windows task identity for job $jobId."
    }
    $actual = $output[0].Trim()
    if ($task.State -ne 'Finished' -or $null -eq $task.ExitCode -or $task.ExitCode -ne 0 -or
        $actual -ne $Target -or ([string]$task.AllocatedNodes).Trim() -ne $Target) {
        throw "Task, exit code or host mismatch for job $jobId on $Target."
    }
    [pscustomobject]@{
        job_id = $jobId; target = $Target; hostname = $actual; state = [string]$finished.State
        exit_code = $task.ExitCode; allocated_nodes = $Target; identity = $output[1].Trim()
    }
}

# The scheduler selects hosts. Only the resource count is supplied.
function Invoke-LabScheduledWork {
    param($Config, [pscredential]$Credential, [ValidateSet('Automatic','Multi','Sweep')]$Mode)
    $inventory = Get-LabInventory $Config
    if (!(Test-LabMembers $Config Online $inventory)) { throw 'Cluster not ready to run jobs.' }
    $services = @{}
    foreach ($name in 'HpcScheduler','HpcManagement') {
        $services[$name] = [string](Get-Service $name).Status
        if ($services[$name] -ne 'Running') { throw 'Head service stopped.' }
    }
    $count = @{ Automatic=1; Multi=8; Sweep=32 }[$Mode]
    $size = if ($count -eq 1) { '1' } else { '2' }
    $job = New-HpcJob -Scheduler HN01 -Name "lab-$Mode" -NumNodes $size -RunTime '0:5:0'
    # Only the parameter placeholder is an asterisk. Each task returns its own input and square.
    $probe = 'powershell.exe -NoLogo -NoProfile -NonInteractive -Command "$i=INDEX; hostname.exe; whoami.exe; $i; [math]::Pow($i,2)"'
    if ($Mode -eq 'Sweep') {
        $null = Add-HpcTask -Scheduler HN01 -Job $job -NumNodes '1' -Parametric -Start 1 -End $count -Increment 1 -CommandLine ($probe.Replace('INDEX','*'))
    } else {
        foreach ($index in 1..$count) {
            $null = Add-HpcTask -Scheduler HN01 -Job $job -NumNodes '1' -CommandLine ($probe.Replace('INDEX',[string]$index))
        }
    }
    $null = Submit-HpcJob -Scheduler HN01 -Job $job -Credential $Credential
    $jobId = [int]$job.Id
    if ($jobId -le 0) { throw 'Missing job ID.' }
    try {
        Wait-LabHpc "scheduled job $jobId" {
            (Get-HpcJob -Scheduler HN01 -Id $jobId).State -in 'Finished','Failed','Canceled'
        } -Seconds 320
    } catch {
        $null = Stop-HpcJob -Scheduler HN01 -Id $jobId -Confirm:$false -ErrorAction SilentlyContinue
        throw
    }
    $finished = Get-HpcJob -Scheduler HN01 -Id $jobId
    if ($finished.State -ne 'Finished' -or $finished.RunAsUser -notin 'HPCLAB\hpcjob','hpcjob@hpc.test') {
        throw 'Scheduled job did not finish under the job account.'
    }
    $tasks = @(Get-HpcTask -Scheduler HN01 -JobId $jobId)
    # Get-HpcTask also returns the parent of a parametric sweep.
    if ($Mode -eq 'Sweep' -and $tasks.Count -eq ($count+1)) {
        $tasks = @($tasks | Where-Object { [string]$_.Output -match '\S' })
    }
    $rows = @(Confirm-LabScheduledTasks $tasks $count)
    [pscustomobject]@{
        mode=$Mode; job_id=$jobId; state=[string]$finished.State; identity='HPCLAB\hpcjob'
        scheduler=$env:COMPUTERNAME; services=$services; head_role=[string]$inventory.HN01.NodeRole
        head_state=[string]$inventory.HN01.NodeState; results=$rows
        computes=@(foreach ($n in 'CN01','CN02') {
            @{name=$n; state=[string]$inventory[$n].NodeState; health=[string]$inventory[$n].HealthState}
        })
    }
}

function Confirm-LabScheduledTasks {
    param($Tasks,[int]$Count)
    if ($Tasks.Count -ne $Count) { throw 'Unexpected task count.' }
    $seen = @{}
    $hosts = @{}
    foreach ($task in $Tasks) {
        $lines = ([string]$task.Output).Trim() -split '\r?\n'
        if ($task.State -ne 'Finished' -or $null -eq $task.ExitCode -or $task.ExitCode -ne 0 -or
            $lines.Count -ne 4 -or $lines[0] -notin 'CN01','CN02' -or $lines[1] -ne 'HPCLAB\hpcjob' -or
            ([string]$task.AllocatedNodes).Trim() -ne $lines[0] -or $lines[2] -notmatch '^[1-9][0-9]?$') {
            throw 'Invalid task completion, identity or placement.'
        }
        $i = [int]$lines[2]
        if ($i -gt $Count -or $seen[$i] -or $lines[3] -ne [string]($i*$i)) { throw 'Invalid calculation or duplicate input.' }
        $seen[$i] = $true
        $hosts[$lines[0]] = $true
        [pscustomobject]@{input=$i; square=[int]$lines[3]; node=$lines[0]; exit=$task.ExitCode}
    }
    if ($Count -gt 1 -and $hosts.Count -ne 2) { throw 'Work did not span both compute nodes.' }
}

function Invoke-LabCluster {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Configure','Join','Job','Drain','Resume')][string]$Action,
        [Parameter(Mandatory)]$Config,
        $Secrets
    )
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    if ($env:COMPUTERNAME -ne 'HN01') { throw 'Cluster management only runs on HN01.' }
    Import-LabHpcCommands
    Wait-LabHpc 'HPC management service' {
        try {
            $null = Get-HpcClusterRegistry -Scheduler HN01 -ErrorAction Stop
            return $true
        } catch { return $false }
    }
    switch ($Action) {
        'Configure' { Initialize-LabHead $Config $Secrets }
        'Join'      {
            Register-LabComputeNode $Config
            Set-LabComputeState $Config Online
        }
        'Drain'     { Set-LabComputeState $Config Offline }
        'Resume'    { Set-LabComputeState $Config Online }
        'Job' {
            Assert-LabJobMember
            if (-not (Test-LabJobCacheDisabled)) { throw 'Job credential cache enabled.' }
            $password = $Secrets.job_password
            $cred = [pscredential]::new('HPCLAB\hpcjob', $password)
            if ($Config.PSObject.Properties['workload']) {
                return Invoke-LabScheduledWork $Config $cred $Config.workload
            }
            $results = foreach ($target in 'CN01','CN02') {
                if (-not (Test-LabMembers $Config Online)) { throw 'Cluster not ready to run jobs.' }
                Invoke-LabHostnameJob -Target $target -Credential $cred
            }
            if ($results[0].job_id -eq $results[1].job_id) { throw 'Duplicate probe job ID.' }
            return [pscustomobject]@{ action = $Action; jobs = @($results) }
        }
    }
    return [pscustomobject]@{ action = $Action; head = 'HN01' }
}
