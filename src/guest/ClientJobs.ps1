# Windows PowerShell 5.1. Main.ps1 and Cluster.ps1 provide the Run 07 helpers.
# Only HN01 can provision rights. CL01 has no node or cluster management calls.
function Get-ClientMemberSid([string]$Name) {
    if ($Name -match '^S-1-[0-9-]+\z') { return [Security.Principal.SecurityIdentifier]::new($Name).Value }
    ([Security.Principal.NTAccount]::new($Name)).Translate([Security.Principal.SecurityIdentifier]).Value
}

# Query transitive security groups on the single lab DC. An explicit User row
# alone cannot exclude a second grant via Domain Users or a nested AD group.
# https://learn.microsoft.com/windows/win32/adschema/a-tokengroups
function Get-ClientGroupSids([string]$Sid) {
    Add-Type -AssemblyName System.DirectoryServices
    $entry = [DirectoryServices.DirectoryEntry]::new("LDAP://DC01.hpc.test/<SID=$Sid>")
    try {
        $entry.RefreshCache([string[]]@('tokenGroups'))
        $groups = $entry.Properties['tokenGroups']
        if (!$groups.Count) { throw 'Missing client authorization groups.' }
        foreach ($group in $groups) { [Security.Principal.SecurityIdentifier]::new([byte[]]$group,0).Value }
        'S-1-1-0','S-1-5-11','S-1-5-2' # Everyone, Authenticated Users, Network
    } finally { $entry.Dispose() }
}

# Inspect the ACL without modifying shared templates. A template allow ACE alone
# does not grant HPC membership. Test effective submission under both accounts.
# https://learn.microsoft.com/powershell/high-performance-computing/understanding-job-templates?view=hpc19-ps
function Get-ClientTemplateDescriptor {
    $acl = @(Get-HpcJobTemplateAcl -Name Default -Scheduler HN01)
    if ($acl.Count -ne 1 -or [string]::IsNullOrWhiteSpace($acl[0].Sddl)) { throw 'Missing template ACL.' }
    [Security.AccessControl.RawSecurityDescriptor]::new([string]$acl[0].Sddl)
}

# https://learn.microsoft.com/powershell/module/hpcpack2019/add-hpcmember?view=hpc19-ps
function Sync-ClientRole($Config) {
    $name = 'HPCLAB\hpcsubmit09'
    $submit = Get-ClientMemberSid $name
    $deny = Get-ClientMemberSid 'HPCLAB\hpcdeny09'
    if ($submit -eq $deny -or $submit -cne $Config.submitSid -or $deny -cne $Config.denySid) {
        throw 'Changed client AD identity.'
    }
    $remove = $Config.action -eq 'ClientRemove'
    if ($remove) {
        # A separate, role-specific removal also works after a partial rollout.
        $direct = @(Get-HpcMember -Scheduler HN01 | Where-Object {
            $_.Name -in $name,'hpcsubmit09@hpc.test' -and $_.Role -eq 'User'
        })
        if ($direct.Count) { $null = Remove-HpcMember -Scheduler HN01 -Name $name -Role User -Confirm:$false }
    } else {
        if (!(Test-LabJobCacheDisabled)) { throw 'Job credential cache enabled.' }
        if (!(Test-LabMembers $Config Online)) { throw 'Unhealthy or unexpected cluster.' }
        $templates = @(Get-HpcJobTemplate -Name Default -Scheduler HN01)
        if ($templates.Count -ne 1 -or $templates[0].Name -ne 'Default') { throw 'Missing default job template.' }
        $descriptor = Get-ClientTemplateDescriptor
        if (!$descriptor.DiscretionaryAcl -or !$descriptor.DiscretionaryAcl.Count -or
            ($descriptor.Owner -and $descriptor.Owner.Value -in $submit,$deny)) { throw 'Unsafe template ACL.' }
        foreach ($ace in $descriptor.DiscretionaryAcl) {
            if ($ace.AceQualifier -eq 'AccessAllowed' -and $ace.SecurityIdentifier.Value -eq $deny) {
                throw 'Direct template grant to negative account.'
            }
        }
        # Also gate rotation on unfinished submissions from other principals.
        # Get-HpcJob defaults to queued/running and would miss Configuring.
        if ($Config.action -eq 'ClientRole' -and @(Get-HpcJob -Scheduler HN01 -State All |
            Where-Object { $_.State -notin 'Finished','Failed','Canceled' }).Count) {
            throw 'Unfinished scheduler job. Reconcile before testing or rotating.'
        }
    }
    $forbidden = @($deny) + @(Get-ClientGroupSids $submit) + @(Get-ClientGroupSids $deny)
    for ($attempt=0; $attempt -lt 2; $attempt++) {
        $found = 0
        foreach ($member in Get-HpcMember -Scheduler HN01) {
            $sid = Get-ClientMemberSid $member.Name
            if ($sid -in $forbidden) { throw 'HPC role inherited through a group or assigned to the negative account.' }
            if ($sid -eq $submit) {
                $found++
                if ($remove -or $member.Role -ne 'User' -or $found -gt 1) { throw 'Unexpected client role.' }
            }
        }
        if ($remove -or $found -eq 1) { return }
        if ($Config.action -ne 'ClientRole' -or $attempt -ne 0) { throw 'Missing client role.' }
        $null = Add-HpcMember -Scheduler HN01 -Name $name -Role User
    }
}

