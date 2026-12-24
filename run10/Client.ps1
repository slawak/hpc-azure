#requires -Version 5.1
# Run Submit and Denied in separate standard-user sessions on CL01, then
# Verify independently on HN01. Keep the UserCheck kit on local, read-only media.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Submit','Denied','Verify','Authorize')][string]$Action,
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{32}\z')][string]$RunId,
    [Parameter(Mandatory)][ValidateSet('B','C','D','E')][string]$Generation,
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{40}\z')][string]$Thumbprint,
    [Parameter(Mandatory)][string]$Kit,
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{64}\z')][string]$KitSha256,
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{64}\z')][string]$ProfileSha256,
    [Parameter(Mandatory)][string]$Account,
    [Parameter(Mandatory)][string]$DeniedAccount,
    [pscredential]$Credential,$Positive,$Negative
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'

function Get-Run10ClientTests($RunId,$Generation,$Thumbprint) {
    # Stable names let us observe an interrupted submission without resubmitting.
    $cases = 'Pinned','Pinned','Automatic','Multi','Sweep','Denied'
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        for ($i=0; $i -lt $cases.Count; $i++) {
            $material = "$RunId-$Generation-$Thumbprint-$i".ToLowerInvariant()
            $hash = $sha.ComputeHash([Text.Encoding]::ASCII.GetBytes($material))
            [pscustomobject]@{
                Token=[BitConverter]::ToString($hash,0,16).Replace('-','').ToLowerInvariant()
                Scenario=$cases[$i]; Target=if ($i -lt 2) { 'CN0'+($i+1) } else { '' }
            }
        }
    } finally { $sha.Dispose() }
}

function Assert-Run10HeadCertificate($Profile,$Thumbprint) {
    $bindings = @(Get-HpcClusterRegistry -Scheduler $Profile.Head)
    $active = @($bindings | Where-Object Name -eq SSLThumbprint)
    $local = (Get-Item -LiteralPath 'HKLM:\SOFTWARE\Microsoft\HPC').GetValue('SSLThumbprint')
    if ($active.Count -ne 1 -or $active[0].Value -ine $Thumbprint -or $local -ine $Thumbprint -or
        @($bindings | Where-Object { $_.Name -eq 'TrustedClusterCertThumbprints' -and $_.Value }).Count) {
        throw 'Unexpected active certificate.'
    }
    $leaf = Get-Item -LiteralPath "Cert:\LocalMachine\My\$Thumbprint"
    $chain = [Security.Cryptography.X509Certificates.X509Chain]::new()
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $chain.ChainPolicy.RevocationMode='Online'
        $chain.ChainPolicy.RevocationFlag='ExcludeRoot'
        $chain.ChainPolicy.UrlRetrievalTimeout=[timespan]::FromSeconds(15)
        if (!$leaf.HasPrivateKey -or !$chain.Build($leaf) -or $chain.ChainElements.Count -lt 2) {
            throw 'Invalid head certificate or revocation status.'
        }
        $root = $chain.ChainElements[$chain.ChainElements.Count-1].Certificate
        if ([BitConverter]::ToString($sha.ComputeHash($root.RawData)).Replace('-','') -notin $Profile.RootSha256) {
            throw 'Unapproved chain root.'
        }
        [BitConverter]::ToString($sha.ComputeHash($leaf.RawData)).Replace('-','').ToLowerInvariant()
    } finally { $sha.Dispose(); $chain.Dispose(); $leaf.Dispose() }
}

function Initialize-Run10ClientAccount {
    $members = @(Get-HpcMember -Scheduler HN01)
    $denied = 'HPCLAB\hpcdenied','hpcdenied@hpc.test'
    $allowed = 'HPCLAB\hpcsubmit','hpcsubmit@hpc.test'
    if (!$members.Count -or @($members | Where-Object { $_.Name -in $denied }).Count) {
        throw 'Missing baseline or negative account already authorized.'
    }
    if (!@($members | Where-Object { $_.Name -in $allowed }).Count) {
        $null = Add-HpcMember -Scheduler HN01 -Name $allowed[0] -Role User
    }
    $members = @(Get-HpcMember -Scheduler HN01)
    $found = @($members | Where-Object { $_.Name -in $allowed })
    if ($found.Count -ne 1 -or $found[0].Role -cne 'User' -or
        @($members | Where-Object { $_.Name -in $denied }).Count) { throw 'Incorrect acceptance membership.' }
}

