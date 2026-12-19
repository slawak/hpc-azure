#requires -Version 7.4
<#
.SYNOPSIS
    Open a temporary Azure CLI / AzureRM session inside one GitHub Actions step.
.EXAMPLE
    & ./access/Connect-Agent.ps1 -Manifest ./agent.json -Run { az account show --query id -o tsv }
.NOTES
    Use a dedicated Linux runner and protected main branch + environment. Run
    only trusted code. The actual controls are Entra federation, RBAC and policy.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Manifest,
    [scriptblock]$Run
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($MyInvocation.InvocationName -eq '.') { throw 'Invoke this script with & in a fresh pwsh process.' }
if (!$IsLinux -or $env:GITHUB_ACTIONS -cne 'true' -or $env:GITHUB_EVENT_NAME -cne 'workflow_dispatch' -or
    $env:GITHUB_REF -cne 'refs/heads/main' -or $env:GITHUB_REF_PROTECTED -cne 'true' -or
    $env:GITHUB_SHA -cnotmatch '\A[0-9a-f]{40}\z' -or $env:GITHUB_RUN_ID -notmatch '\A[0-9]+\z') {
    throw 'Expected a Linux GitHub Actions workflow_dispatch on protected main.'
}
if ($env:AZURE_CONFIG_DIR -or $env:AZURE_EXTENSION_DIR -or $env:AZURE_CORE_LOG_LEVEL -or
    $env:TF_LOG -or $env:TF_LOG_PATH -or $env:TF_LOG_PROVIDER -or $env:TF_LOG_CORE -or
    $env:RUNNER_DEBUG -or $DebugPreference -ne 'SilentlyContinue' -or $VerbosePreference -ne 'SilentlyContinue') {
    throw 'Start without a shared CLI directory, verbose output or debug logging.'
}

# https://docs.github.com/en/actions/reference/security/oidc#immutable-subject-claims
$spec = Get-Content -Raw -LiteralPath $Manifest | ConvertFrom-Json -AsHashtable
foreach ($key in 'tenantId','subscriptionId','clientId','principalId') {
    if ($spec[$key] -isnot [string] -or $spec[$key] -notmatch '\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z' -or
        [guid]$spec[$key] -eq [guid]::Empty) { throw "Invalid manifest field $key." }
}
if ($spec.clientId -eq $spec.principalId -or $spec.profile -cnotin 'Infra','Operate' -or
    $spec.labId -cnotmatch '\A[a-z][a-z0-9]{1,14}-[a-f0-9]{8}\z' -or
    $spec.resourceGroup -cne "rg-$($spec.labId)" -or $spec.identityName -cne "id-agent-$($spec.labId)" -or
    $spec.issuer -isnot [string] -or $spec.issuer -cne 'https://token.actions.githubusercontent.com' -or
    $spec.subject -isnot [string] -or
    $spec.subject -cnotmatch '\Arepo:([A-Za-z0-9-]+)(?:@([1-9][0-9]*))?/([A-Za-z0-9_.-]+)(?:@([1-9][0-9]*))?:environment:([A-Za-z0-9_.-]+)\z') {
    throw 'Expected an exact GitHub repository and environment subject.'
}
$repo = "$($Matches[1])/$($Matches[3])"
$ownerId = $Matches[2]
$repoId = $Matches[4]
$environment = $Matches[5]
if ([bool]$ownerId -ne [bool]$repoId -or $env:GITHUB_REPOSITORY -cne $repo -or
    ($repoId -and ($env:GITHUB_REPOSITORY_ID -ne $repoId -or $env:GITHUB_REPOSITORY_OWNER_ID -ne $ownerId))) {
    throw 'Repository identity differs from the approved environment.'
}

# Keep the bearer credential on GitHub's HTTPS endpoint, without redirects.
# https://docs.github.com/en/actions/reference/runners/self-hosted-runners
$audience = 'api://AzureADTokenExchange'
$endpoint = $null
if (!$env:ACTIONS_ID_TOKEN_REQUEST_TOKEN -or
    ![uri]::TryCreate($env:ACTIONS_ID_TOKEN_REQUEST_URL,[UriKind]::Absolute,[ref]$endpoint) -or $endpoint.Scheme -ne 'https' -or
    $endpoint.Host -notmatch '\A[a-z0-9.-]+\.actions\.githubusercontent\.com\z' -or !$endpoint.IsDefaultPort -or
    $endpoint.UserInfo -or $endpoint.Fragment -or [uri]::UnescapeDataString($endpoint.Query) -match '[?&]audience=') {
    throw 'Unexpected OIDC request endpoint or missing id-token permission.'
}
$separator = if ($endpoint.Query) { '&' } else { '?' }
$oidcUri = $endpoint.AbsoluteUri + $separator + 'audience=' + [uri]::EscapeDataString($audience)

