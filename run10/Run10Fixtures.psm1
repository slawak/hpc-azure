#requires -Version 7.4
# Operator side. Watch-Run10Evidence authenticates the module and published
# source. No guest names, URI, scripts or credentials in the public API.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$script:F=$null
$script:Trials=@('BadPfx','WrongSan','Revoked','NoKey','Tampered','Unauthorized',
    'Controller','SlowClient','Rotation','DamagedSetup','HeadDown','SqlDown')

function TestRun10Fixtures($RunId,$LabId,[long]$ExpiresUtc,$Manifest,$Paths) {
    $base="$HOME/.local/state/hpc-azure-mcm"
    if (!$IsLinux -or $RunId -isnot [string] -or $RunId -cnotmatch '^[a-f0-9]{32}\z' -or
        $LabId -isnot [string] -or $LabId -cnotmatch '^hpcmcm08-[a-f0-9]{8}\z' -or
        $Manifest.run10 -isnot [bool] -or !$Manifest.run10 -or $Manifest.runId -cne $RunId -or
        $Manifest.labId -cne $LabId -or $Manifest.resourceGroup -cne "rg-$LabId" -or
        $Manifest.location -cne 'swedencentral' -or $Manifest.subscriptionId -cne ([guid]$Manifest.subscriptionId).ToString() -or
        $Manifest.expiresUtc -ne $ExpiresUtc -or $ExpiresUtc -le [datetimeoffset]::UtcNow.ToUnixTimeSeconds()+7200 -or
        $Paths.Operator -cne "$base-operator" -or $Paths.Source -cne "$base/tools/source" -or
        $Paths.Inventory -cne "$base/work/run08-inventory.json") { throw 'Wrong Run 10 operator context.' }
    . "$($Paths.Source)/mcm/agent/sandbox/Sandbox.ps1"
    Assert-OperatorPrivate $Paths.Operator
    $folder="$($Paths.Operator)/fixtures-$RunId"
    if (![IO.Directory]::Exists($folder)) {
        New-OperatorDirectory $folder
        Write-LocalHpcFile "$folder/identity.json" (@{Run=$RunId;Lab=$LabId;Id=[guid]::NewGuid().ToString('N')
            Subscription=$Manifest.subscriptionId;Expires=$ExpiresUtc} | ConvertTo-Json -Compress)
    }
    Assert-OperatorPrivate $folder
    $binding=Read-OperatorJson "$folder/identity.json"
    if ($binding.Run -cne $RunId -or $binding.Lab -cne $LabId -or $binding.Id -cnotmatch '^[0-9a-f]{32}\z' -or
        $binding.Subscription -cne $Manifest.subscriptionId -or $binding.Expires -ne $ExpiresUtc) { throw 'Recovery binding changed.' }
    $script:F=@{Run=$RunId;Lab=$LabId;Subscription=$Manifest.subscriptionId;End=$ExpiresUtc-7200
        Id=$binding.Id;Folder=$folder;Inventory=$Paths.Inventory;Source=$Paths.Source;Lease=$Manifest.lease
        Accepted="$($Paths.Operator)/evidence-$RunId/phases/10D";Image=$Manifest.imageVersion}
    [pscustomobject]@{Ready=$true;FixtureId=$binding.Id;Trials=$script:Trials}
}

function Get-FixtureRoute($Action,$Node) {
    switch -CaseSensitive ($Action) {
        {$_ -cin 'SaveSql','RestoreSql','SqlDown'} { if ($Node -ceq 'SQL01') { return 'SQL01\hpclabadmin' } }
        {$_ -cin 'BadPfx','Assign','VerifyAssignment','BeginRotation','CompleteRotation','ReturnToE','Approval'} {
            if ($Node -ceq 'OPS01') { return 'HPCLAB\McmAdmin' }
        }
        {$_ -cin 'ReadQueue','CheckCluster'} { if ($Node -ceq 'HN01') { return 'HPCLAB\hpcsetup' } }
        ReadProbe { if ($Node -ceq 'CA01') { return 'SYSTEM' } }
        {$_ -cin 'Revoked','ClientProbe','SaveClient'} { if ($Node -ceq 'CL01') { return 'SYSTEM' } }
        {$_ -cin 'Slow','ResumeClient','DamagedSetup'} { if ($Node -ceq 'CN02') { return 'SYSTEM' } }
        {$_ -cin 'WrongSan','NoKey','Tampered'} { if ($Node -ceq 'CN01') { return 'SYSTEM' } }
        {$_ -cin 'HeadDown','PauseWrites','ResumeWrites'} { if ($Node -ceq 'HN01') { return 'SYSTEM' } }
        {$_ -cin 'SaveConfig','Health'} { if ($Node -cin 'HN01','CN01','CN02') { return 'SYSTEM' } }
    }
    throw "Forbidden fixture route $Node/$Action."
}

function New-FixtureScript($Request) {
    $packed=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($Request|ConvertTo-Json -Compress -Depth 6)))
    @(
        'Set-StrictMode -Version Latest'
        '$ErrorActionPreference="Stop"'
        '$WarningPreference=$InformationPreference=$ProgressPreference="SilentlyContinue"'
        ('$req=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String("'+$packed+'"))|ConvertFrom-Json')
        'function Invoke-VerifiedTrial {'
        $script:Guest.ToString()
        '}'
        @'
try {
    $result=Invoke-VerifiedTrial $req
    if (!$result -or $result -is [array]) { throw 'Ambiguous fixture output.' }
    $data=@{Nonce=$req.Nonce;Node=$req.Node;Run=$req.Run;Action=$req.Action;Result=$result}|ConvertTo-Json -Compress -Depth 6
    $out=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($data))
    if ($out.Length -gt 3800) { throw 'Oversized reply.' }
    Write-Output ("FIXTURE:"+$out)
} catch {
    Write-Output ("FIXTURE_ERROR:line={0} type={1}" -f $_.InvocationInfo.ScriptLineNumber,$_.Exception.GetType().Name)
    exit 1
}
'@
    ) -join [Environment]::NewLine
}

function Read-FixtureAnswer($View,$Request) {
    $text=[string]$View.PSObject.Properties['output']?.Value
    if ($View.executionState -cne 'Succeeded' -or $View.exitCode -ne 0 -or
        $text -cnotmatch '(?m)^FIXTURE:([a-zA-Z0-9+/]+(?:\r?\n[a-zA-Z0-9+/]+)*={0,2})\s*\z') {
        $reason=[regex]::Match($text,'FIXTURE_ERROR:line=\d+ type=\w+').Value
        throw "Unconfirmed $($Request.Node)/$($Request.Action). $reason"
    }
    $message=[Text.UTF8Encoding]::new($false,$true).GetString([Convert]::FromBase64String($Matches[1])) |
        ConvertFrom-Json -AsHashtable -Depth 7
    foreach ($field in 'Run','Node','Action','Nonce') {
        if ($message[$field] -isnot [string] -or $message[$field] -cne $Request[$field]) { throw 'Stale or foreign recovery reply.' }
    }
    if ($message.Result -isnot [Collections.IDictionary]) { throw 'Invalid observation.' }
    $message.Result
}