# Build 8364 Microsoft.Hpc.Scheduler.Properties.dll defines Operation_PermissionDenied
# and Operation_NoPermissionToUseProfile. Never turn a network, credential, local
# file, certificate or ambiguous "may not be authorized" error into a success.
function Test-ClientSchedulerDenial($Failure) {
    for ($e=$Failure.Exception; $null -ne $e; $e=$e.InnerException) {
        if ($e.GetType().FullName -eq 'Microsoft.Hpc.Scheduler.Properties.SchedulerException') {
            return $e.Code -in -2147220981,-2147220967
        }
        if ($e.GetType().FullName -eq 'System.ServiceModel.Security.SecurityAccessDeniedException') { return $true }
        if ($e.Message -cmatch '\A(Permission denied\.|You do not have permission to submit jobs to the specified job template\. Please select a different job template and try again\.)\z' -and
            $Failure.InvocationInfo -and $Failure.InvocationInfo.MyCommand -and
            $Failure.InvocationInfo.MyCommand.Name -in 'New-HpcJob','Add-HpcTask','Submit-HpcJob') { return $true }
    }
    $false
}

function Get-ClientNamedJob([string]$Name) {
    # -State All also covers Configuring jobs left by an interrupted request.
    # https://learn.microsoft.com/powershell/module/hpcpack2019/get-hpcjob?view=hpc19-ps
    Get-HpcJob -Scheduler HN01 -State All -Name $Name -Owner 'HPCLAB\hpcsubmit09'
}

