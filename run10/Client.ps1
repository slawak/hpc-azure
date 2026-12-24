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

function Get-Run10JobMode($Case,$Profile,$Credential) {
    $local=Get-HpcClientProbeDirectory
    if (!$local -or $Case.Token -cnotmatch '^[a-f0-9]{32}\z') { throw 'Invalid client job intent.' }
    $folder=Join-Path $local 'HPC-ClientProbes'
    $intent=Join-Path $folder "$($Case.Token).json"
    if (![IO.File]::Exists($intent)) {
        # Start-HpcClientProbe also rejects an existing scheduler job by name
        # and durably reserves the intent before submitting a fresh scenario.
        return @{Mode='Submit';Credential=$Credential}
    }
    if ([IO.File]::GetAttributes($folder) -band [IO.FileAttributes]::ReparsePoint) { throw 'Indirect client intent.' }
    $saved=Read-HpcJson $intent
    if ($saved.Name -cne "HpcClient-$($Case.Token)" -or $saved.Head -ine $Profile.Head -or
        $saved.Scenario -cne $Case.Scenario -or $saved.Target -ine $Case.Target -or
        $saved.Negative -isnot [bool] -or $saved.Negative) { throw 'Changed client job intent.' }
    return @{Mode='ReadJob'}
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

# Observe the scheduler's own TLS peer in this fresh CL01 process. Never
# establish a different connection or replace the platform validation callback.
function Assert-Run10PeerNames([byte[]]$San) {
    # Six short DNS entries, no additional SAN types or long-form DER lengths.
    $expected=@('HN01','CN01','CN02','hn01.hpc.test','cn01.hpc.test','cn02.hpc.test')
    if ($San.Length -lt 2 -or $San.Length -gt 129 -or $San[0] -ne 48 -or $San[1] -ne $San.Length-2) {
        throw 'Invalid scheduler SAN.'
    }
    for ($i=2; $i -lt $San.Length;) {
        if ($i+2 -gt $San.Length -or $San[$i] -ne 130 -or !$San[$i+1] -or $i+2+$San[$i+1] -gt $San.Length) {
            throw 'Invalid scheduler SAN entry.'
        }
        $name=[Text.Encoding]::ASCII.GetString($San,$i+2,$San[$i+1])
        if ($name -notin $expected) { throw 'Unexpected scheduler name.' }
        $expected=@($expected | Where-Object { $_ -ine $name })
        $i+=2+$San[$i+1]
    }
    if ($expected.Count) { throw 'Missing scheduler DNS names.' }
}

function Get-Run10ClientPeer($Profile,$Thumbprint) {
    if ($Profile.RootSha256.Count -ne 1) { throw 'Require one pinned lab root.' }
    $proof=$null
    $sha=[Security.Cryptography.SHA256]::Create()
    try {
        foreach ($hostName in $Profile.Head,"$($Profile.Head).$($Profile.Domain)") {
            foreach ($port in 443,5800,5801,5802,5969,5999) {
                $point=[Net.ServicePointManager]::FindServicePoint([uri]"https://${hostName}:$port/")
                if (!$point.Certificate) { continue }
                if ($point.Address.DnsSafeHost -ine $hostName -or $point.Address.Port -ne $port) {
                    throw 'Indirect scheduler endpoint.'
                }
                $leaf=[Security.Cryptography.X509Certificates.X509Certificate2]::new($point.Certificate)
                $chain=[Security.Cryptography.X509Certificates.X509Chain]::new($true)
                try {
                    if ($leaf.Thumbprint -ine $Thumbprint -or !$leaf.Extensions['2.5.29.31'] -or !$leaf.Extensions['2.5.29.17']) {
                        throw 'Unexpected scheduler peer or missing CDP.'
                    }
                    Assert-Run10PeerNames $leaf.Extensions['2.5.29.17'].RawData
                    $chain.ChainPolicy.RevocationMode='Online'
                    $chain.ChainPolicy.RevocationFlag='ExcludeRoot'
                    $chain.ChainPolicy.VerificationFlags='NoFlag'
                    $chain.ChainPolicy.UrlRetrievalTimeout=[timespan]::FromSeconds(15)
                    $null=$chain.ChainPolicy.ApplicationPolicy.Add([Security.Cryptography.Oid]::new('1.3.6.1.5.5.7.3.1'))
                    if (!$chain.Build($leaf)) {
                        $statuses=@($chain.ChainStatus | ForEach-Object { [string]$_.Status })
                        if ($statuses -contains 'Revoked') { throw 'Scheduler peer revoked.' }
                        if ($statuses -contains 'UntrustedRoot') { throw 'Scheduler root untrusted.' }
                        throw 'Scheduler chain or revocation status unavailable.'
                    }
                    if ($chain.ChainElements.Count -ne 2) { throw 'Expected direct lab issuance.' }
                    $issuer=$chain.ChainElements[1].Certificate
                    $pin=[BitConverter]::ToString($sha.ComputeHash($issuer.RawData)).Replace('-','').ToLowerInvariant()
                    if ($pin -ine $Profile.RootSha256[0]) { throw 'Unexpected client issuer.' }
                    $digest=[BitConverter]::ToString($sha.ComputeHash($leaf.RawData)).Replace('-','').ToLowerInvariant()
                    if ($proof -and $proof.LeafSha256 -cne $digest) { throw 'Inconsistent scheduler endpoints.' }
                    $proof=[pscustomobject]@{Host=$hostName;Port=$port;LeafSha256=$digest;RootSha256=$pin;Chain='Online'}
                } finally { $leaf.Dispose(); $chain.Dispose() }
            }
        }
        if (!$proof) { throw 'No scheduler TLS peer observed on CL01.' }
        return $proof
    } finally { $sha.Dispose() }
}

# The dedicated verifier runs as hpcsetup in a password-backed scheduled
# task. Read tokenGroups from DC01 with a base read, including nested groups.
function Get-Run10Sid([string]$Name) {
    if ($Name -match '^S-1-[0-9-]+\z') { return [Security.Principal.SecurityIdentifier]::new($Name).Value }
    if ($Name -match '^([a-z0-9_.-]+)@hpc\.test\z') { $Name="HPCLAB\$($Matches[1])" }
    [Security.Principal.NTAccount]::new($Name).Translate([Security.Principal.SecurityIdentifier]).Value
}

function Get-Run10Groups([ValidateSet('hpcsubmit','hpcdenied')]$Sam,[string]$Sid) {
    Add-Type -AssemblyName System.DirectoryServices
    $directory=[DirectoryServices.DirectoryEntry]::new('LDAP://DC01.hpc.test/DC=hpc,DC=test')
    $search=[DirectoryServices.DirectorySearcher]::new($directory)
    try {
        $search.Filter="(&(objectCategory=person)(objectClass=user)(sAMAccountName=$Sam))"
        $search.ReferralChasing='None'
        $search.ClientTimeout=[timespan]::FromSeconds(15)
        $found=$search.FindOne()
        if (!$found) { throw 'Missing client account.' }
        $entry=$found.GetDirectoryEntry()
        try {
            $entry.PSBase.RefreshCache([string[]]@('objectSid','tokenGroups'))
            $attrs=$entry.PSBase.Properties
            if ([Security.Principal.SecurityIdentifier]::new([byte[]]$attrs['objectSid'][0],0).Value -cne $Sid) {
                throw 'Client identity changed.'
            }
            $groups=@(foreach ($raw in $attrs['tokenGroups']) {
                [Security.Principal.SecurityIdentifier]::new([byte[]]$raw,0).Value
            })
            if (($Sid -replace '-\d+$','-513') -notin $groups) { throw 'Incomplete effective membership.' }
            $groups
        } finally { $entry.PSBase.Dispose() }
    } finally { $search.Dispose(); $directory.PSBase.Dispose() }
}

function Get-Run10TemplateAcl {
    $templates=@(Get-HpcJobTemplate -Name Default -Scheduler HN01)
    $acl=@(Get-HpcJobTemplateAcl -Name Default -Scheduler HN01)
    if ($templates.Count -ne 1 -or $templates[0].Name -cne 'Default' -or $acl.Count -ne 1 -or !$acl[0].Sddl) {
        throw 'Missing Default template ACL.'
    }
    [Security.AccessControl.RawSecurityDescriptor]::new([string]$acl[0].Sddl)
}

function Assert-Run10EffectiveAccess($Members) {
    $submit=Get-Run10Sid 'HPCLAB\hpcsubmit'
    $deny=Get-Run10Sid 'HPCLAB\hpcdenied'
    if ($submit -eq $deny) { throw 'Client identities must differ.' }
    $ordinary=@('S-1-1-0','S-1-5-11','S-1-5-2')
    $submitGroups=@(Get-Run10Groups hpcsubmit $submit)+$ordinary
    $denyGroups=@(Get-Run10Groups hpcdenied $deny)+$ordinary
    $direct=0
    foreach ($member in $Members) {
        $sid=Get-Run10Sid $member.Name
        if ($sid -eq $deny -or $sid -in $submitGroups -or $sid -in $denyGroups) {
            throw 'Unexpected direct or inherited HPC role.'
        }
        if ($sid -eq $submit) {
            if ($member.Role -ine 'User' -or ++$direct -gt 1) { throw 'Unexpected effective client role.' }
        }
    }
    $acl=Get-Run10TemplateAcl
    if (!$acl.Owner -or !$acl.DiscretionaryAcl -or !$acl.DiscretionaryAcl.Count -or
        $acl.Owner.Value -in (@($submit,$deny)+$submitGroups+$denyGroups)) { throw 'Unsafe Default template owner or ACL.' }
    # Shared rights such as Authenticated Users alone do not grant an HPC role.
    # Reject grants specific to the denied account or its exclusive groups.
    foreach ($ace in $acl.DiscretionaryAcl) {
        $sid=$ace.SecurityIdentifier.Value
        if ($ace.AceQualifier -eq 'AccessAllowed' -and
            ($sid -eq $deny -or ($sid -in $denyGroups -and $sid -notin $submitGroups))) {
            throw 'Explicit template grant to denied user or group.'
        }
    }
}

function Initialize-Run10ClientAccount {
    $members = @(Get-HpcMember -Scheduler HN01)
    $denied = 'HPCLAB\hpcdenied','hpcdenied@hpc.test'
    $allowed = 'HPCLAB\hpcsubmit','hpcsubmit@hpc.test'
    if (!$members.Count -or @($members | Where-Object { $_.Name -in $denied }).Count) {
        throw 'Missing baseline or negative account already authorized.'
    }
    Assert-Run10EffectiveAccess $members
    if (!@($members | Where-Object { $_.Name -in $allowed }).Count) {
        $null = Add-HpcMember -Scheduler HN01 -Name $allowed[0] -Role User
    }
    $members = @(Get-HpcMember -Scheduler HN01)
    Assert-Run10EffectiveAccess $members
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
    Assert-Run10EffectiveAccess $members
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
    if ($Positive.Peer.Chain -cne 'Online' -or $Positive.Peer.LeafSha256 -ine $leafSha256 -or
        $profileData.RootSha256.Count -ne 1 -or $Positive.Peer.RootSha256 -ine $profileData.RootSha256[0]) {
        throw 'CL01 and HN01 disagree about scheduler certificate.'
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
        ready=$true; SqlProbe='Timeout'; Chain='Online'; LeafSha256=$leafSha256; Peer=$Positive.Peer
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
$peer=Get-Run10ClientPeer $profileData $Thumbprint
Assert-HpcClientDns $profileData.SqlServer $profileData.SqlAddress
Assert-HpcClientSqlTimeout $profileData.SqlAddress $profileData.SqlPort
$reports = @(foreach ($case in $cases[0..4]) {
    $inputMode = Get-Run10JobMode $case $profileData $Credential
    & $probe @argsProbe @inputMode -Token $case.Token -Scenario $case.Scenario -Target $case.Target -Computes @('CN01','CN02')
})
[pscustomobject]@{Account=$Account; SqlProbe='Timeout'; Reports=$reports; Peer=$peer}
