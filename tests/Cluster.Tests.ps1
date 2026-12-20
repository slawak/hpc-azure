# Run in a fresh pwsh process. The objects mirror 6.3.8364 public cmdlet metadata.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../src/guest/Cluster.ps1')

function Assert-Check {
    param([bool]$Condition, [string]$Case)
    if (-not $Condition) { throw "FAIL: $Case" }
}
function Assert-Fails {
    param([scriptblock]$Probe, [string]$Pattern)
    try { $null = & $Probe } catch {
        if ($_.Exception.Message -like $Pattern) { return }
        throw
    }
    throw "Expected a rejection matching $Pattern."
}
$config = [pscustomobject]@{
    private_ips = [pscustomobject]@{HN01 = '10.77.0.10'; CN01 = '10.77.0.11'; CN02 = '10.77.0.12'}
    lab_id = 'hpcad-1234'
}
$secret = [pscustomobject]@{admin_password=(ConvertTo-SecureString 'simulated-admin' -AsPlainText -Force)
    job_password=(ConvertTo-SecureString 'simulated-job' -AsPlainText -Force)}
$nodes = foreach ($name in 'HN01','CN01','CN02') {
    [pscustomobject]@{
        NetBiosName = $name; ManagementIpAddress = $config.private_ips.$name
        IsHeadNode = $name -eq 'HN01'; DomainName = 'HPCLAB'
        FullyQualifiedDnsName = "$name.hpc.test"; NodeRole = 'ComputeNode'
        Template = 'Default ComputeNode Template'; NodeState = 'Offline'; HealthState = 'OK'
    }
}
$nodes[0].NodeRole = 'ComputeNode, BrokerNode'
$nodes[0].Template = 'HeadNode Template'
$nodes[0].NodeState = 'Online'
$mock = @{
    TemplateNames = @(); Assigned = @(); Race = $false; ProcessUser = 'hpclab\hpcjob'
    StateChanges = @(); RoleChanges = 0; Topology = 'Unknown'; Members = @()
    Install = $null; Naming = $null; NoCache = '0'; JobId = 0; Submitted = @(); Commands = @()
    JobState = 'Finished'; WrongHost = $false; ExitCode = 0; Stopped = @()
    RunAsUser = 'HPCLAB\hpcjob'; Unexpected = $false; ExtraTask = $false; PendingDrain = 0
}

