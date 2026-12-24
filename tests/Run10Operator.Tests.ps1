# Operator safety boundaries, no Azure, model or live Terraform process.
#requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../mcm/tests/Fixtures.ps1"
. "$PSScriptRoot/../mcm/agent/sandbox/Sandbox.ps1"
. "$PSScriptRoot/../run10/operator/Media.ps1"
. "$PSScriptRoot/../run10/operator/Supervisor.ps1"
. "$PSScriptRoot/../run10/Recovery.ps1"
$now=[datetimeoffset]::UtcNow.ToUnixTimeSeconds()
$end=$now+171900
if ((Get-Run10WaitEnd $now $end) -ne $now+7200 -or
    (Get-Run10WaitEnd $now $end 'documented exception') -ne $end-7200 -or
    (Get-Run10WaitEnd ($end-7300) $end) -ne $end-7200) { throw 'Incorrect reserve or wait.' }
if (!$IsLinux) { 'PASS waiting limits. WSL process test requires Linux.';return }
$base=[IO.Directory]::CreateTempSubdirectory('operator-').FullName
try {
    $paths=@{Work="$base/work";Operator="$base/op";Runtime="$base/runtime"}
    $manifest=@{run10=$true;runId=('c'*32);labId='hpcmcm08-12345678';expiresUtc=$end}
    foreach ($path in $paths.Values) { New-OperatorDirectory $path }
    Assert-Blocked { Get-Run10Sources $base ('0'*64) } 'cannot find'
    $plan=@{Ticket='a'*32;SubscriptionId='unused';Storage='dummy';Container='private'}
    $journal="$base/op/media-uploads.json"
    Write-LocalHpcFile $journal (@{Ticket=$plan.Ticket;Etags=@{'Other.zip'='x'}}|ConvertTo-Json)
    Assert-Blocked { Remove-Run10Sources $plan $paths } 'Unapproved media'
    Write-LocalHpcFile $journal (@{Ticket='b'*32;Etags=@{'Hpc.zip'='x'}}|ConvertTo-Json)
    Assert-Blocked { Remove-Run10Sources $plan $paths } 'Foreign'
    $calls=[Collections.Generic.List[string]]::new()
    function az {
        if ($args[0] -cne 'storage' -or $args[2] -cne 'delete' -or
            $args[$args.IndexOf('--name')+1] -cne "run10-$($plan.Ticket)/Hpc.zip" -or
            $args[$args.IndexOf('--if-match')+1] -cne 'etag') { throw 'Unbound deletion.' }
        $calls.Add('delete')
        $global:LASTEXITCODE=0
    }
    Write-LocalHpcFile $journal (@{Ticket=$plan.Ticket;Etags=@{'Hpc.zip'='etag'}}|ConvertTo-Json)
    Remove-Run10Sources $plan $paths
    Remove-Run10Sources $plan $paths
    if ($calls.Count -ne 1 -or (Read-OperatorJson $journal).Etags.Count) { throw 'Repeated cleanup.' }
    $calls.Clear()
    $observer=@{HasExited=$false}
    function Invoke-Run10Sandbox($Plan,$Paths,$Action,$Deadline,$LabId) {
        $calls.Add($Action)
        if ($LabId -cne $manifest.labId -or $Deadline -gt $end-7200) { throw 'Invalid authority.' }
        if ($calls.Count -eq 1) { return 1 }
        if ($Action -ceq 'Recover') { return 0 }
        if ($calls.Count -ne 3) { throw 'Unexpected restart.' }
        New-OperatorDirectory "$($Paths.Work)/results-10"
        Write-LocalHpcFile "$($Paths.Work)/results-10/Accepted-10E.json" '{}'
        return 0
    }
    if (!(Invoke-Run10Supervised $plan $paths $manifest $observer) -or
        ($calls -join ',') -cne 'Run10,Recover,Run10') { throw 'Supervisor did not recover.' }
    $repair=@{Paths=$paths;Manifest=$manifest;Revision='fix-1';BaselineSha256='a'*64;CorrectionSha256='b'*64
        RollbackSha256='d'*64;Affected=@('10C','10D');Reason='Local test'}
    Save-Run10Repair @repair
    Assert-Blocked { Save-Run10Repair @repair } 'already exists'
    $repair.Revision='../unsafe'
    Assert-Blocked { Save-Run10Repair @repair } 'Invalid correction'
    Write-Host 'PASS supervisor restart, 2 h wait, 45 h 45 cutoff, media ownership, private repair records.'
} finally { [IO.Directory]::Delete($base,$true) }
