#requires -Version 5.1
# Optional, operator-run infrastructure step on the actual member file server.
# This script is never part of a client or management package.
[CmdletBinding(DefaultParameterSetName='Check')]
param(
    [Parameter(Mandatory)][string]$ClusterPath,
    [Parameter(Mandatory)][string]$OperatorGroup,
    [Parameter(Mandatory)][string]$Path,
    [Parameter(ParameterSetName='Check')][switch]$CheckOnly,
    [Parameter(ParameterSetName='Create',Mandatory)][switch]$Apply
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../Common.ps1"

function Get-HpcExchangePlan($Cluster,$Server,$OperatorGroup,$Path,[string[]]$ExistingShares) {
    $parts = $Cluster.Exchange.Split('\')
    $fqdn = "$($Server.DNSHostName).$($Server.Domain)"
    if (!$Server.PartOfDomain -or $Server.DomainRole -ne 3 -or $Server.Domain -ne $Cluster.Domain -or
        $parts.Count -ne 4 -or $parts[2] -ne $fqdn -or $Server.DNSHostName -in (@($Cluster.Head) + $Cluster.Computes)) {
        throw 'Run locally on the domain member file server named by its real FQDN in Exchange.'
    }
    $share = $parts[3]
    if ($share -notmatch '\A[A-Za-z][A-Za-z0-9_-]{1,63}\$?\z' -or
        $share -in $ExistingShares -or $share -in 'ADMIN$','IPC$','PRINT$','SYSVOL','NETLOGON') {
        throw 'Use a new, dedicated non-reserved share name.'
    }
    if ($Path -notmatch '\A[A-Za-z]:\\[A-Za-z][A-Za-z0-9_-]{1,63}\z' -or
        $Path.Substring(3) -match '^(CON|NUL|AUX|PRN|COM[1-9]|LPT[1-9])$') {
        throw 'Use a new directory directly under a local drive root.'
    }
    $prefix = [regex]::Escape($Cluster.NetBios)
    if ($OperatorGroup -notmatch ("\A$prefix" + '\\[A-Za-z][A-Za-z0-9_-]{1,63}\z')) {
        throw 'Use a dedicated DOMAIN\Group in the cluster domain.'
    }
    $machines = [ordered]@{}
    foreach ($node in (@($Cluster.Head) + $Cluster.Computes)) {
        if ($node -match '^(CON|NUL|AUX|PRN|COM[1-9]|LPT[1-9])$') { throw 'Reserved machine name.' }
        $machines[$node] = "$($Cluster.NetBios)\$node" + '$'
    }
    [pscustomobject]@{Share=$share;Path=$Path;Group=$OperatorGroup;Machines=$machines}
}

function Resolve-HpcExchangeSid($Context,[string]$Account,[bool]$Group) {
    $sam = $Account.Split('\')[1]
    $kind = [DirectoryServices.AccountManagement.IdentityType]::SamAccountName
    if ($Group) {
        $p = [DirectoryServices.AccountManagement.GroupPrincipal]::FindByIdentity($Context,$kind,$sam)
    } else {
        $p = [DirectoryServices.AccountManagement.ComputerPrincipal]::FindByIdentity($Context,$kind,$sam)
    }
    if (!$p) { throw "Missing AD principal $Account." }
    try {
        $sid = [Security.Principal.NTAccount]::new($Account).Translate([Security.Principal.SecurityIdentifier])
        if ($sid.Value -ne $p.Sid.Value -or !$sid.IsAccountSid() -or
            ($Group -and (!$p.IsSecurityGroup -or [int]$sid.Value.Split('-')[-1] -lt 1000)) -or
            (!$Group -and !$p.Enabled)) {
            throw "Incorrect AD identity $Account."
        }
        return $sid
    } finally { $p.Dispose() }
}

# NTFS rights for the directory itself and, separately, for files inside it.
# No node receives an ACE in another node's directory.
function Get-HpcExchangeRules($Plan) {
    foreach ($folder in '','Orders','Evidence') {
        $members = @{}
        foreach ($account in $Plan.Machines.Values) { $members[$account]='Traverse' }
        $members[$Plan.Group]='ReadAndExecute'
        [pscustomobject]@{Folder=$folder;Here=$members;Files=@{}}
    }
    foreach ($node in $Plan.Machines.Keys) {
        $machine = $Plan.Machines[$node]
        [pscustomobject]@{
            Folder="Orders\$node"
            Here=@{ $machine='Traverse'; $Plan.Group='ReadAndExecute,CreateFiles' }
            Files=@{ $machine='Read'; $Plan.Group='Read,Write' }
        }
        [pscustomobject]@{
            Folder="Evidence\$node"
            Here=@{ $machine='Traverse,CreateFiles'; $Plan.Group='ReadAndExecute' }
            # File.Exists checks metadata. GENERIC_WRITE needs READ_CONTROL.
            # Never grant ReadData, Delete or ChangePermissions to a writer.
            Files=@{ $machine='Write,ReadPermissions,ReadAttributes'; $Plan.Group='Read' }
        }
    }
}

function New-HpcExchangeAcl($Rules,$Ids) {
    $acl = [Security.AccessControl.DirectorySecurity]::new()
    $acl.SetAccessRuleProtection($true,$false)
    $acl.SetOwner($Ids.Admins)
    foreach ($id in $Ids.Admins,$Ids.System) {
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            $id,'FullControl','ContainerInherit,ObjectInherit','None','Allow'))
    }
    foreach ($entry in $Rules.Here.GetEnumerator()) {
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            $Ids[$entry.Key],$entry.Value,'None','None','Allow'))
    }
    foreach ($entry in $Rules.Files.GetEnumerator()) {
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            $Ids[$entry.Key],$entry.Value,'ObjectInherit','InheritOnly','Allow'))
    }
    if ($Rules.Files.Count) {
        # OWNER RIGHTS disables implicit owner WRITE_DAC on newly created files.
        # https://learn.microsoft.com/windows-server/identity/ad-ds/manage/understand-security-identifiers
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            $Ids.OwnerRights,'Synchronize','ObjectInherit','InheritOnly','Allow'))
    }
    return $acl
}

