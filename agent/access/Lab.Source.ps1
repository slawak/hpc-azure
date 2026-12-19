# Load only reviewed deployment files. Never import a Git config, CLI config,
# terraform state, backend, signed key, runner output or a plugin directory.
# Original release 6e97e41 plus the pinned Windows PowerShell PFX interoperability fix.
function Read-LabSource {
    param([Parameter(Mandatory)][string]$Source)
    $sourceItem = Get-Item -LiteralPath $Source -Force
    $pins = Get-Content -Raw -LiteralPath "$PSScriptRoot/Lab.files.json" | ConvertFrom-Json -AsHashtable
    $result = @{}
    $zip = $null
    $stream = $null
    $encoding = [Text.UTF8Encoding]::new($false,$true)
    try {
        if (!$sourceItem.PSIsContainer) {
            # Optional compatibility path. The current combined ZIP should be unpacked first.
            if ($sourceItem.Length -gt 2MB) { throw 'Expected original lab ZIP.' }
            $raw = [IO.File]::ReadAllBytes($sourceItem.FullName)
            $expected = '476e7f1025f492549e188b48bf85abee354b0888068b0a763569cdc952cb8913'
            if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($raw)) -ne $expected) {
                throw 'Unrecognized release. Use the reviewed checkout or original HPC8364-ADCS-Labor.zip.'
            }
            $stream = [IO.MemoryStream]::new($raw,$false)
            $zip = [IO.Compression.ZipArchive]::new($stream,[IO.Compression.ZipArchiveMode]::Read)
        }
        foreach ($name in $pins.Keys) {
            if ($name -cnotmatch '\A(Invoke-Lab\.ps1|\.gitignore|src/(?:guest/)?[A-Za-z0-9_-]+\.ps1|infra/(?:[A-Za-z0-9_-]+\.tf|\.terraform\.lock\.hcl))\z') {
                throw "Unexpected source path in reviewed inventory: $name"
            }
            if ($zip) {
                $entry = $zip.GetEntry("hpc-azure-ad/$name")
                if (!$entry) { throw "Missing $name in lab archive." }
                $inputFile = $entry.Open()
                $buffer = [IO.MemoryStream]::new()
                try { $inputFile.CopyTo($buffer); $data = $buffer.ToArray() }
                finally { $inputFile.Dispose(); $buffer.Dispose() }
                if ($name -ceq 'src/guest/Certificates.ps1') {
                    # The verified original ZIP predates the Windows runner fix.
                    # Never deploy its old guest import path. The current patch
                    # must pass the same pin check as an ordinary checkout.
                    $patched = Get-OperatorPath (Join-Path $PSScriptRoot "../../$name")
                    $data = [IO.File]::ReadAllBytes($patched)
                }
            } else {
                $path = Get-OperatorPath (Join-Path $sourceItem.FullName $name)
                $data = [IO.File]::ReadAllBytes($path)
            }
            if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($data)) -ne $pins[$name]) {
                throw "Runtime source differs from the reviewed lab release: $name"
            }
            $result[$name] = $encoding.GetString($data)
        }
        return $result
    } finally {
        if ($zip) { $zip.Dispose() }
        if ($stream) { $stream.Dispose() }
    }
}
