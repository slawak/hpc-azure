#requires -Version 5.1
# Dot-source on OPS01 from the pinned Run 10 source directory.
. "$PSScriptRoot/../sccm/ConfigMgr/Client.ps1"
. "$PSScriptRoot/../sccm/Operations/Envelope.ps1"

function New-Run10Profiles($Policy,[string]$RunId,[long]$Now) {
    Set-StrictMode -Version Latest
    if ($RunId -cnotmatch '^[a-f0-9]{32}\z' -or $Policy.RunId -cne $RunId -or
        $Policy.ApproveRetireA -isnot [bool] -or !$Policy.ApproveRetireA -or
        ($Policy.Expires -isnot [int] -and $Policy.Expires -isnot [long]) -or
        $Policy.Expires -le $Now -or $Policy.Expires -gt $Now+172800 -or
        $Policy.CA -notmatch '^CA01\.hpc\.test\\[a-z0-9][a-z0-9 ._()-]{0,127}\z' -or
        $Policy.Template -notmatch '^[a-z0-9][a-z0-9._-]{0,63}\z' -or
        $Policy.SourceRoot -notmatch '^\\\\CM01\.hpc\.test\\[a-z][a-z0-9_-]+\$?\z' -or
        $Policy.SourceRoot.Split('\')[-1] -in 'HPC$','ADMIN$','IPC$','SYSVOL','NETLOGON') {
        throw 'Invalid Run 10 station authorization.'
    }
    foreach ($field in 'CodeSigner','OrderSigner','EThumbprint') {
        if ($Policy.$field -isnot [string] -or $Policy.$field -notmatch '^[a-f0-9]{40}\z') { throw "Invalid $field." }
    }
    foreach ($field in 'CLeaf','ELeaf','CFileSha256','CsrBridgeSha256','OrderSignerSha256') {
        if ($Policy.$field -isnot [string] -or $Policy.$field -cnotmatch '^[a-f0-9]{64}\z') { throw "Invalid $field." }
    }
    if ($Policy.OrderSigner -eq $Policy.CodeSigner -or $Policy.CLeaf -eq $Policy.ELeaf -or
        !$Policy.IssuerSha256.Count -or !$Policy.RootSha256.Count) { throw 'Missing CA or separate signing identities.' }
    $cluster=[pscustomobject][ordered]@{
        Name='HPC8364'; Domain='hpc.test'; NetBios='HPCLAB'; Head='HN01'; Computes=@('CN01','CN02')
        Management='OPS01'; SetupUser='HPCLAB\hpcsetup'; JobUser='HPCLAB\hpcjob'
        SqlServer='SQL01.hpc.test'; SqlAddress='10.77.0.7'; SqlPort=1433; Exchange='\\CM01.hpc.test\HPC$'
        Addresses=[pscustomobject]@{HN01='10.77.0.10'; CN01='10.77.0.11'; CN02='10.77.0.12'}
        MinDays=30; RootSha256=$Policy.RootSha256; IssuerSha256=$Policy.IssuerSha256
        OrderSignerSha256=$Policy.OrderSignerSha256
        Recipients=[pscustomobject]@{HN01=$Policy.Recipients.HN01; CN01=$Policy.Recipients.CN01; CN02=$Policy.Recipients.CN02}
    }
    Assert-HpcProfile $cluster
    $client=[pscustomobject][ordered]@{
        Name=$cluster.Name; Domain=$cluster.Domain; NetBios=$cluster.NetBios; Client='CL01'; ClientAddress='10.77.0.8'
        Head=$cluster.Head; HeadAddress=$cluster.Addresses.HN01; SqlServer=$cluster.SqlServer
        SqlAddress=$cluster.SqlAddress; SqlPort=$cluster.SqlPort; RootSha256=$cluster.RootSha256
    }
    Assert-HpcClientProfile $client
    [pscustomobject]@{Cluster=$cluster; Client=$client}
}

function New-Run10SiteInventory([string]$RunId) {
    $site=[pscustomobject]@{
        SiteCode='H08'; NetbiosDomain='HPCLAB'; Provider='CM01.hpc.test'; CimProtocol='Dcom'
        DistributionPoint='CM01.hpc.test'; Devices=[pscustomobject]@{}
    }
    $client=$site.PSObject.Copy()
    $client.Devices=[pscustomobject]@{}
    Connect-HpcSite $site
    Push-Location 'H08:\'
    try {
        $nodes='HN01','CN01','CN02','OPS01','CL01'
        $ids=@{}
        $deadline=[datetime]::UtcNow.AddMinutes(15)
        foreach ($node in $nodes) {
            if (Get-CMDeviceCollection -Name "Run10-$RunId-$node") { throw "Collection already exists for $node." }
            do {
                $devices=@(Get-CMDevice -Name $node)
                if ($devices.Count -gt 1 -or ($devices.Count -and $devices[0].IsBlocked)) { throw "Ambiguous or blocked $node." }
                if ($devices.Count -and $devices[0].IsClient -and [int]$devices[0].IsApproved -eq 1) { break }
                if ([datetime]::UtcNow -ge $deadline) { throw "Missing approved MCM client $node." }
                Start-Sleep -Seconds 15
            } while ($true)
            $id=[int]$devices[0].ResourceID
            if ($devices[0].Name -ine $node -or $id -le 0 -or $id -in $ids.Values) { throw 'Invalid device identity.' }
            $ids[$node]=$id
        }
        foreach ($node in $nodes) {
            $group=New-CMDeviceCollection -Name "Run10-$RunId-$node" -LimitingCollectionId SMS00001
            $id=$group.CollectionID
            Assert-HpcSiteId $site $id
            $null=Add-CMDeviceCollectionDirectMembershipRule -CollectionId $id -ResourceId $ids[$node]
            $null=Invoke-CMCollectionUpdate -CollectionId $id
            $target=if ($node -eq 'CL01') { $client } else { $site }
            $target.Devices | Add-Member -NotePropertyName $node -NotePropertyValue ([pscustomobject]@{
                CollectionId=$id;ResourceId=$ids[$node]
            })
        }
        $deadline=[datetime]::UtcNow.AddMinutes(10)
        foreach ($node in $nodes) {
            $target=if ($node -eq 'CL01') { $client } else { $site }
            while (!(Get-CMCollectionMember -CollectionId $target.Devices.$node.CollectionId)) {
                if ([datetime]::UtcNow -ge $deadline) { throw "Collection not evaluated for $node." }
                Start-Sleep -Seconds 15
            }
            Assert-HpcTarget $target $node
        }
    } finally { Pop-Location }
    [pscustomobject]@{Site=$site; ClientSite=$client}
}

function New-Run10KeyPassword {
    $bytes=[byte[]]::new(32)
    $rng=[Security.Cryptography.RandomNumberGenerator]::Create()
    $key=[securestring]::new()
    try {
        $rng.GetBytes($bytes)
        foreach ($b in $bytes) { $key.AppendChar('ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_'[$b -band 63]) }
        $key.MakeReadOnly()
        $key
    } finally { $rng.Dispose(); [array]::Clear($bytes,0,$bytes.Length) }
}

function New-Run10ProbeBundle($Root,$Share,$RunId,$Client,$Thumbprint) {
    # Sign only the pinned local helpers, never material read from the share.
    $probe="$Root\Probes"
    Initialize-HpcPrivateDirectory $probe
    $signer=Get-Item -LiteralPath "Cert:\CurrentUser\My\$Thumbprint"
    try {
        foreach ($name in 'Client.ps1','ClientTransport.ps1') {
            $path="$probe\$name"
            [IO.File]::WriteAllText($path,[IO.File]::ReadAllText("$PSScriptRoot\$name"),[Text.Encoding]::Unicode)
            $sig=Set-AuthenticodeSignature -FilePath $path -Certificate $signer -HashAlgorithm SHA256
            if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Thumbprint -ine $Thumbprint) {
                throw "Invalid client helper signature for $name."
            }
        }
    } finally { $signer.Dispose() }
    Write-HpcOnce "$probe\ClientApproval.json" ([ordered]@{
        RunId=$RunId; KitSha256=$Client.UserCheckSha256; ProfileSha256=$Client.ProfileSha256
        ClientSha256=Get-HpcDigest "$probe\Client.ps1"; TransportSha256=Get-HpcDigest "$probe\ClientTransport.ps1"
    })
    $null=[IO.Directory]::CreateDirectory("$Share\Probes")
    foreach ($name in 'Client.ps1','ClientTransport.ps1','ClientApproval.json') {
        [IO.File]::Copy("$probe\$name","$Share\Probes\$name")
        if ((Get-HpcDigest "$probe\$name") -cne (Get-HpcDigest "$Share\Probes\$name")) { throw 'Changed client helper.' }
    }
    Get-HpcDigest "$probe\ClientApproval.json"
}

