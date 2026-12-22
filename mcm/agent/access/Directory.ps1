# Operator only. These Graph operations require a signed-in human. The agent
# never receives an operator token, Graph permission or directory role.
# https://learn.microsoft.com/graph/api/application-post-applications
function Invoke-McmGraph {
    param([ValidateSet('GET','POST','PATCH','DELETE')]$Method,[string]$Path,$Body,[switch]$Optional)
    if ($Path -cnotmatch '\A/(applications|servicePrincipals)(/|\?|\z)' -or $Path.Contains('..') -or
        $Path.Contains('#') -or $Path.Contains('\')) { throw 'Unexpected Graph path.' }
    if (!$script:McmGraphToken) {
        $raw = & $script:AdminCli account get-access-token --resource https://graph.microsoft.com/ --query accessToken -o tsv --only-show-errors
        if ($LASTEXITCODE -or !$raw) { throw 'Operator Graph token unavailable.' }
        $script:McmGraphToken = ConvertTo-SecureString $raw -AsPlainText -Force
        $raw = $null
    }
    $options = @{
        Authentication='Bearer'; Token=$script:McmGraphToken; Uri="https://graph.microsoft.com/v1.0$Path"
        Method=$Method; SkipHttpErrorCheck=$true; MaximumRedirection=0; TimeoutSec=90; Verbose=$false; Debug=$false
    }
    if ($null -ne $Body) {
        $options.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Compress -Depth 8))
        $options.ContentType = 'application/json'
    }
    try { $reply = Invoke-WebRequest @options }
    catch { throw "Graph $Method interrupted. Check the operator journal before retrying." }
    if ($reply.StatusCode -eq 404 -and $Optional) { return }
    if ($reply.StatusCode -notin 200,201,204) { throw "Graph $Method returned HTTP $($reply.StatusCode)." }
    if ($reply.StatusCode -ne 204) {
        $text = $reply.Content
        if ($text -is [byte[]]) { $text = [Text.Encoding]::UTF8.GetString($text) }
        $text | ConvertFrom-Json -AsHashtable
    }
}

function Get-McmGraphList($Path) {
    $reply = Invoke-McmGraph GET $Path
    if ($reply.value -isnot [array] -or $reply['@odata.nextLink']) { throw 'Incomplete Graph result.' }
    $reply.value
}

function Get-McmDirectoryApp($Record,[switch]$Removing) {
    if (!$Record.applicationId) {
        # Only recover an interrupted create when BOTH operator-generated nonces
        # match. A matching display name by itself does not establish ownership.
        $filter = [uri]::EscapeDataString("displayName eq 'hpc-mcm-$($Record.runId)'")
        $apps = @(Get-McmGraphList ('/applications?$select=id,appId,displayName,notes&$filter=' + $filter))
        if (!$apps.Count) { return }
        if ($apps.Count -ne 1 -or $apps[0].notes -cne $Record.marker -or
            $apps[0].displayName -cne "hpc-mcm-$($Record.runId)") { throw 'Ambiguous app creation. Inspect Entra.' }
        return $apps[0]
    }
    $path = "/applications/$($Record.applicationId)" + '?$select=id,appId,displayName,notes,signInAudience,keyCredentials,passwordCredentials,requiredResourceAccess'
    $app = Invoke-McmGraph GET $path -Optional
    if (!$app -and $Removing) { return }
    if (!$app -or $app.id -ne $Record.applicationId -or $app.appId -ne $Record.clientId) { throw 'Missing or foreign application.' }
    if (!$Removing) {
        if ($app.displayName -cne "hpc-mcm-$($Record.runId)" -or $app.notes -cne $Record.marker -or
            $app.signInAudience -cne 'AzureADMyOrg' -or $app.requiredResourceAccess.Count -or
            $app.passwordCredentials.Count -or $app.keyCredentials.Count -gt 1 -or
            @(Get-McmGraphList "/applications/$($app.id)/federatedIdentityCredentials").Count) {
            throw 'Unexpected application settings or credentials.'
        }
    }
    $app
}

