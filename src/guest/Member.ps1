# Windows PowerShell 5.1 on the three HPC VMs. The controller handles reboots.
# DNS remains managed by Terraform on the NIC, with no hosts or public resolver fallback.
function Assert-LabMemberNetwork {
    param([string]$Node, $Config)
    $addresses = @{ HN01='10.77.0.10'; CN01='10.77.0.11'; CN02='10.77.0.12' }
    if (!$addresses.ContainsKey($Node) -or $Config.node -ne $Node -or
        $Config.private_ips.$Node -ne $addresses[$Node] -or $Config.private_ips.DC01 -ne '10.77.0.4' -or
        $Config.domain_fqdn -ne 'hpc.test' -or $Config.domain_netbios -ne 'HPCLAB') {
        throw 'Unexpected member or domain inventory.'
    }
    $nic = @(Get-NetIPAddress -IPAddress $addresses[$Node] -AddressFamily IPv4 -ErrorAction Stop)
    if ($nic.Count -ne 1 -or $nic[0].AddressState -ne 'Preferred') { throw 'Incorrect private member IP.' }
    $dns = Get-DnsClientServerAddress -InterfaceIndex $nic[0].InterfaceIndex -AddressFamily IPv4 -ErrorAction Stop
    if ((@($dns.ServerAddresses) -join ',') -ne '10.77.0.4') { throw 'Member must use DC01 for DNS.' }
}

# https://learn.microsoft.com/en-us/powershell/module/dnsclient/resolve-dnsname?view=windowsserver2025-ps
function Test-LabDnsAddress {
    param([string]$Fqdn, [string]$Address)
    $answers = Resolve-DnsName -Name "$Fqdn." -Server 10.77.0.4 -Type A -DnsOnly -NoHostsFile -ErrorAction Stop
    $ips = @($answers | Where-Object Type -eq A | ForEach-Object { $_.IPAddress })
    return ($ips.Count -eq 1 -and $ips[0] -eq $Address)
}

