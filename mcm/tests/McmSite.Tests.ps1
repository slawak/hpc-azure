#requires -Version 7.4
using namespace System.Security.Cryptography
using namespace System.Security.Cryptography.X509Certificates
# No network, host service changes, installer, SQL connection or Windows trust-store access.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../agent/site/Site.ps1"
. "$PSScriptRoot/Fixtures.ps1"

$approved = [pscustomobject]@{
    MediaSha256='A'*64;ModuleSha256='B'*64;AcceptLicenseTerms=$true
    ApproveTemporarySqlAdmin=$true;sha256='C'*64
}
$cm = 'HPCLAB\McmAdmin'
$sql = 'SQL01\hpclabadmin'
$system = 'NT AUTHORITY\SYSTEM'
foreach ($row in @(
    @('Sql','CM01',$cm),@('Sql','SQL01',$sql),@('SqlTls','SQL01',$sql),@('PinSqlTls','HN01',$system),
    @('Prerequisites','CM01',$cm),@('Site','CM01',$cm),@('Boundary','CM01',$cm),@('Validate','CM01',$cm),
    @('EnableSqlInit','SQL01',$sql),@('RevokeSqlInit','SQL01',$sql),@('Client','SQL01',$system),
    @('Client','HN01',$system),@('Client','CN01',$system),@('Client','CN02',$system)
)) {
    $request = [pscustomobject]@{Action=$row[0];Node=$row[1];Payload=$approved}
    $opts = Get-AgentSiteParameters $request $row[1] $row[2]
    if ($opts.Phase -cne $row[0]) { throw 'Incorrect dispatch.' }
    Assert-Blocked { Get-AgentSiteParameters $request DC01 $row[2] } 'machine'
    Assert-Blocked { Get-AgentSiteParameters $request $row[1] 'HPCLAB\hpcsetup' } 'administrator|LocalSystem'
}
$request = [pscustomobject]@{Action='EnableSqlInit';Node='SQL01';Payload=@{ApproveTemporarySqlAdmin='false'}}
Assert-Blocked { Get-AgentSiteParameters $request SQL01 $sql } 'approval'
$request.Action = 'Sql'
$request.Payload = @{AcceptLicenseTerms='false';MediaSha256='A'*64;ModuleSha256='B'*64}
Assert-Blocked { Get-AgentSiteParameters $request SQL01 $sql } 'approval'
$request.Payload.AcceptLicenseTerms = $true
$request.Payload.ModuleSha256 = 'bogus'
Assert-Blocked { Get-AgentSiteParameters $request SQL01 $sql } 'module'
$request.Action = 'Other'
Assert-Blocked { Get-AgentSiteParameters $request SQL01 $sql } 'Unknown'

$devices = @(foreach ($name in 'SQL01','HN01','CN01','CN02') {
    [pscustomobject]@{Name=$name;ResourceID=@{SQL01=11;HN01=12;CN01=13;CN02=14}[$name]}
})
$ids = Get-AgentSiteDevices $devices
if ($ids.Count -ne 4 -or $ids.CN02 -ne 14) { throw 'Missing validated devices.' }
Assert-Blocked { Get-AgentSiteDevices $devices[0..2] } 'Missing'
Assert-Blocked { Get-AgentSiteDevices ($devices+$devices[0]) } 'Duplicate'
$devices[0].ResourceID = 13
Assert-Blocked { Get-AgentSiteDevices $devices } 'Duplicate'
$devices[0].Name = 'CM01'
Assert-Blocked { Get-AgentSiteDevices $devices } 'foreign'

