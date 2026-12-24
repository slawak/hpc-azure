#requires -Version 7.4
<#
.SYNOPSIS
    Prepare or decommission one disposable Azure Infra lab for local Codex.
.DESCRIPTION
    Run in the operator terminal using a trusted checkout and the operator's Azure
    CLI login. The agent's copy of this script has no access to the operator record.
    Stop the agent before modifying or removing its Azure handoff.
.PARAMETER LifetimeMinutes
    Certificate lifetime from Granting in minutes (60 to 480, default 360).
    Reuse the original lifetime when resuming Prepare.
.PARAMETER ResourceGroupName
    Exact deployment group to create during Prepare. Omit for a generated name.
    The authorization probe uses the separate, existing BoundaryResourceGroup.
.PARAMETER Client09
    Prepare a fresh Run 09 with CA01 and the additional submit-only VM CL01.
.PARAMETER ClientVmSize
    Pin CL01 to one SKU for this lease. Only valid with Prepare -Client09.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][ValidateSet('Prepare','Audit','Revoke','Cleanup')]
    [string]$Action,
    [Parameter(Mandatory)][guid]$SubscriptionId,
    [Parameter(Mandatory)][guid]$TenantId,
    [ValidatePattern('\A[a-z][a-z0-9]{1,14}\z')][string]$Prefix = 'hpcwsl',
    [ValidatePattern('\A[a-z][a-z0-9]{2,28}\z')][string]$Location = 'swedencentral',
    [ValidatePattern('\AStandard_[A-Za-z0-9_]{2,48}\z')][string]$VmSize = 'Standard_D4s_v5',
    [switch]$Client09,
    [ValidateSet('Standard_D2as_v7','Standard_D2s_v5','Standard_D4s_v5', IgnoreCase=$false)]
    [string]$ClientVmSize = 'Standard_D2as_v7',
    [ValidateRange(60,480)][int]$LifetimeMinutes = 360,
    [ValidatePattern('\Arg-[a-z0-9][a-z0-9-]{0,86}\z')][string]$ResourceGroupName,
    [ValidatePattern('\A[a-z0-9][a-z0-9-]{0,89}\z')][string]$BoundaryResourceGroup = 'rg-hpc-test',
    [string]$ConfirmLab,
    [switch]$AcceptHpcLicense
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
. "$PSScriptRoot/../access/Operator.Common.ps1"
. "$PSScriptRoot/../access/LocalHpc.Common.ps1"
. "$PSScriptRoot/../access/Access.Model.ps1"
. "$PSScriptRoot/../access/Access.Arm.ps1"
. "$PSScriptRoot/../access/Access.Lifecycle.ps1"

if (!$IsLinux) { throw 'Use the regular WSL operator terminal.' }
Assert-AccessGuid "$SubscriptionId"
Assert-AccessGuid "$TenantId"
if (($Action -eq 'Prepare') -ne [bool]$AcceptHpcLicense) {
    throw 'Use -AcceptHpcLicense with Prepare after reviewing the HPC Pack terms for the unattended lab.'
}
if ($Action -ne 'Prepare' -and $PSBoundParameters.ContainsKey('ResourceGroupName')) {
    throw 'ResourceGroupName is only used with Prepare. Other actions use the group from the operator record.'
}
if (($Action -ne 'Prepare' -and $Client09) -or (!$Client09 -and $PSBoundParameters.ContainsKey('ClientVmSize'))) {
    throw 'Select the client only with Prepare -Client09 [-ClientVmSize ...].'
}
$local = Get-LocalHpcPaths
$null = Get-OperatorPath $local.Operator -OutsideGit
Assert-OperatorPrivate $local.Operator
if ($Action -in 'Prepare','Audit') {
    foreach ($directory in $local.Handoff, $local.Auth, $local.Work) {
        $null = Get-OperatorPath $directory -OutsideGit
        Assert-OperatorPrivate $directory
    }
}

function Invoke-SetupAz([string[]]$Arguments) {
    $raw = & $script:AdminCli @Arguments --only-show-errors --output json
    if ($raw) { return ($raw -join "`n") | ConvertFrom-Json -AsHashtable }
}

function Save-LocalControl {
    Write-LocalHpcFile $local.Control ($record | ConvertTo-Json -Depth 20)
}

