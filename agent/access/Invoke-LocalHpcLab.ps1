#requires -Version 7.4
<#
.SYNOPSIS
    Run the full HPC lifecycle or one recovery step inside hpc-lab.
.DESCRIPTION
    Start through the generated run-hpc-lab launcher. Plans, logs, state and
    controller checkpoints stay on the private WSL filesystem.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][ValidateSet('Probe','TestProviders','Check','Initialize','Plan','Apply','Domain','CaTest','CaTestFirst',
        'Install','InstallWithCaPrep','Test','Workloads','SqlSessions','Rotate','Rollback','RotateCa','RollbackCa','Retire','All','Destroy','Full',
        'ClientInstall','ClientTest','ClientCleanup','ClientExport')][string]$Action
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$env:AZURE_CORE_COLLECT_TELEMETRY = 'no'
# The local sandbox allows Azure management and sign-in endpoints. The guest
# can obtain its managed identity client ID from IMDS.
$env:HPC_LAB_SKIP_DIRECTORY_LOOKUP = '1'
. "$PSScriptRoot/Operator.Common.ps1"
. "$PSScriptRoot/LocalHpc.Common.ps1"
. "$PSScriptRoot/LocalHpc.Verification.ps1"
. "$PSScriptRoot/Access.Model.ps1"

if (!$IsLinux) { throw 'The local HPC runner requires WSL or Linux.' }
$paths = Get-LocalHpcPaths
if ($env:AZURE_CONFIG_DIR -cne $paths.Auth -or $env:TMPDIR -cne $paths.Scratch) {
    throw 'Start the generated launcher inside hpc-lab with its dedicated Azure cache and temporary directory.'
}
# Bubblewrap can mask an existing directory with a mode-000 mount point.
# Test whether the directory can be opened, rather than whether it has a path.
$operatorBlocked = $false
try { $null = [IO.Directory]::GetFileSystemEntries($paths.Operator) }
catch [UnauthorizedAccessException] { $operatorBlocked = $true }
if (!$operatorBlocked) {
    throw 'Start the generated launcher inside hpc-lab. The operator directory must be inaccessible.'
}
foreach ($directory in $paths.Auth, $paths.Work, $paths.Scratch) {
    Assert-OperatorPrivate $directory
}
if ((Get-ChildItem Env: | Where-Object Name -Match '^(ARM_|TF_)') -or
    $env:AZURE_CORE_LOG_LEVEL -eq 'debug' -or $DebugPreference -ne 'SilentlyContinue') {
    throw 'Clear inherited ARM/Terraform settings and disable diagnostic tracing.'
}

$tools = Read-OperatorJson $paths.ToolConfig
$workspace = Get-OperatorPath "$PSScriptRoot/../.."
if ($tools.workspace -cne $workspace) { throw 'Launcher belongs to a different Codex checkout.' }
$terraform = Get-OperatorPath $tools.terraform -OutsideGit
$env:PATH = (Split-Path -Parent $terraform) + ':/usr/bin:/bin'
$env:TF_CLI_CONFIG_FILE = Get-OperatorPath $paths.TerraformConfig
$env:TF_IN_AUTOMATION = '1'
$version = (& $terraform version -json | ConvertFrom-Json).terraform_version
if ($version -cnotmatch '\A\d+\.\d+\.\d+\z' -or [version]$version -lt [version]'1.11.4' -or
    [version]$version -ge [version]'2.0.0') {
    throw "Terraform $version is outside the local lab module's supported range (>= 1.11.4, < 2.0.0)."
}

if ($Action -eq 'Probe') {
    if (!$PSCmdlet.ShouldProcess($paths.Scratch, 'Probe local tooling and a private Unix socket')) { return }
    $socketPath = Join-Path $paths.Scratch ("probe-$PID.sock")
    $socket = [Net.Sockets.Socket]::new(
        [Net.Sockets.AddressFamily]::Unix, [Net.Sockets.SocketType]::Stream, [Net.Sockets.ProtocolType]::Unspecified)
    try { $socket.Bind([Net.Sockets.UnixDomainSocketEndPoint]::new($socketPath)) }
    finally { $socket.Dispose(); [IO.File]::Delete($socketPath) }
    # On a fresh cache, even "az version" checks for updates over the network.
    # Read the installed package metadata without initializing the sign-in cache.
    $null = Get-Command /usr/bin/az -CommandType Application
    & /opt/az/bin/python3 -I -c 'from importlib.metadata import version; print(version("azure-cli"))'
    Write-Output "PowerShell $($PSVersionTable.PSVersion), Terraform $version, private Unix socket available."
    return
}

