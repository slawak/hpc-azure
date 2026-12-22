# Static, optional check. Never load or execute code from the archive.
# pwsh -NoProfile -File ./tests/Media.Tests.ps1 -Path <zip> [-CheckAuthenticode]
# https://www.microsoft.com/en-us/download/details.aspx?id=108895
# The reference values come from the inspected download, see ../research/medium.md.
[CmdletBinding()]
param([string]$Path, [switch]$CheckAuthenticode)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (!$Path -and !$CheckAuthenticode) {
    Write-Output 'SKIP media: pass -Path to check a local copy of the full v8364 ZIP.'
    return
}
if (!$Path) { throw 'A local ZIP path is required.' }
if ($CheckAuthenticode -and [Environment]::OSVersion.Platform -ne 'Win32NT') {
    throw 'Get-AuthenticodeSignature requires Windows. Omit -CheckAuthenticode for offline checks.'
}
Add-Type -AssemblyName System.IO.Compression
$zipHash = '30d5949c3994812d93aeff7dd518f5fb421e9baf1a375f0cdd901831b32fe04f'
$hashes = [ordered]@{
    'setup.exe'                      = '92b9fb2714f4ff914957e237178511c01fc7dbb93d4b864f7599efd7db9bcc98'
    'setup/HpcSetupChainer.exe'      = '8302c5f9b53e24820c7b2049847f8d2a17ed2d659256d98ed292c5f9820c781b'
    'setup/HpcServer_x64.msi'        = '8241cf0f63d9fee90b55064b6d9d1fb00e65693ab2e70f6b19df174d44c55a1e'
    'setup/HpcCompute_x64.msi'       = 'be17a4d319ac749c7ace57f7e4c57017682afeb6a88fa944b7b759c346419023'
    'setup/HpcClient_x64.msi'        = '2af4c4f61fb79e1caac37eb7aa9ee82e9e7956b1a7439ebec02f4b7567d9ec1c'
    'setup/CreateHpcCertificate.ps1' = '1449e50ec1ab0fb0bba5b61d822a66f29d0d5669b9f3441cdb3fbb0d2fbc91f4'
    'setup/SetupHpcDatabase.ps1'     = '7420921b140641ed3f78798c51753920c05cdfa6111183c02d6cf76f2e043177'
}

function Read-MediaBytes {
    param([IO.Compression.ZipArchive]$Archive, [string]$Name)
    $source = $Archive.GetEntry($Name).Open()
    $buffer = [IO.MemoryStream]::new()
    try {
        $source.CopyTo($buffer)
        return ,$buffer.ToArray()
    } finally {
        $buffer.Dispose()
        $source.Dispose()
    }
}