$rsa = [RSA]::Create(3072)
try {
    $request = [CertificateRequest]::new('CN=SQL01.hpc.test',$rsa,[HashAlgorithmName]::SHA256,[RSASignaturePadding]::Pkcs1)
    $san = [SubjectAlternativeNameBuilder]::new()
    $san.AddDnsName('SQL01.hpc.test')
    $san.AddDnsName('SQL01')
    $request.CertificateExtensions.Add($san.Build())
    $oids = [OidCollection]::new()
    [void]$oids.Add([Oid]::new('1.3.6.1.5.5.7.3.1'))
    $request.CertificateExtensions.Add([X509EnhancedKeyUsageExtension]::new($oids,$false))
    $leaf = $request.CreateSelfSigned([datetimeoffset]::Now.AddMinutes(-1),[datetimeoffset]::Now.AddDays(1))
    try {
        $pin = [Convert]::ToHexString([SHA256]::HashData($leaf.RawData))
        $der = [Convert]::ToBase64String($leaf.RawData)
        Assert-AgentSqlPin $der $pin
        Assert-Blocked { Assert-AgentSqlPin $der ('0'*64) } 'pin'
        $other = [X509Certificate2Collection]::new($leaf).Export([X509ContentType]::Pkcs7)
        Assert-Blocked { Assert-AgentSqlPin ([Convert]::ToBase64String($other)) ([Convert]::ToHexString([SHA256]::HashData($other))) } 'certificate'
    } finally { $leaf.Dispose() }
} finally { $rsa.Dispose() }

& {
    $readers = @('HPCLAB\SQL01$','HPCLAB\HN01$','HPCLAB\CN01$','HPCLAB\CN02$')
    $state = @{share=$null;acl=@();reject=$true}
    function Get-SmbShare { param($Name) $state.share }
    function Get-SmbServerConfiguration { @{RejectUnencryptedAccess=$state.reject} }
    function Get-SmbShareAccess { param($Name) $state.acl }
    function New-SmbShare {
        param($Name,$Path,$ReadAccess,$EncryptData,$CachingMode,$FolderEnumerationMode)
        if ($Name -ne 'Hpc08Client$' -or $FolderEnumerationMode -ne 'AccessBased') { throw 'Unexpected share.' }
        $state.share = @{Path=$Path;EncryptData=$EncryptData;CachingMode=$CachingMode}
        $state.acl = @(foreach ($entry in $ReadAccess) {
            @{AccountName=$entry;AccessRight='Read';AccessControlType='Allow'}
        })
    }
    function Remove-SmbShare { param($Name,[switch]$Confirm,[switch]$Force) $state.share=$null }
    Set-AgentClientShare fixture $readers
    Set-AgentClientShare fixture $readers
    $state.acl[0].AccessRight='Change'
    Assert-Blocked { Set-AgentClientShare fixture $readers } 'ACL'
    $state.acl[0].AccessRight='Read'
    $state.share.EncryptData=$false
    Assert-Blocked { Set-AgentClientShare fixture $readers } 'encryption'
    $state.share.EncryptData=$true
    $state.reject=$false
    Assert-Blocked { Set-AgentClientShare fixture $readers } 'encryption'
    $state.reject=$true
    Set-AgentClientShare fixture $readers -Close
    if ($state.share) { throw 'Share remained open.' }
}