if ($Action -eq 'TestProviders') {
    if (!$PSCmdlet.ShouldProcess($paths.Work, 'Run the mocked Terraform tests without Azure credentials')) { return }
    . "$PSScriptRoot/Lab.Source.ps1"
    $sources = Read-LabSource $workspace
    $directory = Join-Path $paths.Work ("test-" + [guid]::NewGuid().ToString('N'))
    New-OperatorDirectory $directory
    try {
        New-OperatorDirectory "$directory/infra"
        New-OperatorDirectory "$directory/infra/tests"
        New-OperatorDirectory "$directory/az"
        $env:AZURE_CONFIG_DIR = "$directory/az"
        foreach ($path in $sources.Keys | Where-Object { $_ -clike 'infra/*' }) {
            [IO.File]::WriteAllText("$directory/$path", $sources[$path])
        }
        $fixture = Read-LocalHpcMockSuite "$workspace/infra/tests/lab.tftest.hcl"
        [IO.File]::WriteAllText("$directory/infra/tests/lab.tftest.hcl", $fixture)
        & $terraform "-chdir=$directory/infra" init -backend=false -input=false -lockfile=readonly -no-color
        & $terraform "-chdir=$directory/infra" test '-filter=tests/lab.tftest.hcl' -no-color
    } finally { Remove-Item -LiteralPath $directory -Recurse -Force }
    return
}

if (!(Test-Path -LiteralPath $paths.Manifest -PathType Leaf)) {
    throw 'The local lab manifest is missing. Complete Prepare from the operator checkout first.'
}
$manifest = Read-OperatorJson $paths.Manifest
foreach ($id in $manifest.subscriptionId, $manifest.tenantId, $manifest.principalId, $manifest.clientId) { Assert-AccessGuid $id }
if ($manifest.authentication -cne 'LocalCertificate' -or $manifest.profile -cne 'Infra' -or
    $manifest.labId -cnotmatch '\A[a-z][a-z0-9]{1,14}-[a-f0-9]{8}\z' -or
    $manifest.resourceGroup -cne (Get-AccessResourceGroupName $manifest) -or $manifest.clientId -eq $manifest.principalId -or
    $manifest['hpcLicenseAccepted'] -isnot [bool] -or !$manifest.hpcLicenseAccepted) {
    throw 'Expected an operator-issued local lab manifest.'
}
if ($Action -notin 'Check','Destroy' -and $manifest['caNode'] -cne 'CA01') {
    throw 'The operator must prepare the workgroup CA allocation first.'
}
$client = Test-Client09 $manifest
if (!$client -and $Action -like 'Client*') { throw 'Client actions require Prepare -Client09.' }
if ($client -and $Action -in 'Full','InstallWithCaPrep','RotateCa','RollbackCa') {
    throw 'Run 09 requires the explicit CA-first workflow. See docs/Run09.md.'
}
if ($Action -ne 'ClientExport' -and [datetimeoffset]$manifest.localExpiresUtc -le [datetimeoffset]::UtcNow) {
    throw 'Local lab access expired.'
}
if (!$PSCmdlet.ShouldProcess($manifest.labId, "Run local HPC $Action")) { return }

