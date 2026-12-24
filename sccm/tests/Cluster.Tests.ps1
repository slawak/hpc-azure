# Offline cmdlet doubles only. Run in a fresh PowerShell process.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../Operations/Cluster.ps1')
. (Join-Path $PSScriptRoot '../ConfigMgr/Receipt.ps1')

function Assert-Case([bool]$Test,[string]$Label) {
    if (!$Test) { throw "Failed: $Label" }
}
function Expect-Failure([scriptblock]$Test,[string]$Pattern) {
    try { $null = & $Test } catch {
        if ($_.Exception.Message -like $Pattern) { return }
        throw
    }
    throw "Expected a rejection matching $Pattern."
}
function New-TestEnvironment([int]$Size) {
    $members = @(1..$Size | ForEach-Object { 'worker-{0:D2}' -f $_ })
    $addresses = [pscustomobject]@{ master='192.0.2.10' }
    $script:C = [pscustomobject]@{
        Name='test'; Head='master'; Computes=$members; Domain='cluster.example.org'; NetBios='Compute'
        SetupUser='Compute\installer'; JobUser='Compute\jobrunner'; Addresses=$addresses
    }
    $i = 10
    foreach ($name in $members) {
        $i++
        $addresses | Add-Member -NotePropertyName $name -NotePropertyValue "192.0.2.$i"
    }
    $script:Devices = foreach ($name in @($C.Head) + $members) {
        [pscustomobject]@{
            NetBiosName=$name; ManagementIpAddress=$addresses.$name; IsHeadNode=($name -eq $C.Head)
            DomainName="CN=$name,OU=Test,OU=Servers,DC=cluster,DC=example,DC=org"
            FullyQualifiedDnsName="$name.cluster.example.org"; Template=''; NodeRole='None'
            NodeState='Unknown'; HealthState='OK'
        }
    }
    $Devices[0].NodeRole = 'ComputeNode, BrokerNode'
    $Devices[0].NodeState = 'Online'
    $Devices[0].Template = 'HeadNode Template'
    $env:COMPUTERNAME=$C.Head
    $script:Mock = @{
        Membership=@(); Topology='Unset'; NicAddress=$addresses.master; Install=''; Naming=''; Disabled=0
        Templates=@(); Changes=@(); Assigned=@(); RegistrationRace=$false; Unexpected=$false
        Fallback=@($addresses.('worker-01')); JobState='Finished'; JobId=0; KeepId=$false; Submitted=@()
        Exit=0; ProcessIdentity=$C.JobUser.ToLowerInvariant(); SchedulerIdentity='jobrunner@cluster.example.org'
        WrongHost=$false; Extra=$false; Stopped=@(); State='Running'; AllOnOne=$false
        BadCalculation=$false; DuplicateInput=$false; Clock=0
    }
    $password = ConvertTo-SecureString 'simulated-test-credential' -AsPlainText -Force
    $script:SetupCred = [pscredential]::new($C.SetupUser,$password)
    $script:JobCred = [pscredential]::new($C.JobUser,$password)
}

