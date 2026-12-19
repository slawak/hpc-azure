#requires -Version 7.4
# Optional provider-backed validation of the converted module, no Azure credentials.
# Both providers are mocked. Use a disposable clean CI runner with trusted providers.
[CmdletBinding()]
param([string]$SchemaPath)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root = [IO.Directory]::CreateTempSubdirectory('hpc-provider-').FullName
$repo = (Resolve-Path "$PSScriptRoot/../..").Path
$spec = @{
    profile='Infra'; prefix='hpcad8364'; labId='hpcad8364-1234abcd'
    identityName='id-agent-hpcad8364-1234abcd'; sqlServer='sql-hpcad8364-1234abcd'
    subscriptionId='11111111-2222-3333-4444-555555555555'; tenantId='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'
    clientId='cccccccc-cccc-cccc-cccc-cccccccccccc'; principalId='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
    resourceGroup='rg-hpcad8364-1234abcd'; location='westeurope'; vmSizes=@('Standard_D4s_v5')
}
try {
    $spec | ConvertTo-Json | Set-Content "$root/manifest.json"
    $null = & "$PSScriptRoot/../access/Initialize-AgentWorkspace.ps1" -Destination "$root/lab" -Manifest "$root/manifest.json"
    $module = "$root/lab/infra"
    if ($SchemaPath) {
        # Optional static mode works even where provider plugin sockets are unavailable.
        $null = New-Item -ItemType Directory -Path "$root/lab/tests"
        Copy-Item -LiteralPath "$repo/tests/azurerm_schema.py" -Destination "$root/lab/tests/"
        & python3 "$root/lab/tests/azurerm_schema.py" $SchemaPath
        if ($LASTEXITCODE) { throw 'Static AzureRM schema check failed.' }
        Write-Host 'PASS static schema only. Provider validation and mock apply not requested.'
        return
    }

    # https://developer.hashicorp.com/terraform/language/tests/mocking
    # Reuse the positive lab assertions. The negative variable tests use the base
    # module. The converted module has extra guards exercised in Workspace.Tests.
    $original = Get-Content -Raw -LiteralPath "$repo/infra/tests/lab.tftest.hcl"
    $start = $original.IndexOf('run "lab_contract"')
    $end = $original.IndexOf('run "reject_placeholder"')
    if ($start -lt 0 -or $end -le $start) { throw 'Upstream Terraform suite layout changed.' }
    $contract = $original.Substring($start,$end-$start)
    if ($contract -match '(?m)^\s*(provider|providers|module)\b' -or
        [regex]::Matches($contract,'(?m)^run ').Count -ne 1) { throw 'Review the upstream mock suite.' }
    $mocks = @'
mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      object_id       = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
      tenant_id       = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
      subscription_id = "11111111-2222-3333-4444-555555555555"
      client_id       = "cccccccc-cccc-cccc-cccc-cccccccccccc"
    }
  }
  mock_data "azurerm_resource_group" {
    defaults = {
      id       = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcad8364-1234abcd"
      location = "westeurope"
    }
  }
  mock_resource "azurerm_mssql_server" {
    defaults = {
      fully_qualified_domain_name = "sql-hpcad8364-1234abcd.database.windows.net"
    }
  }
}
mock_provider "random" {}
'@
    $null = New-Item -ItemType Directory -Path "$module/tests"
    $mocks + "`n" + $contract | Set-Content "$module/tests/agent.tftest.hcl"
    & terraform "-chdir=$module" init -backend=false -input=false -lockfile=readonly -no-color
    if ($LASTEXITCODE) { throw 'Provider init failed.' }
    & terraform "-chdir=$module" validate -no-color
    if ($LASTEXITCODE) { throw 'Provider validation failed.' }
    & terraform "-chdir=$module" test -filter=tests/agent.tftest.hcl -no-color
    if ($LASTEXITCODE) { throw 'Mock-provider suite failed.' }
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force
}