function Import-LabHpcCommands {}
function Get-HpcClusterRegistry { param($Scheduler) }
function Get-HpcNode {
    param($Scheduler)
    if ($mock.PendingDrain -gt 0) {
        $mock.PendingDrain--
        if ($mock.PendingDrain -eq 0) { $script:nodes[2].NodeState = 'Offline' }
    }
    $script:nodes
    if ($mock.Unexpected) { [pscustomobject]@{ NetBiosName = 'CN03' } }
}
function Get-CimInstance {
    param($ClassName)
    [pscustomobject]@{ IPEnabled = $true; IPAddress = @('10.77.0.233'); Description = 'Other' }
    [pscustomobject]@{ IPEnabled = $true; IPAddress = @('10.77.0.10'); Description = 'Lab' }
}
function Get-HpcNetworkTopology {
    param($Scheduler)
    if ($mock.Topology -eq 'Unknown') { throw 'Network topology has not been set.' }
    if ($mock.Topology -eq 'Unavailable') { throw 'Scheduler unavailable.' }
    $mock.Topology
}
function Set-HpcNetwork {
    param($Scheduler,$Topology,$Enterprise,$EnterpriseFirewall)
    Assert-Check ($Enterprise -eq 'Lab' -and $EnterpriseFirewall) 'NIC and firewall'
    $mock.Topology = $Topology
}
function Set-HpcNodeState {
    param($Scheduler,$Name,$State,[switch]$Async,[switch]$Confirm)
    Assert-Check ($Async -and -not $Confirm) 'async state transition'
    $mock.StateChanges += "$Name/$State"
    ($script:nodes | Where-Object NetBiosName -eq $Name).NodeState = $State
}
function Set-HpcNode {
    param($Scheduler,$Name,$Role)
    Assert-Check ($Name -eq 'HN01' -and $script:nodes[0].NodeState -eq 'Offline') 'head offline before role change'
    $mock.RoleChanges++
    $script:nodes[0].NodeRole = $Role
}
function New-HpcNodeTemplate {
    param($Scheduler,$Name,$Type)
    Assert-Check (!$args.Count -and $Type -eq 'ComputeNode' -and $Name -match '^HPC8364-AD-hpcad-1234-[0-9a-f]{32}$') 'fresh no-image template only'
    $mock.TemplateNames += $Name
    if ($mock.Race) { $script:nodes[2].Template = 'Default ComputeNode Template' }
}
function Get-HpcNodeTemplate {
    param($Scheduler,$Name)
    if ($Name -in $mock.TemplateNames) { [pscustomobject]@{Name=$Name} }
}
function Assign-HpcNodeTemplate {
    param($Scheduler,$Node,$Template,[switch]$Async,[switch]$Confirm)
    Assert-Check (!$args.Count -and $Async -and !$Confirm -and $Template.Name -eq $mock.TemplateNames[-1]) 'only new template, no rebuild'
    foreach ($item in $Node) {
        Assert-Check (!$item.Template -and $item.NodeState -in 'Unknown','Offline') 'assignment preconditions'
        $mock.Assigned += $item.NetBiosName
        $item.Template = $Template.Name
        $item.NodeRole = 'ComputeNode'
        $item.NodeState = 'Offline'
    }
}
function Get-HpcMember { param($Scheduler) $mock.Members }
function Add-HpcMember {
    param($Scheduler,$Name,$Role)
    Assert-Check ($Name -eq 'HPCLAB\hpcjob' -and $Role -eq 'User') 'only AD job user'
    $mock.Members += [pscustomobject]@{ Name = $Name; Role = $Role }
}
function Get-HpcClusterProperty {
    param($Scheduler,[switch]$InstallCredential,[switch]$NodeNamingSeries,[switch]$Parameter,$Name)
    if ($InstallCredential) { return [pscustomobject]@{ Value = $mock.Install } }
    if ($NodeNamingSeries) { return [pscustomobject]@{ Value = $mock.Naming } }
    if ($Parameter -and $Name -eq 'DisableCredentialReuse') { return [pscustomobject]@{ Value = $mock.NoCache } }
}
function Set-HpcClusterProperty {
    param($Scheduler,[pscredential]$InstallCredential,$NodeNamingSeries,[bool]$DisableCredentialReuse)
    if ($InstallCredential) {
        Assert-Check ($InstallCredential.UserName -eq 'HPCLAB\hpcsetup') 'admin only for installation'
        Assert-Check ($null -eq $mock.Install) 'installation credential written once'
        $mock.Install = $InstallCredential.UserName
    }
    if ($NodeNamingSeries) { $mock.Naming = $NodeNamingSeries }
    if ($DisableCredentialReuse) { $mock.NoCache = '1' }
}
function New-HpcJob {
    param($Scheduler,$Name,$RequestedNodes,$NumNodes,$RunTime)
    Assert-Check ($NumNodes -eq '1' -and $RequestedNodes -in 'CN01','CN02') 'single compute node'
    $mock.JobId++
    [pscustomobject]@{ Id = $mock.JobId; Target = $RequestedNodes }
}
function Add-HpcTask {
    param($Scheduler,$Job,$RequiredNodes,$CommandLine)
    Assert-Check ($RequiredNodes -eq $Job.Target) 'task and job target agree'
    $mock.Commands += $CommandLine
}
function Submit-HpcJob {
    param($Scheduler,$Job,[pscredential]$Credential)
    Assert-Check ($Credential.UserName -eq 'HPCLAB\hpcjob') 'non-admin job identity'
    $mock.Submitted += $Job.Target
}
function Get-HpcJob {
    param($Scheduler,$Id)
    [pscustomobject]@{ Id = $Id; State = $mock.JobState; RunAsUser = $mock.RunAsUser }
}
function Stop-HpcJob {
    param($Scheduler,$Id,[switch]$Confirm)
    $mock.Stopped += $Id
}
function Get-HpcTask {
    param($Scheduler,$JobId)
    $actual = $mock.Submitted[-1]
    if ($mock.WrongHost) { $actual = 'HN01' }
    $task = [pscustomobject]@{ ExitCode = $mock.ExitCode; State = 'Finished'; AllocatedNodes = $mock.Submitted[-1]; Output = "$actual`r`n$($mock.ProcessUser)`r`n" }
    $task
    if ($mock.ExtraTask) { $task }
}
function Invoke-FakeLab {
    param([string]$Operation)
    Invoke-LabCluster -Action $Operation -Config $config -Secrets $secret
}
$original = $env:COMPUTERNAME
try {
    $env:COMPUTERNAME = 'CN01'
    Assert-Fails { Invoke-FakeLab Configure } '*only runs on HN01*'
    $env:COMPUTERNAME = 'HN01'
    $mock.Topology = 'Unavailable'
    Assert-Fails { Invoke-FakeLab Configure } '*Scheduler unavailable*'
    Assert-Check ($mock.Topology -eq 'Unavailable') 'no changes after topology read failure'
    $mock.Topology = 'Unknown'
    $null = Invoke-FakeLab Configure
    $null = Invoke-FakeLab Configure
    Assert-Check ($mock.Install -and $mock.Naming -and $mock.Topology -eq 'Enterprise' -and $mock.NoCache -eq '1') 'configuration'
    Assert-Check ($mock.RoleChanges -eq 1 -and $mock.Members.Count -eq 1) 'idempotent configuration'
    $mock.Unexpected = $true
    Assert-Fails { Invoke-FakeLab Join } '*unexpected or duplicate*'
    $mock.Unexpected = $false
    $nodes[1].ManagementIpAddress = '10.77.0.200'
    Assert-Fails { Invoke-FakeLab Join } '*management address*'
    $nodes[1].ManagementIpAddress = $config.private_ips.CN01
    function Resolve-DnsName {
        param($Name,$Type,[switch]$DnsOnly,$ErrorAction)
        Assert-Check ($Name -eq 'CN01.hpc.test' -and $Type -eq 'A' -and $DnsOnly) 'exact DNS query'
        foreach ($ip in $mock.Addresses) { [pscustomobject]@{ Type='A'; IPAddress=$ip } }
    }
    $nodes[1].ManagementIpAddress = ''
    $nodes[1].DomainName = ''
    $mock.Addresses = @('10.77.0.200')
    Assert-Fails { Invoke-FakeLab Join } '*DNS management address*'
    $mock.Addresses = @('10.77.0.11','10.77.0.200')
    Assert-Fails { Invoke-FakeLab Join } '*DNS management address*'
    $mock.Addresses = @('10.77.0.11')
    $nodes[1].DomainName = 'CN=CN01,OU=HPC,DC=hpc,DC=test'
    Assert-Check (Test-LabComputeInventory $config (Get-LabInventory $config)) 'exact AD DN and DNS address'
    $nodes[1].DomainName = ''
    $nodes[2].DomainName = 'OTHER'
    Assert-Fails { Invoke-FakeLab Join } '*AD identity*'
    $nodes[2].DomainName = 'hpc.test'
    $nodes[2].FullyQualifiedDnsName = 'CN02.other.test'
    Assert-Fails { Invoke-FakeLab Join } '*AD identity*'
    $nodes[2].FullyQualifiedDnsName = 'CN02.hpc.test'
    $nodes[1].Template = 'Rebuild'
    Assert-Fails { Invoke-FakeLab Join } '*compute role or template*'
    $nodes[1].Template = 'Default ComputeNode Template'
    $nodes[1].NodeRole = 'BrokerNode'
    Assert-Fails { Invoke-FakeLab Join } '*compute role or template*'
    $nodes[1].NodeRole = 'ComputeNode'
    $nodes[0].NodeState = 'Online'
    Assert-Fails { Invoke-FakeLab Join } '*head must be offline*'
    $nodes[0].NodeState = 'Offline'
    Assert-Check (-not (Test-LabMembers $config Registered @{ HN01 = $nodes[0]; CN01 = $nodes[1] })) 'missing compute node'
    Assert-Check ($mock.StateChanges.Count -eq 1) 'no changes to untrusted nodes'
    Assert-Check (!$mock.TemplateNames.Count) 'no template for untrusted nodes'
    $nodes[1].Template = ''
    $nodes[1].NodeState = 'Unknown'
    $nodes[1].NodeRole = 'None'
    $nodes[2].Template = ''
    $nodes[2].NodeRole = 'NonDomainComputeNode'
    Assert-Fails { Invoke-FakeLab Join } '*role on unassigned*'
    Assert-Check (!$mock.TemplateNames.Count) 'check both before first assignment'
    $nodes[2].NodeRole = 'ComputeNode'
    # Both preinstalled nodes can require a first assignment. Simulate a fresh pair
    # a second time to cover a default template arriving between read and assignment.
    $null = Register-LabComputeNode $config
    Assert-Check (($mock.Assigned -join ',') -eq 'CN01,CN02') 'assign only expected unassigned nodes'
    $nodes[1].Template = ''
    $nodes[1].NodeState = 'Unknown'
    $nodes[1].NodeRole = 'None'
    $nodes[2].Template = ''
    $mock.Assigned = @()
    $mock.TemplateNames = @()
    $mock.Race = $true
    $null = Invoke-FakeLab Join
    $null = Invoke-FakeLab Join
    Assert-Check (($mock.Assigned -join ',') -eq 'CN01' -and $mock.TemplateNames.Count -eq 1) 'never reassign template'
    Assert-Check ($mock.StateChanges.Count -eq 3) 'no reassignment on second join'
    $null = Invoke-FakeLab Drain
    Assert-Check (Test-LabMembers $config Offline) 'both nodes offline'
    Assert-Fails { Invoke-FakeLab Job } '*not ready*'
    $changes = $mock.StateChanges.Count
    $null = Invoke-FakeLab Drain
    Assert-Check ($mock.StateChanges.Count -eq $changes) 'drain is idempotent'
    $nodes[2].NodeState = 'Draining'
    Assert-Fails { Invoke-FakeLab Resume } '*finish draining*'
    Assert-Check ($mock.StateChanges.Count -eq $changes) 'no partial resume while draining'
    # Retry a drain after a partially completed Resume. The second node finishes
    # draining independently on the next post-transition inventory read.
    $nodes[1].NodeState = 'Online'
    $nodes[2].HealthState = 'Unreachable'
    $mock.PendingDrain = 3
    $null = Invoke-FakeLab Drain
    Assert-Check ($mock.StateChanges.Count -eq ($changes + 1) -and $mock.StateChanges[-1] -eq 'CN01/Offline') 'drain changes online node only'
    Assert-Check (Test-LabMembers $config Offline) 'both nodes offline after retry'
    $nodes[2].HealthState = 'OK'
    $nodes[2].NodeState = 'Online'
    $null = Invoke-FakeLab Drain
    Assert-Check ($mock.StateChanges.Count -eq ($changes + 2) -and $mock.StateChanges[-1] -eq 'CN02/Offline') 'rollback after partial resume'
    $null = Invoke-FakeLab Resume
    $mock.NoCache = 'False'
    Assert-Fails { Invoke-FakeLab Job } '*cache enabled*'
    $mock.NoCache = 'True'
    $result = Invoke-FakeLab Job
    Assert-Check ($result.jobs.Count -eq 2 -and ($result.jobs.hostname -join ',') -eq 'CN01,CN02') 'both outputs'
    Assert-Check (($result.jobs.job_id -join ',') -eq '1,2') 'unique job IDs'
    Assert-Check (@($mock.Commands | Where-Object { $_ -eq 'cmd.exe /d /c "hostname.exe && whoami.exe"' }).Count -eq 2) 'exact commands'
    Assert-Check ($result.jobs[1].identity -eq 'HPCLAB\hpcjob') 'job process evidence'
    $mock.ProcessUser = 'HN01\hpcjob'
    Assert-Fails { Invoke-FakeLab Job } '*Windows task identity*'
    $mock.ProcessUser = 'HPCLAB\hpcjob'
    Assert-Check (($result | ConvertTo-Json -Depth 4) -notmatch 'simulated-') 'no secrets in returned object'
    $mock.WrongHost = $true
    Assert-Fails { Invoke-FakeLab Job } '*host mismatch*'
    $mock.WrongHost = $false
    $mock.ExitCode = 5
    Assert-Fails { Invoke-FakeLab Job } '*exit code*'
    $mock.ExitCode = 0
    $mock.ExtraTask = $true
    Assert-Fails { Invoke-FakeLab Job } '*one task*'
    $mock.ExtraTask = $false
    $mock.RunAsUser = 'HPCLAB\hpcsetup'
    Assert-Fails { Invoke-FakeLab Job } '*execution account*'
    $mock.RunAsUser = 'HPCLAB\hpcjob'
    $mock.JobState = 'Failed'
    Assert-Fails { Invoke-FakeLab Job } '*ended in Failed*'
    $mock.JobState = 'Running'
    $fake = [pscredential]::new('HPCLAB\hpcjob',(ConvertTo-SecureString 'simulated' -AsPlainText -Force))
    Assert-Fails { Invoke-LabHostnameJob CN01 $fake -TimeoutSeconds 0 } '*timeout*'
    Assert-Check ($mock.Stopped.Count -eq 1 -and $mock.Stopped[0] -eq $mock.JobId) 'cancel timed-out probe only'
    $mock.Members[0].Name = 'HN01\hpcjob'
    Assert-Fails { Invoke-FakeLab Job } '*User role only*'
    $mock.Members[0].Name = 'HPCLAB\hpcjob'
    $mock.Members[0].Role = 'Administrator'
    Assert-Fails { Invoke-FakeLab Job } '*User role only*'
    'PASS Cluster (simulated HPC cmdlets, no Windows or Azure execution)'
} finally {
    $env:COMPUTERNAME = $original
}