$lock = Enter-LocalHpcLock $paths.Work
try {
    if ($Action -eq 'Initialize') {
        & "$PSScriptRoot/Initialize-AgentWorkspace.ps1" -Manifest $paths.Manifest -Destination $paths.Runtime
        return
    }
    if ($Action -eq 'ClientExport') {
        # Offline, including after Destroy. Do not log in or read Terraform state.
        Invoke-LocalHpcController $manifest (Get-OperatorPath $paths.Runtime -OutsideGit) $Action
        return
    }

    $PSNativeCommandUseErrorActionPreference = $false
    try {
        $rawAccount = & /usr/bin/az account show --only-show-errors --output json 2>$null
        $signedIn = $LASTEXITCODE -eq 0
    } finally { $PSNativeCommandUseErrorActionPreference = $true }
    if (!$signedIn) {
        $pem = Get-OperatorPath "$($paths.Auth)/certificate.pem" -OutsideGit
        $login = @('login','--service-principal','--username',$manifest.clientId,'--tenant',$manifest.tenantId,
            '--certificate',$pem,'--only-show-errors','--output','none')
        $null = & /usr/bin/az @login
        $null = & /usr/bin/az account set --subscription $manifest.subscriptionId
        $rawAccount = & /usr/bin/az account show --only-show-errors --output json
    }
    $account = ($rawAccount -join "`n") | ConvertFrom-Json
    if ($account.environmentName -cne 'AzureCloud' -or $account.id -ne $manifest.subscriptionId -or
        $account.tenantId -ne $manifest.tenantId -or $account.user.type -ne 'servicePrincipal' -or
        $account.user.name -ne $manifest.clientId -or $account.state -ne 'Enabled') {
        throw 'Azure CLI selected a different account. Stop and review the isolated cache.'
    }
    $env:ARM_SUBSCRIPTION_ID = $manifest.subscriptionId
    $env:ARM_TENANT_ID = $manifest.tenantId
    $env:ARM_CLIENT_ID = $manifest.clientId
    $env:ARM_USE_CLI = 'false'
    $env:ARM_USE_MSI = 'false'
    $env:ARM_USE_OIDC = 'false'
    & "$PSScriptRoot/Test-AgentBoundary.ps1" -Manifest $paths.Manifest

    $scope = "/subscriptions/$($manifest.subscriptionId)/resourceGroups/$($manifest.resourceGroup)"
    function Get-LabInventory {
        $uri = "https://management.azure.com$scope/resources?api-version=2021-04-01"
        $raw = & /usr/bin/az rest --method get --url $uri --subscription $manifest.subscriptionId --output json --only-show-errors
        $inventory = ($raw -join "`n") | ConvertFrom-Json -AsHashtable
        if ($inventory['value'] -isnot [array] -or $inventory['nextLink']) {
            throw 'Azure did not return a complete inventory of the lab group.'
        }
        $inventory.value | Where-Object { $_.id -notin $manifest.accessResourceIds }
    }

    if ($Action -eq 'Check') {
        Write-Output "Lab resources in the scoped inventory: $(@(Get-LabInventory).Count)."
        return
    }
    if ($Action -eq 'Full') {
        if (@(Get-LabInventory).Count) { throw 'Full requires an empty lab. Resume individual steps or run Destroy first.' }
        if (!(Test-Path -LiteralPath $paths.Runtime)) {
            & "$PSScriptRoot/Initialize-AgentWorkspace.ps1" -Manifest $paths.Manifest -Destination $paths.Runtime
        }
    }
    if ($Action -eq 'Destroy' -and !(Test-Path -LiteralPath $paths.Runtime)) {
        if (@(Get-LabInventory).Count) { throw 'The lab still contains resources and its Terraform runtime is missing.' }
        Write-Output 'Lab group is already empty.'
        return
    }
    $runtime = Get-OperatorPath $paths.Runtime -OutsideGit
    $module = Get-OperatorPath "$runtime/infra" -OutsideGit
    if ($Action -ne 'Destroy') {
        $runtimeVars = Read-OperatorJson (Join-Path $module 'agent.auto.tfvars.json')
        if ($runtimeVars['workgroup_ca'] -ne $true -or $runtimeVars.prefix -cne $manifest.prefix -or
            [bool]$runtimeVars['client_enabled'] -ne $client -or
            ($client -and ($runtimeVars['client_enabled'] -isnot [bool] -or
                $runtimeVars['client_vm_size'] -cne $manifest.clientVmSize -or $runtimeVars.vm_size -cne 'Standard_D4s_v5'))) {
            throw 'Expected the operator-approved CA, client and VM size settings in this runtime.'
        }
    }
    $plan = Join-Path $module 'lab.tfplan'
    $manifestHash = (Get-FileHash -LiteralPath $paths.Manifest -Algorithm SHA256).Hash
    $diagnostics = Join-Path $paths.Work 'terraform.log'
    if (Test-Path -LiteralPath $diagnostics) { $null = Get-OperatorPath $diagnostics -OutsideGit }
    # Keep detailed provider output private. It can contain data from state.
    function Invoke-LabTerraform([string[]]$Arguments, [switch]$ReadJson) {
        # CLI auth can report the CLI application's ID instead of the lab principal's.
        # Only plan and apply need the private key for AzureRM authentication.
        $authenticate = $Arguments[0] -in 'plan','apply'
        try {
            if ($authenticate) {
                $pem = Get-OperatorPath "$($paths.Auth)/certificate.pem" -OutsideGit
                Assert-OperatorPrivate $pem
                $password = [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(32))
                $certificate = [Security.Cryptography.X509Certificates.X509Certificate2]::CreateFromPemFile($pem)
                try {
                    $bundle = $certificate.Export([Security.Cryptography.X509Certificates.X509ContentType]::Pkcs12, $password)
                    try { $env:ARM_CLIENT_CERTIFICATE = [Convert]::ToBase64String($bundle) }
                    finally { [Array]::Clear($bundle) }
                } finally { $certificate.Dispose() }
                $env:ARM_CLIENT_CERTIFICATE_PASSWORD = $password
            }
            if ($ReadJson) {
                $result = & $terraform "-chdir=$module" @Arguments 2>> $diagnostics
                return ($result -join "`n") | ConvertFrom-Json -AsHashtable -Depth 100
            }
            & $terraform "-chdir=$module" @Arguments *>> $diagnostics
        } catch { throw "Terraform $($Arguments[0]) failed. Review private diagnostics at $diagnostics." }
        finally {
            if ($authenticate) {
                $env:ARM_CLIENT_CERTIFICATE = $null
                $env:ARM_CLIENT_CERTIFICATE_PASSWORD = $null
            }
        }
    }

    function Initialize-LabTerraform {
        Invoke-LabTerraform @('init','-backend=false','-input=false','-lockfile=readonly','-no-color')
        Invoke-LabTerraform @('validate','-no-color')
    }

    function Get-LabPlanChanges([string]$PlanPath, [switch]$Destroy, [switch]$ForApply) {
        $projection = Invoke-LabTerraform @('show','-json',$PlanPath) -ReadJson
        if ($projection['errored'] -or ($projection.Contains('complete') -and !$projection.complete)) {
            throw 'Expected a complete Terraform plan.'
        }
        $allowedChanges = if ($Destroy) { @('delete','no-op') } else { @('create','update','no-op') }
        foreach ($entry in $projection['resource_changes']) {
            if ($entry.mode -cne 'managed') { continue }
            if ($entry.change.actions.Count -ne 1 -or $entry.change.actions[0] -cnotin $allowedChanges -or
                $entry.address -cnotmatch '\A[a-zA-Z0-9_.\[\]"-]+\z') {
                throw 'Unexpected resource address or operation in the local Terraform plan.'
            }
            $operation = $entry.change.actions[0]
            if ($entry.provider_name -ceq 'registry.terraform.io/hashicorp/azurerm' -and $entry.type -ne 'azurerm_resource_group') {
                if ($operation -ne 'create') {
                    $idPattern = '\A' + [regex]::Escape($scope) + '/providers/Microsoft\.(Compute|Network|Sql)/[a-zA-Z0-9._/-]+\z'
                    $before = $entry.change.before
                    $ids = switch -CaseSensitive ($entry.type) {
                        'azurerm_nat_gateway_public_ip_association' { @($before['nat_gateway_id'], $before['public_ip_address_id']) }
                        'azurerm_subnet_nat_gateway_association' { @($before['subnet_id'], $before['nat_gateway_id']) }
                        'azurerm_subnet_network_security_group_association' { @($before['subnet_id'], $before['network_security_group_id']) }
                        'azurerm_virtual_machine_data_disk_attachment' { @($before['virtual_machine_id'], $before['managed_disk_id']) }
                        default { ,$before['id'] }
                    }
                    if (!$ids -or @($ids | Where-Object { $_ -notmatch $idPattern }).Count) {
                        throw "Plan contains a resource outside the lab scope: $($entry.address)."
                    }
                }
            } elseif ($entry.provider_name -cne 'registry.terraform.io/hashicorp/random' -or $entry.type -cne 'random_password') {
                throw "Unexpected Terraform provider or resource: $($entry.address)."
            }
            [pscustomobject]@{Resource=$entry.address; Action=$operation}
        }
        if ($client -and $ForApply) { Assert-Client09PlanTime $projection }
    }

    function New-LabPlan {
        [IO.File]::Delete($plan)
        [IO.File]::Delete("$($paths.Work)/plan-review.json")
        $complete = $false
        try {
            Invoke-LabTerraform @('plan','-input=false','-no-color',"-out=$plan")
            $digest = (Get-FileHash -LiteralPath (Get-OperatorPath $plan) -Algorithm SHA256).Hash
            $changes = @(Get-LabPlanChanges $plan)
            if ($digest -cne (Get-FileHash -LiteralPath $plan -Algorithm SHA256).Hash) { throw 'Plan changed during review.' }
            $summary = [ordered]@{
                labId=$manifest.labId; manifestSha256=$manifestHash; planSha256=$digest; changes=$changes
            }
            Write-LocalHpcFile "$($paths.Work)/plan-review.json" ($summary | ConvertTo-Json -Depth 8)
            $complete = $true
            [pscustomobject]$summary
        } finally { if (!$complete) { [IO.File]::Delete($plan) } }
    }

    function Invoke-LabApply {
        $review = Read-OperatorJson "$($paths.Work)/plan-review.json"
        $null = Get-OperatorPath $plan
        # Check both sides of show -json so the age comes from the reviewed bytes.
        if ($client -and (Get-FileHash -LiteralPath $plan -Algorithm SHA256).Hash -cne $review.planSha256) {
            throw 'The saved plan differs from the validated local plan.'
        }
        $null = Get-LabPlanChanges $plan -ForApply
        if ($review.labId -cne $manifest.labId -or $review.manifestSha256 -cne $manifestHash -or
            (Get-FileHash -LiteralPath $plan -Algorithm SHA256).Hash -cne $review.planSha256) {
            throw 'The saved plan differs from the validated local plan.'
        }
        Assert-Client09Window $manifest Apply
        try { Invoke-LabTerraform @('apply','-input=false','-no-color',$plan) }
        finally { [IO.File]::Delete($plan) }
        Write-Output "Apply completed for $($manifest.labId)."
    }

    function Remove-LabDeployment {
        [IO.File]::Delete($plan)
        foreach ($pending in 'pending.json','ca/pending.json','pending-seal.json') {
            if (Test-Path -LiteralPath "$runtime/.lab/$($manifest.labId)/$pending") {
                throw "Reconcile $pending before destroying the deployment."
            }
        }
        $destroyPlan = Join-Path $module 'destroy.tfplan'
        [IO.File]::Delete($destroyPlan)
        try {
            Initialize-LabTerraform
            Invoke-LabTerraform @('plan','-destroy','-input=false','-no-color',"-out=$destroyPlan")
            $digest = (Get-FileHash -LiteralPath (Get-OperatorPath $destroyPlan) -Algorithm SHA256).Hash
            $changes = @(Get-LabPlanChanges $destroyPlan -Destroy)
            if ($digest -cne (Get-FileHash -LiteralPath $destroyPlan -Algorithm SHA256).Hash) { throw 'Destroy plan changed.' }
            if (@($changes | Where-Object Action -eq 'delete').Count) {
                Invoke-LabTerraform @('apply','-input=false','-no-color',$destroyPlan)
            }
        } finally { [IO.File]::Delete($destroyPlan) }
        for ($attempt=0; $attempt -lt 12; $attempt++) {
            $remaining = @(Get-LabInventory)
            if (!$remaining.Count) {
                Write-Output 'Cleanup verified: the scoped resource group is empty of lab resources.'
                return
            }
            if ($attempt -lt 11) { Start-Sleep -Seconds 5 }
        }
        $names = ($remaining | ForEach-Object { "$($_.type)/$($_.name)" }) -join ', '
        throw "Lab inventory still contains resources: $names. Reconcile within the assigned group and retry Destroy."
    }

    function Invoke-LabGuestStage([string]$Stage) {
        $lab = Invoke-LabTerraform @('output','-json','lab') -ReadJson
        if ($lab.subscription_id -ne $manifest.subscriptionId -or $lab.resource_group -cne $manifest.resourceGroup -or
            $lab.lab_id -cne $manifest.labId -or $lab.vm_names.Contains('CL01') -ne $client -or
            ($client -and ($lab.vm_names.CL01 -cne "$($manifest.labId)-cl01" -or $lab.private_ips.CL01 -cne '10.77.0.20'))) {
            throw 'Terraform state belongs to another lab or client allocation.'
        }
        Assert-Client09Window $manifest $Stage
        Invoke-LocalHpcController $manifest $runtime $Stage
    }

    switch ($Action) {
        'Plan' {
            Initialize-LabTerraform
            New-LabPlan
        }
        'Apply' { Invoke-LabApply }
        'Destroy' { Remove-LabDeployment }
        'Full' {
            # Keep previous evidence separate when reusing the empty group and runtime.
            $journal = Join-Path $runtime ".lab/$($manifest.labId)"
            if (Test-Path -LiteralPath $journal) {
                $journal = Get-OperatorPath $journal -OutsideGit
                $previous = Join-Path $paths.Work ("previous-evidence-" + [guid]::NewGuid().ToString('N'))
                [IO.Directory]::Move($journal, $previous)
            }
            $failure = $null
            try {
                Initialize-LabTerraform
                New-LabPlan
                Invoke-LabApply
                foreach ($stage in 'Domain','Install','Rotate','Test') {
                    Invoke-LabGuestStage $stage
                }
            } catch { $failure = $_ }
            try { Remove-LabDeployment }
            catch {
                if ($failure) { Write-Warning "Test stopped before cleanup: $($failure.Exception.Message)" }
                throw
            }
            if ($failure) { throw $failure }
        }
        default { Invoke-LabGuestStage $Action }
    }
} finally { $lock.Dispose() }