$expected = @{
    iss=$spec.issuer; aud=$audience; sub=$spec.subject; repository=$repo; environment=$environment
    ref='refs/heads/main'; event_name='workflow_dispatch'; sha=$env:GITHUB_SHA; run_id=$env:GITHUB_RUN_ID
}
if ($repoId) { $expected.repository_id=$repoId; $expected.repository_owner_id=$ownerId }

function Get-AgentAssertion {
    # Early mismatch detection only. Microsoft Entra validates the JWT signature.
    # Azure access tokens are opaque and are never decoded by this script.
    try {
        $reply = Invoke-RestMethod -Uri $hpcAgentLogin.endpoint -Method Get -MaximumRedirection 0 -TimeoutSec 30 `
            -Headers @{Authorization="Bearer $env:ACTIONS_ID_TOKEN_REQUEST_TOKEN"} -Verbose:$false -Debug:$false
        $jwt = $reply.value
        if ($jwt -isnot [string] -or $jwt.Length -gt 32768 -or
            $jwt -cnotmatch '\A[a-zA-Z0-9_-]+\.([a-zA-Z0-9_-]+)\.[a-zA-Z0-9_-]+\z') { throw 'Malformed assertion.' }
        $b64 = $Matches[1].Replace('-','+').Replace('_','/')
        $b64 += '=' * ((4 - $b64.Length % 4) % 4)
        $claims = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b64)) | ConvertFrom-Json -AsHashtable
        $expected = $hpcAgentLogin.claims
        foreach ($k in $expected.Keys) {
            if ($claims[$k] -isnot [string] -or $claims[$k] -cne $expected[$k]) { throw 'Unexpected claim.' }
        }
        $now = [datetimeoffset]::UtcNow.ToUnixTimeSeconds()
        if ([long]$claims.iat -lt ($now-180) -or [long]$claims.iat -gt ($now+30) -or
            [long]$claims.nbf -gt ($now+30) -or [long]$claims.exp -le ($now+60)) { throw 'Stale assertion.' }
        return $jwt
    } catch { throw 'GitHub assertion unavailable, stale or outside the approved job.' }
}

# The CLI stores authentication data locally. Its argument vector also contains
# the short-lived assertion. Use a single-tenant disposable runner.
# https://learn.microsoft.com/cli/azure/reference-index#az-login
function Update-AgentLogin {
    $spec = $hpcAgentLogin.target
    if ($spec['edition'] -eq 'VisualStudio50') {
        if ($spec.profile -cne 'Infra' -or !$spec['expiresUtc'] -or
            [datetimeoffset]$spec.expiresUtc -le [datetimeoffset]::UtcNow) {
            throw 'VS50 deadline reached or missing. No new login or renewal.'
        }
    }
    $assertion = Get-AgentAssertion
    $PSNativeCommandUseErrorActionPreference = $false
    try {
        $result = & $hpcAgentLogin.cli login --service-principal --username $spec.clientId --tenant $spec.tenantId `
            --federated-token $assertion --only-show-errors --output json 2>$null
        if ($LASTEXITCODE) { throw 'Login failed.' }
        $accounts = @(($result -join "`n") | ConvertFrom-Json)
        if ($accounts.Count -ne 1 -or $accounts[0].id -ne $spec.subscriptionId) { throw 'Unexpected subscriptions.' }
        $result = & $hpcAgentLogin.cli account show --only-show-errors --output json 2>$null
        if ($LASTEXITCODE) { throw 'Account lookup failed.' }
        $account = ($result -join "`n") | ConvertFrom-Json
        if ($account.environmentName -cne 'AzureCloud' -or $account.id -ne $spec.subscriptionId -or
            $account.tenantId -ne $spec.tenantId -or $account.state -ne 'Enabled' -or
            $account.user.type -ne 'servicePrincipal' -or $account.user.name -ne $spec.clientId) {
            throw 'Unexpected CLI target.'
        }
        $hpcAgentLogin.refreshed = [datetime]::UtcNow
    } catch { throw 'Azure CLI federation or identity, cloud and subscription verification failed.' }
    finally { $assertion = $null }
}

function Invoke-AgentAz {
    # The original controller requests ARM and SQL tokens via az. Renew the
    # short-lived assertion on demand, also after a long non-Azure step.
    if ($args.Count -lt 2 -or $args[0] -ne 'account' -or $args[1] -ne 'get-access-token') {
        & $hpcAgentLogin.cli @args
        return
    }
    $PSNativeCommandUseErrorActionPreference = $false
    if ([datetime]::UtcNow -gt $hpcAgentLogin.refreshed.AddMinutes(25)) { Update-AgentLogin }
    $result = & $hpcAgentLogin.cli @args 2>$null
    if ($LASTEXITCODE) {
        # Only a read-only token request is retried, never a deployment command.
        Update-AgentLogin
        $result = & $hpcAgentLogin.cli @args 2>$null
        if ($LASTEXITCODE) { throw 'Azure access token unavailable after reauthentication.' }
    }
    return $result
}

