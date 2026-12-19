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
. "$PSScriptRoot/Lab.Source.ps1"
if (Get-ChildItem 'Env:TF_CLI_ARGS*') { throw 'Clear Terraform argument overrides.' }
$target = Get-OperatorPath $Destination -New -OutsideGit
$parent = [IO.Path]::GetDirectoryName($target)
$config = Get-Content -Raw -LiteralPath $Manifest | ConvertFrom-Json -AsHashtable
if ($config.profile -cne 'Infra') { throw 'This workspace requires the Infra profile.' }
foreach ($field in 'subscriptionId','tenantId','principalId','clientId') {
    if ($config[$field] -isnot [string] -or $config[$field] -notmatch '\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z' -or
        [guid]$config[$field] -eq [guid]::Empty) { throw "Invalid manifest ID $field." }
}
foreach ($field in 'resourceGroup','location','prefix','labId','identityName','sqlServer') {
    if ($config[$field] -isnot [string]) { throw "Invalid manifest string $field." }
}
if ($config.resourceGroup -cne "rg-$($config.labId)" -or $config.clientId -eq $config.principalId -or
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
if (!$VmSize) {
    $VmSize = if ('Standard_D4s_v5' -cin $sizes) { 'Standard_D4s_v5' } else { $sizes[0] }
}
if ($VmSize -cnotin $sizes) { throw 'Unapproved VM size.' }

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
    vm_size = $VmSize
    sql_admin_name = $config.identityName
}
foreach ($name in $variables.Keys) {
    if ($hcl -notmatch ('variable\s+"' + $name + '"')) { throw "Missing lab variable $name." }
}

# https://registry.terraform.io/providers/hashicorp/azurerm/4.50.0/docs/data-sources/resource_group
# https://developer.hashicorp.com/terraform/language/meta-arguments/lifecycle#precondition
Set-AgentBlock '(?ms)^resource\s+"azurerm_resource_group"\s+"lab"\s*\{.*?^\}' {
    @"
# Admin-owned. The Terraform destroy path must never delete this group.
data "azurerm_resource_group" "lab" {
  name = "$($config.resourceGroup)"

  lifecycle {
    precondition {
      condition = (
        var.vm_size == "$VmSize" &&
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
if ($hcl -notmatch 'resource_provider_registrations\s*=\s*"none"' -or
    $hcl -notmatch 'login_username\s*=\s*var\.sql_admin_name\b' -or
    $hcl -notmatch 'name\s*=\s*"sql-\$\{local\.lab_id\}"') { throw 'Unexpected provider or SQL name binding.' }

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
    [pscustomobject]@{destination=$target; labId=$config.labId; group=$config.resourceGroup; vmSize=$VmSize; files=$runtime.Count}
} finally {
    if (Test-Path -LiteralPath $staging) { Remove-Item -LiteralPath $staging -Force -Recurse }
}
