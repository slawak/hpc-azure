#requires -Version 7.4
<#
.SYNOPSIS
    Plan or apply exactly one initial VisualStudio50 deployment as the Infra agent.
.DESCRIPTION
    Call inside Connect-Agent.ps1 -Run on a dedicated Linux worker. Start with
    Initialize-AgentWorkspace.ps1. Neither the saved plan nor the state is public.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Plan','Apply')][string]$Action,
    [Parameter(Mandatory)][string]$Manifest,
    [Parameter(Mandatory)][string]$Directory,
    [ValidatePattern('\A[0-9A-Fa-f]{64}\z')][string]$ConfirmPlanSha256
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Operator.Common.ps1"
. "$PSScriptRoot/VS50.Preflight.ps1" # Pure local Get-VS50Estimate only.

function Assert-AgentSession {
    param($Lab)
    if (!$IsLinux -or $env:GITHUB_ACTIONS -cne 'true' -or $env:ARM_USE_OIDC -ne 'true' -or
        $env:ARM_USE_CLI -ne 'false' -or $env:ARM_USE_MSI -ne 'false' -or
        $env:ARM_CLIENT_ID -ne $Lab.clientId -or $env:ARM_TENANT_ID -ne $Lab.tenantId -or
        $env:ARM_SUBSCRIPTION_ID -ne $Lab.subscriptionId -or !$env:AZURE_CONFIG_DIR) {
        throw 'Use an isolated Linux agent inside Connect-Agent.ps1 -Run.'
    }
    try {
        $raw = az account show --only-show-errors --output json 2>$null
        if ($LASTEXITCODE) { throw 'Account lookup failed.' }
        $account = ($raw -join [Environment]::NewLine) | ConvertFrom-Json
        if ($account.environmentName -cne 'AzureCloud' -or $account.id -ne $Lab.subscriptionId -or
            $account.tenantId -ne $Lab.tenantId -or $account.state -ne 'Enabled' -or
            $account.user.type -ne 'servicePrincipal' -or $account.user.name -ne $Lab.clientId) { throw 'Wrong account.' }
    } catch { throw 'Azure account, subscription or workload identity mismatch.' }
}

