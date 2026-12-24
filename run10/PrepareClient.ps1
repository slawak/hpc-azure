#requires -Version 5.1
# Called only by the approved site integration under SYSTEM after PrepareStation.
[CmdletBinding(DefaultParameterSetName='Client')]
param(
    [Parameter(Mandatory)][string]$SourceRoot,
    [Parameter(Mandatory)][string]$RunId,
    [Parameter(Mandatory)][string]$ClientApprovalSha256,
    [Parameter(Mandatory,ParameterSetName='Client')][pscredential]$SubmitCredential,
    [Parameter(Mandatory,ParameterSetName='Client')][pscredential]$DeniedCredential,
    [Parameter(Mandatory,ParameterSetName='Head')][pscredential]$VerifyCredential
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'

function Get-Run10ProbeSource($SourceRoot,$RunId,$ClientApprovalSha256) {
    if ($SourceRoot -notmatch '^\\\\CM01\.hpc\.test\\[a-z][a-z0-9_-]+\$?\z' -or
        $SourceRoot.Split('\')[-1] -in 'HPC$','ADMIN$','IPC$','SYSVOL','NETLOGON' -or
        $RunId -cnotmatch '^[0-9a-f]{32}\z' -or $ClientApprovalSha256 -notmatch '^[0-9a-f]{64}\z') {
        throw 'Invalid client preparation approval or publication path.'
    }
    "$SourceRoot\$RunId"
}

function Assert-Run10ProbeAccounts($Node,$Credentials) {
    $allowed = switch -CaseSensitive ($Node) {
        CL01 { @{Submit='HPCLAB\hpcsubmit';Denied='HPCLAB\hpcdenied'} }
        HN01 { @{Verify='HPCLAB\hpcsetup'} }
        default { throw 'Unexpected probe host.' }
    }
    if ($Credentials.Count -ne $allowed.Count) { throw 'Wrong credentials for this host.' }
    foreach ($role in $allowed.Keys) {
        $entry=$Credentials[$role]
        if ($entry -isnot [pscredential] -or $entry.UserName -ine $allowed[$role] -or !$entry.Password.Length) {
            throw "Unexpected credential for $role."
        }
    }
}

function Assert-Run10ProbeFile($Path,$Hash) {
    $file=[IO.FileInfo]::new($Path)
    if ($Hash -isnot [string] -or $Hash -notmatch '^[0-9a-f]{64}\z' -or !$file.Exists -or
        !$file.Length -or $file.Length -gt 4MB -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -ine $Hash) { throw 'Unapproved probe content.' }
}

function Assert-Run10ProbeBundle($Path,$RunId,$Hash) {
    $approval=Join-Path $Path 'ClientApproval.json'
    Assert-Run10ProbeFile $approval $Hash
    $a=[IO.File]::ReadAllText($approval) | ConvertFrom-Json
    if ($a.RunId -isnot [string] -or $a.RunId -cne $RunId -or @($a.PSObject.Properties).Count -ne 5) { throw 'Wrong probe approval.' }
    Assert-Run10ProbeFile (Join-Path $Path 'Client.ps1') $a.ClientSha256
    Assert-Run10ProbeFile (Join-Path $Path 'ClientTransport.ps1') $a.TransportSha256
    $kit=Join-Path $Path 'UserCheck'
    $manifest=Join-Path $kit 'Manifest.json'
    Assert-Run10ProbeFile $manifest $a.KitSha256
    $m=[IO.File]::ReadAllText($manifest) | ConvertFrom-Json
    $names=@('Common.ps1','Client/Profile.ps1','Client/Install.ps1','Client/Access.ps1','Client/Test-ClientAccess.ps1','Client.json')
    if ($m.Kind -cne 'UserCheck' -or $m.Id -cnotmatch '^[0-9a-f]{32}\z' -or
        $m.Files -isnot [array] -or $m.Files.Count -ne $names.Count) { throw 'Unexpected UserCheck manifest.' }
    foreach ($name in $names) {
        $entry=@($m.Files | Where-Object Path -ceq $name)
        if ($entry.Count -ne 1) { throw 'Missing or duplicate UserCheck file.' }
        Assert-Run10ProbeFile (Join-Path $kit $name) $entry[0].Hash
    }
    $profile=Join-Path $kit 'Client.json'
    Assert-Run10ProbeFile $profile $a.ProfileSha256
    $c=[IO.File]::ReadAllText($profile) | ConvertFrom-Json
    if ($c.Client -ine 'CL01' -or $c.Head -ine 'HN01' -or $c.Domain -ine 'hpc.test' -or $c.NetBios -ine 'HPCLAB' -or
        $c.SqlServer -ine 'SQL01.hpc.test' -or $c.SqlPort -ne 1433 -or $c.RootSha256 -isnot [array] -or !$c.RootSha256.Count) {
        throw 'Foreign client topology.'
    }
    $scripts=@((Join-Path $Path 'Client.ps1'),(Join-Path $Path 'ClientTransport.ps1'))
    foreach ($name in $names) { if ($name.EndsWith('.ps1')) { $scripts+=Join-Path $kit $name } }
    $publisher=$null
    foreach ($scriptPath in $scripts) {
        $signature=Get-AuthenticodeSignature -LiteralPath $scriptPath
        if ($signature.Status -ne 'Valid' -or !$signature.SignerCertificate) { throw 'Invalid client script signature.' }
        $thumb=$signature.SignerCertificate.Thumbprint
        if (!$publisher) { $publisher=$thumb }
        if ($publisher -ine $thumb) { throw 'Different client script publishers.' }
    }
    $publisher
}

function New-Run10ProbeDirectory($Path,$Readers,[switch]$Private) {
    $acl=[Security.AccessControl.DirectorySecurity]::new()
    $acl.SetAccessRuleProtection($true,$false)
    $system=[Security.Principal.SecurityIdentifier]::new('S-1-5-18')
    $acl.SetOwner($system)
    $rights=@{'S-1-5-18'='FullControl'}
    if (!$Private) {
        $rights['S-1-5-32-544']='FullControl'
        foreach ($reader in $Readers) {
            $sid=[Security.Principal.NTAccount]::new($reader).Translate([Security.Principal.SecurityIdentifier])
            if (!$sid.IsAccountSid() -or $rights.ContainsKey($sid.Value)) { throw 'Unexpected probe principal.' }
            $rights[$sid.Value]='ReadAndExecute'
        }
    }
    foreach ($name in $rights.Keys) {
        $sid=[Security.Principal.SecurityIdentifier]::new($name)
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            $sid,$rights[$name],'ContainerInherit,ObjectInherit','None','Allow'))
    }
    if (![IO.Directory]::Exists($Path)) { $null=[IO.Directory]::CreateDirectory($Path,$acl) }
    $actual=Get-Acl -LiteralPath $Path
    $rules=@($actual.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier]))
    if (([IO.File]::GetAttributes($Path) -band [IO.FileAttributes]::ReparsePoint) -or
        !$actual.AreAccessRulesProtected -or $actual.GetOwner([Security.Principal.SecurityIdentifier]).Value -ne 'S-1-5-18' -or
        $rules.Count -ne $rights.Count) { throw 'Unsafe probe directory.' }
    foreach ($rule in $rules) {
        $id=$rule.IdentityReference.Value
        $expected=if ($rights[$id] -eq 'FullControl') { 'FullControl' } else { 'ReadAndExecute, Synchronize' }
        if (!$rights.ContainsKey($id) -or $rule.AccessControlType -ne 'Allow' -or [int]$rule.InheritanceFlags -ne 3 -or
            [int]$rule.PropagationFlags -ne 0 -or $rule.FileSystemRights -ne [Security.AccessControl.FileSystemRights]$expected) {
            throw 'Unexpected probe ACL.'
        }
        $rights.Remove($id)
    }
}