# No live scheduler, network, Windows service, or credential calls.
function Import-HpcHeadCommands { param($Cluster) }
function Get-HpcClusterRegistry { param($Scheduler) Assert-Case ($Scheduler -eq $C.Head) 'registry target' }
function Get-Service { param($Name) [pscustomobject]@{Status=$Mock.State} }
function Start-Sleep { throw 'Unexpected polling of test fixture.' }
function Get-HpcNode {
    param($Scheduler)
    Assert-Case ($Scheduler -eq $C.Head) 'scheduler target'
    if ($Mock.Clock -gt 0) {
        $Mock.Clock--
        if ($Mock.Clock -eq 0) { $Devices[-1].NodeState='Offline' }
    }
    $Devices
    if ($Mock.Unexpected) { [pscustomobject]@{ NetBiosName='foreign' } }
}
function Resolve-DnsName {
    param($Name,$Type,[switch]$DnsOnly,$ErrorAction)
    Assert-Case ($Name -eq $Devices[1].FullyQualifiedDnsName -and $Type -eq 'A' -and $DnsOnly) 'DNS query scope'
    foreach ($ip in $Mock.Fallback) { [pscustomobject]@{ Type='A'; IPAddress=$ip } }
}
function Get-CimInstance {
    param($ClassName)
    [pscustomobject]@{ IPEnabled=$true; IPAddress=@('192.0.2.201'); Description='Other' }
    [pscustomobject]@{ IPEnabled=$true; IPAddress=@($Mock.NicAddress); Description='Private' }
}
function Get-HpcNetworkTopology {
    param($Scheduler)
    if ($Mock.Topology -eq 'Unset') { throw 'Network topology has not been set.' }
    if ($Mock.Topology -eq 'Error') { throw 'Network read failed.' }
    $Mock.Topology
}
function Set-HpcNetwork {
    param($Scheduler,$Topology,$Enterprise,$EnterpriseFirewall)
    Assert-Case ($Scheduler -eq $C.Head -and $Enterprise -eq 'Private' -and $EnterpriseFirewall) 'NIC and firewall'
    $Mock.Topology=$Topology
}
function Set-HpcNodeState {
    param($Scheduler,$Name,$State,[switch]$Async,[switch]$Confirm)
    Assert-Case (!$args.Count -and $Async -and !$Confirm) 'only asynchronous transitions, never force'
    $Mock.Changes += "$Name/$State"
    ($Devices | Where-Object NetBiosName -eq $Name).NodeState=$State
}
function Set-HpcNode {
    param($Scheduler,$Name,$Role)
    Assert-Case ($Name -eq $C.Head -and $Devices[0].NodeState -eq 'Offline') 'head offline before role change'
    $Devices[0].NodeRole=$Role
}
function New-HpcNodeTemplate {
    param($Scheduler,$Name,$Type)
    Assert-Case (!$args.Count -and $Type -eq 'ComputeNode' -and $Name -match '^HPC8364-test-[0-9a-f]{32}$') 'fresh no-image template'
    $Mock.Templates += $Name
    if ($Mock.RegistrationRace) {
        $Devices[-1].Template='Default ComputeNode Template'
        $Devices[-1].NodeRole='ComputeNode'
        $Devices[-1].NodeState='Offline'
    }
}
function Get-HpcNodeTemplate {
    param($Scheduler,$Name)
    if ($Name -in $Mock.Templates) { [pscustomobject]@{Name=$Name} }
}
function Assign-HpcNodeTemplate {
    param($Scheduler,$Node,$Template,[switch]$Async,[switch]$Confirm)
    Assert-Case (!$args.Count -and $Async -and !$Confirm -and $Template.Name -eq $Mock.Templates[-1]) 'fresh assignment'
    foreach ($item in $Node) {
        Assert-Case (!$item.Template -and $item.NodeState -in 'Unknown','Offline') 'no reassignment'
        $Mock.Assigned += $item.NetBiosName
        $item.Template=$Template.Name
        $item.NodeRole='ComputeNode'
        $item.NodeState='Offline'
    }
}
function Get-HpcMember { param($Scheduler) $Mock.Membership }
function Add-HpcMember {
    param($Scheduler,$Name,$Role)
    Assert-Case ($Name -eq $C.JobUser -and $Role -eq 'User') 'only AD job user'
    $Mock.Membership += [pscustomobject]@{ Name=$Name; Role=$Role }
}
function Get-HpcClusterProperty {
    param($Scheduler,[switch]$InstallCredential,[switch]$NodeNamingSeries,[switch]$Parameter,$Name)
    if ($InstallCredential) { return [pscustomobject]@{ Value=$Mock.Install } }
    if ($NodeNamingSeries) { return [pscustomobject]@{ Value=$Mock.Naming } }
    if ($Parameter -and $Name -eq 'DisableCredentialReuse') { return [pscustomobject]@{ Value=$Mock.Disabled } }
}
function Set-HpcClusterProperty {
    param($Scheduler,[pscredential]$InstallCredential,$NodeNamingSeries,[bool]$DisableCredentialReuse)
    if ($InstallCredential) {
        Assert-Case ($InstallCredential.UserName -eq $C.SetupUser -and !$Mock.Install) 'set expected credential once'
        $Mock.Install=$InstallCredential.UserName
    }
    if ($NodeNamingSeries) { $Mock.Naming=$NodeNamingSeries }
    if ($DisableCredentialReuse) { $Mock.Disabled=1 }
}

