# Windows PowerShell 5.1, SYSTEM on DC01 or CL01. Run after the Run 07 OU
# has been sealed. The three HPC computer objects and their ACEs stay intact.
# https://learn.microsoft.com/windows-server/identity/ad-ds/manage/active-directory-domain-join-permissions
function Assert-ClientDirectorySystem {
    if (![Environment]::Is64BitProcess -or ![Security.Principal.WindowsIdentity]::GetCurrent().IsSystem) {
        throw 'Client directory operations require x64 SYSTEM.'
    }
}

# Base identity checks also apply during emergency cleanup. Additional privilege
# checks must not prevent disabling an account if its group membership changed.
function Get-ClientDirectoryAccount {
    param([ValidateSet('hpcsubmit09','hpcdeny09','hpcjoin09')]$Name,$Marker,[switch]$Optional)
    $attrs = 'Description','MemberOf','PrimaryGroupID','AccountExpirationDate','SIDHistory','adminCount'
    $accounts = @(Get-ADUser -Server 'DC01.hpc.test' -LDAPFilter "(sAMAccountName=$Name)" -Properties $attrs)
    if (!$accounts.Count -and $Optional) { return }
    if ($accounts.Count -ne 1 -or $accounts[0].SamAccountName -ne $Name -or
        $accounts[0].DistinguishedName -ne "CN=$Name,CN=Users,DC=hpc,DC=test" -or
        $accounts[0].UserPrincipalName -ne "$Name@hpc.test" -or $accounts[0].Description -cne $Marker) {
        throw "Missing or foreign Run 09 account $Name."
    }
    $accounts[0]
}

function Assert-ClientDirectoryUser {
    param($Account,[string]$DomainSid,[bool]$Enabled)
    # Optional LDAP attributes may be omitted on a new account.
    $optional = $Account | Select-Object SIDHistory,adminCount
    if ($Account.SID.Value -notmatch "^$DomainSid-[1-9]\d{3,}\z" -or
        $Account.PrimaryGroupID -ne 513 -or @($Account.MemberOf | Where-Object { $_ }).Count -or
        @($optional.SIDHistory | Where-Object { $_ }).Count -or $optional.adminCount -eq 1 -or
        $Account.Enabled -ne $Enabled) { throw 'Unexpected Run 09 account state or privileges.' }
    if ($Enabled) {
        $hours = if ($Account.SamAccountName -eq 'hpcjoin09') { 1 } else { 12 }
        if (!$Account.AccountExpirationDate -or $Account.AccountExpirationDate -le (Get-Date) -or
            $Account.AccountExpirationDate -gt (Get-Date).AddHours($hours)) {
            throw 'Unexpected Run 09 account lifetime.'
        }
    }
}

# Try all revocations even when one fails. Sealing precedes computer discovery,
# reboot and secure-channel validation, including a failed first-time join.
function Close-ClientDirectory {
    param($Ou,$Marker,[switch]$All)
    $failed = @()
    $names = if ($All) { 'hpcjoin09','hpcsubmit09','hpcdeny09' } else { 'hpcjoin09' }
    foreach ($name in $names) {
        try {
            $account = Get-ClientDirectoryAccount $name $Marker -Optional
            if (!$account) { continue }
            try {
                if ($account.Enabled) {
                    Disable-ADAccount -Server 'DC01.hpc.test' -Identity $account.SID.Value -Confirm:$false
                    if ((Get-ClientDirectoryAccount $name $Marker).Enabled) { throw 'Still enabled.' }
                }
            } finally {
                if ($name -eq 'hpcjoin09') { Sync-ForestDelegation Seal $Ou $account.SID }
            }
        } catch { $failed += $name }
    }
    if ($failed.Count) { throw "Verify Run 09 revocation on DC01 for $($failed -join ', ')." }
}

