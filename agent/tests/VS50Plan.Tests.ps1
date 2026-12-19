#requires -Version 7.4
# Full wrapper plus the real converter and Terraform version/formatting. The other native
# Terraform calls are replaced by a private stub. No network or cloud state.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if (!$IsLinux) { Write-Host 'SKIP VS50 Linux-only plan adapter'; return }
$runner = "$PSScriptRoot/../access/Invoke-VS50Terraform.ps1"
$converter = "$PSScriptRoot/../access/Initialize-AgentWorkspace.ps1"
$tmp = [IO.Directory]::CreateTempSubdirectory('vs50-plan-').FullName
$destination = "$tmp/isolated runtime"
$file = "$tmp/manifest.json"
$id = 'agent-12ab45ef'
$nodes = @{DC01='Standard_D2s_v5';HN01='Standard_D4s_v5';CN01='Standard_D2s_v5';CN02='Standard_D2s_v5'}
$lab = @{
    profile='Infra';edition='VisualStudio50';resourceGroup="rg-$id";location='westeurope';labId=$id;prefix='agent'
    identityName="id-agent-$id";sqlServer="sql-$id";nodeSizes=$nodes;vmSizes=@('Standard_D2s_v5','Standard_D4s_v5')
    expiresUtc=[datetime]::UtcNow.AddHours(2).ToString('yyyy-MM-ddTHH:mm:ssZ');lifetimeMinutes=120
    maxRunUsd=10; controlResourceGroup='rg-hpcctl-abc12345'
}
foreach ($key in 'tenantId','subscriptionId','clientId','principalId') { $lab[$key] = [guid]::NewGuid().ToString() }
. "$PSScriptRoot/../access/VS50.Preflight.ps1"
$lab.estimatedRunUsd = (Get-VS50Estimate $lab).runUsd
$sender = @{
    environmentName='AzureCloud';state='Enabled';id=$lab.subscriptionId;tenantId=$lab.tenantId
    user=@{type='servicePrincipal';name=$lab.clientId}
}
function az {
    if (($args -join ' ') -ne 'account show --only-show-errors --output json') { throw 'Unexpected CLI call.' }
    $global:LASTEXITCODE=0
    return $sender | ConvertTo-Json
}
function Require-Rejection($Block,$Pattern) {
    try { & $Block } catch {
        if ($_.Exception.Message -like $Pattern -and !$_.Exception.Message.Contains($sentinel)) { return }
        throw
    }
    throw "Missing guard $Pattern"
}
$sentinel = [guid]::NewGuid().ToString()
$settings = @{
    PATH="$tmp$([IO.Path]::PathSeparator)$env:PATH";VS50_TERRAFORM=(Get-Command terraform -CommandType Application)[0].Source
    VS50_FIXTURE="$tmp/plan.json";VS50_SENTINEL=$sentinel;TF_CLI_CONFIG_FILE=$null
    ARM_CLIENT_ID=$lab.clientId;ARM_SUBSCRIPTION_ID=$lab.subscriptionId;ARM_TENANT_ID=$lab.tenantId
    AZURE_CONFIG_DIR=$tmp;GITHUB_ACTIONS='true';ARM_USE_OIDC='true';ARM_USE_CLI='false';ARM_USE_MSI='false'
}
$fixture = @{
    format_version='1.2';terraform_version='1.11.4';applyable=$true;complete=$true;errored=$false
    variables=@{subscription_id=@{value=$lab.subscriptionId};location=@{value=$lab.location};prefix=@{value=$lab.prefix}
        sql_admin_name=@{value=$lab.identityName};node_sizes=@{value=$nodes}}
    prior_state=@{values=@{root_module=@{resources=@(
        @{mode='data';address='data.azurerm_client_config.current';values=@{
            subscription_id=$lab.subscriptionId;tenant_id=$lab.tenantId;client_id=$lab.clientId;object_id=$lab.principalId}}
        @{mode='data';address='data.azurerm_resource_group.lab';values=@{
            id="/subscriptions/$($lab.subscriptionId)/resourceGroups/$($lab.resourceGroup)";location=$lab.location
            tags=@{hpcLab=$id;hpcLease='abc12345-1111-2222-3333-444444444444'
                hpcExpiry=([datetimeoffset]$lab.expiresUtc).ToUnixTimeSeconds().ToString()}}}
    )}}}
    resource_changes=@(); output_changes=@{secret=$sentinel}
}
function Add-Creation($Address,$Name,$Values=@{},$Index='') {
    $type = $Address.Split('.')[0]
    $provider = if ($type -eq 'random_password') { 'random' } else { 'azurerm' }
    if ($Name) {
        $Values.name=$Name
        if ($type -notin 'azurerm_mssql_database','azurerm_private_dns_zone_virtual_network_link') { $Values.resource_group_name=$lab.resourceGroup }
    }
    $fixture.resource_changes += @{
        address=$Address;index=$Index;mode='managed';type=$type;provider_name="registry.terraform.io/hashicorp/$provider"
        change=@{actions=@('create');before=$null;after=$Values}
    }
}
$ips = @{DC01='10.77.0.4';HN01='10.77.0.10';CN01='10.77.0.11';CN02='10.77.0.12'}
foreach ($hostName in 'DC01','HN01','CN01','CN02') {
    $vm = "$id-$($hostName.ToLowerInvariant())"
    $values = @{
        location=$lab.location;computer_name=$hostName;size=$nodes[$hostName];secure_boot_enabled=$true;vtpm_enabled=$true
        os_disk=@(@{name="os-$vm";storage_account_type='StandardSSD_LRS'})
        source_image_reference=@(@{sku='2025-datacenter-g2'})
    }
    if ($hostName -eq 'HN01') { $values.identity=@(@{type='SystemAssigned'}) }
    Add-Creation ('azurerm_windows_virtual_machine.node["{0}"]' -f $hostName) $vm $values $hostName
    Add-Creation ('azurerm_network_interface.node["{0}"]' -f $hostName) "nic-$vm" @{
        ip_configuration=@(@{private_ip_address=$ips[$hostName]})} $hostName
}
Add-Creation azurerm_managed_disk.directory "disk-$id-adds" @{
    disk_size_gb=32;storage_account_type='StandardSSD_LRS';network_access_policy='DenyAll';public_network_access_enabled=$false}