function Get-HpcExchangeAces($Acl) {
    foreach ($rule in $Acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])) {
        $rule.IdentityReference.Value,$rule.AccessControlType,[int]$rule.FileSystemRights,
            [int]$rule.InheritanceFlags,[int]$rule.PropagationFlags,$rule.IsInherited -join '|'
    }
}

if ($PSVersionTable.PSEdition -ne 'Desktop') { throw 'Use 64-bit Windows PowerShell 5.1 on the file server.' }
$principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
if (![Environment]::Is64BitProcess -or !$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Use an elevated 64-bit session.'
}
$cluster = Read-HpcJson $ClusterPath
Assert-HpcProfile $cluster
$server = Get-CimInstance -ClassName Win32_ComputerSystem
$shares = @(Get-SmbShare)
$plan = Get-HpcExchangePlan $cluster $server $OperatorGroup $Path @($shares | ForEach-Object Name)
$drive = [IO.DriveInfo]::new($Path.Substring(0,3))
$config = Get-SmbServerConfiguration
if ($drive.DriveType -ne 'Fixed' -or $drive.DriveFormat -ne 'NTFS' -or
    ($drive.RootDirectory.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
    !$config.EnableSMB2Protocol -or !$config.RejectUnencryptedAccess -or
    (Test-Path -LiteralPath $Path) -or ($shares | Where-Object Path -eq $Path)) {
    throw 'Require a fresh path on local NTFS and SMB 3 with unencrypted access rejected.'
}
Add-Type -AssemblyName System.DirectoryServices.AccountManagement
$context = [DirectoryServices.AccountManagement.PrincipalContext]::new('Domain',$cluster.Domain)
$ids = @{
    Admins=[Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
    System=[Security.Principal.SecurityIdentifier]::new('S-1-5-18')
    OwnerRights=[Security.Principal.SecurityIdentifier]::new('S-1-3-4')
}
try {
    $ids[$OperatorGroup] = Resolve-HpcExchangeSid $context $OperatorGroup $true
    foreach ($machine in $plan.Machines.Values) {
        $ids[$machine] = Resolve-HpcExchangeSid $context $machine $false
    }
} finally { $context.Dispose() }

$directories = [ordered]@{}
foreach ($rules in Get-HpcExchangeRules $plan) {
    $itemPath = if ($rules.Folder) { Join-Path $Path $rules.Folder } else { $Path }
    $directories[$itemPath] = New-HpcExchangeAcl $rules $ids
}
$settings = @{
    Path=$Path; Name=$plan.Share; EncryptData=$true; CachingMode='None'; FolderEnumerationMode='AccessBased'
    FullAccess=$ids.Admins.Translate([Security.Principal.NTAccount]).Value
    ChangeAccess=@($OperatorGroup) + @($plan.Machines.Values)
}
# New-SmbShare's own WhatIf is not functional. Default to a read-only preflight.
# https://learn.microsoft.com/powershell/module/smbshare/new-smbshare
if (!$Apply) {
    return [pscustomobject]@{Mode='Check';Exchange=$cluster.Exchange;Path=$Path;Directories=$directories.Count;Accounts=$settings.ChangeAccess}
}

# No Set-Acl, existing-share alterations or automated recursive rollback.
# Create with the protected descriptor already in place, verify before sharing.
foreach ($entry in $directories.GetEnumerator()) {
    if (Test-Path -LiteralPath $entry.Key) { throw "Directory exists: $($entry.Key)" }
    $item = [IO.Directory]::CreateDirectory($entry.Key,$entry.Value)
    $actual = Get-Acl -LiteralPath $entry.Key
    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or !$actual.AreAccessRulesProtected -or
        $actual.GetOwner([Security.Principal.SecurityIdentifier]).Value -ne $ids.Admins.Value -or
        (Compare-Object @(Get-HpcExchangeAces $entry.Value) @(Get-HpcExchangeAces $actual))) {
        throw "Unexpected directory ACL: $($entry.Key)"
    }
}
$null = New-SmbShare @settings
$published = Get-SmbShare -Name $plan.Share
$access = @(Get-SmbShareAccess -Name $plan.Share)
$expected = @{}
$expected[$ids.Admins.Value] = 'Full'
foreach ($name in $settings.ChangeAccess) { $expected[$ids[$name].Value] = 'Change' }
foreach ($ace in $access) {
    $sid = [Security.Principal.NTAccount]::new($ace.AccountName).Translate([Security.Principal.SecurityIdentifier]).Value
    if ($ace.AccessControlType -ne 'Allow' -or $expected[$sid] -ne [string]$ace.AccessRight) {
        throw 'Unexpected published share ACL. Isolate and inspect before use.'
    }
    $expected.Remove($sid)
}
if ($expected.Count -or !$published.EncryptData -or $published.CachingMode -ne 'None' -or
    $published.FolderEnumerationMode -ne 'AccessBased' -or $published.Path -ne $Path) {
    throw 'Unexpected published share configuration. Isolate and inspect before use.'
}
[pscustomobject]@{Mode='Created'; Exchange=$cluster.Exchange;Path=$Path;Directories=$directories.Count}
