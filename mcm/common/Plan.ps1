# One barrier per action. MCM may run machines in a barrier in parallel.
# Each individual deployment targets one direct device member only.
function New-McmSteps {
    param([switch]$ExerciseRollback,[switch]$Retire)
    $all = @('HN01','CN01','CN02')
    $head = @('HN01')
    $steps = [Collections.Generic.List[object]]::new()
    function Add-Step {
        param([string]$Label,[string]$Action,[string[]]$Nodes,[string]$Version='v1',[switch]$Pause)
        $steps.Add([pscustomobject][ordered]@{
            Id=('{0:d2}-{1}' -f ($steps.Count+1),$Label)
            Nodes=$Nodes; Action=$Action; Generation=$Version
            Reboot=($Action -in 'Setup','Switch'); PauseAfter=$Pause.IsPresent
        })
    }
    function Add-Switch {
        param($From,$To)
        Add-Step drain Drain $head $From
        foreach ($name in 'CN01','CN02','HN01') {
            Add-Step ('switch-'+$name.ToLowerInvariant()) Switch $name $To
        }
        Add-Step health Health $all $To
        Add-Step binding Check $all $To
        Add-Step databases Verify $head $To
        Add-Step resume Resume $head $To
        Add-Step jobs Job $head $To
    }
    # Run 07B ran the complete independent test and workload set twice.
    # See docs/experiment-logs/20261220-07/B/{events,jobs}.csv.
    function Add-GenerationTests {
        param($Version,[switch]$Pause)
        Add-Step health Health $all $Version
        Add-Step binding Check $all $Version
        Add-Step databases Verify $head $Version
        Add-Step jobs Job $head $Version
        Add-Step automatic Automatic $head $Version
        Add-Step multi Multi $head $Version
        Add-Step sweep Sweep $head $Version
        Add-Step machine-sql SqlMachine $head $Version -Pause:$Pause
    }
    Add-Step preflight Preflight ($all+'SQL01') -Pause
    Add-Step probe Probe $all -Pause
    Add-Step revoked Revoked $all
    Add-Step stage Stage $all -Pause
    Add-Step sql SqlInit SQL01 -Pause
    Add-Step head Setup HN01
    Add-Step databases Verify $head
    Add-Step configure Configure $head
    Add-Step cn01 Setup CN01
    Add-Step cn02 Setup CN02
    Add-Step binding Check $all
    Add-Step join Join $head
    Add-Step jobs Job $head
    Add-GenerationTests v1
    Add-Step stage Stage $all v2
    Add-Switch v1 v2
    if ($ExerciseRollback) {
        Add-Step machine-sql SqlMachine $head v2
        Add-Switch v2 v1
        Add-Step machine-sql SqlMachine $head v1
        Add-Switch v1 v2
    }
    Add-GenerationTests v2 -Pause:$Retire
    if ($Retire) {
        Add-Step retire Retire $all v2
        Add-Step binding Check $all v2
        Add-Step jobs Job $head v2
    }
    $steps.ToArray()
}

function Assert-McmInventory {
    param($Lab,[switch]$Run10)
    $expected = @{ DC01=4; CA01=5; CM01=6; SQL01=7; HN01=10; CN01=11; CN02=12 }
    if ($Run10) { $expected.CL01=8; $expected.OPS01=9 }
    if ($Lab.lab_id -cnotmatch '^hpcmcm08-[0-9a-f]{8}$' -or $Lab.profile -cne 'McmStandard24' -or
        $Lab.domain_fqdn -cne 'hpc.test' -or $Lab.domain_netbios -cne 'HPCLAB' -or
        $Lab.sql_fqdn -ine 'SQL01.hpc.test' -or $Lab.sql_private_ip -ne '10.77.0.7' -or
        $Lab.location -cne 'swedencentral' -or $Lab.resource_group -cne "rg-$($Lab.lab_id)" -or
        [guid]$Lab.subscription_id -eq [guid]::Empty) { throw 'Unexpected Run 08 inventory.' }
    foreach ($map in 'vm_ids','vm_names','vm_sizes','private_ips') {
        if ((@($Lab.$map.PSObject.Properties.Name | Sort-Object) -join ',') -cne (($expected.Keys | Sort-Object) -join ',')) {
            throw "Unexpected inventory keys in $map."
        }
    }
    $seen = @{}
    foreach ($node in $expected.Keys) {
        $size = if ($node -in 'DC01','CA01','CL01','OPS01') { 'Standard_D2s_v5' }
            elseif ($node -in 'CM01','SQL01') { 'Standard_D4s_v5' } else { 'Standard_D4as_v7' }
        $id = ([guid]$Lab.vm_ids.$node).ToString()
        if ($seen[$id] -or $id -eq [guid]::Empty.ToString() -or
            $Lab.vm_names.$node -ne "$($Lab.lab_id)-$node" -or $Lab.vm_sizes.$node -cne $size -or
            $Lab.private_ips.$node -cne "10.77.0.$($expected[$node])") { throw "Unexpected $node configuration." }
        $seen[$id]=$true
    }
}

function Get-McmDomainBinding($Lab,$RunId) {
    $ids = foreach ($node in 'DC01','CA01','HN01','CN01','CN02','CM01','SQL01') { $Lab.vm_ids.$node }
    if ($Lab.vm_ids.PSObject.Properties['OPS01']) { $ids += @($Lab.vm_ids.CL01,$Lab.vm_ids.OPS01) }
    (@($RunId,$Lab.lab_id,$Lab.subscription_id) + $ids) -join ','
}
