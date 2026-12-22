#requires -Version 7.4
[CmdletBinding()]
param([string]$LabZip)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if (!(Get-Command terraform -CommandType Application -ErrorAction SilentlyContinue)) {
    throw 'Install Terraform 1.11.4 to run the workspace test.'
}
$converter = Join-Path $PSScriptRoot '../access/Initialize-AgentWorkspace.ps1'
$fixture = [IO.Directory]::CreateTempSubdirectory('hpc-workspace-').FullName
$target = Join-Path $fixture 'fresh lab'
$json = Join-Path $fixture 'manifest.json'
$manifest = @{
    vmSizes=@('Standard_D2s_v5','Standard_D4s_v5')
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
try {
    $manifest | ConvertTo-Json | Set-Content $json
    $options = @{Manifest=$json; Destination=$target}
    $result = & $converter @options
    $pins = Get-Content -Raw "$PSScriptRoot/../access/Lab.files.json" | ConvertFrom-Json -AsHashtable
    Assert-Test ($result.labId -ceq $manifest.labId -and $result.files -eq $pins.Count) 'Unexpected deployment'
    $hcl = (Get-Content -Raw "$target/infra/*.tf") -join "`n"
    Assert-Test ($hcl -notmatch 'resource\s+"azurerm_resource_group"' -and
        $hcl -notmatch '(?<![.\w])azurerm_resource_group\.lab' -and
        $hcl -match 'data "azurerm_resource_group" "lab"' -and
        $hcl -match 'data\.azurerm_resource_group\.lab\.name' -and
        $hcl -match 'resource_provider_registrations\s*=\s*"none"' -and
        $hcl -notmatch 'random_id' -and $hcl -match 'login_username\s*=\s*var.sql_admin_name') 'RG ownership or SQL registration failed'
    foreach ($name in 'subscriptionId','clientId','tenantId','principalId','labId','identityName','resourceGroup') {
        Assert-Test ($hcl.Contains($manifest[$name])) "Missing binding $name"
    }
    $vars = Get-Content -Raw "$target/infra/agent.auto.tfvars.json" | ConvertFrom-Json
    Assert-Test ($vars.sql_admin_name -ceq $manifest.identityName -and $vars.prefix -ceq $manifest.prefix -and
        $vars.vm_size -ceq 'Standard_D4s_v5' -and $vars.location -ceq $manifest.location -and
        $vars.subscription_id -eq $manifest.subscriptionId) 'Missing variable'
    & terraform "-chdir=$target/infra" fmt -check -no-color
    Assert-Test ($LASTEXITCODE -eq 0) 'Invalid Terraform formatting'
    $localManifest = $manifest.Clone()
    $localManifest.authentication = 'LocalCertificate'
    $localManifest.resourceGroup = 'rg-hpc-test-05'
    $localJson = Join-Path $fixture 'local-manifest.json'
    $localManifest | ConvertTo-Json | Set-Content $localJson
    $local = & $converter -Manifest $localJson -Destination (Join-Path $fixture 'local lab')
    $localHcl = Get-Content -Raw "$($local.destination)/infra/main.tf"
    Assert-Test ($local.group -ceq 'rg-hpc-test-05' -and
        $localHcl.Contains('!var.client_enabled') -and
        $localHcl -cmatch 'data "azurerm_resource_group" "lab" \{\s+name\s*=\s*"rg-hpc-test-05"' -and
        $localHcl.Contains("/subscriptions/$($localManifest.subscriptionId)/resourceGroups/rg-hpc-test-05")) 'Incorrect named local group binding'
    $client = $localManifest.Clone()
    $client.caNode = 'CA01'
    $client.location = 'swedencentral'
    foreach ($sku in 'Standard_D2as_v7','Standard_D2s_v5','Standard_D4s_v5') {
        $client.clientVmSize = $sku
        $client.vmSizes = @('Standard_D4s_v5')
        if ($sku -cne 'Standard_D4s_v5') { $client.vmSizes += $sku }
        $client | ConvertTo-Json | Set-Content $localJson
        $run09 = & $converter -Manifest $localJson -Destination (Join-Path $fixture "run09-$sku")
        $clientHcl = Get-Content -Raw "$($run09.destination)/infra/main.tf"
        $clientVars = Get-Content -Raw "$($run09.destination)/infra/agent.auto.tfvars.json" | ConvertFrom-Json
        Assert-Test ($run09.clientVmSize -ceq $sku -and $clientVars.client_enabled -and $clientVars.workgroup_ca -and
            $clientVars.vm_size -ceq 'Standard_D4s_v5' -and $clientVars.client_vm_size -ceq $sku -and
            $clientHcl.Contains("var.client_enabled && var.client_vm_size == `"$sku`" && var.workgroup_ca") -and
            $clientHcl.Contains('var.vm_size == "Standard_D4s_v5"')) "Missing Run 09 bindings for $sku."
        if ($sku -ne 'Standard_D4s_v5') {
            Expect-Error { & $converter -Manifest $localJson -Destination (Join-Path $fixture 'bad server') -VmSize $sku } '*Unapproved VM size*'
        }
    }
    foreach ($field in 'caNode','authentication','location','clientVmSize','edition') {
        $invalid = $client.Clone()
        $invalid[$field] = 'other'
        if ($field -eq 'authentication') { $invalid.resourceGroup = "rg-$($invalid.labId)" }
        $invalid | ConvertTo-Json | Set-Content $localJson
        Expect-Error { & $converter -Manifest $localJson -Destination (Join-Path $fixture 'bad run09') } '*Run 09 requires*'
    }
    Write-Host 'PASS local 07 client exclusion and 09 conversion for all three approved client SKUs.'
    $localManifest.resourceGroup = 'rg-hpc-test-05/providers/foreign'
    $localManifest | ConvertTo-Json | Set-Content $localJson
    Expect-Error { & $converter -Manifest $localJson -Destination (Join-Path $fixture 'invalid local lab') } '*Invalid local lab resource group name*'
    if ($LabZip) {
        $copy = Join-Path $fixture 'from-archive'
        $null = & $converter -Source $LabZip -Manifest $json -Destination $copy
        foreach ($file in Get-ChildItem -LiteralPath $target -Recurse -Force -File) {
            $rel = [IO.Path]::GetRelativePath($target,$file.FullName)
            Assert-Test ((Get-FileHash $file.FullName).Hash -eq (Get-FileHash (Join-Path $copy $rel)).Hash) "Diverging conversion $rel"
        }
        Write-Host 'PASS original archive and working tree generate byte-identical agent deployments.'
    }
    # Evaluate the generated guards with Terraform's built-in resource. No Azure
    # provider, token or API. This tests HCL semantics without claiming cloud validation.
    $projection = Join-Path $fixture 'projection'
    $null = [IO.Directory]::CreateDirectory($projection)
    $guard = [regex]::Match($hcl,'(?ms)^data "azurerm_resource_group" "lab" \{(.*?)^\}').Groups[1].Value
    $guard = $guard.Replace('data.azurerm_client_config.current.','var.session_').Replace('self.','self.input.')
    $guard = $guard -creplace '(?m)^  name[^\r\n]*','  input = { id = var.rg_id, location = var.rg_location }'
    $inputs = [ordered]@{
        vm_size=$vars.vm_size; sql_admin_name=$manifest.identityName
        prefix=$manifest.prefix; location=$manifest.location; subscription_id=$manifest.subscriptionId
        session_subscription_id=$manifest.subscriptionId; session_tenant_id=$manifest.tenantId
        session_client_id=$manifest.clientId; session_object_id=$manifest.principalId
        rg_id="/subscriptions/$($manifest.subscriptionId)/resourceGroups/$($manifest.resourceGroup)"
        rg_location=$manifest.location
    }
    $configuration = @('resource "terraform_data" "lab" {' + $guard + '}')
    $configuration += 'variable "client_enabled" { default = false }'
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
    $runs += @'
run "reject_client" {
  command = plan
  variables { client_enabled = true }
  expect_failures = [terraform_data.lab]
}
'@
    $configuration | Set-Content "$projection/main.tf"
    $runs | Set-Content "$projection/contract.tftest.hcl"
    & terraform "-chdir=$projection" test -no-color | Out-Null
    Assert-Test ($LASTEXITCODE -eq 0) 'Isolated Terraform identity test failed.'
    Write-Host 'PASS isolated Terraform projection, one permitted and twelve rejected identity/target combinations'


    # VisualStudio50 is a separate contract. The original, single-size profile
    # above must still have its old interface and no short-runtime deadline.
    Assert-Test (!$hcl.Contains('agent_expires_utc') -and !$hcl.Contains('node_sizes')) 'Mixed edition guards'
    $limited = $manifest.Clone()
    $limited.edition = 'VisualStudio50'
    $limited.maxRunUsd = 12
    $limited.lifetimeMinutes = 60
    $limited.estimatedRunUsd = 3.13d
    $limited.nodeSizes = @{HN01='Standard_D4s_v5';CN02='Standard_D2s_v5';DC01='Standard_D2s_v5';CN01='Standard_D2s_v5'}
    $limited.expiresUtc = [datetime]::UtcNow.AddHours(1).ToString('yyyy-MM-ddTHH:mm:ssZ')
    $limited | ConvertTo-Json | Set-Content $json
    $budget = Join-Path $fixture 'vs-lab'
    $deployment = & $converter -Manifest $json -Destination $budget
    $module = (Get-Content -Raw "$budget/infra/*.tf") -join "`n"
    $auto = Get-Content -Raw "$budget/infra/agent.auto.tfvars.json" | ConvertFrom-Json -AsHashtable
    Assert-Test ($deployment.expiresUtc -ceq $limited.expiresUtc -and $module.Contains($limited.expiresUtc) -and
        !$auto.Contains('vm_size') -and !$module.Contains('var.vm_size') -and $module.Contains('!var.client_enabled') -and
        $module -match 'size\s*=\s*var\.node_sizes\[each.key\]' -and
        $module.Contains('os-${local.lab_id}-${lower(each.key)}') -and $module.Contains('nic-${local.lab_id}-sql') -and
        $module -match 'network_access_policy\s*=\s*"DenyAll"' -and $module -match 'public_network_access_enabled\s*=\s*false' -and
        [regex]::Matches($module,'timecmp\(plantimestamp\(\), local\.agent_expires_utc\) < 0').Count -eq 20 -and
        [regex]::Matches($module,'timecmp\(timestamp\(\), local\.agent_expires_utc\) < 0').Count -eq 20) 'Missing budget guard'
    foreach ($node in $limited.nodeSizes.Keys) {
        Assert-Test ($auto.node_sizes[$node] -ceq $limited.nodeSizes[$node] -and
            $deployment.nodeSizes[$node] -ceq $limited.nodeSizes[$node]) "Incorrect size for $node"
    }
    if ($LabZip) {
        $copy = Join-Path $fixture 'vs-from-archive'
        $null = & $converter -Source $LabZip -Manifest $json -Destination $copy
        foreach ($file in Get-ChildItem -LiteralPath $budget -Recurse -Force -File) {
            $rel = [IO.Path]::GetRelativePath($budget,$file.FullName)
            Assert-Test ((Get-FileHash $file.FullName).Hash -eq (Get-FileHash (Join-Path $copy $rel)).Hash) "Diverging VS50 file $rel"
        }
        Write-Host 'PASS VisualStudio50 archive conversion matches all generated files.'
    }

    # Use exactly the emitted expressions with Terraform's built-in resource.
    # An earlier successful planning instant is simulated for the stale apply case.
    $vsTest = Join-Path $fixture 'vs-projection'
    $null = [IO.Directory]::CreateDirectory($vsTest)
    $comparison = [regex]::Match($module,'var\.node_sizes == tomap\(\{[^\r\n]+\}\)').Value
    $gate = [regex]::Match($module,'(?ms)^  lifecycle \{\r?\n    precondition \{\s*condition\s*=\s*timecmp\(plantimestamp\(\).*?^  \}').Value
    Assert-Test ($comparison -and $gate -and $gate.Contains('timecmp(timestamp()')) 'Failed to extract time checks'
    $past = '2000-01-01T00:00:00Z'
    $budgetBlock = [regex]::Match($module,'(?ms)^locals \{\s*agent_expires_utc.*?^\}').Value
    $budgetBlock = $budgetBlock -creplace '(?m)^  agent_expires_utc[^\r\n]*','  agent_expires_utc = var.deadline'
    $budgetBlock = $budgetBlock -creplace '(?m)^  agent_estimated_run_usd[^\r\n]*','  agent_estimated_run_usd = var.estimate'
    Assert-Test ($budgetBlock.Contains('local.agent_max_run_usd')) 'Missing budget condition'
    $projectionConfiguration = @"
variable "node_sizes" { type = map(string) }
variable "deadline" { default = "$($limited.expiresUtc)" }
variable "estimate" { default = 3.13 }
$budgetBlock

resource "terraform_data" "sizing" {
  input = var.node_sizes
  lifecycle {
    precondition {
      condition = $comparison && local.agent_budget_allowed
      error_message = "Unapproved sizes."
    }
  }
}

resource "terraform_data" "clock" {
  input = var.deadline
$gate
}
"@
    $projectionConfiguration | Set-Content "$vsTest/main.tf"
    $suite = @'
variables {
  node_sizes = { HN01="Standard_D4s_v5", CN01="Standard_D2s_v5", CN02="Standard_D2s_v5", DC01="Standard_D2s_v5" }
}
run "accept" { command = apply }
run "reject_resize" {
  command = plan
  variables { node_sizes = { HN01="Standard_D4s_v5", CN01="Standard_D4s_v5", CN02="Standard_D2s_v5", DC01="Standard_D2s_v5" } }
  expect_failures = [terraform_data.sizing]
}
run "reject_excess_cost" {
  command = plan
  variables { estimate = 12.01 }
  expect_failures = [terraform_data.sizing]
}
run "reject_past_plan" {
  command = plan
  variables { deadline = "2000-01-01T00:00:00Z" }
  expect_failures = [terraform_data.clock]
}
'@
    $suite | Set-Content "$vsTest/window.tftest.hcl"
    & terraform "-chdir=$vsTest" test -no-color | Out-Null
    Assert-Test ($LASTEXITCODE -eq 0) 'VisualStudio50 Terraform checks failed.'
    $projectionConfiguration.Replace('plantimestamp()','"1999-12-31T23:59:59Z"') | Set-Content "$vsTest/main.tf"
    $staleRun = $suite.Substring(0,$suite.IndexOf('run "accept"')) + @"
run "reject_stale_apply" {
  command = apply
  variables { deadline = "$past" }
  expect_failures = [terraform_data.clock]
}
"@
    $staleRun | Set-Content "$vsTest/window.tftest.hcl"
    & terraform "-chdir=$vsTest" test -no-color | Out-Null
    Assert-Test ($LASTEXITCODE -eq 0) 'Stale apply was accepted.'
    Write-Host 'PASS isolated VisualStudio50 Terraform guards, current apply, resize, excess cost, past plan and simulated stale apply.'

    $badDir = Join-Path $fixture 'invalid-vs'
    $vsOptions = @{Manifest=$json; Destination=$badDir}
    Expect-Error { & $converter @vsOptions -VmSize Standard_D2s_v5 } '*per-node*'
    foreach ($bad in @(
        @('location','northeurope','*location, duration*'),
        @('lifetimeMinutes',59,'*location, duration*'),
        @('lifetimeMinutes',361,'*location, duration*'),
        @('maxRunUsd',13,'*location, duration*'),
        @('estimatedRunUsd',12.01d,'*location, duration*'),
        @('estimatedRunUsd','0.00','*numeric VisualStudio50*'),
        @('expiresUtc',[datetime]::UtcNow.AddHours(2).ToString('yyyy-MM-ddTHH:mm:ssZ'),'*future UTC*'),
        @('expiresUtc',$past,'*future UTC*'),
        @('expiresUtc','2099-12-19T13:45:00+00:00','*future UTC*'),
        @('expiresUtc','2099-02-31T13:45:00Z','*future UTC*'),
        @('expiresUtc',$null,'*one UTC*'),
        @('vmSizes',@('Standard_D4s_v5'),'*unapproved*'),
        @('vmSizes',@('Standard_E64_v5','Standard_D4s_v5','Standard_D2s_v5'),'*SKU set*'),
        @('vmSizes',@('Standard_D2s_v5','Standard_D4s_v5','Standard_D2s_v5'),'*SKU set*'),
        @('nodeSizes',@{ DC01='Standard_D2s_v5' },'*node map*'),
        @('nodeSizes',($limited.nodeSizes + @{CN03='Standard_D2s_v5'}),'*node map*')
    )) {
        $negative = $limited.Clone()
        $negative[$bad[0]] = $bad[1]
        $negative | ConvertTo-Json | Set-Content $json
        Expect-Error { & $converter @vsOptions } $bad[2]
    }
    Assert-Test (!(Test-Path -LiteralPath $badDir)) 'Invalid VS50 workspace created'
    $alternate = $limited.Clone()
    $alternate.vmSizes = @('Standard_D2s_v5')
    $alternate.estimatedRunUsd = 2.78d
    $alternate.nodeSizes = $limited.nodeSizes.Clone()
    $alternate.nodeSizes.HN01 = 'Standard_D2s_v5'
    $alternate | ConvertTo-Json | Set-Content $json
    $second = & $converter @vsOptions
    Assert-Test ($second.nodeSizes.HN01 -ceq 'Standard_D2s_v5') 'Single approved size was not applied'
    Write-Host 'PASS VisualStudio50 per-node selection, restricted SKU set and UTC deadline.'
    $manifest | ConvertTo-Json | Set-Content $json
    Expect-Error { & $converter @options } '*new private*'
    $options.Destination = Join-Path $fixture 'second'
    $plain = Join-Path $fixture 'unknown.zip'
    'synthetic' | Set-Content $plain
    Expect-Error { & $converter @options -Source $plain } '*Unrecognized release*'
    Expect-Error { & $converter @options -VmSize Standard_E64_v5 } '*Unapproved VM size*'
    $sample = Join-Path $fixture 'copy'
    $null = New-Item -ItemType Directory -Path $sample
    $repo = (Resolve-Path "$PSScriptRoot/../..").Path
    foreach ($name in $pins.Keys) {
        $dest = Join-Path $sample $name
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dest))
        Copy-Item -LiteralPath (Join-Path $repo $name) -Destination $dest
    }
    foreach ($file in 'infra/terraform.tfstate','infra/foreign.auto.tfvars','infra/plan.tfplan','infra/hidden.tf','src/rogue.ps1','agent.json') {
        'not a deployment file' | Set-Content -LiteralPath (Join-Path $sample $file)
    }
    $manifest.vmSizes = @('Standard_D2s_v5')
    $manifest | ConvertTo-Json | Set-Content $json
    $other = & $converter @options -Source $sample
    Assert-Test ($other.vmSize -ceq 'Standard_D2s_v5') 'Selected a non-approved SKU.'
    Assert-Test (@(Get-ChildItem -LiteralPath $other.destination -File -Recurse -Force).Count -eq ($pins.Count + 1)) 'Extra material copied'
    $options.Destination = Join-Path $fixture 'must-not-exist'
    Add-Content "$sample/infra/main.tf" '  backend "azurerm" {}'
    Expect-Error { & $converter @options -Source $sample } '*differs from the reviewed*'
    foreach ($bad in @(
        @('profile','Operate','*Infra profile*'),
        @('resourceGroup','rg-denied','*Unexpected resource group*'),
        @('location','westeurope" #','*Unexpected resource group*'),
        @('vmSizes',@('not-azure'),'*approved Standard VM sizes*')
    )) {
        $negative=$manifest.Clone()
        $negative[$bad[0]]=$bad[1]
        $negative | ConvertTo-Json | Set-Content $json
        Expect-Error { & $converter @options } $bad[2]
    }
    Assert-Test (!(Test-Path -LiteralPath $options.Destination)) 'Unsafe request created a workspace.'
    Write-Host 'PASS real lab conversion, SKU selection, SQL binding, RG read-only, SHA-256, secret exclusion and drift guards.'
} finally { Remove-Item -LiteralPath $fixture -Recurse -Force }
