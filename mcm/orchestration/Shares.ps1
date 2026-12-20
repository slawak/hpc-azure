# CM01 only. Hpc08$ contains a write area for each machine, and a separate
# read-only area for operator-provided envelopes. Neither is a package source.
function Assert-Run08Host {
    param($Plan)
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($id)
    if ($id.Name -ine 'HPCLAB\McmAdmin' -or
        !$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Use the elevated HPCLAB site administrator.'
    }
    $hostInfo = Get-CimInstance Win32_ComputerSystem
    $addresses = @(Get-NetIPAddress -IPAddress '10.77.0.6' -AddressFamily IPv4)
    if ($hostInfo.Name -ine 'CM01' -or $hostInfo.DomainRole -ne 3 -or $hostInfo.Domain -ine 'hpc.test' -or
        $addresses.Count -ne 1 -or $addresses[0].AddressState -ne 'Preferred' -or
        !(Test-ComputerSecureChannel -Server 'DC01.hpc.test')) {
        throw 'Use the dedicated CM01.hpc.test site.'
    }
    if ($null -eq $Plan) { return }
    # Bind the publishing host to the same deployment as each task sequence.
    # https://learn.microsoft.com/azure/virtual-machines/instance-metadata-service
    $request = [Net.HttpWebRequest]::Create('http://169.254.169.254/metadata/instance/compute?api-version=2021-12-13')
    $request.Proxy = $null
    $request.AllowAutoRedirect = $false
    $request.Headers.Add('Metadata','true')
    $request.Timeout = 10000
    $response = $request.GetResponse()
    try {
        $reader = [IO.StreamReader]::new($response.GetResponseStream())
        try { $vm = $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() }
    } finally { $response.Dispose() }
    if ($vm.vmId -ne $Plan.Target.vm_ids.CM01 -or $vm.vmSize -ne 'Standard_D4s_v5' -or
        $vm.name -ne "$($Plan.LabId)-CM01" -or $vm.resourceGroupName -ne "rg-$($Plan.LabId)") {
        throw 'This site does not match the approved CM01 VM.'
    }
}

function Set-Run08Shares {
    param([switch]$Initialize)
    $base = 'C:\ProgramData\HpcMcm08'
    $admins = ([Security.Principal.SecurityIdentifier]'S-1-5-32-544').Translate([Security.Principal.NTAccount]).Value
    $machines = @('HPCLAB\HN01$', 'HPCLAB\CN01$', 'HPCLAB\CN02$', 'HPCLAB\SQL01$')
    $site = 'HPCLAB\CM01$'
    $folders = [ordered]@{
        '.' = @{ Traverse=@($site)+$machines }
        Source = @{ Read=@($site) }
        Ledger = @{ Read=@() }
        Evidence = @{ Traverse=$machines }
        'Evidence\private' = @{ Traverse=$machines }
    }
    foreach ($machine in $machines) {
        $node = $machine.Split('\')[1].TrimEnd('$')
        $folders["Evidence\$node"] = @{ Write=@($machine) }
        $folders["Evidence\private\$node"] = @{ Read=@($machine) }
    }
    foreach ($relative in $folders.Keys) {
        $path = if ($relative -eq '.') { $base } else { "$base\$relative" }
        $acl = [Security.AccessControl.DirectorySecurity]::new()
        $acl.SetAccessRuleProtection($true, $false)
        $acl.SetOwner([Security.Principal.NTAccount]::new($admins))
        $rules = @(
            @{ Names=@($admins,([Security.Principal.SecurityIdentifier]'S-1-5-18').Translate([Security.Principal.NTAccount]).Value); Rights='FullControl'; Inherit='ContainerInherit,ObjectInherit' }
            @{ Names=$folders[$relative]['Traverse']; Rights='ReadAndExecute'; Inherit='None' }
            @{ Names=$folders[$relative]['Read']; Rights='ReadAndExecute'; Inherit='ContainerInherit,ObjectInherit' }
            @{ Names=$folders[$relative]['Write']; Rights='Modify'; Inherit='ContainerInherit,ObjectInherit' }
        )
        foreach ($rule in $rules) {
            foreach ($account in $rule.Names) {
                $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
                    $account, $rule.Rights, $rule.Inherit, 'None', 'Allow'))
            }
        }
        if ($Initialize) {
            if ([IO.Directory]::Exists($path)) { throw "Directory already present at $path." }
            [void][IO.Directory]::CreateDirectory($path, $acl)
        }
        if ((Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw 'Reparse point at share or node folder.'
        }
        $section = [Security.AccessControl.AccessControlSections]::Access
        $actualAcl = Get-Acl -LiteralPath $path
        if ($actualAcl.Owner -ine $admins) { throw "Directory owner drift at $path." }
        $actual = $actualAcl.GetSecurityDescriptorSddlForm($section)
        if ($actual -cne $acl.GetSecurityDescriptorSddlForm($section)) { throw "Directory ACL drift at $path." }
    }

    # https://learn.microsoft.com/powershell/module/smbshare/new-smbshare
    $shares = @(
        @{ Name='Hpc08$'; Path="$base\Evidence"; ChangeAccess=$machines; FullAccess=@($admins) }
        @{ Name='Hpc08Source$'; Path="$base\Source"; ReadAccess=@($site,$admins) }
    )
    foreach ($share in $shares) {
        if ($Initialize) {
            New-SmbShare @share -EncryptData $true -FolderEnumerationMode AccessBased -CachingMode None | Out-Null
        }
        $actual = Get-SmbShare -Name $share.Name
        if (!$actual.EncryptData -or $actual.Path -ine $share.Path) { throw 'Share path or encryption drift.' }
        $expected = foreach ($access in 'Full','Read','Change') {
            foreach ($name in $share["${access}Access"]) { "$name|$access|Allow" }
        }
        $current = Get-SmbShareAccess -Name $share.Name | ForEach-Object {
            "$($_.AccountName)|$($_.AccessRight)|$($_.AccessControlType)"
        }
        if (Compare-Object @($expected) @($current)) { throw 'Unexpected SMB access.' }
    }
}
