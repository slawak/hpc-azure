# Loaded only by the operator's restricted bootstrap. Windows PowerShell, LocalSystem.
# https://learn.microsoft.com/windows-server/identity/ad-ds/manage/active-directory-domain-join-permissions
# DC01 removes the narrow CreateChild grant even if WSL stops between joins.
# Only this lab's exact, original account SID and marked OU may be touched.
function Close-McmJoinAccount {
    param([string]$Marker,[string]$ExpectedSid)
    Add-Type -AssemblyName System.DirectoryServices
    $ou='OU=MCM,DC=hpc,DC=test'
    if ($env:COMPUTERNAME -cne 'DC01' -or
        (Get-ADDomain -Server 'DC01.hpc.test').PDCEmulator -ine 'DC01.hpc.test' -or
        (Get-ADOrganizationalUnit $ou -Properties Description).Description -cne $Marker) { throw 'Wrong join scope.' }
    $user=Get-ADUser -Identity McmJoin -Properties Description
    if ($user.DistinguishedName -ine "CN=McmJoin,$ou" -or $user.Description -cne $Marker -or
        $user.SID.Value -cne $ExpectedSid) { throw 'Join account replaced.' }
    try {
        if ($user.Enabled) { Disable-ADAccount -Identity $user.SID -Confirm:$false }
    } finally { Sync-ForestDelegation -Action Seal -Ou $ou -Sid $user.SID }
    if ((Get-ADUser -Identity $user.SID).Enabled) { throw 'Join account still enabled.' }
}

