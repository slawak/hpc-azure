#requires -Version 7.4
# A fake CLI and synthetic unsigned assertions exercise guardrails only.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (!$IsLinux) { Write-Host 'SKIP agent login requires Linux'; return }
$entry = (Resolve-Path "$PSScriptRoot/../access/Connect-Agent.ps1").Path
$dir = [IO.Directory]::CreateTempSubdirectory('hpc-login-test-').FullName
$file = "$dir/agent.json"
$envFixture = @{
    GITHUB_ACTIONS='true'; GITHUB_REF='refs/heads/main'; GITHUB_REF_PROTECTED='true'; RUNNER_DEBUG=$null
    GITHUB_SHA=('a'*40); GITHUB_RUN_ID='123'; GITHUB_EVENT_NAME='workflow_dispatch'
    GITHUB_REPOSITORY='my-org/hpc'; GITHUB_REPOSITORY_ID='456'; GITHUB_REPOSITORY_OWNER_ID='123'
    ACTIONS_ID_TOKEN_REQUEST_TOKEN='request-fixture'
    ACTIONS_ID_TOKEN_REQUEST_URL='https://vstoken.actions.githubusercontent.com/job?api-version=1'
    PATH=("$dir"+[IO.Path]::PathSeparator+$env:PATH)
    AZURE_CONFIG_DIR=$null; AZURE_EXTENSION_DIR=$null; AZURE_CORE_LOG_LEVEL=$null
    TF_LOG=$null; TF_LOG_CORE=$null; TF_LOG_PROVIDER=$null; TF_LOG_PATH=$null
    ARM_CLIENT_SECRET='preexisting-secret'; ARM_OIDC_TOKEN='old'; ARM_SKIP_PROVIDER_REGISTRATION='true'; TEST_ROOT=$dir
    ARM_PROVIDER_ENHANCED_VALIDATION='false'; ARM_RESOURCE_PROVIDER_REGISTRATIONS='all'
    ARM_PROVIDER_ENHANCED_VALIDATION_LOCATIONS='true'
    ARM_PROVIDER_ENHANCED_VALIDATION_RESOURCE_PROVIDERS='true'
    ARM_PROVIDER_ENHANCED_VALIDATION_PREFLIGHT_ENABLED='true'
    ARM_CLIENT_ID_FILE_PATH='/fixture'; ARM_ADO_PIPELINE_SERVICE_CONNECTION_ID='ado-fixture'
    ARM_OIDC_AZURE_SERVICE_CONNECTION_ID='ado-fixture'; ARM_MSI_ENDPOINT='fixture'; ARM_MSI_API_VERSION='fixture'
    ARM_OIDC_REQUEST_TOKEN='fixture'; ARM_OIDC_REQUEST_URL='fixture'
    SYSTEM_ACCESSTOKEN='fixture'; SYSTEM_OIDCREQUESTURI='fixture'
}
$inputSpec = @{
    tenantId=[guid]::NewGuid().ToString(); subscriptionId=[guid]::NewGuid().ToString()
    clientId=[guid]::NewGuid().ToString(); principalId=[guid]::NewGuid().ToString()
    profile='Infra'; labId='hpc-aaaa1111'; issuer='https://token.actions.githubusercontent.com'
    resourceGroup='rg-hpc-aaaa1111'; identityName='id-agent-hpc-aaaa1111'
    subject='repo:my-org@123/hpc@456:environment:test-lab'
}
$fixture = @{badClaim='';requests=0; reject=$false}
function Invoke-RestMethod {
    param($Uri,$Headers,$Method,$MaximumRedirection,$TimeoutSec,$Verbose,$Debug)
    if ($Uri -cne 'https://vstoken.actions.githubusercontent.com/job?api-version=1&audience=api%3A%2F%2FAzureADTokenExchange' -or
        $Headers.Authorization -ne 'Bearer request-fixture' -or $Method -ne 'Get' -or $MaximumRedirection -ne 0) { throw 'Endpoint mismatch.' }
    $fixture.requests++
    if ($fixture.reject) { throw 'request-fixture' }
    $t = [datetimeoffset]::UtcNow.ToUnixTimeSeconds()
    $claims = @{
        iss=$inputSpec.issuer;aud='api://AzureADTokenExchange';sub=$inputSpec.subject; environment='test-lab'
        ref='refs/heads/main'; event_name='workflow_dispatch'; sha=('a'*40); run_id='123'
        repository='my-org/hpc';repository_id='456';repository_owner_id='123';iat=$t;nbf=$t;exp=($t+300)
    }
    if ($fixture.badClaim) { $claims[$fixture.badClaim] = '0' }
    $payload = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($claims|ConvertTo-Json -Compress)))
    return @{value='fake.'+$payload.TrimEnd('=').Replace('+','-').Replace('/','_')+'.fixture'}
}
function Expect-Failure([scriptblock]$Block,[string]$pattern) {
    try { & $Block }
    catch {
        if ($_.Exception.Message -like $pattern -and $_.Exception.Message -notmatch 'request-fixture|fake\.|secret') { return }
        throw
    }
    throw "Expected $pattern"
}
function Test-JoinedController {
    # Untouched entry point and ARM client. Simulate an existing domain, a
    # denied optional Graph lookup, the Terraform inventory and HTTP responses.
    $src = (Resolve-Path "$PSScriptRoot/../..").Path
    $temp = Join-Path $env:TEST_ROOT 'controller'
    $id = $inputSpec.labId
    $work = Join-Path $temp ".lab/$id"
    $null = [IO.Directory]::CreateDirectory($work)
    Copy-Item "$src/Invoke-Lab.ps1" $temp
    Copy-Item "$src/src" $temp -Recurse
    $inventory = @{
        subscription_id=$inputSpec.subscriptionId;resource_group=$inputSpec.resourceGroup
        lab_id=$id;location='westeurope';domain_fqdn='hpc.test';domain_netbios='HPCLAB'
        admin_user='localAdmin';head_principal_id=[guid]::NewGuid().ToString()
        sql_admin='lab';sql_private_ip='10.77.1.10';sql_fqdn='lab.database.windows.net'
        private_ips=@{DC01='10.77.0.4';HN01='10.77.0.10';CN01='10.77.0.11';CN02='10.77.0.12'}
        vm_ids=@{};vm_names=@{}
    }
    $machines = foreach ($node in 'DC01','HN01','CN01','CN02') {
        $inventory.vm_ids[$node] = [guid]::NewGuid().ToString()
        $inventory.vm_names[$node] = "$id-$($node.ToLowerInvariant())"
        "$node=$($inventory.vm_ids[$node])"
    }
    @{
        phase='domain';lab=$id;subscription=$inventory.subscription_id;group=$inventory.resource_group
        identity=$inventory.head_principal_id;sql=$inventory.sql_fqdn;machines=$machines -join ','
        done=@();certs=@{};restart=@{}
    } | ConvertTo-Json | Set-Content -LiteralPath "$work/state.json"
    function terraform {
        if ($args.Count -ne 3 -or $args[0] -ne "-chdir=$temp/infra" -or $args[1] -ne 'output' -or
            $args[2] -ne '-json') { throw 'Unexpected Terraform command' }
        $global:LASTEXITCODE=0
        @{lab=@{value=$inventory};credentials=@{sensitive=$true;value=@{setup_password='fixture-only'}}} |
            ConvertTo-Json -Depth 6
    }
    $counts = @{inventory=0;commands=0;deleted=0}
    function Start-Sleep { param($Seconds) }
    function Invoke-WebRequest {
        param($Method,$Uri,$Headers,$Body,$MaximumRedirection)
        if ($Headers.Authorization -ne 'Bearer token-fixture' -or $MaximumRedirection -ne 0 -or
            $Uri -notmatch '/virtualMachines/hpc-aaaa1111-(dc01|hn01|cn01|cn02)[/?]') {
            throw 'Unexpected ARM operation.'
        }
        $name = $Matches[1].ToUpperInvariant()
        $response = @{StatusCode=200; Content=''; Headers=@{}}
        if ($Uri -notmatch '/runCommands/') {
            if ($Method -ne 'GET') { throw 'Inventory must be read only' }
            $counts.inventory++
            $properties = @{vmId=$inventory.vm_ids[$name];osProfile=@{computerName=$name};provisioningState='Succeeded'}
            $response.Content = @{properties=$properties} | ConvertTo-Json -Depth 5
        } elseif ($Method -eq 'PUT') {
            $counts.commands++
            $response.StatusCode=202
        } elseif ($Method -eq 'DELETE') {
            $counts.deleted++
            $response.StatusCode=204
        } elseif ($Uri.EndsWith('&$expand=instanceView')) {
            $actionName = if ($name -eq 'DC01') { 'DirectoryCheck' } else { 'DomainCheck' }
            $payload = @{node=$name;action=$actionName;data=@{ready=$true}} | ConvertTo-Json
            $blob = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($payload))
            $view = @{executionState='Succeeded';exitCode=0;output="LAB_RESULT:$blob"}
            $response.Content = @{properties=@{instanceView=$view;provisioningState='Succeeded'}} | ConvertTo-Json -Depth 6
        } else { $response.StatusCode=404 }
        return $response
    }
    $PSNativeCommandUseErrorActionPreference = $true
    $captured = & "$temp/Invoke-Lab.ps1" -LabId $id -Action Domain *>&1
    if ($counts.inventory -ne 4 -or $counts.commands -ne 4 -or $counts.deleted -ne 4 -or
        "$captured" -match 'token-fixture|fixture-only' -or !(Test-Path "$env:TEST_ROOT/graph-denied")) {
        throw 'Controller or token isolation failed.'
    }
    . "$temp/src/Azure.ps1"
    $null = New-Item "$env:TEST_ROOT/fail" -ItemType File
    $token = Get-OperatorToken $inventory.subscription_id 'https://database.windows.net/'
    if ($token -cne 'token-fixture') { throw 'SQL token renewal failed in original ARM client.' }
}
$previous = @{}
try {
    foreach ($k in $envFixture.Keys) {
        $previous[$k] = [Environment]::GetEnvironmentVariable($k)
        [Environment]::SetEnvironmentVariable($k,$envFixture[$k])
    }
    $inputSpec | ConvertTo-Json | Set-Content -LiteralPath $file
    @'
#!/bin/sh
set -eu
[ "$(stat -c '%a' "$AZURE_CONFIG_DIR")" = 700 ]
[ -z "${ARM_CLIENT_SECRET:-}" ] && [ -z "${ARM_OIDC_TOKEN:-}" ]
echo "$AZURE_CONFIG_DIR" > "$TEST_ROOT/cache"
case "$1" in
 login)
    [ "$2" = "--service-principal" ] && [ "$4" = "$ARM_CLIENT_ID" ] && [ "$6" = "$ARM_TENANT_ID" ] || exit 3
    [ "$7" = "--federated-token" ] || exit 4
    case "$8" in fake.*.fixture) ;; *) exit 5;; esac
    echo "$ARM_CLIENT_ID" > "$AZURE_CONFIG_DIR/session"
    if [ -f "$TEST_ROOT/deny" ]; then echo "$8" >&2; exit 7; fi
    if [ -f "$TEST_ROOT/extra" ]; then echo '[{},{}]'; exit 0; fi
    echo "[{\"id\":\"$ARM_SUBSCRIPTION_ID\"}]"
    ;;
 account)
    [ -s "$AZURE_CONFIG_DIR/session" ]
    if [ "$2" = "show" ]; then
        client="$ARM_CLIENT_ID"
        if [ -f "$TEST_ROOT/change" ]; then client=foreign; fi
        printf '{"id":"%s","tenantId":"%s","environmentName":"AzureCloud","state":"Enabled","user":{"type":"servicePrincipal","name":"%s"}}\n' "$ARM_SUBSCRIPTION_ID" "$ARM_TENANT_ID" "$client"
    elif [ "$2" = "get-access-token" ]; then
        if [ -f "$TEST_ROOT/fail" ]; then rm "$TEST_ROOT/fail"; echo 'secret'; exit 1; fi
        echo 'token-fixture'
    else exit 8; fi
    ;;
 ad) echo "unavailable" > "$TEST_ROOT/graph-denied"; exit 9;;
 *) exit 10;;
