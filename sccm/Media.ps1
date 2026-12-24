# Shared full-media verification. Does not select a role or run setup.
function Expand-HpcFullMedia {
    param([string]$MediaPath,[string]$Workspace)
    # Copy to the protected local directory before verifying. Only this copy may be extracted.
    # https://github.com/slawak/hpc-azure/blob/4a2803e5d56b68637cb98c2aa9d1be0e1fcc36d8/research/medium.md
    $source = Get-Item -LiteralPath $MediaPath -Force -ErrorAction Stop
    if ($source.PSIsContainer -or $source.Name -ne 'v8364.zip' -or
        $source.FullName.StartsWith('\\') -or ($source.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        $source.Length -ne 1302621666) { throw 'Expected the local full v8364 ZIP.' }
    $zip = Join-Path $Workspace 'v8364.zip'
    [IO.File]::Copy($source.FullName,$zip)
    if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne
        '30d5949c3994812d93aeff7dd518f5fb421e9baf1a375f0cdd901831b32fe04f') {
        throw 'Full media digest mismatch.'
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $directory = Join-Path $Workspace 'media'
    [IO.Compression.ZipFile]::ExtractToDirectory($zip,$directory)
    $files = @{
        'setup.exe'                 = '92b9fb2714f4ff914957e237178511c01fc7dbb93d4b864f7599efd7db9bcc98'
        'setup/HpcSetupChainer.exe' = '8302c5f9b53e24820c7b2049847f8d2a17ed2d659256d98ed292c5f9820c781b'
        'setup/HpcServer_x64.msi'   = '8241cf0f63d9fee90b55064b6d9d1fb00e65693ab2e70f6b19df174d44c55a1e'
        'setup/HpcCompute_x64.msi'  = 'be17a4d319ac749c7ace57f7e4c57017682afeb6a88fa944b7b759c346419023'
        'setup/HpcClient_x64.msi'   = '2af4c4f61fb79e1caac37eb7aa9ee82e9e7956b1a7439ebec02f4b7567d9ec1c'
    }
    foreach ($name in $files.Keys) {
        $path = Join-Path $directory $name
        if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $files[$name]) {
            throw "Unexpected setup component $name."
        }
        $signature = Get-AuthenticodeSignature -LiteralPath $path
        if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(^|, )CN=Microsoft Corporation(,|$)') {
            throw "Invalid Microsoft signature for $name."
        }
    }
    Join-Path $directory 'setup.exe'
}
