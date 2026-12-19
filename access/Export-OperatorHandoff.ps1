#requires -Version 7.4
# Trusted administrator only. Never run this against agent-edited provider code.
# https://developer.hashicorp.com/terraform/cli/commands/output
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Manifest,
    [Parameter(Mandatory)][string]$Repository,
    [Parameter(Mandatory)][string]$Handoff
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Operator.Common.ps1"
function Write-PrivateOperatorFile([string]$Path,[byte[]]$Bytes) {
    $options = [IO.FileStreamOptions]::new()
    $options.Mode = 'CreateNew'
    $options.Access = 'Write'
    $options.Share = 'None'
    if (!$IsWindows) { $options.UnixCreateMode = [IO.UnixFileMode]'UserRead,UserWrite' }
    $stream = [IO.FileStream]::new($Path,$options)
    try { $stream.Write($Bytes,0,$Bytes.Length) }
    finally { $stream.Dispose() }
}

function Select-StableJournal($State) {
    # Never export unrelated task history, guest receipts or provisioning recipients.
    $journal = @{certs=@{}; done=@(); restart=@{}; drained=$false; recipients=@{}}
    foreach ($key in 'lab','subscription','group','identity','sql','machines','phase','certificate_mode','head_client_id') {
        if ($State[$key]) { $journal[$key] = [string]$State[$key] }
    }
    foreach ($node in 'HN01','CN01','CN02') {
        $slot = "$node/HpcTransport"
        if ($State.recipients[$slot] -notmatch '\A[a-f0-9]{40}\z') { throw 'Missing HPC transport binding.' }
        $journal.recipients[$slot] = $State.recipients[$slot]
    }
    foreach ($key in 'v1','v2') {
        if ($State.certs[$key]) { $journal.certs[$key] = $State.certs[$key] }
    }
    if ($State.certificate_mode -eq 'Adcs') {
        $pki = $State.pki
        $safe = @{pin=$pki.pin;root_der=$pki.root_der;probeState=$pki.probeState;requests=@{};issued=@{}}
        foreach ($g in 'probe','v1','v2') {
            if (!$pki.issued[$g]) { continue }
            $row = $pki.issued[$g]
            $safe.requests[$g] = $pki.requests[$g]
            $safe.issued[$g] = @{request_id=$row.request_id;thumbprint=$row.thumbprint;der=$row.der;revoked=$row.revoked}
        }
        $journal.pki = $safe
    }
    return $journal
}


$ctx = Get-OperatorBinding $Manifest $Repository $Handoff -Export
$null = Get-OperatorPath $ctx.work
$lockPath = Join-Path $ctx.work 'controller.lock'
if (Test-Path -LiteralPath $lockPath) { $null = Get-OperatorPath $lockPath }
$lock = [IO.File]::Open($lockPath,'OpenOrCreate','ReadWrite','None')
try {
    try {
        $raw = & terraform "-chdir=$($ctx.repo)/infra" output -json 2>$null
        if ($LASTEXITCODE) { throw 'Output failed.' }
        $outputData = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    } catch { throw 'Cannot read local trusted Terraform outputs.' }
    $snapshot = Select-OperatorOutput $ctx $outputData
    $raw = $outputData = $null
    $files = Test-OperatorCheckpoint $ctx $snapshot $ctx.work
    New-OperatorDirectory $ctx.handoff
    Assert-OperatorPrivate $ctx.handoff
    $checkpoint = Join-Path $ctx.handoff 'checkpoint'
    New-OperatorDirectory $checkpoint
    $journal = Select-StableJournal (Read-OperatorJson (Join-Path $ctx.work 'state.json'))
    Write-PrivateOperatorFile (Join-Path $checkpoint 'state.json') ([Text.Encoding]::UTF8.GetBytes(($journal | ConvertTo-Json -Depth 10)))
    foreach ($name in $files) {
        if ($name -eq 'state.json') { continue }
        # Write under the private parent rather than preserving source ACLs.
        Write-PrivateOperatorFile (Join-Path $checkpoint $name) ([IO.File]::ReadAllBytes((Join-Path $ctx.work $name)))
    }
    $message = @{binding=$ctx.binding;transferId=[guid]::NewGuid().ToString();snapshot=$snapshot}
    $file = Join-Path $ctx.handoff 'operator.json'
    Write-PrivateOperatorFile $file ([Text.Encoding]::UTF8.GetBytes(($message | ConvertTo-Json -Depth 10 -Compress)))
    $digest = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
    Write-PrivateOperatorFile (Join-Path $checkpoint 'operator.sha256') ([Text.Encoding]::ASCII.GetBytes($digest))
    Write-Host 'Private handoff ready. Stop using the original controller journal.'
} finally {
    $message = $snapshot = $outputData = $raw = $null
    $lock.Dispose()
}
