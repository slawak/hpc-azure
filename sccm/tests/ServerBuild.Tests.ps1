# CPU-only regression for the full-media role pins. File versions, hashes
# and Authenticode responses here are test doubles, never live evidence.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../Operations/Health.ps1"

function Get-HpcServerBin { $PSScriptRoot }
function Get-Item($LiteralPath,[switch]$Force,$ErrorAction) {
    $target = [IO.Path]::GetFileName($LiteralPath) -ceq $script:alter
    if ($target -and $script:fault -eq 'missing') { throw 'Missing file.' }
    $attrs = if ($target -and $script:fault -eq 'link') { [IO.FileAttributes]::ReparsePoint } else { 0 }
    $build = if ($target -and $script:fault -eq 'version') { 8363 } else { 8364 }
    [pscustomobject]@{
        Attributes=$attrs; PSIsContainer=$false
        VersionInfo=@{FileMajorPart=6; FileMinorPart=3; FileBuildPart=$build; FilePrivatePart=0}
    }
}
function Get-FileHash($LiteralPath,$Algorithm,$ErrorAction) {
    if ($Algorithm -cne 'SHA256') { throw 'Wrong algorithm.' }
    $leaf = [IO.Path]::GetFileName($LiteralPath)
    $pin = $script:pins[$leaf]
    if ($leaf -ceq $script:alter -and $script:fault -eq 'hash') { $pin = '0'*64 }
    [pscustomobject]@{Hash=$pin.ToUpperInvariant()}
}
function Get-AuthenticodeSignature($LiteralPath,$ErrorAction) {
    $leaf = [IO.Path]::GetFileName($LiteralPath)
    $script:checked += $leaf
    $result = [pscustomobject]@{Status='Valid'; SignerCertificate=@{Subject='CN=Microsoft Corporation, C=US'}}
    if ($leaf -ceq $script:alter) {
        if ($script:fault -eq 'signature') { $result.Status = 'NotTrusted' }
        if ($script:fault -eq 'publisher') { $result.SignerCertificate.Subject = 'CN=Microsoft Corporation Other' }
    }
    $result
}
$cases = @{
    HN = @('HpcScheduler.exe','HpcSchedulerCore.dll','HpcSessionCore.dll')
    CN = @('HpcNodeManager.exe','HpcServerVersion.dll','HpcManagementCore.dll')
}
$errors = @{
    missing='Missing file'; link='Invalid HPC binary path'; version='Unexpected full-install'
    hash='Unexpected full-install'; signature='Invalid Microsoft signature'; publisher='Invalid Microsoft signature'
}
foreach ($role in $cases.Keys) {
    $script:pins = Get-HpcServerBuildHashes $role
    $script:alter = ''
    $script:fault = ''
    $script:checked = @()
    $service = [IO.Path]::GetFileNameWithoutExtension($cases[$role][0])
    if ($pins.Count -ne 3 -or @($pins.Values | Where-Object { $_ -cnotmatch '^[a-f0-9]{64}\z' }).Count -or
        (Get-HpcBinaryBuild $service) -cne '6.3.8364.0' -or
        (Compare-Object $cases[$role] $script:checked -CaseSensitive)) {
        throw "Unexpected full media proof for $role."
    }
    foreach ($script:alter in $cases[$role]) {
        foreach ($script:fault in $errors.Keys) {
            try { $null = Get-HpcBinaryBuild $service }
            catch {
                if ($_.Exception.Message -notlike "$($errors[$script:fault])*") { throw }
                continue
            }
            throw "Accepted unexpected $script:fault on $script:alter."
        }
    }
}
'PASS three server files per role, 36 rejected file, hash, version and signature faults.'
