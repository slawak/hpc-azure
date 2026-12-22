#requires -Version 7.4
using namespace System.Security.Cryptography
using namespace System.Security.Cryptography.X509Certificates
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/Fixtures.ps1"
. "$PSScriptRoot/../../src/Azure.ps1"
. "$PSScriptRoot/../../src/Workflow.ps1"
. "$PSScriptRoot/../common/Plan.ps1"
. "$PSScriptRoot/../bootstrap/Controller.ps1"
. "$PSScriptRoot/../common/Operator.ps1"

$tf = New-TestInventory
$lab = $tf.lab.value
$lab | Add-Member -NotePropertyMembers @{sql_admin='';head_principal_id=''}
$dir = [IO.Directory]::CreateTempSubdirectory('hpc08-ad-').FullName
$ctx = @{
    Lab=$lab; Directory=$dir; Transport=@{}; Credentials=$tf.credentials.value; HeadClientId=''
    Journal=@{recipients=@{}; restart=@{}; certs=@{}; done=@(); phase='site'}
}
$keys=@{}
$actions=[Collections.Generic.List[string]]::new()
function Invoke-LabArm {
    param($Method,$Uri,$Subscription)
    if ($Method -ne 'GET' -or $Subscription -ne $lab.subscription_id -or
        $Uri -notmatch 'hpcmcm08-01234567-(cm01|sql01)\?api-version=2025-04-01$') { throw 'Unexpected ARM operation.' }
    $name = $Matches[1].ToUpperInvariant()
    [pscustomobject]@{properties=@{vmId=$lab.vm_ids.$name;osProfile=@{computerName=$name};provisioningState='Succeeded'}}
}
function Restart-LabVM {
    param($Context,$Node)
    $actions.Add("$Node/Restart")
}
function Invoke-GuestCommand {
    param($Context,$Node,$Config,[hashtable]$Values=@{})
    $action = $Config.action
    $actions.Add("$Node/$action")
    $uri = Get-LabVmUri $Context.Lab $Node
    $body = New-GuestSource $Config -HasEnvelope:($Values.Count -gt 0)
    $null = [scriptblock]::Create($body)
    if ($Node -in 'CM01','SQL01','DC01') {
        if ($body.StartsWith('param(') -ne ($Values.Count -gt 0)) { throw 'Unexpected Run Command parameter.' }
        if (!$body.Contains('Start-McmJoin $config $Envelope') -or !$uri.EndsWith($lab.vm_names.$Node)) { throw 'Missing bootstrap adapter.' }
    } elseif ($body.Contains('Start-McmJoin')) { throw 'MCM bootstrap adapter leaked out of scope.' }
    if ($action -in 'Transport','HpcTransport') {
        $rsa = [RSA]::Create(2048)
        try {
            $r=[CertificateRequest]::new("CN=$action-$($lab.lab_id)-$Node",$rsa,[HashAlgorithmName]::SHA256,[RSASignaturePadding]::Pkcs1)
            $cert=$r.CreateSelfSigned([datetimeoffset]::UtcNow.AddMinutes(-2),[datetimeoffset]::UtcNow.AddDays(1))
            $keys["$Node/$action"]=$cert
            return [pscustomobject]@{der=[Convert]::ToBase64String($cert.RawData)}
        } finally { $rsa.Dispose() }
    }
    if ($action -eq 'Directory' -and ($Values.admin_password -cne $ctx.Credentials.mcm_admin_password -or
        $Values.join_password -cne $ctx.Credentials.mcm_join_password)) { throw 'Wrong site credentials.' }
    if ($action -eq 'DomainJoin') {
        if ($Values.join_password -cne $ctx.Credentials.mcm_join_password -or $Values.Count -ne 1) { throw 'Wrong join credentials.' }
        return [pscustomobject]@{boot='100';reboot=$true}
    }
    if ($action -eq 'Boot') { return [pscustomobject]@{boot='200'} }
    if ($action -notin 'Directory','Member','Seal') { throw 'Unexpected bootstrap action.' }
    [pscustomobject]@{ready=$true}
}
function Read-FixtureEnvelope($Entry,$Cert) {
    $cms = [Pkcs.EnvelopedCms]::new()
    $cms.Decode([Convert]::FromBase64String($Entry.envelope))
    $cms.Decrypt([X509Certificate2Collection]::new($Cert))
    [Text.Encoding]::UTF8.GetString($cms.ContentInfo.Content) | ConvertFrom-Json
}
try {
    Assert-Blocked { Assert-McmPrivatePath $PSScriptRoot -Directory } 'outside'
    Assert-Blocked { Assert-McmPrivatePath $HOME -Directory } 'dedicated'
    if (!$IsWindows) {
        $check = "$dir/test-file"
        [IO.File]::WriteAllText($check,'fixture')
        [IO.File]::SetUnixFileMode($check,[IO.UnixFileMode]'UserRead,UserWrite,OtherRead')
        Assert-Blocked { Assert-McmPrivatePath $check } 'Restrict'
        [IO.File]::SetUnixFileMode($check,[IO.UnixFileMode]'UserRead,UserWrite')
        if ((Assert-McmPrivatePath $check) -ne $check) { throw 'Private path rejected.' }
    }
    Initialize-McmMembers $ctx
    if (($actions -join ',') -cne ('DC01/Transport,DC01/Directory,CM01/Transport,CM01/DomainJoin,CM01/Restart,CM01/Boot,CM01/Member,' +
        'SQL01/Transport,SQL01/DomainJoin,SQL01/Restart,SQL01/Boot,SQL01/Member,DC01/Seal')) { throw "Wrong order $actions" }
    $actions.Clear()
    Initialize-McmMembers $ctx
    if (($actions -join ',') -cne 'CM01/Member,SQL01/Member,DC01/Seal') { throw 'Reopened site delegation.' }
    Assert-Blocked { Get-LabVmUri $lab CM01 } 'ValidateSet|belong|argument'
    $run = [guid]::NewGuid().ToString('N')
    Export-McmAccess $ctx $run
    foreach ($node in 'HN01','CN01','CN02') {
        $text = [IO.File]::ReadAllText("$dir/access/$node/access.cms.json")
        if ($text.Contains($ctx.Credentials.setup_password) -or $text.Contains($ctx.Credentials.job_password)) { throw 'Unprotected credential.' }
        $entry=$text | ConvertFrom-Json
        $outer=Read-FixtureEnvelope $entry $keys["$node/Transport"]
        if ($outer.setup_password -cne $ctx.Credentials.setup_password -or $outer.runId -cne $run -or
            $outer.node -cne $node -or $outer.lab -cne $lab.lab_id) { throw 'Bad SYSTEM delivery.' }
        $inner=Read-FixtureEnvelope $outer.worker $keys["$node/HpcTransport"]
        if ($inner.runId -cne $run -or $inner.node -cne $node -or $inner.lab -cne $lab.lab_id) { throw 'Bad worker delivery.' }
        if ($node -eq 'HN01') {
            if ($inner.job_password -cne $ctx.Credentials.job_password -or
                $inner.admin_password -cne $ctx.Credentials.setup_password) { throw 'Missing HPC secrets.' }
        } elseif ($inner.PSObject.Properties['job_password'] -or $inner.PSObject.Properties['admin_password']) {
            throw 'Unexpected job password on compute.'
        }
    }
    Write-Host 'PASS generated bootstrap scripts, restricted scope, two joins/restarts, sealed replay and nested CMS delivery'
} finally {
    foreach ($cert in $keys.Values) { $cert.Dispose() }
    Remove-Item -Recurse -Force -LiteralPath $dir
}
