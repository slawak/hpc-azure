# Windows PowerShell 5.1. Inlined only for the evaluation workflow.
# Only a named recipe crosses the ARM boundary. No caller-supplied URLs or installer options.
function Get-McmDownloadCatalog {
    @{
        Sql=@{File='SQLServer2022-x64-ENU.iso';Hash='342fc9f4b89eaa50a0d1ef0d30470ea7b6af91b425c26023461198cb4e925b4f'
            Uri='https://download.microsoft.com/download/3/8/d/38de7036-2433-4207-8eae-06e247e17b25/SQLServer2022-x64-ENU.iso'}
        SqlModule=@{File='SqlServer.nupkg';Hash='fdeb189c9904c2a61f68fe63689b5df74eb3be86e7cd37f31caba3a480abc3e9'
            Uri='https://cdn.powershellgallery.com/packages/sqlserver.22.4.5.1.nupkg'}
        Adk=@{File='adksetup.exe';Hash='ac6a930fdb5c2980ba5fefe606d47edaafcf5f647b4337411500d158ea77300f'
            Uri='https://download.microsoft.com/download/8e0c0f5a-abb5-4358-a51b-168eb40b1590/adk/adksetup.exe'}
        WinPE=@{File='adkwinpesetup.exe';Hash='d4de67acc83de253ccc941dd0590808d83726bdd8ea768a374a7beaff7949d6a'
            Uri='https://download.microsoft.com/download/a4a79e7a-f085-41c4-aebf-2538fd000790/adkwinpeaddons/adkwinpesetup.exe'}
        Odbc=@{File='msodbcsql.msi';Hash='20314529110da3365a252164a657bdc837a18be5839105aa5f5acf0a8d2f4b82'
            Uri='https://download.microsoft.com/download/7bf9fad4-0f21-486d-a750-fc990ded5624/amd64/1033/msodbcsql.msi'}
        Extractor=@{File='7zr.exe';Hash='256feca8e274e5da655e2a284fabafd9f554365eb164862089dacd4e8276d282'
            Uri='https://www.7-zip.org/a/7zr.exe'}
        Site=@{File='ConfigMgr_2509.exe';Hash='4cb0380e2b1c43f1e0b2da266beddd1b975dd72537f8d8113c702eadf1e6e313'
            Uri='https://download.microsoft.com/download/50e53030-0fcb-4076-8808-676c79a0ed9f/ConfigMgr_2509.exe'}
    }
}

function Save-McmSetup($Name,$Directory) {
    $spec=(Get-McmDownloadCatalog)[$Name]
    $path=Join-Path $Directory $spec.File
    Save-McmArchive $spec.Uri $path $spec.Hash
    $path
}

function Get-McmAcquisitionTarget($Node,$Name) {
    if (($Node -ceq 'CM01' -and $Name -cin 'Sql','Site','Prerequisites') -or
        ($Node -ceq 'SQL01' -and $Name -cin 'Sql','SqlModule')) { return "C:\Hpc08Media\$Name" }
    throw 'Unexpected evaluation media target.'
}

function Install-McmOnlineMedia($Request) {
    . 'C:\Program Files\Hpc08Agent\mcm\site\Site.Common.ps1'
    $name=$Request.Payload.Name
    $dest=Get-McmAcquisitionTarget $Request.Node $name
    $receipt="$dest.sha256"
    if (Test-Path -LiteralPath $dest) {
        # Only replay a completed download, never bless an existing tree.
        $digest=[IO.File]::ReadAllText($receipt)
        Assert-SiteMedia $dest $digest
    } else {
        if (Test-Path -LiteralPath $receipt) { throw 'Reconcile interrupted acquisition.' }
        $work="C:\Hpc08Media\Acquire-$name"
        if (Test-Path -LiteralPath $work) { throw 'Inspect incomplete media download.' }
        Set-McmPrivateFolder $work
        $tree="$work\stage"
        $null=[IO.Directory]::CreateDirectory($tree)
        [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
        switch ($name) {
            Sql {
                # The SSEI downloader can display an unattended version-expiry dialog.
                $iso=Save-McmSetup Sql $work
                $disk=Mount-DiskImage -ImagePath $iso -Access ReadOnly -PassThru
                try {
                    $volume=@($disk | Get-Volume)
                    if ($volume.Count -ne 1 -or $volume[0].DriveLetter -notmatch '^[A-Z]$') { throw 'Check SQL media mount.' }
                    $drive="$($volume[0].DriveLetter):\"
                    $sig=Get-AuthenticodeSignature -LiteralPath (Join-Path $drive 'setup.exe')
                    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch '(^|, )CN=Microsoft Corporation(,|$)') {
                        throw 'Untrusted SQL evaluation setup.'
                    }
                    Get-ChildItem -LiteralPath $drive -Force | Copy-Item -Destination $tree -Recurse -Force
                } finally { $null=Dismount-DiskImage -ImagePath $iso }
                if (!(Test-Path -LiteralPath "$tree\setup.exe")) { throw 'SQL evaluation setup missing.' }
            }
            SqlModule {
                $zip=Save-McmSetup SqlModule $work
                Add-Type -AssemblyName System.IO.Compression.FileSystem
                $module="$tree\22.4.5.1"
                [IO.Compression.ZipFile]::ExtractToDirectory($zip,$module)
                if (!(Test-Path -LiteralPath "$module\SqlServer.psd1")) { throw 'SQL module missing.' }
            }
            Prerequisites {
                foreach ($component in 'Adk','WinPE') {
                    $exe=Save-McmSetup $component $work
                    $folder=if ($component -eq 'Adk') { 'ADK' } else { 'WinPE' }
                    Invoke-SiteInstaller $exe @('/quiet','/layout',"$tree\$folder")
                    $spec=(Get-McmDownloadCatalog)[$component]
                    $setup=Join-Path "$tree\$folder" $spec.File
                    if (!(Test-Path -LiteralPath $setup)) { Copy-Item -LiteralPath $exe -Destination $setup }
                    if ((Get-FileHash -LiteralPath $setup).Hash -ne $spec.Hash) { throw 'Layout bootstrapper drift.' }
                }
                $null=Save-McmSetup Odbc $tree
            }
            Site {
                $media=Save-McmSetup Site $work
                $extractor=Save-McmSetup Extractor $work
                $proc=Start-Process -FilePath $extractor -ArgumentList @('x',$media,"-o$tree",'-y') -PassThru -Wait
                if ($proc.ExitCode -ne 0) { throw 'Configuration Manager extraction failed.' }
                $setup=@(Get-ChildItem -LiteralPath $tree -Recurse -Filter 'setupdl.exe' -File |
                    Where-Object { $_.FullName.EndsWith('\SMSSETUP\BIN\X64\setupdl.exe','OrdinalIgnoreCase') })
                if ($setup.Count -ne 1) { throw 'Missing or ambiguous Setup Downloader.' }
                $tree=$setup[0].Directory.Parent.Parent.Parent.FullName
                if (!(Test-Path -LiteralPath "$tree\SMSSETUP\BIN\X64\setup.exe")) { throw 'Site setup missing.' }
                Invoke-SiteInstaller $setup[0].FullName @('/NOUI',"$tree\Prereqs")
                Invoke-SiteInstaller $setup[0].FullName @('/NOUI','/VERIFY',"$tree\Prereqs")
            }
        }
        $digest=Get-SiteMediaHash $tree
        Write-McmPinnedBytes $receipt ([Text.Encoding]::ASCII.GetBytes($digest))
        [IO.Directory]::Move($tree,$dest)
        Remove-Item -LiteralPath $work -Recurse -Force
    }
    [pscustomobject]@{ready=$true;Name=$name;Tree=$digest}
}

