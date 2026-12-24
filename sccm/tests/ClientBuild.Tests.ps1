#requires -Version 7.4
# Release construction and offline publication. No store, signer or Windows dependencies.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root = Split-Path -Parent $PSScriptRoot
. "$root/ConfigMgr/Client.ps1"
function Reject([scriptblock]$Test) {
    try { $null = & $Test } catch { return }
    throw "Invalid case accepted: $Test"
}
$p = "$root/examples/Client.json"
$site = Read-HpcJson "$root/examples/Site-Client.json"
$preview = & "$root/Build.ps1" -ClientPath $p -CheckOnly
if (($preview.Packages -join ',') -cne 'Client' -or $preview.MediaChecked) { throw 'Unexpected client dependencies.' }
foreach ($change in @(
    { $c | Add-Member Password bogus }, { $c | Add-Member Computes 'Node' },
    { $c.Client=$c.Head }, { $c.HeadAddress=$c.SqlAddress }, { $c.SqlPort='1433' },
    { $c.SqlServer='CL01.hpc.test' }, { $c.NetBios=$c.Client }, { $c.RootSha256=@() },
    { $c.RootSha256=@('bad') }, { $c.RootSha256=@('0'*64) }, { $c.Domain='..\test' },
    { $c.ClientAddress='127.0.0.1' }, { $c.ClientAddress='172.18.11.032' }
)) {
    $c = Read-HpcJson $p
    & $change
    Reject { Assert-HpcClientProfile $c }
}
Reject { & "$root/Build.ps1" -ClientPath $p -CheckOnly -MediaPath $p }
Reject { & "$root/Build.ps1" -ClientPath $p -ClusterPath $p -CheckOnly }
Reject { & "$root/Build.ps1" -ClientPath $p }

