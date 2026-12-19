#requires -Version 7.4
<#
.SYNOPSIS
    Create an empty Azure lab group and give local Codex a certificate-backed Reader identity.
.DESCRIPTION
    Run from a regular WSL PowerShell terminal with the intended subscription selected in
    the operator's Azure CLI. Configure the hpc-azure profile with Initialize-LocalCodexSandbox.ps1.
    The operator needs permission to create the group, register an Entra application and
    service principal, and assign Reader at the group. The sandbox uses its own CLI cache.
    Rerun with the same arguments to finish an interrupted setup. Keep the operator record
    until access is revoked. The certificate expires after seven days.
.EXAMPLE
    ./agent/examples/Initialize-LocalAzureReader.ps1 -SubscriptionId (az account show --query id -o tsv) -ResourceGroupName rg-hpc-codex-reader -WhatIf
.EXAMPLE
    ./agent/examples/Initialize-LocalAzureReader.ps1 -SubscriptionId (az account show --query id -o tsv) -ResourceGroupName rg-hpc-codex-reader
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][guid]$SubscriptionId,
    [Parameter(Mandatory)][ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9_.()-]{0,89}(?<!\.)\z')][string]$ResourceGroupName,
    [ValidatePattern('\A[a-z][a-z0-9]+\z')][string]$Location = 'westeurope',
    [string]$AgentConfigDirectory = (Join-Path $HOME '.local/state/hpc-azure-agent-az')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
if (!$IsLinux) { throw 'Run this script in the regular WSL terminal where Codex is installed.' }
if ($SubscriptionId -eq [guid]::Empty) { throw 'Supply the intended Azure subscription ID.' }

. "$PSScriptRoot/../access/Access.Model.ps1"
. "$PSScriptRoot/../access/Operator.Common.ps1"