# Hash first, then reopen entries through the very same read-only file handle.
$file = [IO.File]::OpenRead((Resolve-Path -LiteralPath $Path).ProviderPath)
$archive = $null
$temp = $null
try {
    if ($file.Length -ne 1302621666) { throw 'Unexpected v8364 ZIP size.' }
    if ((Get-FileHash -InputStream $file -Algorithm SHA256).Hash -ne $zipHash) {
        throw 'ZIP SHA256 mismatch.'
    }
    $file.Position = 0
    $archive = [IO.Compression.ZipArchive]::new($file, [IO.Compression.ZipArchiveMode]::Read)
    if ($archive.Entries.Count -ne 372) { throw 'Unexpected ZIP entry count.' }
    Write-Output 'PASS full v8364 ZIP size, SHA256 and 372 entries.'
    if ($CheckAuthenticode) {
        $temp = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N')))
    }
    foreach ($name in $hashes.Keys) {
        $stream = $archive.GetEntry($name).Open()
        try {
            if ((Get-FileHash -InputStream $stream -Algorithm SHA256).Hash -ne $hashes[$name]) {
                throw "Unexpected SHA256 for $name."
            }
        } finally { $stream.Dispose() }
        if ($CheckAuthenticode) {
            $target = Join-Path $temp.FullName ([IO.Path]::GetFileName($name))
            [IO.File]::WriteAllBytes($target, (Read-MediaBytes $archive $name))
            $sig = Get-AuthenticodeSignature -LiteralPath $target
            if ($sig.Status -ne 'Valid' -or
                $sig.SignerCertificate.Subject -notmatch '(^|, )CN=Microsoft Corporation(,|$)') {
                throw "Authenticode failed for $name."
            }
            if ($name -eq 'setup.exe' -and [Diagnostics.FileVersionInfo]::GetVersionInfo($target).FileVersion -ne '6.3.8364.0') {
                throw 'Unexpected Windows setup.exe FileVersion.'
            }
        }
    }
    Write-Output 'PASS seven component SHA256 checks.'
    if ($CheckAuthenticode) { Write-Output 'PASS seven Windows Microsoft Authenticode checks.' }
    else { Write-Output 'SKIP Windows Authenticode. Use -CheckAuthenticode on Windows.' }

    # FileVersionInfo does not expose a native Windows PE version on all Unix hosts.
    $setup = [Text.Encoding]::Unicode.GetString((Read-MediaBytes $archive 'setup.exe'))
    if ($setup -cnotmatch 'FileVersion\x00+6\.3\.8364\.0\x00') { throw 'Missing setup.exe version in PE strings.' }
    # Embedded UTF-16LE usage strings start at both even and odd byte offsets.
    $bytes = Read-MediaBytes $archive 'setup/HpcSetupChainer.exe'
    $text = [Text.Encoding]::Unicode.GetString($bytes) + "`n" + [Text.Encoding]::Unicode.GetString($bytes, 1, $bytes.Length - 1)
    $head = [regex]::Match($text, 'Setup\.exe -Unattend -HeadNode \{[ -~]+').Value
    foreach ($flag in 'Mgmt','Schd','Rpt','Diag','Mon','HAStorage','HAWitness') {
        if (!$head.Contains("-${flag}DbConStr:<string>")) { throw "Missing $flag in single-head setup usage." }
    }
    if (!$head.Contains('-SSLThumbprint:<string>') -or
        !$text.Contains('Setup.exe -Unattend {-ComputeNode:<string>')) { throw 'Missing certificate or compute usage.' }
    Write-Output 'PASS setup.exe 6.3.8364.0, single-head SQL flags, certificate and compute usage.'

    $client = 'Setup.exe -Unattend -Client [-InstallDir:<string>] ' +
        '[-CertificateValidation:<SkipCNCheck|SkipCACNCheck|CheckCACN>] [-CACertificate:<string>]'
    $options = 'REBOOT=ReallySuppress INSTALLLEVEL=100 MICROSOFTUPDATE={0} CERTSECOPTION="#{1}" INSTALLDIR="{2}"'
    if (!$text.Contains($client) -or !$text.Contains($options)) { throw 'Missing client usage or MSI options.' }
    Write-Output 'PASS 8364 -Client, CheckCACN, INSTALLLEVEL=100 and CERTSECOPTION in embedded setup strings.'

    [xml]$config = [Text.Encoding]::UTF8.GetString((Read-MediaBytes $archive 'setup/HpcSetupChainer.exe.config'))
    $provider = $config.SelectSingleNode("/configuration/SqlAuthenticationProviders/providers/add[@name='Active Directory Interactive']")
    if (!$provider -or $provider.type -cne 'Microsoft.Azure.Services.AppAuthentication.SqlAppAuthenticationProvider, Microsoft.Azure.Services.AppAuthentication' -or
        !$text.Contains('UID=AnyString;Authentication=Active Directory Interactive;')) {
        throw 'Unexpected SQL provider or managed identity connection template.'
    }
    Write-Output 'PASS registered AppAuthentication SQL provider and embedded connection template.'
} finally {
    if ($archive) { $archive.Dispose() }
    $file.Dispose()
    if ($temp) { Remove-Item -LiteralPath $temp.FullName -Recurse -Force }
}
