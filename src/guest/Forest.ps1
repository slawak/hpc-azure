# Windows PowerShell 5.1. SYSTEM on the dedicated DC only. Never accept an external forest.
# https://learn.microsoft.com/azure/virtual-machines/windows/azure-to-guest-disk-mapping
# https://learn.microsoft.com/azure/virtual-machines/instance-metadata-service
function Get-ForestMetadata {
    $request = [Net.HttpWebRequest]::Create(
        'http://169.254.169.254/metadata/instance/compute?api-version=2021-12-13')
    $request.Proxy = $null
    $request.AllowAutoRedirect = $false
    $request.Headers.Add('Metadata','true')
    $request.Timeout = $request.ReadWriteTimeout = 10000
    $response = $request.GetResponse()
    try {
        $reader = [IO.StreamReader]::new($response.GetResponseStream())
        try { return ($reader.ReadToEnd() | ConvertFrom-Json) }
        finally { $reader.Dispose() }
    } finally { $response.Dispose() }
}

function Assert-ForestDisk {
    param($Config,$Metadata,$Disk,$Drives)
    $attached = @($Metadata.storageProfile.dataDisks)
    if ($Metadata.name -ne "$($Config.lab_id)-dc01" -or $attached.Count -ne 1 -or
        [string]$attached[0].lun -ne '0' -or [string]$attached[0].diskSizeGB -ne '32' -or
        $attached[0].caching -ne 'None' -or $attached[0].name -ne "disk-$($Config.lab_id)-adds") {
        throw 'Unexpected DC VM or Azure data disk.'
    }
    $matchesLun = @($Drives | Where-Object {
        $_.Index -eq $Disk.Number -and $_.InterfaceType -eq 'SCSI' -and [string]$_.SCSILogicalUnit -eq '0'
    })
    if ($matchesLun.Count -ne 1 -or $Disk.Size -ne 32GB -or $Disk.IsBoot -or $Disk.IsSystem -or
        $Disk.PartitionStyle -ne 'RAW' -or $Disk.IsReadOnly) {
        throw 'Only the fresh SCSI LUN 0 disk is eligible.'
    }
}

# https://learn.microsoft.com/azure/architecture/reference-architectures/identity/adds-extend-domain
function Initialize-ForestDisk {
    param($Config)
    $disks = @(Get-Disk | Where-Object { !$_.IsBoot -and !$_.IsSystem -and $_.Size -eq 32GB })
    if ($disks.Count -ne 1 -or (Get-PSDrive -Name F -ErrorAction SilentlyContinue) -or
        (Get-Volume | Where-Object { $_.DriveLetter -eq 'F' })) { throw 'Ambiguous AD data disk or F: in use.' }
    $disk = $disks[0]
    Assert-ForestDisk -Config $Config -Metadata (Get-ForestMetadata) -Disk $disk -Drives (Get-CimInstance Win32_DiskDrive)
    if ($disk.IsOffline) { Set-Disk -Number $disk.Number -IsOffline $false }
    # Never clear or reformat a used disk, even after an interrupted promotion.
    Initialize-Disk -Number $disk.Number -PartitionStyle GPT -Confirm:$false
    $partition = New-Partition -DiskNumber $disk.Number -UseMaximumSize -DriveLetter F
    $null = $partition | Format-Volume -FileSystem NTFS -NewFileSystemLabel 'HPCADDS' -Confirm:$false
    $volume = Get-Volume -DriveLetter F
    if ($volume.FileSystem -ne 'NTFS' -or $volume.FileSystemLabel -ne 'HPCADDS') {
        throw 'Unexpected AD data volume.'
    }
}