function Assert-ApprovedRun {
    param($Spec,[string]$Path,[string]$Digest)
    if ((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -cne $Digest -or
        $Spec.profile -cne 'Infra' -or $Spec.edition -cne 'VisualStudio50' -or $Spec.location -cne 'westeurope' -or
        $Spec.resourceGroup -cne "rg-$($Spec.labId)" -or $Spec.nodeSizes.Count -ne 4) {
        throw 'Use an unchanged VisualStudio50 Infra manifest.'
    }
    foreach ($node in 'DC01','HN01','CN01','CN02') {
        if ($Spec.nodeSizes[$node] -cnotin 'Standard_D2s_v5','Standard_D4s_v5') { throw 'Unapproved VM size.' }
    }
    # PowerShell can silently convert date strings to local DateTime values.
    $json = [Text.Json.JsonDocument]::Parse([IO.File]::ReadAllText($Path),[Text.Json.JsonDocumentOptions]::new())
    try {
        $expiry = $json.RootElement.GetProperty('expiresUtc').GetString()
        $deadline = [datetimeoffset]::ParseExact($expiry,"yyyy-MM-dd'T'HH:mm:ss'Z'",
            [Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::AssumeUniversal)
        $max = $json.RootElement.GetProperty('maxRunUsd').GetDecimal()
        $estimate = $json.RootElement.GetProperty('estimatedRunUsd').GetDecimal()
    } catch { throw 'Invalid deadline or cost fields.' }
    finally { $json.Dispose() }
    if ($deadline -le [datetimeoffset]::UtcNow) { throw 'The run deadline has passed.' }
    if ($max -lt 1 -or $max -gt 12 -or $estimate -le 0 -or $estimate -gt $max -or
        $estimate -ne (Get-VS50Estimate $Spec).runUsd) {
        throw 'Invalid budget, changed estimate or cost above the approved amount.'
    }
}

# Exact initial inventory. The association resources obtain their IDs only
# during apply. Pinned configuration binds those references to this module.
function Get-InitialInventory {
    param($Spec)
    $id = $Spec.labId
    $inventory = @{
        'azurerm_managed_disk.directory'="disk-$id-adds"
        'azurerm_virtual_machine_data_disk_attachment.directory'=''
        'azurerm_virtual_network.lab'="vnet-$id"
        'azurerm_subnet.nodes'='hpc'
        'azurerm_subnet.sql'='sql-endpoint'
        'azurerm_public_ip.egress'="pip-$id-egress"
        'azurerm_nat_gateway.egress'="nat-$id"
        'azurerm_nat_gateway_public_ip_association.egress'=''
        'azurerm_subnet_nat_gateway_association.nodes'=''
        'azurerm_network_security_group.nodes'="nsg-$id-nodes"
        'azurerm_network_security_group.sql'="nsg-$id-sql"
        'azurerm_subnet_network_security_group_association.nodes'=''
        'azurerm_subnet_network_security_group_association.sql'=''
        'azurerm_mssql_server.lab'=$Spec.sqlServer
        'azurerm_private_dns_zone.sql'='privatelink.database.windows.net'
        'azurerm_private_dns_zone_virtual_network_link.sql'="link-$id"
        'azurerm_private_endpoint.sql'="pe-$id-sql"
    }
    foreach ($node in 'HN01','CN01','CN02','DC01') {
        $vm = "$id-$($node.ToLowerInvariant())"
        $inventory['azurerm_windows_virtual_machine.node["{0}"]' -f $node] = $vm
        $inventory['azurerm_network_interface.node["{0}"]' -f $node] = "nic-$vm"
    }
    foreach ($db in $dbSkus.Keys) { $inventory['azurerm_mssql_database.hpc["{0}"]' -f $db] = $db }
    foreach ($secret in 'HN01','CN01','CN02','DC01','pfx','job','dsrm','join','setup') {
        $inventory['random_password.lab["{0}"]' -f $secret] = ''
    }
    return $inventory
}

# https://developer.hashicorp.com/terraform/internals/json-format
# AzureRM 5 uses full IDs for both sides of the link. At first creation these
# are normally unknown. Validate their expressions too, not just the names.
# https://developer.hashicorp.com/terraform/internals/json-format#configuration-representation
function Assert-VS50DnsLink($Plan,$Entry,$Lab) {
    $change = $Entry.change
    $expr = @($Plan.configuration.root_module.resources | Where-Object address -CEQ $Entry.address)
    if ($expr.Count -ne 1 -or $change.after.registration_enabled -ne $false -or
        $change.after.Contains('resource_group_name') -or $change.after.Contains('private_dns_zone_name')) {
        throw 'Unexpected private DNS link.'
    }
    $base = "/subscriptions/$($Lab.subscriptionId)/resourceGroups/$($Lab.resourceGroup)/providers/Microsoft.Network"
    $targets = @{
        private_dns_zone_id = @('azurerm_private_dns_zone.sql',"$base/privateDnsZones/privatelink.database.windows.net")
        virtual_network_id = @('azurerm_virtual_network.lab',"$base/virtualNetworks/vnet-$($Lab.labId)")
    }
    foreach ($key in $targets.Keys) {
        $resource, $id = $targets[$key]
        $refs = @($expr[0].expressions[$key].references)
        if ("$resource.id" -cnotin $refs -or @($refs | Where-Object { $_ -cnotin $resource,"$resource.id" }).Count) {
            throw 'Unexpected private DNS link expression.'
        }
        if ($change.after[$key]) {
            if ($change.after[$key] -ne $id) { throw 'Private DNS link points outside this lab.' }
        } elseif ($change.after_unknown[$key] -ne $true) {
            throw 'Missing private DNS link target.'
        }
    }
}

function Assert-InitialPlan {
    param($Plan,$Lab)
    $expected = Get-InitialInventory $Lab
    if ($Plan.terraform_version -cne '1.11.4' -or $Plan.format_version -cne '1.2' -or
        $Plan.errored -ne $false -or $Plan.complete -ne $true -or $Plan.applyable -ne $true -or
        $Plan.resource_changes.Count -ne $expected.Count -or $Plan['resource_drift'] -or $Plan['deferred_changes']) {
        throw 'Unexpected Terraform plan metadata.'
    }
    $vars = $Plan.variables
    if ($vars.subscription_id.value -ne $Lab.subscriptionId -or $vars.location.value -cne $Lab.location -or
        $vars.prefix.value -cne $Lab.prefix -or $vars.sql_admin_name.value -cne $Lab.identityName) {
        throw 'Incorrect plan variables.'
    }
    # Terraform 1.11.4 includes data resources read during plan in prior_state.
    $prior = $Plan.prior_state.values.root_module
    if ($prior['child_modules'] -or $prior.resources.Count -ne 2) { throw 'Unexpected prior state.' }
    $data = @{}
    foreach ($entry in $prior.resources) {
        if ($entry.mode -cne 'data' -or $entry.address -cnotin 'data.azurerm_client_config.current','data.azurerm_resource_group.lab') {
            throw 'Unexpected data lookup.'
        }
        $data[$entry.address] = $entry.values
    }
    $who = $data['data.azurerm_client_config.current']
    $rg = $data['data.azurerm_resource_group.lab']
    $expiryUnix = ([datetimeoffset]$Lab.expiresUtc).ToUnixTimeSeconds()
    if ($who.client_id -ne $Lab.clientId -or $who.object_id -ne $Lab.principalId -or
        $who.tenant_id -ne $Lab.tenantId -or $who.subscription_id -ne $Lab.subscriptionId -or
        $rg.id -ne "/subscriptions/$($Lab.subscriptionId)/resourceGroups/$($Lab.resourceGroup)" -or
        $rg.tags.hpcLab -cne $Lab.labId -or $rg.tags.hpcExpiry -cne [string]$expiryUnix -or
        $Lab.controlResourceGroup -cne "rg-hpcctl-$($rg.tags.hpcLease.Substring(0,8))" -or
        $rg.location -ne $Lab.location) { throw 'Wrong provider or resource group.' }
    $ip = @{DC01='10.77.0.4';HN01='10.77.0.10';CN01='10.77.0.11';CN02='10.77.0.12'}
    foreach ($entry in $Plan.resource_changes) {
        $name = $expected[$entry.address]
        if ($entry.address -cnotin $expected.Keys -or $entry.mode -cne 'managed' -or
            $entry.type -cne $entry.address.Split('.')[0] -or $entry.change.actions.Count -ne 1 -or
            $entry.change.actions[0] -cne 'create' -or $null -ne $entry.change.before -or
            $entry.change['importing'] -or $entry['previous_address']) { throw 'Only the initial reviewed creation plan is allowed.' }
        $expected.Remove($entry.address)
        $a = $entry.change.after
        if ($entry.type -eq 'random_password') {
            if ($entry.provider_name -cne 'registry.terraform.io/hashicorp/random' -or $a.length -ne 32) { throw 'Wrong password settings.' }
            continue
        }
        if ($entry.provider_name -cne 'registry.terraform.io/hashicorp/azurerm' -or ($name -and $a.name -cne $name) -or
            ($name -and $entry.type -notin 'azurerm_mssql_database','azurerm_private_dns_zone_virtual_network_link' -and $a.resource_group_name -ne $Lab.resourceGroup) -or
            ($a['location'] -and $a.location -ne $Lab.location)) { throw 'Unexpected Azure resource or location.' }
        switch ($entry.type) {
            'azurerm_windows_virtual_machine' {
                $node = $entry.index
                $size = $Lab.nodeSizes[$node]
                $expectedIdentity = if ($node -eq 'HN01') { 'SystemAssigned' } else { '' }
                $identity = if ($a['identity']) { $a.identity[0].type } else { '' }
                if ($a.computer_name -cne $node -or $a.size -cne $size -or $vars.node_sizes.value[$node] -cne $size -or
                    $identity -cne $expectedIdentity -or $a.location -ne $Lab.location -or !$a.secure_boot_enabled -or
                    !$a.vtpm_enabled -or $a.os_disk[0].name -cne "os-$name" -or
                    $a.os_disk[0].storage_account_type -cne 'StandardSSD_LRS' -or
                    $a.source_image_reference[0].sku -cne '2025-datacenter-g2') { throw 'Unexpected VM profile.' }
            }
            'azurerm_network_interface' {
                if ($a.ip_configuration.Count -ne 1 -or $a.ip_configuration[0].private_ip_address -cne $ip[$entry.index] -or
                    $a.ip_configuration[0]['public_ip_address_id']) { throw 'Unexpected VM interface.' }
            }
            'azurerm_managed_disk' {
                if ($a.disk_size_gb -ne 32 -or $a.storage_account_type -ne 'StandardSSD_LRS' -or
                    $a.network_access_policy -cne 'DenyAll' -or $a.public_network_access_enabled -ne $false) {
                    throw 'Unexpected DC data disk.'
                }
            }
            'azurerm_mssql_server' {
                $admin = $a.azuread_administrator[0]
                if ($a.public_network_access_enabled -ne $false -or $a.minimum_tls_version -cne '1.2' -or
                    $admin.azuread_authentication_only -ne $true -or $admin.object_id -ne $Lab.principalId -or
                    $admin.tenant_id -ne $Lab.tenantId) { throw 'Unexpected SQL profile.' }
            }
            'azurerm_mssql_database' {
                if ($a.sku_name -cne $dbSkus[$name] -or !$a.transparent_data_encryption_enabled -or
                    $a.storage_account_type -cne 'Local') { throw 'Unexpected database profile.' }
            }
            'azurerm_private_dns_zone_virtual_network_link' { Assert-VS50DnsLink $Plan $entry $Lab }
            'azurerm_private_endpoint' {
                if ($a.custom_network_interface_name -cne "nic-$($Lab.labId)-sql" -or
                    $a.ip_configuration[0].private_ip_address -cne '10.77.1.10') { throw 'Unexpected SQL endpoint.' }
            }
        }
    }
    if ($expected.Count) { throw 'Missing expected resources.' }
}

function Assert-InitialWorkspace {
    param([string]$Actual,[string]$Reference)
    $known = @(Get-ChildItem -LiteralPath $Reference -File -Force)
    $all = @(Get-ChildItem -LiteralPath $Actual -Force)
    if ($all.Count -ne $known.Count) { throw 'Expected an empty-state, unchanged VS50 workspace.' }
    foreach ($entry in $known) {
        $path = Get-OperatorPath (Join-Path $Actual $entry.Name)
        if ((Get-FileHash -LiteralPath $path).Hash -cne (Get-FileHash -LiteralPath $entry.FullName).Hash) {
            throw 'Runtime configuration differs from the generated module.'
        }
    }
}

# Capture only the one JSON document needed for review. Never relay Terraform
# diagnostics, plan contents, deployment output or credentials to a CI stream.
# https://developer.hashicorp.com/terraform/cli/commands/show
function Invoke-PrivateTerraform {
    param([string[]]$Arguments,[switch]$Json)
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = $binary
    $info.WorkingDirectory = $infra
    $info.UseShellExecute = $false
    $info.RedirectStandardError = $true
    $info.RedirectStandardOutput = $true
    foreach ($arg in $Arguments) { $info.ArgumentList.Add($arg) }
    $process = [Diagnostics.Process]::Start($info)
    try {
        $err = $process.StandardError.BaseStream.CopyToAsync([IO.Stream]::Null)
        if ($Json) { $body = $process.StandardOutput.ReadToEndAsync() }
        else { $drain = $process.StandardOutput.BaseStream.CopyToAsync([IO.Stream]::Null) }
        $process.WaitForExit()
        $null = $err.GetAwaiter().GetResult()
        if (!$Json) { $null = $drain.GetAwaiter().GetResult() }
        if ($process.ExitCode) { throw "Terraform $($Arguments[0]) failed with exit $($process.ExitCode). Output suppressed." }
        if ($Json) {
            try { return $body.GetAwaiter().GetResult() | ConvertFrom-Json -AsHashtable -Depth 100 -ErrorAction Stop }
            catch { throw 'Invalid Terraform JSON response. Output suppressed.' }
        }
    } finally { $process.Dispose() }
}

if (($Action -eq 'Apply') -ne [bool]$ConfirmPlanSha256) { throw 'Apply requires -ConfirmPlanSha256. Omit it for Plan.' }
if ($env:RUNNER_DEBUG -or $DebugPreference -ne 'SilentlyContinue' -or
    $VerbosePreference -ne 'SilentlyContinue' -or (Get-ChildItem Env: | Where-Object {
        $_.Name -match '^TF_(CLI_ARGS|LOG|VAR_|DATA_DIR|WORKSPACE|CLI_CONFIG_FILE|PLUGIN_CACHE|REATTACH_PROVIDERS|DEV_)'
    })) { throw 'Clear debug options and Terraform overrides before planning.' }
$path = Get-OperatorPath $Manifest
$manifestHash = (Get-FileHash -LiteralPath $path).Hash
$spec = Read-OperatorJson $path
Assert-ApprovedRun $spec $path $manifestHash
Assert-AgentSession $spec
$workspace = Get-OperatorPath $Directory -OutsideGit
Assert-OperatorPrivate $workspace
$infra = Get-OperatorPath (Join-Path $workspace 'infra')
$review = Join-Path $workspace '.vs50'
if ($Action -eq 'Plan') { New-OperatorDirectory $review }
Assert-OperatorPrivate $review
$binary = (Get-Command terraform -CommandType Application)[0].Source
$planFile = Join-Path $review 'initial.tfplan'
$receipt = Join-Path $review 'review.json'
$dbSkus = [ordered]@{
    HPCScheduler='S3'; HPCManagement='S1'; HPCReporting='S1'; HPCMonitoring='S1'
    HPCDiagnostics='S0'; HPCHAStorage='S0'; HPCHAWitness='S0'
}
$lockFile = Join-Path $review 'active.lock'
$session = [IO.File]::Open($lockFile,'CreateNew','Write','None')
$temp = Join-Path $review ([guid]::NewGuid().ToString('N'))
try {
    New-OperatorDirectory $temp
    # https://developer.hashicorp.com/terraform/cli/config/config-file
    $env:TF_CLI_CONFIG_FILE = Join-Path $temp 'direct.tfrc'
    $env:TF_DATA_DIR = Join-Path $temp 'data'
    [IO.File]::WriteAllText($env:TF_CLI_CONFIG_FILE,"disable_checkpoint = true`nprovider_installation {`n  direct {}`n}`n")
    if ((Invoke-PrivateTerraform -Arguments @('version','-json') -Json).terraform_version -cne '1.11.4') {
        throw 'Use the reviewed Terraform 1.11.4 release.'
    }
    $reference = Join-Path $temp 'reference'
    $null = & "$PSScriptRoot/Initialize-AgentWorkspace.ps1" -Manifest $path -Destination $reference
    Assert-InitialWorkspace $infra "$reference/infra"
    if ($Action -eq 'Apply') {
        $null = Get-OperatorPath $planFile
        $approved = Read-OperatorJson $receipt
        if ($approved.manifest -cne $manifestHash -or $approved.sha256 -ne $ConfirmPlanSha256 -or
            (Get-FileHash -LiteralPath $planFile).Hash -ne $ConfirmPlanSha256) { throw 'Plan or manifest approval mismatch.' }
    }
    # Reinstall only locked providers in a fresh process-private directory on each invocation.
    # https://developer.hashicorp.com/terraform/cli/commands/init
    Invoke-PrivateTerraform -Arguments @('init','-no-color','-input=false','-lockfile=readonly')
    Invoke-PrivateTerraform -Arguments @('validate','-no-color')
    Assert-ApprovedRun $spec $path $manifestHash
    if ($Action -eq 'Plan') {
        Invoke-PrivateTerraform -Arguments @('plan','-no-color','-input=false','-lock-timeout=30s',"-out=$planFile")
        $null = Get-OperatorPath $planFile
        [IO.File]::SetUnixFileMode($planFile,[IO.UnixFileMode]'UserRead,UserWrite')
    }
    $hash = (Get-FileHash -LiteralPath $planFile).Hash
    if ($Action -eq 'Apply' -and $hash -ne $ConfirmPlanSha256) { throw 'Plan changed during preparation.' }
    $reviewData = Invoke-PrivateTerraform -Arguments @('show','-json',$planFile) -Json
    try { Assert-InitialPlan $reviewData $spec }
    catch { throw 'Initial plan rejected. Check topology, identity, exact Terraform release and provider schemas privately.' }
    finally { $reviewData = $null }
    Assert-InitialWorkspace $infra "$reference/infra"
    Assert-AgentSession $spec
    Assert-ApprovedRun $spec $path $manifestHash
    if ($hash -cne (Get-FileHash -LiteralPath $planFile).Hash) { throw 'Plan changed during review.' }
    if ($Action -eq 'Plan') {
        [IO.File]::WriteAllText($receipt,(@{manifest=$manifestHash;sha256=$hash} | ConvertTo-Json -Compress))
    } else {
        # Consume approval before deployment. An ambiguous failure requires manual reconciliation.
        # https://developer.hashicorp.com/terraform/cli/commands/apply
        [IO.File]::Move($receipt,(Join-Path $review 'apply-started.json'))
        Invoke-PrivateTerraform -Arguments @('apply','-input=false','-no-color','-lock-timeout=30s',$planFile)
        [IO.File]::Delete($planFile)
    }
    [pscustomobject]@{
        action=$Action; sha256=$hash; resourceGroup=$spec.resourceGroup; subscriptionId=$spec.subscriptionId
        labId=$spec.labId; location=$spec.location; nodeSizes=$spec.nodeSizes; sqlSkus=$dbSkus
        azureResources=32; generatedPasswords=9; estimatedRunUsd=$spec.estimatedRunUsd
        maxRunUsd=$spec.maxRunUsd; expiresUtc=$spec.expiresUtc
    }
} finally {
    $env:TF_CLI_CONFIG_FILE = $env:TF_DATA_DIR = $null
    $session.Dispose()
    [IO.File]::Delete($lockFile)
    if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Recurse -Force }
}
