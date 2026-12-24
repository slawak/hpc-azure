# Pin the same original full ZIP on OPS01 and SQL01 before the SQL grant.
# SAS links travel only in a CMS envelope bound to the intended node and run.
function Invoke-Run10DatabaseGuest($Request) {
    if ($Request.Node -cnotin 'OPS01','SQL01' -or $env:COMPUTERNAME -cne $Request.Node -or
        ($Request.Action -ceq 'Run10SqlInit' -and $Request.Node -cne 'SQL01') -or
        $Request.Identity -cne 'SYSTEM' -or $Request.Action -cnotin 'Run10SqlMedia','Run10SqlInit') {
        throw 'Invalid Run 10 database request.'
    }
    $base='C:\Hpc08Media'
    $folder="$base\media"
    Set-McmPrivateFolder $base
    Set-McmPrivateFolder $folder
    $zip="$folder\v8364.zip"
    $pin='30d5949c3994812d93aeff7dd518f5fb421e9baf1a375f0cdd901831b32fe04f'
    if ($Request.Action -ceq 'Run10SqlMedia') {
        $source=Read-GuestEnvelope $Request.Payload.Envelope $Request.Payload.Recipient
        if ($source.RunId -cne $Request.RunId -or $source.Node -cne $Request.Node) { throw 'Wrong media recipient.' }
        $uri=switch -CaseSensitive ($source.Mode) {
            Evaluation { 'https://download.microsoft.com/download/382cfed8-60e9-49d3-b98f-56e7d7da7dca/HPCPack2019Update3-Full-v8364.zip' }
            Blob {
                if ($source.Uri -cnotmatch '^https://[a-z0-9]{3,24}\.blob\.core\.windows\.net/' -or
                    $source.Sha256 -ine $pin) { throw 'Unapproved HPC archive.' }
                $source.Uri
            }
            default { throw 'Missing media approval.' }
        }
        Save-McmArchive $uri $zip $pin
        return [pscustomobject]@{ready=$true;node=$Request.Node;sha256=$pin}
    }
    $config=@{node='SQL01';sql_fqdn='SQL01.hpc.test';sql_private_ip='10.77.0.7'
        action='SqlInit';phase='Execute';generation='v1';packageRoot=$base}
    $proof=Invoke-McmSql $config @{}
    if ($proof.databases -ne 7 -or !$proof.dba_revoked -or !$proof.empty -or !$proof.windows_auth) {
        throw 'Unconfirmed database initialization.'
    }
    [pscustomobject]@{ready=$true;databases=$proof.databases}
}

function Initialize-Run10Databases($Context) {
    if (!$Context.Manifest['run10'] -or !$Context.Media.ApproveTemporarySqlAdmin -or $Context.State.SqlOpen) {
        throw 'Fresh grant with advance approval required.'
    }
    Assert-Run10Media $Context.Media $Context.Manifest
    foreach ($node in 'SQL01','OPS01') {
        $source=@{RunId=$Context.Manifest.runId;Node=$node;Mode='Evaluation'}
        if (!$Context.Media.VmEvaluation) {
            $source.Mode='Blob'
            $source.Uri=$Context.Media.Blobs.Hpc.Uri
            $source.Sha256=$Context.Media.Blobs.Hpc.Sha256
        }
        $receipt=Invoke-McmRemote $Context $node Run10SqlMedia $source
        Assert-McmOk $receipt
        if ($receipt.node -cne $node -or $receipt.sha256 -ine '30D5949C3994812D93AEFF7DD518F5FB421E9BAF1A375F0CDD901831B32FE04F') {
            throw 'Mismatched Run 10 media receipt.'
        }
    }
    $Context.State.SqlOpen=$true
    Save-McmProgress $Context
    try {
        $null=Invoke-McmSiteStep $Context SQL01 EnableSqlInit @{ApproveTemporarySqlAdmin=$true}
        $answer=Invoke-McmRemote $Context SQL01 Run10SqlInit
        Assert-McmOk $answer
        if ($answer.databases -ne 7) { throw 'Incorrect catalog count.' }
    } finally { Revoke-McmSql $Context }
    Complete-McmCheckpoint $Context 'SQL01/Run10SqlInit'
}