function Invoke-FixtureGuest($Action,$Node,[hashtable]$Public=@{}) {
    $f=$script:F
    $identity=Get-FixtureRoute $Action $Node
    $now=[datetimeoffset]::UtcNow.ToUnixTimeSeconds()
    if ($f.Deadline -gt $f.End -or $now+120 -ge $f.Deadline) { throw 'No recovery time available.' }
    . "$($f.Source)/src/Azure.ps1"
    $arm=@{Subscription=$f.Subscription;DeadlineUtc=$f.Deadline-10}
    $name="$($f.Lab)-$($Node.ToLowerInvariant())"
    $rg="https://management.azure.com/subscriptions/$($f.Subscription)/resourceGroups/rg-$($f.Lab)"
    $group=Invoke-LabArm @arm -Method GET -Uri ($rg+'?api-version=2022-09-01')
    if ($group.tags.hpcLease -cne $f.Lease -or $group.tags.hpcLab -cne $f.Lab -or
        $group.tags.hpcRun -cne '10' -or $group.tags.hpcCleanup -cne 'Agent' -or
        $group.tags.hpcImageVersion -cne $f.Image -or $group.location -cne 'swedencentral') { throw 'Wrong recovery group.' }
    $vm="$rg/providers/Microsoft.Compute/virtualMachines/$name"
    for ($i=0; ; $i++) {
        $v=Invoke-LabArm @arm -Method GET -Uri ($vm+'?api-version=2025-04-01')
        if ($v.name -cne $name -or $v.tags.lab_id -cne $f.Lab -or $v.location -cne 'swedencentral' -or
            $v.properties.vmId -ine $f.Vms[$Node] -or $v.properties.osProfile.computerName -ine $Node) { throw 'Recovery VM changed.' }
        if ($v.properties.provisioningState -ceq 'Succeeded') { break }
        if ($v.properties.provisioningState -cne 'Updating' -or $i -ge 30) { throw 'Recovery VM unavailable.' }
        Start-Sleep -Seconds 8
    }
    $nonce=[guid]::NewGuid().ToString('N')
    $request=@{Run=$f.Run;Node=$Node;Action=$Action;Nonce=$nonce;Token=$f.Token;Identity=$identity
        Deadline=$f.Deadline-60;Public=$Public;Station=$f.Station;RootSha256=$f.RootSha256}
    $uri="$vm/runCommands/hpc-10-$($nonce)?api-version=2025-04-01"
    $ttl=$f.Deadline-[datetimeoffset]::UtcNow.ToUnixTimeSeconds()-45
    if ($ttl -lt 100) { throw 'Expired before fixture submission.' }
    $props=@{source=@{script=New-FixtureScript $request};asyncExecution=$true;timeoutInSeconds=[math]::Min(5300L,$ttl)}
    if ($identity -cne 'SYSTEM') {
        $props.runAsUser=$identity
        $props.runAsPassword=switch ($identity) {
            'SQL01\hpclabadmin' { $f.Creds.vm_passwords.SQL01 }
            'HPCLAB\McmAdmin' { $f.Creds.mcm_admin_password }
            'HPCLAB\hpcsetup' { $f.Creds.setup_password }
        }
        if ($props.runAsPassword -isnot [string] -or $props.runAsPassword.Length -ne 32) { throw 'Missing operator credential.' }
    }
    # Keep an intent before submission. A timed-out PUT is never reissued.
    $intent="$($f.Folder)/$nonce"
    Write-LocalHpcFile "$intent.intent.json" (@{Node=$Node;Action=$Action;Nonce=$nonce;Token=$f.Token}|ConvertTo-Json -Compress)
    $null=Invoke-LabArm @arm -Method PUT -Uri $uri -Body @{location='swedencentral';properties=$props}
    do {
        Start-Sleep -Seconds 7
        $cmd=Invoke-LabArm @arm -Method GET -Uri ($uri+'&$expand=instanceView') -AllowMissing
        if (!$cmd) { continue }
        if ($cmd.properties.provisioningState -in 'Failed','Canceled') { throw 'Recovery command failed.' }
        $view=$cmd.properties.PSObject.Properties['instanceView']?.Value
        if ($view -and $view.executionState -in 'Succeeded','Failed','Canceled') {
            try {
                $answer=Read-FixtureAnswer $view $request
                Write-LocalHpcFile "$intent.reply.json" ($answer|ConvertTo-Json -Compress -Depth 6)
                $f.Trace+=$nonce
                return $answer
            } finally { $null=Invoke-LabArm @arm -Method DELETE -Uri $uri -AllowMissing }
        }
    } while ([datetimeoffset]::UtcNow.ToUnixTimeSeconds()+10 -lt $arm.DeadlineUtc)
    throw 'Recovery command timed out. Reconcile the original intent.'
}

