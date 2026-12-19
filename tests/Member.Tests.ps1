# Member workflow tests use no Windows, DNS or LDAP connection.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../src/guest/Member.ps1"
function Assert-MemberTest($ok,$label) { if (!$ok) { throw "Failed: $label" } }
function Expect-Rejection([scriptblock]$block,$label) {
    try { & $block } catch { if ($_.Exception.Message -like $label) { return }; throw }
    throw "Expected $label"
}
$config = [pscustomobject]@{
    private_ips=@{DC01='10.77.0.4';HN01='10.77.0.10';CN01='10.77.0.11';CN02='10.77.0.12'}
    node='HN01';domain_fqdn='hpc.test';domain_netbios='HPCLAB'
}
$secret = @{join_password=(ConvertTo-SecureString ([guid]::NewGuid().ToString()) -AsPlainText -Force)}
$sim = @{
    domain='WORKGROUP';joined=$false;role=2;dns=@('10.77.0.4');dc='DC01.hpc.test.'
    sleeps=0;join=0;trust=$true;exists=$false;added=0;admin=@();ip='10.77.0.10';success=$true
}
function Get-NetIPAddress { param($IPAddress,$AddressFamily) @{AddressState='Preferred';InterfaceIndex=4} }
function Get-DnsClientServerAddress { param($InterfaceIndex,$AddressFamily) @{ServerAddresses=$sim.dns} }
function Get-CimInstance($ClassName) {
    if ($ClassName -eq 'Win32_OperatingSystem') { return @{LastBootUpTime=[datetime]'2026-03-01'} }
    @{Name=$env:COMPUTERNAME;DomainRole=$sim.role;Domain=$sim.domain;PartOfDomain=$sim.joined}
}
function Resolve-DnsName {
    param($Type,$Name,$Server,[switch]$DnsOnly,[switch]$NoHostsFile)
    if (!$DnsOnly -or !$NoHostsFile -or $Server -ne '10.77.0.4') { throw 'Incorrect DNS query' }
    switch ($Name) {
        '_ldap._tcp.dc._msdcs.hpc.test.' { [pscustomobject]@{ Type='SRV'; NameTarget=$sim.dc;Port=389 } }
        'DC01.hpc.test.' { [pscustomobject]@{ Type='A';IPAddress='10.77.0.4' } }
        default { [pscustomobject]@{Type='A';IPAddress=$sim.ip} }
    }
}
function Start-Sleep { param($Seconds) $sim.sleeps++ }
function Test-ComputerSecureChannel { param($Server) $sim.trust }
function Register-DnsClient {}
function Assert-LabFreshComputer {
    param($Node,$Credential)
    if ($sim.exists) { throw 'Existing computer name. Refusing account reuse.' }
    Assert-MemberTest ($Credential.UserName -eq 'HPCLAB\hpcjoin') 'limited join credential'
}
function Add-Computer {
    param($DomainName,$Server,$OUPath,$Credential,[switch]$Force,[switch]$PassThru,[switch]$Restart)
    Assert-MemberTest ($DomainName -eq 'hpc.test' -and $Server -eq 'DC01.hpc.test' -and
        $OUPath -eq 'OU=HPC,DC=hpc,DC=test' -and $Credential.UserName -eq 'HPCLAB\hpcjoin' -and
        $PassThru -and $Force -and !$Restart) 'join arguments'
    $sim.join++
    @{HasSucceeded=$sim.success}
}
function Get-LabMemberSid($Name) {
    if ($Name -eq 'hpcjob') { return 'S-1-5-21-1-2-3-1111' }
    return 'S-1-5-21-1-2-3-2222'
}
function Get-LocalGroupMember {
    param($SID)
    foreach ($id in $sim.admin) { [pscustomobject]@{SID=@{Value=$id}} }
}
function Add-LocalGroupMember {
    param($SID,$Member)
    Assert-MemberTest ($SID -eq 'S-1-5-32-544' -and $Member -eq 'HPCLAB\hpcsetup') 'local grant'
    $sim.admin += Get-LabMemberSid 'hpcsetup'
    $sim.added++
}
$before = $env:COMPUTERNAME
try {
    $env:COMPUTERNAME='DC01'
    Expect-Rejection { Invoke-LabMember DomainJoin $config $secret } '*inventory*'
    $env:COMPUTERNAME='HN01'
    Expect-Rejection { Invoke-LabMember Member $config @{} } '*joined member*'
    $sim.dns += '8.8.8.8'
    Expect-Rejection { Invoke-LabMember DomainJoin $config $secret } '*DC01 for DNS*'
    $sim.dns = @('10.77.0.4')
    $sim.dc = 'other.example.'
    Expect-Rejection { Invoke-LabMember DomainJoin $config $secret } '*verify AD*'
    Assert-MemberTest ($sim.sleeps -eq 23) 'bounded DNS retries'
    $sim.dc = 'DC01.hpc.test.'
    $sim.exists=$true
    Expect-Rejection { Invoke-LabMember DomainJoin $config $secret } '*account reuse*'
    Assert-MemberTest ($sim.join -eq 0) 'no join on unsafe preflight'
    $sim.exists=$false
    $sim.success=$false
    Expect-Rejection { Invoke-LabMember DomainJoin $config $secret } '*did not succeed*'
    $sim.success=$true
    $result=Invoke-LabMember DomainJoin $config $secret
    Assert-MemberTest ($result.boot -and $result.reboot -and $sim.join -eq 2) 'post-join restart'
    $sim.joined=$true; $sim.domain='foreign.test';$sim.role=3
    Expect-Rejection { Invoke-LabMember DomainJoin $config $secret } '*foreign domain*'
    $sim.domain='hpc.test'
    $result=Invoke-LabMember DomainJoin $config @{}
    Assert-MemberTest (!$result.reboot -and $sim.join -eq 2) 'no join replay'
    $sim.trust=$false
    Expect-Rejection { Invoke-LabMember Member $config @{} } '*verify AD*'
    $sim.trust=$true; $sim.ip='10.77.0.12'
    Expect-Rejection { Invoke-LabMember Member $config @{} } '*verify AD*'
    foreach ($name in 'HN01','CN01','CN02') {
        $config.node=$env:COMPUTERNAME=$name
        $sim.ip=$config.private_ips.$name
        foreach ($blocked in 'S-1-5-21-1-2-3-1111','S-1-5-11','S-1-5-21-1-2-3-513') {
            $sim.admin=@($blocked)
            Expect-Rejection { Invoke-LabMember Member $config @{} } '*administrator grant*'
        }
        $sim.admin=@()
        foreach ($attempt in 1,2) {
            $result=Invoke-LabMember Member $config @{}
            Assert-MemberTest ($result.ready -and $result.node -eq $name) 'member ready'
        }
    }
    Assert-MemberTest ($sim.added -eq 3) 'exactly one grant per VM'
    Write-Host 'PASS AD members: join, secure channel, DNS, idempotency and administrator guards (mocks)'
} finally { $env:COMPUTERNAME=$before }
