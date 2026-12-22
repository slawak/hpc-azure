# Optional -ClientBin points at the Bin directory extracted from the verified
# HpcClient_x64.msi. Only read PE bytes. Never load the extracted module.
# The remaining tests simulate Windows and persist only a temporary receipt.
[CmdletBinding()]
param([string]$ClientBin)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../src/guest/Main.ps1"
. "$PSScriptRoot/../src/guest/Setup.ps1"
. "$PSScriptRoot/../src/guest/ClientSetup.ps1"
. "$PSScriptRoot/../src/guest/ClientRuntime.ps1"

if ($ClientBin) {
    $pins=Get-HpcFullInstallHashes Client
    foreach ($name in $pins.Keys) {
        $path=(Resolve-Path -LiteralPath (Join-Path $ClientBin $name)).ProviderPath
        $bytes=[IO.File]::ReadAllBytes($path)
        if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) -ne $pins[$name]) {
            throw "Unexpected client payload $name."
        }
        $text=[Text.Encoding]::Unicode.GetString($bytes) + [Text.Encoding]::Unicode.GetString($bytes,1,$bytes.Length-1)
        if ($text -cnotmatch 'FileVersion\x00+6\.3\.8364\.0\x00') { throw "Wrong version in $name." }
    }
    Write-Host 'PASS seven extracted 8364 client payloads, pinned SHA-256 and PE version strings'
}

function Assert-Test($Ok,$Message) { if (!$Ok) { throw $Message } }
function Expect-Failure([scriptblock]$Block,[string]$Pattern) {
    try { & $Block } catch { if ($_.Exception.Message -like $Pattern) { return }; throw }
    throw "Expected $Pattern"
}

$config = @{
    action='ClientSetup';node='CL01';lab_id='run09-12345678';ca_thumbprint=('A'*40)
    private_ips=@{CL01='10.77.0.20';HN01='10.77.0.10'};sql_private_ip='10.77.1.10'
}
$state = @{
    identity='NT AUTHORITY\SYSTEM';boot=[datetime]::UtcNow.AddHours(-2);starts=0;exit=3010
    installed=$false;root=$false;userRoot=$false;leaf=$false;query='UntrustedRoot';queries=0
    domain='hpc.test';service='EventLog';firewall='True';listener=5985;ports=@(5802);sql='timeout';dns='10.77.0.10'
    logonMode='Auto';logonWaits=0;logonDelay=0
    build=8364;signer='CN=Microsoft Corporation';badHash='';cmdlet='Cmdlet';imports=0
}
$keys = @{}
foreach ($view in 'Registry64','Registry32') {
    $key = [pscustomobject]@{data=@{CertificateValidationType=2}}
    $key | Add-Member ScriptMethod Dispose {}
    $key | Add-Member ScriptMethod GetValue { param($Name) $this.data[$Name] }
    $key | Add-Member ScriptMethod GetValueKind { 'DWord' }
    $keys[$view]=$key
}
function Open-GuestHpcKey($View,$Writable) {
    Assert-Test (!$Writable) 'Client settings must be read-only.'
    $keys[$View]
}
function Get-GuestIdentity { $state.identity }
function Get-GuestAddress($Name) {
    Assert-Test ($Name -in 'HN01','HN01.hpc.test') 'Wrong DNS target'
    $state.dns
}
function Start-Sleep($Seconds) {
    Assert-Test ($Seconds -eq 10 -and $state.logonWaits -lt 30) 'Unexpected wait during client validation'
    $state.logonWaits++
}
function Get-CimInstance($ClassName,$Filter,$ErrorAction) {
    switch ($ClassName) {
        'Win32_OperatingSystem' { @{LastBootUpTime=$state.boot} }
        'Win32_ComputerSystem' { @{PartOfDomain=$true;DomainRole=3;Domain=$state.domain;Name='CL01'} }
        'Win32_Service' {
            if (!$Filter) { return @{Name=$state.service} }
            Assert-Test ($Filter -ceq "Name='seclogon'") 'Unexpected service probe'
            $status = if ($state.logonWaits -lt $state.logonDelay) { 'Start Pending' } else { 'Running' }
            @{Name='seclogon';StartMode=$state.logonMode;State=$status}
        }
        default { throw 'Unexpected CIM class' }
    }
}
function Get-NetFirewallProfile($PolicyStore) {
    Assert-Test ($PolicyStore -eq 'ActiveStore') 'Wrong firewall store'
    foreach ($name in 'Domain','Private','Public') {
        @{Name=$name;Enabled=$state.firewall;DisabledInterfaceAliases=@()}
    }
}
function Get-ClientHeadPorts { $state.ports }
function Get-NetTCPConnection { @{LocalPort=$script:state.listener} }
function Test-GuestSqlIsolation($Address) {
    Assert-Test ($Address -eq '10.77.1.10') 'Wrong endpoint'
    if ($state.sql -eq 'open') { throw 'SQL access' }
    $state.sql
}