$base = [IO.Directory]::CreateTempSubdirectory('h08-agent-site-').FullName
try {
    $null = [IO.Directory]::CreateDirectory("$base/data/sub")
    [IO.File]::WriteAllText("$base/data/sub/setup.txt",'sample media')
    $hash = Get-SiteMediaHash "$base/data"
    Copy-AgentSiteTree "$base/data" "$base/copy" $hash
    Copy-AgentSiteTree "$base/data" "$base/copy" $hash
    [IO.File]::WriteAllText("$base/copy/sub/setup.txt",'changed')
    Assert-Blocked { Copy-AgentSiteTree "$base/data" "$base/copy" $hash } 'digest|SHA-256'

    & {
        $state = @{installed=$false;calls=0;bad=$false}
        function Test-AgentSitePending { $false }
        function Test-AgentComponent { param($Phase) $state.installed }
        Assert-Blocked { Assert-AgentComponentState Site runtimeRestart '111' '111' } 'Restart'
        Assert-Blocked { Assert-AgentComponentState Sql runtimeRestart '111' '222' } 'intent'
        Assert-AgentComponentState Site runtimeRestart '111' '222'
        $state.installed=$true
        Assert-Blocked { Assert-AgentComponentState Site runtimeRestart '111' '222' } 'Unexpected site'
        $state.installed=$false
        function Invoke-AgentSiteScript {
            param($Options)
            $state.calls++
            if ($state.bad) { throw 'Partial SQL install.' }
            if ($state.calls -eq 1) { throw 'Installer requires a restart. Reboot, verify and resume the phase.' }
        }
        $request = [pscustomobject]@{Node='CM01';Action='Sql';Payload=$approved}
        $opts = Get-AgentSiteParameters $request CM01 $cm
        $result = Invoke-AgentSiteInstall $request $opts $base '111'
        if ($result.ready -or !$result.reboot -or $result.boot -ne '111') { throw 'Missing reboot request.' }
        Assert-Blocked { Invoke-AgentSiteInstall $request $opts $base '111' } 'Restart'
        Assert-Blocked { Invoke-AgentSiteInstall $request $opts $base '222' } 'missing installed'
        $state.installed = $true
        $result = Invoke-AgentSiteInstall $request $opts $base '222'
        if (!$result.ready -or $result.reboot -or $state.calls -ne 2) { throw 'Incorrect SQL recovery.' }
        $opts.MediaSha256='C'*64
        Assert-Blocked { Invoke-AgentSiteInstall $request $opts $base '222' } 'Changed'
        $opts.MediaSha256='A'*64
        $state.bad=$true
        Assert-Blocked { Invoke-AgentSiteInstall $request $opts $base '222' } 'Partial SQL'
        Assert-Blocked { Invoke-AgentSiteInstall $request $opts $base '222' } 'previous installer intent'
        if ($state.calls -ne 3) { throw 'Re-executed ambiguous installer.' }
        if (!(Test-AgentSiteReboot Client 'C:\Hpc08Media\Client\ccmsetup.exe failed with exit code 7. Check local setup log.')) {
            throw 'Rejected documented client reboot.'
        }
        if (Test-AgentSiteReboot Client 'setup interrupt') { throw 'Accepted unknown installer failure.' }
    }
} finally { Remove-Item -Recurse -Force -LiteralPath $base }