esac
'@ | Set-Content -LiteralPath "$dir/az"
    [IO.File]::SetUnixFileMode("$dir/az",[IO.UnixFileMode]'UserRead,UserWrite,UserExecute')
    # Represent a controller running in a separate script scope, but the same process.
    @'
if ($env:ARM_PROVIDER_ENHANCED_VALIDATION_LOCATIONS -cne 'false' -or
    $env:ARM_PROVIDER_ENHANCED_VALIDATION_RESOURCE_PROVIDERS -cne 'false' -or
    $env:ARM_PROVIDER_ENHANCED_VALIDATION_PREFLIGHT_ENABLED -cne 'false' -or
    $env:ARM_USE_OIDC -cne 'true' -or $env:ARM_USE_MSI -cne 'false' -or
    $env:ARM_USE_CLI -cne 'false' -or $env:ARM_RESOURCE_PROVIDER_REGISTRATIONS -cne 'none' -or
    $env:ARM_USE_AKS_WORKLOAD_IDENTITY -cne 'false' -or !$env:ACTIONS_ID_TOKEN_REQUEST_TOKEN -or
    !$env:ACTIONS_ID_TOKEN_REQUEST_URL) {throw 'Bad provider options'}
foreach ($key in 'ARM_PROVIDER_ENHANCED_VALIDATION','ARM_SKIP_PROVIDER_REGISTRATION','ARM_CLIENT_ID_FILE_PATH',
    'ARM_ADO_PIPELINE_SERVICE_CONNECTION_ID','ARM_OIDC_AZURE_SERVICE_CONNECTION_ID','SYSTEM_ACCESSTOKEN',
    'SYSTEM_OIDCREQUESTURI','ARM_OIDC_REQUEST_URL','ARM_OIDC_REQUEST_TOKEN','ARM_MSI_ENDPOINT','ARM_MSI_API_VERSION') {
    if (Test-Path -LiteralPath "Env:$key") { throw "Competing authentication or legacy provider option $key" }
}
$null = az account show --only-show-errors --output json
if ($LASTEXITCODE) { throw 'Azure CLI invocation failed' }
$null = New-Item "$env:TEST_ROOT/fail" -ItemType File
$token = az account get-access-token --subscription $env:ARM_SUBSCRIPTION_ID --resource https://database.windows.net/ --query accessToken -o tsv
if ($LASTEXITCODE -or $token -cne 'token-fixture') { throw 'Renewal failed' }
'@ | Set-Content -LiteralPath "$dir/controller.ps1"
    $repo = 'caller-workspace'
    $observed = & $entry -Manifest $file -Run {
        if ($repo -ne 'caller-workspace') { throw 'Caller repository path shadowed' }
        & "$env:TEST_ROOT/controller.ps1"
        # Caller variables must not replace the target or GitHub request endpoint during renewal.
        $spec = $oidcUri = $repo = $environment = 'caller-value'
        $hpcAgentLogin.refreshed = [datetime]::UtcNow.AddMinutes(-65)
        $null = az account get-access-token --subscription $env:ARM_SUBSCRIPTION_ID --resource https://management.azure.com/
        if ($LASTEXITCODE) { throw 'Long-run renewal failed' }
    } *>&1
    if ($observed -or $fixture.requests -ne 3) { throw 'Unexpected output or retry count' }
    foreach ($k in $envFixture.Keys | Where-Object { $_ -match '^(ARM_|SYSTEM_)' }) {
        if ([Environment]::GetEnvironmentVariable($k) -cne $envFixture[$k]) { throw "Session changed $k" }
    }
    if (Test-Path "$PSScriptRoot/../../Invoke-Lab.ps1") {
        $observed = & $entry -Manifest $file -Run { Test-JoinedController } *>&1
        if ($observed -or $fixture.requests -ne 5) { throw 'Unexpected joined controller output or retry count' }
        Write-Host 'PASS original Domain controller, four VM reads and commands, Graph fallback and SQL token renewal (mock ARM/CLI)'
    }
    if ((Test-Path (Get-Content "$dir/cache")) -or $env:AZURE_CONFIG_DIR -or $env:ARM_CLIENT_SECRET -ne 'preexisting-secret' -or
        $env:ARM_OIDC_TOKEN -ne 'old') { throw 'Session leaked' }
    foreach ($key in 'iss','sub','aud','exp','iat','run_id','repository_owner_id','repository_id','ref','environment','event_name','sha') {
        $fixture.badClaim=$key
        Expect-Failure { & $entry -Manifest $file } '*assertion*'
    }
    $fixture.badClaim=''
    $fixture.reject=$true
    Expect-Failure { & $entry -Manifest $file } '*assertion*'
    $fixture.reject=$false
    foreach ($bad in 'deny','extra','change') {
        $null = New-Item -ItemType File -Path "$dir/$bad"
        Expect-Failure { & $entry -Manifest $file } '*federation*'
        if (Test-Path (Get-Content "$dir/cache")) { throw 'Cache left on failure' }
        Remove-Item -LiteralPath "$dir/$bad"
    }
    $env:AZURE_CONFIG_DIR=$dir
    Expect-Failure { & $entry -Manifest $file } '*shared*'
    $env:AZURE_CONFIG_DIR=$null
    $env:GITHUB_REF_PROTECTED='false'
    Expect-Failure { & $entry -Manifest $file } '*protected*'
    $env:GITHUB_REF_PROTECTED='true'
    $env:ACTIONS_ID_TOKEN_REQUEST_URL='https://actions.githubusercontent.com.bad.invalid/request'
    Expect-Failure { & $entry -Manifest $file } '*endpoint*'
    $env:ACTIONS_ID_TOKEN_REQUEST_URL=$envFixture.ACTIONS_ID_TOKEN_REQUEST_URL
    $inputSpec.subject='repo:my-org/hpc:environment:test-lab'
    $inputSpec.profile='Operate'
    $inputSpec | ConvertTo-Json | Set-Content -LiteralPath $file
    Expect-Failure { & $entry -Manifest $file -Run { throw 'Injected controller interruption' } } '*Injected*'
    if (Test-Path (Get-Content "$dir/cache")) { throw 'Cache left after controller interruption' }
    foreach ($k in $envFixture.Keys | Where-Object { $_ -match '^(ARM_|SYSTEM_)' }) {
        if ([Environment]::GetEnvironmentVariable($k) -cne $envFixture[$k]) { throw "Interrupted session changed $k" }
    }
    $inputSpec.edition='VisualStudio50'
    $inputSpec.profile='Infra'
    $inputSpec.expiresUtc=[datetime]::UtcNow.AddMinutes(-1).ToString('o')
    $inputSpec | ConvertTo-Json | Set-Content -LiteralPath $file
    $before=$fixture.requests
    Expect-Failure { & $entry -Manifest $file } '*deadline*'
    if ($fixture.requests -ne $before) { throw 'Requested token after expiry.' }
    Write-Host 'PASS simulated GitHub OIDC claims, CLI principal, isolated login, renewal, AzureRM settings and cleanup'
} finally {
    foreach ($k in $previous.Keys) { [Environment]::SetEnvironmentVariable($k,$previous[$k]) }
    Remove-Item -LiteralPath $dir -Recurse -Force
}
