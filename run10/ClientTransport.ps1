# Functions only. Also embedded by New-McmGuestSource in the pinned Run10Client action.
# Site provisioning on CL01/HN01: C:\Hpc10\<runId> is an admin-owned read-only
# directory for the three test users. Install the two approved, signed Client*.ps1
# scripts and UserCheck there. ClientApproval.json holds RunId, KitSha256,
# ProfileSha256, ClientSha256, TransportSha256. Private\ is SYSTEM-only, with
# Export-Clixml PSCredentials created under SYSTEM on this host (Submit.xml,
# Denied.xml on CL01 and Verify.xml on HN01). Each account needs batch logon.
function Compress-Run10ClientResult($Value) {
    $stream=[IO.MemoryStream]::new()
    try {
        $raw=[Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $Value -Depth 12 -Compress))
        $zip=[IO.Compression.GZipStream]::new($stream,[IO.Compression.CompressionMode]::Compress,$true)
        try { $zip.Write($raw,0,$raw.Length) } finally { $zip.Dispose() }
        $encoded=[Convert]::ToBase64String($stream.ToArray())
        if ($encoded.Length -gt 2400) { throw 'Oversize client evidence.' }
        $encoded
    } finally { $stream.Dispose() }
}

function Expand-Run10ClientResult([string]$Encoded) {
    if (!$Encoded -or $Encoded.Length -gt 2400) { throw 'Bad client evidence size.' }
    $stream=[IO.MemoryStream]::new([Convert]::FromBase64String($Encoded))
    try {
        $zip=[IO.Compression.GZipStream]::new($stream,[IO.Compression.CompressionMode]::Decompress)
        $reader=[IO.StreamReader]::new($zip,[Text.Encoding]::UTF8)
        try {
            $chars=[char[]]::new(32768)
            $count=$reader.ReadBlock($chars,0,$chars.Length)
            if (!$count -or $count -eq $chars.Length) { throw 'Unexpected client evidence size.' }
            [string]::new($chars,0,$count) | ConvertFrom-Json
        } finally { $reader.Dispose() }
    } finally { $stream.Dispose() }
}

function Invoke-Run10ClientCheck {
    param($Context,[ValidateSet('B','C','D','E')]$Generation,[ValidatePattern('^[0-9a-f]{40}\z')]$Thumbprint)
    $payload=@{Generation=$Generation; Thumbprint=$Thumbprint}
    if ($Generation -ceq 'B') {
        $start=Invoke-McmRemote $Context HN01 Run10Client (@{Authorize=$true}+$payload)
        Assert-McmOk $start
        $status=Expand-Run10ClientResult $start.Evidence
        if (!$status.ready -or $status.Account -ine 'HPCLAB\hpcsubmit' -or $status.Generation -cne 'B' -or
            $status.Thumbprint -ine $Thumbprint) { throw 'Client account authorization failed.' }
    }
    $client=Invoke-McmRemote $Context CL01 Run10Client $payload
    Assert-McmOk $client
    $head=Invoke-McmRemote $Context HN01 Run10Client (@{Evidence=$client.Evidence}+$payload)
    Assert-McmOk $head
    Expand-Run10ClientResult $head.Evidence
}

function Get-Run10ProbeAccount($Role) {
    switch -CaseSensitive ($Role) {
        Submit { 'HPCLAB\hpcsubmit' }
        Denied { 'HPCLAB\hpcdenied' }
        Verify { 'HPCLAB\hpcsetup' }
        Authorize { 'HPCLAB\hpcsetup' }
        default { throw 'Unknown client role.' }
    }
}

