#requires -Version 7.4
# Agent side. The read-only handoff is authoritative. Never load the operator
# journal or request Graph privileges. The sandbox only allows Entra and ARM.
. "$PSScriptRoot/../../../agent/access/Operator.Common.ps1"
. "$PSScriptRoot/../../../agent/access/Access.Model.ps1"

. "$PSScriptRoot/../AccessMode.ps1"

function Get-McmAccessIds($Record) {
    $auth = "/subscriptions/$($Record.subscriptionId)/resourceGroups/$($Record.resourceGroupName)/providers/Microsoft.Authorization"
    "$auth/roleAssignments/$($Record.grant)"
    "$auth/policyAssignments/mcm-$($Record.lease.Substring(0,8))"
}

function Assert-McmAgentManifest($Manifest) {
    $ids = @($Manifest.subscriptionId,$Manifest.tenantId,$Manifest.clientId,$Manifest.principalId,
        $Manifest.lease,$Manifest.grant)
    $deadline = Get-McmAccessDeadline $Manifest
    if (!$Manifest['manualCleanup'] -and !$Manifest['run10']) { $ids += $Manifest.timerGrant }
    foreach ($id in $ids) { Assert-AccessGuid $id }
    if ($Manifest.mediaSha256 -cnotmatch '\A[A-F0-9]{64}\z' -or
        ($Manifest.accessResourceIds -join ',') -cne ((Get-McmAccessIds $Manifest) -join ',')) {
        throw 'Unexpected media pin or access objects.'
    }
    $now = [datetimeoffset]::UtcNow.ToUnixTimeSeconds()
    if (($ids | Sort-Object -Unique).Count -ne $ids.Count -or $Manifest.profile -cne 'McmStandard24' -or
        $Manifest.authentication -cne 'LocalCertificate' -or $Manifest.location -cne 'swedencentral' -or
        $Manifest.runId -cnotmatch '\A[a-f0-9]{32}\z' -or $Manifest.certificateSha256 -cnotmatch '\A[A-F0-9]{64}\z' -or
        $Manifest.labId -cne "hpcmcm08-$($Manifest.lease.Substring(0,8))" -or
        $Manifest.resourceGroup -cne "rg-$($Manifest.labId)" -or $Manifest.resourceGroupName -cne $Manifest.resourceGroup -or
        [string]$Manifest.expiresUtc -cnotmatch '\A\d{10}\z' -or [string]$Manifest.expiresUnix -cnotmatch '\A\d{10}\z' -or
        [long]$Manifest.expiresUtc -le $now -or [long]$Manifest.expiresUnix -gt $now+(Get-McmLeaseLimit $Manifest) -or
        [long]$Manifest.expiresUtc -ne $deadline) {
        throw 'Invalid or expired hpc-mcm handoff.'
    }
}

# Read only the leased group and two designated negative targets. A network
# error, missing resource or unspecified denial cannot establish isolation.
function Invoke-McmBoundaryRead($Token,[string]$Id,[string]$Version,[switch]$Denied) {
    $request = @{
        Authentication='Bearer'; Token=$Token; Method='GET'
        Uri="https://management.azure.com$($Id)?api-version=$Version"
        MaximumRedirection=0; SkipHttpErrorCheck=$true; TimeoutSec=60; Verbose=$false; Debug=$false
    }
    try { $reply = Invoke-WebRequest @request }
    catch { throw 'Azure boundary probe interrupted.' }
    $text = $reply.Content
    if ($text -is [byte[]]) { $text = [Text.Encoding]::UTF8.GetString($text) }
    $body = $text | ConvertFrom-Json -AsHashtable
    if ($Denied) {
        if ($reply.StatusCode -ne 403 -or $body.error.code -cne 'AuthorizationFailed') {
            throw 'Expected an explicit authorization denial outside the lab.'
        }
        return
    }
    if ($reply.StatusCode -ne 200 -or $body.id -ine $Id) { throw 'Cannot read the exact lab group.' }
    $body
}

function Invoke-McmAgentCli([string[]]$Arguments) {
    $result = & /usr/bin/az @Arguments --only-show-errors
    if ($LASTEXITCODE) { throw 'Agent Azure CLI command failed.' }
    $result
}

