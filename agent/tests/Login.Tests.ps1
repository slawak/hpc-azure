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
 *) exit 10;;
esac
'@ | Set-Content -LiteralPath "$dir/az"
    [IO.File]::SetUnixFileMode("$dir/az",[IO.UnixFileMode]'UserRead,UserWrite,UserExecute')
    # Represent a controller running in a separate script scope, but the same process.
    @'
if ($env:ARM_PROVIDER_ENHANCED_VALIDATION -ne 'false' -or $env:ARM_USE_OIDC -ne 'true' -or
    $env:ARM_USE_CLI -ne 'false' -or $env:ARM_RESOURCE_PROVIDER_REGISTRATIONS -ne 'none' -or
    $env:ARM_SKIP_PROVIDER_REGISTRATION) {throw 'Bad provider options'}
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
    Write-Host 'PASS simulated GitHub OIDC claims, CLI principal, isolated login, renewal, AzureRM settings and cleanup'
} finally {
    foreach ($k in $previous.Keys) { [Environment]::SetEnvironmentVariable($k,$previous[$k]) }
    Remove-Item -LiteralPath $dir -Recurse -Force
}