$work = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
$receipt = Join-Path $work 'client-install.json'
$binPath = Join-Path $work 'Bin'
function Get-GuestWorkPath { $work }
function Get-ClientBin { $binPath }
function Test-Path($LiteralPath) {
    switch ($LiteralPath) {
        $receipt { return [IO.File]::Exists($receipt) }
        'HKLM:\SOFTWARE\Microsoft\HPC' { return $state.installed }
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\HPC' { return $false }
        "Cert:\LocalMachine\Root\$($config.ca_thumbprint)" { return $state.root }
        "Cert:\CurrentUser\Root\$($config.ca_thumbprint)" { return $state.userRoot }
        'Cert:\CurrentUser\TrustedPeople' { return $true }
        'Cert:\LocalMachine\TrustedPeople' { return $false }
        default { throw "Unexpected path $LiteralPath" }
    }
}
function Get-ChildItem($LiteralPath) {
    Assert-Test ($LiteralPath -match '^Cert:\\(LocalMachine|CurrentUser)\\(Root|My|TrustedPeople)$') 'Wrong store'
    if ($state.leaf -and $LiteralPath -eq 'Cert:\CurrentUser\My') {
        @{Subject='CN=HN01';HasPrivateKey=$true}
    }
}
function Get-HpcSetupMedia($Work) { Join-Path $Work 'setup.exe' }
function Get-FileHash($LiteralPath,$Algorithm) {
    Assert-Test ($Algorithm -eq 'SHA256') 'Wrong digest'
    $name = Split-Path $LiteralPath -Leaf
    $pins = Get-HpcFullInstallHashes Client
    $pins['HpcClient_x64.msi']='2af4c4f61fb79e1caac37eb7aa9ee82e9e7956b1a7439ebec02f4b7567d9ec1c'
    $pins['HpcSetupChainer.exe']='8302c5f9b53e24820c7b2049847f8d2a17ed2d659256d98ed292c5f9820c781b'
    Assert-Test ($pins.ContainsKey($name)) 'Unexpected file'
    if ($name -eq $state.badHash) { return @{Hash='changed'} }
    @{Hash=$pins[$name]}
}
function Start-Process($FilePath,$WorkingDirectory,$ArgumentList,[switch]$PassThru,[switch]$Wait) {
    Assert-Test ($FilePath -eq (Join-Path $work 'setup.exe') -and $WorkingDirectory -eq $work -and $PassThru -and $Wait) 'Launch'
    Assert-Test ($ArgumentList -ceq '-Unattend -Client -CertificateValidation:CheckCACN') 'Client arguments'
    Assert-Test ((Get-Content $receipt -Raw | ConvertFrom-Json).code -eq -1) 'No prior reservation'
    $state.starts++
    @{ExitCode=$state.exit}
}
function Get-Item($LiteralPath,[switch]$Force) {
    @{Attributes=0;VersionInfo=@{FileMajorPart=6;FileMinorPart=3;FileBuildPart=$state.build;FilePrivatePart=0}}
}
function Get-AuthenticodeSignature($LiteralPath) { @{Status='Valid';SignerCertificate=@{Subject=$state.signer}} }
function Import-Module($Name,[switch]$Global) {
    Assert-Test ($Global -and $Name -eq (Join-Path $binPath 'ccppsh.dll')) 'Unexpected module'
    $state.imports++
}
function Get-Command($Name) {
    @{CommandType=$state.cmdlet;ImplementingType=@{Assembly=@{Location=(Join-Path $binPath 'ccppsh.dll')}}}
}
function Get-HpcJob($Scheduler,$Owner,$State,$ErrorAction) {
    # Use script:state because the actual cmdlet has a -State parameter.
    Assert-Test ($Scheduler -ceq 'HN01' -and $Owner -eq 'HPCLAB\hpcsubmit09' -and
        $State -eq 'All' -and $ErrorAction -eq 'Stop') 'Unsafe trust query'
    $script:state.queries++
    if ($script:state.query) { throw $script:state.query }
}