function Set-McmJoinFailsafe {
    param([string]$Marker,[string]$ExpectedSid,[datetime]$Expires,[switch]$Disarm)
    if ($Marker -cnotmatch '^Run10 hpcmcm08-[0-9a-f]{8}\z' -or
        $ExpectedSid -cnotmatch '^S-1-5-21-[0-9]+-[0-9]+-[0-9]+-[0-9]+\z') { throw 'Invalid join task binding.' }
    $name='Hpc10-SealMcmJoin'
    $exe='C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe'
    $program=@(
        '$ErrorActionPreference="Stop"'
        'function Sync-ForestDelegation {' + ${function:Sync-ForestDelegation}.ToString() + '}'
        'function Close-McmJoinAccount {' + ${function:Close-McmJoinAccount}.ToString() + '}'
        "Close-McmJoinAccount -Marker '$Marker' -ExpectedSid '$ExpectedSid'"
    ) -join "`n"
    $arguments='-NoLogo -NoProfile -NonInteractive -EncodedCommand '+[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($program))
    $task=@(Get-ScheduledTask -TaskPath '\' -ErrorAction Stop | Where-Object TaskName -eq $name)
    if (!$Disarm) {
        if ($task.Count -or $Expires -le (Get-Date).AddMinutes(5) -or $Expires -gt (Get-Date).AddHours(6)) {
            throw 'Invalid or duplicate join timer.'
        }
        $action=New-ScheduledTaskAction -Execute $exe -Argument $arguments
        $trigger=New-ScheduledTaskTrigger -Once -At $Expires
        $settings=New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 3) `
            -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 2)
        $null=Register-ScheduledTask -TaskName $name -TaskPath '\' -Action $action -Trigger $trigger `
            -Settings $settings -User SYSTEM -RunLevel Highest -ErrorAction Stop
        $task=@(Get-ScheduledTask -TaskPath '\' -TaskName $name -ErrorAction Stop)
    } elseif (!$task.Count) { return }
    if ($task.Count -ne 1 -or $task[0].Principal.UserId -notin 'SYSTEM','NT AUTHORITY\SYSTEM','S-1-5-18' -or
        @($task[0].Actions).Count -ne 1 -or $task[0].Actions[0].Execute -ine $exe -or
        $task[0].Actions[0].Arguments -cne $arguments) { throw 'Foreign join timer.' }
    if ($Disarm) {
        Unregister-ScheduledTask -TaskName $name -TaskPath '\' -Confirm:$false -ErrorAction Stop
        if (Get-ScheduledTask -TaskPath '\' -ErrorAction Stop | Where-Object TaskName -eq $name) {
            throw 'Join timer still exists.'
        }
        return
    }
    $next=(Get-ScheduledTaskInfo -TaskPath '\' -TaskName $name).NextRunTime
    if ([math]::Abs(($next-$Expires).TotalSeconds) -gt 2 -or $task[0].State -ne 'Ready' -or
        !$task[0].Settings.StartWhenAvailable -or @($task[0].Triggers).Count -ne 1) {
        throw 'Unconfirmed DC join timer.'
    }
}

function Set-McmDelegation {
    param($Config,$Secrets)
    Add-Type -AssemblyName System.DirectoryServices
    $ou = 'OU=MCM,DC=hpc,DC=test'
    $marker = if ($Config.PSObject.Properties['Run10Deadline']) { "Run10 $($Config.lab_id)" } else { "Run08 $($Config.lab_id)" }
    if ($env:COMPUTERNAME -ne 'DC01' -or (Get-ADDomain -Server 'DC01.hpc.test').PDCEmulator -ne 'DC01.hpc.test') {
        throw 'Not the lab DC.'
    }
    $opening = $Config.action -eq 'Directory'
    if ($opening -and !(Get-ADOrganizationalUnit -LDAPFilter '(ou=MCM)' -SearchBase 'DC=hpc,DC=test')) {
        New-ADOrganizationalUnit -Name MCM -Path 'DC=hpc,DC=test' -Description $marker -ProtectedFromAccidentalDeletion $true
    }
    if ((Get-ADOrganizationalUnit $ou -Properties Description).Description -cne $marker) { throw 'Foreign OU.' }
    $accounts=@('McmAdmin','McmJoin')
    $expires=(Get-Date).AddDays(1)
    if ($Config.PSObject.Properties['Run10Deadline']) {
        $accounts+=@('hpcsubmit','hpcdenied')
        $joinExpires=[datetimeoffset]::FromUnixTimeSeconds($Config.Run10JoinDeadline).LocalDateTime
        if ($Config.Run10JoinDeadline -gt $Config.Run10Deadline-135900 -or
            ($opening -and $joinExpires -le (Get-Date).AddMinutes(5))) { throw 'Join deadline exceeds 10A media coverage.' }
        if (!$opening) {
            $sid=(Get-ADUser -Identity McmJoin).SID.Value
            Close-McmJoinAccount $marker $sid
            Set-McmJoinFailsafe $marker $sid $joinExpires -Disarm
            if ($Config.PSObject.Properties['Emergency'] -and $Config.Emergency -eq $true) {
                return [pscustomobject]@{ready=$true;sealed=$true}
            }
        }
        $expires=[datetimeoffset]::FromUnixTimeSeconds($Config.Run10Deadline).LocalDateTime
        if ($expires -le (Get-Date) -or $expires -gt (Get-Date).AddHours(48)) { throw 'Expired or excessive account lifetime.' }
    }
    foreach ($name in $accounts) {
        $until=if ($name -eq 'McmJoin' -and $Config.PSObject.Properties['Run10Deadline']) { $joinExpires } else { $expires }
        $filter = "(sAMAccountName=$name)"
        if ($opening -and !(Get-ADUser -LDAPFilter $filter)) {
            $pw = switch ($name) {
                McmAdmin { $Secrets.admin_password }
                McmJoin { $Secrets.join_password }
                hpcsubmit { $Secrets.submit_password }
                hpcdenied { $Secrets.deny_password }
            }
            New-ADUser -Name $name -SamAccountName $name -UserPrincipalName "$name@hpc.test" -Description $marker -Enabled $true -Path $ou -AccountPassword $pw -AccountExpirationDate $until
        }
        $user = Get-ADUser -Identity $name -Properties Description,MemberOf,PrimaryGroupID,AccountExpirationDate
        if ($Config.PSObject.Properties['Run10Deadline'] -and (!$user.AccountExpirationDate -or
            $user.AccountExpirationDate.ToUniversalTime().Ticks -ne $until.ToUniversalTime().Ticks)) {
            throw 'Unexpected site account expiration.'
        }
        $allowedGroup = if ($name -eq 'McmAdmin' -and $Config.PSObject.Properties['Run10Deadline']) {
            "CN=HpcOperators,$ou"
        }
        if ($user.DistinguishedName -ine "CN=$name,$ou" -or $user.Description -cne $marker -or
            $user.PrimaryGroupID -ne 513 -or @($user.MemberOf | Where-Object { $_ -and $_ -ine $allowedGroup }).Count -or
            (($opening -or $name -ne 'McmJoin') -and !$user.Enabled)) { throw 'Unexpected site user or privilege.' }
    }
    if ($Config.PSObject.Properties['Run10Deadline']) {
        # A single-purpose exchange group. Never add a user to an existing
        # unverified group or give the workstation new domain privileges.
        if ($opening -and !(Get-ADGroup -LDAPFilter '(sAMAccountName=HpcOperators)')) {
            New-ADGroup -Name HpcOperators -SamAccountName HpcOperators -Path $ou -Description $marker `
                -GroupScope Global -GroupCategory Security
        }
        $group=Get-ADGroup -Identity HpcOperators -Properties Description,MemberOf,Members
        $admin=Get-ADUser -Identity McmAdmin
        if ($group.DistinguishedName -ine "CN=HpcOperators,$ou" -or $group.Description -cne $marker -or
            $group.GroupScope -ne 'Global' -or $group.GroupCategory -ne 'Security' -or
            @($group.MemberOf | Where-Object { $_ }).Count) { throw 'Unexpected exchange group.' }
        if ($opening -and !$group.Members.Count) { Add-ADGroupMember -Identity $group -Members $admin }
        $operatorGroup=Get-ADGroup -Identity HpcOperators -Properties Members
        if ($operatorGroup.Members.Count -ne 1 -or $operatorGroup.Members[0] -ine $admin.DistinguishedName) {
            throw 'Unexpected exchange operators.'
        }
    }
    $join = Get-ADUser McmJoin
    if (!$opening) {
        if ($join.Enabled) { Disable-ADAccount $join -Confirm:$false }
        if ((Get-ADUser McmJoin).Enabled) { throw 'Join account still enabled.' }
    }
    if ($opening -and $Config.PSObject.Properties['Run10Deadline']) {
        Set-McmJoinFailsafe $marker $join.SID.Value $joinExpires
    }
    Sync-ForestDelegation -Action $Config.action -Ou $ou -Sid $join.SID
    if (!$opening) {
        $members = @(Get-ADComputer -SearchBase $ou -Filter *)
        $expected = if ($Config.PSObject.Properties['Run10Deadline']) { 'CL01,CM01,OPS01,SQL01' } else { 'CM01,SQL01' }
        if (($members.Name | Sort-Object) -join ',' -ne $expected) { throw 'Unexpected MCM membership.' }
        foreach ($member in $members) {
            if ($member.DistinguishedName -ine "CN=$($member.Name),$ou" -or !$member.Enabled -or $member.DNSHostName -ine "$($member.Name).hpc.test") { throw 'MCM member mismatch.' }
        }
    }
    [pscustomobject]@{ready=$true}
}

function Join-McmMachine {
    param($Config,$Secrets)
    $node = $Config.node
    if ($node -notin 'CM01','SQL01' -and !($Config.PSObject.Properties['Run10Deadline'] -and $node -in 'OPS01','CL01')) { throw 'Wrong site member.' }
    $ip = Get-NetIPAddress -IPAddress $Config.private_ips.$node -AddressFamily IPv4
    $dns = Get-DnsClientServerAddress -InterfaceIndex $ip.InterfaceIndex -AddressFamily IPv4
    if (($dns.ServerAddresses -join ',') -ne '10.77.0.4') { throw 'Expected AD DNS.' }
    $machine = Get-CimInstance Win32_ComputerSystem
    if ($machine.Name -ne $node -or ($machine.PartOfDomain -and $machine.Domain -ne 'hpc.test')) { throw 'Foreign member.' }
    if ($Config.action -eq 'DomainJoin') {
        Wait-LabMemberDirectory -Config $Config
        if (!$machine.PartOfDomain) {
            if ($machine.DomainRole -ne 2) { throw 'Unexpected machine role.' }
            $cred = [pscredential]::new('HPCLAB\McmJoin',$Secrets.join_password)
            Add-Type -AssemblyName System.DirectoryServices
            $root = [DirectoryServices.DirectoryEntry]::new('LDAP://DC01.hpc.test/DC=hpc,DC=test',
                $cred.UserName,$cred.GetNetworkCredential().Password,([DirectoryServices.AuthenticationTypes]'Secure,Signing,Sealing,ServerBind'))
            try {
                $search = [DirectoryServices.DirectorySearcher]::new($root)
                try {
                    $search.ClientTimeout = [timespan]::FromSeconds(30)
                    $search.ServerTimeLimit = [timespan]::FromSeconds(20)
                    $search.ReferralChasing = 'None'
                    $search.Filter = '(|(sAMAccountName={0}$)(dNSHostName={0}.hpc.test)(cn={0}))' -f $node
                    if ($search.FindOne()) { throw 'Refusing computer account reuse.' }
                } finally { $search.Dispose() }
            } finally { $root.Dispose() }
            $result = Add-Computer -DomainName hpc.test -Server DC01.hpc.test -OUPath 'OU=MCM,DC=hpc,DC=test' -Credential $cred -Force -PassThru
            if (!$result.HasSucceeded) { throw 'Join failed.' }
        }
        return [pscustomobject]@{reboot=(!$machine.PartOfDomain);boot=(Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().Ticks.ToString()}
    }
    if (!$machine.PartOfDomain -or $machine.DomainRole -ne 3) { throw 'Expected a domain member.' }
    Register-DnsClient
    Wait-LabMemberDirectory -Config $Config -Joined
    $sid = Get-LabMemberSid McmAdmin
    $group = 'S-1-5-32-544'
    $allowMcmAdmin = $node -eq 'CM01' -or ($node -eq 'OPS01' -and $Config.PSObject.Properties['Run10Deadline'])
    if ($allowMcmAdmin -and $sid -notin (Get-LocalGroupMember -SID $group).SID.Value) {
        Add-LocalGroupMember -SID $group -Member 'HPCLAB\McmAdmin'
    }
    $admins = @((Get-LocalGroupMember -SID $group).SID.Value)
    $domainSid = $sid -replace '-\d+$',''
    $forbidden = @((Get-LabMemberSid hpcsetup),(Get-LabMemberSid hpcjob),(Get-LabMemberSid McmJoin),
        "$domainSid-513",'S-1-1-0','S-1-5-11','S-1-5-32-545')
    if ($allowMcmAdmin -ne ($sid -in $admins) -or @($admins | Where-Object { $_ -in $forbidden }).Count) {
        throw 'Unexpected administrator membership.'
    }
    [pscustomobject]@{ready=$true}
}

function Start-McmJoin {
    param($Config,$Envelope)
    $secrets=$null
    try {
        if (![Environment]::Is64BitProcess -or ![Security.Principal.WindowsIdentity]::GetCurrent().IsSystem -or
            $Config.node -ne $env:COMPUTERNAME -or $Config.domain_fqdn -ne 'hpc.test' -or
            $Config.lab_id -cnotmatch '^hpcmcm08-[a-f0-9]{8}\z') { throw 'Unexpected site provisioning target.' }
        $secrets = Read-GuestEnvelope $Envelope $Config.recipient
        $data = switch ($Config.action) {
            Transport { Get-GuestTransport $Config }
            { $_ -in 'Directory','Seal' } { Set-McmDelegation $Config $secrets }
            { $_ -in 'DomainJoin','Member' } { Join-McmMachine $Config $secrets }
            Boot { [pscustomobject]@{boot=(Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().Ticks.ToString()} }
            default { throw 'Unexpected site provisioning action.' }
        }
        if ($null -eq $data -or $data -is [array]) { throw 'Inconclusive site bootstrap.' }
        $body = @{node=$Config.node;action=$Config.action;data=$data} | ConvertTo-Json -Compress -Depth 4
        Write-Output ('LAB_RESULT:' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($body)))
    } catch {
        Write-Output ('LAB_ERROR:{0} line={1} type={2} hresult={3}' -f $Config.action,
            $_.InvocationInfo.ScriptLineNumber,$_.Exception.GetType().Name,$_.Exception.HResult)
        exit 1
    } finally {
        if ($secrets) {
            foreach ($value in $secrets.PSObject.Properties) {
                if ($value.Value -is [securestring]) { $value.Value.Dispose() }
            }
        }
    }
}