# Never take script paths or account names from a remote request.
function Invoke-Run10UserProbe {
    param([ValidatePattern('^[a-f0-9]{32}\z')]$RunId,[ValidateSet('B','C','D','E')]$Generation,
        [ValidateSet('Submit','Denied','Verify','Authorize')]$Role)
    $ErrorActionPreference='Stop'
    $root="C:\Hpc10\$RunId"
    $folder="$root\Probe-$Generation-$Role"
    $user=Get-Run10ProbeAccount $Role
    if ([Security.Principal.WindowsIdentity]::GetCurrent().Name -ine $user) { throw 'Wrong task user.' }
    $config=[IO.File]::ReadAllText("$root\ClientApproval.json") | ConvertFrom-Json
    $data=[IO.File]::ReadAllText("$folder\Input.json") | ConvertFrom-Json
    if ($config.RunId -cne $RunId -or (Get-FileHash -LiteralPath "$root\Client.ps1").Hash -ine $config.ClientSha256) {
        throw 'Changed client helper.'
    }
    $argsCheck=@{
        RunId=$RunId; Generation=$Generation; Thumbprint=$data.Thumbprint; Action=$Role
        Kit="$root\UserCheck"; KitSha256=$config.KitSha256; ProfileSha256=$config.ProfileSha256
        Account=Get-Run10ProbeAccount Submit; DeniedAccount=Get-Run10ProbeAccount Denied
    }
    if ($Role -eq 'Verify') {
        $pair=Expand-Run10ClientResult $data.Evidence
        $argsCheck.Positive=$pair.Positive
        $argsCheck.Negative=$pair.Negative
    } elseif ($Role -ne 'Authorize') {
        Add-Type -AssemblyName System.Security
        $clear=[Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes("$folder\Ticket"),$null,'LocalMachine')
        try {
            $password=ConvertTo-SecureString ([Text.Encoding]::Unicode.GetString($clear)) -AsPlainText -Force
            $argsCheck.Credential=[pscredential]::new($user,$password)
        } finally { [array]::Clear($clear,0,$clear.Length) }
    }
    try {
        $value=& "$root\Client.ps1" @argsCheck
        $bytes=[Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $value -Depth 12 -Compress))
        $out=[IO.File]::Open("$folder\Result.json",'Open','Write','None')
        try { $out.Write($bytes,0,$bytes.Length); $out.Flush($true) } finally { $out.Dispose() }
    } finally { if ($Role -notin 'Verify','Authorize') { $password.Dispose() } }
}

function Start-Run10ProbeTask($RunId,$Role,$Payload) {
    $ErrorActionPreference='Stop'
    $root="C:\Hpc10\$RunId"
    $generation=$Payload.Generation
    $name="Hpc10-$RunId-$generation-$Role"
    $user=Get-Run10ProbeAccount $Role
    $folder="$root\Probe-$generation-$Role"
    $request=ConvertTo-Json -InputObject $Payload -Compress -Depth 4
    $out="$folder\Result.json"
    if (Test-Path -LiteralPath $folder) {
        if ([IO.File]::ReadAllText("$folder\Input.json") -cne $request -or
            ![IO.File]::Exists("$folder\Accepted.json")) { throw 'Reconcile interrupted client task.' }
        return [IO.File]::ReadAllText("$folder\Accepted.json") | ConvertFrom-Json
    }
    $accountFile=if ($Role -eq 'Authorize') { 'Verify' } else { $Role }
    $cred=Import-Clixml -LiteralPath "$root\Private\$accountFile.xml"
    if ($cred -isnot [pscredential] -or $cred.UserName -ine $user -or !$cred.Password.Length) { throw 'Wrong client task credential.' }
    $acl=[Security.AccessControl.DirectorySecurity]::new()
    $acl.SetAccessRuleProtection($true,$false)
    foreach ($id in 'S-1-5-18','S-1-5-32-544') {
        $sid=[Security.Principal.SecurityIdentifier]::new($id)
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($sid,'FullControl','ContainerInherit,ObjectInherit','None','Allow'))
    }
    $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($user,'ReadAndExecute','ContainerInherit,ObjectInherit','None','Allow'))
    $null=[IO.Directory]::CreateDirectory($folder,$acl)
    [IO.File]::WriteAllText("$folder\Input.json",$request)
    [IO.File]::Open($out,'CreateNew','Write','None').Dispose()
    $fileAcl=Get-Acl -LiteralPath $out
    $fileAcl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($user,'Write','Allow'))
    Set-Acl -LiteralPath $out -AclObject $fileAcl
    $registered=$false
    try {
        $plain=$cred.GetNetworkCredential().Password
        if ($Role -notin 'Verify','Authorize') {
            # Same-machine, short-lived transfer. Only this role can read its ticket.
            Add-Type -AssemblyName System.Security
            $bytes=[Text.Encoding]::Unicode.GetBytes($plain)
            try {
                $sealed=[Security.Cryptography.ProtectedData]::Protect($bytes,$null,'LocalMachine')
                [IO.File]::WriteAllBytes("$folder\Ticket",$sealed)
            } finally { [array]::Clear($bytes,0,$bytes.Length) }
        }
        $argsTask='-NoLogo -NoProfile -NonInteractive -ExecutionPolicy AllSigned -Command "& {{ $ErrorActionPreference=''Stop''; . ''{0}\ClientTransport.ps1''; Invoke-Run10UserProbe {1} {2} {3} }}"' -f $root,$RunId,$generation,$Role
        $action=New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument $argsTask
        $level=if ($Role -in 'Verify','Authorize') { 'Highest' } else { 'Limited' }
        $settings=New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 35) -MultipleInstances IgnoreNew
        $null=Register-ScheduledTask -TaskName $name -Action $action -User $user -Password $plain -RunLevel $level -Settings $settings
        $registered=$true
        $plain=$null
        Start-ScheduledTask -TaskName $name
        $limit=[datetime]::UtcNow.AddMinutes(36)
        do {
            Start-Sleep -Seconds 3
            $info=Get-ScheduledTaskInfo -TaskName $name
            if ((Get-ScheduledTask -TaskName $name).State -eq 'Ready' -and $info.LastRunTime.Year -gt 2000) {
                if ($info.LastTaskResult -ne 0 -or (Get-Item -LiteralPath $out).Length -gt 32768) { throw 'Client task failed.' }
                $value=[IO.File]::ReadAllText($out) | ConvertFrom-Json
                if (!$value -or $value -is [array]) { throw 'Missing client result.' }
                [IO.File]::WriteAllText("$folder\Accepted.json",(ConvertTo-Json -InputObject $value -Compress -Depth 12))
                return $value
            }
        } while ([datetime]::UtcNow -lt $limit)
        throw 'Client task timeout.'
    } finally {
        $plain=$null
        $cred.Password.Dispose()
        [IO.File]::Delete("$folder\Ticket")
        if ($registered) { Unregister-ScheduledTask -TaskName $name -Confirm:$false }
    }
}