# Use a private, new directory even if ~/.azure already exists. The provider
# gets its own fresh assertions directly from the GitHub request endpoint.
# https://registry.terraform.io/providers/hashicorp/azurerm/5.16.0/docs/guides/service_principal_oidc
$hpcAgentLogin = @{
    cli=(Get-Command az -CommandType Application -ErrorAction Stop)[0].Source
    refreshed=$null; target=$spec; endpoint=$oidcUri; claims=$expected
}
$settings = @{
    AZURE_CORE_COLLECT_TELEMETRY='no'; AZURE_EXTENSION_USE_DYNAMIC_INSTALL='no'
    ARM_CLIENT_ID=$spec.clientId; ARM_TENANT_ID=$spec.tenantId; ARM_SUBSCRIPTION_ID=$spec.subscriptionId
    ARM_USE_OIDC='true'; ARM_USE_CLI='false'; ARM_USE_MSI='false'; ARM_USE_AKS_WORKLOAD_IDENTITY='false'
    ARM_ENVIRONMENT='public'; ARM_RESOURCE_PROVIDER_REGISTRATIONS='none'
    # AzureRM v5 rejects the old switch even when its value is "false".
    # The administrator handles provider registration, region checks and VS50 preflight.
    # https://github.com/hashicorp/terraform-provider-azurerm/blob/v5.16.0/website/docs/guides/5.0-upgrade-guide.html.markdown#enhanced-validation
    ARM_SKIP_PROVIDER_REGISTRATION=$null; ARM_PROVIDER_ENHANCED_VALIDATION=$null
    ARM_PROVIDER_ENHANCED_VALIDATION_LOCATIONS='false'
    ARM_PROVIDER_ENHANCED_VALIDATION_RESOURCE_PROVIDERS='false'
    ARM_PROVIDER_ENHANCED_VALIDATION_PREFLIGHT_ENABLED='false'
    # Restrict the provider to the GitHub OIDC request pair validated above.
    ARM_CLIENT_ID_FILE_PATH=$null; ARM_ADO_PIPELINE_SERVICE_CONNECTION_ID=$null
    ARM_MSI_ENDPOINT=$null; ARM_MSI_API_VERSION=$null
    ARM_OIDC_AZURE_SERVICE_CONNECTION_ID=$null; SYSTEM_ACCESSTOKEN=$null; SYSTEM_OIDCREQUESTURI=$null
    ARM_CLIENT_SECRET=$null; ARM_CLIENT_SECRET_FILE_PATH=$null; ARM_CLIENT_CERTIFICATE=$null
    ARM_CLIENT_CERTIFICATE_PATH=$null; ARM_CLIENT_CERTIFICATE_PASSWORD=$null; ARM_OIDC_TOKEN=$null
    ARM_OIDC_TOKEN_FILE_PATH=$null; ARM_OIDC_REQUEST_URL=$null; ARM_OIDC_REQUEST_TOKEN=$null
    ARM_METADATA_HOST=$null; ARM_METADATA_HOSTNAME=$null; ARM_AUXILIARY_TENANT_IDS=$null
}
$settings.AZURE_CONFIG_DIR = [IO.Directory]::CreateTempSubdirectory('hpc-cli-').FullName
$saved = @{}
try {
    [IO.File]::SetUnixFileMode($settings.AZURE_CONFIG_DIR,[IO.UnixFileMode]'UserRead,UserWrite,UserExecute')
    foreach ($k in $settings.Keys) {
        $saved[$k] = [Environment]::GetEnvironmentVariable($k)
        if ($null -ne $settings[$k]) { [Environment]::SetEnvironmentVariable($k,$settings[$k]) }
        elseif ($null -ne $saved[$k]) { Remove-Item -LiteralPath "Env:$k" }
    }
    Update-AgentLogin
    Set-Alias -Name az -Value Invoke-AgentAz -Scope Local
    if ($Run) {
        # Do not shadow common path variables in the caller's script block.
        Remove-Variable -Scope Local -Name repo,spec,ownerId,repoId,environment,expected,endpoint,audience,oidcUri
        & $Run
    }
    else { Write-Host "Verified GitHub federation for $($spec.labId) in $($spec.subscriptionId)." }
} finally {
    foreach ($k in $saved.Keys) {
        if ($null -eq $saved[$k]) { Remove-Item -LiteralPath "Env:$k" -ErrorAction SilentlyContinue }
        else { [Environment]::SetEnvironmentVariable($k,$saved[$k]) }
    }
    [IO.Directory]::Delete($settings.AZURE_CONFIG_DIR,$true)
}