function Test-SchedulerSelection {
    function Get-Service($Name) { [pscustomobject]@{ Status='Running' } }
    function New-HpcJob {
        [CmdletBinding()]param($Scheduler,$Name,$NumNodes,$RunTime)
        Assert-Check ($NumNodes -eq $(if ($config.workload -eq 'Automatic') { '1' } else { '2' })) 'resource count'
        [pscustomobject]@{Id=42;Target=$null}
    }
    function Add-HpcTask {
        [CmdletBinding()]param($Scheduler,$Job,$NumNodes,$CommandLine,[switch]$Parametric,$Start,$End,$Increment)
        Assert-Check ($NumNodes -eq '1' -and $CommandLine -notmatch 'CN0[12]') 'unrestricted placement'
        if ($Parametric) {
            Assert-Check ($CommandLine.Contains('*') -and $Start -eq 1 -and $End -eq 32 -and $Increment -eq 1) 'sweep indices'
            $mock.indices += @($Start..$End)
        } else {
            Assert-Check ($CommandLine -match '\$i=(\d+);') 'task input'
            $mock.indices += [int]$Matches[1]
        }
    }
    function Get-HpcTask($Scheduler,$JobId) {
        if ($config.workload -eq 'Sweep') { [pscustomobject]@{ Output='' } }
        foreach ($i in $mock.indices) {
            $hostName = if ($i % 2) { 'CN01' } else { 'CN02' }
            [pscustomobject]@{State='Finished'; ExitCode=0; AllocatedNodes=$hostName
                Output="$hostName`r`nhpclab\hpcjob`r`n$i`r`n$($i*$i)"}
        }
    }
    $mock.Members[0].Role='User'
    $mock.JobState='Finished'
    $config | Add-Member -NotePropertyName workload -NotePropertyValue ''
    foreach ($case in 'Automatic','Multi','Sweep') {
        $config.workload=$case
        $mock.indices=@()
        $result=Invoke-FakeLab Job
        Assert-Check ($result.results.Count -eq @{Automatic=1;Multi=8;Sweep=32}[$case]) 'all results'
    }
    $tasks=@(Get-HpcTask | Where-Object Output)
    Assert-Fails { Confirm-LabScheduledTasks @($tasks[0],$tasks[0]) 2 } '*duplicate*'
    $tasks[1].Output=$tasks[1].Output.Replace('CN02','CN01')
    Assert-Fails { Confirm-LabScheduledTasks $tasks 32 } '*placement*'
    $tasks[1].AllocatedNodes='CN01'
    Assert-Fails { Confirm-LabScheduledTasks $tasks[0..1] 2 } '*span both*'
    $tasks[0].Output += '0'
    Assert-Fails { Confirm-LabScheduledTasks $tasks 32 } '*calculation*'
    'PASS automatic placement, multiple tasks and parametric sweep (simulated)'
}
try {
    $env:COMPUTERNAME='HN01'
    Test-SchedulerSelection
} finally { $env:COMPUTERNAME=$original }