function Get-LocalAgentManifest {
    $manifest = [ordered]@{
        authentication=$record.authentication; profile=$record.profile; labId=$record.labId; prefix=$record.prefix
        tenantId=$record.tenantId; subscriptionId=$record.subscriptionId; location=$record.location; vmSizes=@($record.vmSizes)
        clientId=$record.clientId; principalId=$record.principalId; resourceGroup=$deploymentGroup
        boundaryResourceGroup=$record.boundaryResourceGroup; hpcLicenseAccepted=$record.hpcLicenseAccepted
        accessResourceIds=@($azure.Guard, $azure.Assignments.Group.id)
        sqlServer="sql-$($record.labId)"; identityName="id-agent-$($record.labId)"
        caNode='CA01'; localExpiresUtc=$record.expiresUtc; localLease=$record.lease
    }
    if (Test-Client09 $record) { $manifest.clientVmSize = $record.clientVmSize }
    return $manifest
}

function Find-LocalApplication {
    # The generated name is only for recovering an app created before its IDs were saved.
    # Azure CLI resolves an id filter as a single-object GET, which fails for a
    # deleted application. An appId filter returns an empty list on revocation retries.
    $filter = if ($record.applicationId) { "appId eq '$($record.clientId)'" }
              else { "displayName eq '$applicationName'" }
    $apps = @(Invoke-SetupAz @('ad','app','list','--filter',$filter))
    if ($apps.Count -gt 1) { throw 'The application lookup is ambiguous.' }
    if (!$apps.Count) { return }
    $app = $apps[0]
    Assert-AccessGuid $app.id
    Assert-AccessGuid $app.appId
    if ($record.applicationId -and ($app.id -ne $record.applicationId -or $app.appId -ne $record.clientId)) {
        throw 'Entra application differs from the control record.'
    }
    if (($Action -ne 'Revoke' -or !$record.applicationId) -and
        ($app.displayName -cne $applicationName -or $app.signInAudience -cne 'AzureADMyOrg')) {
        throw 'Entra application differs from the control record.'
    }
    return $app
}

function Find-LocalPrincipal([string]$ClientId) {
    Assert-AccessGuid $ClientId
    $entries = @(Invoke-SetupAz @('ad','sp','list','--filter',"appId eq '$ClientId'"))
    if ($entries.Count -gt 1) { throw 'The recorded service principal is ambiguous.' }
    if (!$entries.Count) { return }
    $identity = $entries[0]
    Assert-AccessGuid $identity.id
    if ($identity.appId -ne $ClientId -or $identity.appOwnerOrganizationId -ne $record.tenantId -or
        $identity.servicePrincipalType -cne 'Application' -or ($record.principalId -and $identity.id -ne $record.principalId)) {
        throw 'Entra service principal differs from the control record.'
    }
    return $identity
}

