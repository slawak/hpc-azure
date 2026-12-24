#requires -Version 7.4
# Called only by the published, locked WSL runner after sandbox validation.
. "$PSScriptRoot/CheckPlan.ps1"
. "$PSScriptRoot/CheckAzure.ps1"
. "$PSScriptRoot/Residual.ps1"
. "$PSScriptRoot/../../common/Plan.ps1"

function Initialize-McmTfFiles($Context,[switch]$Tests) {
    $source = "$($Context.Paths.Source)/mcm/infra"
    $module = $Context.Module
    $files = @('.terraform.lock.hcl','bastion.tf','compute.tf','main.tf','network.tf','outputs.tf',
        'security.tf','variables.tf','versions.tf')
    if (![IO.Directory]::Exists($module)) {
        New-OperatorDirectory $module
        foreach ($file in $files) { [IO.File]::Copy("$source/$file","$module/$file") }
    }
    Assert-OperatorPrivate $module
    # No *.auto.tfvars, local overrides, extra providers, local backend redirects
    # or existing .terraform/ directory. TF_DATA_DIR is new on every invocation.
    foreach ($entry in Get-ChildItem -LiteralPath $module -Force) {
        if ($entry.PSIsContainer -or $entry.LinkTarget -or
            $entry.Name -cnotin ($files + 'terraform.tfstate','terraform.tfstate.backup')) {
            throw 'Unexpected Terraform workspace content. Review the private state directory.'
        }
    }
    foreach ($file in $files) {
        if ((Get-FileHash -LiteralPath "$module/$file").Hash -cne (Get-FileHash -LiteralPath "$source/$file").Hash) {
            throw 'Terraform source differs from the reviewed publication.'
        }
    }
    if ($Tests) {
        New-OperatorDirectory "$module/tests"
        [IO.File]::Copy("$source/tests/profile.tftest.hcl","$module/tests/profile.tftest.hcl")
    }
}

# Use an absolute UTC deadline per Terraform phase. Leave room for an orderly
# interrupt and provider shutdown before returning to the destroy path.
function Get-McmTfWaitSeconds($Context,[long]$Now=[datetimeoffset]::UtcNow.ToUnixTimeSeconds()) {
    if (!$Context['Deadline']) { return 5400 }
    $seconds=[long]$Context.Deadline-$Now-90
    if ($seconds -lt 1) { throw 'Terraform phase deadline reached.' }
    [int][math]::Min([long]5400,$seconds)
}

function Wait-McmTerraform($Process,[int]$Seconds) {
    if ($Process.WaitForExit($Seconds*1000)) { return }
    # Terraform treats the first SIGINT as a request to persist state and
    # cancel in-flight calls. Never reuse this plan or forcibly unlock state.
    if ($IsLinux -and !$Process.HasExited) {
        try { & /usr/bin/kill -INT -- $Process.Id 2>$null }
        catch { Write-Warning 'Terraform interrupt could not be delivered.' }
    }
    if (!$Process.WaitForExit(60000)) {
        $Process.Kill($true)
        if (!$Process.WaitForExit(5000)) { throw 'Terraform still active. Notify the operator immediately.' }
    }
    throw 'Terraform deadline reached. Discard the plan and reconcile state before further changes.'
}

