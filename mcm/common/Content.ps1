# Compatible with Windows PowerShell 5.1. No secret values belong in this tree.
function Get-McmFiles {
    @(
        'Invoke-Step.ps1','Invoke-Worker.ps1','Content.ps1'
        'guest/Cert.ps1','guest/Sql.ps1','guest/Hpc.ps1','guest/Runtime.ps1'
        'baseline/Main.ps1','baseline/Setup.ps1','baseline/Cluster.ps1','baseline/Database.ps1'
        'baseline/Certificates.ps1','baseline/RequestPolicy.ps1','baseline/Trust.ps1'
        'media/v8364.zip'
    )
}

function Get-McmPlanText {
    param([string]$Body,[string]$Revision)
    # Bind the original JSON bytes, not a serializer's reformatting on another host.
    if (!$Body.EndsWith('}') -or $Revision -cnotmatch '^[a-f0-9]{64}\z') { throw 'Malformed plan.' }
    $Body.Substring(0,$Body.Length-1) + ',"Revision":"' + $Revision + '"}'
}

function Test-McmContent {
    param([Parameter(Mandatory)][string]$SourcePath,[Parameter(Mandatory)][string]$ExpectedRevision)
    $source = Get-Item -LiteralPath $SourcePath -Force -ErrorAction Stop
    if (!$source.PSIsContainer -or ($source.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Expected a real package directory.'
    }
    $files = @(Get-McmFiles)
    $expected = $files + @('Manifest.json','Plan.json')
    # Never descend through a symlink. Block stray export files, PFX and client credentials.
    $actual = @()
    foreach ($sub in '','guest','baseline','media') {
        $path = if ($sub) { Join-Path $SourcePath $sub } else { $SourcePath }
        foreach ($item in Get-ChildItem -LiteralPath $path -Force -ErrorAction Stop) {
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Package contains a reparse point.' }
            if ($item.PSIsContainer) {
                if ($sub -or $item.Name -cnotin 'guest','baseline','media') { throw 'Unapproved package directory.' }
            } elseif ($sub) { $actual += "$sub/$($item.Name)" }
            else { $actual += $item.Name }
        }
    }
    if ($actual.Count -ne $expected.Count -or @($actual | Where-Object { $_ -cnotin $expected }).Count) {
        throw 'Package file list differs from the allowlist.'
    }
    $manifestPath = Join-Path $SourcePath 'Manifest.json'
    $digest = (Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($ExpectedRevision -cne $digest) { throw 'Wrong content revision.' }
    $manifest = Get-Content -Raw -Encoding UTF8 -LiteralPath $manifestPath | ConvertFrom-Json
    $expectedText = Get-McmPlanText $manifest.Body $digest
    $planText = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $SourcePath 'Plan.json')
    if ($expectedText -cne $planText) { throw 'Plan does not belong to this revision.' }
    foreach ($file in $files) {
        $path = Join-Path $SourcePath $file
        $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        if ($manifest.Hashes.$file -ne $hash) { throw "Corrupt content file $file." }
        if ($file -eq 'media/v8364.zip' -and
            $hash -ne '30d5949c3994812d93aeff7dd518f5fb421e9baf1a375f0cdd901831b32fe04f') {
            throw 'Not the reviewed 8364 full media.'
        }
    }
}