function Initialize-Run10Station {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RunId,
        [Parameter(Mandatory)][string]$InputDirectory,
        [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{64}\z')][string]$InputSha256,
        [Parameter(Mandatory)][string]$MediaPath,
        [Parameter(Mandatory)][pscredential]$SetupCredential,
        [Parameter(Mandatory)][pscredential]$JobCredential,
        [Parameter(Mandatory)][securestring]$CPassword
    )
    Set-StrictMode -Version Latest
    $ErrorActionPreference='Stop'
    if ($PSVersionTable.PSEdition -ne 'Desktop' -or ![Environment]::Is64BitProcess -or
        $env:COMPUTERNAME -cne 'OPS01' -or [Security.Principal.WindowsIdentity]::GetCurrent().Name -ine 'HPCLAB\McmAdmin') {
        throw 'Use the OPS01 McmAdmin profile in elevated Windows PowerShell x64.'
    }
    $file="$InputDirectory\Station.json"
    if ($InputDirectory -notmatch '^[a-z]:\\' -or (Get-HpcDigest $file) -cne $InputSha256) { throw 'Wrong station inputs.' }
    $p=Read-HpcJson $file
    if ((Get-HpcDigest $file) -cne $InputSha256) { throw 'Station inputs changed.' }
    $profiles=New-Run10Profiles $p $RunId ([datetimeoffset]::UtcNow.ToUnixTimeSeconds())
    if ($SetupCredential.UserName -ine $profiles.Cluster.SetupUser -or $JobCredential.UserName -ine $profiles.Cluster.JobUser -or
        !$SetupCredential.Password.Length -or !$JobCredential.Password.Length -or !$CPassword.Length) { throw 'Invalid credentials.' }
    $root="C:\Hpc10\$RunId"
    $share="$($p.SourceRoot)\$RunId"
    Assert-HpcSourceRoot $share
    if ((Test-Path -LiteralPath $root) -or (Test-Path -LiteralPath $share)) { throw 'Use a fresh run and package source.' }
    $expiry=[datetimeoffset]::FromUnixTimeSeconds($p.Expires).UtcDateTime
    foreach ($field in 'OrderSigner','CodeSigner') {
        $cert=Get-Item -LiteralPath "Cert:\CurrentUser\My\$($p.$field)"
        try {
            if (!$cert.HasPrivateKey -or $cert.NotAfter.ToUniversalTime() -le $expiry) { throw 'Missing or short-lived signing key.' }
            if ($field -eq 'OrderSigner') {
                Assert-HpcEnvelopeKey $cert Sign -RequirePrivate
                if ((Get-HpcEnvelopeSha256 $cert) -ine $p.OrderSignerSha256) { throw 'Wrong order signer.' }
            }
        } finally { $cert.Dispose() }
    }
    Initialize-HpcPrivateDirectory 'C:\Hpc10'
    Initialize-HpcPrivateDirectory $root
    foreach ($folder in 'Devices','State','Plans') { Initialize-HpcPrivateDirectory "$root\$folder" }
    foreach ($node in 'HN01','CN01','CN02') {
        $dest="$root\Devices\$node.cer"
        [IO.File]::Copy("$InputDirectory\$node.cer",$dest)
        $device=Get-HpcTransportCertificate $dest $profiles.Cluster.Recipients.$node
        try { if ($device.NotAfter.ToUniversalTime() -le $expiry) { throw "Short-lived recipient key for $node." } }
        finally { $device.Dispose() }
    }
    [IO.File]::Copy("$InputDirectory\Submit-D.ps1","$root\Submit-D.ps1")
    [IO.File]::Copy("$InputDirectory\C.pfx","$root\C.pfx")
    if ((Get-HpcDigest "$root\Submit-D.ps1") -cne $p.CsrBridgeSha256 -or
        (Get-HpcDigest "$root\C.pfx") -cne $p.CFileSha256) { throw 'Unapproved external inputs.' }
    $leaf=[Security.Cryptography.X509Certificates.X509Certificate2]::new(
        "$root\C.pfx",$CPassword,[Security.Cryptography.X509Certificates.X509KeyStorageFlags]::EphemeralKeySet)
    try {
        if (!$leaf.HasPrivateKey -or (Get-HpcEnvelopeSha256 $leaf) -ine $p.CLeaf) { throw 'Wrong C certificate.' }
    } finally { $leaf.Dispose() }
    Export-Clixml -InputObject $SetupCredential -LiteralPath "$root\Setup.xml" -NoClobber
    Export-Clixml -InputObject $JobCredential -LiteralPath "$root\Job.xml" -NoClobber
    Export-Clixml -InputObject $CPassword -LiteralPath "$root\C.xml" -NoClobber
    foreach ($letter in 'B','D') {
        $key=New-Run10KeyPassword
        try { Export-Clixml -InputObject $key -LiteralPath "$root\$letter.xml" -NoClobber }
        finally { $key.Dispose() }
    }
    Write-HpcOnce "$root\Cluster.json" $profiles.Cluster
    Write-HpcOnce "$root\Client.json" $profiles.Client
    $build="$PSScriptRoot\..\sccm\Build.ps1"
    $common=@{MediaPath=$MediaPath; SigningThumbprint=$p.CodeSigner}
    $server=& $build @common -ClusterPath "$root\Cluster.json" -OutputDirectory "$share\Server"
    $client=& $build @common -ClientPath "$root\Client.json" -OutputDirectory "$share\Client"
    $null=Read-HpcPublication $server.Path $server.ReleaseSha256
    $null=Read-HpcClientPublication $client.Path $client.ReleaseSha256
    [IO.File]::Copy("$share\Server\Release.json","$root\Release.json")
    if ((Get-HpcDigest "$root\Release.json") -cne $server.ReleaseSha256 -or
        (Get-HpcDigest "$root\Cluster.json") -cne (Get-HpcDigest "$share\Server\Management\Cluster.json") -or
        (Get-HpcDigest "$root\Client.json") -cne $client.ProfileSha256) { throw 'Publication differs from station.' }
    $probeHash=New-Run10ProbeBundle $root $share $RunId $client $p.CodeSigner
    $sites=New-Run10SiteInventory $RunId
    $hashes=[ordered]@{CsrBridge=$p.CsrBridgeSha256; ClientRelease=$client.ReleaseSha256; UserCheck=$client.UserCheckSha256; ClientApproval=$probeHash}
    foreach ($name in 'Site','ClientSite') { Write-HpcOnce "$root\$name.json" $sites.$name }
    foreach ($name in 'Cluster','Site','ClientSite','Release','Client') { $hashes[$name]=Get-HpcDigest "$root\$name.json" }
    Write-HpcOnce "$root\Approved.json" ([ordered]@{
        RunId=$RunId; Expires=$p.Expires; ApproveRetireA=$true; InputSha256=$InputSha256; Hashes=$hashes
        ServerSource=$server.Path; ClientSource=$client.Path; OrderSigner=$p.OrderSigner
        CA=$p.CA; Template=$p.Template; CLeaf=$p.CLeaf; EThumbprint=$p.EThumbprint; ELeaf=$p.ELeaf
    })
    [pscustomobject]@{
        ready=$true; RunId=$RunId; ClusterSha256=$hashes.Cluster; ApprovalSha256=Get-HpcDigest "$root\Approved.json"
        UserCheckSha256=$client.UserCheckSha256; ClientProfileSha256=$client.ProfileSha256; ClientApprovalSha256=$probeHash
    }
}
