#requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (!$IsLinux) { Write-Host 'SKIP local Azure lab requires Linux'; return }

$temp = [IO.Directory]::CreateTempSubdirectory('local-azure-lab-test-').FullName
$labPaths = @{
    Operator="$temp/operator"; Handoff="$temp/handoff"; Auth="$temp/auth"; Work="$temp/work"
    Control="$temp/operator/control.json"; Manifest="$temp/handoff/agent.json"
    Runtime="$temp/work/runtime"
}
$plan = @{
    format=1; profile='Infra'; authentication='LocalCertificate'; phase='Active'
    labId='hpcwsl-1234abcd'; location='westeurope'; vmSizes=@('Standard_D4s_v5')
    resourceGroup='rg-hpc-test-05'; boundaryResourceGroup='rg-hpc-test-probe'
    subscriptionId=[guid]::NewGuid().ToString(); tenantId=[guid]::NewGuid().ToString()
    role=[guid]::NewGuid().ToString(); lease=[guid]::NewGuid().ToString()
    grants=@{Group=[guid]::NewGuid().ToString()}
    applicationId=[guid]::NewGuid().ToString(); clientId=[guid]::NewGuid().ToString()
    principalId=[guid]::NewGuid().ToString()
}
$arguments = @{SubscriptionId=$plan.subscriptionId; TenantId=$plan.tenantId; ConfirmLab=$plan.labId}
$pem = "$($labPaths.Operator)/certificate.pem"
$mock = @{
    role=$true; principal=$true; application=$true; revocation=$false; graphReads=0
    applicationName="hpc-wsl-$($plan.lease)"
}

function Invoke-FixtureAz {
    $appUri = "https://graph.microsoft.com/v1.0/applications/$($plan.applicationId)"
    $operation = $args[0..3] -join ' '
    if ($operation -ceq 'ad app list --filter') {
        if ($args[4] -cne "appId eq '$($plan.clientId)'") { throw 'Expected an application lookup by client ID.' }
        $apps = @(if ($mock.application) {
            @{id=$plan.applicationId; appId=$plan.clientId; displayName=$mock.applicationName; signInAudience='AzureADMyOrg'}
        })
        return (ConvertTo-Json -InputObject $apps -Compress)
    }
    if ($operation -ceq 'ad sp list --filter' -and $args[4] -ceq "appId eq '$($plan.clientId)'") {
        $principals = @(if ($mock.principal) {
            @{id=$plan.principalId; appId=$plan.clientId; appOwnerOrganizationId=$plan.tenantId; servicePrincipalType='Application'}
        })
        return (ConvertTo-Json -InputObject $principals -Compress)
    }
    if ($operation -ceq 'rest --method get --url' -and
        $args[4] -ceq ($appUri + '?$select=id,appId,keyCredentials,passwordCredentials')) {
        $mock.graphReads++
        return ($mock.credentials | ConvertTo-Json -Depth 6 -Compress)
    }
    if ($mock.revocation -and $operation -ceq 'ad sp delete --id' -and $args[4] -ceq $plan.principalId) {
        $mock.principal = $false
        return
    }
    if ($mock.revocation -and $operation -ceq 'rest --method delete --url' -and $args[4] -ceq $appUri) {
        $mock.application = $false
        return
    }
    throw 'Unexpected Azure CLI call.'
}