function Confirm-Run10ClientJobs($Profile,$Cases,$Account,$DeniedAccount,$Positive,$Negative) {
    if ($Positive.SqlProbe -cne 'Timeout' -or $Positive.Reports -isnot [array] -or $Positive.Reports.Count -ne 5 -or $Positive.Account -ine $Account -or
        $Negative.Account -ine $DeniedAccount -or $Negative.Name -cne "HpcClient-$($Cases[5].Token)" -or
        $Negative.Head -ine $Profile.Head -or $Negative.Outcome -cne 'DeniedPendingHeadReview' -or
        $Negative.Stage -cnotin 'Create','Task','Submit' -or
        ($Negative.SchedulerCode -isnot [int] -and $Negative.SchedulerCode -isnot [long]) -or
        $Negative.SchedulerCode -notin -2147220981,-2147220967) { throw 'Unconfirmed client results or denial.' }
    $members = @(Get-HpcMember -Scheduler $Profile.Head)
    $upn = $Account.Split('\')[1]+'@'+$Profile.Domain
    $deniedUpn = $DeniedAccount.Split('\')[1]+'@'+$Profile.Domain
    $allowed = @($members | Where-Object { $_.Name -in $Account,$upn })
    if ($allowed.Count -ne 1 -or $allowed[0].Role -ne 'User' -or
        @($members | Where-Object { $_.Name -in $DeniedAccount,$deniedUpn }).Count) { throw 'Wrong HPC membership.' }
    $all = @(Get-HpcJob -Scheduler $Profile.Head -State All)
    if (!$all.Count -or @($all | Where-Object Name -eq $Negative.Name).Count) { throw 'Cannot confirm denied account isolation.' }
    $seen = @{}
    for ($i=0; $i -lt 5; $i++) {
        $case = $Cases[$i]
        $client = $Positive.Reports[$i]
        $id = [int]$client.JobId
        if ($id -lt 1 -or $seen[$id] -or @($all | Where-Object Id -eq $id).Count -ne 1) { throw 'Missing or duplicate reference job.' }
        $seen[$id]=$true
        $server = Get-HpcClientJobReport -Profile $Profile -Account $Account -Token $case.Token -Scenario $case.Scenario `
            -Computes @('CN01','CN02') -Target $case.Target -ExpectedId $id
        foreach ($field in 'Name','Head','Owner','RunAsUser','Scenario','State') {
            if ($client.$field -isnot [string] -or $client.$field -cne $server.$field) { throw 'Client and scheduler disagree.' }
        }
        if ([datetimeoffset]$client.SubmittedUtc -ne [datetimeoffset]$server.SubmittedUtc -or
            $client.Tasks -isnot [array] -or $client.Tasks.Count -ne $server.Tasks.Count) { throw 'Unexpected submission or task count.' }
        for ($j=0; $j -lt $server.Tasks.Count; $j++) {
            foreach ($field in 'Input','Node','Result','ExitCode') {
                if ($server.Tasks[$j].$field -cne $client.Tasks[$j].$field) { throw 'Client and scheduler task results differ.' }
            }
        }
        $server
    }
}

if (![Environment]::Is64BitProcess -or $PSVersionTable.PSEdition -ne 'Desktop' -or $Kit -notmatch '^[A-Za-z]:\\' -or
    $Account -ieq $DeniedAccount -or $Account -notmatch '^HPCLAB\\[a-z0-9_.-]{1,20}\z' -or
    $DeniedAccount -notmatch '^HPCLAB\\[a-z0-9_.-]{1,20}\z') { throw 'Invalid client test environment or principals.' }
$KitSha256 = $KitSha256.ToLowerInvariant()
$ProfileSha256 = $ProfileSha256.ToLowerInvariant()
$manifestPath = Join-Path $Kit 'Manifest.json'
if ((Get-FileHash -LiteralPath $manifestPath).Hash -ine $KitSha256) { throw 'Unexpected UserCheck manifest.' }
$manifest = [IO.File]::ReadAllText($manifestPath) | ConvertFrom-Json
if ($manifest.Kind -cne 'UserCheck') { throw 'Wrong kit.' }
foreach ($name in 'Common.ps1','Client/Test-ClientAccess.ps1','Client/Profile.ps1','Client/Access.ps1','Client.json') {
    $entry = @($manifest.Files | Where-Object Path -ceq $name)
    $file = Get-Item -LiteralPath (Join-Path $Kit $name) -Force
    if ($entry.Count -ne 1 -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        (Get-FileHash -LiteralPath $file.FullName).Hash -ine $entry[0].Hash -or
        ($name -eq 'Client.json' -and $entry[0].Hash -ine $ProfileSha256)) { throw 'Unapproved kit file.' }
}
. "$Kit\Common.ps1"
$null = Confirm-HpcContent $Kit $KitSha256
. "$Kit\Client\Profile.ps1"
. "$Kit\Client\Access.ps1"
$profileData = Read-HpcJson "$Kit\Client.json"
Assert-HpcClientProfile $profileData
if ($profileData.Client -ine 'CL01' -or $profileData.Head -ine 'HN01' -or
    $profileData.NetBios -ine 'HPCLAB' -or $profileData.Domain -ine 'hpc.test') { throw 'Unexpected lab topology.' }
$cases = @(Get-Run10ClientTests $RunId $Generation $Thumbprint)
if ($Action -in 'Verify','Authorize') {
    if ($Credential -or ($Action -eq 'Verify' -and (!$Positive -or !$Negative)) -or $env:COMPUTERNAME -ine 'HN01') { throw 'Expected independent head review.' }
    $homeHpc = [Environment]::GetEnvironmentVariable('CCP_HOME','Machine')
    if ($homeHpc -notmatch '^[A-Za-z]:\\') { throw 'Missing local HPC installation.' }
    Import-Module (Join-Path $homeHpc 'Bin\ccppsh.dll') -Global
    $leafSha256 = Assert-Run10HeadCertificate $profileData $Thumbprint
    if ($Action -eq 'Authorize') {
        if ($Generation -cne 'B' -or $Account -ine 'HPCLAB\hpcsubmit' -or $DeniedAccount -ine 'HPCLAB\hpcdenied' -or
            [Security.Principal.WindowsIdentity]::GetCurrent().Name -ine 'HPCLAB\hpcsetup') { throw 'Wrong account provisioning phase.' }
        Initialize-Run10ClientAccount
        return [pscustomobject]@{ready=$true; Generation='B'; Thumbprint=$Thumbprint; Account=$Account}
    }
    # Distinguish an isolated CL01 from a down SQL listener.
    Assert-HpcClientDns $profileData.SqlServer $profileData.SqlAddress
    $tcp = [Net.Sockets.TcpClient]::new()
    try {
        $op = $tcp.BeginConnect([ipaddress]::Parse($profileData.SqlAddress),$profileData.SqlPort,$null,$null)
        if (!$op.AsyncWaitHandle.WaitOne(5000)) { throw 'SQL unavailable from HN01.' }
        $tcp.EndConnect($op)
    } finally { $tcp.Dispose() }
    $reports = @(Confirm-Run10ClientJobs $profileData $cases $Account $DeniedAccount $Positive $Negative)
    $tasks = @($reports | ForEach-Object { $_.Tasks }).Count
    if ($reports.Count -ne 5 -or $tasks -ne 43) { throw 'Incomplete client round.' }
    return [pscustomobject]@{
        ready=$true; SqlProbe='Timeout'; Chain='Online'; LeafSha256=$leafSha256
        RunId=$RunId; Generation=$Generation; Thumbprint=$Thumbprint; Client='CL01'; Head='HN01'
        Account=$Account; DeniedAccount=$DeniedAccount; Denied=$true; SchedulerCode=$Negative.SchedulerCode
        Jobs=$reports.Count; Tasks=$tasks; JobIds=@($reports.JobId); Reports=$reports
    }
}
$user = if ($Action -eq 'Submit') { $Account } else { $DeniedAccount }
if ($env:COMPUTERNAME -ine 'CL01' -or !$Credential -or $Credential.UserName -ine $user -or
    !$Credential.Password.Length -or $Positive -or $Negative) { throw 'Use an isolated CL01 user session with matching credentials.' }
$probe = Join-Path $Kit 'Client\Test-ClientAccess.ps1'
$argsProbe = @{KitSha256=$KitSha256;ProfileSha256=$ProfileSha256;Account=$user}
if ($Action -eq 'Denied') {
    return & $probe @argsProbe -Mode ExpectDenied -Credential $Credential -Token $cases[5].Token
}
$null = & $probe @argsProbe -Mode Connect
Assert-HpcClientDns $profileData.SqlServer $profileData.SqlAddress
Assert-HpcClientSqlTimeout $profileData.SqlAddress $profileData.SqlPort
$reports = @(foreach ($case in $cases[0..4]) {
    $intent = Join-Path (Get-HpcClientProbeDirectory) "HPC-ClientProbes\$($case.Token).json"
    $inputMode = if ([IO.File]::Exists($intent)) { @{Mode='ReadJob'} } else { @{Mode='Submit';Credential=$Credential} }
    & $probe @argsProbe @inputMode -Token $case.Token -Scenario $case.Scenario -Target $case.Target -Computes @('CN01','CN02')
})
[pscustomobject]@{Account=$Account; SqlProbe='Timeout'; Reports=$reports}