function Start-ClientJob($Config,$Secrets,[int]$Count) {
    $negative = $Config.action -eq 'ClientReject'
    $account = if ($negative) { 'HPCLAB\hpcdeny09' } else { 'HPCLAB\hpcsubmit09' }
    if ($Secrets.job_password -isnot [securestring] -or $Secrets.job_password.Length -lt 20) {
        throw 'Missing job credential.'
    }
    $cred = [pscredential]::new($account,$Secrets.job_password)
    $name = $Config.jobName
    if (!$negative -and @(Get-ClientNamedJob $name).Count) { throw 'Existing job. Reconcile by name without resubmitting.' }
    $nodes = if ($Count -gt 1) { '2' } else { '1' }
    $argsJob = @{Scheduler='HN01';Name=$name;TemplateName='Default';NumNodes=$nodes;RunTime='0:5:0';TaskExecutionFailureRetryLimit=0}
    $argsTask = @{Scheduler='HN01';NumNodes='1';Rerunnable=$false}
    if (!$negative -and $Config.mode -in 'Pin1','Pin2') {
        $target = if ($Config.mode -eq 'Pin1') { 'CN01' } else { 'CN02' }
        $argsJob.RequestedNodes = $target
        $argsTask.RequiredNodes = $target
    }
    # The only user-supplied text is the strictly checked correlation token.
    # Only the sweep index may contain an asterisk.
    $probe = 'powershell.exe -NoLogo -NoProfile -NonInteractive -Command "$i=INDEX; hostname.exe; whoami.exe; $i; [math]::Pow($i,2); ''TOKEN''"'
    $stage = 'Create'
    try {
        $job = New-HpcJob @argsJob
        $stage = 'Task'
        if ($negative) {
            $null = Add-HpcTask @argsTask -Job $job -CommandLine 'hostname.exe'
        } elseif ($Config.mode -eq 'Sweep') {
            $cmd = $probe.Replace('INDEX','*').Replace('TOKEN',$name)
            $null = Add-HpcTask @argsTask -Job $job -Parametric -Start 1 -End $Count -Increment 1 -CommandLine $cmd
        } else {
            foreach ($i in 1..$Count) {
                $cmd = $probe.Replace('INDEX',[string]$i).Replace('TOKEN',$name)
                $null = Add-HpcTask @argsTask -Job $job -CommandLine $cmd
            }
        }
        $stage = 'Submit'
        # https://learn.microsoft.com/powershell/module/hpcpack2019/submit-hpcjob?view=hpc19-ps
        $null = Submit-HpcJob -Scheduler HN01 -Job $job -Credential $cred
    } catch {
        if ($negative -and (Test-ClientSchedulerDenial $_)) {
            return [pscustomobject]@{ready=$true;denied=$true;jobName=$name;stage=$stage}
        }
        throw "Unconfirmed scheduler $stage. Inspect the named job before resuming."
    }
    if ($negative) { throw 'Unauthorized account submitted a job. Stop the experiment.' }
    if ([int]$job.Id -lt 1) { throw 'Missing client job ID.' }
    [pscustomobject]@{ready=$true;jobId=[int]$job.Id;jobName=$name;mode=$Config.mode}
}

# Bounded compact rows for Managed Run Command. Each observed allocation is
# checked against the actual task output, with a unique input for every row.
function Get-ClientRows($Config,[int]$JobId,[int]$Count) {
    $tasks = @(Get-HpcTask -Scheduler HN01 -JobId $JobId)
    if ($Config.mode -eq 'Sweep' -and $tasks.Count -eq $Count+1) {
        $parent = @($tasks | Where-Object { [string]::IsNullOrWhiteSpace($_.Output) })
        if ($parent.Count -ne 1 -or $parent[0].JobId -ne $JobId -or $parent[0].State -ne 'Finished') {
            throw 'Unexpected sweep parent.'
        }
        $tasks = @($tasks | Where-Object { [string]$_.Output -match '\S' })
    }
    if ($tasks.Count -ne $Count) { throw 'Wrong task count.' }
    $rows = @{}
    $hosts = @{}
    foreach ($task in $tasks) {
        $lines = ([string]$task.Output).Trim() -split '\r?\n'
        if ($task.JobId -ne $JobId -or $task.State -ne 'Finished' -or $null -eq $task.ExitCode -or $task.ExitCode -ne 0 -or
            $task.RequeueCount -ne 0 -or $task.AutoRequeueCount -ne 0 -or $task.ExecutionFailureRetryCount -ne 0 -or
            $lines.Count -ne 5 -or $lines[0] -cnotin 'CN01','CN02' -or $lines[1] -ne 'HPCLAB\hpcsubmit09' -or
            ([string]$task.AllocatedNodes).Trim() -ne $lines[0] -or $lines[2] -cnotmatch '^[1-9][0-9]?\z' -or
            $lines[4] -cne $Config.jobName -or ($Config.mode -eq 'Pin1' -and $lines[0] -ne 'CN01') -or
            ($Config.mode -eq 'Pin2' -and $lines[0] -ne 'CN02')) { throw 'Invalid client task or placement.' }
        $i = [int]$lines[2]
        if ($i -gt $Count -or $rows.ContainsKey($i) -or $lines[3] -cne [string]($i*$i)) {
            throw 'Invalid client calculation or duplicate input.'
        }
        $rows[$i] = $lines[2],$lines[0],$lines[3] -join ','
        $hosts[$lines[0]] = $true
    }
    if ($Count -gt 1 -and $hosts.Count -ne 2) { throw 'Both computes must participate.' }
    foreach ($i in 1..$Count) { $rows[$i] }
}