# Embedded in a bounded managed Run Command, Windows PowerShell 5.1 x64.
$script:Guest={
    param($q)
    $node=$q.Node; $run=$q.Run; $token=$q.Token; $p=$q.Public
    $src='C:\Program Files\Hpc08Agent'
    $root="C:\Hpc10\$run"
    $who=[Security.Principal.WindowsIdentity]::GetCurrent()
    if ($node -cne $env:COMPUTERNAME -or $run -cnotmatch '^[a-f0-9]{32}\z' -or
        $token -cnotmatch '^[a-f0-9]{32}\z' -or [IO.File]::ReadAllText("$src\run.txt") -cne $run -or
        [datetimeoffset]::UtcNow.ToUnixTimeSeconds()+30 -ge $q.Deadline -or
        ($q.Identity -ceq 'SYSTEM' -and !$who.IsSystem) -or ($q.Identity -cne 'SYSTEM' -and $who.Name -ine $q.Identity) -or
        $PSVersionTable.PSEdition -cne 'Desktop' -or ![Environment]::Is64BitProcess) { throw 'Wrong trial context.' }
    $pc=Get-CimInstance Win32_ComputerSystem
    if (($node -eq 'CA01' -and $pc.PartOfDomain) -or ($node -ne 'CA01' -and $pc.Domain -ine 'hpc.test')) {
        throw 'Unexpected lab membership.'
    }
    function Wait-ServiceState($Name,$State) {
        (Get-Service -Name $Name).WaitForStatus($State,[timespan]::FromSeconds(90))
        (Get-Service -Name $Name).Status -eq $State
    }
    function Read-TrialData($Path) {
        $item=Get-Item -LiteralPath $Path -Force
        if ($item.Length -gt 1MB -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Indirect trial record.' }
        [IO.File]::ReadAllText($Path) | ConvertFrom-Json
    }
    function Get-ActiveTools {
        $task=Get-ScheduledTask -TaskName 'HPC-Operations-Command' -TaskPath '\'
        if (@($task.Actions).Count -ne 1 -or $task.Actions[0].Arguments -cnotmatch ' -Revision ([0-9a-f]{64})\z') { throw 'Missing active release.' }
        $revision=$Matches[1]
        $path="$env:ProgramFiles\HPC-Operations\$revision"
        $sig=Get-AuthenticodeSignature -LiteralPath "$path\Common.ps1"
        if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -cne "CN=Hpc10-Code-$run" -or
            !$task.Actions[0].Arguments.Contains('"' + $path + '\Operations\Invoke-Command.ps1"') -or
            ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint)) { throw 'Unapproved operations tools.' }
        . "$path\Common.ps1"
        if ((Confirm-HpcContent $path $revision).Kind -cne 'Operations') { throw 'Wrong tools.' }
        $path
    }
    if ($node -ceq 'OPS01') {
        $a=Read-TrialData "$root\Approved.json"
        if ((Get-FileHash "$root\Approved.json").Hash -ine $q.Station -or
            (Get-FileHash "$root\ReleaseR2.json").Hash -ine $a.ReleaseR2 -or
            $a.RunId -cne $run -or $a.Expires -lt $q.Deadline -or $a.EThumbprint -notmatch '^[a-f0-9]{40}\z' -or
            (Get-FileHash "$root\Cluster.json").Hash -ine $a.Hashes.Cluster) { throw 'Changed approval.' }
    }
    if ($q.Action -cin 'SaveConfig','Health','WrongSan','NoKey','Tampered','DamagedSetup') {
        $tools=Get-ActiveTools
        . "$tools\Common.ps1"
        . "$tools\Operations\Health.ps1"
        . "$tools\Operations\Certificate.ps1"
        $cluster=Read-HpcJson "$tools\Cluster.json"
        Assert-HpcProfile $cluster
        $state=Invoke-HpcHealth $cluster -VerifySql:($node -eq 'HN01')
        $pin=$state.Thumbprint
        if ($pin -ine $p.Pin -or !$state.Machine -or $state.Version -cne '6.3.8364.0') { throw 'Invalid precondition.' }
        $cert=Get-Item -LiteralPath "Cert:\LocalMachine\My\$pin"
        if (!$cert.HasPrivateKey -or (Get-HpcLeafSha256 $cert) -ine $p.Leaf) { throw 'Unexpected active certificate.' }
        Assert-HpcLeafProfile $cert $cluster CA
    }
    switch -CaseSensitive ($q.Action) {
        Approval { return @{Pin=$a.EThumbprint;Leaf=$a.ELeaf;Cluster=$a.Hashes.Cluster} }
        SaveClient {
            $cfg=Read-TrialData "$root\ClientApproval.json"
            if ($cfg.RunId -cne $run -or (Get-FileHash "$root\UserCheck\Client.json").Hash -ine $cfg.ProfileSha256) {
                throw 'Wrong client config.'
            }
            $validation=Get-ItemPropertyValue 'HKLM:\SOFTWARE\Microsoft\HPC' CertificateValidationType
            if ($validation -ne 2) { throw 'Client validation disabled.' }
            return @{Validation=$validation;Profile=$cfg.ProfileSha256;Kit=$cfg.KitSha256}
        }
        {$_ -cin 'SaveConfig','Health'} {
            $result=@{Pin=$pin;Build=$state.Version;Revision=Split-Path $tools -Leaf;Databases=$state.Databases
                Cluster=Get-HpcDigest "$tools\Cluster.json"}
            if ($q.Action -ceq 'SaveConfig') {
                $folder="C:\Hpc08Media\Backup-$token"
                Initialize-HpcPrivateDirectory $folder
                [IO.File]::Copy("$tools\Cluster.json","$folder\Cluster.json")
                foreach ($file in Get-ChildItem -LiteralPath 'C:\ProgramData\HPC-Operations' -Filter 'certificate-*.json' -File) {
                    if ($file.Name -cnotmatch '^certificate-[a-f0-9]{32}\.json\z' -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                        throw 'Unexpected certificate record.'
                    }
                    [IO.File]::Copy($file.FullName,(Join-Path $folder $file.Name))
                }
                $null=& "$env:SystemRoot\System32\reg.exe" export 'HKLM\SOFTWARE\Microsoft\HPC' "$folder\HPC.reg"
                if ($LASTEXITCODE -ne 0) { throw 'Configuration export failed.' }
                $result.Registry=Get-HpcDigest "$folder\HPC.reg"
            }
            return $result
        }
        BadPfx {
            if ((Get-FileHash "$root\C.pfx").Hash -ine $a.Hashes.CFile) { throw 'Changed PFX.' }
            $password=Import-Clixml "$root\C.xml"
            $all=[Security.Cryptography.X509Certificates.X509Certificate2Collection]::new()
            $bad=[Security.Cryptography.X509Certificates.X509Certificate2Collection]::new()
            try {
                $all.Import("$root\C.pfx",[Net.NetworkCredential]::new('',$password).Password,'EphemeralKeySet')
                if ($all.Count -ne 1 -or !$all[0].HasPrivateKey) { throw 'Missing positive control.' }
                $rejected=$false
                try { $bad.Import("$root\C.pfx",[guid]::NewGuid().ToString('N'),'EphemeralKeySet') }
                catch {
                    $err=$_.Exception.GetBaseException()
                    # HRESULT_FROM_WIN32(ERROR_INVALID_PASSWORD)
                    if ($err -isnot [Security.Cryptography.CryptographicException] -or $err.HResult -ne -2147024810) { throw }
                    $rejected=$true
                }
                return @{WrongPassword=$rejected;Imported=$bad.Count}
            } finally { $password.Dispose();foreach ($c in @($all)+@($bad)) { $c.Dispose() } }
        }
        {$_ -cin 'WrongSan','NoKey'} {
            $before=Get-HpcNodeBindings $cluster
            if ($q.Action -ceq 'WrongSan') {
                # Build a wrong SAN extension without changing either the running certificate or the target inventory.
                $san=[Security.Cryptography.X509Certificates.SubjectAlternativeNameBuilder]::new()
                foreach ($dns in 'HN01','CN01','CN03','hn01.hpc.test','cn01.hpc.test','cn03.hpc.test') { $san.AddDnsName($dns) }
                $match=$true
                try { Assert-HpcDnsNames ($san.Build().RawData) $cluster }
                catch { if ($_.Exception.Message -cne 'Unknown or duplicate DNS name in HPC certificate.') { throw };$match=$false }
                $result=@{SanMatches=$match}
            } else {
                $copy=[Security.Cryptography.X509Certificates.X509Certificate2]::new($cert.RawData)
                $g=@{Thumbprint=$pin;LeafSha256=$p.Leaf;Trust='CA'}
                try {
                    try { Assert-HpcNodeLeaf $copy $cluster $g 30; throw 'Keyless leaf accepted.' }
                    catch { if ($_.Exception.Message -cne 'Missing private key or mismatched certificate identity.') { throw } }
                    $result=@{HasPrivateKey=$copy.HasPrivateKey}
                } finally { $copy.Dispose() }
            }
            $result.BindingChanged=($before|ConvertTo-Json -Compress) -cne ((Get-HpcNodeBindings $cluster)|ConvertTo-Json -Compress)
            return $result
        }
        ReadProbe {
            $der=[IO.File]::ReadAllBytes("C:\Hpc08Media\Issuer-$run\Probe.cer")
            return @{Der=[Convert]::ToBase64String($der)}
        }
        Revoked {
            $probe=[Security.Cryptography.X509Certificates.X509Certificate2]::new([Convert]::FromBase64String($p.Der))
            $chain=[Security.Cryptography.X509Certificates.X509Chain]::new($true)
            try {
                $chain.ChainPolicy.RevocationMode='Online'
                $chain.ChainPolicy.RevocationFlag='ExcludeRoot'
                $chain.ChainPolicy.UrlRetrievalTimeout=[timespan]::FromSeconds(15)
                $trusted=$chain.Build($probe)
                if ($probe.Issuer -cne "CN=HPC10-$run" -or $chain.ChainElements.Count -ne 2 -or
                    $chain.ChainElements[1].Certificate.Subject -cne $probe.Issuer) { throw 'Not the run issuer.' }
                . "$src\sccm\Operations\Certificate.ps1"
                if ((Get-HpcLeafSha256 $chain.ChainElements[1].Certificate) -ine $q.RootSha256) { throw 'Unexpected issuer key.' }
                return @{Online=($chain.ChainPolicy.RevocationMode -eq 'Online');Trusted=$trusted
                    Revoked=($chain.ChainStatus.Count -eq 1 -and $chain.ChainStatus[0].Status -eq 'Revoked')}
            } finally { $chain.Dispose();$probe.Dispose() }
        }
        Tampered {
            $dir="C:\Hpc08Media\Tamper-$token"
            if (Test-Path -LiteralPath $dir) { throw 'Existing tamper probe.' }
            Copy-Item -LiteralPath $tools -Destination $dir -Recurse
            try {
                $revision=Split-Path $tools -Leaf
                $null=Confirm-HpcContent $dir $revision
                [IO.File]::AppendAllText("$dir\Cluster.json",' ')
                $matchesDigest=$true
                try { $null=Confirm-HpcContent $dir $revision }
                catch { if ($_.Exception.Message -cne 'Modified Cluster.json.') { throw };$matchesDigest=$false }
                # Only a sentinel may follow this gate. Never execute modified package code.
                if ($matchesDigest) { [IO.File]::WriteAllText("$dir\gate-open",'failed') }
                return @{DigestMatches=$matchesDigest;Executed=[IO.File]::Exists("$dir\gate-open")}
            } finally { [IO.Directory]::Delete($dir,$true) }
        }
        DamagedSetup {
            # Hide one signed file of the installed tools under the command lock.
            . "$tools\Operations\Runtime.ps1"
            $lock=Open-HpcOperationLock 'C:\ProgramData\HPC-Operations' ([datetime]::UtcNow.AddSeconds(90))
            $file="$tools\Operations\Worker.ps1"
            $backup="C:\Hpc08Media\Backup-$token\Worker.ps1"
            $hash=Get-HpcDigest $file
            try {
                [IO.File]::Copy($file,$backup)
                if ((Get-HpcDigest $backup) -cne $hash) { throw 'Backup mismatch.' }
                [IO.File]::Delete($file)
                try {
                    $detected=$false
                    try { $null=Confirm-HpcContent $tools (Split-Path $tools -Leaf) }
                    catch { if ($_.Exception.Message -cne 'Incomplete content.') { throw };$detected=$true }
                } finally { [IO.File]::Copy($backup,$file) }
                $current=Get-ActiveTools
                $checked=Invoke-HpcHealth $cluster
                return @{DamageDetected=$detected;Restored=((Get-HpcDigest $file) -ceq $hash)
                    SetupVerified=($checked.Version -ceq '6.3.8364.0' -and $current -ceq $tools)}
            } finally { $lock.Dispose() }
        }
        {$_ -cin 'PauseWrites','ResumeWrites','HeadDown'} {
            # Save exactly the running HPC services before quiescing the head.
            $path="C:\Hpc08Media\services-$token-$($p.Stage).json"
            if ($p.Stage -cnotin 'Backup','Outage') { throw 'Unknown service checkpoint.' }
            function Restore-HeadServices {
                $saved=Read-TrialData $path
                foreach ($name in $saved.Services) {
                    if ($name -notmatch '^Hpc[A-Za-z0-9]+\z') { throw 'Foreign service.' }
                    Start-Service -Name $name
                    if (!(Wait-ServiceState $name Running)) { throw 'Service did not recover.' }
                }
            }
            if ($q.Action -ceq 'ResumeWrites') {
                Restore-HeadServices
                return @{Resumed=((Get-Service HpcScheduler).Status -eq 'Running')}
            }
            $running=@(Get-Service -Name 'Hpc*' | Where-Object Status -eq Running | ForEach-Object Name)
            if ('HpcScheduler' -notin $running -or 'HpcManagement' -notin $running -or [IO.File]::Exists($path)) { throw 'Unexpected head.' }
            foreach ($s in Get-Service -Name $running) {
                if (@($s.DependentServices | Where-Object { $_.Status -eq 'Running' -and $_.Name -notin $running }).Count) {
                    throw 'Non-HPC dependency.'
                }
            }
            [IO.File]::WriteAllText($path,(@{Services=$running}|ConvertTo-Json -Compress))
            $paused=$false
            try {
                foreach ($name in $running) {
                    if ((Get-Service $name).Status -ne 'Stopped') { Stop-Service -Name $name -Force }
                }
                $down=@(Get-Service -Name $running | Where-Object Status -ne Stopped).Count -eq 0
                $paused=$down -and $q.Action -ceq 'PauseWrites'
                if ($paused) { return @{Paused=$paused} }
                if (!$down) { throw 'Head did not stop.' }
                Start-Sleep -Seconds 20
                $down=(Get-Service HpcScheduler).Status -eq 'Stopped' -and (Get-Service HpcManagement).Status -eq 'Stopped'
            } finally { if (!$paused) { Restore-HeadServices } }
            return @{Unavailable=$down;Recovered=((Get-Service HpcScheduler).Status -eq 'Running')}
        }
        {$_ -cin 'SaveSql','RestoreSql','SqlDown'} {
            # Fixed local SQL01 instance and seven lab catalogs. No grants.
            $dbs=@('HPCManagement','HPCScheduler','HPCReporting','HPCDiagnostics','HPCMonitoring','HPCHAStorage','HPCHAWitness')
            function Invoke-BackupSql([string]$Statement) {
                $cn=[Data.SqlClient.SqlConnection]::new('Server=lpc:SQL01;Integrated Security=SSPI;Database=master;Pooling=False;Connect Timeout=10')
                try {
                    $cn.Open()
                    $cmd=$cn.CreateCommand()
                    try {
                        $cmd.CommandTimeout=240
                        $cmd.CommandText=$Statement
                        $cmd.ExecuteScalar()
                    } finally { $cmd.Dispose() }
                } finally { $cn.Dispose() }
            }
            $list=($dbs | ForEach-Object { "N'$_'" }) -join ','
            $countSql="SELECT COUNT(*) FROM sys.databases WHERE name IN ($list) AND state_desc=N'ONLINE'"
            $sql=@"
IF @@SERVICENAME <> 'MSSQLSERVER' OR CONVERT(nvarchar(128),SERVERPROPERTY('MachineName')) <> N'SQL01'
 OR ISNULL(IS_SRVROLEMEMBER('sysadmin',N'NT AUTHORITY\SYSTEM'),1) <> 0
 OR ISNULL(IS_SRVROLEMEMBER('sysadmin'),0) <> 1
 OR EXISTS(SELECT 1 FROM sys.databases WHERE database_id > 4 AND name NOT IN ($list))
 THROW 51000, 'Foreign SQL server or open bootstrap grant', 1;
SELECT CAST(SERVERPROPERTY('InstanceDefaultBackupPath') AS nvarchar(500));
"@
            $base=Invoke-BackupSql $sql
            if ($base -notmatch '^C:\\[a-zA-Z0-9. _\\-]+\z' -or ($base -split '\\') -contains '..' -or
                ([IO.File]::GetAttributes($base) -band [IO.FileAttributes]::ReparsePoint)) { throw 'Invalid SQL backup folder.' }
            if ($q.Action -cne 'RestoreSql' -and (Invoke-BackupSql $countSql) -ne 7) { throw 'Missing databases.' }
            if ($q.Action -ceq 'SqlDown') {
                $agent=(Get-Service SQLSERVERAGENT).Status -eq 'Running'
                try {
                    if ($agent) { Stop-Service SQLSERVERAGENT }
                    Stop-Service MSSQLSERVER
                    $down=Wait-ServiceState MSSQLSERVER Stopped
                    Start-Sleep -Seconds 20
                    $down=$down -and !(Get-NetTCPConnection -LocalPort 1433 -State Listen -ErrorAction SilentlyContinue)
                } finally {
                    Start-Service MSSQLSERVER
                    $up=Wait-ServiceState MSSQLSERVER Running
                    if ($agent) { Start-Service SQLSERVERAGENT }
                }
                $until=[datetime]::UtcNow.AddMinutes(4)
                do {
                    try { $count=Invoke-BackupSql $countSql } catch { $count=0 }
                    if ($count -eq 7) { break }
                    Start-Sleep -Seconds 5
                } while ([datetime]::UtcNow -lt $until)
                return @{Unavailable=$down;Recovered=$up;OnlineDatabases=$count}
            }
            $backup=if ($q.Action -ceq 'SaveSql') { $token } else { $p.BackupToken }
            if ($backup -cnotmatch '^[a-f0-9]{32}\z') { throw 'Invalid backup token.' }
            $hashes=@{}
            foreach ($db in $dbs) {
                $file=Join-Path $base "HPC10-$run-$backup-$db.bak"
                if ($q.Action -ceq 'SaveSql') {
                    if (Test-Path -LiteralPath $file) { throw 'Backup already present.' }
                    $null=Invoke-BackupSql "BACKUP DATABASE [$db] TO DISK=N'$file' WITH COPY_ONLY,CHECKSUM,COMPRESSION"
                }
                if ([IO.File]::GetAttributes($file) -band [IO.FileAttributes]::ReparsePoint) { throw 'Indirect backup.' }
                $hashes[$db]=(Get-FileHash -LiteralPath $file).Hash
                if ($q.Action -ceq 'RestoreSql' -and $hashes[$db] -cne $p.Hashes.$db) { throw 'Changed SQL backup.' }
                $null=Invoke-BackupSql "RESTORE VERIFYONLY FROM DISK=N'$file' WITH CHECKSUM"
            }
            if ($q.Action -ceq 'RestoreSql') {
                # ALL backup files verified against the operator record before the first write.
                foreach ($db in $dbs) {
                    $file=Join-Path $base "HPC10-$run-$backup-$db.bak"
                    if ((Invoke-BackupSql "SELECT COUNT(*) FROM sys.dm_exec_sessions WHERE is_user_process=1 AND database_id=DB_ID(N'$db')") -ne 0) {
                        throw 'Unexpected live HPC database session.'
                    }
                    $null=Invoke-BackupSql "RESTORE DATABASE [$db] FROM DISK=N'$file' WITH REPLACE,RECOVERY,CHECKSUM"
                }
            }
            return @{Hashes=$hashes;OnlineDatabases=Invoke-BackupSql $countSql;BackupToken=$backup}
        }
        Slow {
            if ((Get-Service CcmExec).Status -ne 'Running') { throw 'Unexpected MCM client state.' }
            Stop-Service CcmExec
            return @{Stopped=Wait-ServiceState CcmExec Stopped}
        }
        ResumeClient {
            $stopped=(Get-Service CcmExec).Status -eq 'Stopped'
            Start-Service CcmExec
            return @{WasStopped=$stopped;Up=Wait-ServiceState CcmExec Running}
        }
        {$_ -cin 'Assign','VerifyAssignment'} {
            . "$src\sccm\ConfigMgr\Rollout.ps1"
            $env:SMS_ADMIN_UI_PATH=[Environment]::GetEnvironmentVariable('SMS_ADMIN_UI_PATH','Machine')
            $site=Read-HpcJson "$root\Site.json"
            if ($site.SiteCode -cne 'H08' -or $site.Provider -ine 'CM01.hpc.test' -or
                (Get-HpcDigest "$root\Site.json") -ine $a.Hashes.Site) { throw 'Changed trial site.' }
            $pkg=(Read-HpcJson "$root\PublishR2.json").Operations
            $release=Read-HpcJson "$root\ReleaseR2.json"
            if ($pkg.Revision -cne $release.Operations.Revision) { throw 'Wrong trial revision.' }
            Connect-HpcSite $site
            Push-Location 'H08:\'
            try {
                $null=Test-HpcDistribution $site $pkg
                Assert-HpcTarget $site CN02
                $path="$root\State\Trial-$token.json"
                if ($q.Action -ceq 'Assign') {
                    if ([IO.File]::Exists($path)) { throw 'Never reissue a pending assignment.' }
                    $step=[pscustomobject]@{Kind='Script';Name='Install tools';PackageId=$pkg.Id
                        ScriptName='Install-Tools.ps1';Arguments="-Revision $($pkg.Revision)"}
                    $seq=New-HpcSequence $site "Recovery-$token" @($step)
                    Write-HpcOnce $path @{Sequence=$seq;Revision=$pkg.Revision;Process=$PID;Nonce=$q.Nonce}
                    Start-HpcAssignment $site CN02 $seq ([datetimeoffset]::FromUnixTimeSeconds($q.Deadline).UtcDateTime)
                    # End this controller process after submission, BEFORE saving the deployment ID.
                    return @{Sequence=$seq;Nonce=$q.Nonce}
                }
                $intent=Read-HpcJson $path
                if ($intent.Sequence -cne $p.Sequence -or $intent.Nonce -cne $p.Nonce -or $intent.Revision -cne $pkg.Revision) {
                    throw 'Unbound pending assignment.'
                }
                $ad=Get-HpcAssignment $site CN02 $intent.Sequence
                $end=[datetimeoffset]::FromUnixTimeSeconds($q.Deadline).UtcDateTime
                Wait-HpcAssignment $site $pkg CN02 $intent.Sequence $ad $end -RequestPolicy
                $ads=@(Get-HpcSiteRow $site SMS_Advertisement "PackageID='$($intent.Sequence)'")
                return @{Assignments=$ads.Count;Interrupted=($intent.Nonce -cne $q.Nonce -and $intent.Process -ne $PID)
                    Verified=(Test-HpcAssignment $site CN02 $intent.Sequence $ad);Deployment=$ad}
            } finally { Pop-Location }
        }
        ClientProbe {
            # Same signed UserCheck kit and protected credentials as 10C/D.
            # A fresh nonce avoids accidentally reading an earlier accepted job.
            $role=if ($p.Deny) { 'Denied' } else { 'Submit' }
            $account=if ($p.Deny) { 'HPCLAB\hpcdenied' } else { 'HPCLAB\hpcsubmit' }
            $cred=Import-Clixml -LiteralPath "$root\Private\$role.xml"
            if ($cred.UserName -ine $account) { throw 'Wrong trial identity.' }
            $cfg=Read-TrialData "$root\ClientApproval.json"
            if ($cfg.RunId -cne $run -or $cfg.KitSha256 -notmatch '^[a-f0-9]{64}\z' -or
                $cfg.ProfileSha256 -notmatch '^[a-f0-9]{64}\z') { throw 'Invalid client approval.' }
            $folder="$root\Trial-$token"
            if (Test-Path -LiteralPath $folder) { throw 'Prior client probe.' }
            $acl=[Security.AccessControl.DirectorySecurity]::new()
            $acl.SetAccessRuleProtection($true,$false)
            $sid=[Security.Principal.SecurityIdentifier]::new('S-1-5-18')
            $acl.SetOwner($sid)
            $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($sid,'FullControl','ContainerInherit,ObjectInherit','None','Allow'))
            $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($account,'ReadAndExecute','ContainerInherit,ObjectInherit','None','Allow'))
            $null=[IO.Directory]::CreateDirectory($folder,$acl)
            $file="$folder\Result.json"
            [IO.File]::Open($file,'CreateNew','Write','None').Dispose()
            $fAcl=Get-Acl -LiteralPath $file
            $fAcl.SetAccessRule([Security.AccessControl.FileSystemAccessRule]::new($account,'Write','Allow'))
            Set-Acl -LiteralPath $file -AclObject $fAcl
            $name="Hpc10-Trial-$token"
            $registered=$false
            Add-Type -AssemblyName System.Security
            $clear=[Text.Encoding]::Unicode.GetBytes($cred.GetNetworkCredential().Password)
            try {
                [IO.File]::WriteAllBytes("$folder\Ticket",[Security.Cryptography.ProtectedData]::Protect($clear,$null,'LocalMachine'))
                $code=@'
$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Security
$bytes=[Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes('FOLDER\Ticket'),$null,'LocalMachine')
try {
    $password=ConvertTo-SecureString ([Text.Encoding]::Unicode.GetString($bytes)) -AsPlainText -Force
    $cred=[pscredential]::new('ACCOUNT',$password)
    $probe=@{KitSha256='KIT';ProfileSha256='PROFILE';Account='ACCOUNT';Credential=$cred;Token='TOKEN'}
    $result=& 'ROOT\UserCheck\Client\Test-ClientAccess.ps1' @probe OPTIONS
    [IO.File]::WriteAllText('FOLDER\Result.json',($result|ConvertTo-Json -Compress -Depth 6))
} finally { [array]::Clear($bytes,0,$bytes.Length);$password.Dispose() }
'@
                $flags=if ($p.Deny) { '-Mode ExpectDenied' } else { '-Mode Submit -Scenario Automatic -Computes CN01,CN02' }
                $code=$code.Replace('FOLDER',$folder).Replace('ACCOUNT',$account).Replace('ROOT',$root).Replace('TOKEN',$token)
                $code=$code.Replace('KIT',$cfg.KitSha256).Replace('PROFILE',$cfg.ProfileSha256).Replace('OPTIONS',$flags)
                $argsTask='-NoLogo -NoProfile -NonInteractive -ExecutionPolicy AllSigned -Command "'+$code+'"'
                $task=New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument $argsTask
                $settings=New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
                $null=Register-ScheduledTask -TaskName $name -Action $task -Settings $settings -RunLevel Limited -User $account -Password $cred.GetNetworkCredential().Password
                $registered=$true
                Start-ScheduledTask -TaskName $name
                $until=[datetime]::UtcNow.AddMinutes(11)
                do {
                    Start-Sleep -Seconds 3
                    if ((Get-ScheduledTask -TaskName $name).State -ne 'Ready') { continue }
                    $info=Get-ScheduledTaskInfo -TaskName $name
                    if ($info.LastRunTime.Year -le 2000) { continue }
                    if ($info.LastTaskResult -ne 0) { throw 'Client trial failed.' }
                    $reply=Read-TrialData $file
                    if ($reply.Name -cne "HpcClient-$token" -or $reply.Head -ine 'HN01') { throw 'Wrong client task.' }
                    if ($p.Deny) {
                        return @{AccessDenied=($reply.Account -ieq $account -and $reply.Outcome -ceq 'DeniedPendingHeadReview' -and
                            $reply.SchedulerCode -in -2147220981,-2147220967);Code=$reply.SchedulerCode}
                    }
                    return @{JobId=$reply.JobId;Finished=($reply.State -ceq 'Finished')}
                } while ([datetime]::UtcNow -lt $until -and [datetimeoffset]::UtcNow.ToUnixTimeSeconds()+10 -lt $q.Deadline)
                throw 'No client trial result.'
            } finally {
                [array]::Clear($clear,0,$clear.Length)
                $cred.Password.Dispose()
                [IO.File]::Delete("$folder\Ticket")
                if ($registered) { Unregister-ScheduledTask -TaskName $name -Confirm:$false }
            }
        }
        {$_ -cin 'ReadQueue','CheckCluster'} {
            $bin=Join-Path ([Environment]::GetEnvironmentVariable('CCP_HOME','Machine')) 'Bin\ccppsh.dll'
            Import-Module $bin -Global
            if ($q.Action -ceq 'CheckCluster') {
                $until=[datetime]::UtcNow.AddMinutes(4)
                do {
                    $rows=@(Get-HpcClusterRegistry -Scheduler HN01 | Where-Object Name -eq SSLThumbprint)
                    if ($rows.Count -ne 1 -or $rows[0].Value -ine $p.Pin) { throw 'Cluster binding drift.' }
                    $online=@(Get-HpcNode -Scheduler HN01 | Where-Object NodeState -eq Online)
                    $healthy=(($online | ForEach-Object NetBiosName | Sort-Object) -join ',') -ieq 'CN01,CN02'
                    if ($healthy) { break }
                    Start-Sleep -Seconds 10
                } while ([datetime]::UtcNow -lt $until -and [datetimeoffset]::UtcNow.ToUnixTimeSeconds()+30 -lt $q.Deadline)
                return @{Healthy=$healthy}
            }
            . "$root\UserCheck\Client\Access.ps1"
            $profileData=Read-TrialData "$root\UserCheck\Client.json"
            if ($profileData.Head -ine 'HN01') { throw 'Wrong scheduler.' }
            if ($p.Deny) {
                $jobs=@(Get-HpcClientOwnedJobs $profileData 'HPCLAB\hpcdenied' "HpcClient-$token")
                return @{SchedulerJobs=$jobs.Count}
            }
            $report=Get-HpcClientJobReport -Profile $profileData -Account 'HPCLAB\hpcsubmit' -Token $token `
                -Scenario Automatic -Computes CN01,CN02 -ExpectedId $p.JobId
            return @{JobVerified=($report.JobId -eq $p.JobId -and $report.State -ceq 'Finished' -and $report.Tasks.Count -eq 1)}
        }
        {$_ -cin 'BeginRotation','CompleteRotation','ReturnToE'} {
            # Use only the normal signed command path for the real D/E switch.
            . "$src\sccm\ConfigMgr\Rollout.ps1"
            $cluster=Read-HpcJson "$root\Cluster.json"
            $r=Read-HpcJson "$root\ReleaseR2.json"
            $plans="$root\Plans"
            $direction=if ($q.Action -ceq 'ReturnToE') { 'Rotate' } else { 'Rollback' }
            $refPath="$plans\trial-$token-$direction.ref"
            if ($q.Action -cne 'CompleteRotation') {
                $program=@'
$ErrorActionPreference='Stop'
$root='ROOT'
. 'C:\Program Files\Hpc08Agent\sccm\Management\Orders.ps1'
$a=Read-HpcJson "$root\Approved.json"
$r=Read-HpcJson "$root\ReleaseR2.json"
$c=Read-HpcJson "$root\Cluster.json"
foreach ($number in 9,11) {
    $ref=Read-HpcJson "$root\Plans\$number.ref"
    if ($ref.Id -cnotmatch '^[0-9a-f]{32}\z') { throw 'Invalid plan id.' }
    $accepted=Read-HpcJson "$root\State\$($ref.Id)\accepted.json"
    if (!$accepted.Complete -or $accepted.Hash -cne $ref.Hash -or $accepted.Mode -cne 'Stage') { throw 'Invalid stage.' }
    if ($number -eq 9) { $d=$accepted.Generation } else { $e=$accepted.Generation }
}
if ($d.LeafSha256 -ine $a.DLeaf -or $e.LeafSha256 -ine $a.ELeaf -or $e.Thumbprint -ine $a.EThumbprint) { throw 'Wrong generations.' }
$order=@{Cluster=$c;Release=$r;Mode='DIRECTION';Directory="$root\Plans";RecipientDirectory="$root\Devices";Hours=2
    Signer=Get-Item "Cert:\CurrentUser\My\$($a.OrderSigner)"
    SetupCredential=Import-Clixml "$root\Setup.xml";JobCredential=Import-Clixml "$root\Job.xml"}
if ($order.Mode -ceq 'Rollback') { $order.Generation=$d;$order.Previous=$e }
else { $order.Generation=$e;$order.Previous=$d }
$out=New-HpcOrders @order
$plan=Read-HpcJson $out.PlanPath
if ($plan.Expires -gt $a.Expires) { throw 'Plan exceeds lease.' }
Write-HpcOnce 'REFPATH' @{Id=$plan.Id;Hash=$out.PlanSha256}
'@
                $program=$program.Replace('ROOT',$root).Replace('DIRECTION',$direction).Replace('REFPATH',$refPath)
                $null=& 'C:\Program Files\PowerShell\7\pwsh.exe' -NoProfile -NonInteractive -EncodedCommand ([Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($program)))
                if ($LASTEXITCODE -ne 0) { throw 'Recovery signing failed.' }
            }
            $ref=Read-HpcJson $refPath
            if ($ref.Id -cnotmatch '^[0-9a-f]{32}\z') { throw 'Wrong trial plan.' }
            $argsPlan=@{Cluster=$cluster;Release=$r;PlanPath="$plans\$($ref.Id).json";PlanSha256=$ref.Hash;JournalRoot="$root\State"}
            $plan=Read-HpcApprovedPlan $cluster $r $argsPlan.PlanPath $ref.Hash
            if ($plan.Mode -cne $direction -or $plan.Steps[7].Node -cne 'CN01' -or $plan.Steps[7].Action -cne 'Switch') {
                throw 'Unexpected interruption point.'
            }
            $argsPlan.Through=if ($q.Action -ceq 'BeginRotation') { 8 } else { $plan.Steps.Count }
            $budget=[math]::Floor(($q.Deadline-[datetimeoffset]::UtcNow.ToUnixTimeSeconds())/60)
            if ($budget -lt 2) { throw 'Insufficient time to dispatch signed operations.' }
            $result=Invoke-HpcOperations @argsPlan -TimeoutMinutes $budget
            return @{Plan=$result.Plan;Confirmed=$result.Confirmed;Complete=$result.Complete;Pin=$result.Generation.Thumbprint}
        }
        default { throw 'Unknown trial command.' }
    }
}

function Confirm-FixtureState($Approval,[switch]$Backup) {
    $result=@{}
    foreach ($node in 'HN01','CN01','CN02') {
        $op=if ($Backup) { 'SaveConfig' } else { 'Health' }
        $info=Invoke-FixtureGuest $op $node $Approval
        if ($info.Pin -ine $Approval.Pin -or $info.Cluster -ine $Approval.Cluster -or
            $info.Build -cne '6.3.8364.0' -or ($node -ceq 'HN01' -and $info.Databases -ne 7) -or
            $info.Revision -cnotmatch '^[0-9a-f]{64}\z' -or ($Backup -and $info.Registry -notmatch '^[a-f0-9]{64}\z')) {
            throw "Recovery health check failed for $node."
        }
        $result[$node]=$info
    }
    if ($result.HN01.Revision -cne $result.CN01.Revision -or $result.HN01.Revision -cne $result.CN02.Revision) {
        throw 'Mixed tool revisions.'
    }
    $cluster=Invoke-FixtureGuest CheckCluster HN01 $Approval
    if ($cluster.Healthy -isnot [bool] -or !$cluster.Healthy) { throw 'Cluster is not online.' }
    $result
}

function Save-FixtureState($Approval,[switch]$Database) {
    $copy=Confirm-FixtureState $Approval -Backup
    $copy.Client=Invoke-FixtureGuest SaveClient CL01
    if ($Database) {
        $stage=@{Stage='Backup'}
        try {
            $head=Invoke-FixtureGuest PauseWrites HN01 $stage
            if ($head.Paused -isnot [bool] -or !$head.Paused) { throw 'Cannot quiesce head.' }
            $copy.Sql=Invoke-FixtureGuest SaveSql SQL01
            if ($copy.Sql.OnlineDatabases -ne 7 -or $copy.Sql.Hashes.Count -ne 7 -or
                $copy.Sql.BackupToken -cne $script:F.Token) { throw 'Incomplete SQL backup.' }
        } finally {
            $resume=Invoke-FixtureGuest ResumeWrites HN01 $stage
            if ($resume.Resumed -isnot [bool] -or !$resume.Resumed) { throw 'Head did not resume.' }
        }
        $null=Confirm-FixtureState $Approval
    }
    $copy
}

function Test-FixtureJob([switch]$Deny) {
    $client=Invoke-FixtureGuest ClientProbe CL01 @{Deny=$Deny.IsPresent}
    if ($Deny) {
        $head=Invoke-FixtureGuest ReadQueue HN01 @{Deny=$true}
        return @{AccessDenied=$client.AccessDenied;SchedulerJobs=$head.SchedulerJobs}
    }
    if ($client.JobId -lt 1 -or $client.Finished -isnot [bool] -or !$client.Finished) { throw 'Missing completed recovery job.' }
    $head=Invoke-FixtureGuest ReadQueue HN01 @{Deny=$false;JobId=$client.JobId}
    if ($head.JobVerified -isnot [bool] -or !$head.JobVerified) { throw 'Recovery job was not independently confirmed.' }
    $head.JobVerified
}

function Invoke-FixtureTrial($Name,$Approval) {
    switch -CaseSensitive ($Name) {
        BadPfx { return Invoke-FixtureGuest BadPfx OPS01 }
        {$_ -cin 'WrongSan','NoKey','Tampered'} { return Invoke-FixtureGuest $Name CN01 $Approval }
        Revoked {
            $probe=Invoke-FixtureGuest ReadProbe CA01
            if ($probe.Der -isnot [string] -or $probe.Der -cnotmatch '^[A-Za-z0-9+/]{128,3000}={0,2}\z') { throw 'Invalid revocation probe.' }
            return Invoke-FixtureGuest Revoked CL01 @{Der=$probe.Der}
        }
        Unauthorized { return Test-FixtureJob -Deny }
        {$_ -cin 'SlowClient','Controller'} {
            $slow=$Name -ceq 'SlowClient'
            try {
                if ($slow) {
                    $pause=Invoke-FixtureGuest Slow CN02
                    if ($pause.Stopped -isnot [bool] -or !$pause.Stopped) { throw 'No controlled delay.' }
                }
                $intent=Invoke-FixtureGuest Assign OPS01
                if ($intent.Sequence -cnotmatch '^H08[A-Z0-9]{5}\z' -or $intent.Nonce -cnotmatch '^[a-f0-9]{32}\z') { throw 'Wrong sequence.' }
            } finally {
                if ($slow) {
                    $resume=Invoke-FixtureGuest ResumeClient CN02
                    if ($resume.Up -isnot [bool] -or !$resume.Up) { throw 'MCM service did not recover.' }
                }
            }
            $status=Invoke-FixtureGuest VerifyAssignment OPS01 @{Sequence=$intent.Sequence;Nonce=$intent.Nonce}
            $answer=@{Assignments=$status.Assignments;Verified=$status.Verified}
            if ($slow) { $answer.Delayed=$resume.WasStopped } else { $answer.Interrupted=$status.Interrupted }
            return $answer
        }
        Rotation {
            $prefix=Invoke-FixtureGuest BeginRotation OPS01
            if ($prefix.Complete -isnot [bool] -or $prefix.Complete -or $prefix.Confirmed -ne 8 -or $prefix.Pin -ieq $Approval.Pin) {
                throw 'Expected interruption after the first compute switch.'
            }
            $done=Invoke-FixtureGuest CompleteRotation OPS01
            if ($done.Plan -cne $prefix.Plan -or $done.Pin -ine $prefix.Pin -or !$done.Complete) { throw 'Rollback journal mismatch.' }
            $final=Invoke-FixtureGuest ReturnToE OPS01
            if (!$final.Complete -or $final.Pin -ine $Approval.Pin -or $final.Plan -ceq $done.Plan) { throw 'Final E not restored.' }
            $members=Confirm-FixtureState $Approval
            return @{Interrupted=(!$prefix.Complete -and $done.Complete);MatchingBindings=$members.Count;Healthy=$final.Complete}
        }
        DamagedSetup { return Invoke-FixtureGuest DamagedSetup CN02 $Approval }
        {$_ -cin 'HeadDown','SqlDown'} {
            $target=if ($Name -ceq 'HeadDown') { 'HN01' } else { 'SQL01' }
            $outcome=Invoke-FixtureGuest $Name $target @{Stage='Outage'}
            $null=Confirm-FixtureState $Approval
            $outcome.JobVerified=Test-FixtureJob
            return $outcome
        }
        default { throw 'Unknown trial.' }
    }
}

# Re-read the operator's own immutable phase copy. The pending request alone
# cannot authorize writes to SQL or the running cluster.
function Confirm-FixtureAcceptance($Lab) {
    $f=$script:F
    $path=$f.Accepted
    $s=Read-OperatorJson "$path/Summary.json"
    if ($s.Phase -cne '10D' -or $s.RunId -cne $f.Run -or $s.Binding -cne (Get-McmDomainBinding $Lab $f.Run) -or
        $s.StationApproval -cnotmatch '^[a-f0-9]{64}\z' -or $s.LabRoot -notmatch '^[a-f0-9]{64}\z' -or
        $s.Plans.Count -ne 13 -or $s.Jobs.Count -ne 65 -or $s.ClientTasks -ne 172 -or $s.ClientGenerations -cne 'BCDE') {
        throw 'Missing regular acceptance for this lab.'
    }
    foreach ($item in $s.Plans) {
        if ($item.Id -isnot [string] -or $item.Id -cnotmatch '^[a-f0-9]{32}\z') { throw 'Unsafe phase plan reference.' }
    }
    . "$($f.Source)/run10/Checkpoint.ps1"
    . "$($f.Source)/run10/Schedule.ps1"
    $options=@{ClusterPath="$path/Cluster.json";ReleasePath="$path/Release.json";JournalRoot="$path/State"
        PlanPaths=[string[]]@($s.Plans | ForEach-Object { "$path/Plans/$($_.Id).json" })
        PlanSha256=[string[]]@($s.Plans | ForEach-Object { $_.Hash });Extended=$true}
    $check=& "$($f.Source)/sccm/tests/Confirm-Run10.ps1" @options
    $ctx=@{Jobs=[Collections.Generic.HashSet[int]]::new([int[]]$s.Jobs);Leaves=@{};Manifest=@{runId=$f.Run}}
    foreach ($rule in Get-Run10Schedule) {
        if ($rule.Source) { $ctx.Leaves[$rule.Target]=$s.Plans[$rule.Number-1].Leaf }
    }
    Assert-Run10JobSet $ctx $check $path
    $f.Station=$s.StationApproval
    $f.RootSha256=$s.LabRoot
    $approved=Invoke-FixtureGuest Approval OPS01
    if ($approved.Pin -ine $s.Plans[12].Thumbprint -or $approved.Leaf -ine $ctx.Leaves.E -or
        $approved.Cluster -ine $s.Cluster) { throw 'Station does not match the archived 10D state.' }
    $approved
}

function Invoke-FixtureStep($RunId,$Name,$Token,[long]$Deadline) {
    $f=$script:F
    $started=[datetimeoffset]::UtcNow.ToUnixTimeSeconds()
    $operations=@('Baseline','Packages','Restored','Validated')+$script:Trials
    if (!$f -or $RunId -isnot [string] -or $RunId -cne $f.Run -or $Name -isnot [string] -or $Name -cnotin $operations -or
        $Token -isnot [string] -or $Token -cnotmatch '^[a-f0-9]{32}\z' -or $Token -ceq $RunId -or
        $Deadline -gt $f.End -or $Deadline -lt $started+180 -or $Deadline -gt $started+5400) { throw 'Invalid trial or deadline.' }
    . "$($f.Source)/mcm/agent/sandbox/Sandbox.ps1"
    . "$($f.Source)/mcm/common/Plan.ps1"
    $folder=$f.Folder
    $file="$folder/$Name.json"
    $lock=Enter-LocalHpcLock $folder
    try {
        $index=[array]::IndexOf($operations,$Name)
        if ($index -gt 0 -and ![IO.File]::Exists("$folder/$($operations[$index-1]).json")) { throw 'Missing predecessor.' }
        if ([IO.File]::Exists($file) -or [IO.File]::Exists("$folder/$Name.pending") -or
            [IO.File]::Exists("$folder/$Token.used")) { throw 'Reconcile existing trial before any retry.' }
        Assert-OperatorPrivate $f.Inventory
        if ((Get-Item -LiteralPath $f.Inventory).Length -gt 1MB) { throw 'Oversized inventory.' }
        $tf=Read-OperatorJson $f.Inventory
        $lab=$tf.lab.value
        $inventory=$lab | ConvertTo-Json -Compress -Depth 6 | ConvertFrom-Json
        Assert-McmInventory $inventory -Run10
        if ($lab.lab_id -cne $f.Lab -or $lab.subscription_id -ine $f.Subscription -or
            $tf.credentials.sensitive -isnot [bool] -or !$tf.credentials.sensitive) { throw 'Wrong lab inventory.' }
        if ($index) {
            $baseline=Read-OperatorJson "$folder/Baseline.json"
            foreach ($node in $baseline.Vms.Keys) {
                if ($baseline.Vms[$node] -ine $lab.vm_ids[$node]) { throw 'Replaced machine.' }
            }
            $f.Station=$baseline.Observed.Station
            $f.RootSha256=$baseline.Observed.RootSha256
            $approval=$baseline.Observed.Approval
        }
        $f.Deadline=$Deadline;$f.Token=$Token;$f.Creds=$tf.credentials.value;$f.Vms=$lab.vm_ids;$f.Trace=@()
        Write-LocalHpcFile "$folder/$Name.pending" $Token
        Write-LocalHpcFile "$folder/$Token.used" $Name
        $observed=switch -CaseSensitive ($Name) {
            Baseline {
                $approval=Confirm-FixtureAcceptance $inventory
                if ($approval.Pin -notmatch '^[a-f0-9]{40}\z' -or $approval.Leaf -notmatch '^[a-f0-9]{64}\z' -or
                    $approval.Cluster -notmatch '^[a-f0-9]{64}\z') { throw 'Invalid station baseline.' }
                @{Approval=$approval;State=Save-FixtureState $approval -Database;Station=$f.Station;RootSha256=$f.RootSha256}
            }
            Packages {
                $save=Save-FixtureState $approval -Database
                if ($save.HN01.Revision -ceq $baseline.Observed.State.HN01.Revision) { throw 'No actual operations update.' }
                $save
            }
            Restored {
                $data=(Read-OperatorJson "$folder/Packages.json").Observed.Sql
                $restore=Invoke-FixtureGuest RestoreSql SQL01 @{BackupToken=$data.BackupToken;Hashes=$data.Hashes}
                if ($restore.OnlineDatabases -ne 7 -or $restore.BackupToken -cne $data.BackupToken) { throw 'Unconfirmed SQL restore.' }
                $restore
            }
            Validated {
                $saved=(Read-OperatorJson "$folder/Packages.json").Observed
                $after=Confirm-FixtureState $approval
                $client=Invoke-FixtureGuest SaveClient CL01
                if ($after.HN01.Revision -cne $saved.HN01.Revision -or $client.Profile -cne $saved.Client.Profile -or
                    $client.Kit -cne $saved.Client.Kit) { throw 'Different release after restore.' }
                @{Members=$after;JobVerified=Test-FixtureJob}
            }
            default {
                if ($Name -cin 'Controller','SlowClient','Rotation','DamagedSetup','HeadDown','SqlDown') {
                    $backup=Save-FixtureState $approval -Database:($Name -cin 'Rotation','HeadDown','SqlDown')
                    Write-LocalHpcFile "$folder/$Name.backup.json" ($backup | ConvertTo-Json -Compress -Depth 7)
                }
                Invoke-FixtureTrial $Name $approval
            }
        }
        $ended=[datetimeoffset]::UtcNow.ToUnixTimeSeconds()
        if ($observed -isnot [Collections.IDictionary] -or $ended -gt $Deadline -or !$f.Trace.Count) { throw 'Missing recovery observation.' }
        if ($Name -cin $script:Trials) {
            . "$($f.Source)/run10/TrialEvidence.ps1"
            $expected=Get-Run10Observation $Name
            if ($observed.Count -ne $expected.Count) { throw 'Unexpected observation fields.' }
            foreach ($key in $expected.Keys) {
                if (($observed[$key] | ConvertTo-Json -Compress) -cne ($expected[$key] | ConvertTo-Json -Compress)) {
                    throw "Unconfirmed observation $Name/$key."
                }
            }
        }
        $entry=@{RunId=$RunId;Name=$Name;Token=$Token;FixtureId=$f.Id;Started=$started;Ended=$ended
            Isolated=$true;Observed=$observed;Trace=$f.Trace;Vms=$f.Vms}
        Write-LocalHpcFile $file ($entry|ConvertTo-Json -Compress -Depth 8)
        [IO.File]::Delete("$folder/$Name.pending")
        if ($Name -cin $script:Trials) { return $file }
        return $true
    } finally { $f.Creds=$null;$tf=$null;$lock.Dispose() }
}

function SaveRun10Baseline($RunId,$Deadline) { Invoke-FixtureStep $RunId Baseline ([guid]::NewGuid().ToString('N')) $Deadline }
function SaveRun10Packages($RunId,$Deadline) { Invoke-FixtureStep $RunId Packages ([guid]::NewGuid().ToString('N')) $Deadline }
function RestoreRun10Packages($RunId,$Deadline) { Invoke-FixtureStep $RunId Restored ([guid]::NewGuid().ToString('N')) $Deadline }
function TestRun10Baseline($RunId,$Deadline) { Invoke-FixtureStep $RunId Validated ([guid]::NewGuid().ToString('N')) $Deadline }
function InvokeRun10Fixture($RunId,$Name,$Token,$Deadline) {
    if ($Name -isnot [string] -or $Name -cnotin $script:Trials) { throw 'Unknown trial.' }
    Invoke-FixtureStep $RunId $Name $Token $Deadline
}
Export-ModuleMember -Function TestRun10Fixtures,SaveRun10Baseline,SaveRun10Packages,RestoreRun10Packages,TestRun10Baseline,InvokeRun10Fixture