Add-Creation azurerm_virtual_network.lab "vnet-$id"
Add-Creation azurerm_subnet.nodes hpc
Add-Creation azurerm_subnet.sql sql-endpoint
Add-Creation azurerm_public_ip.egress "pip-$id-egress"
Add-Creation azurerm_nat_gateway.egress "nat-$id"
Add-Creation azurerm_network_security_group.nodes "nsg-$id-nodes"
Add-Creation azurerm_network_security_group.sql "nsg-$id-sql"
Add-Creation azurerm_mssql_server.lab "sql-$id" @{
    public_network_access_enabled=$false;minimum_tls_version='1.2'
    azuread_administrator=@(@{object_id=$lab.principalId;tenant_id=$lab.tenantId;azuread_authentication_only=$true})}
Add-Creation azurerm_private_dns_zone.sql privatelink.database.windows.net
Add-Creation azurerm_private_dns_zone_virtual_network_link.sql "link-$id" @{registration_enabled=$false}
$dns = $fixture.resource_changes[-1].change
$dns.after_unknown = @{private_dns_zone_id=$true;virtual_network_id=$true}
$links = @{
    private_dns_zone_id=@{references=@('azurerm_private_dns_zone.sql.id','azurerm_private_dns_zone.sql')}
    virtual_network_id=@{references=@('azurerm_virtual_network.lab.id','azurerm_virtual_network.lab')}
}
$fixture.configuration = @{root_module=@{resources=@(@{address='azurerm_private_dns_zone_virtual_network_link.sql';expressions=$links})}}
Add-Creation azurerm_private_endpoint.sql "pe-$id-sql" @{
    custom_network_interface_name="nic-$id-sql";ip_configuration=@(@{private_ip_address='10.77.1.10'})}
foreach ($one in 'virtual_machine_data_disk_attachment.directory','nat_gateway_public_ip_association.egress',
    'subnet_nat_gateway_association.nodes','subnet_network_security_group_association.nodes',
    'subnet_network_security_group_association.sql') { Add-Creation "azurerm_$one" '' }
