# Windows PowerShell 5.1, local administrator on HN01. See research/nondomain.md.
# Azure's test-only, domainless topology:
# https://github.com/Azure/hpcpack-template/blob/dea762e0b8150a2fcf9788a8226a48e74f9cd366/Bicep/new-1hn-wincn-no-ad.bicep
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
    $localName = 'HN01\hpcjob'
    $members = @(Get-HpcMember -Scheduler HN01 | Where-Object { $_.Name -in $localName,'hpcjob' })
    if ($members.Count -eq 0 -and $AddIfAbsent) {
        # https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/add-hpcmember?view=hpc19-ps
        $null = Add-HpcMember -Scheduler HN01 -Name $localName -Role User
        $members = @(Get-HpcMember -Scheduler HN01 | Where-Object { $_.Name -in $localName,'hpcjob' })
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
    if ((Get-HpcNetworkTopology -Scheduler HN01) -ne 'Enterprise') {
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

    # The reference template passes the local VM admin as a PSCredential.
    # https://learn.microsoft.com/en-us/powershell/module/hpcpack2019/set-hpcclusterproperty?view=hpc19-ps
    # Get-HpcClusterProperty yields HpcVariable objects even for an empty value.
    $install = Get-HpcClusterProperty -Scheduler HN01 -InstallCredential
    if (-not $install -or -not $install.Value) {
        $password = ConvertTo-SecureString $Secrets.admin_password -AsPlainText -Force
        $cred = [pscredential]::new($Config.admin_user, $password)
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

# Non-domain nodes receive their built-in template automatically. No reimage,
# domain template assignment or synthetic registration of unknown nodes.
# https://learn.microsoft.com/en-us/powershell/high-performance-computing/step-3-configure-the-cluster?view=hpc19-ps
function Test-LabMembers {
    param($Config, [ValidateSet('Registered','Online','Offline')]$State, $Nodes = (Get-LabInventory $Config))
    if ($nodes.Count -ne 3) { return $false }
    if ($nodes.HN01.NodeState -ne 'Offline' -or $nodes.HN01.NodeRole -ne 'None') {
        throw 'Head must be offline for scheduling and without secondary roles.'
    }
    foreach ($name in 'CN01','CN02') {
        $node = $nodes[$name]
        if (-not $node.ManagementIpAddress -or -not $node.Template) { return $false }
        $roles = @([string]$node.NodeRole -split ',\s*')
        if ($node.Template -ne 'NonDomain ComputeNode Template' -or
            @($roles | Where-Object { $_ -notin 'ComputeNode','NonDomainComputeNode' }).Count -gt 0) {
            throw "Unexpected compute role or template for $name."
        }
        if ($node.NodeState -eq 'Rejected') { throw "$name rejected by HPC." }
        if ($State -eq 'Registered') {
            if ($node.NodeState -notin 'Offline','Online','Draining') { return $false }
        } elseif ($node.NodeState -ne $State) { return $false }
        if ($State -eq 'Online' -and $node.HealthState -ne 'OK') { return $false }
    }
    return $true
}

function Set-LabComputeState {
    param($Config, [ValidateSet('Online','Offline')]$State)
    Wait-LabHpc 'registration of CN01 and CN02' { Test-LabMembers $Config Registered }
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
    $null = Add-HpcTask -Scheduler HN01 -Job $job -RequiredNodes $Target -CommandLine 'hostname.exe'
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
    if ($finished.RunAsUser -notin 'HN01\hpcjob','hpcjob','.\hpcjob') {
        throw "Unexpected execution account for job $jobId."
    }
    $tasks = @(Get-HpcTask -Scheduler HN01 -JobId $jobId)
    if ($tasks.Count -ne 1) { throw "Expected one task for job $jobId." }
    $task = $tasks[0]
    $actual = ([string]$task.Output).Trim()
    if ($task.State -ne 'Finished' -or $null -eq $task.ExitCode -or $task.ExitCode -ne 0 -or
        $actual -ne $Target -or ([string]$task.AllocatedNodes).Trim() -ne $Target) {
        throw "Task, exit code or host mismatch for job $jobId on $Target."
    }
    [pscustomobject]@{
        job_id = $jobId; target = $Target; hostname = $actual; state = [string]$finished.State
        exit_code = $task.ExitCode; allocated_nodes = $Target
    }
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
        'Join'      { Set-LabComputeState $Config Online }
        'Drain'     { Set-LabComputeState $Config Offline }
        'Resume'    { Set-LabComputeState $Config Online }
        'Job' {
            Assert-LabJobMember
            if (-not (Test-LabJobCacheDisabled)) { throw 'Job credential cache enabled.' }
            $password = ConvertTo-SecureString $Secrets.job_password -AsPlainText -Force
            $cred = [pscredential]::new('HN01\hpcjob', $password)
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