& {
    $state = @{calls=0}
    function Start-Sleep { param($Seconds) }
    function Invoke-AgentSiteScript {
        param($Options)
        $state.calls++
        if ($state.calls -eq 1) { throw 'Wait for Enhanced HTTP and rerun Boundary. Check mpcontrol.log.' }
        'ready'
    }
    if ((Invoke-AgentSiteWithWait @{Phase='Boundary'}) -ne 'ready' -or $state.calls -ne 2) {
        throw 'Enhanced HTTP wait did not resume correctly.'
    }
}
Write-Host 'PASS MCM guest phase boundaries, SQL leaf pin, encrypted read-only client, restart journal and readiness wait'
& {
    function Invoke-AgentSiteScript { throw 'Original client installer failure.' }
    function Test-AgentComponent { throw 'Do not retry an unrelated failure.' }
    Assert-Blocked { Invoke-AgentSiteWithWait @{Phase='Client'} } 'Original client installer failure'
}
# Verify arm-before-grant and disarm-only-after-confirmed-revocation. Parse but do
# not run the scheduled task or connect to a local database.
& {
    $oldComputer = $env:COMPUTERNAME
    $state = @{task=$null;calls=[Collections.Generic.List[string]]::new();fail=$false;minutes=65;role=0}
    function Invoke-SiteAdminSql {
        param($Statement)
        if (!$Statement.Contains("IS_SRVROLEMEMBER('sysadmin',N'NT AUTHORITY\SYSTEM')")) { throw 'Unexpected grant check.' }
        $state.role
    }
    function Get-ScheduledTask {
        param($TaskName,$TaskPath)
        if ($TaskPath -ne '\') { throw 'Expected root task folder.' }
        if ($state.task) { $state.task }
    }
    function Get-ScheduledTaskInfo {
        param($TaskName,$TaskPath)
        @{NextRunTime=(Get-Date).AddMinutes($state.minutes)}
    }
    function New-ScheduledTaskAction {
        param($Execute,$Argument)
        $fixed = '-NoLogo -NoProfile -NonInteractive -Command "'
        if (!$Argument.StartsWith($fixed) -or !$Argument.EndsWith('"')) { throw 'Unexpected command line.' }
        $code = $Argument.Substring($fixed.Length,$Argument.Length-$fixed.Length-1)
        $null = [scriptblock]::Create($code)
        if ($code -notlike '*lpc:SQL01*' -or !$code.Contains('DROP MEMBER [NT AUTHORITY\SYSTEM]') -or
            $code -match '(?i)password|Invoke-Expression|https?://|sqlcmd|ADD MEMBER' -or
            !$code.Contains('HPCLAB\SQL01$') -or !$code.Contains('Shared memory') -or
            !$code.Contains('SUSER_SNAME()') -or !$code.Contains('ORIGINAL_LOGIN()') -or
            $code -notlike '*Pooling=False*') { throw 'Unexpected SQL safety command.' }
        @{Execute=$Execute;Arguments=$Argument}
    }
    function New-ScheduledTaskTrigger {
        param([switch]$Once,$At)
        if (!$Once -or [math]::Round(($At - (Get-Date)).TotalMinutes) -ne 65) { throw 'Wrong task time.' }
        @{At=$At}
    }
    function New-ScheduledTaskSettingsSet {
        param([switch]$StartWhenAvailable,$ExecutionTimeLimit,$RestartCount,$RestartInterval)
        if (!$StartWhenAvailable -or $RestartCount -lt 1) { throw 'Task cannot recover after restart.' }
        @{StartWhenAvailable=$true}
    }
    function Register-ScheduledTask {
        param($TaskName,$TaskPath,$Action,$Trigger,$User,$RunLevel,$Settings)
        if ($User -ne 'SYSTEM' -or $RunLevel -ne 'Highest') { throw 'Wrong principal.' }
        $state.task = @{TaskName=$TaskName;Actions=@($Action);Triggers=@($Trigger);Settings=$Settings
            Principal=@{UserId=$User};State='Ready'}
        $state.calls.Add('arm')
    }
    function Unregister-ScheduledTask {
        param($TaskPath,$TaskName,[switch]$Confirm)
        $state.calls.Add('disarm')
        $state.task=$null
    }
    function Invoke-AgentSiteScript {
        param($Options)
        $state.calls.Add($Options.Phase)
        if ($state.fail) { throw 'Unconfirmed SQL change.' }
    }
    try {
        $env:COMPUTERNAME = 'CM01'
        Assert-Blocked { Set-AgentSqlFailsafe } 'SQL01'
        $env:COMPUTERNAME = 'SQL01'
        $grant = @{Phase='EnableSqlInit';ApproveTemporarySqlAdmin=$true}
        $revoke = @{Phase='RevokeSqlInit'}
        $state.role=1
        Assert-Blocked { Invoke-AgentSiteAction @{} $grant '' } 'Revoke the previous SQL authorization'
        $state.role=0
        $state.minutes=85
        Assert-Blocked { Invoke-AgentSiteAction @{} $grant '' } 'Unconfirmed SQL safety task'
        if (($state.calls -join ',') -ne 'arm') { throw 'SQL authorized without a confirmed timer.' }
        $state.task=$null
        $state.calls.Clear()
        $state.minutes=65
        $null = Invoke-AgentSiteAction @{} $grant ''
        Assert-Blocked { Invoke-AgentSiteAction @{} $grant '' } 'previous SQL authorization'
        $state.fail=$true
        Assert-Blocked { Invoke-AgentSiteAction @{} $revoke '' } 'Unconfirmed SQL change'
        if (!$state.task) { throw 'Premature timer removal.' }
        $state.fail=$false
        $null = Invoke-AgentSiteAction @{} $revoke ''
        if ($state.task -or ($state.calls -join ',') -ne 'arm,EnableSqlInit,RevokeSqlInit,RevokeSqlInit,disarm') {
            throw 'Unexpected order of SQL safety steps.'
        }
    } finally { $env:COMPUTERNAME=$oldComputer }
}
Write-Host 'PASS SQL guest safety task, deadline, default-instance constraints, duplicate grant and failed revoke'
