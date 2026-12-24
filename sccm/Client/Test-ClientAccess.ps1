#requires -Version 5.1
# Run in a fresh interactive standard-user session. Never a SYSTEM task sequence.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$KitSha256,
    [Parameter(Mandatory)][string]$ProfileSha256,
    [Parameter(Mandatory)][string]$Account,
    [ValidateSet('Connect','Submit','ReadJob','ExpectDenied')][string]$Mode='Connect',
    [string]$Token,
    [ValidateSet('Pinned','Automatic','Multi','Sweep')][string]$Scenario,
    [string[]]$Computes,
    [string]$Target,
    [pscredential]$Credential
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# Start this authenticated entry point from a read-only kit. Do not execute
# even Common.ps1 before checking the independently approved manifest. Keep
# the fixed files open read-only while loading the scripts and profile.
$kit = [IO.Path]::GetDirectoryName($PSScriptRoot)
$ProfilePath = [IO.Path]::Combine($kit,'Client.json')
$files = 'Common.ps1','Client.json','Client/Test-ClientAccess.ps1','Client/Profile.ps1','Client/Install.ps1','Client/Access.ps1'
$opened = @{}
try {
    foreach ($path in $kit,$PSScriptRoot) {
        if ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint) { throw 'Indirect user kit.' }
    }
    foreach ($name in @('Manifest.json') + $files) {
        $file = [IO.FileInfo]::new([IO.Path]::Combine($kit,$name))
        if (!$file.Exists -or $file.Length -gt 4MB -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Invalid user kit file.'
        }
        $opened[$name] = $file.OpenRead()
    }
    $hash = (Microsoft.PowerShell.Utility\Get-FileHash -InputStream $opened['Manifest.json'] -Algorithm SHA256).Hash
    if ($KitSha256 -cnotmatch '\A[0-9a-f]{64}\z' -or $hash -ine $KitSha256) { throw 'Unapproved user kit.' }
    $manifest = [IO.File]::ReadAllText([IO.Path]::Combine($kit,'Manifest.json')) | Microsoft.PowerShell.Utility\ConvertFrom-Json
    $common = @($manifest.Files | Where-Object { $_.Path -ieq 'Common.ps1' })
    if ($manifest.Kind -cne 'UserCheck' -or $manifest.Files.Count -ne $files.Count -or
        @($files | Where-Object { $_ -cnotin $manifest.Files.Path }).Count -or $common.Count -ne 1 -or
        $common[0].Hash -isnot [string] -or $common[0].Hash -cnotmatch '\A[0-9a-f]{64}\z' -or
        (Microsoft.PowerShell.Utility\Get-FileHash -InputStream $opened['Common.ps1'] -Algorithm SHA256).Hash -ine $common[0].Hash) {
        throw 'Invalid user kit or helper digest.'
    }
    . "$kit\Common.ps1"
    $null = Confirm-HpcContent $kit $KitSha256
    . "$PSScriptRoot\Profile.ps1"
    . "$PSScriptRoot\Install.ps1"
    . "$PSScriptRoot\Access.ps1"
    if ($ProfileSha256 -notmatch '\A[0-9a-f]{64}\z' -or (Get-HpcDigest $ProfilePath) -ne $ProfileSha256) {
        throw 'Use an independently approved client profile hash.'
    }
    $profileData = Read-HpcJson $ProfilePath
    if ((Get-HpcDigest $ProfilePath) -ne $ProfileSha256) { throw 'Profile changed during read.' }
} finally {
    foreach ($stream in $opened.Values) { $stream.Dispose() }
}
Assert-HpcClientProfile $profileData
Assert-HpcClientUser $profileData $Account
Assert-HpcClientTrust -Profile $profileData
Assert-HpcClientInstalled -Profile $profileData
Invoke-HpcClientProbe -Profile $profileData -Account $Account -Mode $Mode -Token $Token `
    -Scenario $Scenario -Computes $Computes -Target $Target -Credential $Credential
