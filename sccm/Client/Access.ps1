# Read-only by default. Device installation never invokes this user acceptance kit.
# See Run 09: a lost response must be reconciled by name, never by resubmission.
# https://github.com/slawak/hpc-azure/blob/fdf0097f2dd1716642852295bc6e8ed489f76986/docs/experiment-logs/20261222-09/README.md
function Assert-HpcClientTokenGroups([string[]]$Groups,[int]$ExitCode) {
    if ($ExitCode -ne 0 -or !($Groups -match '"S-1-5-11"') -or
        $Groups -match '"S-1-5-32-544"') { throw 'Require an ordinary authenticated user token.' }
}

function Assert-HpcClientUser($Profile,[string]$Account) {
    if ($PSVersionTable.PSEdition -ne 'Desktop' -or ![Environment]::Is64BitProcess -or
        $env:COMPUTERNAME -ine $Profile.Client -or $Profile.NetBios -eq $Profile.Client -or
        $Account -notmatch ('\A' + [regex]::Escape($Profile.NetBios) + '\\[a-z0-9_.-]{1,20}\z')) {
        throw 'Use the named domain account on the approved x64 client in Windows PowerShell.'
    }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $principal = [Security.Principal.WindowsPrincipal]::new($identity)
        if (!$identity.IsAuthenticated -or $identity.IsSystem -or $identity.Name -ine $Account -or
            $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
            throw 'Unexpected account or elevated token.'
        }
        # The role check alone may miss UAC-filtered, deny-only administrator SIDs.
        $groups = @(& "$env:SystemRoot\System32\whoami.exe" /groups /fo csv /nh)
        Assert-HpcClientTokenGroups $groups $LASTEXITCODE
    } finally { $identity.Dispose() }
}

# An empty HPC queue can raise exactly this exception on build 8364.
# https://learn.microsoft.com/powershell/module/hpcpack2019/get-hpcjob?view=hpc19-ps
function Get-HpcClientOwnedJobs($Profile,$Account,[string]$Name) {
    $query = @{Scheduler=$Profile.Head; Owner=$Account; State='All'; ErrorAction='Stop'}
    if ($Name) { $query.Name = $Name }
    try { Get-HpcJob @query }
    catch {
        if ($_.Exception.Message -cne 'Cannot find any job.' -or
            !$_.InvocationInfo -or !$_.InvocationInfo.MyCommand -or $_.InvocationInfo.MyCommand.Name -cne 'Get-HpcJob') { throw }
    }
}

function Confirm-HpcClientConnection([string]$Head) {
    $scheduler = New-Object -ComObject Microsoft.Hpc.Scheduler.Scheduler
    try { $null = $scheduler.Connect($Head) }
    finally {
        if ([Runtime.InteropServices.Marshal]::IsComObject($scheduler)) {
            $null = [Runtime.InteropServices.Marshal]::FinalReleaseComObject($scheduler)
        } elseif ($scheduler -is [IDisposable]) { $scheduler.Dispose() }
    }
}

function Get-HpcClientTaskCount($Profile,$Scenario,[string[]]$Computes,[string]$Target) {
    $counts = @{Pinned=1; Automatic=1; Multi=8; Sweep=32}
    if ($Scenario -cnotin $counts.Keys -or !$Computes -or $Computes.Count -notin (2..8) -or
        @($Computes | Sort-Object -Unique).Count -ne $Computes.Count) { throw 'Invalid scenario or inventory.' }
    foreach ($node in $Computes) {
        if ($node -notmatch '\A[a-z][a-z0-9-]{0,14}\z' -or $node -in $Profile.Client,$Profile.Head -or
            "$node.$($Profile.Domain)" -eq $Profile.SqlServer) { throw 'Invalid compute node.' }
    }
    if (($Scenario -eq 'Pinned' -and $Target -notin $Computes) -or ($Scenario -ne 'Pinned' -and $Target)) {
        throw 'Only Pinned requires a single approved compute target.'
    }
    $counts[$Scenario]
}

function Get-HpcClientDenial([Exception]$Failure) {
    # Operation_PermissionDenied, Operation_NoPermissionToUseProfile.
    # A generic WCF fault, credential failure or "access denied" text is inconclusive.
    for ($ex=$Failure; $null -ne $ex; $ex=$ex.InnerException) {
        if ($ex.GetType().FullName -ceq 'Microsoft.Hpc.Scheduler.Properties.SchedulerException') {
            if ($ex.Code -in -2147220981,-2147220967) { return [int]$ex.Code }
            return
        }
    }
}

function Get-HpcClientProbeDirectory { [Environment]::GetFolderPath('LocalApplicationData') }