foreach ($db in 'HPCScheduler','HPCManagement','HPCReporting','HPCMonitoring','HPCDiagnostics','HPCHAStorage','HPCHAWitness') {
    $sku = switch ($db) { 'HPCScheduler' {'S3'}; { $_ -match 'Management|Reporting|Monitoring' } {'S1'}; default {'S0'} }
    Add-Creation ('azurerm_mssql_database.hpc["{0}"]' -f $db) $db @{
        sku_name=$sku;transparent_data_encryption_enabled=$true;storage_account_type='Local'} $db
}
foreach ($slot in 'DC01','HN01','CN01','CN02','pfx','join','dsrm','setup','job') {
    Add-Creation ('random_password.lab["{0}"]' -f $slot) '' @{length=32} $slot
}
$saved = @{}
try {
    foreach ($k in $settings.Keys) {
        $saved[$k]=[Environment]::GetEnvironmentVariable($k)
        # An empty variable still counts as a Terraform override. Explicitly
        # remove it on runtimes that preserve empty environment values.
        if ($null -eq $settings[$k]) { Remove-Item "Env:$k" -ErrorAction SilentlyContinue }
        else { [Environment]::SetEnvironmentVariable($k,$settings[$k]) }
    }
    # Keep telemetry and secret test strings off the outer process streams.
    $mock = @'
#!/bin/sh
set -eu
case "$1" in
  version) exec "$VS50_TERRAFORM" "$@" ;;
  -chdir=*) [ "$2" = fmt ] || exit 78; exec "$VS50_TERRAFORM" "$@" ;;
  init) [ "$4" = '-lockfile=readonly' ] || exit 79 ;;
  validate) true ;;
  plan) printf '%s' "$VS50_SENTINEL" > "$(printf '%s' "$5" | cut -c6-)" ;;
  show) [ "$2" = '-json' ] || exit 80; cat "$VS50_FIXTURE"; exit 0 ;;
  apply) [ -f "$5" ] || exit 81
         if [ -f "$VS50_FIXTURE.fail" ]; then printf '%s' "$VS50_SENTINEL" >&2; exit 23; fi
         printf 'applied' > "$VS50_FIXTURE.ok" ;;
  *) exit 82 ;;