function Read-ClientJob($Config,[int]$Count) {
    $matchesByName = @(Get-ClientNamedJob $Config.jobName)
    if ($matchesByName.Count -ne 1) { throw 'Missing or duplicate job. Reconcile the original submission.' }
    $id = [int]$matchesByName[0].Id
    if ($id -lt 1 -or ($Config.jobId -ne 0 -and $id -ne $Config.jobId)) { throw 'Unexpected scheduler job ID.' }
    Wait-LabHpc "client job $id" {
        $record = Get-HpcJob -Scheduler HN01 -Id $id
        if ($record.State -eq 'Configuring') { throw 'Unconfirmed job submission. Do not retry automatically.' }
        $record.State -in 'Finished','Failed','Canceled'
    } -Seconds 320
    $job = Get-HpcJob -Scheduler HN01 -Id $id
    $identity = 'HPCLAB\hpcsubmit09','hpcsubmit09@hpc.test'
    if ($job.Id -ne $id -or $job.Name -cne $Config.jobName -or $job.Template -ne 'Default' -or
        $job.State -ne 'Finished' -or $job.Owner -notin $identity -or $job.RunAsUser -notin $identity -or
        $job.SubmitTime -isnot [datetime] -or $job.RequeueCount -ne 0 -or $job.AutoRequeueCount -ne 0) {
        throw 'Unexpected client job, status, owner, or execution identity.'
    }
    $rows = @(Get-ClientRows $Config $id $Count)
    [pscustomobject]@{
        ready=$true;jobId=$id;jobName=$Config.jobName;mode=$Config.mode;owner=$identity[0];runAs=$identity[0]
        state=[string]$job.State;submittedUnix=([datetimeoffset]$job.SubmitTime).ToUnixTimeSeconds();rows=$rows
    }
}

function Invoke-ClientJobs {
    param($Config,$Secrets)
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    if ($Config.action -cin 'ClientRole','ClientAudit','ClientRemove') {
        if ($env:COMPUTERNAME -cne 'HN01' -or (Get-GuestIdentity) -ne 'HPCLAB\hpcsetup') {
            throw 'Expected HN01 administrator.'
        }
        Import-LabHpcCommands
        Sync-ClientRole $Config
        if ($Config.action -ne 'ClientAudit') { return [pscustomobject]@{ready=$true} }
    } elseif ($Config.action -cin 'ClientSubmit','ClientRead','ClientReject') {
        $user = if ($Config.action -eq 'ClientReject') { 'HPCLAB\hpcdeny09' } else { 'HPCLAB\hpcsubmit09' }
        if ($env:COMPUTERNAME -cne 'CL01' -or (Get-GuestIdentity) -ne $user) { throw 'Unexpected submitting principal.' }
        $null = Assert-ClientUtilities
    } else { throw 'Unsupported client action.' }

    if ($Config.jobName -isnot [string] -or $Config.jobName -cnotmatch '^[A-Za-z0-9][A-Za-z0-9_-]{10,79}\z') {
        throw 'Invalid job correlation name.'
    }
    if ($Config.action -eq 'ClientReject') { return Start-ClientJob $Config $Secrets 1 }
    $counts = @{Pin1=1;Pin2=1;Automatic=1;Multi=8;Sweep=32}
    if ($Config.mode -cnotin $counts.Keys) { throw 'Unexpected client workload.' }
    $count = $counts[$Config.mode]
    if ($Config.action -eq 'ClientSubmit') { return Start-ClientJob $Config $Secrets $count }
    Read-ClientJob $Config $count
}
