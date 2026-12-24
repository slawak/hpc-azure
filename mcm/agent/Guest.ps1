# Windows PowerShell 5.1. Inlined by Remote.ps1. No generic command, URL or
# destination path is exposed to the launcher. Only the two site hosts get media.
function Set-McmPrivateFolder([string]$Path) {
    $admins=[Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
    $acl=[Security.AccessControl.DirectorySecurity]::new()
    $acl.SetAccessRuleProtection($true,$false)
    $acl.SetOwner($admins)
    foreach ($sid in @($admins,[Security.Principal.SecurityIdentifier]::new('S-1-5-18'))) {
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            $sid,'FullControl','ContainerInherit,ObjectInherit','None','Allow'))
    }
    if (!(Test-Path -LiteralPath $Path)) { $null=[IO.Directory]::CreateDirectory($Path,$acl) }
    $item=Get-Item -LiteralPath $Path -Force
    $sections=[Security.AccessControl.AccessControlSections]'Access,Owner'
    if (!$item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        (Get-Acl -LiteralPath $Path).GetSecurityDescriptorSddlForm($sections) -cne $acl.GetSecurityDescriptorSddlForm($sections)) {
        throw 'Unexpected staging ACL.'
    }
}

function Write-McmPinnedBytes([string]$Path,[byte[]]$Bytes) {
    if (Test-Path -LiteralPath $Path) {
        $existing=Get-Item -LiteralPath $Path -Force
        if (($existing.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $existing.Length -ne $Bytes.Length -or
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($Path)) -cne [Convert]::ToBase64String($Bytes)) {
            throw 'Unexpected existing content.'
        }
        return
    }
    $stream=[IO.File]::Open($Path,'CreateNew','Write','None')
    try { $stream.Write($Bytes,0,$Bytes.Length) } finally { $stream.Dispose() }
}

function Test-McmSupportPath([string]$Node,[string]$Name,[switch]$Run10) {
    if ($Node -ceq 'CA01') {
        return $Run10 -and $Name -cin 'run10/LabCaEngine.ps1','src/guest/RequestPolicy.ps1'
    }
    if ($Run10 -and $Node -cin 'CL01','HN01','CN01','CN02' -and
        $Name -cin 'sccm/Operations/Envelope.ps1','sccm/Operations/Certificate.ps1') { return $true }
    if ($Name -cmatch '\Amcm/(site|agent/site|common|orchestration|pki|agent/rollout)/[a-zA-Z0-9.-]+\.ps1\z') {
        return $true
    }
    if ($Run10 -and $Node -ceq 'CM01') {
        return $Name -cin 'run10/PrepareShares.ps1','sccm/Common.ps1','sccm/ConfigMgr/Initialize-Exchange.ps1'
    }
    if ($Run10 -and $Node -cin 'CL01','HN01') { return $Name -ceq 'run10/PrepareClient.ps1' }
    return $Node -ceq 'OPS01' -and (
        $Name -cin 'run10/Station.ps1','run10/Schedule.ps1','run10/Archive.ps1','run10/PrepareStation.ps1',
            'run10/Client.ps1','run10/ClientTransport.ps1','run10/LabEnrollment.ps1' -or
        $Name -cmatch '\Asccm/((Client|ConfigMgr|Management|Operations|Setup)/)?[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)?\.ps1\z')
}

function Install-McmSupport($Request) {
    $base='C:\Program Files\Hpc08Agent'
    Set-McmPrivateFolder $base
    Set-McmPrivateFolder 'C:\Hpc08Media'
    Write-McmPinnedBytes "$base\run.txt" ([Text.Encoding]::ASCII.GetBytes($Request.RunId))
    $run10=$Request.Payload.PSObject.Properties['Run10'] -and $Request.Payload.Run10 -is [bool] -and $Request.Payload.Run10
    foreach ($entry in $Request.Payload.Files.PSObject.Properties) {
        if (!(Test-McmSupportPath $Request.Node $entry.Name -Run10:$run10)) {
            throw 'Unexpected staging path.'
        }
        $dest = Join-Path $base $entry.Name
        $null=[IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dest))
        Write-McmPinnedBytes $dest ([Convert]::FromBase64String($entry.Value))
    }
    if ($Request.Node -ceq 'CA01') {
        if (!$run10) { throw 'CA transport is restricted to Run 10.' }
        $transport=Get-GuestTransport @{action='Transport';lab_id=$Request.LabId}
        return [pscustomobject]@{ready=$true;der=$transport.der}
    }
    Set-Service seclogon -StartupType Automatic
    Start-Service seclogon
    $answer=@{ready=$true}
    if ($Request.Node -in 'CM01','SQL01' -or ($run10 -and $Request.Node -in 'CL01','HN01','OPS01')) {
        $answer.der=(Get-GuestTransport @{action='Transport';lab_id=$Request.LabId}).der
    }
    [pscustomobject]$answer
}

