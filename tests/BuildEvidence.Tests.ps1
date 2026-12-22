#requires -Version 7.4
# Optional paths are the Bin subdirectories of extracted x64 MSIs and the
# extracted KB5134825 cabinet. No installer or extracted code is run.
[CmdletBinding()]
param(
    [string]$ServerBin,[string]$ClientBin,[string]$PatchDir,
    [string]$PreviousServerBin,[string]$PreviousClientBin,
    [switch]$CheckAuthenticode
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../src/guest/Main.ps1"
. "$PSScriptRoot/../src/ClientExport.ps1"

$roles = [ordered]@{HN='HN01';CN='CN01';Client='CL01'}
$fullOnly = @{
    HN=@('HpcScheduler.exe')
    CN=@('HpcNodeManager.exe')
    Client=@('job.exe','ccppsh.dll','Microsoft.Hpc.Scheduler.dll','HpcJobManager.exe')
}
function Expect-Rejection([scriptblock]$Body,[string]$Pattern) {
    try { $null = & $Body }
    catch {
        if ($_.Exception.Message -like $Pattern) { return }
        throw
    }
    throw "Expected rejection $Pattern."
}

if ($ServerBin -or $ClientBin -or $PatchDir -or $PreviousServerBin -or $PreviousClientBin -or $CheckAuthenticode) {
    if (!$ServerBin -or !$ClientBin -or !$PatchDir) { throw 'Supply ServerBin, ClientBin and PatchDir together.' }
    if ([bool]$PreviousServerBin -ne [bool]$PreviousClientBin) { throw 'Supply both 8363 directories.' }
    if ($CheckAuthenticode -and !$IsWindows) { throw 'Real Authenticode validation requires Windows.' }
    $patch = (Resolve-Path -LiteralPath $PatchDir).ProviderPath
    $matched = 0
    foreach ($role in $roles.Keys) {
        $bin = if ($role -eq 'Client') { $ClientBin } else { $ServerBin }
        $old = if ($role -eq 'Client') { $PreviousClientBin } else { $PreviousServerBin }
        $full = Get-HpcFullInstallHashes $role
        $shared = Get-HpcBuildHashes $role
        foreach ($name in $full.Keys) {
            $file = Get-Item -LiteralPath (Join-Path $bin $name)
            if ($file.VersionInfo.FileVersion -cne '6.3.8364.0' -or
                (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash -ne $full[$name]) {
                throw "Wrong 8364 file $name."
            }
            if ($old) {
                $prior = Get-Item -LiteralPath (Join-Path $old $name)
                if ($prior.VersionInfo.FileVersion -cne '6.3.8363.0' -or
                    (Get-FileHash -LiteralPath $prior.FullName -Algorithm SHA256).Hash -eq $full[$name]) {
                    throw "Wrong 8363 reference $name."
                }
            }
            $entry = Join-Path $patch $name
            if ($shared.ContainsKey($name)) {
                if ((Get-FileHash -LiteralPath $entry -Algorithm SHA256).Hash -ne $shared[$name]) {
                    throw "KB5134825 mismatch for $name."
                }
                $matched++
            } elseif (Test-Path -LiteralPath $entry) { throw "Unexpected patch file $name." }
        }
        if ($CheckAuthenticode) { $null = Confirm-HpcFullInstall -Role $role -Bin $bin }
    }
    if ($matched -ne 7) { throw 'Expected seven shared DLLs.' }
    Write-Host "PASS 13 full-installation files, 7 KB matches and 6 exclusions. Compared 8363=$([bool]$PreviousServerBin), Authenticode=$CheckAuthenticode."
}

# Check the actual guest helper and the independent controller contract even
# in CI without Windows, installation media or a live agent.
$sim=@{pins=@{};target='';fault='';signed=@()}
function Get-Item($LiteralPath,[switch]$Force) {
    $name = Split-Path $LiteralPath -Leaf
    $attrs = [IO.FileAttributes]::Normal
    $build = 8364
    if ($name -eq $sim.target) {
        switch ($sim.fault) {
            'old' { $build = 8363 }
            'missing' { throw 'Missing file.' }
            'link' { $attrs = [IO.FileAttributes]::ReparsePoint }
        }
    }
    @{Attributes=$attrs;VersionInfo=@{FileMajorPart=6;FileMinorPart=3;FileBuildPart=$build;FilePrivatePart=0}}
}
function Get-FileHash($LiteralPath,$Algorithm) {
    $name = Split-Path $LiteralPath -Leaf
    if ($Algorithm -cne 'SHA256' -or !$sim.pins.ContainsKey($name)) { throw 'Unexpected hash request.' }
    if ($name -eq $sim.target -and $sim.fault -eq 'hash') { return @{Hash='0'*64} }
    @{Hash=$sim.pins[$name]}
}
function Get-AuthenticodeSignature($LiteralPath) {
    $name = Split-Path $LiteralPath -Leaf
    $sim.signed += $name
    $status = if ($name -eq $sim.target -and $sim.fault -eq 'unsigned') { 'NotSigned' } else { 'Valid' }
    @{Status=$status;SignerCertificate=@{Subject='CN=Microsoft Corporation'}}
}
foreach ($role in $roles.Keys) {
    $sim.pins = Get-HpcFullInstallHashes $role
    $sim.signed = @()
    $sim.fault = ''
    $shared = Get-HpcBuildHashes $role
    $expected = @($shared.Keys) + $fullOnly[$role]
    if (Compare-Object $expected @($sim.pins.Keys) -CaseSensitive) { throw 'Full-installation file set drift.' }
    $build = Confirm-HpcFullInstall $role $PSScriptRoot
    if (Compare-Object $expected $sim.signed -CaseSensitive) { throw 'Incomplete signature check.' }
    $reply = @{version=$build.version;role=$role;verified_files=$build.files} | ConvertTo-Json | ConvertFrom-Json
    $reviewed = @(Get-Run09BuildFiles $roles[$role] $reply)
    if (Compare-Object $expected $reviewed -CaseSensitive) { throw 'Controller and guest disagree.' }

    # The patch DLLs alone never establish a successful full installation.
    $reply.verified_files = @($shared.Keys)
    Expect-Rejection { Get-Run09BuildFiles $roles[$role] $reply } '*build evidence*'
    foreach ($name in $expected) {
        $sim.target=$name
        foreach ($fault in 'old','hash','link','missing','unsigned') {
            $sim.fault=$fault
            $pattern = switch ($fault) {
                'missing' { '*Missing file*' }
                'unsigned' { '*Authenticode*' }
                default { '*binary*' }
            }
            Expect-Rejection { Confirm-HpcFullInstall $role $PSScriptRoot } $pattern
        }
    }
}
Expect-Rejection { Confirm-HpcFullInstall Web $PSScriptRoot } '*Role*'
Write-Host 'PASS 8364 role evidence, simulated old, changed, linked, missing and unsigned binaries, partial update rejected'