function New-HpcJob {
    param($Scheduler,$Name,$RequestedNodes,$NumNodes,$RunTime)
    Assert-Case ($Scheduler -eq $C.Head) 'job target scheduler'
    $size = if ($RequestedNodes -or $Name -like '*Automatic') { '1' } else { '2' }
    Assert-Case ($NumNodes -eq $size) 'requested resource count'
    if (!$Mock.KeepId) { $Mock.JobId++ }
    [pscustomobject]@{ Id=$Mock.JobId; Target=$RequestedNodes; Indices=@(); Sweep=$false }
}
function Add-HpcTask {
    param($Scheduler,$Job,$NumNodes,$RequiredNodes,$CommandLine,[switch]$Parametric,$Start,$End,$Increment)
    if ($Job.Target) {
        Assert-Case ($RequiredNodes -eq $Job.Target -and $Job.Target -in $C.Computes) 'pinned task'
        Assert-Case ($CommandLine -eq 'cmd.exe /d /c "hostname.exe && whoami.exe"') 'hostname and token'
    } else {
        Assert-Case (!$RequiredNodes -and $NumNodes -eq '1' -and $CommandLine -notmatch 'worker-') 'no placement hints'
        if ($Parametric) {
            Assert-Case ($CommandLine.Contains('*') -and $Start -eq 1 -and $End -eq 32 -and $Increment -eq 1) 'sweep parameters'
            $Job.Indices=@($Start..$End)
            $Job.Sweep=$true
        } else {
            if ($CommandLine -notmatch '\$i=(\d+);') { throw 'Unknown task command.' }
            $Job.Indices += [int]$Matches[1]
        }
    }
}
function Submit-HpcJob {
    param($Scheduler,$Job,[pscredential]$Credential)
    Assert-Case ($Credential.UserName -eq $C.JobUser) 'non-admin job identity'
    $Mock.Submitted += $Job
}
function Get-HpcJob {
    param($Scheduler,$Id)
    [pscustomobject]@{ Id=$Id; State=$Mock.JobState; RunAsUser=$Mock.SchedulerIdentity }
}
function Stop-HpcJob { param($Scheduler,$Id,[switch]$Confirm,$ErrorAction) $Mock.Stopped += $Id }
function Get-HpcTask {
    param($Scheduler,$JobId)
    $job=$Mock.Submitted[-1]
    if ($job.Sweep) { [pscustomobject]@{Output=''} }
    $indices = if ($job.Target) { 0 } else { $job.Indices }
    foreach ($i in $indices) {
        $node = if ($job.Target) { $job.Target } elseif ($Mock.AllOnOne) { $C.Computes[0] } else { $C.Computes[$i%2] }
        $actual = if ($Mock.WrongHost) { $C.Head } else { $node }
        $output = "$actual`r`n$($Mock.ProcessIdentity)`r`n"
        if ($i) {
            $number = if ($Mock.DuplicateInput) { 1 } else { $i }
            $value = if ($Mock.BadCalculation) { -1 } else { $number*$number }
            $output += "$number`r`n$value`r`n"
        }
        $task = [pscustomobject]@{ ExitCode=$Mock.Exit; State='Finished'; AllocatedNodes=$node; Output=$output }
        $task
        if ($Mock.Extra) { $task }
    }
}
function Invoke-Case([string]$Action) {
    Invoke-HpcClusterAction -Cluster $C -Action $Action -SetupCredential $SetupCred -JobCredential $JobCred
}
function Confirm-ProbeEvidence($Result,[hashtable]$Ledger) {
    # Feed the actual worker result through the controller's JSON contract.
    $stamp=[datetime]::UtcNow.Ticks
    $certificate=[pscustomobject]@{ Id='a'*32; Thumbprint='B'*40; LeafSha256='c'*64 }
    $step=[pscustomobject]@{
        Id=[guid]::NewGuid().ToString('N'); Node=$C.Head; Action=$Result.Action
        Revision='e'*64; Reboot=$false; Generation=$certificate
        Head=$C.Head; Computes=$C.Computes; JobUser=$C.JobUser
    }
    $receipt=[pscustomobject]@{
        Id=$step.Id; Node=$Result.Head; Action=$Result.Action; Revision=$step.Revision
        GenerationId=$certificate.Id; Thumbprint=$certificate.Thumbprint; LeafSha256=$certificate.LeafSha256
        SequenceId='PR100001'; DeploymentId='PR120001'; Code=0
        BeforeBoot=$stamp; Boot=$stamp; Jobs=$Result.Jobs; Databases=0; Machine=$false; Version='6.3.8364.0'
    }
    $record=$receipt | ConvertTo-Json -Depth 10 | ConvertFrom-Json
    Assert-HpcReceipt $record $step 'PR100001' 'PR120001' $Ledger
}
$original=$env:COMPUTERNAME
try {
    foreach ($size in 2,8) {
        New-TestEnvironment $size
        $Mock.RegistrationRace = ($size -eq 8)
        $null = Invoke-Case Configure
        $null = Invoke-Case Configure
        Assert-Case ($Mock.Topology -eq 'Enterprise' -and $Mock.Disabled -and $Mock.Membership.Count -eq 1) 'idempotent configuration'
        Assert-Case ($Devices[0].NodeState -eq 'Offline' -and $Devices[0].NodeRole -eq 'None') 'head isolation'
        $null = Invoke-Case Join
        $null = Invoke-Case Join
        Assert-Case ($Mock.Assigned.Count -eq ($size-[int]$Mock.RegistrationRace) -and $Mock.Templates.Count -eq 1) 'no template race'
        $null = Invoke-Case Drain
        $before = $Mock.Changes.Count
        $null = Invoke-Case Drain
        Assert-Case ($before -eq $Mock.Changes.Count) 'idempotent drain'
        Expect-Failure { Invoke-Case Job } '*not ready*'
        $Devices[-1].NodeState='Draining'
        Expect-Failure { Invoke-Case Resume } '*finish draining*'
        Assert-Case ($before -eq $Mock.Changes.Count) 'no partial resume while draining'
        $Devices[1].NodeState='Online'
        $Mock.Clock=3
        $null = Invoke-Case Drain
        Assert-Case ($Mock.Changes.Count -eq ($before+1) -and !$Mock.Stopped.Count) 'retry partial drain without stopping jobs'
        $null = Invoke-Case Resume
        $null = Invoke-Case Resume
        Assert-Case ($Mock.Changes.Count -eq ($before+1+$size)) 'idempotent resume'
        $ledger=@{}
        $targeted=Invoke-Case Job
        Confirm-ProbeEvidence $targeted $ledger
        Assert-Case ($targeted.Jobs.Count -eq $size) 'one job per compute'
        foreach ($i in 0..($size-1)) {
            $job=$targeted.Jobs[$i]
            Assert-Case ($job.Id -eq (1+$i) -and $job.Tasks.Count -eq 1 -and
                $job.Tasks[0].Node -eq $C.Computes[$i] -and $job.Tasks[0].Identity -eq $C.JobUser -and
                $job.Tasks[0].ExitCode -eq 0 -and $null -eq $job.Tasks[0].Input -and $null -eq $job.Tasks[0].Result) 'target proof'
        }
        Assert-Case (($targeted | ConvertTo-Json -Depth 6) -notmatch 'simulated|password|credential') 'no secrets in proof'
        foreach ($mode in 'Automatic','Multi','Sweep') {
            $result=Invoke-Case $mode
            Confirm-ProbeEvidence $result $ledger
            $count=@{ Automatic=1; Multi=8; Sweep=32 }[$mode]
            Assert-Case ($result.Jobs.Count -eq 1 -and $result.Jobs[0].Tasks.Count -eq $count) $mode
            Assert-Case ($result.Jobs[0].Tasks[-1].Result -eq ($count*$count)) 'last square'
        }
        Assert-Case ($ledger.Count -eq ($size+3)) 'every job verified by the controller'
        Write-Output "PASS 1+$size simulated setup, inventory, registration, drain, resume, targeted jobs, automatic placement, multi and sweep."
    }

    New-TestEnvironment 2
    $C.Addresses.'worker-02'='192.0.2.11'
    Expect-Failure { Invoke-Case Configure } '*distinct IPv4*'
    $C.Addresses.'worker-02'='192.0.2.12'
    $C.Computes=@('worker-01')
    Expect-Failure { Invoke-Case Configure } '*cluster inventory*'
    $C.Computes=@('worker-01','worker-02')
    $C.JobUser=$C.SetupUser
    Expect-Failure { Invoke-Case Configure } '*distinct domain*'
    $C.JobUser=$JobCred.UserName
    $env:COMPUTERNAME='worker-01'
    Expect-Failure { Invoke-Case Configure } '*configured head*'
    $env:COMPUTERNAME=$C.Head
    Expect-Failure { Invoke-HpcClusterAction Configure $C -SetupCredential $JobCred } '*setup credential*'
    Expect-Failure { Invoke-HpcClusterAction Job $C -JobCredential $SetupCred } '*job credential*'
    Expect-Failure { Invoke-HpcClusterAction Configure $C } '*setup credential*'
    Expect-Failure { Invoke-HpcClusterAction Sweep $C } '*job credential*'
    $Mock.Topology='Error'
    Expect-Failure { Invoke-Case Configure } '*network read failed*'
    $Mock.Topology='Private'
    Expect-Failure { Invoke-Case Configure } '*existing topology*'
    $Mock.Topology='Unset'
    $Mock.Install='Compute\Other'
    Expect-Failure { Invoke-Case Configure } '*installation account*'
    $Mock.Install=''
    $null=Invoke-Case Configure
    $Mock.Unexpected=$true
    Expect-Failure { Invoke-Case Join } '*unexpected or duplicate*'
    $Mock.Unexpected=$false
    $Devices[1].DomainName='CN=worker-01,OU=Test,DC=other,DC=org'
    Expect-Failure { Invoke-Case Join } '*AD identity*'
    $Devices[1].DomainName=$C.Domain
    $Devices[1].ManagementIpAddress='192.0.2.251'
    Expect-Failure { Invoke-Case Join } '*management address*'
    $Devices[1].ManagementIpAddress=''
    $Mock.Fallback+=@('192.0.2.201')
    Expect-Failure { Invoke-Case Join } '*DNS management address*'
    $Mock.Fallback=@('192.0.2.11')
    $Devices[2].NodeRole='BrokerNode'
    Expect-Failure { Invoke-Case Join } '*unsafe unassigned*'
    $Devices[2].NodeRole='None'
    $Devices[2].Template='Rebuild'
    Expect-Failure { Invoke-Case Join } '*unrecognized compute template*'
    $Devices[2].Template=''
    Assert-Case (!$Mock.Templates.Count) 'no changes to untrusted nodes'
    $null=Invoke-Case Join
    $Devices[0].NodeRole='ComputeNode'
    Expect-Failure { Invoke-Case Job } '*offline for scheduling*'
    $Devices[0].NodeRole='None'
    $Devices[1].HealthState='Error'
    Expect-Failure { Invoke-Case Automatic } '*not ready*'
    $Devices[1].HealthState='OK'

    foreach ($case in @(
        @('State','Stopped','Job','*service stopped*'),
        @('Disabled',0,'Job','*cache enabled*'),
        @('ProcessIdentity','master\jobrunner','Job','*identity*'),
        @('SchedulerIdentity','Compute\installer','Job','*account*'),
        @('WrongHost',$true,'Job','*placement*'),
        @('Exit',$null,'Job','*completion*'),
        @('Exit','0.5','Job','*completion*'),
        @('Exit',1,'Job','*completion*'),
        @('Extra',$true,'Job','*count*'),
        @('JobState','Failed','Job','*state*'),
        @('KeepId',$true,'Job','*duplicate probe*'),
        @('AllOnOne',$true,'Multi','*span two*'),
        @('BadCalculation',$true,'Sweep','*calculation*'),
        @('DuplicateInput',$true,'Multi','*duplicate input*')
    )) {
        $key,$value,$action,$pattern=$case
        $saved=$Mock[$key]; $Mock[$key]=$value
        Expect-Failure { Invoke-Case $action } $pattern
        $Mock[$key]=$saved
    }
    $Mock.KeepId=$true
    foreach ($badId in $null,0,-1,'1.2','3e2') {
        $Mock.JobId=$badId
        Expect-Failure { Invoke-Case Job } '*positive*'
    }
    $Mock.JobId=10
    $Mock.KeepId=$false
    $Mock.JobState='Running'
    Expect-Failure { Invoke-HpcWorkProbe $C $JobCred Job 'worker-01' -TimeoutSeconds 0 } '*timeout*'
    Assert-Case ($Mock.Stopped.Count -eq 1 -and $Mock.Stopped[0] -eq $Mock.JobId) 'cancel timed-out probe only'
    $Mock.Membership[0].Role='Administrator'
    Expect-Failure { Invoke-Case Job } '*User role only*'
    'PASS simulated rejection of wrong identities, changed inventory, unsafe assignments, invalid tasks, stale IDs and failed services.'
} finally {
    $env:COMPUTERNAME=$original
}
