#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Prerequisites','Sql','SqlTls','PinSqlTls','Site','Boundary','Client','Validate','EnableSqlInit','RevokeSqlInit')]
    [string]$Phase,
    [ValidatePattern('^[0-9A-Fa-f]{64}$')][string]$MediaSha256,
    [ValidatePattern('^[0-9A-Fa-f]{40}$')][string]$SqlThumbprint,
    [ValidatePattern('^[0-9A-Fa-f]{64}$')][string]$SqlCertificateSha256,
    [switch]$AcceptLicenseTerms,
    [switch]$ApproveTemporarySqlAdmin,
    [switch]$Run10
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Site.Common.ps1"
. "$PSScriptRoot\Site.Sql.ps1"
. "$PSScriptRoot\Site.ConfigurationManager.ps1"

if ($PSVersionTable.PSEdition -ne 'Desktop' -or ![Environment]::Is64BitProcess) {
    throw 'Use an elevated 64-bit Windows PowerShell 5.1 process.'
}
$identity = [Security.Principal.WindowsIdentity]::GetCurrent().Name
Assert-SiteTarget $Phase $env:COMPUTERNAME $identity -Run10:$Run10
$ips = @{ CL01='10.77.0.8'; OPS01='10.77.0.9'; CM01='10.77.0.6'; SQL01='10.77.0.7'; HN01='10.77.0.10'; CN01='10.77.0.11'; CN02='10.77.0.12' }
$nic = @(Get-NetIPAddress -IPAddress $ips[$env:COMPUTERNAME] -AddressFamily IPv4)
$system = Get-CimInstance Win32_ComputerSystem
if ($system.DomainRole -ne 3 -or $system.Domain -ne 'hpc.test' -or $nic.Count -ne 1 -or
    $nic[0].AddressState -ne 'Preferred' -or
    ($Phase -ne 'RevokeSqlInit' -and !(Test-ComputerSecureChannel -Server DC01.hpc.test))) {
    throw 'Expected a joined Run 08 member at the assigned IP.'
}
if ($Phase -in 'Prerequisites','Sql','Site','Client' -and (!$AcceptLicenseTerms -or !$MediaSha256)) {
    throw 'Approve licensing for this phase and supply the independent media hash.'
}
if ($Phase -eq 'EnableSqlInit' -and !$ApproveTemporarySqlAdmin) {
    throw 'Explicit operator approval required before granting temporary SQL rights to SYSTEM.'
}
if ($Phase -in 'SqlTls','Site','Boundary') {
    $out = 'C:\ProgramData\Hpc08Site'
    # Create with the final ACL and reject a pre-created or redirected output path.
    $admins = [Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
    $systemSid = [Security.Principal.SecurityIdentifier]::new('S-1-5-18')
    $acl = [Security.AccessControl.DirectorySecurity]::new()
    $acl.SetOwner($admins)
    $acl.SetAccessRuleProtection($true,$false)
    foreach ($sid in @($admins,$systemSid)) {
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            $sid,'FullControl','ContainerInherit,ObjectInherit','None','Allow'))
    }
    if (!(Test-Path -LiteralPath $out)) { [void][IO.Directory]::CreateDirectory($out,$acl) }
    $item = Get-Item -LiteralPath $out -Force
    if (!$item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Unexpected output path.'
    }
    $actual = Get-Acl -LiteralPath $out
    $sections = [Security.AccessControl.AccessControlSections]'Access,Owner'
    if ($actual.GetSecurityDescriptorSddlForm($sections) -cne $acl.GetSecurityDescriptorSddlForm($sections)) {
        throw 'Unexpected owner or ACL on output path.'
    }
}

switch ($Phase) {
    'Prerequisites' { Install-SitePrerequisites $MediaSha256 }
    'Sql'           { Install-SiteSql $MediaSha256 $identity }
    'SqlTls'        { Set-SiteSqlTls $SqlThumbprint }
    'PinSqlTls'     { Install-SqlLeafPin 'C:\Hpc08Media\SQL01.cer' $SqlCertificateSha256 }
    'Site'          { Install-SitePrimary $MediaSha256 }
    'Boundary'      { Invoke-SiteConfiguration $Phase -Run10:$Run10 }
    'Client'        { Install-SiteClient $MediaSha256 }
    'Validate'      { Invoke-SiteConfiguration $Phase -Run10:$Run10 }
    'EnableSqlInit' { Set-SiteSqlInit $true }
    'RevokeSqlInit' { Set-SiteSqlInit $false }
}