esac
printf '%s' "$VS50_SENTINEL" >&2
printf '%s' "$VS50_SENTINEL"
'@
    [IO.File]::WriteAllText("$tmp/terraform",$mock)
    [IO.File]::SetUnixFileMode("$tmp/terraform",[IO.UnixFileMode]'UserRead,UserWrite,UserExecute')
    $fixture | ConvertTo-Json -Depth 14 | Set-Content -LiteralPath $env:VS50_FIXTURE
    $lab | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $file
    $null = & $converter -Manifest $file -Destination $destination
    $a = @{Manifest=$file;Directory=$destination}
    Require-Rejection { & $runner @a -Action Apply } '*ConfirmPlanSha256*'
    $sender.user.type='user'
    Require-Rejection { & $runner @a -Action Plan } '*workload identity*'
    $sender.user.type='servicePrincipal'
    $bad=$lab.Clone()
    $bad.estimatedRunUsd=10.01
    $bad | ConvertTo-Json | Set-Content $file
    Require-Rejection { & $runner @a -Action Plan } '*budget*'
    $bad.estimatedRunUsd=0.01
    $bad | ConvertTo-Json | Set-Content $file
    Require-Rejection { & $runner @a -Action Plan } '*budget*'
    $bad.expiresUtc='2000-01-01T00:00:00Z'
    $bad | ConvertTo-Json | Set-Content $file
    Require-Rejection { & $runner @a -Action Plan } '*deadline*'
    $lab | ConvertTo-Json | Set-Content $file
    $summary = & $runner @a -Action Plan *>&1
    if (@($summary).Count -ne 1 -or $summary.sha256 -notmatch '^[A-F0-9]{64}$' -or
        ($summary | ConvertTo-Json -Depth 5).Contains($sentinel)) { throw 'Unsafe or incorrect review output.' }
    $a.ConfirmPlanSha256 = 'f'*64
    Require-Rejection { & $runner @a -Action Apply } '*approval mismatch*'
    $a.ConfirmPlanSha256 = $summary.sha256
    $original = [IO.File]::ReadAllBytes($file)
    [IO.File]::AppendAllText($file," ")
    Require-Rejection { & $runner @a -Action Apply } '*approval mismatch*'
    [IO.File]::WriteAllBytes($file,$original)
    $plan = "$destination/.vs50/initial.tfplan"
    [IO.File]::WriteAllText($plan,'tampered')
    Require-Rejection { & $runner @a -Action Apply } '*approval mismatch*'
    [IO.File]::WriteAllText($plan,$sentinel)
    [IO.File]::WriteAllText("$destination/infra/override.tf",'')
    Require-Rejection { & $runner @a -Action Apply } '*empty-state*'
    Remove-Item -LiteralPath "$destination/infra/override.tf"
    [IO.File]::WriteAllText("$destination/infra/terraform.tfstate",'{}')
    Require-Rejection { & $runner @a -Action Apply } '*empty-state*'
    Remove-Item -LiteralPath "$destination/infra/terraform.tfstate"
    $wrongIdentity = $fixture.prior_state.values.root_module.resources[0].values
    $wrongIdentity.object_id = [guid]::NewGuid().ToString()
    $fixture | ConvertTo-Json -Depth 14 | Set-Content $env:VS50_FIXTURE
    Require-Rejection { & $runner @a -Action Apply } '*plan rejected*'
    $wrongIdentity.object_id = $lab.principalId
    $tags = $fixture.prior_state.values.root_module.resources[1].values.tags
    $oldExpiry = $tags.hpcExpiry
    $tags.hpcExpiry='1'
    $fixture | ConvertTo-Json -Depth 14 | Set-Content $env:VS50_FIXTURE
    Require-Rejection { & $runner @a -Action Apply } '*plan rejected*'
    $tags.hpcExpiry=$oldExpiry
    $dns.after.private_dns_zone_id = "/subscriptions/$($lab.subscriptionId)/resourceGroups/rg-foreign/providers/Microsoft.Network/privateDnsZones/privatelink.database.windows.net"
    $fixture | ConvertTo-Json -Depth 14 | Set-Content $env:VS50_FIXTURE
    Require-Rejection { & $runner @a -Action Apply } '*plan rejected*'
    $dns.after.Remove('private_dns_zone_id')
    $links.virtual_network_id.references += 'azurerm_virtual_network.foreign.id'
    $fixture | ConvertTo-Json -Depth 14 | Set-Content $env:VS50_FIXTURE
    Require-Rejection { & $runner @a -Action Apply } '*plan rejected*'
    $links.virtual_network_id.references = @('azurerm_virtual_network.lab.id')
    $dns.after.registration_enabled = $true
    $fixture | ConvertTo-Json -Depth 14 | Set-Content $env:VS50_FIXTURE
    Require-Rejection { & $runner @a -Action Apply } '*plan rejected*'
    $dns.after.registration_enabled = $false
    $sql = ($fixture.resource_changes | Where-Object address -eq 'azurerm_mssql_server.lab').change.after
    $sql.public_network_access_enabled = $true
    $fixture | ConvertTo-Json -Depth 14 | Set-Content $env:VS50_FIXTURE
    Require-Rejection { & $runner @a -Action Apply } '*plan rejected*'
    $sql.public_network_access_enabled = $false
    $fixture.resource_changes[0].change.after.size = 'Standard_D64s_v5'
    $fixture | ConvertTo-Json -Depth 14 | Set-Content $env:VS50_FIXTURE
    Require-Rejection { & $runner @a -Action Apply } '*plan rejected*'
    $fixture.resource_changes[0].change.after.size = $nodes.DC01
    $fixture.resource_changes[1].change.actions=@('delete','create')
    $fixture | ConvertTo-Json -Depth 14 | Set-Content $env:VS50_FIXTURE
    Require-Rejection { & $runner @a -Action Apply } '*plan rejected*'
    $fixture.resource_changes[1].change.actions=@('create')
    $fixture | ConvertTo-Json -Depth 14 | Set-Content $env:VS50_FIXTURE
    if (Test-Path "$env:VS50_FIXTURE.ok") { throw 'Premature apply.' }
    # A provider failure may leave Azure resources. Never silently retry.
    $failureDir = "$tmp/failed runtime"
    $null = & $converter -Manifest $file -Destination $failureDir
    $failed = @{Manifest=$file;Directory=$failureDir}
    $failed.ConfirmPlanSha256 = (& $runner @failed -Action Plan).sha256
    [IO.File]::WriteAllText("$env:VS50_FIXTURE.fail",'')
    Require-Rejection { & $runner @failed -Action Apply } '*apply failed with exit 23*'
    Remove-Item -LiteralPath "$env:VS50_FIXTURE.fail"
    Require-Rejection { & $runner @failed -Action Apply } '*does not exist*'
    if ((Test-Path "$env:VS50_FIXTURE.ok") -or !(Test-Path "$failureDir/.vs50/apply-started.json")) {
        throw 'Approval was not consumed on failed apply.'
    }
    $result = & $runner @a -Action Apply *>&1
    if (@($result).Count -ne 1 -or $result.sha256 -ne $summary.sha256 -or
        (Test-Path $plan) -or !(Test-Path "$env:VS50_FIXTURE.ok")) { throw 'Apply receipt or cleanup failure.' }
    Require-Rejection { & $runner @a -Action Apply } '*does not exist*'
    Write-Host 'PASS VS50 initial 41-create topology, private plan, cost, deadline, account, digest, drift and replay guards (simulated CLI)'
} finally {
    foreach ($key in $saved.Keys) { [Environment]::SetEnvironmentVariable($key,$saved[$key]) }
    Remove-Item -LiteralPath $tmp -Recurse -Force
}
