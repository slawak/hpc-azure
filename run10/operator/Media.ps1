# Operator only. The source may be a mounted share. Never upload secrets or overwrite a shared blob.
function Get-Run10Sources($Directory,$ManifestSha256) {
    $root=Get-OperatorPath $Directory -OutsideGit
    $path=Get-OperatorPath "$root/blobs.json"
    if ((Get-FileHash -LiteralPath $path).Hash -ine $ManifestSha256) { throw 'Changed source manifest.' }
    $blobs=Read-OperatorJson $path
    if (($blobs.Keys|Sort-Object) -join ',' -cne 'Prerequisites,Site,Sql,SqlModule') { throw 'Four site archives required.' }
    foreach ($b in $blobs.Values) {
        if ($b.Uri -or $b.TreeSha256 -notmatch '^[a-f0-9]{64}\z' -or ($b.Keys|Sort-Object) -join ',' -cne 'Sha256,TreeSha256,Uri') {
            throw 'Unexpected source fields or missing tree digest.'
        }
    }
    $blobs.Hpc=@{Sha256='30D5949C3994812D93AEFF7DD518F5FB421E9BAF1A375F0CDD901831B32FE04F';Uri=''}
    $blobs.Tools=@{Sha256='B5C32EC7902748648624F97C70A6D5637D93E9DB4F21F9713868D7933E419EFB';Uri=''}
    foreach ($name in $blobs.Keys) {
        $leaf=if ($name -eq 'Tools') { 'Tools.msi' } else { "$name.zip" }
        $file=Get-OperatorPath "$root/$leaf"
        if ((Get-FileHash -LiteralPath $file).Hash -ine $blobs[$name].Sha256 -or
            (Get-Item -LiteralPath $file).Length -gt 24GB) { throw "Unapproved or oversized $leaf." }
    }
    $blobs
}

function Assert-Run10Storage($Plan) {
    $public=az storage container show --subscription $Plan.SubscriptionId --account-name $Plan.Storage `
        --name $Plan.Container --auth-mode login --only-show-errors --query properties.publicAccess -o json
    if ($LASTEXITCODE -or ($public -and ($public -join '') -notin 'null','"off"')) { throw 'Require an existing private container.' }
}

function Publish-Run10Sources($Plan,$Paths) {
    $blobs=Get-Run10Sources $Plan.Directory $Plan.ManifestSha256
    Assert-Run10Storage $Plan
    $common=@('--subscription',$Plan.SubscriptionId,'--account-name',$Plan.Storage,'--container-name',$Plan.Container,
        '--auth-mode','login','--only-show-errors')
    $journal=@{Ticket=$Plan.Ticket;Etags=@{}}
    $file="$($Paths.Operator)/media-uploads.json"
    if (Test-Path -LiteralPath $file) { throw 'Check previous upload journal before starting.' }
    foreach ($key in $blobs.Keys) {
        $leaf=if ($key -eq 'Tools') { 'Tools.msi' } else { "$key.zip" }
        $name="run10-$($Plan.Ticket)/$leaf"
        $result=az storage blob upload @common --file "$($Plan.Directory)/$leaf" --name $name `
            --overwrite false --no-progress --query etag -o tsv
        if ($LASTEXITCODE -or !$result) { throw "Upload failed for $key. Check the private prefix." }
        $journal.Etags[$leaf]=$result
        Write-LocalHpcFile $file ($journal|ConvertTo-Json -Compress)
    }
    $until=[datetime]::UtcNow.AddHours(11).ToString("yyyy-MM-dd'T'HH:mm'Z'")
    foreach ($key in $blobs.Keys) {
        $leaf=if ($key -eq 'Tools') { 'Tools.msi' } else { "$key.zip" }
        $name="run10-$($Plan.Ticket)/$leaf"
        $url=az storage blob generate-sas @common --name $name --as-user --permissions r --https-only `
            --expiry $until --full-uri --output tsv
        if ($LASTEXITCODE -or !$url -or !$url.StartsWith("https://$($Plan.Storage).blob.core.windows.net/$($Plan.Container)/$($name)?",[StringComparison]::Ordinal)) {
            throw 'Read-only delegation failed.'
        }
        $blobs[$key].Uri=$url
    }
    $temp="$($Paths.Operator)/media-$($Plan.Ticket).json"
    try {
        Write-LocalHpcFile $temp ($blobs|ConvertTo-Json -Depth 4 -Compress)
        & "$PSScriptRoot/../../mcm/agent/Register-McmMedia.ps1" -BlobsPath $temp -Run10 -ApproveOps01Signer `
            -ApproveTemporarySqlAdmin -AcceptLicenseTerms
    } finally { [IO.File]::Delete($temp) }
}

function Remove-Run10Sources($Plan,$Paths) {
    $file="$($Paths.Operator)/media-uploads.json"
    if (![IO.File]::Exists($file)) { return }
    $log=Read-OperatorJson $file
    if ($log.Ticket -cne $Plan.Ticket -or $log.Ticket -cnotmatch '^[a-f0-9]{32}\z') { throw 'Foreign upload journal.' }
    foreach ($leaf in @($log.Etags.Keys)) {
        if ($leaf -cnotin 'Sql.zip','SqlModule.zip','Site.zip','Prerequisites.zip','Hpc.zip','Tools.msi' -or
            !$log.Etags[$leaf]) { throw 'Unapproved media deletion.' }
        $name="run10-$($Plan.Ticket)/$leaf"
        az storage blob delete --subscription $Plan.SubscriptionId --account-name $Plan.Storage `
            --container-name $Plan.Container --auth-mode login --only-show-errors --name $name `
            --if-match $log.Etags[$leaf] -o none
        if ($LASTEXITCODE) { throw "Check retained $leaf. Never delete the shared container." }
        $log.Etags.Remove($leaf)
        Write-LocalHpcFile $file ($log|ConvertTo-Json -Compress)
    }
}
