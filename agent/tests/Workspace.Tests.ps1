#requires -Version 7.4
[CmdletBinding()]
param([string]$LabZip)

# Synthetic contract test. No Azure credentials or original HPC release are needed.
# The pinned production converter is never changed. Only a temporary test copy
# is bound to the fixture ZIP, which cannot be used against the production copy.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if (!(Get-Command terraform -CommandType Application -ErrorAction SilentlyContinue)) {
    throw 'Install Terraform 1.11.4 to run the workspace test.'
}
$converter = Join-Path $PSScriptRoot '../access/Initialize-AgentWorkspace.ps1'
$fixture = [IO.Directory]::CreateTempSubdirectory('hpc-workspace-').FullName
$sample = Join-Path $fixture 'fixture/hpc-azure-ad'
$zip = Join-Path $fixture 'fixture/HPC8364-ADCS-Labor.zip'
$script = Join-Path $fixture 'synthetic-only.ps1'
$target = Join-Path $fixture 'fresh lab'
$json = Join-Path $fixture 'manifest.json'
$manifest = @{
    profile='Infra'; prefix='hpcad8364'; labId='hpcad8364-0123abcd'
    identityName='id-agent-hpcad8364-0123abcd'; sqlServer='sql-hpcad8364-0123abcd'
    subscriptionId=[guid]::NewGuid().ToString(); tenantId=[guid]::NewGuid().ToString()
    clientId=[guid]::NewGuid().ToString(); principalId=[guid]::NewGuid().ToString()
    resourceGroup='rg-hpcad8364-0123abcd'; location='westeurope'
}
function Assert-Test($Ok,$Message) { if (!$Ok) { throw $Message } }
function Expect-Error($Block,$Pattern) {
    try { & $Block } catch { if ($_.Exception.Message -like $Pattern) { return }; throw }
    throw "Expected $Pattern"
}
function Get-TestSnapshot {
    if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip }
    [IO.Compression.ZipFile]::CreateFromDirectory($sample,$zip,'Optimal',$true)
    $fixtureHash = (Get-FileHash -LiteralPath $zip).Hash
    $source = (Get-Content -Raw -LiteralPath $converter).Replace(
        '476e7f1025f492549e188b48bf85abee354b0888068b0a763569cdc952cb8913',$fixtureHash)
    [IO.File]::WriteAllText($script,$source)
}
try {
    foreach ($directory in 'src/guest','infra','.lab','.git','.github') {
        $null = [IO.Directory]::CreateDirectory((Join-Path $sample $directory))
    }
    foreach ($file in 'src/Workflow.ps1','src/Pki.ps1','src/guest/Main.ps1','Invoke-Lab.ps1','.gitignore',
         'infra/.terraform.lock.hcl','.git/config','.lab/state.json','.github/workflow.yml',
         'infra/terraform.tfstate','infra/foreign.auto.tfvars','infra/plan.tfplan') {
        [IO.File]::WriteAllText((Join-Path $sample $file),'# synthetic fixture')
    }
    @'
provider "azurerm" {
  features {}
  resource_provider_registrations = "core"
  subscription_id = var.subscription_id
}
data "azurerm_client_config" "current" {}
locals {
  lab_id         = "${var.prefix}-${random_id.lab.hex}"
}
resource "azurerm_resource_group" "lab" {
  name     = "rg-${local.lab_id}"
  location = var.location
}
'@ | Set-Content "$sample/infra/main.tf"
    @'
variable "subscription_id" { type = string }
variable "location" { type = string }
variable "prefix" { type = string }
variable "sql_admin" { type = string }
'@ | Set-Content "$sample/infra/variables.tf"
    @'
resource "azurerm_mssql_server" "lab" {
  name = "lab-${local.lab_id}"
  resource_group_name = azurerm_resource_group.lab.name
  azuread_administrator {
    login_username = var.sql_admin
    object_id = data.azurerm_client_config.current.object_id
  }
}
'@ | Set-Content "$sample/infra/sql.tf"
    @'
output "lab" {
  value = {
    resource_group = azurerm_resource_group.lab.name
    location = azurerm_resource_group.lab.location
    lab_id = local.lab_id
    sql_admin = var.sql_admin
  }
}
'@ | Set-Content "$sample/infra/outputs.tf"
    Get-TestSnapshot
    $manifest | ConvertTo-Json | Set-Content $json
    $options = @{Manifest=$json;Source=$zip;Destination=$target}
    Expect-Error { & $converter @options } '*Unrecognized release*'
    Assert-Test (!(Test-Path -LiteralPath $target)) 'Untrusted input produced a workspace.'
    if ($LabZip) {
        # The real converter and the original archive. Only terraform fmt runs.
        $copy = Join-Path $fixture 'verified-copy'
        $null = & $converter -Source $LabZip -Manifest $json -Destination $copy
        $actual = (Get-Content -Raw "$copy/infra/*.tf") -join "`n"
        Assert-Test ($actual -notmatch 'resource\s+"azurerm_resource_group"' -and
            $actual -notmatch '(?<![.\w])azurerm_resource_group\.lab' -and
            $actual -match 'data\.azurerm_resource_group\.lab\.name' -and
            $actual -match 'resource_provider_registrations\s*=\s*"none"' -and
            $actual.Contains($manifest.sqlServer) -and $actual.Contains($manifest.identityName)) 'Unexpected actual module'
        & terraform "-chdir=$copy/infra" fmt -check -no-color
        Assert-Test ($LASTEXITCODE -eq 0) 'Invalid actual module formatting'
        Write-Host 'PASS original pinned HPC ZIP conversion, HCL names and formatting'
    } else { Write-Host 'SKIP actual lab conversion. Supply -LabZip with the original HPC8364-ADCS-Labor.zip.' }
    $result = & $script @options
    Assert-Test ($result.labId -eq $manifest.labId) 'Unexpected deployment'
    foreach ($file in '.git','.lab','.github','infra/terraform.tfstate','infra/foreign.auto.tfvars','infra/plan.tfplan') {
        Assert-Test (!(Test-Path -LiteralPath (Join-Path $target $file))) "Copied unexpected $file"
    }
    $hcl = (Get-Content -Raw "$target/infra/*.tf") -join "`n"
    Assert-Test ($hcl -notmatch 'resource\s+"azurerm_resource_group"' -and
        $hcl -notmatch '(?<![.\w])azurerm_resource_group\.lab' -and
        $hcl -match 'data "azurerm_resource_group" "lab"' -and
        $hcl -match 'data\.azurerm_resource_group\.lab\.name' -and
        $hcl -match 'resource_provider_registrations\s*=\s*"none"' -and
        $hcl -notmatch 'registrations\s*=\s*"core"') 'RG ownership or provider registration failed'
    foreach ($name in 'subscriptionId','clientId','tenantId','principalId','labId','sqlServer','identityName','resourceGroup') {
        Assert-Test ($hcl.Contains($manifest[$name])) "Missing binding $name"
    }
    $vars = Get-Content -Raw "$target/infra/agent.auto.tfvars.json" | ConvertFrom-Json
    Assert-Test ($vars.sql_admin -eq $manifest.identityName -and $vars.prefix -eq $manifest.prefix -and
        $vars.location -eq $manifest.location -and $vars.subscription_id -eq $manifest.subscriptionId) 'Missing variable'
    & terraform "-chdir=$target/infra" fmt -check -no-color
    Assert-Test ($LASTEXITCODE -eq 0) 'Invalid Terraform formatting'
    # Evaluate the generated guards with Terraform's built-in resource. No Azure
    # provider, token or API. This tests HCL semantics without claiming cloud validation.
    $projection = Join-Path $fixture 'projection'
    $null = [IO.Directory]::CreateDirectory($projection)
    $guard = [regex]::Match($hcl,'(?ms)^data "azurerm_resource_group" "lab" \{(.*?)^\}').Groups[1].Value
    $guard = $guard.Replace('data.azurerm_client_config.current.','var.session_').Replace('self.','self.input.')
    $guard = $guard -creplace '(?m)^  name[^\r\n]*','  input = { id = var.rg_id, location = var.rg_location }'
    $inputs = [ordered]@{
        prefix=$manifest.prefix; location=$manifest.location; subscription_id=$manifest.subscriptionId
        session_subscription_id=$manifest.subscriptionId; session_tenant_id=$manifest.tenantId
        session_client_id=$manifest.clientId; session_object_id=$manifest.principalId
        rg_id="/subscriptions/$($manifest.subscriptionId)/resourceGroups/$($manifest.resourceGroup)"
        rg_location=$manifest.location
    }
    $configuration = @('resource "terraform_data" "lab" {' + $guard + '}')
    $runs = @('run "accept" { command = plan }')
    foreach ($pair in $inputs.GetEnumerator()) {
        $configuration += "variable `"$($pair.Key)`" { default = `"$($pair.Value)`" }"
        $runs += @"
run "reject_$($pair.Key)" {
  command = plan
  variables { $($pair.Key) = "foreign" }
  expect_failures = [terraform_data.lab]
}
"@
    }
    $configuration | Set-Content "$projection/main.tf"
    $runs | Set-Content "$projection/contract.tftest.hcl"
    & terraform "-chdir=$projection" test -no-color | Out-Null
    Assert-Test ($LASTEXITCODE -eq 0) 'Isolated Terraform identity test failed.'
    Write-Host 'PASS isolated Terraform projection, one permitted and nine rejected identity/target combinations'

    Expect-Error { & $script @options } '*Destination must be new*'
    $options.Source = $sample
    $options.Destination = Join-Path $fixture 'dir-test'
    $null = & $script @options
    $options.Destination = Join-Path $fixture 'must-not-exist'
    Add-Content "$sample/infra/main.tf" 'resource "azurerm_resource_group" "lab" {}'
    Expect-Error { & $script @options } '*differs from ZIP*'
    $options.Source = $zip
    $manifest.profile = 'Runtime'
    $manifest | ConvertTo-Json | Set-Content $json
    Expect-Error { & $script @options } '*Infra profile*'
    $manifest.profile = 'Infra'
    $manifest.resourceGroup = 'rg-denied'
    $manifest | ConvertTo-Json | Set-Content $json
    Expect-Error { & $script @options } '*Unexpected resource group*'
    $manifest.resourceGroup = "rg-$($manifest.labId)"
    $manifest.location = 'westeurope" #'
    $manifest | ConvertTo-Json | Set-Content $json
    Expect-Error { & $script @options } '*Unexpected resource group*'
    $manifest.location = 'westeurope'
    $manifest | ConvertTo-Json | Set-Content $json
    Add-Content "$sample/infra/main.tf" '  backend "azurerm" {}'
    Get-TestSnapshot
    Expect-Error { & $script @options } '*Unexpected backend*'
    Assert-Test (!(Test-Path -LiteralPath $options.Destination)) 'Unsafe request created a workspace.'
    Write-Host 'PASS synthetic Terraform conversion, registered identity, RG read-only, SHA-256, secret exclusion and drift guards'
} finally { Remove-Item -LiteralPath $fixture -Recurse -Force }
