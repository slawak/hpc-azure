# Pure plan functions also run on the offline test runner.
function Assert-SiteTarget {
    param([string]$Phase,[string]$Computer,[string]$Identity)
    $allowed = switch ($Phase) {
        'Prerequisites' { 'CM01' }
        'Sql'           { 'CM01','SQL01' }
        'SqlTls'        { 'SQL01' }
        'PinSqlTls'     { 'HN01' }
        'Site'          { 'CM01' }
        'Boundary'      { 'CM01' }
        'Client'        { 'SQL01','HN01','CN01','CN02' }
        'Validate'      { 'CM01' }
        'EnableSqlInit' { 'SQL01' }
        'RevokeSqlInit' { 'SQL01' }
        default         { throw 'Unknown bootstrap phase.' }
    }
    if ($Computer -notin $allowed) { throw "Invalid target for phase $Phase." }
    if ($Computer -eq 'CM01' -and $Identity -ne 'HPCLAB\McmAdmin') { throw 'Use the dedicated site administrator.' }
    if ($Computer -eq 'SQL01' -and $Phase -ne 'Client' -and $Identity -ne 'SQL01\hpclabadmin') {
        throw 'Use the local SQL01 recovery administrator.'
    }
}

# Canonical SHA-256 over all file names and bytes. Include cabinets, nested MSIs
# and the site public root. Do not build a new baseline on the destination.
function Get-SiteMediaHash {
    param([Parameter(Mandatory)][string]$Directory)
    $root = Get-Item -LiteralPath $Directory -Force -ErrorAction Stop
    if (!$root.PSIsContainer -or ($root.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Expected a plain media directory.'
    }
    $entries = [Collections.Generic.List[string]]::new()
    foreach ($item in Get-ChildItem -LiteralPath $root.FullName -Recurse -Force -ErrorAction Stop) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Reparse points in media.' }
        if ($item.PSIsContainer) { continue }
        $relative = $item.FullName.Substring($root.FullName.TrimEnd('/','\').Length + 1).Replace('\','/')
        if ($relative -match '[\r\n]') { throw 'Invalid media name.' }
        $sha = (Get-FileHash -LiteralPath $item.FullName -Algorithm SHA256 -ErrorAction Stop).Hash
        $entries.Add("$sha $relative")
    }
    if (!$entries.Count) { throw 'Empty media tree.' }
    $entries.Sort([StringComparer]::Ordinal)
    $hasher = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes(($entries -join "`n"))
        return [BitConverter]::ToString($hasher.ComputeHash($bytes)).Replace('-','')
    } finally { $hasher.Dispose() }
}

function Assert-SiteMedia {
    param([string]$Directory,[string]$Hash)
    if ($Hash -notmatch '^[0-9A-Fa-f]{64}$' -or (Get-SiteMediaHash $Directory) -ne $Hash) {
        throw 'Missing or incorrect operator-pinned media SHA-256.'
    }
}

function Invoke-SiteInstaller {
    param([string]$Path,[string[]]$Arguments)
    $sig = Get-AuthenticodeSignature -LiteralPath $Path
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch '(^|, )CN=Microsoft Corporation(,|$)') {
        throw "Untrusted installer $Path."
    }
    $exe = $Path
    if ([IO.Path]::GetExtension($Path) -eq '.msi') {
        $exe = "$env:SystemRoot\System32\msiexec.exe"
        $Arguments = @('/i', $Path) + $Arguments
    }
    $p = Start-Process -FilePath $exe -ArgumentList $Arguments -WorkingDirectory (Split-Path $Path) -PassThru -Wait
    if ($p.ExitCode -in 3010,1641) { throw 'Installer requires a restart. Reboot, verify and resume the phase.' }
    if ($p.ExitCode -ne 0) { throw "$Path failed with exit code $($p.ExitCode). Check local setup log." }
}

# https://learn.microsoft.com/en-us/intune/configmgr/core/servers/deploy/install/command-line-script-file
function Get-SiteAnswerFile {
    return @'
[Identification]
Action=InstallPrimarySite
[Options]
ProductID=Eval
SiteCode=H08
SiteName=HPC Run 08
SMSInstallDir=C:\Program Files\Microsoft Configuration Manager
SDKServer=CM01.hpc.test
PrerequisiteComp=1
PrerequisitePath=C:\Hpc08Media\Site\Prereqs
AdminConsole=1
JoinCEIP=0
MobileDeviceLanguage=0
ManagementPoint=CM01.hpc.test
ManagementPointProtocol=HTTP
DistributionPoint=CM01.hpc.test
DistributionPointProtocol=HTTP
DistributionPointInstallIIS=0
RoleCommunicationProtocol=HTTPorHTTPS
ClientsUsePKICertificate=0
[SQLConfigOptions]
SQLServerName=CM01.hpc.test
DatabaseName=CM_H08
SQLServerPort=1433
SQLSSBPort=4022
[CloudConnectorOptions]
CloudConnector=0
[SABranchOptions]
SAActive=0
CurrentBranch=1
'@
}

function Get-SiteSqlArguments {
    param([string]$Computer,[string]$Identity)
    Assert-SiteTarget Sql $Computer $Identity
    # https://learn.microsoft.com/en-us/sql/database-engine/install-windows/install-sql-server-from-the-command-prompt
    $argsSql = @('/Q','/ACTION=Install','/FEATURES=SQLENGINE','/INSTANCENAME=MSSQLSERVER',
        '/IACCEPTSQLSERVERLICENSETERMS','/SQLCOLLATION=SQL_Latin1_General_CP1_CI_AS',
        '/SQLSVCACCOUNT="NT Service\MSSQLSERVER"','/SQLSVCSTARTUPTYPE=Automatic',
        '/AGTSVCACCOUNT="NT Service\SQLSERVERAGENT"','/AGTSVCSTARTUPTYPE=Automatic',
        '/TCPENABLED=1','/NPENABLED=0','/UpdateEnabled=False',('/SQLSYSADMINACCOUNTS="{0}"' -f $Identity))
    if ($Computer -eq 'CM01') {
        $argsSql += @('"HPCLAB\CM01$"','/SQLMINMEMORY=8192','/SQLMAXMEMORY=9216')
    } else {
        $argsSql += '/SQLMAXMEMORY=11264'
    }
    return $argsSql
}

# https://learn.microsoft.com/en-us/intune/configmgr/core/clients/deploy/about-client-installation-properties
function Get-SiteClientArguments {
    return @('/noservice','/source:C:\Hpc08Media\Client',
        'SMSSITECODE=H08','SMSMP=CM01.hpc.test','SMSROOTKEYPATH=C:\Hpc08Media\Client\client-root.txt',
        'SMSCACHESIZE=10240')
}