function Invoke-ClientDc {
    param($Config,$Secrets)
    $action = $Config.action
    $base = 'DC=hpc,DC=test'
    $ou = "OU=HPCClients,$base"
    $marker = "HPC client lab $($Config.lab_id)"
    $creating = $action -eq 'ClientDirectory'
    $closing = $action -in 'ClientSeal','ClientDisable'

    # Keep cleanup independent of HPC health, DNS registration of CL01, and
    # the original server OU. Never mutate the accounts of another lab.
    Import-Module ActiveDirectory
    $domain = Get-ADDomain -Server 'DC01.hpc.test'
    if ($domain.DNSRoot -ne 'hpc.test' -or $domain.Forest -ne 'hpc.test' -or
        $domain.NetBIOSName -ne 'HPCLAB' -or $domain.PDCEmulator -ne 'DC01.hpc.test' -or
        $domain.DomainSID.Value -notmatch '^S-1-5-21-\d+-\d+-\d+$') { throw 'Unexpected client forest.' }
    if ($action -eq 'ClientGroups') {
        $groups = foreach ($name in 'hpcsubmit09','hpcdeny09') {
            $expected = if ($name -eq 'hpcsubmit09') { $Config.submitSid } else { $Config.denySid }
            $account = Get-ClientDirectoryAccount $name $marker
            if ($account.SID.Value -cne $expected) { throw 'Changed account for group lookup.' }
            # tokenGroups is constructed and needs a base read on the user DN.
            Add-Type -AssemblyName System.DirectoryServices
            $entry = [DirectoryServices.DirectoryEntry]::new("LDAP://DC01.hpc.test/$($account.DistinguishedName)")
            try {
                $entry.PSBase.RefreshCache([string[]]@('objectSid','tokenGroups'))
                $properties = $entry.PSBase.Properties
                $actual = [Security.Principal.SecurityIdentifier]::new([byte[]]$properties['objectSid'][0],0)
                if ($actual.Value -cne $expected) { throw 'Changed directory identity.' }
                $values = @(foreach ($bytes in $properties['tokenGroups']) {
                    [Security.Principal.SecurityIdentifier]::new([byte[]]$bytes,0).Value
                })
            } finally { $entry.PSBase.Dispose() }
            if ("$($domain.DomainSID.Value)-513" -notin $values) { throw 'Missing Domain Users.' }
            $values
        }
        return [pscustomobject]@{ready=$true;groupSids=@($groups | Sort-Object -Unique)}
    }
    if (!$closing) {
        $baseline = Invoke-LabForest -Action DirectoryCheck -Config $Config -Secrets @{}
        if (!$baseline.sealed -or !$baseline.ready -or $baseline.quota -ne 0) { throw 'Seal the HPC OU first.' }
    }
    $lookup = @{
        Server='DC01.hpc.test'; SearchBase=$base; SearchScope='OneLevel'; LDAPFilter='(ou=HPCClients)'
        Properties='Description','ProtectedFromAccidentalDeletion'
    }
    $found = @(Get-ADOrganizationalUnit @lookup)
    if ($closing) {
        if (!$found.Count -or ($found.Count -eq 1 -and $found[0].DistinguishedName -eq $ou -and
            $found[0].Description -ceq $marker)) {
            Close-ClientDirectory $ou $marker -All:($action -eq 'ClientDisable')
            return [pscustomobject]@{ready=$true;sealed=$true;disabled=($action -eq 'ClientDisable')}
        }
        throw 'Foreign client OU during revocation.'
    }

    $fields = [ordered]@{
        hpcsubmit09='submit_password'; hpcdeny09='deny_password'; hpcjoin09='client_join_password'
    }
    $fresh = $creating -and !$found.Count
    if ($fresh) {
        foreach ($name in $fields.Keys) {
            $key = $fields[$name]
            if ($Secrets.$key -isnot [securestring] -or $Secrets.$key.Length -lt 20) { throw 'Expected protected client credentials.' }
            if (Get-ClientDirectoryAccount $name $marker -Optional) { throw 'Client accounts already exist.' }
        }
        New-ADOrganizationalUnit -Server 'DC01.hpc.test' -Name 'HPCClients' -Path $base `
            -Description $marker -ProtectedFromAccidentalDeletion $true
        $found = @(Get-ADOrganizationalUnit @lookup)
    }
    if ($found.Count -ne 1 -or $found[0].DistinguishedName -ne $ou -or
        $found[0].Description -cne $marker -or !$found[0].ProtectedFromAccidentalDeletion) {
        throw 'Unexpected client OU.'
    }

    $accounts = @{}
    try {
        # Only a fresh OU permits account creation. Retries never reset a
        # password, extend a deadline, recreate an account or re-enable a user.
        foreach ($name in $fields.Keys) {
            if ($fresh) {
                $key = $fields[$name]
                $expiry = if ($name -eq 'hpcjoin09') { (Get-Date).AddMinutes(30) } else { (Get-Date).AddHours(12) }
                New-ADUser -Server 'DC01.hpc.test' -Name $name -SamAccountName $name -Path "CN=Users,$base" `
                    -Description $marker -UserPrincipalName "$name@hpc.test" -AccountPassword $Secrets.$key `
                    -Enabled $true -ChangePasswordAtLogon $false -AccountExpirationDate $expiry
            }
            $account = Get-ClientDirectoryAccount $name $marker
            Assert-ClientDirectoryUser $account $domain.DomainSID.Value ($creating -or $name -ne 'hpcjoin09')
            $accounts[$name] = $account
        }
        if (@($accounts.Values | ForEach-Object { $_.SID.Value } | Sort-Object -Unique).Count -ne 3) {
            throw 'Run 09 accounts must have distinct SIDs.'
        }
        $computers = @(Get-ADComputer -Server 'DC01.hpc.test' -SearchBase $ou -Filter '*')
        $join = $accounts.hpcjoin09
        if ($creating) {
            if ($computers.Count) { throw 'Existing client computer. Check the join before resuming.' }
            Sync-ForestDelegation Directory $ou $join.SID
        } else {
            Sync-ForestDelegation DirectoryCheck $ou $join.SID
            if ($computers.Count -ne 1 -or !$computers[0].Enabled -or $computers[0].Name -ne 'CL01' -or
                $computers[0].DNSHostName -ne 'CL01.hpc.test' -or $computers[0].DistinguishedName -ne "CN=CL01,$ou") {
                throw 'Expected only CL01 in the client OU.'
            }
        }
    } catch {
        if ($creating) { Close-ClientDirectory $ou $marker -All:$fresh }
        throw
    }
    [pscustomobject]@{
        ready=$true;sealed=(!$creating)
        submitSid=$accounts.hpcsubmit09.SID.Value;denySid=$accounts.hpcdeny09.SID.Value
    }
}

function Get-ClientMemberRights {
    $submit = Get-LabMemberSid 'hpcsubmit09'
    $deny = Get-LabMemberSid 'hpcdeny09'
    if ($submit -notmatch '^(S-1-5-21-\d+-\d+-\d+)-[1-9]\d{3,}\z') { throw 'Invalid submitter identity.' }
    $domain = $Matches[1]
    if ($deny -eq $submit -or $deny -notmatch "^$domain-[1-9]\d{3,}\z") { throw 'Invalid negative control identity.' }
    # Domain Admins is added by Windows during domain join. No other domain
    # principal (including hpcsetup) needs local administration on this VM.
    $admins = @(Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction Stop | ForEach-Object { $_.SID.Value })
    foreach ($sid in $admins) {
        if (($sid.StartsWith("$domain-") -and $sid -ne "$domain-512") -or
            $sid -in 'S-1-1-0','S-1-5-11','S-1-5-32-545','S-1-5-4') {
            throw 'Unapproved local administrator grant on CL01.'
        }
    }
    [pscustomobject]@{ready=$true;node='CL01';submitSid=$submit;denySid=$deny}
}

function Invoke-ClientDirectory {
    param($Config,$Secrets)
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    Assert-ClientDirectorySystem
    $node = switch ($Config.action) {
        { $_ -in 'ClientDirectory','ClientSeal','ClientDirectoryCheck','ClientGroups','ClientDisable' } { 'DC01' }
        { $_ -in 'ClientJoin','ClientMember' } { 'CL01' }
        default { throw 'Unknown client directory action.' }
    }
    if ($Config.node -cne $node -or $env:COMPUTERNAME -cne $node -or
        $Config.domain_fqdn -ne 'hpc.test' -or $Config.domain_netbios -ne 'HPCLAB' -or
        $Config.private_ips.CL01 -ne '10.77.0.20' -or $Config.private_ips.DC01 -ne '10.77.0.4' -or
        $Config.private_ips.HN01 -ne '10.77.0.10' -or $Config.lab_id -cnotmatch '^[a-z0-9-]{3,48}\z') {
        throw 'Unexpected Run 09 target.'
    }
    $machine = Get-CimInstance Win32_ComputerSystem
    if ($machine.Name -ne $node -or ($machine.PartOfDomain -and $machine.Domain -ne 'hpc.test')) {
        throw 'Unexpected server or foreign domain.'
    }
    if ($node -eq 'DC01') {
        if (!$machine.PartOfDomain -or $machine.DomainRole -ne 5) { throw 'Expected the isolated PDC.' }
        return Invoke-ClientDc $Config $Secrets
    }
    $nic = @(Get-NetIPAddress -IPAddress '10.77.0.20' -AddressFamily IPv4 -ErrorAction Stop)
    if ($nic.Count -ne 1 -or $nic[0].AddressState -ne 'Preferred' -or
        ((Get-DnsClientServerAddress -InterfaceIndex $nic[0].InterfaceIndex -AddressFamily IPv4).ServerAddresses -join ',') -ne '10.77.0.4') {
        throw 'CL01 needs its own private address and DC01 DNS only.'
    }
    if ($Config.action -eq 'ClientJoin') {
        if ($machine.DomainRole -ne $(if ($machine.PartOfDomain) {3} else {2})) { throw 'Unexpected CL01 domain role.' }
        $null = Initialize-Guest $Config
        $boot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().Ticks.ToString()
        Wait-LabMemberDirectory -Config $Config
        if (!$machine.PartOfDomain) {
            if ($Secrets.client_join_password -isnot [securestring] -or $Secrets.client_join_password.Length -lt 20) {
                throw 'Expected protected client join credential.'
            }
            $password = $Secrets.client_join_password.Copy()
            try {
                $cred = [pscredential]::new('HPCLAB\hpcjoin09',$password)
                Assert-LabFreshComputer -Node 'CL01' -Credential $cred
                $result = Add-Computer -DomainName 'hpc.test' -Server 'DC01.hpc.test' `
                    -OUPath 'OU=HPCClients,DC=hpc,DC=test' -Credential $cred -Force -PassThru -ErrorAction Stop
                if (!$result.HasSucceeded) { throw 'Client join failed.' }
            } finally { $password.Dispose() }
        }
        return [pscustomobject]@{ready=$true;boot=$boot;reboot=(!$machine.PartOfDomain)}
    }
    if (!$machine.PartOfDomain -or $machine.DomainRole -ne 3) { throw 'Expected CL01 to be joined.' }
    $null = Register-DnsClient -ErrorAction Stop
    Wait-LabMemberDirectory -Config $Config -Joined
    if (!(Test-LabDnsAddress 'HN01.hpc.test' '10.77.0.10')) { throw 'Unexpected head DNS record on CL01.' }
    Get-ClientMemberRights
}