function Assert-McmAgentBoundary($Manifest) {
    Assert-McmAgentManifest $Manifest
    if ($env:ARM_SUBSCRIPTION_ID -ne $Manifest.subscriptionId -or $env:ARM_TENANT_ID -ne $Manifest.tenantId -or
        $env:ARM_CLIENT_ID -ne $Manifest.clientId) { throw 'Unexpected ARM target.' }
    $raw = Invoke-McmAgentCli @('account','get-access-token','--resource','https://management.azure.com/',
        '--subscription',$Manifest.subscriptionId,'--query','accessToken','-o','tsv')
    if (!$raw) { throw 'ARM token unavailable.' }
    $bearer = ConvertTo-SecureString $raw -AsPlainText -Force
    $raw = $null
    try {
        $base = "/subscriptions/$($Manifest.subscriptionId)/resourceGroups"
        if ($Manifest['manualCleanup'] -or $Manifest['run10']) {
            $probe = "$base/rg-hpc-test-probe"
            Invoke-McmBoundaryRead $bearer $probe '2022-09-01' -Denied
            Invoke-McmBoundaryRead $bearer "$probe/resources" '2021-04-01' -Denied
        } else {
            $suffix = $Manifest.lease.Substring(0,8)
            $control = "$base/rg-hpcmcmctl08-$suffix"
            Invoke-McmBoundaryRead $bearer $control '2022-09-01' -Denied
            Invoke-McmBoundaryRead $bearer "$control/providers/Microsoft.Logic/workflows/hpc-expire-$suffix" '2019-05-01' -Denied
        }
        $group = Invoke-McmBoundaryRead $bearer "$base/$($Manifest.resourceGroup)" '2022-09-01'
        if ($group.location -cne 'swedencentral' -or $group.properties.provisioningState -ne 'Succeeded' -or
            $group.tags.purpose -cne 'McmStandard24' -or $group.tags.hpcLab -cne $Manifest.labId -or
            $group.tags.hpcLease -cne $Manifest.lease -or !(Test-McmGroupMode $Manifest $group.tags) -or
            $group.tags.hpcExpiry -cne [string]$Manifest.expiresUnix) { throw 'Lab marker drift.' }
    } finally { $bearer.Dispose() }
}

# https://learn.microsoft.com/cli/azure/authenticate-azure-cli-service-principal
function Connect-McmAgent($Manifest,$Paths) {
    Assert-McmAgentManifest $Manifest
    if (!$IsLinux -or $env:AZURE_CONFIG_DIR -cne $Paths.Auth -or $env:TMPDIR -cne $Paths.Scratch -or
        $env:TF_LOG -or $env:TF_LOG_PATH -or $env:AZURE_CORE_LOG_LEVEL -eq 'debug' -or
        $DebugPreference -ne 'SilentlyContinue' -or $env:ARM_CLIENT_SECRET -or $env:ARM_OIDC_TOKEN -or
        $env:ARM_CLIENT_CERTIFICATE_PATH -or $env:ARM_CLIENT_CERTIFICATE) { throw 'Start the dedicated hpc-mcm launcher without credentials or tracing.' }
    foreach ($item in $Paths.Auth,$Paths.Handoff,$Paths.Certificate) {
        $null = Get-OperatorPath $item -OutsideGit
        Assert-OperatorPrivate $item
    }
    $cert = [Security.Cryptography.X509Certificates.X509Certificate2]::CreateFromPemFile($Paths.Certificate)
    try {
        if (!$cert.HasPrivateKey -or $cert.GetCertHashString('SHA256') -cne $Manifest.certificateSha256 -or
            $cert.NotBefore -gt (Get-Date) -or ([datetimeoffset]$cert.NotAfter).ToUnixTimeSeconds() -ne $Manifest.expiresUtc) {
            throw 'Wrong agent certificate.'
        }
    } finally { $cert.Dispose() }
    # Re-authenticate each entry to avoid continuing from an old cached token alone.
    if ((Get-FileHash -LiteralPath $Paths.Media).Hash -cne $Manifest.mediaSha256) { throw 'Media handoff drift.' }
    $null = Invoke-McmAgentCli @('login','--service-principal','--username',$Manifest.clientId,'--tenant',
        $Manifest.tenantId,'--certificate',$Paths.Certificate,'--output','none')
    $null = Invoke-McmAgentCli @('account','set','--subscription',$Manifest.subscriptionId)
    $rawAccount = Invoke-McmAgentCli @('account','show','--output','json')
    $account = ($rawAccount -join "`n") | ConvertFrom-Json
    if ($account.environmentName -cne 'AzureCloud' -or $account.id -ne $Manifest.subscriptionId -or
        $account.tenantId -ne $Manifest.tenantId -or $account.user.type -ne 'servicePrincipal' -or
        $account.user.name -ne $Manifest.clientId -or $account.state -ne 'Enabled') { throw 'Unexpected agent login.' }
    $env:ARM_SUBSCRIPTION_ID = $Manifest.subscriptionId
    $env:ARM_TENANT_ID = $Manifest.tenantId
    $env:ARM_CLIENT_ID = $Manifest.clientId
    $env:ARM_USE_CLI = 'false'
    $env:ARM_USE_MSI = 'false'
    $env:ARM_USE_OIDC = 'false'
    Assert-McmAgentBoundary $Manifest
}
