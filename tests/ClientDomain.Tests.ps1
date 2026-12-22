# Offline only. All directory, OS, DNS and join calls are doubles.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
foreach ($file in 'Main','Forest','Member','ClientDomain') { . "$PSScriptRoot/../src/guest/$file.ps1" }

function Require($Condition,$Label) { if (!$Condition) { throw "Failed: $Label" } }
function Reject([scriptblock]$Block,$Pattern) {
    try { & $Block } catch { if ($_.Exception.Message -like $Pattern) { return }; throw }
    throw "Expected $Pattern"
}

$state = @{
    dc='DC01.hpc.test'; domainSid='S-1-5-21-1-2-3'; sealed=$true; ou=$null; addCount=0; computers=@()
    users=@{}; delegated=$false; failGrant=$false; failDisable=''; sealedCount=0
    dns=@('10.77.0.4'); head='10.77.0.10'; admins=@('S-1-5-21-1-2-3-512','S-1-5-21-4-5-6-500')
    domain='WORKGROUP'; role=2; joinCount=0; fresh=$true; initialized=$false; trust=$true
}
$dc = @{lab_id='lab-09';domain_fqdn='hpc.test';domain_netbios='HPCLAB';node='DC01'
    private_ips=@{DC01='10.77.0.4';CL01='10.77.0.20';HN01='10.77.0.10'}}
$cl = $dc.Clone()
$cl.node='CL01'
$secrets = @{}
foreach ($key in 'submit_password','deny_password','client_join_password') {
    $secrets[$key] = ConvertTo-SecureString ([guid]::NewGuid().ToString()) -AsPlainText -Force
}

