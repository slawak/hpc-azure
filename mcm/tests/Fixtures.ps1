function New-TestInventory {
    $id='hpcmcm08-01234567'
    $lab = @{
        lab_id=$id; subscription_id=[guid]::NewGuid().ToString()
        profile='McmStandard24'; resource_group="rg-$id"; location='swedencentral'
        domain_netbios='HPCLAB'; domain_fqdn='hpc.test'; admin_user='hpclabadmin'
        sql_fqdn='SQL01.hpc.test'; sql_private_ip='10.77.0.7'
        private_ips=@{}; vm_ids=@{}; vm_names=@{}; vm_sizes=@{}
    }
    $ips = @{DC01=4; CA01=5; CM01=6; SQL01=7; HN01=10; CN01=11; CN02=12}
    foreach ($node in $ips.Keys) {
        $lab.private_ips[$node]="10.77.0.$($ips[$node])"
        $lab.vm_names[$node]="$id-$($node.ToLowerInvariant())"
        $lab.vm_ids[$node]=[guid]::NewGuid().ToString()
        $lab.vm_sizes[$node] = if ($node -in 'DC01','CA01') { 'Standard_D2s_v5' }
            elseif ($node -in 'CM01','SQL01') { 'Standard_D4s_v5' } else { 'Standard_D4as_v7' }
    }
    $credentials = @{}
    foreach ($name in 'join','setup','job','mcm_join','mcm_admin','dsrm','pfx') {
        $credentials["$($name)_password"] = [guid]::NewGuid().ToString('N')
    }
    @{lab=@{value=$lab};credentials=@{sensitive=$true;value=$credentials}} | ConvertTo-Json -Depth 6 | ConvertFrom-Json
}
function Assert-Blocked {
    param([scriptblock]$Test,[string]$Pattern)
    try { $null = & $Test } catch { if ($_.Exception.Message -match $Pattern) { return }; throw }
    throw "Expected failure $Pattern."
}
