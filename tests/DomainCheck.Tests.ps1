# Member acceptance, isolated from the local network and current user.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../src/guest/Main.ps1"

$cfg = @{
    private_ips=@{DC01='10.77.0.4';HN01='10.77.0.10';CN01='10.77.0.11';CN02='10.77.0.12'}
    sql_fqdn='lab.database.windows.net';sql_private_ip='10.77.1.10';action='DomainCheck'
}
$state = @{user='HPCLAB\hpcsetup';channel=$true;dns='';sql='10.77.1.10';domain='hpc.test';role=3}
function Get-CimInstance { @{PartOfDomain=$true; DomainRole=$state.role; Domain=$state.domain} }
function Get-GuestIdentity { $state.user }
function Test-ComputerSecureChannel { param($Server,$ErrorAction) ($Server -eq 'DC01.hpc.test') -and $state.channel }
function Resolve-DnsName {
    param($Name,$Server,$Type,[switch]$DnsOnly,[switch]$NoHostsFile)
    if (!$DnsOnly -or !$NoHostsFile -or $Server -ne $cfg.private_ips.DC01) { throw 'Incorrect DNS call' }
    $key=$Name.Split('.')[0]
    [pscustomobject]@{ Type='A'; IPAddress=$cfg.private_ips.$key }
    if ($state.dns -eq $key) { [pscustomobject]@{Type='A';IPAddress='10.200.1.1'} }
}
function Get-GuestAddress {
    param($Name)
    if ($Name -eq $cfg.sql_fqdn) { return $state.sql }
    return $cfg.private_ips.$Name
}
$previous = $env:COMPUTERNAME
try {
    $env:COMPUTERNAME='HN01'
    $result=Invoke-GuestPhase $cfg @{}
    if (!$result.ready -or !$result.secure_channel -or $result.sql_ip -ne $cfg.sql_private_ip) { throw 'Domain readiness' }
    foreach ($case in @(
        @{user='HN01\hpclabadmin'},@{channel=$false},@{role=5},@{domain='other.test'},
        @{dns='CN01'},@{sql='203.0.113.1'}
    )) {
        $key=@($case.Keys)[0]
        $original=$state[$key]
        $state[$key]=$case[$key]
        $failed=$false
        try { $null = Invoke-GuestPhase $cfg @{} }
        catch { $failed=$true }
        finally { $state[$key]=$original }
        if (!$failed) { throw "Accepted unexpected $key" }
    }
    $env:COMPUTERNAME='DC01'
    try { $null = Invoke-GuestPhase $cfg @{}; throw 'Unexpected success' }
    catch { if ($_.Exception.Message -notlike '*Incorrect DC action*') { throw } }
    Write-Host 'PASS domain setup identity, secure channel, DNS, private SQL and DC boundary'
} finally { $env:COMPUTERNAME=$previous }
