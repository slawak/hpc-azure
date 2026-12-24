# Pure plan functions also run on the offline test runner.
function Assert-SiteTarget {
    param([string]$Phase,[string]$Computer,[string]$Identity,[switch]$Run10)
    $allowed = switch ($Phase) {
        'Prerequisites' { 'CM01' }
        'Sql'           { 'CM01','SQL01' }
        'SqlTls'        { 'SQL01' }
        'PinSqlTls'     { 'HN01' }
        'Site'          { 'CM01' }
        'Boundary'      { 'CM01' }
        'Client'        { 'SQL01','HN01','CN01','CN02'; if ($Run10) { 'CL01','OPS01' } }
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

# Read the effective rule and filters, including GPO overrides. A matching name
# in the persistent policy alone is insufficient. Do not repair drift silently.
function Assert-SiteFirewall {
    param([ValidateSet('H08-MCM','H08-SQL','H10-RPCSS','H10-WMI')][string]$Name,[switch]$Run10)
    $service=$null
    if ($Name -in 'H10-RPCSS','H10-WMI') {
        if (!$Run10) { throw 'The SMS Provider firewall exceptions require Run 10.' }
        $clients=@('10.77.0.9')
        $service=if ($Name -eq 'H10-RPCSS') { 'RpcSs' } else { 'Winmgmt' }
        $ports=if ($Name -eq 'H10-RPCSS') { '135' } else { '49152-65535' }
    } elseif ($Name -eq 'H08-SQL') {
        $ports = @('1433')
        $clients = @('10.77.0.10')
    } else {
        $ports = @('80','443','445','10123')
        $clients = @('10.77.0.7','10.77.0.10','10.77.0.11','10.77.0.12')
        if ($Run10) { $clients+=@('10.77.0.8','10.77.0.9') }
    }
    $rules = @(Get-NetFirewallRule -PolicyStore ActiveStore -Name $Name -ErrorAction Stop)
    if ($rules.Count -ne 1 -or [string]$rules[0].Enabled -ne 'True' -or
        $rules[0].Direction -ne 'Inbound' -or $rules[0].Profile -ne 'Domain' -or
        $rules[0].Action -ne 'Allow') { throw "Invalid active firewall rule $Name." }
    if ($service) {
        $filter=@(Get-NetFirewallServiceFilter -AssociatedNetFirewallRule $rules[0] -ErrorAction Stop)
        if ($filter.Count -ne 1 -or $filter[0].Service -ine $service) { throw "Unexpected service on firewall rule $Name." }
    }
    $port = @(Get-NetFirewallPortFilter -AssociatedNetFirewallRule $rules[0] -ErrorAction Stop)
    $address = @(Get-NetFirewallAddressFilter -AssociatedNetFirewallRule $rules[0] -ErrorAction Stop)
    if ($port.Count -ne 1 -or $address.Count -ne 1 -or $port[0].Protocol -notin 'TCP','6' -or
        (($port[0].LocalPort | Sort-Object) -join ',') -ne (($ports | Sort-Object) -join ',') -or
        (($address[0].RemoteAddress | Sort-Object) -join ',') -ne (($clients | Sort-Object) -join ',')) {
        throw "Unexpected port or address on firewall rule $Name."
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
        '/SQLSVCSTARTUPTYPE=Automatic',
        '/AGTSVCACCOUNT="NT Service\SQLSERVERAGENT"','/AGTSVCSTARTUPTYPE=Automatic',
        '/TCPENABLED=1','/NPENABLED=0','/UpdateEnabled=False',('/SQLSYSADMINACCOUNTS="{0}"' -f $Identity))
    if ($Computer -eq 'CM01') {
        # ConfigMgr rejects a virtual account for the site database engine.
        $argsSql += @('"HPCLAB\CM01$"','/SQLSVCACCOUNT="NT AUTHORITY\NETWORK SERVICE"',
            '/SQLMINMEMORY=8192','/SQLMAXMEMORY=9216')
    } else {
        $argsSql += @('/SQLSVCACCOUNT="NT Service\MSSQLSERVER"','/SQLMAXMEMORY=11264')
    }
    return $argsSql
}

# https://learn.microsoft.com/en-us/intune/configmgr/core/clients/deploy/about-client-installation-properties
function Get-SiteClientArguments {
    return @('/noservice','/source:C:\Hpc08Media\Client',
        'SMSSITECODE=H08','SMSMP=CM01.hpc.test','SMSROOTKEYPATH=C:\Hpc08Media\Client\client-root.txt',
        'SMSCACHESIZE=10240')
}