function Test-Run10TaskLogon($Credential,$Role,$RunId) {
    # Verify the actual batch logon. No direct security policy edits.
    $name="Hpc10-$RunId-$Role-Logon"
    $level=if ($Role -eq 'Verify') { 'Highest' } else { 'Limited' }
    $action=New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\whoami.exe" -Argument '/user'
    $registered=$false
    try {
        $null=Register-ScheduledTask -TaskName $name -Action $action -User $Credential.UserName `
            -Password $Credential.GetNetworkCredential().Password -RunLevel $level
        $registered=$true
        Start-ScheduledTask -TaskName $name
        $limit=[datetime]::UtcNow.AddMinutes(2)
        do {
            Start-Sleep -Seconds 2
            if ((Get-ScheduledTask -TaskName $name).State -ne 'Ready') { continue }
            $info=Get-ScheduledTaskInfo -TaskName $name
            if ($info.LastRunTime.Year -gt 2000 -and $info.LastTaskResult -ne 267009) {
                if ($info.LastTaskResult -ne 0) { throw "Batch logon failed for $Role." }
                return
            }
        } while ([datetime]::UtcNow -lt $limit)
        throw "Batch logon timeout for $Role."
    } finally { if ($registered) { Unregister-ScheduledTask -TaskName $name -Confirm:$false } }
}

$source=Get-Run10ProbeSource $SourceRoot $RunId $ClientApprovalSha256
$node=$env:COMPUTERNAME
$credentials=if ($PSCmdlet.ParameterSetName -eq 'Head') { @{Verify=$VerifyCredential} }
             else { @{Submit=$SubmitCredential;Denied=$DeniedCredential} }
Assert-Run10ProbeAccounts $node $credentials
if ($PSVersionTable.PSEdition -ne 'Desktop' -or ![Environment]::Is64BitProcess -or
    ![Security.Principal.WindowsIdentity]::GetCurrent().IsSystem -or
    (Get-CimInstance Win32_ComputerSystem).Domain -ine 'hpc.test' -or !(Test-ComputerSecureChannel)) {
    throw 'Require Windows PowerShell x64, SYSTEM and healthy lab domain.'
}
$base='C:\Hpc10'
$dest="$base\$RunId"
$readers=@($credentials.Values | ForEach-Object UserName)
New-Run10ProbeDirectory $base $readers
if (Test-Path -LiteralPath $dest) { throw 'Probe directory already exists. Preserve the earlier state.' }
$stage="$base\stage-$([guid]::NewGuid().ToString('N'))"
New-Run10ProbeDirectory $stage $readers
$null=[IO.Directory]::CreateDirectory("$stage\UserCheck\Client")
$paths=@('Probes/ClientApproval.json','Probes/Client.ps1','Probes/ClientTransport.ps1',
    'Client/UserCheck/Manifest.json','Client/UserCheck/Common.ps1','Client/UserCheck/Client.json',
    'Client/UserCheck/Client/Profile.ps1','Client/UserCheck/Client/Install.ps1',
    'Client/UserCheck/Client/Access.ps1','Client/UserCheck/Client/Test-ClientAccess.ps1')
foreach ($relative in $paths) {
    $from=[IO.FileInfo]::new((Join-Path $source $relative))
    if (!$from.Exists -or !$from.Length -or $from.Length -gt 4MB -or ($from.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Missing or invalid published file.'
    }
    $to=Join-Path $stage ($relative -replace '^(Probes|Client)/','')
    # Create files under the local ACL. Do not copy share ACLs or streams.
    $inputFile=$from.OpenRead()
    try {
        $output=[IO.File]::Open($to,'CreateNew','Write','None')
        try { $inputFile.CopyTo($output); $output.Flush($true) } finally { $output.Dispose() }
    } finally { $inputFile.Dispose() }
}
$publisher=Assert-Run10ProbeBundle $stage $RunId $ClientApprovalSha256
if (!(Test-Path -LiteralPath "Cert:\LocalMachine\TrustedPublisher\$publisher")) { throw 'Missing preapproved code publisher.' }
New-Run10ProbeDirectory "$stage\Private" @() -Private
foreach ($role in $credentials.Keys) {
    $path="$stage\Private\$role.xml"
    Export-Clixml -InputObject $credentials[$role] -LiteralPath $path -NoClobber
    $saved=Import-Clixml -LiteralPath $path
    try {
        if ($saved.UserName -ine $credentials[$role].UserName -or !$saved.Password.Length) { throw 'Invalid machine-local credential.' }
        Test-Run10TaskLogon $saved $role $RunId
    } finally { $saved.Password.Dispose() }
}
[IO.Directory]::Move($stage,$dest)
[pscustomobject]@{ready=$true; RunId=$RunId; Node=$node; ApprovalSha256=$ClientApprovalSha256}