# https://learn.microsoft.com/powershell/module/hpcpack2019/submit-hpcjob?view=hpc19-ps
function Start-HpcClientProbe($Profile,$Account,$Token,$Count,$Scenario,$Target,$Credential,[bool]$Negative) {
    if ($Token -cnotmatch '\A[a-f0-9]{32}\z') { throw 'Invalid correlation token.' }
    $name = "HpcClient-$Token"
    if (!$Negative -and @(Get-HpcClientOwnedJobs $Profile $Account $name).Count) {
        throw "Job already exists. Read $name without resubmitting."
    }
    if (!$Credential) { $Credential = Get-Credential -UserName $Account -Message 'Same interactive HPC test user' }
    if (!$Credential -or $Credential.UserName -ine $Account -or !$Credential.Password.Length) {
        throw 'Use credentials for the current domain account.'
    }
    $local = Get-HpcClientProbeDirectory
    if (!$local) { throw 'Missing local user profile.' }
    $path = Join-Path $local 'HPC-ClientProbes'
    $folder = [IO.Directory]::CreateDirectory($path)
    if ($folder.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Invalid probe directory.' }
    # Exclusive local claim. Client-side markers are not trusted evidence.
    $intent = Join-Path $path "$Token.json"
    if ([IO.File]::Exists($intent)) { throw "Local intent already exists. Reconcile $name." }
    Write-HpcOnce $intent @{
        Name=$name; Head=$Profile.Head; Scenario=$Scenario; Target=$Target
        Negative=$Negative; StartedUtc=[datetime]::UtcNow.ToString('o')
    }
    $jobArgs = @{
        Scheduler=$Profile.Head; Name=$name; TemplateName='Default'; NumNodes=[string](1+[int]($Count -gt 1))
        RunTime='0:5:0'; TaskExecutionFailureRetryLimit=0
    }
    $taskArgs = @{Scheduler=$Profile.Head; NumNodes='1'; Rerunnable=$false}
    if ($Target) { $jobArgs.RequestedNodes=$Target; $taskArgs.RequiredNodes=$Target }
    $probe = 'powershell.exe -NoLogo -NoProfile -NonInteractive -Command "$i=INDEX; hostname.exe; whoami.exe; $i; [math]::Pow($i,2); ''TOKEN''"'
    # Bind the scenario too. An automatically placed job can land on the
    # expected compute by chance and must never qualify as a pinned test.
    $probe = $probe.Replace('TOKEN',"$name-$Scenario")
    $stage = 'Create'
    try {
        $job = New-HpcJob @jobArgs
        $stage = 'Task'
        if ($Negative) {
            $null = Add-HpcTask @taskArgs -Job $job -CommandLine 'hostname.exe'
        } elseif ($Scenario -eq 'Sweep') {
            $null = Add-HpcTask @taskArgs -Job $job -Parametric -Start 1 -End $Count -Increment 1 `
                -CommandLine ($probe.Replace('INDEX','*'))
        } else {
            foreach ($i in 1..$Count) {
                $null = Add-HpcTask @taskArgs -Job $job -CommandLine ($probe.Replace('INDEX',[string]$i))
            }
        }
        $stage = 'Submit'
        $null = Submit-HpcJob -Scheduler $Profile.Head -Job $job -Credential $Credential
    } catch {
        if ($Negative) {
            $code = Get-HpcClientDenial $_.Exception
            if ($code) {
                return [pscustomobject]@{
                    Name=$name; Head=$Profile.Head; Account=$Account; Stage=$stage; SchedulerCode=$code
                    Outcome='DeniedPendingHeadReview'
                }
            }
        }
        throw "Unconfirmed $stage for $name. Reconcile on the head before any further action."
    }
    if ($Negative) { throw "Negative account submitted $name. Stop and inspect scheduler permissions." }
    if ([int]$job.Id -lt 1) { throw "Missing job ID. Reconcile $name on the head." }
    [int]$job.Id
}

# Read-only. An independent operator can call this on the head with an approved
# profile and loaded HPC module. Never infer authorization from a missing job.
function Get-HpcClientJobReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Profile, [Parameter(Mandatory)][string]$Account,
        [Parameter(Mandatory)][string]$Token, [Parameter(Mandatory)][string]$Scenario,
        [Parameter(Mandatory)][string[]]$Computes, [string]$Target, [int]$ExpectedId=0
    )
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    if ($Token -cnotmatch '\A[a-f0-9]{32}\z' -or $ExpectedId -lt 0 -or
        $Account -notmatch ('\A' + [regex]::Escape($Profile.NetBios) + '\\[a-z0-9_.-]{1,20}\z')) {
        throw 'Invalid job correlation or principal.'
    }
    $count = Get-HpcClientTaskCount $Profile $Scenario $Computes $Target
    $name = "HpcClient-$Token"
    $byName = @(Get-HpcClientOwnedJobs $Profile $Account $name)
    if ($byName.Count -ne 1 -or $byName[0].Name -cne $name -or [int]$byName[0].Id -lt 1 -or
        ($ExpectedId -and $byName[0].Id -ne $ExpectedId)) { throw "Missing or ambiguous job $name. Do not retry." }
    $id = [int]$byName[0].Id
    $watch = [Diagnostics.Stopwatch]::StartNew()
    do {
        $job = Get-HpcJob -Scheduler $Profile.Head -Id $id
        if (!$job -or $job -is [array] -or $job.Id -ne $id -or $job.Name -cne $name -or
            $job.State -in 'Configuring','Failed','Canceled') { throw "Unconfirmed job $id. Reconcile on the head." }
        if ($job.State -eq 'Finished') { break }
        if ($watch.Elapsed.TotalSeconds -ge 320) { throw "Observation timeout. Read $name later." }
        Start-Sleep -Seconds 3
    } while ($true)
    $owners = @($Account,($Account.Split('\')[1]+'@'+$Profile.Domain))
    if ($job.Template -ne 'Default' -or $job.Owner -notin $owners -or $job.RunAsUser -notin $owners -or
        $job.SubmitTime -isnot [datetime] -or $job.RequeueCount -ne 0 -or $job.AutoRequeueCount -ne 0) {
        throw 'Wrong execution account, template or retry state.'
    }

    $tasks = @(Get-HpcTask -Scheduler $Profile.Head -JobId $id)
    if ($Scenario -eq 'Sweep' -and $tasks.Count -eq $count+1) {
        $parent = @($tasks | Where-Object { [string]::IsNullOrWhiteSpace($_.Output) })
        if ($parent.Count -ne 1 -or $parent[0].JobId -ne $id -or $parent[0].State -ne 'Finished') {
            throw 'Unexpected sweep parent.'
        }
        $tasks = @($tasks | Where-Object { [string]$_.Output -match '\S' })
    }
    if ($tasks.Count -ne $count) { throw 'Incorrect task count.' }
    $seen = @{}
    $hosts = @{}
    $rows = foreach ($task in $tasks) {
        $lines = ([string]$task.Output).Trim() -split '\r?\n'
        if ($task.JobId -ne $id -or $task.State -ne 'Finished' -or [string]$task.ExitCode -cne '0' -or
            $task.RequeueCount -ne 0 -or $task.AutoRequeueCount -ne 0 -or $task.ExecutionFailureRetryCount -ne 0 -or
            $lines.Count -ne 5 -or $lines[0] -notin $Computes -or $lines[1] -ine $Account -or
            ([string]$task.AllocatedNodes).Trim() -ne $lines[0] -or $lines[2] -cnotmatch '\A[1-9][0-9]?\z' -or
            $lines[4] -cne "$name-$Scenario" -or ($Target -and $lines[0] -ine $Target)) { throw 'Invalid task or placement.' }
        $index = [int]$lines[2]
        if ($index -gt $count -or $seen[$index] -or $lines[3] -cne [string]($index*$index)) {
            throw 'Invalid calculation or duplicate input.'
        }
        $seen[$index] = $true
        $hosts[$lines[0]] = $true
        [pscustomobject]@{Input=$index; Node=$lines[0]; Result=[int]$lines[3]; ExitCode=0}
    }
    if ($count -gt 1 -and $hosts.Count -ne 2) { throw 'Expected two distinct compute nodes.' }
    [pscustomobject]@{
        Head=$Profile.Head; Name=$name; JobId=$id; Owner=$job.Owner; RunAsUser=$job.RunAsUser
        SubmittedUtc=$job.SubmitTime.ToUniversalTime().ToString('o'); State='Finished'; Scenario=$Scenario
        Tasks=@($rows | Sort-Object Input)
    }
}

function Invoke-HpcClientProbe {
    param($Profile,$Account,$Mode,$Token,$Scenario,[string[]]$Computes,$Target,[pscredential]$Credential)
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    if ($Mode -eq 'Connect') {
        if ($Token -or $Scenario -or $Computes -or $Target -or $Credential) { throw 'Unexpected connection input.' }
        $jobs = @(Get-HpcClientOwnedJobs $Profile $Account)
        if (!$jobs.Count) { Confirm-HpcClientConnection $Profile.Head }
        return [pscustomobject]@{Head=$Profile.Head; Account=$Account; Outcome='Connected'; JobCount=$jobs.Count}
    }
    if ($Mode -eq 'ExpectDenied') {
        if ($Scenario -or $Computes -or $Target) { throw 'Unexpected negative test parameters.' }
        return Start-HpcClientProbe $Profile $Account $Token 1 'Denied' '' $Credential $true
    }
    $count = Get-HpcClientTaskCount $Profile $Scenario $Computes $Target
    $id = 0
    if ($Mode -eq 'Submit') {
        $id = Start-HpcClientProbe $Profile $Account $Token $count $Scenario $Target $Credential $false
    } elseif ($Mode -ne 'ReadJob' -or $Credential) {
        throw 'Use ReadJob without credentials to reconcile an outstanding submission.'
    }
    Get-HpcClientJobReport -Profile $Profile -Account $Account -Token $Token -Scenario $Scenario `
        -Computes $Computes -Target $Target -ExpectedId $id
}