function Wait-LabMemberDirectory {
    param($Config, [switch]$Joined)
    $node = $Config.node
    # https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.management/test-computersecurechannel?view=powershell-5.1
    for ($i=0; $i -lt 24; $i++) {
        try {
            $srv = @(Resolve-DnsName -Name '_ldap._tcp.dc._msdcs.hpc.test.' -Server 10.77.0.4 `
                -Type SRV -DnsOnly -NoHostsFile -ErrorAction Stop | Where-Object Type -eq SRV)
            if ($srv.Count -ne 1 -or $srv[0].NameTarget.TrimEnd('.') -ne 'DC01.hpc.test' -or
                $srv[0].Port -ne 389 -or !(Test-LabDnsAddress 'DC01.hpc.test' '10.77.0.4')) {
                throw 'Expected a single lab domain controller.'
            }
            if ($Joined) {
                if (!(Test-LabDnsAddress "$node.hpc.test" $Config.private_ips.$node) -or
                    !(Test-ComputerSecureChannel -Server 'DC01.hpc.test' -ErrorAction Stop)) {
                    throw 'Member DNS or secure channel is not ready.'
                }
            }
            return
        } catch {
            if ($i -eq 23) { throw 'Unable to verify AD DNS or member trust.' }
            Start-Sleep -Seconds 5
        }
    }
}

# Only first joins. A previous object needs manual reconciliation, never automatic reuse.
# https://learn.microsoft.com/en-us/windows-server/identity/ad-ds/manage/active-directory-domain-join-permissions
# https://learn.microsoft.com/en-us/dotnet/api/system.directoryservices.authenticationtypes
function Assert-LabFreshComputer {
    # Run 09 also uses this read-only LDAP guard. Client access and join
    # remain separate from the three HPC server administrator assignments.
    param([ValidateSet('HN01','CN01','CN02','CL01')][string]$Node, [pscredential]$Credential)
    Add-Type -AssemblyName System.DirectoryServices
    $flags = [DirectoryServices.AuthenticationTypes]'Secure,Signing,Sealing,ServerBind'
    $root = [DirectoryServices.DirectoryEntry]::new(
        'LDAP://DC01.hpc.test/DC=hpc,DC=test', $Credential.UserName,
        $Credential.GetNetworkCredential().Password, $flags)
    try {
        $search = [DirectoryServices.DirectorySearcher]::new($root)
        try {
            $search.ClientTimeout = [timespan]::FromSeconds(30)
            $search.ServerTimeLimit = [timespan]::FromSeconds(20)
            $search.ReferralChasing = 'None'
            $search.Filter = '(|(sAMAccountName={0}$)(&(objectCategory=computer)(|(cn={0})(dNSHostName={0}.hpc.test))))' -f $Node
            $null = $search.PropertiesToLoad.Add('distinguishedName')
            if ($null -ne $search.FindOne()) { throw 'Existing computer name. Refusing account reuse.' }
        } finally { $search.Dispose() }
    } finally { $root.Dispose() }
}

function Get-LabMemberSid {
    param([string]$Name)
    $account = [Security.Principal.NTAccount]::new('HPCLAB', $Name)
    return $account.Translate([Security.Principal.SecurityIdentifier]).Value
}

# https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.localaccounts/add-localgroupmember?view=powershell-5.1
function Initialize-LabMemberAccess {
    $setup = Get-LabMemberSid 'hpcsetup'
    $job = Get-LabMemberSid 'hpcjob'
    if ($job -notmatch '^(S-1-5-21-\d+-\d+-\d+)-\d+$') { throw 'Invalid domain job identity.' }
    $domainSid = $Matches[1]
    if ($setup -eq $job -or !$setup.StartsWith("$domainSid-")) { throw 'Invalid domain setup identity.' }
    # The DC also verifies domain group membership. Reject broad local grants.
    $forbidden = @($job,"$domainSid-513",'S-1-1-0','S-1-5-11','S-1-5-32-545')
    $admins = @(Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction Stop | ForEach-Object { $_.SID.Value })
    if (@($admins | Where-Object { $_ -in $forbidden }).Count) { throw 'Unexpected job administrator grant.' }
    if ($setup -notin $admins) {
        Add-LocalGroupMember -SID 'S-1-5-32-544' -Member 'HPCLAB\hpcsetup' -ErrorAction Stop
        $admins = @(Get-LocalGroupMember -SID 'S-1-5-32-544' -ErrorAction Stop | ForEach-Object { $_.SID.Value })
    }
    if ($setup -notin $admins -or @($admins | Where-Object { $_ -in $forbidden }).Count) {
        throw 'Local administrator membership could not be verified.'
    }
}

function Invoke-LabMember {
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateSet('DomainJoin','Member')][string]$Action,
          [Parameter(Mandatory)]$Config, $Secrets)
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    $node = $env:COMPUTERNAME
    Assert-LabMemberNetwork -Node $node -Config $Config
    $system = Get-CimInstance Win32_ComputerSystem
    if ($system.Name -ne $node -or $system.DomainRole -notin 2,3 -or
        ($system.PartOfDomain -and $system.Domain -ne 'hpc.test')) {
        throw 'Unexpected server role or foreign domain.'
    }
    if ($Action -eq 'DomainJoin') {
        $boot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().Ticks.ToString()
        Wait-LabMemberDirectory -Config $Config
        if (!$system.PartOfDomain) {
            if ($system.DomainRole -ne 2) { throw 'Expected a standalone server.' }
            $password = $Secrets.join_password.Copy()
            try {
                $cred = [pscredential]::new('HPCLAB\hpcjoin', $password)
                Assert-LabFreshComputer -Node $node -Credential $cred
                # https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.management/add-computer?view=powershell-5.1
                $result = Add-Computer -DomainName 'hpc.test' -Server 'DC01.hpc.test' -OUPath 'OU=HPC,DC=hpc,DC=test' `
                    -Credential $cred -Force -PassThru -ErrorAction Stop
                if (!$result.HasSucceeded) { throw 'Domain join did not succeed.' }
            } finally { $password.Dispose() }
        }
        return [pscustomobject]@{boot=$boot; reboot=(!$system.PartOfDomain)}
    }
    if (!$system.PartOfDomain -or $system.DomainRole -ne 3) { throw 'Expected a joined member server.' }
    $null = Register-DnsClient -ErrorAction Stop
    Wait-LabMemberDirectory -Config $Config -Joined
    Initialize-LabMemberAccess
    return [pscustomobject]@{ready=$true; domain='hpc.test'; node=$node}
}
