#requires -Version 5.1
# Dot-source locally on CM01, only for this disposable H08 site.
function Get-Run10SharePlan($Server,[string]$Identity,[string]$RunId,[string]$InstalledRun) {
    if ($Server.DNSHostName -ine 'CM01' -or $Server.Domain -ine 'hpc.test' -or
        !$Server.PartOfDomain -or $Server.DomainRole -ne 3 -or $Identity -ine 'HPCLAB\McmAdmin' -or
        $RunId -cnotmatch '^[a-f0-9]{32}\z' -or $RunId -cne $InstalledRun) { throw 'Wrong Run 10 share host, account or run.' }
    [pscustomobject]@{
        Name='HpcPackages$'; Path='C:\Hpc10Packages'; Description="HPC10-$RunId"
        SourceRoot='\\CM01.hpc.test\HpcPackages$'; Writer='HPCLAB\McmAdmin'; Site='HPCLAB\CM01$'
        Readers=@('HPCLAB\HN01$','HPCLAB\CL01$'); Group='HPCLAB\HpcOperators'
    }
}

function Get-Run10ProbeRight([string]$Relative,[string]$RunId) {
    if ($Relative -in '',$RunId,"$RunId\Client") { return 'Traverse' }
    foreach ($base in "$RunId\Probes","$RunId\Client\UserCheck") {
        if ($Relative -ieq $base -or $Relative.StartsWith("$base\",'OrdinalIgnoreCase')) { return 'ReadAndExecute' }
    }
}

function Assert-Run10Share($Plan,$Share,$Access,[bool]$Sealed) {
    if ($Share.Name -cne $Plan.Name -or $Share.Path -ine $Plan.Path -or $Share.Description -cne $Plan.Description -or
        !$Share.EncryptData -or $Share.CachingMode -ne 'None' -or $Share.FolderEnumerationMode -ne 'AccessBased') {
        throw 'Unexpected Run 10 package share.'
    }
    $rights=@{}
    $rights[$Plan.Writer]=if ($Sealed) { 'Read' } else { 'Change' }
    $rights[$Plan.Site]='Read'
    if ($Sealed) { foreach ($reader in $Plan.Readers) { $rights[$reader]='Read' } }
    foreach ($ace in $Access) {
        if ($ace.AccessControlType -ne 'Allow' -or $rights[$ace.AccountName] -ne [string]$ace.AccessRight) {
            throw 'Unexpected access to package share.'
        }
        $rights.Remove($ace.AccountName)
    }
    if ($rights.Count) { throw 'Missing package share rights.' }
}

function New-Run10PackageAcl($Plan,[bool]$Directory,[bool]$Sealed,[string]$ProbeRight) {
    $acl=if ($Directory) { [Security.AccessControl.DirectorySecurity]::new() } else { [Security.AccessControl.FileSecurity]::new() }
    $acl.SetAccessRuleProtection($true,$false)
    $admin=[Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
    $acl.SetOwner($admin)
    $inherit=if ($Directory -and !$Sealed) { 'ContainerInherit,ObjectInherit' } else { 'None' }
    $rights=@{'S-1-5-18'='FullControl'}
    if (!$Sealed) { $rights[$admin.Value]='FullControl' }
    $rights[$Plan.Site]='ReadAndExecute'
    $rights[$Plan.Writer]=if ($Sealed) { 'ReadAndExecute' } else { 'Modify' }
    if ($ProbeRight) { foreach ($reader in $Plan.Readers) { $rights[$reader]=$ProbeRight } }
    foreach ($entry in $rights.GetEnumerator()) {
        $sid=if ($entry.Key.StartsWith('S-1-')) { [Security.Principal.SecurityIdentifier]::new($entry.Key) }
             else { [Security.Principal.NTAccount]::new($entry.Key).Translate([Security.Principal.SecurityIdentifier]) }
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($sid,$entry.Value,$inherit,'None','Allow'))
    }
    $acl
}

function Assert-Run10PackageAcl($Path,$Expected) {
    $actual=Get-Acl -LiteralPath $Path
    $sections=[Security.AccessControl.AccessControlSections]'Access,Owner'
    if (!$actual.AreAccessRulesProtected -or
        $actual.GetSecurityDescriptorSddlForm($sections) -cne $Expected.GetSecurityDescriptorSddlForm($sections)) {
        throw 'Unexpected package NTFS descriptor.'
    }
}

function Invoke-Run10Shares {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Open','Seal','Exchange')][string]$Action,
        [Parameter(Mandatory)][string]$RunId,
        [string]$ClusterSha256
    )
    Set-StrictMode -Version Latest
    $ErrorActionPreference='Stop'
    if ($PSVersionTable.PSEdition -ne 'Desktop' -or ![Environment]::Is64BitProcess -or $env:COMPUTERNAME -cne 'CM01') {
        throw 'Use Windows PowerShell 5.1 x64 on CM01.'
    }
    $current=[Security.Principal.WindowsIdentity]::GetCurrent()
    if (![Security.Principal.WindowsPrincipal]::new($current).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Require the elevated site administrator.'
    }
    $installed=[IO.File]::ReadAllText('C:\Program Files\Hpc08Agent\run.txt')
    $plan=Get-Run10SharePlan (Get-CimInstance -ClassName Win32_ComputerSystem) $current.Name $RunId $installed
    $path=$plan.Path
    $name=$plan.Name
    if ($Action -eq 'Open') {
        $smb=Get-SmbServerConfiguration
        $drive=[IO.DriveInfo]::new('C:\')
        if (!$smb.EnableSMB2Protocol -or !$smb.RejectUnencryptedAccess -or $drive.DriveType -ne 'Fixed' -or
            $drive.DriveFormat -ne 'NTFS' -or (Test-Path -LiteralPath $path) -or
            (Get-SmbShare | Where-Object { $_.Name -in $name,'HPC$' -or $_.Path -ieq $path })) {
            throw 'Require fresh local NTFS storage, fresh shares and mandatory SMB encryption.'
        }
        $acl=New-Run10PackageAcl $plan $true $false ''
        $null=[IO.Directory]::CreateDirectory($path,$acl)
        Assert-Run10PackageAcl $path $acl
        $options=@{
            Name=$name; Description=$plan.Description; Path=$path; EncryptData=$true; CachingMode='None'
            FolderEnumerationMode='AccessBased'; ChangeAccess=$plan.Writer; ReadAccess=$plan.Site
        }
        $null=New-SmbShare @options
    } elseif ($Action -eq 'Seal') {
        Assert-Run10Share $plan (Get-SmbShare -Name $name) @(Get-SmbShareAccess -Name $name) $false
        $null=Revoke-SmbShareAccess -Name $name -AccountName $plan.Writer -Force
        $stack=[Collections.Generic.Stack[string]]::new()
        $items=[Collections.Generic.Stack[string]]::new()
        $stack.Push($path)
        while ($stack.Count) {
            $item=Get-Item -LiteralPath ($stack.Pop()) -Force
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked package source.' }
            $items.Push($item.FullName)
            if ($item.PSIsContainer) {
                foreach ($entry in Get-ChildItem -LiteralPath $item.FullName -Force) { $stack.Push($entry.FullName) }
            }
        }
        # Child first. Existing explicit permissions from a build must not survive.
        while ($items.Count) {
            $file=$items.Pop()
            $relative=$file.Substring($path.Length).TrimStart('\')
            $right=Get-Run10ProbeRight $relative $RunId
            $acl=New-Run10PackageAcl $plan ([IO.Directory]::Exists($file)) $true $right
            Set-Acl -LiteralPath $file -AclObject $acl
            Assert-Run10PackageAcl $file $acl
        }
        if (Get-SmbOpenFile | Where-Object { $_.Path -like "$path\*" }) { throw 'Unclosed package handles.' }
        $null=Grant-SmbShareAccess -Name $name -AccountName (@($plan.Writer)+$plan.Readers) -AccessRight Read -Force
    }
    Assert-Run10Share $plan (Get-SmbShare -Name $name) @(Get-SmbShareAccess -Name $name) ($Action -ne 'Open')
    if ($Action -eq 'Exchange') {
        . "$PSScriptRoot/../sccm/Common.ps1"
        $profile="$path\$RunId\Server\Management\Cluster.json"
        if ($ClusterSha256 -cnotmatch '^[0-9a-f]{64}\z' -or (Get-HpcDigest $profile) -cne $ClusterSha256) {
            throw 'Expected independent OPS01 cluster approval.'
        }
        $c=Read-HpcJson $profile
        if ($c.Exchange -ine '\\CM01.hpc.test\HPC$' -or $c.Management -cne 'OPS01' -or
            $c.NetBios -ine 'HPCLAB' -or $c.Head -cne 'HN01' -or ($c.Computes -join ',') -cne 'CN01,CN02') {
            throw 'Unexpected exchange topology.'
        }
        $options=@{ClusterPath=$profile; OperatorGroup=$plan.Group; Path='C:\Hpc10Exchange'; Apply=$true}
        $result=& "$PSScriptRoot/../sccm/ConfigMgr/Initialize-Exchange.ps1" @options
        if ($result.Mode -ne 'Created' -or $result.Directories -ne 9) { throw 'Exchange setup failed.' }
    }
    [pscustomobject]@{ready=$true; RunId=$RunId; Mode=$Action; SourceRoot=$plan.SourceRoot}
}