function Write-CertificateFixture([datetimeoffset]$NotBefore, [datetimeoffset]$NotAfter) {
    $key = [Security.Cryptography.RSA]::Create(2048)
    try {
        $request = [Security.Cryptography.X509Certificates.CertificateRequest]::new(
            'CN=lab-test', $key, [Security.Cryptography.HashAlgorithmName]::SHA256,
            [Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $cert = $request.CreateSelfSigned($NotBefore, $NotAfter)
        try {
            Write-LocalHpcFile $pem ($key.ExportPkcs8PrivateKeyPem() + "`n" + $cert.ExportCertificatePem() + "`n")
            $plan.expiresUtc = $cert.NotAfter.ToUniversalTime().ToString('o')
            Write-LocalHpcFile $labPaths.Control ($plan | ConvertTo-Json)
            $mock.credentials = @{
                id=$plan.applicationId; appId=$plan.clientId; passwordCredentials=@()
                keyCredentials=@(@{
                    type='AsymmetricX509Cert'; usage='Verify'; key=[Convert]::ToBase64String($cert.RawData)
                    startDateTime=$cert.NotBefore.ToUniversalTime().ToString('o'); endDateTime=$plan.expiresUtc
                })
            }
        } finally { $cert.Dispose() }
    } finally { $key.Dispose() }
}

function Assert-AuditFails([string]$Message) {
    try { $null = & $entry @arguments -Action Audit }
    catch {
        if ($_.Exception.Message -like $Message) { return }
        throw
    }
    throw 'Audit unexpectedly passed.'
}

try {
    Copy-Item -Recurse "$PSScriptRoot/../access", "$PSScriptRoot/../examples" $temp
    $entry = "$temp/examples/Initialize-LocalAzureLab.ps1"
    . "$temp/access/LocalHpc.Common.ps1"
    . "$temp/access/Access.Model.ps1"
    Add-Content "$temp/access/LocalHpc.Common.ps1" 'function Get-LocalHpcPaths { $labPaths }'
    Add-Content "$temp/access/Access.Lifecycle.ps1" @'
function Assert-RoleBinding($Plan,$Paths) {}
function Assert-GuardBinding($Plan,$Paths) {}
function Assert-ExistingAssignments($Plan,$Paths,[switch]$Enabled) {
    if ([bool]$Enabled -ne $mock.role) { throw 'Unexpected assignment state.' }
}
function Test-RoleReference($Plan,$Paths,$Id) { $Id -eq $Paths.Role }
'@
    Add-Content "$temp/access/Access.Arm.ps1" @'
function Connect-BootstrapAccount($Plan) { $script:AdminCli = 'Invoke-FixtureAz' }
function Assert-AdminProviders($Plan,$Paths) {}
function Assert-TargetBoundary($Plan,$Paths) {}
function Invoke-AdminArm($Method,$Path,$Version,[switch]$Optional) {
    $paths = Get-AccessPaths $plan
    if ($Method -ne 'GET') { throw 'Unexpected ARM operation.' }
    if ($Path -ceq $paths.Assignments.Group.id) {
        if ($mock.role) {
            @{properties=@{principalId=$plan.principalId;scope=$paths.Lab;roleDefinitionId=$paths.Role}}
        }
    } elseif ($Path -ceq "$($paths.Subscription)/resourceGroups/$($plan.boundaryResourceGroup)") {
        @{id=$Path}
    } else { throw 'Unexpected ARM destination.' }
}
function Remove-AdminObject($Path,$Version) {
    if (!$mock.revocation -or $Path -cne (Get-AccessPaths $plan).Assignments.Group.id) { throw 'Unexpected ARM deletion.' }
    $mock.role = $false
}
'@
    foreach ($directory in $labPaths.Operator, $labPaths.Handoff, $labPaths.Auth, $labPaths.Work) {
        $null = [IO.Directory]::CreateDirectory($directory, [IO.UnixFileMode]'UserRead,UserWrite,UserExecute')
    }
    $setup = @{
        SubscriptionId=$plan.subscriptionId; TenantId=$plan.tenantId; Action='Prepare'; AcceptHpcLicense=$true
        ResourceGroupName=$plan.resourceGroup; BoundaryResourceGroup=$plan.boundaryResourceGroup
    }
    & $entry @setup -WhatIf
    & $entry @setup -LifetimeMinutes 480 -WhatIf
    & $entry @setup -Client09 -WhatIf
    & $entry @setup -Client09 -ClientVmSize Standard_D4s_v5 -WhatIf
    foreach ($invalid in @(
        @{ClientVmSize='Standard_D2s_v5'}
        @{Client09=$true; VmSize='Standard_D2s_v5'}
        @{Client09=$true; Location='westeurope'}
    )) {
        try {
            & $entry @setup @invalid -WhatIf
            throw 'Accepted an invalid client allocation.'
        } catch {
            if ($_.Exception.Message -notmatch 'Run 09 requires|only with Prepare -Client09') { throw }
        }
    }
    try {
        & $entry @setup -LifetimeMinutes 481 -WhatIf
        throw 'Accepted a certificate lifetime above eight hours.'
    } catch [System.Management.Automation.ParameterBindingException] {
        if ($_.Exception.ParameterName -ne 'LifetimeMinutes') { throw }
    }
    if (Test-Path -LiteralPath $labPaths.Control) { throw 'Preview wrote a control record.' }
    $now = [datetimeoffset]::UtcNow
    Write-CertificateFixture ($now.AddMinutes(-5)) ($now.AddHours(1))
    $result = & $entry @arguments -Action Audit
    if ($result.Phase -cne 'Active' -or $result.Group -cne 'rg-hpc-test-05' -or $mock.graphReads -ne 1) {
        throw 'Audit did not verify the named group and recorded certificate.'
    }
    $plan.prefix='hpcwsl'
    $plan.lifetimeMinutes=360
    $plan.hpcLicenseAccepted=$true
    $plan.location='swedencentral'
    $plan.caNode='CA01'
    $plan.clientVmSize='Standard_D2s_v5'
    $plan.vmSizes += $plan.clientVmSize
    $plan.hashes = Get-DefinitionHashes $plan
    Write-LocalHpcFile $labPaths.Control ($plan | ConvertTo-Json)
    & $entry @setup -Client09 -ClientVmSize Standard_D2s_v5 -WhatIf
    foreach ($invalid in @(@{}, @{Client09=$true}, @{Client09=$true;ClientVmSize='Standard_D4s_v5'})) {
        try {
            & $entry @setup @invalid -WhatIf
            throw 'A client lease can be resumed with a different topology.'
        } catch {
            if ($_.Exception.Message -notmatch 'original setup parameters') { throw }
        }
    }
    $null = & $entry @setup -Client09 -ClientVmSize Standard_D2s_v5
    $handoff = Get-Content -Raw -LiteralPath $labPaths.Manifest | ConvertFrom-Json -AsHashtable
    $result = & $entry @arguments -Action Audit
    if ($result.ClientVmSize -cne 'Standard_D2s_v5' -or !(Test-Client09 $handoff) -or
        $handoff.clientVmSize -cne $result.ClientVmSize -or $handoff.caNode -cne 'CA01') {
        throw 'Missing client handoff or wrong SKU in Audit.'
    }
    $handoff.clientVmSize = 'Standard_D2as_v7'
    Write-LocalHpcFile $labPaths.Manifest ($handoff | ConvertTo-Json)
    Assert-AuditFails '*Run 09 agent handoff*'
    $null = & $entry @setup -Client09 -ClientVmSize Standard_D2s_v5
    $plan.boundaryResourceGroup = $plan.resourceGroup
    Write-LocalHpcFile $labPaths.Control ($plan | ConvertTo-Json)
    Assert-AuditFails '*distinct existing group*'
    $plan.boundaryResourceGroup = $setup.BoundaryResourceGroup
    Write-LocalHpcFile $labPaths.Control ($plan | ConvertTo-Json)
    $expectedKeys = $mock.credentials.keyCredentials
    $mock.credentials.keyCredentials = @()
    Assert-AuditFails '*certificate readback differed*'
    $mock.credentials.keyCredentials = $expectedKeys
    $publicCertificate = $expectedKeys[0].key
    $expectedKeys[0].key = 'replacement certificate fixture'
    Assert-AuditFails '*certificate readback differed*'
    $expectedKeys[0].key = $publicCertificate
    $mock.credentials.keyCredentials[0].endDateTime = $now.AddHours(2)
    Assert-AuditFails '*certificate readback differed*'
    $mock.credentials.passwordCredentials = @(@{displayName='unexpected password'})
    Assert-AuditFails '*Unexpected application credentials*'
    Write-CertificateFixture ($now.AddHours(-2)) ($now.AddHours(-1))
    Assert-AuditFails '*invalid or does not match the recorded access window*'

    $mock.revocation = $true
    $mock.applicationName = 'Renamed lab'
    [IO.File]::Delete($labPaths.Manifest)
    [IO.File]::Delete("$($labPaths.Auth)/certificate.pem")
    [IO.Directory]::Delete($labPaths.Handoff)
    [IO.Directory]::Delete($labPaths.Work)
    $agentPem = "$($labPaths.Auth)/certificate.pem"
    $null = [IO.Directory]::CreateDirectory($agentPem)
    $output = @(& $entry @arguments -Action Revoke -WarningAction Continue 3>&1)
    $warnings = @($output | Where-Object { $_ -is [Management.Automation.WarningRecord] })
    $result = $output | Where-Object { $_ -isnot [Management.Automation.WarningRecord] }
    if ($mock.role -or $mock.application -or $mock.principal -or $result.Phase -cne 'Revoked' -or
        (Test-Path -LiteralPath $pem) -or $warnings.Count -ne 1 -or $warnings[0].Message -notlike '*certificate.pem*') {
        throw 'Remote revocation or local cleanup reporting failed.'
    }
    [IO.Directory]::Delete($agentPem)
    $result = & $entry @arguments -Action Revoke
    if ($result.Phase -cne 'Revoked') { throw 'Revocation retry failed.' }
    Write-Host 'PASS local Azure lab certificate audit, renamed app revocation, and local cleanup retry.'
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force
}