function Save-McmArchive([string]$Uri,[string]$File,[string]$Hash) {
    if (!$Hash -or $Hash -notmatch '\A[a-f0-9]{64}\z') { throw 'Missing download digest.' }
    if (!(Test-Path -LiteralPath $File)) {
        $temp="$File.$([guid]::NewGuid().ToString('N')).tmp"
        $request=[Net.HttpWebRequest]::Create($Uri)
        $request.AllowAutoRedirect=$false
        $request.Timeout=120000
        $request.ReadWriteTimeout=120000
        $request.Proxy=$null
        try {
            $response=$request.GetResponse()
            try {
                if ([int]$response.StatusCode -ne 200 -or $response.ContentLength -le 0 -or
                    $response.ContentLength -gt 24GB) { throw 'Unexpected HTTP download.' }
                $fileStream=[IO.File]::Open($temp,'CreateNew','Write','None')
                try { $response.GetResponseStream().CopyTo($fileStream) } finally { $fileStream.Dispose() }
            } finally { $response.Dispose() }
            if ((Get-FileHash -LiteralPath $temp).Hash -ne $Hash) { throw 'Archive hash mismatch.' }
            [IO.File]::Move($temp,$File)
        } finally { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
    }
    if ((Get-Item -LiteralPath $File -Force).Attributes -band [IO.FileAttributes]::ReparsePoint -or
        (Get-FileHash -LiteralPath $File).Hash -ne $Hash) { throw 'Unapproved archive.' }
}

function Install-McmArchive($Request) {
    . 'C:\Program Files\Hpc08Agent\mcm\site\Site.Common.ps1'
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $data=Read-GuestEnvelope $Request.Payload.Envelope $Request.Payload.Recipient
    $name=$data.Name
    if ($data.Node -cne $env:COMPUTERNAME -or $data.RunId -cne $Request.RunId -or
        $name -cnotin 'Sql','SqlModule','Site','Prerequisites' -or
        ($name -eq 'SqlModule' -and $Request.Node -ne 'SQL01') -or
        ($name -in 'Site','Prerequisites' -and $Request.Node -ne 'CM01') -or
        $data.Uri -cnotmatch '\Ahttps://[a-z0-9]{3,24}\.blob\.core\.windows\.net/') { throw 'Foreign ZIP.' }
    $folder="C:\Hpc08Media\$name"
    $archive="$folder.zip"
    if (!(Test-Path -LiteralPath $folder)) {
        Save-McmArchive $data.Uri $archive $data.Sha256
        $temp="$folder.$([guid]::NewGuid().ToString('N'))"
        try {
            [IO.Compression.ZipFile]::ExtractToDirectory($archive,$temp)
            Assert-SiteMedia $temp $data.TreeSha256
            [IO.Directory]::Move($temp,$folder)
        } finally { if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force -Recurse } }
    }
    Assert-SiteMedia $folder $data.TreeSha256
    if ([IO.File]::Exists($archive)) { [IO.File]::Delete($archive) }
    [pscustomobject]@{ready=$true}
}