# Do not inherit arbitrary TF_CLI_ARGS, TF_VAR, ARM, proxy credential or provider
# overrides. Never print plan JSON, state, provider output or access credentials.
function Invoke-McmTfCli($Context,[string[]]$Arguments,[switch]$Json,[switch]$Text) {
    $cmd = $Arguments[0]
    $start = [Diagnostics.ProcessStartInfo]::new($Context.Executable)
    $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.ArgumentList.Add("-chdir=$($Context.Module)")
    foreach ($arg in $Arguments) { $start.ArgumentList.Add($arg) }
    $vars = $start.Environment
    $vars.Clear()
    foreach ($key in 'PATH','HOME','TMPDIR','HTTPS_PROXY','https_proxy','HTTP_PROXY','http_proxy','NO_PROXY','no_proxy',
        'SSL_CERT_FILE','SSL_CERT_DIR','LANG') {
        $value = [Environment]::GetEnvironmentVariable($key)
        if ($value) { $vars[$key]=$value }
    }
    $vars['TF_CLI_CONFIG_FILE']=$Context.Paths.TerraformConfig
    $vars['TF_DATA_DIR']="$($Context.Temp)/data"
    $vars['TF_IN_AUTOMATION']='true'
    $vars['TF_INPUT']='false'
    $vars['CHECKPOINT_DISABLE']='1'
    foreach ($key in 'ARM_USE_CLI','ARM_USE_MSI','ARM_USE_OIDC') { $vars[$key]='false' }
    if ($cmd -in 'plan','apply') {
        # https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/guides/service_principal_client_certificate
        $m = $Context.Manifest
        $vars['ARM_SUBSCRIPTION_ID']=$m.subscriptionId
        $vars['ARM_TENANT_ID']=$m.tenantId
        $vars['ARM_CLIENT_ID']=$m.clientId
        $pem = [Security.Cryptography.X509Certificates.X509Certificate2]::CreateFromPemFile($Context.Paths.Certificate)
        try {
            if (!$pem.HasPrivateKey -or $pem.GetCertHashString('SHA256') -cne $m.certificateSha256) { throw 'Wrong deployment certificate.' }
            $password = [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(32))
            $bundle = $pem.Export([Security.Cryptography.X509Certificates.X509ContentType]::Pkcs12,$password)
            try { $vars['ARM_CLIENT_CERTIFICATE']=[Convert]::ToBase64String($bundle) }
            finally { [Array]::Clear($bundle) }
            $vars['ARM_CLIENT_CERTIFICATE_PASSWORD']=$password
        } finally { $pem.Dispose() }
    }
    $proc = [Diagnostics.Process]::new()
    try {
        $waitSeconds=Get-McmTfWaitSeconds $Context
        $proc.StartInfo=$start
        if (!$proc.Start()) { throw 'Terraform failed to start.' }
        $stdout=$proc.StandardOutput.ReadToEndAsync()
        $stderr=$proc.StandardError.ReadToEndAsync()
        Wait-McmTerraform $proc $waitSeconds
        $result=$stdout.WaitAsync([timespan]::FromSeconds(5)).GetAwaiter().GetResult()
        $errors=$stderr.WaitAsync([timespan]::FromSeconds(5)).GetAwaiter().GetResult()
        if ($proc.ExitCode -ne 0) {
            $log = "$($Context.Paths.Work)/terraform-error.log"
            Write-LocalHpcFile $log $errors
            throw "Terraform $cmd failed. Inspect only the private diagnostic file $log."
        }
        if ($Json) {
            try { return $result | ConvertFrom-Json -AsHashtable -Depth 100 -ErrorAction Stop }
            catch { throw "Invalid Terraform JSON from $cmd." }
        }
        if ($Text) { return $result }
    } finally { $vars.Clear(); $proc.Dispose() }
}

function Assert-McmTfReview($Context,[switch]$Destroy) {
    Assert-OperatorPrivate $Context.Plan
    $hash = (Get-FileHash -LiteralPath $Context.Plan).Hash
    $plan = Invoke-McmTfCli $Context @('show','-json',$Context.Plan) -Json
    $count = Assert-McmTfPlan $plan $Context.Manifest -Destroy:$Destroy
    # Bind the original plan timestamp as well as the exact manifest and plan bytes.
    $age = [DateTimeOffset]::UtcNow - ([DateTimeOffset]$plan.timestamp).ToUniversalTime()
    if ($age.TotalMinutes -gt 15 -or $age.TotalMinutes -lt -1 -or
        $hash -cne (Get-FileHash -LiteralPath $Context.Plan).Hash) { throw 'Stale or changed Terraform plan.' }
    @{
        plan=$hash; manifest=(Get-FileHash -LiteralPath $Context.Paths.Manifest).Hash
        count=$count; lab=$Context.Manifest.labId; destroy=$Destroy.IsPresent
    }
}

function New-McmTfPlan($Context,[switch]$Destroy) {
    [IO.File]::Delete($Context.Plan)
    [IO.File]::Delete($Context.Review)
    $m = $Context.Manifest
    $argsTf = @('plan','-input=false','-no-color',"-out=$($Context.Plan)",
        "-var=subscription_id=$($m.subscriptionId)","-var=resource_group_name=$($m.resourceGroup)",
        '-var=enable_bastion=false',"-var=image_version=$($Context.Topology.Image)","-var=run10=$(([bool]$m['run10']).ToString().ToLowerInvariant())")
    if ($Destroy) { $argsTf += '-destroy' }
    Invoke-McmTfCli $Context $argsTf
    $review = Assert-McmTfReview $Context -Destroy:$Destroy
    Write-LocalHpcFile $Context.Review ($review | ConvertTo-Json -Compress)
    Write-Host "Validated $($review.count) changes for $($review.lab), SHA256 $($review.plan)."
}

function Invoke-McmTfApply($Context,[switch]$Destroy) {
    $current = Assert-McmTfReview $Context -Destroy:$Destroy
    $saved = Read-OperatorJson $Context.Review
    foreach ($key in $current.Keys) {
        if ($current[$key] -cne $saved[$key]) { throw 'The previously reviewed plan or manifest has changed.' }
    }
    Assert-McmAgentBoundary $Context.Manifest
    if (!$Destroy) { Assert-McmTfInventory $Context -Empty }
    $reserve = if ($Destroy) {0} else {2400}
    Assert-McmTfLease $Context $reserve
    if ($saved.plan -cne (Get-FileHash -LiteralPath $Context.Plan).Hash) { throw 'Saved plan changed.' }
    try {
        if ($current.count -gt 0) { Invoke-McmTfCli $Context @('apply','-input=false','-no-color',$Context.Plan) }
    } finally {
        [IO.File]::Delete($Context.Plan)
        [IO.File]::Delete($Context.Review)
    }
}

