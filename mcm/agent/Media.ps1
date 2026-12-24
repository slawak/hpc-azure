# Operator input and frozen, per-lease media approval. No network calls.
. "$PSScriptRoot/../common/Content.ps1"
. "$PSScriptRoot/../common/Package.ps1"

function Get-McmDigest([byte[]]$Bytes) {
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes))
}

# https://learn.microsoft.com/rest/api/storageservices/create-user-delegation-sas
# One read-only SAS per immutable ZIP. Never accept account or container access.
function Assert-McmBlob($Entry,[long]$ExpiresUtc,[switch]$Hpc,[switch]$Tools) {
    if ($Entry.Sha256 -cnotmatch '^[A-Fa-f0-9]{64}\z' -or
        (!$Hpc -and !$Tools -and $Entry.TreeSha256 -cnotmatch '^[A-Fa-f0-9]{64}\z') -or
        ($Hpc -and ($Entry.Sha256 -ine '30D5949C3994812D93AEFF7DD518F5FB421E9BAF1A375F0CDD901831B32FE04F' -or
            ($Entry.Keys | Sort-Object) -join ',' -cne 'Sha256,Uri')) -or
        ($Tools -and ($Entry.Sha256 -ine 'B5C32EC7902748648624F97C70A6D5637D93E9DB4F21F9713868D7933E419EFB' -or
            ($Entry.Keys | Sort-Object) -join ',' -cne 'Sha256,Uri')) -or
        $Entry.Uri -isnot [string] -or $Entry.Uri.Length -gt 4096 -or
        $Entry.Uri -cnotmatch '^https://[a-z0-9]{3,24}\.blob\.core\.windows\.net/[a-z0-9-]{3,63}/(?:[A-Za-z0-9_-]+/)*[A-Za-z0-9._-]+\.(zip|msi)\?[A-Za-z0-9_.=~%&:+/-]+\z') {
        throw 'Expected one pinned Azure Blob ZIP with a read-only SAS.'
    }
    if ($Tools.IsPresent -ne $Entry.Uri.Contains('.msi?')) { throw 'Wrong media extension.' }
    $params=@{}
    foreach ($pair in $Entry.Uri.Split('?')[1].Split('&')) {
        $key,$raw = $pair -split '=',2
        if (!$raw -or $params.ContainsKey($key) -or $key -cnotin
            'sv','sr','sp','spr','sig','st','se','skoid','sktid','skt','ske','sks','skv','scid','sip') {
            throw 'Unexpected SAS field.'
        }
        $params[$key]=[uri]::UnescapeDataString($raw)
    }
    $end=[datetimeoffset]::MinValue
    $now=[datetimeoffset]::UtcNow
    if ($params.spr -cne 'https' -or $params.sp -cne 'r' -or $params.sr -cne 'b' -or
        !$params.sig -or !$params.sv -or !([datetimeoffset]::TryParse($params.se,[ref]$end)) -or
        $end.ToUnixTimeSeconds() -lt $ExpiresUtc -or $end -gt $now.AddHours(12)) {
        throw 'Require HTTPS, blob-only read permission and expiry covering the media window within twelve hours.'
    }
    if ($params['st'] -and [datetimeoffset]$params['st'] -gt $now) { throw 'Media access starts in the future.' }
    if ($params['ske'] -and [datetimeoffset]$params['ske'] -lt $end) { throw 'Delegation expires before access.' }
}

