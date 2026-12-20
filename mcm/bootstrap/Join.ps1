# Loaded only by the operator's restricted bootstrap. Windows PowerShell, LocalSystem.
# https://learn.microsoft.com/windows-server/identity/ad-ds/manage/active-directory-domain-join-permissions
function Set-McmDelegation {
    param($Config,$Secrets)
    Add-Type -AssemblyName System.DirectoryServices
    $ou = 'OU=MCM,DC=hpc,DC=test'
    $marker = "Run08 $($Config.lab_id)"
    if ($env:COMPUTERNAME -ne 'DC01' -or (Get-ADDomain -Server 'DC01.hpc.test').PDCEmulator -ne 'DC01.hpc.test') {
        throw 'Not the lab DC.'
    }
    $opening = $Config.action -eq 'Directory'
    if ($opening -and !(Get-ADOrganizationalUnit -LDAPFilter '(ou=MCM)' -SearchBase 'DC=hpc,DC=test')) {
        New-ADOrganizationalUnit -Name MCM -Path 'DC=hpc,DC=test' -Description $marker -ProtectedFromAccidentalDeletion $true
    }
    if ((Get-ADOrganizationalUnit $ou -Properties Description).Description -cne $marker) { throw 'Foreign OU.' }
    foreach ($name in 'McmAdmin','McmJoin') {
        $filter = "(sAMAccountName=$name)"
        if ($opening -and !(Get-ADUser -LDAPFilter $filter)) {
            $pw = if ($name -eq 'McmAdmin') { $Secrets.admin_password } else { $Secrets.join_password }
            New-ADUser -Name $name -SamAccountName $name -UserPrincipalName "$name@hpc.test" -Description $marker -Enabled $true -Path $ou -AccountPassword $pw -AccountExpirationDate (Get-Date).AddDays(1)
        }
        $user = Get-ADUser -Identity $name -Properties Description,MemberOf,PrimaryGroupID
        if ($user.DistinguishedName -ine "CN=$name,$ou" -or $user.Description -cne $marker -or
            $user.PrimaryGroupID -ne 513 -or @($user.MemberOf | Where-Object { $_ }).Count -or
            (($opening -or $name -eq 'McmAdmin') -and !$user.Enabled)) { throw 'Unexpected site user or privilege.' }
    }
    $join = Get-ADUser McmJoin
    if (!$opening) {
        if ($join.Enabled) { Disable-ADAccount $join -Confirm:$false }
        if ((Get-ADUser McmJoin).Enabled) { throw 'Join account still enabled.' }
    }
    Sync-ForestDelegation -Action $Config.action -Ou $ou -Sid $join.SID
    if (!$opening) {
        $members = @(Get-ADComputer -SearchBase $ou -Filter *)
        if (($members.Name | Sort-Object) -join ',' -ne 'CM01,SQL01') { throw 'Unexpected MCM membership.' }
        foreach ($member in $members) {
            if ($member.DistinguishedName -ine "CN=$($member.Name),$ou" -or !$member.Enabled -or $member.DNSHostName -ine "$($member.Name).hpc.test") { throw 'MCM member mismatch.' }
        }
    }
    [pscustomobject]@{ready=$true}
}

function Join-McmMachine {
    param($Config,$Secrets)
    $node = $Config.node
    if ($node -notin 'CM01','SQL01') { throw 'Wrong site member.' }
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
    if ($node -eq 'CM01' -and $sid -notin (Get-LocalGroupMember -SID $group).SID.Value) {
        Add-LocalGroupMember -SID $group -Member 'HPCLAB\McmAdmin'
    }
    $admins = @((Get-LocalGroupMember -SID $group).SID.Value)
    $domainSid = $sid -replace '-\d+$',''
    $forbidden = @((Get-LabMemberSid hpcsetup),(Get-LabMemberSid hpcjob),(Get-LabMemberSid McmJoin),
        "$domainSid-513",'S-1-1-0','S-1-5-11','S-1-5-32-545')
    if (($node -eq 'CM01') -ne ($sid -in $admins) -or @($admins | Where-Object { $_ -in $forbidden }).Count) {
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