function New-LocalCertificate([string]$Pem, [datetimeoffset]$Expiry) {
    $key = [Security.Cryptography.RSA]::Create(2048)
    try {
        $request = [Security.Cryptography.X509Certificates.CertificateRequest]::new(
            "CN=$($record.labId)", $key, [Security.Cryptography.HashAlgorithmName]::SHA256,
            [Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $cert = $request.CreateSelfSigned([datetimeoffset]::UtcNow.AddMinutes(-5), $Expiry)
        try { Write-LocalHpcFile $Pem ($key.ExportPkcs8PrivateKeyPem() + "`n" + $cert.ExportCertificatePem() + "`n") }
        finally { $cert.Dispose() }
    } finally { $key.Dispose() }
}

function Confirm-LocalCertificate([string]$Pem, [switch]$Publish) {
    $uri = "https://graph.microsoft.com/v1.0/applications/$($record.applicationId)"
    $read = $uri + '?$select=id,appId,keyCredentials,passwordCredentials'
    $cert = [Security.Cryptography.X509Certificates.X509Certificate2]::CreateFromPemFile((Get-OperatorPath $Pem))
    try {
        $now = [datetimeoffset]::UtcNow
        $expires = [datetimeoffset]$cert.NotAfter
        if (!$cert.HasPrivateKey -or [datetimeoffset]$cert.NotBefore -gt $now -or $expires -le $now -or
            $expires -ne [datetimeoffset]$record.expiresUtc) {
            throw 'The local certificate is invalid or does not match the recorded access window.'
        }
        $publicCertificate = [Convert]::ToBase64String($cert.RawData)
        $credentials = Invoke-SetupAz @('rest','--method','get','--url',$read)
        if ($credentials.id -ne $record.applicationId -or $credentials.appId -ne $record.clientId -or
            $credentials.passwordCredentials.Count -or $credentials.keyCredentials.Count -gt 1) {
            throw 'Unexpected application credentials.'
        }
        if ($Publish -and !$credentials.keyCredentials.Count) {
            $body = @{keyCredentials=@(@{
                type='AsymmetricX509Cert'; usage='Verify'; displayName=$cert.Subject
                startDateTime=$cert.NotBefore.ToUniversalTime().ToString('o')
                endDateTime=$cert.NotAfter.ToUniversalTime().ToString('o')
                key=$publicCertificate
            })} | ConvertTo-Json -Depth 6 -Compress
            $null = Invoke-SetupAz @('rest','--method','patch','--url',$uri,'--body',$body)
            $credentials = Invoke-SetupAz @('rest','--method','get','--url',$read)
        }
        # A single-object GET with $select=keyCredentials returns the public
        # certificate. Graph can render customKeyIdentifier as a hex thumbprint.
        if ($credentials.id -ne $record.applicationId -or $credentials.appId -ne $record.clientId -or
            $credentials.keyCredentials.Count -ne 1 -or $credentials.passwordCredentials.Count -or
            $credentials.keyCredentials[0]['type'] -cne 'AsymmetricX509Cert' -or
            $credentials.keyCredentials[0]['usage'] -cne 'Verify' -or
            $credentials.keyCredentials[0]['key'] -cne $publicCertificate -or
            [datetimeoffset]$credentials.keyCredentials[0]['startDateTime'] -ne [datetimeoffset]$cert.NotBefore -or
            [datetimeoffset]$credentials.keyCredentials[0]['endDateTime'] -ne $expires) {
            throw 'Entra certificate readback differed from the local certificate. Review propagation and retry.'
        }
    } finally { $cert.Dispose() }
}

function Remove-LocalLabFiles {
    foreach ($file in $local.Manifest, $agentPem, $operatorPem) {
        try {
            $null = Get-OperatorPath $file -OutsideGit
            Assert-OperatorPrivate (Split-Path -Parent $file)
            [IO.File]::Delete($file)
        } catch [System.Management.Automation.ItemNotFoundException] {
            # A missing file or directory needs no cleanup.
        } catch {
            Write-Warning "Azure access was revoked. Could not remove '$file'. Check the path and permissions, then retry Revoke."
        }
    }
}

$lock = Enter-LocalHpcLock $local.Operator
try {
    $hasRecord = Test-Path -LiteralPath $local.Control
    if ($hasRecord) {
        $record = Read-OperatorJson $local.Control
        if ($record.authentication -cne 'LocalCertificate' -or $record.profile -cne 'Infra' -or
            $record.subscriptionId -ne "$SubscriptionId" -or $record.tenantId -ne "$TenantId") {
            throw 'The operator record belongs to a different tenant, subscription or workflow.'
        }
        # Structural validation only. The local workflow has its own trust and phases.
        Assert-AccessPlan $record -ForRevocation
        if ($record.applicationId) { Assert-AccessGuid $record.applicationId; Assert-AccessGuid $record.clientId }
        if ($Action -eq 'Prepare') {
            if ($record.phase -notin 'Preparing','Granting','Active' -or $record.prefix -cne $Prefix -or
                (Test-Client09 $record) -ne [bool]$Client09 -or ($Client09 -and $record.clientVmSize -cne $ClientVmSize) -or
                $record.location -cne $Location -or $record.vmSizes[0] -cne $VmSize -or $record.lifetimeMinutes -ne $LifetimeMinutes -or
                $record['boundaryResourceGroup'] -cne $BoundaryResourceGroup -or $record['hpcLicenseAccepted'] -ne $true -or
                ($ResourceGroupName -and $ResourceGroupName -cne (Get-AccessResourceGroupName $record))) {
                throw 'Use the original setup parameters, or finish teardown and archive the previous run.'
            }
        } elseif ($ConfirmLab -cne $record.labId) { throw "Supply -ConfirmLab $($record.labId)." }
    } elseif ($Action -eq 'Prepare') {
        if ((Test-Path -LiteralPath $local.Runtime) -or (Test-Path -LiteralPath $local.Manifest)) {
            throw 'A local runtime or handoff exists without its operator record. Reconcile the previous setup first.'
        }
        if (Get-ChildItem -LiteralPath $local.Auth -Force) {
            throw 'The agent CLI cache is nonempty and has no operator record. Review and archive the cache before preparing a fresh lab.'
        }
        $record = @{
            format=1; profile='Infra'; authentication='LocalCertificate'; phase='Preparing'
            subscriptionId="$SubscriptionId"; tenantId="$TenantId"; prefix=$Prefix; location=$Location
            labId="$Prefix-$([guid]::NewGuid().ToString('N').Substring(0,8))"
            vmSizes=@($VmSize); lifetimeMinutes=$LifetimeMinutes; expiresUtc=''
            boundaryResourceGroup=$BoundaryResourceGroup; hpcLicenseAccepted=$true
            lease=[guid]::NewGuid().ToString(); role=[guid]::NewGuid().ToString()
            grants=@{Group=[guid]::NewGuid().ToString()}; hashes=@{}
            applicationId=''; clientId=''; principalId=''
        }
        if ($Client09) {
            $record.caNode = 'CA01'
            $record.clientVmSize = $ClientVmSize
            if ($ClientVmSize -cne $VmSize) { $record.vmSizes += $ClientVmSize }
        }
        if ($ResourceGroupName) { $record.resourceGroup = $ResourceGroupName }
        $record.hashes = Get-DefinitionHashes $record
    } else { throw 'No local lab operator record. Start with Prepare.' }

    $azure = Get-AccessPaths $record
    $deploymentGroup = Get-AccessResourceGroupName $record
    $applicationName = "hpc-wsl-$($record.lease)"
    $operatorPem = Join-Path $local.Operator 'certificate.pem'
    $agentPem = Join-Path $local.Auth 'certificate.pem'
    if ($Action -in 'Prepare','Audit') {
        $null = Test-Client09 $record
        $probeGroup = $record['boundaryResourceGroup']
        if ($probeGroup -cnotmatch '\A[a-z0-9][a-z0-9-]{0,89}\z' -or $probeGroup -eq $deploymentGroup) {
            throw 'Supply a distinct existing group for the read-only authorization probe.'
        }
    }
    if (!$PSCmdlet.ShouldProcess("$deploymentGroup for $($record.labId) in $SubscriptionId", $Action)) { return }

    Connect-BootstrapAccount $record
    if ($Action -in 'Prepare','Audit') {
        $probeId = "$($azure.Subscription)/resourceGroups/$probeGroup"
        $probe = Invoke-AdminArm GET $probeId '2022-09-01'
        if ($probe.id -ne $probeId) { throw 'The boundary probe group differs from the requested group.' }
    }
    if ($Action -eq 'Prepare') {
        $definitionHashes = Get-DefinitionHashes $record
        Assert-MatchingObject $definitionHashes $record.hashes 'reviewed Infra definitions'
        if ($record.expiresUtc -and [datetimeoffset]$record.expiresUtc -le [datetimeoffset]::UtcNow) {
            throw 'The access window expired. Revoke and clean up this lab.'
        }
        if (!$hasRecord) { Save-LocalControl }
        Assert-AdminProviders $record $azure
        Assert-TargetBoundary $record $azure -Create:($record.phase -eq 'Preparing')
        if ($record.phase -eq 'Preparing') { Assert-TargetBoundary $record $azure -Empty }

        $app = Find-LocalApplication
        if (!$app -and !$record.applicationId) {
            $app = Invoke-SetupAz @('ad','app','create','--display-name',$applicationName,'--sign-in-audience','AzureADMyOrg')
        }
        if (!$app) { throw 'The recorded application is unavailable.' }
        Assert-AccessGuid $app.id
        Assert-AccessGuid $app.appId
        $record.applicationId = $app.id
        $record.clientId = $app.appId
        Save-LocalControl
        $identity = Find-LocalPrincipal $record.clientId
        if (!$identity -and !$record.principalId) {
            $identity = Invoke-SetupAz @('ad','sp','create','--id',$record.clientId)
        }
        if (!$identity -or $identity.appId -ne $record.clientId -or $identity.appOwnerOrganizationId -ne $record.tenantId) {
            throw 'The recorded service principal is unavailable or foreign.'
        }
        Assert-AccessGuid $identity.id
        $record.principalId = $identity.id
        Save-LocalControl

        Assert-RoleBinding $record $azure -Create:($record.phase -eq 'Preparing')
        Assert-GuardBinding $record $azure -Create:($record.phase -eq 'Preparing')
        $assignment = $azure.Assignments.Group
        if ($record.phase -eq 'Preparing') {
            Assert-ExistingAssignments $record $azure
            Test-GuardDeny $record $azure
            $record.phase = 'Granting'
            $record.expiresUtc = [datetimeoffset]::UtcNow.AddMinutes($LifetimeMinutes).ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
            Save-LocalControl
        }
        if ($record.phase -eq 'Granting' -and !(Invoke-AdminArm GET $assignment.id '2022-04-01' -Optional)) {
            $null = Invoke-AdminArm PUT $assignment.id '2022-04-01' @{properties=@{
                principalId=$record.principalId; principalType='ServicePrincipal'; roleDefinitionId=$azure.Role
            }}
        }
        Assert-ExistingAssignments $record $azure -Enabled
        if (!(Test-Path -LiteralPath $operatorPem)) {
            if ($record.phase -eq 'Active') { throw 'The operator certificate is missing.' }
            New-LocalCertificate $operatorPem ([datetimeoffset]$record.expiresUtc)
        }
        Confirm-LocalCertificate $operatorPem -Publish
        Write-LocalHpcFile $agentPem ([IO.File]::ReadAllText((Get-OperatorPath $operatorPem)))
        $manifest = Get-LocalAgentManifest
        Write-LocalHpcFile $local.Manifest ($manifest | ConvertTo-Json -Depth 8)
        $record.phase = 'Active'
        Save-LocalControl
    } elseif ($Action -eq 'Audit') {
        if ($record.phase -ne 'Active') { throw 'Audit requires an active local lab.' }
        Assert-TargetBoundary $record $azure
        Assert-RoleBinding $record $azure
        Assert-GuardBinding $record $azure
        Assert-ExistingAssignments $record $azure -Enabled
        if (!(Find-LocalApplication) -or !(Find-LocalPrincipal $record.clientId)) { throw 'The local identity is unavailable.' }
        Confirm-LocalCertificate $operatorPem
        if (Test-Client09 $record) {
            Assert-MatchingObject (Read-OperatorJson $local.Manifest) (Get-LocalAgentManifest) 'Run 09 agent handoff'
        }
    } elseif ($Action -eq 'Revoke') {
        if ($record.phase -eq 'Cleaned') { throw 'This lab has already been cleaned up.' }
        $record.phase = 'Revoking'
        Save-LocalControl
        $failures = @()
        try {
            $assignment = $azure.Assignments.Group
            $entry = Invoke-AdminArm GET $assignment.id '2022-04-01' -Optional
            if ($entry) {
                if ($entry.properties.principalId -ne $record.principalId -or $entry.properties.scope -ne $azure.Lab -or
                    !(Test-RoleReference $record $azure $entry.properties.roleDefinitionId)) { throw 'Assignment changed.' }
                Remove-AdminObject $assignment.id '2022-04-01'
            }
            if ($record.principalId) { Assert-ExistingAssignments $record $azure }
        } catch { $failures += 'Azure role assignment' }
        try {
            $app = Find-LocalApplication
            if ($app -and !$record.applicationId) {
                $record.applicationId = $app.id
                $record.clientId = $app.appId
                Save-LocalControl
            }
            $clientId = $record.clientId
            if ($clientId) {
                $identity = Find-LocalPrincipal $clientId
                if ($identity) { $null = Invoke-SetupAz @('ad','sp','delete','--id',$identity.id) }
            }
            if ($app) {
                $uri = "https://graph.microsoft.com/v1.0/applications/$($record.applicationId)"
                $null = Invoke-SetupAz @('rest','--method','delete','--url',$uri)
            }
            if ((Find-LocalApplication) -or ($clientId -and (Find-LocalPrincipal $clientId))) {
                throw 'Deletion has not propagated.'
            }
        } catch { $failures += 'Entra application and service principal' }
        if ($failures.Count) { throw "Revocation incomplete. Review and retry: $($failures -join ', ')." }
        $record.phase = 'Revoked'
        Save-LocalControl
        Remove-LocalLabFiles
    } elseif ($Action -eq 'Cleanup') {
        if ($record.phase -ne 'Revoked') { throw 'Revoke access successfully before deleting the lab.' }
        if (Invoke-AdminArm GET $azure.Lab '2022-09-01' -Optional) {
            Assert-MarkedGroup $record $azure $azure.Lab
            Remove-AdminObject $azure.Lab '2022-09-01'
        }
        # Local setup owns no control resource group.
        Remove-AgentControl $record @{
            Subscription=$azure.Subscription; Lab=$azure.Lab; Role=$azure.Role; Policy=$azure.Policy
        } $local.Operator
    }

    $result = [ordered]@{
        LabId=$record.labId; Phase=$record.phase; SubscriptionId=$record.subscriptionId; Group=$deploymentGroup
        Location=$record.location; VmSize=$record.vmSizes[0]; ExpiresUtc=$record.expiresUtc; OperatorRecord=$local.Control
    }
    if ($record['clientVmSize']) { $result.ClientVmSize = $record.clientVmSize }
    [pscustomobject]$result
} finally { $lock.Dispose() }