$previous = $env:COMPUTERNAME
$env:COMPUTERNAME = 'CL01'
$null = [IO.Directory]::CreateDirectory($work)
try {
    foreach ($name in 'Microsoft HPC Pack 2019','Microsoft (R) HPC Pack 2019') {
        $allowed = Join-Path $work $name
        Assert-Test ((Get-ClientHome $work "$allowed\") -ceq $allowed) 'Client installation root'
    }
    Expect-Failure { Get-ClientHome $work $binPath } '*installation path*'
    $config.node='HN01'
    Expect-Failure { Invoke-ClientSetup $config } '*target*'
    $config.node='CL01'
    $config.action='ClientCheck'
    Expect-Failure { Invoke-ClientSetup $config } '*Missing client*'
    $config.action='ClientSetup'
    $state.installed=$true
    Expect-Failure { Invoke-ClientSetup $config } '*existing*'
    $state.installed=$false
    $state.badHash='HpcClient_x64.msi'
    Expect-Failure { Invoke-ClientSetup $config } '*media*'
    $state.badHash=''
    $pending=Invoke-ClientSetup $config
    $repeat=Invoke-ClientSetup $config
    Assert-Test ($pending.reboot -and $repeat.reboot -and !$pending.ready -and $pending.code -eq 3010) '3010 lost'
    $config.action='ClientCheck'
    Expect-Failure { Invoke-ClientSetup $config } '*restart*'
    $state.boot=$state.boot.AddMinutes(10)
    $config.action='ClientSetup'
    $resumed=Invoke-ClientSetup $config
    Assert-Test (!$resumed.reboot -and $resumed.ready -and $resumed.boot -eq $pending.boot -and $state.starts -eq 1) 'Repeated setup'
    # Reproduce delayed service startup after boot without a second installation.
    $config.action='ClientCheck'
    $state.logonDelay=31
    try { $null=Invoke-ClientSetup $config; throw 'Missing timeout.' }
    catch {
        Assert-Test ($_.Exception.Message -ceq 'Secondary Logon readiness timeout.') 'Unexpected readiness error'
        Assert-Test ((Get-ClientErrorSummary ClientCheck $_) -clike '* readiness=seclogon') 'Missing readiness diagnostic'
    }
    Assert-Test ($state.logonWaits -eq 30 -and $state.starts -eq 1 -and $state.queries -eq 0) 'Unbounded or unsafe retry'
    $state.logonWaits=0
    $state.logonMode='Disabled'
    Expect-Failure { Invoke-ClientSetup $config } '*Secondary Logon configuration*'
    Assert-Test ($state.logonWaits -eq 0) 'Disabled service must fail immediately'
    $state.logonMode='Auto'
    $state.logonDelay=3
    $health=Invoke-ClientSetup $config
    Assert-Test ($health.ready -and $state.logonWaits -eq 3 -and $state.starts -eq 1) 'Did not resume verification only.'
    try { throw 'Secondary Logon readiness timeout. PRIVATE' }
    catch { Assert-Test ((Get-ClientErrorSummary ClientCheck $_) -notmatch 'PRIVATE|readiness') 'Leaked guest error.' }
    try { throw 'HPC setup exit code 1603' }
    catch { Assert-Test ((Get-ClientErrorSummary ClientSetup $_) -clike '* setup=1603') 'Missing setup diagnostic.' }
    $config.action='ClientSetup'
    $config.lab_id='changed'
    Expect-Failure { Invoke-ClientSetup $config } '*receipt*'
    $config.lab_id='run09-12345678'
    [IO.File]::Delete($receipt)
    $state.exit=1603
    Expect-Failure { Invoke-ClientSetup $config } '*exit code 1603'
    Expect-Failure { Invoke-ClientSetup $config } '*receipt*'
    [IO.File]::Delete($receipt)
    $state.exit=0
    $installed=Invoke-ClientSetup $config
    Assert-Test ($installed.ready -and !$installed.reboot -and $state.starts -eq 3) 'Setup replayed after failure'
    $config.action='ClientCheck'
    $health=Invoke-ClientSetup $config
    Assert-Test ($health.ready -and $health.firewall -and $health.sql_tcp -eq 'timeout' -and
        $health.version -ceq '6.3.8364.0' -and $health.verified_files.Count -eq 7 -and $health.role -eq 'Client' -and $health.validation -eq 2 -and
        $health.ports.Count -eq 1 -and $health.ports[0] -eq 5802) 'Client health'
    foreach ($case in @(
        @('domain','other.test','*domain member*'),@('service','HpcNodeManager','*service*'),
        @('service','MSSQL$TEST','*service*'),@('firewall','False','*firewall*'),@('listener',9093,'*listener*'),
        @('ports',@(),'*endpoint*'),@('sql','open','*SQL access*'),@('dns','127.0.0.1','*address*'),
        @('signer','CN=Other','*Authenticode*'),@('build',8363,'*binary*'),@('badHash','job.exe','*binary*'),
        @('badHash','HpcClientVersion.dll','*binary*'),@('badHash','HpcCommon.dll','*binary*'),
        @('badHash','Microsoft.Hpc.Scheduler.Session.dll','*binary*'),
        @('cmdlet','Function','*implementation*'),@('leaf',$true,'*leaf*'),@('identity','HPCLAB\hpcsubmit09','*SYSTEM*')
    )) {
        $old=$state[$case[0]]
        $state[$case[0]]=$case[1]
        Expect-Failure { Invoke-ClientSetup $config } $case[2]
        $state[$case[0]]=$old
    }
    foreach ($data in $keys.Values.data) {
        $data.CertificateValidationType=1
        Expect-Failure { Assert-ClientUtilities } '*strict*'
        $data.CertificateValidationType=2
        $data.InstalledRole=@('Client','CN')
        Expect-Failure { Assert-ClientUtilities } '*server role*'
        $data.Remove('InstalledRole')
        $data.SSLThumbprint='A'*40
        Expect-Failure { Assert-ClientUtilities } '*binding*'
        $data.Remove('SSLThumbprint')
    }
    $env:CCP_SCHEDULER='elsewhere'
    try { Expect-Failure { Assert-ClientUtilities } '*scheduler*' }
    finally { Remove-Item Env:CCP_SCHEDULER }
    Assert-Test (@(Assert-ClientUtilities).Count -eq 0 -and $state.imports -gt 0) 'Unexpected output or missing import'
    $config.action='ClientTrustDenied'
    Expect-Failure { Invoke-ClientSetup $config } '*identity*'
    $state.identity='HPCLAB\hpcsubmit09'
    $state.userRoot=$true
    Expect-Failure { Invoke-ClientSetup $config } '*store*'
    $state.userRoot=$false
    $denied=Invoke-ClientSetup $config
    Assert-Test ($denied.ready -and $denied.trust -eq 'Denied') 'Untrusted root not detected'
    foreach ($hr in 0x800B0109,0x80090325,0x800B010F,0x80070005) {
        $inner=[Runtime.InteropServices.COMException]::new('Transport exception',$hr)
        $wrapper=[InvalidOperationException]::new('Scheduler query failed',$inner)
        Assert-Test ((Test-ClientUntrustedRoot $wrapper) -eq ($hr -in 0x800B0109,0x80090325)) 'Wrong trust HRESULT'
    }
    foreach ($errorText in 'Access denied','Connection timeout','certificate name mismatch','Revoked','Unknown TLS error') {
        $state.query=$errorText
        Expect-Failure { Invoke-ClientSetup $config } $errorText
    }
    $state.query=''
    Expect-Failure { Invoke-ClientSetup $config } '*unexpectedly succeeded*'
    $config.action='ClientTrustOk'
    Expect-Failure { Invoke-ClientSetup $config } '*store*'
    $state.root=$true
    $state.query='0x800B0109'
    Expect-Failure { Invoke-ClientSetup $config } '0x800B0109'
    $state.query=''
    $accepted=Invoke-ClientSetup $config
    Assert-Test ($accepted.ready -and $accepted.trust -eq 'Accepted' -and $state.queries -eq 9) 'Trust query missing'
    Write-Host 'PASS simulated CL01 setup, restart, isolation, roles, binaries, scheduler and explicit trust failure'
} finally {
    $env:COMPUTERNAME=$previous
    [IO.Directory]::Delete($work,$true)
}
