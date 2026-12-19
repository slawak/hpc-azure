#requires -Version 7.4
<#
.SYNOPSIS
    Creates an agent-only working copy from the pinned original lab archive.
.DESCRIPTION
    Run as the isolated agent. No cloud login, Azure request or Terraform apply.
    Only the original ZIP is trusted. For a directory input also compare its runtime files.
    The existing resource group remains outside the agent's Terraform state.
.EXAMPLE
    ./access/Initialize-AgentWorkspace.ps1 -Source ./HPC8364-ADCS-Labor.zip -Manifest ./agent.json -Destination ./lab
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$Source,
    [Parameter(Mandatory)][string]$Destination,
    [Parameter(Mandatory)][string]$Manifest,
    [string]$ReleaseArchive
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# Archive from 2026-12-18, branch main at 6e97e41. A short commit ID alone is insufficient.
$releaseHash = '476e7f1025f492549e188b48bf85abee354b0888068b0a763569cdc952cb8913'
$root = Get-Item -LiteralPath $Source -Force
$target = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Destination)
$parent = [IO.Path]::GetDirectoryName($target)
if (!$parent -or !(Test-Path -LiteralPath $parent -PathType Container) -or (Test-Path -LiteralPath $target)) {
    throw 'Destination must be new with an existing private parent directory.'
}
if ($root.PSIsContainer) {
    if (!$ReleaseArchive) { $ReleaseArchive = Join-Path $root.Parent.FullName 'HPC8364-ADCS-Labor.zip' }
    $archive = Get-Item -LiteralPath $ReleaseArchive
} else {
    if ($ReleaseArchive) { throw 'Use -ReleaseArchive only with an extracted source directory.' }
    $archive = $root
}
if ($archive.PSIsContainer -or $archive.Length -gt 2MB) { throw 'Expected the original lab ZIP.' }
$bytes = [IO.File]::ReadAllBytes($archive.FullName)
if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) -ne $releaseHash) {
    throw 'Unrecognized release. Use the original unmodified HPC8364-ADCS-Labor.zip.'
}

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

function Read-AgentRuntime {
    # Never run git against an unpacked tree or copy a local .git, .lab, backend or tfstate.
    $files = @{}
    $stream = [IO.MemoryStream]::new($bytes,$false)
    $zip = [IO.Compression.ZipArchive]::new($stream,[IO.Compression.ZipArchiveMode]::Read)
    try {
        foreach ($entry in $zip.Entries) {
            if ($entry.FullName -cnotmatch '\Ahpc-azure-ad/(Invoke-Lab\.ps1|\.gitignore|src/(?:guest/)?[A-Za-z0-9_-]+\.ps1|infra/(?:[A-Za-z0-9_-]+\.tf|\.terraform\.lock\.hcl))\z') { continue }
            $name = $Matches[1]
            if ($files.ContainsKey($name)) { throw "Duplicate entry $name." }
            $reader = [IO.StreamReader]::new($entry.Open(),[Text.UTF8Encoding]::new($false,$true))
            try { $files[$name] = $reader.ReadToEnd() } finally { $reader.Dispose() }
            if ($root.PSIsContainer) {
                $extracted = Join-Path $root.FullName $name
                if (!(Test-Path -LiteralPath $extracted -PathType Leaf) -or
                    ![string]::Equals([IO.File]::ReadAllText($extracted),$files[$name],[StringComparison]::Ordinal)) {
                    throw "Extracted release differs from ZIP at $name."
                }
            }
        }
        foreach ($name in 'Invoke-Lab.ps1','.gitignore','src/Workflow.ps1','src/Pki.ps1','src/guest/Main.ps1',
            'infra/main.tf','infra/sql.tf','infra/outputs.tf','infra/variables.tf','infra/.terraform.lock.hcl') {
            if (!$files.ContainsKey($name)) { throw "Missing release file $name." }
        }
        return $files
    } finally { $zip.Dispose(); $stream.Dispose() }
}

# This converter targets one immutable archive. Require a single match for every change.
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

$runtime = Read-AgentRuntime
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
        var.prefix == "$($config.prefix)" &&
        var.location == "$($config.location)" &&
        lower(var.subscription_id) == lower("$($config.subscriptionId)") &&
        lower(data.azurerm_client_config.current.subscription_id) == lower("$($config.subscriptionId)") &&
        lower(data.azurerm_client_config.current.tenant_id) == lower("$($config.tenantId)") &&
        lower(data.azurerm_client_config.current.client_id) == lower("$($config.clientId)") &&
        lower(data.azurerm_client_config.current.object_id) == lower("$($config.principalId)")
      )
      error_message = "Wrong deployment, tenant, subscription or agent identity."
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
# https://registry.terraform.io/providers/hashicorp/azurerm/4.50.0/docs#resource_provider_registrations
Set-AgentBlock '(?ms)^provider\s+"azurerm"\s*\{.*?^\}' {
    param($block)
    $block = $block -creplace '(?m)^[ \t]*(?:resource_provider_registrations|skip_provider_registration)[ \t]*=[^\r\n]*\r?\n',''
    return $block.Insert($block.IndexOf('{') + 1,"`n  resource_provider_registrations = `"none`"")
}
# The SQL administrator object ID still comes from data.azurerm_client_config.current.
# https://registry.terraform.io/providers/hashicorp/azurerm/4.50.0/docs/resources/mssql_server
Set-AgentBlock '(?ms)^resource\s+"azurerm_mssql_server"\s+"lab"\s*\{.*?^\}' {
    param($block)
    $namePattern = '(?m)^  name[ \t]*=[^\r\n]*'
    $loginPattern = '(?m)^[ \t]+login_username[ \t]*=[^\r\n]+'
    if ([regex]::Matches($block,$namePattern).Count -ne 1 -or [regex]::Matches($block,$loginPattern).Count -ne 1) {
        throw 'Unexpected SQL declaration.'
    }
    $block = $block -creplace $namePattern,('  name = "' + $config.sqlServer + '"')
    if ($block -cmatch 'login_username\s*=\s*var\.([A-Za-z0-9_]+)') {
        $loginVariable = $Matches[1]
        if ($variables.Contains($loginVariable)) { throw 'Conflicting SQL login variable.' }
        $variables[$loginVariable] = $config.identityName
    }
    return $block -creplace $loginPattern,('    login_username = "' + $config.identityName + '"')
}

if (!$PSCmdlet.ShouldProcess($target,'Create isolated Terraform runtime from verified HPC lab ZIP')) { return }
$staging = Join-Path $parent ('.lab-init-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $staging
try {
    if (!$IsWindows) { [IO.File]::SetUnixFileMode($staging,[IO.UnixFileMode]'UserRead,UserWrite,UserExecute') }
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
    [pscustomobject]@{destination=$target; labId=$config.labId; group=$config.resourceGroup; releaseSha256=$releaseHash}
} finally {
    if (Test-Path -LiteralPath $staging) { Remove-Item -LiteralPath $staging -Force -Recurse }
}
