# The Windows build and the WSL controller must produce the same public plan.
function New-McmPackagePlan {
    param($Lab,[string]$RunId,[bool]$Signed,[switch]$ExerciseRollback,[switch]$Retire,[switch]$Run10)
    Assert-McmInventory $Lab -Run10:$Run10
    if ($RunId -cnotmatch '^[a-f0-9]{32}\z') { throw 'Invalid run ID.' }
    # Copy only explicitly approved non-secret properties into the client-visible plan.
    $target = [ordered]@{}
    foreach ($field in 'private_ips','vm_ids','vm_sizes') {
        $target[$field] = [ordered]@{}
        foreach ($name in 'DC01','CA01','CM01','SQL01','HN01','CN01','CN02') {
            $target[$field][$name] = [string]$lab.$field.$name
        }
    }
    $target.domain_fqdn='hpc.test'
    $target.domain_netbios='HPCLAB'
    $target.sql_fqdn='SQL01.hpc.test'
    $target.sql_private_ip='10.77.0.7'
    $plan = [ordered]@{
        Schema=1; LabId=$lab.lab_id; RunId=$RunId; SiteCode='H08'; Signed=$Signed
        Target=$target; Steps=@(New-McmSteps -ExerciseRollback:$ExerciseRollback -Retire:$Retire)
    }
    $plan
}

function New-McmIndex {
    param($Plan,$Hashes)
    $body = $Plan | ConvertTo-Json -Compress -Depth 10
    $manifest = [ordered]@{Body=$body;Hashes=$Hashes} | ConvertTo-Json -Compress -Depth 5
    $revision = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($manifest))).ToLowerInvariant()
    @{Manifest=$manifest;Revision=$revision;Text=(Get-McmPlanText $body $revision)}
}

function Get-McmScriptPath($File) {
    if ($File -cnotin @(Get-McmFiles) -or !$File.EndsWith('.ps1')) { throw 'Unexpected script.' }
    switch -Wildcard ($File) {
        'baseline/*' { Join-Path "$PSScriptRoot/../../src/guest" (Split-Path $File -Leaf); break }
        'Content.ps1' { "$PSScriptRoot/Content.ps1"; break }
        default { Join-Path "$PSScriptRoot/.." $File }
    }
}