# https://learn.microsoft.com/en-us/powershell/module/addsdeployment/install-addsforest?view=windowsserver2025-ps
function Install-ForestRoot {
    param($Config,$Secrets,$Receipt,$Boot)
    if ($Secrets.dsrm_password -isnot [securestring] -or !$Secrets.dsrm_password.Length) { throw 'Missing DSRM password.' }
    $record = @{lab=$Config.lab_id;boot=$Boot;completed=$false}
    $record | ConvertTo-Json | Set-Content -LiteralPath $Receipt -Encoding ASCII
    Initialize-ForestDisk $Config
    $feature = Install-WindowsFeature -Name AD-Domain-Services,DNS -IncludeManagementTools
    if (!$feature.Success -or $feature.RestartNeeded -eq 'Yes') {
        throw 'Review AD role installation and reboot state.'
    }
    Import-Module ADDSDeployment
    $params = @{
        DomainName='hpc.test'; DomainNetbiosName='HPCLAB'
        InstallDns=$true; CreateDnsDelegation=$false
        DatabasePath='F:\NTDS'; LogPath='F:\NTDSLogs'; SysvolPath='F:\SYSVOL'
        SafeModeAdministratorPassword=$Secrets.dsrm_password; NoRebootOnCompletion=$true; Force=$true
    }
    # The controller issues the required restart as a separate ARM operation.
    $null = Install-ADDSForest @params -ErrorAction Stop
    $record.completed=$true
    $record | ConvertTo-Json | Set-Content -LiteralPath $Receipt -Encoding ASCII
}