function Read-McmScripts($Bundle,[bool]$Signed) {
    $out=[ordered]@{}
    $names=@(Get-McmFiles | Where-Object { $_.EndsWith('.ps1') })
    if ($Signed -and ($Bundle.Files.Count -ne $names.Count -or
        $Bundle.Signer -cnotmatch '^[A-F0-9]{64}\z' -or
        (Get-McmDigest ([Convert]::FromBase64String($Bundle.PublicDer))) -cne $Bundle.Signer)) {
        throw 'Unexpected public signing bundle.'
    }
    foreach ($name in $names) {
        $script = [IO.File]::ReadAllText((Get-McmScriptPath $name))
        if ($Signed) {
            $bytes=[Convert]::FromBase64String($Bundle.Files[$name])
            if ($bytes[0] -ne 255 -or $bytes[1] -ne 254) { throw 'Missing Unicode BOM.' }
            $text=[Text.Encoding]::Unicode.GetString($bytes,2,$bytes.Length-2)
            # Binding to this reviewed checkout complements Windows Authenticode.
            $parts=$text -split '(?m)^# SIG # Begin signature block\r?$',2
            if ($parts.Count -ne 2 -or $parts[0].Replace("`r`n","`n").TrimEnd() -cne $script.Replace("`r`n","`n").TrimEnd() -or
                $parts[1].Trim() -cnotmatch '\A(?:# [A-Za-z0-9+/=]+\r?\n)+# SIG # End signature block\z') {
                throw "Signed content differs from reviewed source $name."
            }
        } else {
            $bytes=[Text.Encoding]::Unicode.GetPreamble() + [Text.Encoding]::Unicode.GetBytes($script)
        }
        $out[$name]=[Convert]::ToBase64String($bytes)
    }
    return $out
}

function Assert-McmApproval($Media,[long]$ExpiresUtc) {
    if ($Media.Schema -eq 3) {
        # The four Run 10 packages are always signed on OPS01. A Run 08
        # bundle or CM01 approval cannot authorize signing as another host.
        foreach ($name in 'ApproveOps01Signer','AcceptLicenseTerms','ApproveTemporarySqlAdmin') {
            if ($Media[$name] -isnot [bool] -or !$Media[$name]) { throw 'Incomplete Run 10 approval.' }
        }
        if ($Media.Count -ne 6 -or $Media.VmEvaluation -isnot [bool]) { throw 'Invalid Run 10 inputs.' }
        if ($Media.VmEvaluation) {
            if ($Media.Recipe -cne (Get-FileHash -LiteralPath "$PSScriptRoot/Online.ps1").Hash) {
                throw 'Unapproved Run 10 download recipe.'
            }
        } else {
            if (($Media.Blobs.Keys | Sort-Object) -join ',' -cne 'Hpc,Prerequisites,Site,Sql,SqlModule,Tools') {
                throw 'Require four site archives and the approved Hpc blob and PowerShell installer.'
            }
            foreach ($name in $Media.Blobs.Keys) {
                Assert-McmBlob $Media.Blobs[$name] $ExpiresUtc -Hpc:($name -ceq 'Hpc') -Tools:($name -ceq 'Tools')
            }
        }
        return
    }
    if ($Media.Schema -eq 2) {
        $required='VmEvaluation','TrustLabSigner','AcceptLicenseTerms','ApproveTemporarySqlAdmin'
        $disabled='ExerciseRollback','Retire','SelfSignedV1','AllowUnsignedLabScripts'
        foreach ($flag in $required+$disabled) {
            if ($Media[$flag] -isnot [bool] -or $Media[$flag] -ne ($flag -in $required)) {
                throw 'Invalid evaluation approval.'
            }
        }
        if ($Media.Count -ne ($required.Count+$disabled.Count+2) -or
            $Media.Recipe -cne (Get-FileHash -LiteralPath "$PSScriptRoot/Online.ps1").Hash) {
            throw 'Unexpected evaluation inputs or changed download recipe.'
        }
        return
    }
    if ($Media.Schema -ne 1 -or $Media.AcceptLicenseTerms -isnot [bool] -or !$Media.AcceptLicenseTerms -or
        $Media.ApproveTemporarySqlAdmin -isnot [bool] -or !$Media.ApproveTemporarySqlAdmin -or
        (($Media.Blobs.Keys | Sort-Object) -join ',') -cne 'Prerequisites,Site,Sql,SqlModule') {
        throw 'Require a complete media and temporary SQL permission approval.'
    }
    foreach ($name in 'AllowUnsignedLabScripts','TrustLabSigner','ExerciseRollback','Retire','SelfSignedV1') {
        if ($Media[$name] -isnot [bool]) { throw "Missing explicit option $name." }
    }
    foreach ($entry in $Media.Blobs.Values) { Assert-McmBlob $entry $ExpiresUtc }
    if ($Media.AllowUnsignedLabScripts -and ($Media.TrustLabSigner -or $Media['Bundle'])) {
        throw 'Signing and unsigned mode are mutually exclusive.'
    }
    $null=Read-McmScripts $Media['Bundle'] (!$Media.AllowUnsignedLabScripts)
}