# Sign only the fixed HPC script set on the disposable CM01. A completed cache
# can be read again after a lost response. An interrupted signing job fails closed.
function New-McmGuestSignature($Request) {
    if ($Request.Node -cne 'CM01') { throw 'CM01 only.' }
    . 'C:\Program Files\Hpc08Agent\mcm\common\Content.ps1'
    $names=@(Get-McmFiles | Where-Object { $_.EndsWith('.ps1') })
    $files=$Request.Payload.Files
    if (@($files.PSObject.Properties).Count -ne $names.Count) { throw 'Unexpected signing inputs.' }
    $dir="C:\Hpc08Media\Signed-$($Request.RunId)"
    $subject="CN=H08-$($Request.RunId)"
    $public="$dir\signer.cer"
    if (!(Test-Path -LiteralPath $dir)) {
        Set-McmPrivateFolder $dir
        $cert=New-SelfSignedCertificate -Subject $subject -Type CodeSigningCert -KeyExportPolicy NonExportable -KeyLength 2048 -HashAlgorithm SHA256 -NotAfter (Get-Date).AddDays(1) -CertStoreLocation Cert:\LocalMachine\My
        try {
            $sha=[Security.Cryptography.SHA256]::Create()
            try { $pin=[BitConverter]::ToString($sha.ComputeHash($cert.RawData)).Replace('-','') } finally { $sha.Dispose() }
            $null=Install-McmPublisher @{Payload=@{PublicDer=[Convert]::ToBase64String($cert.RawData);Signer=$pin;TrustLabSigner=$true}}
            foreach ($name in $names) {
                $path=Join-Path $dir $name
                $null=[IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
                Write-McmPinnedBytes $path ([Convert]::FromBase64String($files.$name))
                $sig=Set-AuthenticodeSignature -LiteralPath $path -Certificate $cert -HashAlgorithm SHA256 -IncludeChain Signer
                if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Thumbprint -ne $cert.Thumbprint) { throw 'Signing failed.' }
            }
            $der=$cert.RawData
        } finally {
            Remove-Item -LiteralPath "Cert:\LocalMachine\My\$($cert.Thumbprint)" -DeleteKey -Force -ErrorAction Stop
            $cert.Dispose()
        }
        Write-McmPinnedBytes $public $der
    }
    $leaf=[Security.Cryptography.X509Certificates.X509Certificate2]::new([IO.File]::ReadAllBytes($public))
    try {
        if ($leaf.HasPrivateKey -or $leaf.Subject -cne $subject) { throw 'Wrong local signer.' }
        $digests=[Collections.Generic.List[byte]]::new()
        foreach ($name in $names) {
            $path=Join-Path $dir $name
            $sig=Get-AuthenticodeSignature -LiteralPath $path
            $before=[Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($files.$name))
            $after=[Text.Encoding]::Unicode.GetString([IO.File]::ReadAllBytes($path))
            $parts=$after -split '(?m)^# SIG # Begin signature block\r?$',2
            if ($parts.Count -ne 2 -or $parts[0].TrimEnd() -cne $before.TrimEnd() -or
                $sig.Status -ne 'Valid' -or $sig.SignerCertificate.Thumbprint -ne $leaf.Thumbprint) {
                throw 'Signed script or signer changed.'
            }
            $sha=[Security.Cryptography.SHA256]::Create()
            try { $digests.AddRange($sha.ComputeHash([IO.File]::ReadAllBytes($path))) } finally { $sha.Dispose() }
        }
        [pscustomobject]@{ready=$true;PublicDer=[Convert]::ToBase64String($leaf.RawData)
            Signer=(Get-FileHash -LiteralPath $public).Hash;Digests=[Convert]::ToBase64String($digests.ToArray())}
    } finally { $leaf.Dispose() }
}
