# Windows services, registry, cert providers, installer and binary metadata are
# simulated. All claims, updates, JSON reads and on-disk failures are real.
[CmdletBinding()]
param([string]$ClientBin)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../Common.ps1"
. "$PSScriptRoot/../Client/Profile.ps1"
. "$PSScriptRoot/../Client/Install.ps1"

function Check([bool]$Value,[string]$Message) { if (!$Value) { throw $Message } }
function Reject([scriptblock]$Block,[string]$Pattern) {
    try { $null = & $Block }
    catch {
        if ($_.Exception.Message -like $Pattern) { return }
        throw
    }
    throw "Expected rejection: $Pattern"
}

$pins = Get-HpcClientFileHashes
Check ($pins.Count -eq 7) 'Seven files required.'
foreach ($hash in $pins.Values) { Check ($hash -cmatch '\A[0-9a-f]{64}\z') 'Invalid SHA-256.' }
# Optional byte-only comparison of files extracted from the verified full MSI.
if ($ClientBin) {
    foreach ($name in $pins.Keys) {
        Check ((Get-HpcDigest (Join-Path $ClientBin $name)) -eq $pins[$name]) "Unexpected payload $name."
    }
    'PASS seven extracted client file hashes. No code loaded.'
}

$root = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
$profile = Read-HpcJson "$PSScriptRoot/../examples/Client.json"
$profile.Head='Master'
$profile.Client='W23'
$profile.Domain='cluster.example.org'
$parameters = @{
    Profile=$profile; MediaPath='v8364.zip'; StateRoot=$root; Revision='a'*64
}
$receipt = Join-Path $root 'client-install.json'
$mock = @{
    boot=[datetime]::UtcNow.AddHours(-2); starts=0; code=0; installed=$false
    build=8364; signer='CN=Microsoft Corporation'; badFile=''; imports=0; command='Cmdlet'
    service='EventLog'; domain=$profile.Domain; cert=$null; store='CurrentUser\My'
    media=$true; system=$true
}
$views = @{}
foreach ($view in 'Registry32','Registry64') {
    $data = [pscustomobject]@{Settings=@{CertificateValidationType=2};Kind='DWord'}
    $data | Add-Member ScriptMethod GetValue { param($Name) $this.Settings[$Name] }
    $data | Add-Member ScriptMethod GetValueKind { $this.Kind }
    $data | Add-Member ScriptMethod Dispose {}
    $views[$view] = $data
}

function Assert-HpcClientInstallerContext { if (!$mock.system) { throw 'Expected SYSTEM.' } }
function Initialize-HpcPrivateDirectory($Path) { Check ($Path -ceq $root) 'Wrong private state.' }
function Get-CimInstance($ClassName) {
    switch ($ClassName) {
        Win32_OperatingSystem { @{ LastBootUpTime=$mock.boot } }
        Win32_ComputerSystem { @{ Name=$profile.Client; PartOfDomain=$true; Domain=$mock.domain; DomainRole=3 } }
        Win32_Service { @{ Name=$mock.service } }
        default { throw 'Unexpected CIM query.' }
    }
}
function Get-ChildItem($LiteralPath) {
    if ($mock.cert -and $LiteralPath -eq "Cert:\$($mock.store)") { $mock.cert }
}
function Test-Path($LiteralPath) {
    if ($LiteralPath -like 'Cert:*') { return $true }
    [IO.File]::Exists($LiteralPath)
}
function Open-HpcClientRegistry($View) { if ($mock.installed) { $views[$View] } }
function Get-HpcClientBin { $root }
function Get-Item($LiteralPath,[switch]$Force) {
    @{Attributes=0;VersionInfo=@{FileMajorPart=6; FileMinorPart=3; FileBuildPart=$mock.build; FilePrivatePart=0}}
}
function Get-HpcDigest($Path) {
    $name = [IO.Path]::GetFileName($Path)
    if ($mock.badFile -eq $name) { return '0'*64 }
    $pins[$name]
}
function Get-AuthenticodeSignature($LiteralPath) { @{Status='Valid';SignerCertificate=@{Subject=$mock.signer}} }
function Import-Module($Name,[switch]$Global) {
    Check ($Global -and $Name -eq (Join-Path $root 'ccppsh.dll')) 'Unexpected import.'
    $mock.imports++
}
function Get-Command($Name) {
    @{CommandType=$mock.command;ImplementingType=@{Assembly=@{Location=(Join-Path $root 'ccppsh.dll')}}}
}
function Expand-HpcFullMedia($MediaPath,$Workspace) {
    if (!$mock.media) { throw 'Unapproved media.' }
    Check ($MediaPath -ceq 'v8364.zip') 'Unexpected input.'
    Join-Path $Workspace 'setup.exe'
}
function Start-Process($FilePath,$WorkingDirectory,$ArgumentList,[switch]$PassThru,[switch]$Wait) {
    Check ($FilePath -ceq (Join-Path $WorkingDirectory 'setup.exe') -and $PassThru -and $Wait) 'Launch mismatch.'
    Check ($ArgumentList -ceq '-Unattend -Client -CertificateValidation:CheckCACN') 'Wrong client arguments.'
    Check ((Read-HpcJson $receipt).Code -eq -1) 'Setup must be reserved.'
    $mock.starts++
    $mock.installed=$true
    @{ExitCode=$mock.code}
}

