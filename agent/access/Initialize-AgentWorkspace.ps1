#requires -Version 7.4
<#
.SYNOPSIS
    Build an isolated agent-only copy from this repository or the pinned original ZIP.
.DESCRIPTION
    No Azure login, provider startup or Terraform apply. The admin owns the resource group.
    Uses the original controller and the matching Terraform module, checked file by file.
.EXAMPLE
    ./access/Initialize-AgentWorkspace.ps1 -Manifest $manifestPath -Destination $runtime
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$Destination,
    [Parameter(Mandatory)][string]$Manifest,
    [string]$Source = (Join-Path $PSScriptRoot '../..'),
    [string]$VmSize
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Operator.Common.ps1"
. "$PSScriptRoot/Access.Model.ps1"
. "$PSScriptRoot/Lab.Source.ps1"
if (Get-ChildItem 'Env:TF_CLI_ARGS*') { throw 'Clear Terraform argument overrides.' }
$target = Get-OperatorPath $Destination -New -OutsideGit
$parent = [IO.Path]::GetDirectoryName($target)
$manifestText = Get-Content -Raw -LiteralPath $Manifest
$config = $manifestText | ConvertFrom-Json -AsHashtable
if ($config.profile -cne 'Infra') { throw 'This workspace requires the Infra profile.' }
foreach ($field in 'subscriptionId','tenantId','principalId','clientId') {
    if ($config[$field] -isnot [string] -or $config[$field] -notmatch '\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z' -or
        [guid]$config[$field] -eq [guid]::Empty) { throw "Invalid manifest ID $field." }
}
foreach ($field in 'resourceGroup','location','prefix','labId','identityName','sqlServer') {
    if ($config[$field] -isnot [string]) { throw "Invalid manifest string $field." }
}
if ($config.resourceGroup -cne (Get-AccessResourceGroupName $config) -or $config.clientId -eq $config.principalId -or
    $config.location -cnotmatch '\A[a-z][a-z0-9]{2,28}\z' -or
    $config.prefix -cnotmatch '\A[a-z][a-z0-9]{1,14}\z' -or
    $config.labId -cnotmatch ('\A' + $config.prefix + '-[0-9a-f]{8}\z') -or
    $config.identityName -cne "id-agent-$($config.labId)" -or $config.sqlServer -cne "sql-$($config.labId)") {
    throw 'Unexpected resource group, location, prefix or lab name binding.'
}