function Assert-ClientDirectorySystem {}
function Import-Module { param($Name) Require ($Name -eq 'ActiveDirectory') 'unexpected Windows module' }
function Get-CimInstance {
    param($ClassName)
    if ($ClassName -eq 'Win32_OperatingSystem') { return @{LastBootUpTime=[datetime]::UtcNow} }
    if ($env:COMPUTERNAME -eq 'DC01') { return @{Name='DC01';DomainRole=5;PartOfDomain=$true;Domain='hpc.test'} }
    @{Name='CL01';DomainRole=$state.role;PartOfDomain=($state.role -eq 3);Domain=$state.domain}
}
function Get-ADDomain {
    param($Server)
    @{DNSRoot='hpc.test';Forest='hpc.test';NetBIOSName='HPCLAB';PDCEmulator=$state.dc;DomainSID=@{Value=$state.domainSid}}
}
function Invoke-LabForest {
    param($Action,$Config,$Secrets)
    Require ($Action -ceq 'DirectoryCheck' -and !$Secrets.Count) '07 OU must stay read-only'
    @{sealed=$state.sealed;ready=$true;quota=0}
}
function Get-ADOrganizationalUnit {
    param($Server,$SearchScope,$SearchBase,$LDAPFilter,$Properties)
    Require ($Server -eq $state.dc -and $LDAPFilter -ceq '(ou=HPCClients)' -and $SearchScope -eq 'OneLevel') 'OU lookup'
    if ($state.ou) { $state.ou }
}
function New-ADOrganizationalUnit {
    param($Name,$Server,$Path,$Description,$ProtectedFromAccidentalDeletion)
    Require ($Name -ceq 'HPCClients' -and $Path -eq 'DC=hpc,DC=test' -and $ProtectedFromAccidentalDeletion) 'OU creation'
    $state.ou=@{Description=$Description;DistinguishedName="OU=$Name,$Path";ProtectedFromAccidentalDeletion=$true}
}
function Get-ADComputer {
    param($Server,$SearchBase,$Filter)
    Require ($SearchBase -eq $state.ou.DistinguishedName) 'computer outside OU'
    $state.computers
}
function Get-ADUser {
    param($Server,$LDAPFilter,$Properties)
    $name = $LDAPFilter -replace '^\(sAMAccountName=|\)$',''
    if ($state.users[$name]) { $state.users[$name] }
}
function New-ADUser {
    param($Server,$Path,$Description,$Name,$SamAccountName,$UserPrincipalName,$AccountPassword,
        $Enabled,$ChangePasswordAtLogon,$AccountExpirationDate)
    Require ($Name -eq $SamAccountName -and $Enabled -and !$ChangePasswordAtLogon -and
        $AccountPassword -is [securestring] -and $AccountExpirationDate -gt (Get-Date)) 'account parameters'
    if ($Name -eq 'hpcjoin09') { Require ($AccountExpirationDate -le (Get-Date).AddMinutes(30)) 'join expiry' }
    $state.addCount++
    $state.users[$Name]=@{
        SamAccountName=$Name; DistinguishedName="CN=$Name,$Path"; UserPrincipalName=$UserPrincipalName
        Description=$Description; Enabled=$Enabled; PrimaryGroupID=513; MemberOf=@(); adminCount=$null
        SIDHistory=@(); SID=@{Value="$($state.domainSid)-100$($state.addCount)"}
        AccountExpirationDate=$AccountExpirationDate
    }
}
function Disable-ADAccount {
    param($Server,$Identity,$Confirm)
    $selected = @($state.users.Values | Where-Object { $_.SID.Value -eq $Identity })
    Require ($selected.Count -eq 1 -and !$Confirm) 'disable exact SID'
    if ($state.failDisable -eq $selected[0].SamAccountName) { throw 'injected disable failure' }
    $selected[0].Enabled=$false
}
function Sync-ForestDelegation {
    param($Action,$Ou,$Sid)
    Require ($Ou -ceq 'OU=HPCClients,DC=hpc,DC=test' -and $Sid.Value -eq $state.users.hpcjoin09.SID.Value) 'scope'
    if ($Action -eq 'Directory') {
        $state.delegated=$true
        if ($state.failGrant) { throw 'injected delegation failure' }
    } elseif ($Action -eq 'Seal') {
        $state.delegated=$false
        $state.sealedCount++
    } elseif ($state.delegated) { throw 'Unexpected join grant.' }
}
function Get-NetIPAddress { @{AddressState='Preferred';InterfaceIndex=4} }
function Get-DnsClientServerAddress { @{ServerAddresses=$state.dns} }
function Initialize-Guest { $state.initialized=$true }
function Register-DnsClient {}
function Wait-LabMemberDirectory { param($Config,[switch]$Joined) if ($Joined -and !$state.trust) { throw 'No secure channel.' } }
function Test-LabDnsAddress { param($Fqdn,$Address) ($Fqdn -ceq 'HN01.hpc.test' -and $Address -eq $state.head) }
$guard = (Get-Command Assert-LabFreshComputer).Parameters['Node'].Attributes | Where-Object { $_ -is [Management.Automation.ValidateSetAttribute] }
Require ('CL01' -in $guard.ValidValues) 'LDAP guard includes CL01'
Reject { Assert-LabMemberNetwork -Node CL01 -Config $cl } '*inventory*'
function Assert-LabFreshComputer {
    param($Node,$Credential)
    Require ($Node -eq 'CL01' -and $Credential.UserName -eq 'HPCLAB\hpcjoin09') 'guard credentials'
    if (!$state.fresh) { throw 'Account reuse blocked.' }
}
function Add-Computer {
    param($DomainName,$Server,$OUPath,$Credential,[switch]$Force,[switch]$PassThru,$ErrorAction)
    Require ($DomainName -eq 'hpc.test' -and $Server -eq $state.dc -and $OUPath -ceq 'OU=HPCClients,DC=hpc,DC=test' -and
        $Credential.UserName -eq 'HPCLAB\hpcjoin09' -and $state.delegated -and $state.initialized) 'client join scope'
    $state.joinCount++
    @{HasSucceeded=$true}
}
function Get-LocalGroupMember { foreach ($sid in $state.admins) { @{SID=@{Value=$sid}} } }
function Get-LabMemberSid { param($Name) $state.users[$Name].SID.Value }

function Step($Node,$Action,$Secrets=@{}) {
    $env:COMPUTERNAME=$Node.node
    $Node.action=$Action
    $reply=Invoke-ClientDirectory $Node $Secrets
    Require ($reply -isnot [array] -and $reply.ready) 'single confirmation'
    $reply
}