function Get-McmDirectoryPrincipal($Record,[switch]$Removing) {
    if (!$Record.clientId) { return }
    if ($Record.principalId) {
        $path = "/servicePrincipals/$($Record.principalId)" + '?$select=id,appId,appOwnerOrganizationId,servicePrincipalType,accountEnabled,passwordCredentials,keyCredentials'
        $sp = Invoke-McmGraph GET $path -Optional
    } else {
        $filter = [uri]::EscapeDataString("appId eq '$($Record.clientId)'")
        $items = @(Get-McmGraphList ('/servicePrincipals?$filter=' + $filter))
        if ($items.Count -gt 1) { throw 'Ambiguous service principal.' }
        if (!$items.Count) { return }
        $sp = $items[0]
    }
    if (!$sp -and $Removing) { return }
    if (!$sp -or ($Record.principalId -and $sp.id -ne $Record.principalId) -or $sp.appId -ne $Record.clientId -or
        $sp.appOwnerOrganizationId -ne $Record.tenantId -or $sp.servicePrincipalType -cne 'Application') {
        throw 'Missing or foreign service principal.'
    }
    Assert-AccessGuid $sp.id
    if (!$Removing -and $Record.principalId) {
        if (!$sp.accountEnabled -or $sp.passwordCredentials.Count -or $sp.keyCredentials.Count -or
            @(Get-McmGraphList "/servicePrincipals/$($sp.id)/memberOf").Count -or
            @(Get-McmGraphList "/servicePrincipals/$($sp.id)/appRoleAssignments").Count) {
            throw 'Unexpected principal credential, membership or application permission.'
        }
    }
    $sp
}

function Save-McmControl($Record,$Paths) {
    Write-LocalHpcFile $Paths.Control ($Record | ConvertTo-Json -Depth 6)
}

function Initialize-McmDirectory($Record,$Paths) {
    if (!$Record.applicationId) {
        if ($Record.phase -eq 'New') {
            if (Get-McmDirectoryApp $Record) { throw 'Unexpected existing application.' }
            $Record.phase = 'CreatingApp'
            Save-McmControl $Record $Paths
            $app = Invoke-McmGraph POST '/applications' @{
                displayName="hpc-mcm-$($Record.runId)"; signInAudience='AzureADMyOrg'; notes=$Record.marker
            }
        } else {
            $app = Get-McmDirectoryApp $Record
            if (!$app) { throw 'Check the pending Entra application before continuing.' }
        }
        Assert-AccessGuid $app.id
        Assert-AccessGuid $app.appId
        $Record.applicationId = $app.id
        $Record.clientId = $app.appId
        $Record.phase = 'CreatingPrincipal'
        Save-McmControl $Record $Paths
    }
    $current = Get-McmDirectoryApp $Record
    if ($current.keyCredentials.Count) {
        # A late retry can see our previously published certificate. Never grant
        # access to a pre-existing, unverified credential.
        $pem = "$($Paths.Operator)/certificate.pem"
        if (!(Test-Path -LiteralPath $pem)) { throw 'Unexpected credential before grant.' }
        $null = Confirm-McmAgentKey $Record $pem
    }
    if (!$Record.principalId) {
        $sp = Get-McmDirectoryPrincipal $Record
        if (!$sp) { $sp = Invoke-McmGraph POST '/servicePrincipals' @{appId=$Record.clientId} }
        Assert-AccessGuid $sp.id
        if ($sp.appId -ne $Record.clientId) { throw 'Unexpected service principal.' }
        $Record.principalId = $sp.id
        $Record.phase = 'Guard'
        Save-McmControl $Record $Paths
    }
    $null = Get-McmDirectoryPrincipal $Record
}

