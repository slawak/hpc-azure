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
    Assert-Test ($result.labId -ceq $manifest.labId -and $result.files -eq 26) 'Unexpected deployment'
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
    Write-Host 'PASS isolated Terraform projection, one permitted and eleven rejected identity/target combinations'


    Expect-Error { & $converter @options } '*new private*'
    $options.Destination = Join-Path $fixture 'second'
    $plain = Join-Path $fixture 'unknown.zip'
    'synthetic' | Set-Content $plain
    Expect-Error { & $converter @options -Source $plain } '*Unrecognized release*'
    Expect-Error { & $converter @options -VmSize Standard_E64_v5 } '*Unapproved VM size*'
    $sample = Join-Path $fixture 'copy'
    $null = New-Item -ItemType Directory -Path $sample
    $repo = (Resolve-Path "$PSScriptRoot/../..").Path
    $pins = Get-Content -Raw "$PSScriptRoot/../access/Lab.files.json" | ConvertFrom-Json -AsHashtable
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
    Assert-Test (@(Get-ChildItem -LiteralPath $other.destination -File -Recurse -Force).Count -eq 27) 'Extra material copied'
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