$oldHostName = $env:COMPUTERNAME
$oldScheduler = $env:CCP_SCHEDULER
$env:COMPUTERNAME = $profile.Client
$null = [IO.Directory]::CreateDirectory($root)
try {
    $mock.system=$false
    Reject { Invoke-HpcClientInstall @parameters } '*SYSTEM*'
    $mock.system=$true
    $profile.Head=$profile.Client
    Reject { Invoke-HpcClientInstall @parameters } '*separate client*'
    $profile.Head='Master'
    $mock.installed=$true
    Reject { Invoke-HpcClientInstall @parameters } '*Existing HPC*'
    $mock.installed=$false
    $mock.media=$false
    Reject { Invoke-HpcClientInstall @parameters } '*media*'
    Check (!$mock.starts -and ![IO.File]::Exists($receipt)) 'Invalid media claimed installation.'
    $mock.media=$true
    $result = Invoke-HpcClientInstall @parameters
    $again = Invoke-HpcClientInstall @parameters
    Check ($result.Code -eq 0 -and !$result.Reused -and $again.Reused -and
        $result.Boot -eq $mock.boot.Ticks -and $mock.starts -eq 1 -and $mock.imports -eq 2) 'Client install or replay.'
    Reject { Read-HpcClientInstall $profile $root ('b'*64) } '*receipt*'
    $good = [IO.File]::ReadAllBytes($receipt)
    foreach ($bad in @($false,'0',3010.5,-1,1603,$null)) {
        $r = Read-HpcJson $receipt
        $r.Code = $bad
        [IO.File]::WriteAllText($receipt,($r | ConvertTo-Json -Compress))
        Reject { Invoke-HpcClientInstall @parameters } '*receipt*'
        [IO.File]::WriteAllBytes($receipt,$good)
    }
    Check ($mock.starts -eq 1) 'Replayed incorrect receipt.'
    foreach ($view in $views.Values) {
        $view.Kind='String'
        Reject { Assert-HpcClientInstalled $profile } '*validation*'
        $view.Kind='DWord'
        $view.Settings.CertificateValidationType=1
        Reject { Assert-HpcClientInstalled $profile } '*validation*'
        $view.Settings.CertificateValidationType=2
        $view.Settings.InstalledRole=@('Client','HN')
        Reject { Assert-HpcClientInstalled $profile } '*role*'
        $view.Settings.Remove('InstalledRole')
        $view.Settings.SSLThumbprint='b'*40
        Reject { Assert-HpcClientInstalled $profile } '*binding*'
        $view.Settings.Remove('SSLThumbprint')
    }
    foreach ($name in $pins.Keys) {
        $mock.badFile=$name
        Reject { Assert-HpcClientInstalled $profile } '*binary*'
    }
    $mock.badFile=''
    foreach ($case in @(
        @('domain','other.example.org','*domain*'),@('service','HpcNodeManager','*service*'),
        @('service','MSSQL$TEST','*service*'),@('build',8363,'*binary*'),
        @('signer','CN=Other','*signature*'),@('command','Function','*implementation*')
    )) {
        $previous=$mock[$case[0]]
        $mock[$case[0]]=$case[1]
        Reject { Assert-HpcClientInstalled $profile } $case[2]
        $mock[$case[0]]=$previous
    }
    $env:CCP_SCHEDULER='forbidden'
    Reject { Assert-HpcClientInstalled $profile } '*scheduler override*'
    $env:CCP_SCHEDULER=$oldScheduler
    $mock.cert=[pscustomobject]@{HasPrivateKey=$true;SimpleName='Unrelated';RawData=[byte[]](3,5,7)
        DnsNameList=@(@{Unicode='other'},@{Unicode='MASTER.cluster.example.org'})}
    $mock.cert | Add-Member ScriptMethod GetNameInfo { $this.SimpleName }
    Reject { Assert-HpcClientInstalled $profile } '*HPC certificate*'
    $mock.cert.DnsNameList=@()
    $mock.cert.SimpleName=$profile.Head
    $mock.cert.HasPrivateKey=$false
    $mock.store='LocalMachine\TrustedPeople'
    Reject { Assert-HpcClientInstalled $profile } '*HPC certificate*'
    $mock.cert.SimpleName='Authority'
    $mock.cert.HasPrivateKey=$true
    $mock.store='LocalMachine\My'
    $profile.RootSha256=@([BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($mock.cert.RawData)).Replace('-',''))
    Reject { Assert-HpcClientInstalled $profile } '*private CA*'
    $mock.cert=$null
    Check (@(Assert-HpcClientInstalled $profile).Count -eq 0) 'Unexpected detection output.'
    'PASS Run 09 client arguments, no server bindings or services, registry checks, seven file pins and credential isolation.'
    [IO.File]::Delete($receipt)
    $mock.installed=$false
    $mock.code=3010
    $before=$mock.imports
    $pending=Invoke-HpcClientInstall @parameters
    $repeat=Invoke-HpcClientInstall @parameters
    Check ($pending.Code -eq 3010 -and $repeat.Reused -and $mock.imports -eq $before) 'Lost pending reboot.'
    $mock.boot=$mock.boot.AddMinutes(2)
    $resumed=Invoke-HpcClientInstall @parameters
    Check ($resumed.Reused -and $resumed.Boot -eq $pending.Boot -and $mock.starts -eq 2 -and
        $mock.imports -eq $before+1) 'No restart validation or repeated setup.'
    foreach ($code in 1603,$null,$false) {
        [IO.File]::Delete($receipt)
        $mock.installed=$false
        $mock.code=$code
        Reject { Invoke-HpcClientInstall @parameters } '*failed*'
        Reject { Invoke-HpcClientInstall @parameters } '*receipt*'
    }
    Check ($mock.starts -eq 5) 'Failed setup replayed.'
    Check ([IO.Directory]::GetDirectories($root).Count -eq 0) 'Temporary workspace was retained.'
    'PASS atomic client state, typed receipt, repeated execution, 3010 restart and blocked ambiguous setups.'
} finally {
    $env:COMPUTERNAME = $oldHostName
    $env:CCP_SCHEDULER = $oldScheduler
    [IO.Directory]::Delete($root,$true)
}
