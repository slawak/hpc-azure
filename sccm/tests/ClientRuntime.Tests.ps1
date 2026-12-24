#requires -Version 7.4
# Real protected-state format, mocked Windows and setup calls, no network.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root = "$PSScriptRoot/.."
. "$root/Common.ps1"
. "$root/Client/Profile.ps1"
. "$root/Client/Install.ps1"
. "$root/Client/Runtime.ps1"
function Reject([scriptblock]$Test,[string]$Pattern) {
    try { $null = & $Test } catch {
        if ($_.Exception.Message -like $Pattern) { return }
        throw
    }
    throw "Accepted an invalid case: $Pattern"
}
$fixture = Read-HpcJson "$root/examples/Client.json"
$original = $env:COMPUTERNAME
$dir = [IO.Directory]::CreateTempSubdirectory('hpc-client-ts')
$sim = @{
    Code=0; Boot=[datetime]::UtcNow.AddMinutes(-60).Ticks; Setup=0; Checked=0
    Listener=135; Networks='Domain','Public','Private'; Name='CL01'; Wait=$false
    Address=$fixture.ClientAddress; Private=$false; Broken=$false; Sql=$false
}
$bytes = [byte[]](100,50,23)
$fixture.RootSha256 = @([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)))
function Assert-HpcClientDns([string]$Name,[string]$Address) {
    if ($Address -notin $fixture.HeadAddress,$fixture.SqlAddress) { throw 'Wrong DNS target.' }
}
function Get-ChildItem($LiteralPath,$ErrorAction) {
    if ($LiteralPath -ne 'Cert:\LocalMachine\Root') { throw 'Wrong store.' }
    [pscustomobject]@{
        RawData=$bytes; HasPrivateKey=$sim.Private
        Extensions=@{'2.5.29.19'=@{CertificateAuthority=$true}}
        NotBefore=[datetime]::Now.AddDays(-1); NotAfter=[datetime]::Now.AddDays(1)
    }
}
function Get-NetIPAddress($AddressFamily,$AddressState,$ErrorAction) { [pscustomobject]@{IPAddress=$sim.Address} }
function Get-NetFirewallProfile($PolicyStore,$ErrorAction) {
    foreach ($n in $sim.Networks) { [pscustomobject]@{Name=$n; Enabled=$true; DisabledInterfaceAliases=@()} }
}
function Get-NetTCPConnection($State,$ErrorAction) { [pscustomobject]@{LocalPort=$sim.Listener} }
function Assert-HpcClientSqlTimeout($Address,$Port) {
    if ($Address -cne $fixture.SqlAddress -or $Port -ne $fixture.SqlPort -or $sim.Sql) { throw 'ClientSqlReachable' }
}
function Assert-HpcClientReady([switch]$AfterRestart) { $sim.Wait=$AfterRestart.IsPresent }
function Test-ComputerSecureChannel($ErrorAction) { return !$sim.Broken }
function Assert-HpcClientMachine($Profile) { if ($Profile.Client -ne $sim.Name) { throw 'Wrong machine.' } }
function Get-HpcClientBoot { $sim.Boot }
function Invoke-HpcClientInstall($Profile,$MediaPath,$StateRoot,$Revision) {
    $sim.Setup++
    Write-HpcOnce "$StateRoot/client-install.json" @{
        Node=$Profile.Client; Cluster=$Profile.Name; Revision=$Revision
        Boot=$sim.Boot; Code=$sim.Code; Build='6.3.8364.0'
    }
    [pscustomobject]@{Boot=$sim.Boot; Code=$sim.Code; Reused=$false}
}
function Assert-HpcClientInstalled($Profile) { $sim.Checked++ }
try {
    $env:COMPUTERNAME = $fixture.Client
    $argsTS = @{
        Profile=$fixture; Revision='b'*64; StateRoot=$dir.FullName; MediaPath='v8364.zip'
        SequenceId='H1012345'; DeploymentId='H1099887'
    }
    foreach ($case in @(
        @{Field='Address'; Value='192.0.2.1'; Reason='ClientAddressMismatch'},
        @{Field='Private'; Value=$true; Reason='Expected valid public*'},
        @{Field='Networks'; Value=@('Domain','Domain','Public'); Reason='ClientFirewall'},
        @{Field='Sql'; Value=$true; Reason='ClientSqlReachable'},
        @{Field='Broken'; Value=$true; Reason='DomainChannelTimeout'},
        @{Field='Listener'; Value=5999; Reason='ClientListener'}
    )) {
        $old=$sim[$case.Field]; $sim[$case.Field]=$case.Value
        Reject { Invoke-HpcClientPhase @argsTS -Phase Execute } $case.Reason
        $sim[$case.Field]=$old
    }
    if ($sim.Setup -or $dir.GetFiles().Count) { throw 'Setup reached before successful checks.' }
    foreach ($code in 0,3010) {
        $sim.Code=$code
        $state = [IO.Directory]::CreateDirectory((Join-Path $dir.FullName "test$code")).FullName
        $argsTS.StateRoot=$state
        $flag = Invoke-HpcClientPhase @argsTS -Phase Execute
        if (($code -eq 0 -and $flag -cne 'No') -or ($code -eq 3010 -and $flag -cne 'Yes')) { throw 'Wrong MCM reboot variable.' }
        Reject { Invoke-HpcClientPhase @argsTS -Phase Execute } 'ReviewClientState'
        $other=$argsTS.Clone(); $other.DeploymentId='H1099999'
        Reject { Invoke-HpcClientPhase @other -Phase Verify -RebootFlag $flag } 'WrongClientAssignment'
        Reject { Invoke-HpcClientPhase @argsTS -Phase Verify -RebootFlag 'other' } 'ClientBootMismatch'
        if ($code -eq 3010) {
            Reject { Invoke-HpcClientPhase @argsTS -Phase Verify -RebootFlag $flag } 'ClientBootMismatch'
            $sim.Boot++
        } else {
            $sim.Boot++
            Reject { Invoke-HpcClientPhase @argsTS -Phase Verify -RebootFlag $flag } 'ClientBootMismatch'
            $sim.Boot--
        }
        Invoke-HpcClientPhase @argsTS -Phase Verify -RebootFlag $flag
        $proof = Read-HpcJson "$state/accepted.json"
        if ($sim.Wait -ne ($code -eq 3010) -or $proof.Code -ne $code -or $proof.DeploymentId -ne $argsTS.DeploymentId -or
            $proof.Boot -ne $sim.Boot -or $proof.SqlProbe -ne 'Timeout') { throw 'Wrong device evidence.' }
        Reject { Invoke-HpcClientPhase @argsTS -Phase Verify -RebootFlag $flag } 'ClientAlreadyAccepted'
    }
    if ($sim.Setup -ne 2 -or $sim.Checked -ne 2) { throw 'Unexpected setup or verification count.' }
    'PASS client TS 0/3010, trust, firewall, SQL isolation, service, boot, assignment and replay checks.'
} finally {
    $env:COMPUTERNAME=$original
    $dir.Delete($true)
}
