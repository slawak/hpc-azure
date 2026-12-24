# SQL01 only. Fetch and check the full Microsoft medium before opening the grant.
function Invoke-Run10DatabaseGuest($Request) {
    if ($Request.Node -cne 'SQL01' -or $env:COMPUTERNAME -cne 'SQL01' -or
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
        Save-McmArchive 'https://download.microsoft.com/download/382cfed8-60e9-49d3-b98f-56e7d7da7dca/HPCPack2019Update3-Full-v8364.zip' $zip $pin
        return [pscustomobject]@{ready=$true}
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
    Assert-McmOk (Invoke-McmRemote $Context SQL01 Run10SqlMedia)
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