function Invoke-Run10GuestClient($Request) {
    $p=$Request.Payload
    if ($Request.RunId -cnotmatch '^[a-f0-9]{32}\z' -or $Request.Node -cne $env:COMPUTERNAME -or
        $Request.Node -cnotin 'HN01','CL01' -or $Request.Identity -cne 'SYSTEM' -or
        $p.Generation -isnot [string] -or $p.Generation -cnotmatch '^[BCDE]\z' -or
        $p.Thumbprint -isnot [string] -or $p.Thumbprint -notmatch '^[a-f0-9]{40}\z') { throw 'Wrong client request.' }
    $root="C:\Hpc10\$($Request.RunId)"
    $approval=[IO.File]::ReadAllText("$root\ClientApproval.json") | ConvertFrom-Json
    if ($approval.RunId -cne $Request.RunId -or
        (Get-FileHash -LiteralPath "$root\Client.ps1").Hash -ine $approval.ClientSha256 -or
        (Get-FileHash -LiteralPath "$root\ClientTransport.ps1").Hash -ine $approval.TransportSha256) {
        throw 'Client support changed.'
    }
    if ($Request.Node -ceq 'CL01') {
        $result=@{
            Positive=Start-Run10ProbeTask $Request.RunId Submit $p
            Negative=Start-Run10ProbeTask $Request.RunId Denied $p
        }
    } elseif ($p.PSObject.Properties['Authorize']) {
        if ($p.Generation -cne 'B' -or $p.Authorize -isnot [bool] -or !$p.Authorize) { throw 'Invalid account preparation.' }
        $result=Start-Run10ProbeTask $Request.RunId Authorize $p
    } else {
        $null=Expand-Run10ClientResult $p.Evidence
        $result=Start-Run10ProbeTask $Request.RunId Verify $p
    }
    [pscustomobject]@{ready=$true;Evidence=Compress-Run10ClientResult $result}
}