# Substitute inert media and a local test double in a disposable copy only.
# Keep the real builder, path whitelist, manifest, publication reader and hashes.
$temp = [IO.Directory]::CreateTempSubdirectory('hpc-build-check')
$priorOS=$env:OS
try {
    $work = $temp.FullName
    foreach ($folder in 'Client','ConfigMgr','Setup','Management','Operations') {
        Copy-Item -LiteralPath "$root/$folder" -Destination $work -Recurse
    }
    Get-ChildItem -LiteralPath $root -File -Filter '*.ps1' | Copy-Item -Destination $work
    $media = Join-Path $work 'dummy.zip'
    [IO.File]::WriteAllText($media,'inert fixture')
    $build = [IO.File]::ReadAllText("$work/Build.ps1")
    $build = $build.Replace('30d5949c3994812d93aeff7dd518f5fb421e9baf1a375f0cdd901831b32fe04f',(Get-HpcDigest $media))
    [IO.File]::WriteAllText("$work/Build.ps1",$build)
    $env:OS='Windows_NT'
    $signingId='e'*40
    function Get-Item($LiteralPath,[switch]$Force) {
        if ($LiteralPath -like 'Cert:*') {
            return [pscustomobject]@{
                Thumbprint=$signingId; HasPrivateKey=$true; RawData=[byte[]](3,5,7)
                Extensions=@{'2.5.29.37'=@{EnhancedKeyUsages=@{Value='1.3.6.1.5.5.7.3.3'}}}
            }
        }
        Microsoft.PowerShell.Management\Get-Item -LiteralPath $LiteralPath -Force:$Force
    }
    function Set-AuthenticodeSignature($FilePath,$Certificate,$HashAlgorithm) {
        if ($HashAlgorithm -cne 'SHA256' -or $Certificate.Thumbprint -ne $signingId) { throw 'Wrong signer.' }
        [IO.File]::AppendAllText($FilePath,"`n# test only",[Text.Encoding]::Unicode)
        [pscustomobject]@{Status='Valid';SignerCertificate=$Certificate}
    }
    $params = @{MediaPath=$media;SigningThumbprint=$signingId;OutputDirectory="$work/client-release"}
    $r = & "$work/Build.ps1" @params -ClientPath $p
    $pub = Publish-HpcClient -Site $site -SourceRoot $r.Path -ReleaseSha256 $r.ReleaseSha256 -CheckOnly
    $kit = "$work/client-release/UserCheck"
    $tools = Confirm-HpcContent $kit $r.UserCheckSha256
    if ($pub.Node -cne 'CL01' -or $tools.Kind -cne 'UserCheck' -or $tools.Files.Count -ne 6 -or
        $tools.Files.Path -contains 'v8364.zip' -or $r.ProfileSha256 -cne (Get-HpcDigest "$kit/Client.json") -or
        $r.ProfileSha256 -cne (Get-HpcDigest "$work/client-release/Client/Client.json") -or
        (Test-Path "$work/client-release/Operations") -or (Test-Path "$work/client-release/Management")) {
        throw 'Mixed client release or inconsistent verification kit.'
    }
    Reject { & "$work/Build.ps1" @params -ClientPath $p }
    [IO.File]::AppendAllText("$kit/Client/Access.ps1",'x')
    Reject { Confirm-HpcContent $kit $r.UserCheckSha256 }
    $params.OutputDirectory="$work/server-release"
    $r = & "$work/Build.ps1" @params -ClusterPath "$root/examples/Cluster.json"
    $null = Read-HpcPublication $r.Path $r.ReleaseSha256
    if (Test-Path "$work/server-release/Client") { throw 'Server build must not deploy clients.' }
    $policy=[pscustomobject]@{
        RunId='a'*32;Expires=[datetimeoffset]::UtcNow.AddHours(12).ToUnixTimeSeconds();Thumbprint='b'*40
        Previous=(Read-HpcJson "$work/server-release/Release.json")
    }
    foreach ($role in 'Server','Client') {
        $params.OutputDirectory="$work/$role-R2"
        if ($role -eq 'Server') {
            $r=& "$work/Build.ps1" @params -ClusterPath "$root/examples/Cluster.json" -Maintenance $policy
            $pub=Read-HpcPublication $r.Path $r.ReleaseSha256
            $kinds='Management','Operations','Setup'
        } else {
            $policy.Previous=Read-HpcJson "$work/client-release/Release.json"
            $r=& "$work/Build.ps1" @params -ClientPath $p -Maintenance $policy
            $pub=Read-HpcClientPublication $r.Path $r.ReleaseSha256
            $kinds='Client'
        }
        foreach ($kind in $kinds) {
            $m=Confirm-HpcContent "$($r.Path)/$kind" $pub.Release.$kind.Revision
            if ($pub.Release.Build -cne '6.3.8364.0' -or $m.Maintenance.Revision -ne 2 -or
                $m.Maintenance.Previous -cne $policy.Previous.$kind.Revision -or
                $m.Maintenance.Previous -ceq $pub.Release.$kind.Revision -or
                'Invoke-Lifecycle.ps1' -cnotin $m.Files.Path -or 'Lifecycle.ps1' -cnotin $m.Files.Path -or
                [IO.File]::ReadAllLines("$($r.Path)/ReleaseApproval.ps1")[0] -cne "# Release SHA256 $($r.ReleaseSha256)") {
                throw 'Missing second revision or approval.'
            }
        }
        [IO.File]::AppendAllText("$($r.Path)/$kind/Lifecycle.ps1",'x')
        Reject { Confirm-HpcContent "$($r.Path)/$kind" $pub.Release.$kind.Revision }
    }
    $policy.Expires=0
    Reject { & "$work/Build.ps1" -ClientPath $p -Maintenance $policy -CheckOnly }
    'PASS signed second revision with identical build and explicit predecessor, policy expiry and tamper rejection.'

    'PASS client and server release layouts, mock signer and media, offline publication, kit tamper and profile rejection.'
} finally {
    $env:OS=$priorOS
    $temp.Delete($true)
}