function Remove-McmDirectory($Record,$Paths) {
    if (!$Record.applicationId) {
        $candidate = Get-McmDirectoryApp $Record -Removing
        if (!$candidate) { return }
        Assert-AccessGuid $candidate.id
        Assert-AccessGuid $candidate.appId
        $Record.applicationId = $candidate.id
        $Record.clientId = $candidate.appId
        Save-McmControl $Record $Paths
    }
    $sp = Get-McmDirectoryPrincipal $Record -Removing
    if ($sp) {
        $Record.principalId = $sp.id
        Save-McmControl $Record $Paths
        $null = Invoke-McmGraph DELETE "/servicePrincipals/$($sp.id)" -Optional
    }
    if (Get-McmDirectoryApp $Record -Removing) {
        $null = Invoke-McmGraph DELETE "/applications/$($Record.applicationId)" -Optional
    }
    if ((Get-McmDirectoryApp $Record -Removing) -or (Get-McmDirectoryPrincipal $Record -Removing)) {
        throw 'Directory deletion pending. Repeat Revoke.'
    }
}

function New-McmAgentKey($Record,[string]$Pem) {
    $rsa = [Security.Cryptography.RSA]::Create(3072)
    try {
        $request = [Security.Cryptography.X509Certificates.CertificateRequest]::new(
            "CN=$($Record.labId)",$rsa,[Security.Cryptography.HashAlgorithmName]::SHA256,
            [Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $cert = $request.CreateSelfSigned([datetimeoffset]::UtcNow.AddMinutes(-3),
            [datetimeoffset]::FromUnixTimeSeconds($Record.accessEpoch))
        try { Write-LocalHpcFile $Pem ($rsa.ExportPkcs8PrivateKeyPem() + "`n" + $cert.ExportCertificatePem() + "`n") }
        finally { $cert.Dispose() }
    } finally { $rsa.Dispose() }
}

# https://learn.microsoft.com/graph/applications-how-to-add-certificate
function Confirm-McmAgentKey($Record,[string]$Pem,[switch]$Publish) {
    Assert-OperatorPrivate $Pem
    $cert = [Security.Cryptography.X509Certificates.X509Certificate2]::CreateFromPemFile($Pem)
    try {
        if (!$cert.HasPrivateKey -or $cert.Subject -cne "CN=$($Record.labId)" -or $cert.NotBefore -gt (Get-Date) -or
            $cert.NotAfter -le (Get-Date) -or ([datetimeoffset]$cert.NotAfter).ToUnixTimeSeconds() -ne $Record.accessEpoch) {
            throw 'Unexpected or expired operator certificate.'
        }
        $app = Get-McmDirectoryApp $Record
        $public = [Convert]::ToBase64String($cert.RawData)
        if ($Publish -and !$app.keyCredentials.Count) {
            $null = Invoke-McmGraph PATCH "/applications/$($Record.applicationId)" @{keyCredentials=@(@{
                type='AsymmetricX509Cert'; usage='Verify'; displayName=$cert.Subject; key=$public
                startDateTime=$cert.NotBefore.ToUniversalTime().ToString('o')
                endDateTime=$cert.NotAfter.ToUniversalTime().ToString('o')
            })}
            $app = Get-McmDirectoryApp $Record
        }
        if ($app.keyCredentials.Count -ne 1 -or $app.keyCredentials[0].type -cne 'AsymmetricX509Cert' -or
            $app.keyCredentials[0].usage -cne 'Verify' -or $app.keyCredentials[0].key -cne $public -or
            [datetimeoffset]$app.keyCredentials[0].startDateTime -ne [datetimeoffset]$cert.NotBefore -or
            [datetimeoffset]$app.keyCredentials[0].endDateTime -ne [datetimeoffset]$cert.NotAfter) {
            throw 'Application certificate readback does not match the operator certificate.'
        }
        $cert.GetCertHashString('SHA256')
    } finally { $cert.Dispose() }
}