function Export-McmTfInventory($Context) {
    $out = $Context.Paths.Inventory
    $json = Invoke-McmTfCli $Context @('output','-json') -Text
    if (Test-Path -LiteralPath $out) {
        Assert-OperatorPrivate $out
        if ([IO.File]::ReadAllText($out) -cne $json) { throw 'Existing inventory differs from the active state.' }
    }
    try { $tf = $json | ConvertFrom-Json -Depth 30 -ErrorAction Stop }
    catch { throw 'Invalid inventory JSON.' }
    if (!$tf.PSObject.Properties['lab'] -or !$tf.PSObject.Properties['credentials']) {
        throw 'Incomplete Terraform outputs after partial deployment. Preserve state and inspect the private Terraform diagnostic before recovery.'
    }
    if ($tf.credentials.sensitive -ne $true -or (($tf.credentials.value.vm_passwords.PSObject.Properties.Name | Sort-Object) -join ',') -cne
        (($Context.Topology.Nodes.Keys | Sort-Object) -join ',')) {
        throw 'Missing private VM credentials.'
    }
    if ($Context.Manifest['run10']) {
        $creds = $tf.credentials.value
        if ($creds.hpcsubmit_password.Length -ne 32 -or $creds.hpcdenied_password.Length -ne 32 -or
            $creds.hpcsubmit_password -ceq $creds.hpcdenied_password) { throw 'Invalid client test credentials.' }
    }
    Assert-McmTfDeployment $Context $tf.lab.value
    if (![IO.File]::Exists($out)) { Write-LocalHpcFile $out $json }
    Write-Host 'Verified all expected VM identities, NICs, disk layout, subnet, NAT and NSG rules.'
}

function Invoke-McmTerraform {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('TestProviders','Plan','Apply','Verify','Destroy')][string]$Action,
        [Parameter(Mandatory)][hashtable]$Paths,
        [hashtable]$Manifest
    )
    $ErrorActionPreference = 'Stop'
    $testing = $Action -eq 'TestProviders'
    $tf = (Read-OperatorJson $Paths.ToolConfig).terraform
    $temp = Join-Path $Paths.Scratch ([guid]::NewGuid().ToString('N'))
    New-OperatorDirectory $temp
    try {
        $ctx = @{
            Paths=$Paths; Manifest=$Manifest; Temp=$temp; Executable=$tf
            Module=if ($testing) { "$temp/module" } else { "$($Paths.Work)/infra" }
            Plan="$($Paths.Work)/run08.tfplan"; Review="$($Paths.Work)/plan-review.json"
        }
        if (!$testing) {
            $ctx.Deadline=[long]$Manifest.expiresUtc
            if ($Manifest['run10'] -and $Action -ne 'Destroy') { $ctx.Deadline-=7200 }
            $ctx.Topology=Get-McmTfTopology $Manifest
            $reserve = switch ($Action) { Destroy {0} Verify {300} default {2400} }
            Assert-McmTfLease $ctx $reserve
            if ($Action -in 'Plan','Apply') {
                if ((Test-Path -LiteralPath "$($ctx.Module)/terraform.tfstate") -or
                    (Test-Path -LiteralPath $Paths.Inventory)) { throw 'Use Verify or Destroy. Refusing to replace live resources.' }
                Assert-McmTfInventory $ctx -Empty
            } elseif (!(Test-Path -LiteralPath "$($ctx.Module)/terraform.tfstate")) {
                if ($Action -ne 'Destroy') { throw 'Missing Terraform state.' }
                Assert-McmTfInventory $ctx -Empty
                Write-Host 'Lab group already empty.'
                return
            }
        }
        Initialize-McmTfFiles $ctx -Tests:$testing
        Invoke-McmTfCli $ctx @('init','-backend=false','-input=false','-lockfile=readonly','-no-color')
        Invoke-McmTfCli $ctx @('validate','-no-color')
        switch ($Action) {
            TestProviders {
                $report = Invoke-McmTfCli $ctx @('test','-filter=tests/profile.tftest.hcl','-no-color') -Text
                if ($report -notmatch 'Success! 7 passed, 0 failed\.') { throw 'Incomplete McmStandard24 provider tests.' }
                Write-Host 'PASS 7 Terraform tests with mock providers.'
            }
            Plan { New-McmTfPlan $ctx }
            Apply {
                Invoke-McmTfApply $ctx
                Export-McmTfInventory $ctx
                if ($Manifest['run10']) { Save-McmInstanceJournal $ctx }
            }
            Verify { Export-McmTfInventory $ctx }
            Destroy {
                New-McmTfPlan $ctx -Destroy
                Invoke-McmTfApply $ctx -Destroy
                if ($Manifest['run10']) { Clear-McmResiduals $ctx }
                Assert-McmTfInventory $ctx -Empty
                Write-Host 'No remaining lab resources. The operator owns the group and identity.'
            }
        }
    } finally { Remove-Item -LiteralPath $temp -Force -Recurse }
}
