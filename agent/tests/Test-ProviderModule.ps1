#requires -Version 7.4
# Optional provider-backed validation of the converted module, no Azure credentials.
# Both providers are mocked in all lab tests. -LoopbackProviders also checks
# real Random resources in a disposable, local-only module without Azure.
# https://slawak.github.io/opentofu-sandbox-enabled/
[CmdletBinding()]
param(
    [string]$SchemaPath,
    [ValidateSet('Standard','VisualStudio50','Local07','Client09')]
    [string[]]$Edition = @('Standard','VisualStudio50','Local07','Client09'),
    [switch]$LoopbackProviders,
    [string]$LoopbackArchive,
    [switch]$WithOpenTofu
)
if ($LoopbackProviders -and $SchemaPath) { throw 'Choose static schema or loopback provider validation.' }
if ($LoopbackProviders -or $LoopbackArchive -or $WithOpenTofu) {
    . "$PSScriptRoot/../../tests/Loopback.ps1"
    Assert-LoopbackOptions $LoopbackProviders
}
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if (!$SchemaPath -and !$LoopbackProviders) {
    # A developer override can defeat readonly lock checks even after init.
    # Honor normal mirrors, but reject this path for development providers.
    $cliConfig = if ($env:TF_CLI_CONFIG_FILE) { $env:TF_CLI_CONFIG_FILE }
        elseif ($IsWindows) { "$env:APPDATA/terraform.rc" } else { "$HOME/.terraformrc" }
    if ($env:TF_REATTACH_PROVIDERS -or
        ((Test-Path -LiteralPath $cliConfig -PathType Leaf) -and
         (Select-String -LiteralPath $cliConfig -Pattern '\bdev_overrides\b' -Quiet))) {
        throw 'Clear development overrides before the standard provider tests.'
    }
}
$root = [IO.Directory]::CreateTempSubdirectory('hpc-provider-').FullName
$repo = (Resolve-Path "$PSScriptRoot/../..").Path
$spec = @{
    profile='Infra'; prefix='hpcad8364'; labId='hpcad8364-1234abcd'
    identityName='id-agent-hpcad8364-1234abcd'; sqlServer='sql-hpcad8364-1234abcd'
    subscriptionId='11111111-2222-3333-4444-555555555555'; tenantId='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'
    clientId='cccccccc-cccc-cccc-cccc-cccccccccccc'; principalId='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
    resourceGroup='rg-hpcad8364-1234abcd'; location='westeurope'; vmSizes=@('Standard_D4s_v5')
}
function Test-AgentModule {
    param([string]$Edition)
    $workspace = Join-Path $root $Edition
    $manifest = $spec.Clone()
    if ($Edition -in 'Local07','Client09') {
        $manifest.authentication = 'LocalCertificate'
        $manifest.location = 'swedencentral'
        $manifest.caNode = 'CA01'
        if ($Edition -eq 'Client09') {
            $manifest.clientVmSize = 'Standard_D2as_v7'
            $manifest.vmSizes += $manifest.clientVmSize
        }
    } elseif ($Edition -eq 'VisualStudio50') {
        $manifest.edition = $Edition
        $manifest.lifetimeMinutes = 60
        $manifest.estimatedRunUsd = 3.13d
        $manifest.maxRunUsd = 12
        $manifest.vmSizes = @('Standard_D2s_v5','Standard_D4s_v5')
        $manifest.nodeSizes = @{HN01='Standard_D4s_v5';CN01='Standard_D2s_v5';CN02='Standard_D2s_v5';DC01='Standard_D2s_v5'}
        $manifest.expiresUtc = [datetime]::UtcNow.AddHours(1).ToString('yyyy-MM-ddTHH:mm:ssZ')
    }
    $manifest | ConvertTo-Json | Set-Content "$root/$Edition.json"
    $null = & "$PSScriptRoot/../access/Initialize-AgentWorkspace.ps1" -Destination $workspace -Manifest "$root/$Edition.json"
    $module = "$workspace/infra"

    # https://developer.hashicorp.com/terraform/language/tests/mocking
    # Reuse the positive lab assertions. Add a profile-specific negative run below.
    # Workspace.Tests also exercises the constraints without external providers.
    $original = $mockSuite
    $start = $original.IndexOf('run "lab_contract"')
    $end = $original.IndexOf('run "reject_placeholder"')
    if ($Edition -eq 'Local07') {
        $start = $original.IndexOf('run "workgroup_ca"')
        $end = $original.IndexOf('run "client_09"')
    } elseif ($Edition -eq 'Client09') {
        $start = $original.IndexOf('run "client_09"')
        $end = $original.IndexOf('run "client_v5"')
    }
    if ($start -lt 0 -or $end -le $start) { throw 'Upstream Terraform suite layout changed.' }
    $contract = $original.Substring($start,$end-$start)
    if ($contract -match '(?m)^\s*(provider|providers|module)\b' -or
        [regex]::Matches($contract,'(?m)^run ').Count -ne 1) { throw 'Review the upstream mock suite.' }
    # Keep one shared set of valid ARM link IDs for both modules.
    $mocks = $original.Substring(0,$original.IndexOf('variables {'))
    if ($mocks -match '(?m)^\s*(provider|providers|module)\b' -or
        $mocks -notmatch '(?m)^mock_provider "azurerm" \{' -or
        $mocks -notmatch '(?m)^mock_provider "random" \{') { throw 'Require isolated mock providers.' }
    $rg = @'
  mock_data "azurerm_resource_group" {
    defaults = {
      id       = "/subscriptions/11111111-2222-3333-4444-555555555555/resourceGroups/rg-hpcad8364-1234abcd"
      location = "westeurope"
    }
  }
'@
    $rg = $rg.Replace('westeurope',$manifest.location)
    $mocks = $mocks.Replace('mock_provider "azurerm" {',('mock_provider "azurerm" {' + "`n" + $rg))
    if ($Edition -in 'Local07','Client09') {
        # The manifest must supply both switches. Do not mask missing tfvars
        # by letting the upstream test file override the converter's output.
        $contract = $contract -creplace '(?ms)^  variables \{.*?^  \}', ''
    }
    if ($Edition -eq 'Local07') {
        $contract += @'
run "reject_unapproved_client" {
  command = plan
  variables { client_enabled = true }
  expect_failures = [data.azurerm_resource_group.lab]
}
'@
    } elseif ($Edition -eq 'Client09') {
        $contract += @'
run "reject_missing_client" {
  command = plan
  variables { client_enabled = false }
  expect_failures = [data.azurerm_resource_group.lab]
}
run "reject_client_upgrade" {
  command = plan
  variables { client_vm_size = "Standard_D4s_v5" }
  expect_failures = [data.azurerm_resource_group.lab]
}
run "reject_server_resize" {
  command = plan
  variables { vm_size = "Standard_D2as_v7" }
  expect_failures = [data.azurerm_resource_group.lab]
}
'@
    } elseif ($Edition -eq 'VisualStudio50') {
        $contract = $contract.TrimEnd()
        if (!$contract.EndsWith('}')) { throw 'Unexpected lab_contract terminator.' }
        $contract = $contract.Substring(0,$contract.Length-1) + @'
  assert {
    condition = alltrue([
      for key, vm in azurerm_windows_virtual_machine.node :
      vm.size == (key == "HN01" ? "Standard_D4s_v5" : "Standard_D2s_v5") &&
      vm.os_disk[0].name == "os-${local.lab_id}-${lower(key)}" &&
      vm.os_disk[0].storage_account_type == "StandardSSD_LRS"
    ])
    error_message = "Expected VisualStudio50 per-node sizes and four named Standard SSDs."
  }
  assert {
    condition = (
      azurerm_private_endpoint.sql.custom_network_interface_name == "nic-${local.lab_id}-sql" &&
      azurerm_managed_disk.directory.network_access_policy == "DenyAll" &&
      !azurerm_managed_disk.directory.public_network_access_enabled
    )
    error_message = "The endpoint NIC or DC disk exposure differs from the intended policy."
  }
}
run "reject_compute_upgrade" {
  command = plan
  variables {
    node_sizes = {
      DC01 = "Standard_D2s_v5"
      HN01 = "Standard_D4s_v5"
      CN01 = "Standard_D4s_v5"
      CN02 = "Standard_D2s_v5"
    }
  }
  expect_failures = [data.azurerm_resource_group.lab]
}
'@
    }
    $null = New-Item -ItemType Directory -Path "$module/tests"
    $mocks + "`n" + $contract | Set-Content "$module/tests/agent.tftest.hcl"
    & terraform "-chdir=$module" fmt -no-color tests/agent.tftest.hcl | Out-Null
    if ($LASTEXITCODE) { throw 'Mock test syntax failed.' }
    if ($SchemaPath) {
        # Optional static mode works even where provider plugin sockets are unavailable.
        $null = New-Item -ItemType Directory -Path "$workspace/tests"
        Copy-Item -LiteralPath "$repo/tests/azurerm_schema.py" -Destination "$workspace/tests/"
        & python3 "$workspace/tests/azurerm_schema.py" $SchemaPath
        if ($LASTEXITCODE) { throw 'Static AzureRM schema check failed.' }
        Write-Host "PASS $Edition static schema and mock HCL syntax only. Provider validation and mock apply not requested."
        return
    }
    $count = @{Standard=1; VisualStudio50=2; Local07=2; Client09=4}[$Edition]
    if ($LoopbackProviders) {
        Test-LoopbackModule $context $module 'agent.tftest.hcl' $count
        if ($Edition -eq 'VisualStudio50') { Test-LoopbackInventory $context $module $mocks }
        return
    }
    & terraform "-chdir=$module" init -backend=false -input=false -lockfile=readonly -no-color
    if ($LASTEXITCODE) { throw 'Provider init failed.' }
    & terraform "-chdir=$module" validate -no-color
    if ($LASTEXITCODE) { throw 'Provider validation failed.' }
    # The disposable module contains only the generated mock suite.
    $testLog = & terraform "-chdir=$module" test -no-color
    $code = $LASTEXITCODE
    $testLog | Write-Host
    if ($code -or ($testLog -join "`n") -notmatch "Success! $count passed, 0 failed\.") {
        throw 'Mock-provider suite failed or did not execute all runs.'
    }
}

try {
    . "$repo/agent/access/LocalHpc.Common.ps1"
    $mockSuite = Read-LocalHpcMockSuite "$repo/infra/tests/lab.tftest.hcl"
    if ($LoopbackProviders) {
        . "$repo/agent/access/Operator.Common.ps1"
        . "$repo/agent/access/Lab.Source.ps1"
        & "$repo/tests/DependencyPins.Tests.ps1"
        $sources = Read-LabSource $repo
        $context = New-LoopbackContext $root $LoopbackArchive -WithOpenTofu:$WithOpenTofu
        Test-LoopbackBase $context $root $sources $mockSuite
    }
    foreach ($item in $Edition) { Test-AgentModule -Edition $item }
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force
}