$old=$env:COMPUTERNAME
try {
    Reject { Step $cl ClientDirectory $secrets } '*target*'
    Reject { Step $dc Admin $secrets } '*Unknown*'
    $state.sealed=$false
    Reject { Step $dc ClientDirectory $secrets } '*seal*'
    $state.sealed=$true
    $state.dc='other.test'
    Reject { Step $dc ClientDirectory $secrets } '*forest*'
    $state.dc='DC01.hpc.test'
    $plain=$secrets.Clone()
    $plain.deny_password='clear text'
    Reject { Step $dc ClientDirectory $plain } '*protected client credentials*'
    Require (!$state.ou) 'no writes before input validation'
    & {
        $state=$state.Clone()
        $state.users=@{}
        $state.failGrant=$true
        Reject { Step $dc ClientDirectory $secrets } '*injected delegation*'
        Require (!$state.delegated -and !@($state.users.Values | Where-Object Enabled).Count) 'partial grant cleanup'
        Reject { Step $dc ClientDirectory $secrets } '*state or privileges*'
    }
    foreach ($attempt in 1,2) { $initial=Step $dc ClientDirectory $secrets }
    Require ($state.addCount -eq 3 -and $state.delegated -and !$initial.sealed) 'idempotent account setup'

    $state.dns += '8.8.8.8'
    Reject { Step $cl ClientJoin $secrets } '*DC01 DNS*'
    $state.dns=@('10.77.0.4')
    $state.fresh=$false
    Reject { Step $cl ClientJoin $secrets } '*reuse*'
    $state.fresh=$true
    $joined = Step $cl ClientJoin $secrets
    Require ($joined.boot -match '^\d+$' -and $joined.reboot -and $state.joinCount -eq 1) 'join restart'
    # No computer visible yet. Closing the grant cannot depend on discovery.
    $state.sealed=$false
    $state.failDisable='hpcjoin09'
    Reject { Step $dc ClientSeal } '*revocation*'
    Require (!$state.delegated) 'ACE removed even on account error'
    $state.failDisable=''
    $closed=Step $dc ClientSeal
    Require (!$state.users.hpcjoin09.Enabled -and $closed.sealed) 'confirmed seal'
    $state.sealed=$true
    Reject { Step $dc ClientDirectory $secrets } '*state or privileges*'
    Reject { Step $dc ClientDirectoryCheck } '*only CL01*'
    $row=@{Name='CL01';Enabled=$true;DNSHostName='CL01.hpc.test';DistinguishedName="CN=CL01,$($state.ou.DistinguishedName)"}
    $state.computers=@($row,$row)
    Reject { Step $dc ClientDirectoryCheck } '*only CL01*'
    $state.computers=@($row)
    $state.delegated=$true
    Reject { Step $dc ClientDirectoryCheck } '*join grant*'
    Require $state.delegated 'audit must not change the ACL'
    $state.delegated=$false
    $state.users.hpcdeny09.SID.Value=$initial.submitSid
    Reject { Step $dc ClientDirectoryCheck } '*distinct SIDs*'
    $state.users.hpcdeny09.SID.Value=$initial.denySid
    $state.users.hpcsubmit09.Remove('adminCount')
    $state.users.hpcsubmit09.Remove('SIDHistory')
    foreach ($change in @(@{MemberOf=@('ops')},@{SIDHistory=@('admin')},@{PrimaryGroupID=512},@{adminCount=1},
            @{SID=@{Value="$($state.domainSid)-512"}},@{AccountExpirationDate=(Get-Date).AddMinutes(-1)})) {
        $original=$state.users.hpcsubmit09.Clone()
        foreach ($k in $change.Keys) { $state.users.hpcsubmit09[$k]=$change[$k] }
        Reject { Step $dc ClientDirectoryCheck } '*Run 09 account*'
        $state.users.hpcsubmit09=$original
    }

    $state.domain='other.test';$state.role=3
    Reject { Step $cl ClientMember } '*foreign domain*'
    $state.domain='hpc.test'
    Require (!(Step $cl ClientJoin).reboot -and $state.joinCount -eq 1) 'no duplicate join'
    $state.trust=$false
    Reject { Step $cl ClientMember } '*secure channel*'
    $state.trust=$true
    $state.head='10.77.0.99'
    Reject { Step $cl ClientMember } '*head DNS*'
    $state.head='10.77.0.10'
    $allowed=$state.admins
    foreach ($sid in 'S-1-1-0','S-1-5-11',"$($state.domainSid)-513","$($state.domainSid)-1224",$initial.submitSid,$initial.denySid) {
        $state.admins=$allowed+@($sid)
        Reject { Step $cl ClientMember } '*administrator grant*'
    }
    $state.admins=$allowed
    $member=Step $cl ClientMember
    $audited=Step $dc ClientDirectoryCheck
    Require ($audited.sealed -and $audited.submitSid -eq $member.submitSid -and $audited.denySid -eq $member.denySid -and
        $audited.denySid -ne $audited.submitSid) 'SID binding'
    $state.failDisable='hpcsubmit09'
    Reject { Step $dc ClientDisable } '*revocation*'
    Require (!$state.users.hpcdeny09.Enabled) 'independent user revocation'
    $state.failDisable=''
    foreach ($attempt in 1,2) { $null=Step $dc ClientDisable }
    Require (!@($state.users.Values | Where-Object Enabled).Count) 'cleanup'
    Write-Host 'PASS isolated client OU, bounded delegation, sealed retries, join, token guards, membership and partial cleanup'
} finally {
    $env:COMPUTERNAME=$old
    foreach ($secret in $secrets.Values) { $secret.Dispose() }
}