function Resolve-ReaderOperatorCache {
    param([string]$Path, [string]$BaseDirectory, [int]$LinkDepth = 0)

    if ($LinkDepth -ge 64) { throw 'Too many links in the operator Azure CLI cache path.' }
    if ($IsWindows) { $Path = [IO.Path]::GetFullPath($Path, $BaseDirectory) }
    $root = [IO.Path]::GetPathRoot($Path)
    $directory = if ($root) { $root } else { $BaseDirectory }
    $separators = [char[]]@([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)

    # Resolve links in parent directories as well as a link at the cache itself.
    foreach ($component in $Path.Substring($root.Length).Split($separators, [StringSplitOptions]::RemoveEmptyEntries)) {
        $entry = [IO.DirectoryInfo]::new([IO.Path]::Combine($directory, $component))
        if (!$entry.Exists) { throw "Cannot find operator Azure CLI cache directory '$($entry.FullName)'." }
        $target = $entry.LinkTarget
        $directory = if ($target) {
            Resolve-ReaderOperatorCache -Path $target -BaseDirectory $directory -LinkDepth ($LinkDepth + 1)
        } else {
            $entry.FullName
        }
    }
    return $directory
}

$repo = Get-OperatorPath "$PSScriptRoot/../.."
$azureCli = (Get-Command az -CommandType Application)[0].Source
$codexCli = (Get-Command codex -CommandType Application)[0].Source
$agentDirectory = Get-OperatorPath $AgentConfigDirectory -OutsideGit
Assert-OperatorPrivate $agentDirectory
$operatorCache = if ($env:AZURE_CONFIG_DIR) { $env:AZURE_CONFIG_DIR } else { Join-Path $HOME '.azure' }
$operatorCache = Resolve-ReaderOperatorCache -Path ([IO.Path]::Combine($PWD.ProviderPath, $operatorCache)) -BaseDirectory $PWD.ProviderPath
$operatorCache = Get-OperatorPath $operatorCache
if ("$agentDirectory/".StartsWith("$operatorCache/", 'Ordinal') -or
    "$operatorCache/".StartsWith("$agentDirectory/", 'Ordinal')) {
    throw 'The operator and agent Azure CLI cache directories must be separate.'
}
$scope = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName"

function Invoke-ReaderAz {
    param([string[]]$Arguments, [switch]$Sandbox)

    $cliArguments = $Arguments + @('--only-show-errors', '--output', 'json')
    $result = if ($Sandbox) {
        & $codexCli sandbox -C $repo -P hpc-azure -- $azureCli @cliArguments
    } else {
        & $azureCli @cliArguments
    }
    ($result -join "`n") | ConvertFrom-Json -AsHashtable
}

# Verify the operator session and the sandbox's distinct cache before writing to Azure.
$operator = Invoke-ReaderAz @('account', 'show')
if ($operator.environmentName -cne 'AzureCloud' -or $operator.user.type -ne 'user' -or
    $operator.id -ne "$SubscriptionId" -or $operator.state -ne 'Enabled') {
    throw 'Select the intended enabled Azure Public subscription in the operator terminal first.'
}
Assert-AccessGuid $operator.tenantId
$sandboxDirectory = & $codexCli sandbox -C $repo -P hpc-azure -- /usr/bin/printenv AZURE_CONFIG_DIR
if ($sandboxDirectory -cne $agentDirectory) { throw 'The hpc-azure profile must use the dedicated Azure CLI cache.' }
if (!$PSCmdlet.ShouldProcess($scope, 'Create or resume the local Codex Reader setup')) { return }

# Store the setup record outside the agent cache. Lock setup across local runs.
$recordDirectory = Join-Path (Split-Path -Parent $agentDirectory) 'hpc-azure-reader-operator'
if (!(Test-Path -LiteralPath $recordDirectory)) {
    $null = [IO.Directory]::CreateDirectory($recordDirectory, [IO.UnixFileMode]'UserRead,UserWrite,UserExecute')
}
Assert-OperatorPrivate $recordDirectory
$recordPath = Join-Path $recordDirectory "$SubscriptionId-$($ResourceGroupName.ToLowerInvariant()).json"
$lockPath = Join-Path $recordDirectory 'setup.lock'
if (Test-Path -LiteralPath $lockPath) { $null = Get-OperatorPath $lockPath }
$lock = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
try {
    $groupExists = Invoke-ReaderAz @('group', 'exists', '--subscription', "$SubscriptionId", '--name', $ResourceGroupName)
    if (Test-Path -LiteralPath $recordPath) {
        $record = Read-OperatorJson $recordPath
        if ($record.scope -ne $scope -or $record.location -ne $Location -or $record.tenantId -ne $operator.tenantId) {
            throw 'The subscription, tenant, group or region differs from the saved setup.'
        }
    } else {
        if ($groupExists) { throw 'Choose a new group name. The existing group has no matching setup record.' }
        $record = @{
            scope = $scope
            location = $Location
            tenantId = $operator.tenantId
            setupId = [guid]::NewGuid().ToString()
            appId = ''
            expiresUtc = [datetimeoffset]::UtcNow.AddDays(7).ToString('o')
        }
        Write-AccessJson $recordPath $record
    }

    Assert-AccessGuid $record.setupId
    if ($record.appId) { Assert-AccessGuid $record.appId }
    $expiry = [datetimeoffset]$record.expiresUtc
    if ($expiry -le [datetimeoffset]::UtcNow) { throw "The recorded certificate has expired. Review the setup at $recordPath." }
    $agentAccounts = @(Invoke-ReaderAz @('account', 'list') -Sandbox)
    if ($agentAccounts | Where-Object { !$record.appId -or $_.tenantId -ne $record.tenantId -or
        $_.user.type -ne 'servicePrincipal' -or $_.user.name -ne $record.appId }) {
        throw 'The sandbox CLI cache contains another identity. Sign it out from the hpc-azure profile before setup.'
    }

    # Create the empty group once. On retry, require the original group marker.
    $groupArguments = @('--subscription', "$SubscriptionId", '--name', $ResourceGroupName)
    if ($groupExists) {
        $group = Invoke-ReaderAz (@('group', 'show') + $groupArguments)
    } else {
        if ($record.appId) { throw 'The group was removed after provisioning. Review the existing service principal.' }
        $group = Invoke-ReaderAz (@('group', 'create', '--location', $Location, '--tags',
                "hpcCodexReader=$($record.setupId)") + $groupArguments)
    }
    if ($group.id -ne $scope -or $group.location -ne $Location -or
        $group['tags']?['hpcCodexReader'] -cne $record.setupId) {
        throw 'The resource group does not match the saved setup.'
    }

    # Keep one private PEM in the agent cache. Upload only the public certificate.
    $pemPath = Join-Path $agentDirectory "reader-$($record.setupId).pem"
    if (!(Test-Path -LiteralPath $pemPath)) {
        if ($record.appId) { throw 'The registered service principal certificate is missing from the agent cache.' }
        $key = [Security.Cryptography.RSA]::Create(2048)
        try {
            $request = [Security.Cryptography.X509Certificates.CertificateRequest]::new(
                'CN=hpc-azure-reader', $key, [Security.Cryptography.HashAlgorithmName]::SHA256,
                [Security.Cryptography.RSASignaturePadding]::Pkcs1)
            $certificate = $request.CreateSelfSigned([datetimeoffset]::UtcNow.AddMinutes(-5), $expiry)
            try {
                $temporaryPem = "$pemPath.$([guid]::NewGuid()).tmp"
                try {
                    [IO.File]::WriteAllText($temporaryPem, $key.ExportPkcs8PrivateKeyPem() + "`n" + $certificate.ExportCertificatePem() + "`n")
                    [IO.File]::SetUnixFileMode($temporaryPem, [IO.UnixFileMode]'UserRead,UserWrite')
                    [IO.File]::Move($temporaryPem, $pemPath)
                } finally {
                    [IO.File]::Delete($temporaryPem)
                }
            } finally { $certificate.Dispose() }
        } finally { $key.Dispose() }
    }
    $null = Get-OperatorPath $pemPath -OutsideGit
    if (([int][IO.File]::GetUnixFileMode($pemPath) -band 63) -ne 0) { throw 'Restrict the Reader PEM to its owner (0600).' }

    if (!$record.appId) {
        $certificate = [Security.Cryptography.X509Certificates.X509Certificate2]::CreateFromPemFile($pemPath)
        try { $publicCertificate = [Convert]::ToBase64String($certificate.RawData) }
        finally { $certificate.Dispose() }

        # The recorded name supports retries. This Entra command uses the validated
        # operator's tenant, and the full ARM scope pins the Reader role to the group.
        $identity = Invoke-ReaderAz @('ad', 'sp', 'create-for-rbac',
            '--name', "hpc-codex-reader-$($record.setupId)", '--create-password', 'false', '--cert', $publicCertificate,
            '--role', 'Reader', '--scopes', $scope, '--query', '{appId:appId,tenant:tenant}')
        Assert-AccessGuid $identity.appId
        if ($identity.tenant -ne $record.tenantId) { throw 'The service principal was created in an unexpected tenant.' }
        $record.appId = $identity.appId
        Write-AccessJson $recordPath $record
    }

    # Sign in through Codex. The operator's Azure CLI cache stays outside this process.
    $null = Invoke-ReaderAz @('login', '--service-principal', '--username', $record.appId,
        '--tenant', $record.tenantId, '--certificate', $pemPath) -Sandbox
    $null = Invoke-ReaderAz @('account', 'set', '--subscription', "$SubscriptionId") -Sandbox
    $agent = Invoke-ReaderAz @('account', 'show') -Sandbox
    if ($agent.id -ne "$SubscriptionId" -or $agent.tenantId -ne $record.tenantId -or
        $agent.environmentName -cne 'AzureCloud' -or $agent.user.type -ne 'servicePrincipal' -or
        $agent.user.name -ne $record.appId) {
        throw 'The sandbox did not select the expected Reader service principal and subscription.'
    }
    $visibleGroup = Invoke-ReaderAz (@('group', 'show') + $groupArguments) -Sandbox
    if ($visibleGroup.id -ne $scope) { throw 'The sandbox could not verify the intended group.' }
    $operatorAfter = Invoke-ReaderAz @('account', 'show')
    if ($operatorAfter.id -ne $operator.id -or $operatorAfter.tenantId -ne $operator.tenantId -or
        $operatorAfter.user.type -ne $operator.user.type -or $operatorAfter.user.name -ne $operator.user.name) {
        throw 'The operator account changed during setup.'
    }

    [pscustomobject]@{
        SubscriptionId = $SubscriptionId
        ResourceGroup = $visibleGroup.name
        Location = $visibleGroup.location
        ApplicationId = $record.appId
        Role = 'Reader'
        CertificateExpiresUtc = $expiry.UtcDateTime
        OperatorRecord = $recordPath
    }
} catch {
    Write-Warning "Setup did not finish. Inspect $recordPath and rerun with the same arguments after resolving the error. A new Azure role assignment can take several minutes to propagate."
    throw
} finally {
    $lock.Dispose()
}