$sizes = $config['vmSizes']
if ($sizes -isnot [array] -or $sizes.Count -notin 1..4 -or
    @($sizes | Where-Object { $_ -isnot [string] -or $_ -cnotmatch '\AStandard_[A-Za-z0-9_]{2,48}\z' }).Count) {
    throw 'Manifest must list one to four approved Standard VM sizes.'
}
$client = Test-Client09 $config
$limited = $config['edition'] -ceq 'VisualStudio50'
if ($limited) {
    if ($PSBoundParameters.ContainsKey('VmSize')) { throw 'VisualStudio50 requires per-node sizes. Omit -VmSize.' }
    $hosts = @('DC01','HN01','CN01','CN02')
    $map = $config['nodeSizes']
    if ($map -isnot [Collections.IDictionary] -or $map.Count -ne 4 -or
        $sizes.Count -ne @($sizes | Sort-Object -Unique).Count -or
        @($sizes | Where-Object { $_ -cnotin 'Standard_D2s_v5','Standard_D4s_v5' }).Count) {
        throw 'Invalid VisualStudio50 SKU set or node map.'
    }
    # Keep a canonical order so the approval job can reconstruct byte-identical HCL.
    $nodeSizes = [ordered]@{}
    foreach ($node in $hosts) {
        if ($node -cnotin $map.Keys -or $map[$node] -isnot [string] -or $map[$node] -cnotin $sizes) {
            throw "Missing or unapproved VisualStudio50 size for $node."
        }
        $nodeSizes[$node] = $map[$node]
    }
    # Preserve the exact JSON value on PowerShell 7.4, which converts dates automatically.
    $document = [Text.Json.JsonDocument]::Parse($manifestText)
    try {
        $fields = @($document.RootElement.EnumerateObject() | Where-Object Name -ceq 'expiresUtc')
        if ($fields.Count -ne 1 -or $fields[0].Value.ValueKind -ne 'String') { throw 'Expected one UTC expiry.' }
        $expiresUtc = $fields[0].Value.GetString()
        try {
            $minutes = $document.RootElement.GetProperty('lifetimeMinutes').GetInt32()
            $max = $document.RootElement.GetProperty('maxRunUsd').GetDecimal()
            $estimate = $document.RootElement.GetProperty('estimatedRunUsd').GetDecimal()
        } catch { throw 'Expected a whole-minute duration and numeric VisualStudio50 USD amounts.' }
    } finally { $document.Dispose() }
    if ($config.location -cne 'westeurope' -or $minutes -lt 60 -or $minutes -gt 360 -or
        $max -lt 1 -or $max -gt 12 -or $estimate -le 0 -or $estimate -gt $max) {
        throw 'VisualStudio50 location, duration or approved USD budget is invalid.'
    }
    $deadline = [datetimeoffset]::MinValue
    $culture = [Globalization.CultureInfo]::InvariantCulture
    if (![datetimeoffset]::TryParseExact($expiresUtc,"yyyy-MM-dd'T'HH:mm:ss'Z'",$culture,
            [Globalization.DateTimeStyles]::AssumeUniversal,[ref]$deadline) -or
        $deadline -le [datetimeoffset]::UtcNow -or $deadline -gt [datetimeoffset]::UtcNow.AddMinutes($minutes)) {
        throw 'VisualStudio50 requires a future UTC expiry in yyyy-MM-ddTHH:mm:ssZ format.'
    }
    $entries = @($hosts | ForEach-Object { "$_ = `"$($nodeSizes[$_])`"" }) -join ', '
    $sizeCheck = @"
var.node_sizes == tomap({ $entries }) &&
        local.agent_budget_allowed
"@
} else {
    if ($config['nodeSizes'] -or $config['expiresUtc']) { throw 'Unexpected per-node configuration for this edition.' }
    if (!$VmSize) {
        $VmSize = if ('Standard_D4s_v5' -cin $sizes) { 'Standard_D4s_v5' } else { $sizes[0] }
    }
    if ($VmSize -cnotin $sizes -or ($client -and $VmSize -cne 'Standard_D4s_v5')) { throw 'Unapproved VM size.' }
    $sizeCheck = "var.vm_size == `"$VmSize`""
}

# This converter targets one reviewed release. Require a single match for every change.
function Set-AgentBlock {
    param([string]$Pattern,[scriptblock]$Rewrite)
    $matchesFound = @(foreach ($path in $tfPaths) {
        foreach ($match in [regex]::Matches($runtime[$path],$Pattern)) {
            @{path=$path; match=$match}
        }
    })
    if ($matchesFound.Count -ne 1) { throw "Expected one release declaration for $Pattern." }
    $targetPath = $matchesFound[0].path
    $item = $matchesFound[0].match
    $updated = & $Rewrite $item.Value
    $runtime[$targetPath] = $runtime[$targetPath].Remove($item.Index,$item.Length).Insert($item.Index,$updated)
}

$runtime = Read-LabSource $Source
$tfPaths = @($runtime.Keys | Where-Object { $_ -clike 'infra/*.tf' })
$hcl = ($runtime[$tfPaths] -join "`n")
if ($hcl -match '(?m)^\s*(backend|cloud|resource_providers_to_register)\s' -or
    $hcl -notmatch 'data\s+"azurerm_client_config"\s+"current"' -or
    $hcl -notmatch 'azuread_administrator\s*\{' -or
    $hcl -notmatch 'object_id\s*=\s*data\.azurerm_client_config\.current\.object_id') {
    throw 'Unexpected backend, registration or SQL identity model.'
}
$variables = [ordered]@{
    subscription_id = $config.subscriptionId
    location = $config.location
    prefix = $config.prefix
}
if ($limited) {
    Set-AgentBlock '(?ms)^variable\s+"vm_size"\s*\{.*?^\}' {
        @"
# Fixed names and per-node costs are checked against the manifest in main.tf.
variable "node_sizes" {
  type     = map(string)
  nullable = false
}

locals {
  agent_expires_utc = "$expiresUtc"
  agent_lifetime_minutes = $minutes
  agent_estimated_run_usd = $($estimate.ToString('G29',$culture))
  agent_max_run_usd = $($max.ToString('G29',$culture))
  agent_budget_allowed = (
    local.agent_lifetime_minutes >= 60 && local.agent_lifetime_minutes <= 360 &&
    local.agent_max_run_usd >= 1 && local.agent_max_run_usd <= 12 &&
    local.agent_estimated_run_usd > 0 && local.agent_estimated_run_usd <= local.agent_max_run_usd
  )
}
"@
    }
    $variables.node_sizes = $nodeSizes
} else { $variables.vm_size = $VmSize }
if ($config['authentication'] -ceq 'LocalCertificate' -and !$limited) {
    $variables.workgroup_ca = $true
    $sizeCheck = "var.workgroup_ca && $sizeCheck"
}
if ($client) {
    $variables.client_enabled = $true
    $variables.client_vm_size = $config.clientVmSize
    $sizeCheck = "var.client_enabled && var.client_vm_size == `"$($config.clientVmSize)`" && $sizeCheck"
} else {
    $sizeCheck = "!var.client_enabled && $sizeCheck"
}
$variables.sql_admin_name = $config.identityName
$hcl = ($runtime[$tfPaths] -join "`n")
foreach ($name in $variables.Keys) {
    if ($hcl -notmatch ('variable\s+"' + $name + '"')) { throw "Missing lab variable $name." }
}

# https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/data-sources/resource_group
# https://developer.hashicorp.com/terraform/language/meta-arguments/lifecycle#precondition
Set-AgentBlock '(?ms)^resource\s+"azurerm_resource_group"\s+"lab"\s*\{.*?^\}' {
    @"
# Admin-owned. The Terraform destroy path must never delete this group.
data "azurerm_resource_group" "lab" {
  name = "$($config.resourceGroup)"

  lifecycle {
    precondition {
      condition = (
        $sizeCheck &&
        var.sql_admin_name == "$($config.identityName)" &&
        var.prefix == "$($config.prefix)" &&
        var.location == "$($config.location)" &&
        lower(var.subscription_id) == lower("$($config.subscriptionId)") &&
        lower(data.azurerm_client_config.current.subscription_id) == lower("$($config.subscriptionId)") &&
        lower(data.azurerm_client_config.current.tenant_id) == lower("$($config.tenantId)") &&
        lower(data.azurerm_client_config.current.client_id) == lower("$($config.clientId)") &&
        lower(data.azurerm_client_config.current.object_id) == lower("$($config.principalId)")
      )
      error_message = "Wrong lab, VM size, subscription, tenant or agent identity."
    }
    postcondition {
      condition = (
        lower(self.id) == lower("/subscriptions/$($config.subscriptionId)/resourceGroups/$($config.resourceGroup)") &&
        lower(self.location) == lower("$($config.location)")
      )
      error_message = "Unexpected resource group or location."
    }
  }
}
"@
}
foreach ($path in $tfPaths) {
    $runtime[$path] = $runtime[$path] -creplace '(?<![\w.])azurerm_resource_group\.lab\b','data.azurerm_resource_group.lab'
}
Set-AgentBlock '(?m)^[ \t]*lab_id[ \t]*=[ \t]*"\$\{var\.prefix\}-\$\{random_id\.lab\.hex\}"[^\r\n]*' {
    '  lab_id = "' + $config.labId + '"'
}
# No unused random suffix, no automatic ARM provider registration. SQL administration
# already uses the identity from data.azurerm_client_config.current in the original HCL.
Set-AgentBlock '(?ms)^resource\s+"random_id"\s+"lab"\s*\{.*?^\}' { '' }
# The controller handles provider registration and regional checks separately.
# Provider preflight would issue additional API requests under the agent identity.
foreach ($flag in 'locations','resource_providers','preflight_enabled') {
    if ($runtime['infra/versions.tf'] -notmatch "(?m)^\s*$flag\s*=\s*false\s*$") {
        throw 'Unexpected provider validation scope.'
    }
}
if ($hcl -notmatch 'resource_provider_registrations\s*=\s*"none"' -or
    $hcl -notmatch 'login_username\s*=\s*var\.sql_admin_name\b' -or
    $hcl -notmatch 'name\s*=\s*"sql-\$\{local\.lab_id\}"') { throw 'Unexpected provider or SQL name binding.' }

if ($limited) {
    Set-AgentBlock '(?m)^  size[ \t]*= each\.key == "CL01" \? var\.client_vm_size : var\.vm_size\r?$' {
        '  size = var.node_sizes[each.key]'
    }
    Set-AgentBlock '(?m)^    name[ \t]*= var\.client_enabled \? "os-\$\{local\.lab_id\}-\$\{lower\(each\.key\)\}" : null\r?$' {
        '    name = "os-${local.lab_id}-${lower(each.key)}"'
    }
    Set-AgentBlock '(?m)^  custom_network_interface_name[ \t]*= var\.client_enabled \? "nic-\$\{local\.lab_id\}-sql" : null\r?$' {
        '  custom_network_interface_name = "nic-${local.lab_id}-sql"'
    }
    Set-AgentBlock '(?m)^resource "azurerm_managed_disk" "directory" \{' {
        param($header)
        $header + "`n" + '  network_access_policy = "DenyAll"' + "`n  public_network_access_enabled = false"
    }
    # Guard each creating/updating resource individually, never the group lookup:
    # teardown must remain possible. A saved plan can outlive its planning time.
    # https://developer.hashicorp.com/terraform/language/functions/plantimestamp
    # https://developer.hashicorp.com/terraform/language/functions/timestamp
    $timeGate = @'
  lifecycle {
    precondition {
      condition     = timecmp(plantimestamp(), local.agent_expires_utc) < 0
      error_message = "VisualStudio50 deadline reached before planning."
    }
    precondition {
      condition     = timecmp(timestamp(), local.agent_expires_utc) < 0
      error_message = "VisualStudio50 deadline reached during apply."
    }
  }
'@
    $declaration = '(?m)^resource "azurerm_[a-z0-9_]+" "[a-z0-9_]+" \{'
    $count = 0
    foreach ($path in $tfPaths) {
        $count += [regex]::Matches($runtime[$path],$declaration).Count
        $runtime[$path] = $runtime[$path] -creplace $declaration,('$0' + "`n" + $timeGate + "`n")
    }
    if ($count -ne 20) { throw 'Unexpected VisualStudio50 resource inventory.' }
}

if (!$PSCmdlet.ShouldProcess($target,'Create isolated Terraform runtime from verified HPC lab sources')) { return }
$staging = Join-Path $parent ('.lab-init-' + [guid]::NewGuid().ToString('N'))
New-OperatorDirectory $staging
try {
    Assert-OperatorPrivate $staging
    foreach ($path in $runtime.Keys) {
        $file = Join-Path $staging $path
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file))
        [IO.File]::WriteAllText($file,$runtime[$path])
    }
    $varsFile = Join-Path $staging 'infra/agent.auto.tfvars.json'
    [IO.File]::WriteAllText($varsFile,($variables | ConvertTo-Json))
    $terraform = (Get-Command terraform -CommandType Application)[0].Source
    & $terraform "-chdir=$staging/infra" fmt -no-color | Out-Null
    if ($LASTEXITCODE) { throw 'Terraform could not parse the generated module.' }
    [IO.Directory]::Move($staging,$target)
    $result = [ordered]@{destination=$target; labId=$config.labId; group=$config.resourceGroup}
    if ($limited) { $result.nodeSizes = $nodeSizes; $result.expiresUtc = $expiresUtc }
    else { $result.vmSize = $VmSize }
    if ($client) { $result.clientVmSize = $config.clientVmSize }
    $result.files = $runtime.Count
    [pscustomobject]$result
} finally {
    if (Test-Path -LiteralPath $staging) { Remove-Item -LiteralPath $staging -Force -Recurse }
}