function Assert-ForestReady {
    param($InterfaceIndex,[switch]$ConfigureDns)
    foreach ($service in 'NTDS','ADWS','DNS','Netlogon') {
        (Get-Service $service).WaitForStatus('Running',[timespan]::FromMinutes(3))
    }
    Import-Module DnsServer
    Import-Module ActiveDirectory
    if ($ConfigureDns) {
        # https://learn.microsoft.com/azure/virtual-network/virtual-networks-name-resolution-for-vms-and-role-instances
        Set-DnsServerForwarder -IPAddress '168.63.129.16' -UseRootHint $false -Confirm:$false
        Set-DnsClientServerAddress -InterfaceIndex $InterfaceIndex -ServerAddresses '10.77.0.4'
        Register-DnsClient
    }
    # ADWS can report Running before it accepts directory queries.
    for ($i=0; $i -lt 36; $i++) {
        try {
            $domain = Get-ADDomain -Server 'DC01.hpc.test' -ErrorAction Stop
            break
        } catch {
            if ($i -eq 35) { throw 'AD Web Services is not ready.' }
            Start-Sleep -Seconds 5
        }
    }
    if ($domain.DNSRoot -ne 'hpc.test' -or $domain.Forest -ne 'hpc.test' -or
        $domain.NetBIOSName -ne 'HPCLAB' -or $domain.PDCEmulator -ne 'DC01.hpc.test') {
        throw 'Unexpected forest identity.'
    }
    $dns = Get-DnsClientServerAddress -InterfaceIndex $InterfaceIndex -AddressFamily IPv4
    if (($dns.ServerAddresses -join ',') -ne '10.77.0.4' -or
        ((Get-DnsServerForwarder).IPAddress -join ',') -ne '168.63.129.16') {
        throw 'DNS client or forwarder drift.'
    }
    for ($i=0; $i -lt 36; $i++) {
        $shares = @(Get-SmbShare | Where-Object { $_.Name -in 'NETLOGON','SYSVOL' })
        $records = @(Resolve-DnsName '_ldap._tcp.dc._msdcs.hpc.test' -Type SRV -Server '10.77.0.4' `
            -DnsOnly -ErrorAction SilentlyContinue | Where-Object { $_.Type -eq 'SRV' })
        if ($shares.Count -eq 2 -and @($records | Where-Object {
            $_.NameTarget.TrimEnd('.') -eq 'DC01.hpc.test' -and $_.Port -eq 389
        }).Count -eq 1) { return }
        Start-Sleep -Seconds 5
    }
    throw 'DC shares or DNS locator missing.'
}

# Only create regular users in CN=Users, never add them to privileged groups.
function Get-ForestAccount {
    param([ValidateSet('hpcsetup','hpcjob','hpcjoin')]$Name,$Marker,[securestring]$InitialPassword)
    $base = 'CN=Users,DC=hpc,DC=test'
    $query = @{Server='DC01.hpc.test'; LDAPFilter="(sAMAccountName=$Name)"; Properties='Description','MemberOf','PrimaryGroupID'}
    $accounts = @(Get-ADUser @query)
    if (!$accounts.Count -and $InitialPassword) {
        $params = @{
            Server='DC01.hpc.test'; Name=$Name; SamAccountName=$Name; Path=$base
            Description=$Marker; UserPrincipalName="$Name@hpc.test"
            AccountPassword=$InitialPassword
            Enabled=$true; ChangePasswordAtLogon=$false
        }
        if ($Name -eq 'hpcjoin') { $params.AccountExpirationDate=(Get-Date).AddDays(1) }
        New-ADUser @params
        $accounts = @(Get-ADUser @query)
    }
    if ($accounts.Count -ne 1 -or $accounts[0].DistinguishedName -ne "CN=$Name,$base" -or
        $accounts[0].UserPrincipalName -ne "$Name@hpc.test" -or $accounts[0].Description -ne $Marker -or
        $accounts[0].PrimaryGroupID -ne 513 -or @($accounts[0].MemberOf | Where-Object { $_ }).Count -or
        ($Name -ne 'hpcjoin' -and !$accounts[0].Enabled)) { throw "Missing or unexpected $Name account." }
    return $accounts[0]
}

# https://learn.microsoft.com/windows-server/identity/ad-ds/manage/active-directory-domain-join-permissions
# Object-specific CreateChild for the computer class only, on this OU only.
function Sync-ForestDelegation {
    param($Action,$Ou,$Sid)
    # https://learn.microsoft.com/windows/win32/adschema/c-computer
    $computer = [guid]'bf967a86-0de6-11d0-a285-00aa003049e2'
    $rule = [DirectoryServices.ActiveDirectoryAccessRule]::new($Sid,'CreateChild','Allow',$computer,'None')
    $entry = [DirectoryServices.DirectoryEntry]::new("LDAP://DC01.hpc.test/$Ou")
    try {
        $entry.PSBase.Options.SecurityMasks = 'Dacl'
        $acl = $entry.PSBase.ObjectSecurity
        if ($Action -eq 'Directory') {
            $acl.AddAccessRule($rule)
        } elseif ($Action -eq 'Seal') {
            $acl.RemoveAccessRuleSpecific($rule)
        }
        if ($Action -ne 'DirectoryCheck') {
            $entry.PSBase.ObjectSecurity = $acl
            $entry.PSBase.CommitChanges()
            $entry.PSBase.RefreshCache()
        }
        $access = $entry.PSBase.ObjectSecurity.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])
        $rules = @($access | Where-Object { $_.IdentityReference.Value -eq $Sid.Value })
        if ($Action -eq 'Directory') {
            if ($rules.Count -ne 1 -or $rules[0].ObjectType -ne $computer -or
                $rules[0].ActiveDirectoryRights -ne 'CreateChild' -or
                $rules[0].AccessControlType -ne 'Allow' -or $rules[0].InheritanceType -ne 'None') {
                throw 'Expected a single computer delegation.'
            }
        } elseif ($rules.Count) { throw 'Join delegation remains.' }
    } finally { $entry.PSBase.Dispose() }
}

function Assert-ForestComputers {
    param($Computers)
    if (@($Computers).Count -ne 3) { throw 'Expected exactly three member computers.' }
    foreach ($name in 'HN01','CN01','CN02') {
        $found = @($Computers | Where-Object {
            $_.Name -eq $name -and $_.Enabled -and $_.DNSHostName -eq "$name.hpc.test" -and
            $_.DistinguishedName -eq "CN=$name,OU=HPC,DC=hpc,DC=test"
        })
        if ($found.Count -ne 1) { throw "Missing or unexpected AD computer $name." }
    }
}

function Invoke-ForestDirectory {
    param($Action,$Config,$Secrets)
    $base='DC=hpc,DC=test'
    $ou="OU=HPC,$base"
    $marker="HPC AD lab $($Config.lab_id)"
    $quota='ms-DS-MachineAccountQuota'
    $query=@{Server='DC01.hpc.test'; Identity=$base; Properties=$quota}
    if ($Action -eq 'Directory') {
        Set-ADObject -Server 'DC01.hpc.test' -Identity $base -Replace @{'ms-DS-MachineAccountQuota'=[int]0}
        $existing = @(Get-ADOrganizationalUnit -Server 'DC01.hpc.test' -SearchBase $base -SearchScope OneLevel -LDAPFilter '(ou=HPC)')
        if (!$existing.Count) {
            New-ADOrganizationalUnit -Server 'DC01.hpc.test' -Name HPC -Path $base -Description $marker -ProtectedFromAccidentalDeletion $true
        }
    }
    if ([string](Get-ADObject @query).$quota -ne '0' -or
        (Get-ADOrganizationalUnit -Server 'DC01.hpc.test' -Identity $ou -Properties Description).Description -ne $marker) {
        throw 'Unexpected quota or OU.'
    }
    $initial = @{}
    if ($Action -eq 'Directory') {
        $initial = @{hpcsetup=$Secrets.setup_password; hpcjob=$Secrets.job_password; hpcjoin=$Secrets.join_password}
    }
    foreach ($name in 'hpcsetup','hpcjob') {
        $null = Get-ForestAccount -Name $name -Marker $marker -InitialPassword $initial[$name]
    }
    # No re-enabling or password reset on retry.
    $join = Get-ForestAccount -Name hpcjoin -Marker $marker -InitialPassword $initial['hpcjoin']
    if ($Action -eq 'Directory') {
        if (!$join.Enabled) { throw 'Join account already disabled.' }
    } else {
        $computers = @(Get-ADComputer -Server 'DC01.hpc.test' -SearchBase $ou -Filter '*')
        Assert-ForestComputers $computers
        if ($Action -eq 'Seal' -and $join.Enabled) {
            Disable-ADAccount -Server 'DC01.hpc.test' -Identity $join.DistinguishedName -Confirm:$false
            $join=Get-ForestAccount -Name hpcjoin -Marker $marker
        }
        if ($join.Enabled) { throw 'Join account remains enabled.' }
    }
    Sync-ForestDelegation -Action $Action -Ou $ou -Sid $join.SID
    [pscustomobject]@{ready=$true;sealed=(!$join.Enabled);domain='hpc.test';quota=0}
}

function Invoke-LabForest {
    param([ValidateSet('Promote','Directory','Seal','DirectoryCheck')]$Action,$Config,$Secrets)
    if ($env:COMPUTERNAME -ne 'DC01' -or $Config.node -ne 'DC01' -or
        $Config.domain_fqdn -ne 'hpc.test' -or $Config.domain_netbios -ne 'HPCLAB' -or
        $Config.private_ips.DC01 -ne '10.77.0.4' -or $Config.lab_id -notmatch '^[a-z0-9-]{3,48}$' -or
        ![Security.Principal.WindowsIdentity]::GetCurrent().IsSystem) { throw 'Dedicated DC system context required.' }
    $os = Get-CimInstance Win32_OperatingSystem
    $machine = Get-CimInstance Win32_ComputerSystem
    $nic = @(Get-NetIPAddress -AddressFamily IPv4 -IPAddress '10.77.0.4')
    if ($nic.Count -ne 1 -or $os.OSLanguage -ne 1033 -or $os.Caption -notmatch 'Windows Server 2025') {
        throw 'Unexpected DC image or network.'
    }
    $boot = $os.LastBootUpTime.ToUniversalTime().Ticks.ToString()
    $work = if ($Action -eq 'Promote') { Get-GuestWorkPath } else { Join-Path $env:ProgramData 'Hpc8364Lab' }
    $receipt = Join-Path $work 'forest.json'
    if (!(Test-Path -LiteralPath $receipt)) {
        if ($Action -ne 'Promote' -or $machine.PartOfDomain -or $machine.DomainRole -ne 2) {
            throw 'Only a fresh standalone server can be promoted.'
        }
        Install-ForestRoot -Config $Config -Secrets $Secrets -Receipt $receipt -Boot $boot
    }
    $record = Get-Content -LiteralPath $receipt -Raw | ConvertFrom-Json
    if ($record.lab -ne $Config.lab_id -or $record.completed -ne $true) {
        throw 'Unresolved or foreign forest installation. Inspect DC logs.'
    }
    $needsRestart = $record.boot -eq $boot
    if (!$needsRestart -and ($machine.DomainRole -ne 5 -or $machine.Domain -ne 'hpc.test')) {
        throw 'Expected DC01 to be the root domain PDC.'
    }
    if ($Action -eq 'Promote') { return [pscustomobject]@{boot=$boot;reboot=$needsRestart} }
    if ($needsRestart) { throw 'Controller must reboot DC01 first.' }
    Assert-ForestReady -InterfaceIndex $nic[0].InterfaceIndex -ConfigureDns:($Action -eq 'Directory')
    Invoke-ForestDirectory -Action $Action -Config $Config -Secrets $Secrets
}