function Install-McmPublisher($Request) {
    $data=$Request.Payload
    $bytes=[Convert]::FromBase64String($data.PublicDer)
    $sha=[Security.Cryptography.SHA256]::Create()
    try { $pin=[BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','') } finally { $sha.Dispose() }
    $leaf=[Security.Cryptography.X509Certificates.X509Certificate2]::new($bytes)
    try {
        $eku=@($leaf.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.37' })
        if ($leaf.HasPrivateKey -or $pin -cne $data.Signer -or $leaf.NotAfter -le (Get-Date) -or
            $leaf.NotBefore -gt (Get-Date) -or $eku.Count -ne 1 -or
            ($eku[0].EnhancedKeyUsages.Value -join ',') -ne '1.3.6.1.5.5.7.3.3' -or
            @($leaf.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.19' -and $_.CertificateAuthority }).Count) {
            throw 'Expected an approved public code-signing leaf.'
        }
        $stores=@('TrustedPublisher')
        if ($data.TrustLabSigner -eq $true) {
            if ($leaf.Issuer -cne $leaf.Subject) { throw 'Lab trust requires the dedicated self-signed leaf.' }
            $stores=@('Root','TrustedPublisher')
        }
        foreach ($target in $stores) {
            if ($target -eq 'TrustedPublisher' -and !$leaf.Verify()) { throw 'Untrusted code signer chain.' }
            $store=[Security.Cryptography.X509Certificates.X509Store]::new($target,'LocalMachine')
            try { $store.Open('ReadWrite'); $store.Add($leaf) } finally { $store.Close() }
        }
        [pscustomobject]@{ready=$true;signer=$pin}
    } finally { $leaf.Dispose() }
}

function Publish-McmSource($Request) {
    . 'C:\Program Files\Hpc08Agent\mcm\common\Content.ps1'
    $path="C:\ProgramData\HpcMcm08\Source\$($Request.RunId)"
    $null=[IO.Directory]::CreateDirectory($path)
    foreach ($file in Get-McmFiles) {
        $destination=Join-Path $path $file
        $null=[IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destination))
        if ($file -eq 'media/v8364.zip') {
            Save-McmArchive 'https://download.microsoft.com/download/382cfed8-60e9-49d3-b98f-56e7d7da7dca/HPCPack2019Update3-Full-v8364.zip' $destination '30d5949c3994812d93aeff7dd518f5fb421e9baf1a375f0cdd901831b32fe04f'
        } else {
            if ($Request.Payload.LocalSigner) {
                if (!$Request.Payload.Signed) { throw 'Unsigned CM01 package.' }
                $bytes=[IO.File]::ReadAllBytes("C:\Hpc08Media\Signed-$($Request.RunId)\$file")
            } else { $bytes=[Convert]::FromBase64String($Request.Payload.Files.$file) }
            Write-McmPinnedBytes $destination $bytes
            if ($Request.Payload.Signed) {
                $sig=Get-AuthenticodeSignature -FilePath $destination
                if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Thumbprint -cne $Request.Payload.Thumbprint) {
                    throw 'Invalid package signature.'
                }
            }
        }
    }
    foreach ($file in 'Manifest.json','Plan.json') {
        Write-McmPinnedBytes (Join-Path $path $file) ([Convert]::FromBase64String($Request.Payload.Files.$file))
    }
    Test-McmContent -SourcePath $path -ExpectedRevision $Request.Payload.Revision
    [pscustomobject]@{ready=$true;Revision=$Request.Payload.Revision}
}

function Set-McmInbox($Request) {
    $phase=$Request.Payload.Phase
    if ($phase -cnotin 'Access','Probe','Issue') { throw 'Wrong delivery phase.' }
    foreach ($entry in $Request.Payload.Files.PSObject.Properties) {
        if ($entry.Name -cnotmatch '\A(HN01|CN01|CN02)/(access|probe|revoked|stage-v1|stage-v2)\.cms\.json\z') {
            throw 'Invalid delivery path.'
        }
        $dest=Join-Path "C:\ProgramData\HpcMcm08\Inbox\$phase" $entry.Name
        Write-McmPinnedBytes $dest ([Convert]::FromBase64String($entry.Value))
    }
    [pscustomobject]@{ready=$true}
}

# Only the fixed, public station arguments cross Run Command. Private
# material remains in the McmAdmin profile and protected station directory.
function Get-McmStationArguments($Request) {
    $data=$Request.Payload
    if ($Request.Node -cne 'OPS01' -or $Request.Identity -cne 'HPCLAB\McmAdmin' -or
        $Request.RunId -isnot [string] -or $Request.RunId -cnotmatch '\A[0-9a-f]{32}\z' -or
        $data.Action -isnot [string] -or $data.Action -cnotin 'Publish','Client','Issue','Dispatch','Update','Uninstall','Restore','VerifyRestore' -or
        $data.ApprovalSha256 -isnot [string] -or $data.ApprovalSha256 -cnotmatch '\A[0-9a-f]{64}\z') {
        throw 'Invalid station request.'
    }
    $options=@{RunId=$Request.RunId;Action=$data.Action;ApprovalSha256=$data.ApprovalSha256}
    if ($data.Action -in 'Issue','Dispatch') {
        if (($data.Number -isnot [int] -and $data.Number -isnot [long]) -or $data.Number -lt 1 -or $data.Number -gt 13) {
            throw 'Invalid station plan number.'
        }
        $options.Number=[int]$data.Number
    }
    if ($data.Action -eq 'Dispatch') {
        if ($data.PlanSha256 -isnot [string] -or $data.PlanSha256 -cnotmatch '\A[0-9a-f]{64}\z' -or
            ($data.Through -isnot [int] -and $data.Through -isnot [long]) -or $data.Through -lt 1 -or $data.Through -gt 30) {
            throw 'Invalid station dispatch.'
        }
        $options.PlanSha256=$data.PlanSha256
        $options.Through=[int]$data.Through
        if ($data.PSObject.Properties['ContinueStage']) {
            if ($data.ContinueStage -isnot [bool] -or !$data.ContinueStage -or $data.Number -ne 1 -or $data.Through -gt 3) {
                throw 'Invalid station stage continuation.'
            }
            $options.ContinueStage=$true
        }
    }
    foreach ($field in $data.PSObject.Properties.Name) {
        if ($field -ceq 'RunId' -or $field -cnotin $options.Keys) { throw 'Unexpected station argument.' }
    }
    $options
}

function Invoke-McmStation($Request) {
    $options=Get-McmStationArguments $Request
    $station='C:\Program Files\Hpc08Agent\run10\Station.ps1'
    if ($options.Action -ne 'Issue') { return & $station @options }
    # The issuer needs modern PKI APIs. Pass only validated hex and integer
    # arguments to a fixed script, without passing any credential on the CLI.
    $pwsh='C:\Program Files\PowerShell\7\pwsh.exe'
    $program = '& ''C:\Program Files\Hpc08Agent\run10\Station.ps1'' -Action Issue -RunId {0} -ApprovalSha256 {1} -Number {2} | ConvertTo-Json -Compress' -f
        $options.RunId,$options.ApprovalSha256,$options.Number
    $response = & $pwsh -NoLogo -NoProfile -NonInteractive -Command $program
    if ($LASTEXITCODE -ne 0 -or !$response -or $response -is [array]) { throw 'Station issuance failed.' }
    $response | ConvertFrom-Json
}

function Invoke-McmGuest($Request) {
    $principal=[Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if (!$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) -or
        ![Environment]::Is64BitProcess -or $Request.Node -cne $env:COMPUTERNAME -or
        $Request.RunId -cnotmatch '\A[0-9a-f]{32}\z' -or
        ($Request.Node -cnotin 'HN01','CN01','CN02','CM01','SQL01','CL01','OPS01' -and
            !($Request.Node -ceq 'CA01' -and $Request.Action -cin 'Run10Authority','Run10Tools','Bootstrap' -and $Request.Identity -ceq 'SYSTEM')) -or
        ($Request.Identity -eq 'SYSTEM' -and !$principal.Identity.IsSystem) -or
        ($Request.Identity -ne 'SYSTEM' -and $principal.Identity.Name -ine $Request.Identity)) {
        throw 'Wrong MCM bootstrap target or token.'
    }
    $root='C:\Program Files\Hpc08Agent\mcm'
    if ($Request.Action -eq 'Bootstrap') { return Install-McmSupport $Request }
    if ([IO.File]::ReadAllText('C:\Program Files\Hpc08Agent\run.txt') -cne $Request.RunId) { throw 'Wrong run.' }
    $env:SMS_ADMIN_UI_PATH=[Environment]::GetEnvironmentVariable('SMS_ADMIN_UI_PATH','Machine')
    switch ($Request.Action) {
        { $_ -cin 'Run10SqlInit','Run10SqlMedia' } { Invoke-Run10DatabaseGuest $Request }
        Run10Authority {
            if ($Request.Node -cne 'CA01') { throw 'Wrong lab authority.' }
            Invoke-Run10Authority $Request
        }
        Run10Trust { Invoke-Run10Trust $Request }
        Run10Enrollment { Invoke-Run10Enrollment $Request }
        Run10Tools { Install-Run10Tools $Request }
        Run10Signers { New-Run10Signers $Request }
        Run10Build { Start-Run10Build $Request }
        Run10Publisher { Install-Run10Publisher $Request }
        Run10Shares {
            if ($Request.Node -cne 'CM01' -or $Request.Identity -cne 'HPCLAB\McmAdmin') { throw 'Wrong share owner.' }
            . 'C:\Program Files\Hpc08Agent\run10\PrepareShares.ps1'
            Invoke-Run10Shares -RunId $Request.RunId -Action $Request.Payload.Action -ClusterSha256 $Request.Payload.ClusterSha256
        }
        Run10PrepareClient { Install-Run10Probes $Request }
        Run10Client { Invoke-Run10GuestClient $Request }
        Run10Archive {
            if ($Request.Node -cne 'OPS01' -or $Request.Identity -cne 'HPCLAB\McmAdmin') { throw 'Wrong station.' }
            . 'C:\Program Files\Hpc08Agent\sccm\ConfigMgr\Rollout.ps1'
            . 'C:\Program Files\Hpc08Agent\run10\Archive.ps1'
            Get-Run10ArchivePart "C:\Hpc10\$($Request.RunId)" $Request
        }
        Run10Station { Invoke-McmStation $Request }
        Boot { [pscustomobject]@{boot=(Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().Ticks.ToString()} }
        Media { Install-McmArchive $Request }
        Acquire { Install-McmOnlineMedia $Request }
        SignPackage { New-McmGuestSignature $Request }
        Publisher { Install-McmPublisher $Request }
        Package { Publish-McmSource $Request }
        StageInbox { Set-McmInbox $Request }
        { $_ -in 'Shares','ImportDrop','Rollout','Export','ReadResult' } {
            . "$root\agent\rollout\Rollout.ps1"
            Invoke-McmRolloutPhase $Request
        }
        default {
            . "$root\agent\site\Site.ps1"
            Invoke-McmSitePhase $Request
        }
    }
}
