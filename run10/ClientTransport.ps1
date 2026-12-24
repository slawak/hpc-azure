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
    $observed=(Expand-Run10ClientResult $client.Evidence).Positive.Peer
    if ($observed.Host -notin 'HN01','HN01.hpc.test' -or $observed.Port -notin 443,5800,5801,5802,5969,5999 -or
        $observed.RootSha256 -cnotmatch '^[a-f0-9]{64}\z' -or $observed.Chain -cne 'Online' -or
        $observed.LeafSha256 -ine $Context.Leaves[$Generation]) { throw 'CL01 did not observe the approved peer.' }
    $head=Invoke-McmRemote $Context HN01 Run10Client (@{Evidence=$client.Evidence}+$payload)
    Assert-McmOk $head
    $answer=Expand-Run10ClientResult $head.Evidence
    foreach ($field in 'Host','Port','RootSha256','LeafSha256','Chain') {
        if ($answer.Peer.$field -cne $observed.$field) { throw 'Client proof changed in transit.' }
    }
    $answer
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
    if ($data.RunId -cne $RunId -or $data.Generation -cne $Generation -or $data.Role -cne $Role -or
        $config.RunId -cne $RunId -or (Get-FileHash -LiteralPath "$root\Client.ps1").Hash -ine $config.ClientSha256) {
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
        try { $out.SetLength(0); $out.Write($bytes,0,$bytes.Length); $out.Flush($true) } finally { $out.Dispose() }
    } finally { if ($Role -notin 'Verify','Authorize') { $password.Dispose() } }
}

function Get-Run10ProbeInput($RunId,$Role,$Payload) {
    $request=[ordered]@{RunId=$RunId;Role=$Role;Generation=$Payload.Generation;Thumbprint=$Payload.Thumbprint}
    if ($Role -eq 'Verify') { $request.Evidence=$Payload.Evidence }
    ConvertTo-Json -InputObject $request -Compress -Depth 4
}

function Get-Run10SavedProbe($Folder,$Request) {
    if (![IO.Directory]::Exists($Folder)) { return }
    if (([IO.File]::GetAttributes($Folder) -band [IO.FileAttributes]::ReparsePoint) -or
        [IO.File]::ReadAllText((Join-Path $Folder 'Input.json')) -cne $Request) {
        throw 'Changed client task input.'
    }
    $accepted=Join-Path $Folder 'Accepted.json'
    if ([IO.File]::Exists($accepted)) {
        $value=[IO.File]::ReadAllText($accepted) | ConvertFrom-Json
        if (!$value -or $value -is [array]) { throw 'Invalid accepted client task.' }
        return $value
    }
}

