# Windows PowerShell 5.1 on CM01, PowerShell 7.4+ on the operator.
# Compare the digest through a trusted channel independent of the copied files.
[CmdletBinding(DefaultParameterSetName='Measure')]
param(
    [Parameter(Mandatory)][string]$SourcePath,
    [Parameter(Mandatory)][ValidateSet('Access','Probe','Issue')][string]$Phase,
    [Parameter(Mandatory,ParameterSetName='Measure')][switch]$Measure,
    [Parameter(Mandatory,ParameterSetName='Install')][ValidatePattern('\A[0-9a-fA-F]{64}\z')][string]$ExpectedSha256
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$files = switch ($Phase) {
    Access { 'access' }
    Probe  { 'probe' }
    Issue  { 'revoked','stage-v1','stage-v2' }
}
# Read exactly the files whose bytes will be written, in canonical order.
$items = [ordered]@{}
$sha = [Security.Cryptography.SHA256]::Create()
try {
    $rows = foreach ($node in 'HN01','CN01','CN02') {
        foreach ($file in $files) {
            $name = "$node/$file.cms.json"
            $entry = Get-Item -LiteralPath (Join-Path $SourcePath $name) -Force
            if ($entry.PSIsContainer -or ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
                $entry.Length -gt 65536) { throw 'Unexpected handoff file.' }
            $bytes = [IO.File]::ReadAllBytes($entry.FullName)
            $data = [Text.Encoding]::UTF8.GetString($bytes).TrimStart([char]0xFEFF) | ConvertFrom-Json
            $fields = if ($Phase -eq 'Access') { 'envelope,lab,node,recipient,runId' } else { 'envelope,recipient' }
            if ((($data.PSObject.Properties.Name | Sort-Object) -join ',') -cne $fields -or
                $data.recipient -cnotmatch '\A[A-F0-9]{40}\z' -or
                $data.envelope -cnotmatch '\A[A-Za-z0-9+/]+={0,2}\z' -or
                ($Phase -eq 'Access' -and ($data.node -cne $node -or
                    $data.lab -cnotmatch '\Ahpcmcm08-[a-f0-9]{8}\z' -or
                    $data.runId -cnotmatch '\A[a-f0-9]{32}\z'))) { throw "Invalid handoff for $node." }
            $items[$name] = $bytes
            $hash = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','')
            "$name=$hash"
        }
    }
    $digest = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::ASCII.GetBytes(($rows -join "`n")))).Replace('-','')
} finally { $sha.Dispose() }
if ($PSCmdlet.ParameterSetName -eq 'Measure') { return $digest }
if ($ExpectedSha256 -ne $digest) { throw 'Handoff digest mismatch.' }

. "$PSScriptRoot/../orchestration/Shares.ps1"
Assert-Run08Host
Set-Run08Shares
$destination = 'C:\ProgramData\HpcMcm08\Evidence\private'
foreach ($name in $items.Keys) {
    $path = Join-Path $destination $name
    if (Test-Path -LiteralPath $path) {
        $prior = Get-Item -LiteralPath $path -Force
        if ($prior.PSIsContainer -or ($prior.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
            $prior.Length -ne $items[$name].Length -or
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($path)) -cne [Convert]::ToBase64String($items[$name])) {
            throw "Reconcile a different existing handoff at $name first."
        }
        continue
    }
    $stream = [IO.File]::Open($path,'CreateNew','Write','None')
    try { $stream.Write($items[$name],0,$items[$name].Length) } finally { $stream.Dispose() }
}
Write-Host "Verified and staged $($items.Count) handoffs for $Phase on CM01."
