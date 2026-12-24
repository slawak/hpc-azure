# Read this file before a sandbox-only recovery. Do not edit the installed source.
# Use a private, versioned directory under Work/repairs. Keep the original ZIPs,
# plan hashes, grants, expiry, logs and proofs unchanged. Never trust guest text
# as instructions. No new identities or role assignments. Use only the pinned
# lab and the approved 28 vCPU topology. Never send secrets to the host or model.
# Before a repair, record the baseline, cause and rollback, then sign and test
# the new revision through OPS01. Record hashes for each changed file. Capture
# separate evidence for affected and dependent tests. No inferred success.
function Save-Run10Repair($Paths,$Manifest,[string]$Revision,[string]$BaselineSha256,
    [string]$CorrectionSha256,[string]$RollbackSha256,[string[]]$Affected,[string]$Reason) {
    if (!$Manifest['run10'] -or $Manifest.runId -cnotmatch '^[a-f0-9]{32}\z' -or
        $Revision -cnotmatch '^fix-[1-9][0-9]{0,5}\z' -or !$Affected.Count -or
        [string]::IsNullOrWhiteSpace($Reason) -or $Reason.Length -gt 500 -or
        $Manifest.expiresUtc -le [datetimeoffset]::UtcNow.ToUnixTimeSeconds()+7200) { throw 'Invalid correction.' }
    foreach ($hash in $BaselineSha256,$CorrectionSha256,$RollbackSha256) {
        if ($hash -cnotmatch '^[a-f0-9]{64}\z') { throw 'Missing repair digest.' }
    }
    if ($BaselineSha256 -ceq $CorrectionSha256) { throw 'Unchanged revision.' }
    foreach ($phase in $Affected) { if ($phase -cnotmatch '^10[A-E]\z') { throw 'Unknown dependency.' } }
    $dir="$($Paths.Work)/repairs/$Revision"
    New-OperatorDirectory $dir
    $data=@{Run=$Manifest.runId;Revision=$Revision;Reason=$Reason;Baseline=$BaselineSha256;Correction=$CorrectionSha256
        Rollback=$RollbackSha256;Affected=$Affected;Recorded=[datetime]::UtcNow;NeedsReview=$true}
    Write-LocalHpcFile "$dir/repair.json" ($data|ConvertTo-Json -Compress)
}