function Assert-Run10Media($Media,$Manifest) {
    if (!$Manifest['run10'] -or $Media.Schema -ne 3 -or
        [long]$Manifest.mediaUntil -le [datetimeoffset]::UtcNow.ToUnixTimeSeconds()) {
        throw 'Missing or expired Run 10 media approval.'
    }
    Assert-McmApproval $Media $Manifest.mediaUntil
    if ($Media.VmEvaluation) { throw 'Run 10 requires private blobs staged before installation.' }
}

function Assert-McmMedia($Paths,[long]$ExpiresUtc) {
    $item=Get-Item -Force -LiteralPath $Paths.Media -ErrorAction Stop
    if ($item.LinkTarget -or $item.PSIsContainer -or $item.Length -gt 2MB -or
        (!$IsWindows -and ([int][IO.File]::GetUnixFileMode($item.FullName) -band 63))) {
        throw 'Use a private operator media handoff.'
    }
    try {
        $media=[IO.File]::ReadAllText($item.FullName) | ConvertFrom-Json -AsHashtable
        Assert-McmApproval $media $ExpiresUtc
    } catch { throw 'Invalid media approval. Check expiry, script set, SAS scope and media hashes privately.' }
}

function New-McmAgentPackage($Context,$Receipt=$null) {
    $media=$Context.Media
    if ($media.Schema -eq 3) { throw 'Run 10 media cannot authorize a Run 08 deployment.' }
    $online=$media.Schema -eq 2
    $files=Read-McmScripts $media['Bundle'] (!$online -and !$media.AllowUnsignedLabScripts)
    $plan=New-McmPackagePlan $Context.Lab $Context.Manifest.runId (!$media.AllowUnsignedLabScripts) `
        -ExerciseRollback:$media.ExerciseRollback -Retire:$media.Retire -Run10:([bool]$Context.Manifest['run10'])
    $hashes=[ordered]@{}
    if ($online) {
        # Until CM01 signs the fixed script set, there is no deployable revision.
        if (!$Receipt) { return @{Plan=$plan;Revision='pending';Files=$files} }
        $der=[Convert]::FromBase64String($Receipt.PublicDer)
        $cert=[Security.Cryptography.X509Certificates.X509Certificate2]::new($der)
        try {
            $eku=@($cert.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.37' })
            if ($cert.HasPrivateKey -or $cert.Subject -cne "CN=H08-$($Context.Manifest.runId)" -or
                $cert.Issuer -cne $cert.Subject -or $cert.NotAfter -le (Get-Date) -or $cert.NotBefore -gt (Get-Date) -or
                $Receipt.PublicDer -cne [Convert]::ToBase64String($cert.RawData) -or
                $Receipt.Signer -cne (Get-McmDigest $der) -or $eku.Count -ne 1 -or
                ($eku[0].EnhancedKeyUsages.Value -join ',') -ne '1.3.6.1.5.5.7.3.3' -or
                @($cert.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.19' -and $_.CertificateAuthority }).Count) {
                throw 'Foreign or invalid CM01 signing receipt.'
            }
        } finally { $cert.Dispose() }
        $digests=[Convert]::FromBase64String($Receipt.Digests)
        if ($digests.Length -ne 32*$files.Count) { throw 'Incomplete signed script digest list.' }
        $offset=0
        foreach ($name in $files.Keys) {
            $hashes[$name]=[Convert]::ToHexString($digests,$offset,32)
            $offset+=32
        }
        # The signed scripts stay on CM01. Only send the bound manifest and plan.
        $files=[ordered]@{}
    } else {
        foreach ($name in $files.Keys) { $hashes[$name]=Get-McmDigest ([Convert]::FromBase64String($files[$name])) }
    }
    $hashes['media/v8364.zip']='30D5949C3994812D93AEFF7DD518F5FB421E9BAF1A375F0CDD901831B32FE04F'
    $index=New-McmIndex $plan $hashes
    $files['Plan.json']=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($index.Text))
    $files['Manifest.json']=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($index.Manifest))
    @{Plan=$plan;Revision=$index.Revision;Files=$files}
}