# Read task info only after Ready. A result from the prior task run must
# never be treated as confirmation of an in-progress request.
function Wait-Run10Probe($Name,$Folder,[datetime]$Limit) {
    do {
        Start-Sleep -Seconds 3
        if ((Get-ScheduledTask -TaskName $Name -TaskPath '\').State -ne 'Ready') { continue }
        $info=Get-ScheduledTaskInfo -TaskName $Name -TaskPath '\'
        if ($info.LastRunTime.Year -le 2000 -or $info.LastTaskResult -eq 267009) { continue }
        if ($info.LastTaskResult -ne 0) { throw 'Client task failed.' }
        $out=[IO.FileInfo]::new((Join-Path $Folder 'Result.json'))
        if (!$out.Exists -or !$out.Length -or $out.Length -gt 32768 -or
            ($out.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Missing client result.' }
        $value=[IO.File]::ReadAllText($out.FullName) | ConvertFrom-Json
        if (!$value -or $value -is [array]) { throw 'Missing client result.' }
        $tmp=Join-Path $Folder ("Accepted-"+[guid]::NewGuid().ToString('N')+'.tmp')
        [IO.File]::WriteAllText($tmp,(ConvertTo-Json -InputObject $value -Compress -Depth 12))
        [IO.File]::Move($tmp,(Join-Path $Folder 'Accepted.json'))
        return $value
    } while ([datetime]::UtcNow -lt $Limit)
    throw 'Client task timeout.'
}

function Start-Run10ProbeTask($RunId,$Role,$Payload) {
    $ErrorActionPreference='Stop'
    $root="C:\Hpc10\$RunId"
    $generation=$Payload.Generation
    $name="Hpc10-$RunId-$generation-$Role"
    $user=Get-Run10ProbeAccount $Role
    $folder="$root\Probe-$generation-$Role"
    $request=Get-Run10ProbeInput $RunId $Role $Payload
    $out="$folder\Result.json"
    $limit=[datetime]::UtcNow.AddMinutes(36)
    $saved=Get-Run10SavedProbe $folder $request
    $argsTask='-NoLogo -NoProfile -NonInteractive -ExecutionPolicy AllSigned -Command "& {{ $ErrorActionPreference=''Stop''; . ''{0}\ClientTransport.ps1''; Invoke-Run10UserProbe {1} {2} {3} }}"' -f $root,$RunId,$generation,$Role
    $exe="$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    $prior=@(Get-ScheduledTask -TaskPath '\' | Where-Object TaskName -ceq $name)
    if ($prior.Count) {
        if ($prior.Count -ne 1 -or ![IO.Directory]::Exists($folder) -or
            $prior[0].Actions.Count -ne 1 -or $prior[0].Actions[0].Execute -ine $exe -or
            $prior[0].Actions[0].Arguments -cne $argsTask -or
            $prior[0].Principal.UserId -notin $user,([Security.Principal.NTAccount]::new($user).Translate([Security.Principal.SecurityIdentifier]).Value)) {
            throw 'Unexpected previous client task.'
        }
        try {
            if ($saved) { return $saved }
            # A running task must be observed. Never start a second copy.
            $info=Get-ScheduledTaskInfo -TaskName $name -TaskPath '\'
            if ($prior[0].State -ne 'Ready' -or ($info.LastRunTime.Year -gt 2000 -and $info.LastTaskResult -eq 0)) {
                return Wait-Run10Probe $name $folder $limit
            }
            if ($Role -eq 'Denied') { throw 'Reconcile interrupted negative probe.' }
        } finally {
            [IO.File]::Delete("$folder\Ticket")
            Unregister-ScheduledTask -TaskName $name -TaskPath '\' -Confirm:$false
        }
    }
    if ($saved) { return $saved }
    # Re-entry with the same input resumes from each durable client intent.
    # An existing positive intent takes the ReadJob path. Negative submissions
    # without a definite outcome are deliberately never issued a second time.
    if ([IO.Directory]::Exists($folder) -and $Role -eq 'Denied') { throw 'Reconcile interrupted negative probe.' }
    $accountFile=if ($Role -eq 'Authorize') { 'Verify' } else { $Role }
    $cred=Import-Clixml -LiteralPath "$root\Private\$accountFile.xml"
    if ($cred -isnot [pscredential] -or $cred.UserName -ine $user -or !$cred.Password.Length) { throw 'Wrong client task credential.' }
    $registered=$false
    try {
        if (![IO.Directory]::Exists($folder)) {
            $acl=[Security.AccessControl.DirectorySecurity]::new()
            $acl.SetAccessRuleProtection($true,$false)
            foreach ($id in 'S-1-5-18','S-1-5-32-544') {
                $sid=[Security.Principal.SecurityIdentifier]::new($id)
                $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($sid,'FullControl','ContainerInherit,ObjectInherit','None','Allow'))
            }
            $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($user,'ReadAndExecute','ContainerInherit,ObjectInherit','None','Allow'))
            $null=[IO.Directory]::CreateDirectory($folder,$acl)
            [IO.File]::WriteAllText("$folder\Input.json",$request)
        }
        if (![IO.File]::Exists($out)) { [IO.File]::Open($out,'CreateNew','Write','None').Dispose() }
        if ([IO.File]::GetAttributes($out) -band [IO.FileAttributes]::ReparsePoint) { throw 'Indirect client result.' }
        $fileAcl=Get-Acl -LiteralPath $out
        $fileAcl.SetAccessRule([Security.AccessControl.FileSystemAccessRule]::new($user,'Write','Allow'))
        Set-Acl -LiteralPath $out -AclObject $fileAcl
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
        $action=New-ScheduledTaskAction -Execute $exe -Argument $argsTask
        $level=if ($Role -in 'Verify','Authorize') { 'Highest' } else { 'Limited' }
        $settings=New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 35) -MultipleInstances IgnoreNew
        $null=Register-ScheduledTask -TaskName $name -Action $action -User $user -Password $plain -RunLevel $level -Settings $settings
        $registered=$true
        $plain=$null
        Start-ScheduledTask -TaskName $name
        Wait-Run10Probe $name $folder $limit
    } finally {
        $plain=$null
        $cred.Password.Dispose()
        [IO.File]::Delete("$folder\Ticket")
        if ($registered) { Unregister-ScheduledTask -TaskName $name -TaskPath '\' -Confirm:$false }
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
        $result=[ordered]@{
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
