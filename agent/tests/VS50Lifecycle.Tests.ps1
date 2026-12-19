#requires -Version 7.4
# Exercise the administrator CLIs with synthetic ARM responses. Only edit a temporary copy.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = [IO.Directory]::CreateTempSubdirectory('hpc-vs50-access-').FullName
$access = Join-Path $root access
$admin = Join-Path $access 'Invoke-AgentAccess.ps1'
$new = Join-Path $access 'New-AgentAccess.ps1'

function Assert-Test($Ok,$Message) { if (!$Ok) { throw $Message } }
function Expect-Error($Task,$Pattern) {
    try { & $Task } catch {
        if ($_.Exception.Message -like $Pattern) { return }
        throw
    }
    throw "Expected error $Pattern"
}
function Read-Control { Get-Content -Raw "$folder/control.json" | ConvertFrom-Json -AsHashtable }
function Invoke-TestAccess($Action) {
    $options = @{
        Directory=$folder; Action=$Action; ConfirmLab=$proposal.labId
        AcknowledgeGuestControl=$true; AcknowledgeInfrastructureControl=$true; AcknowledgeAutoDelete=$true
    }
    & $admin @options
}

function Install-TestAdapter {
    Copy-Item -Recurse "$PSScriptRoot/../access" -Destination $root
    # The separate preflight and budget suites exercise these two checks in depth.
    Add-Content -LiteralPath "$access/VS50.Preflight.ps1" -Value @'

function Assert-VS50Preflight($Plan,$Paths) {
    $fake.calls.Add('Preflight')
    if ($fake.preflightFailure) { throw 'Mock preflight failed.' }
}
'@
    Add-Content -LiteralPath "$access/VS50.Budget.ps1" -Value @'

function Assert-VS50Budget($Plan,$Paths,[switch]$Create) {
    $id = Get-VS50BudgetId $Plan $Paths
    if (!$fake.objects[$Paths.Lab]) { throw 'Budget requires lab group.' }
    if ($Create) { $fake.objects[$id] = @{id=$id} }
    $fake.calls.Add("Budget create=$Create")
    if ($fake.budgetFailure -or !$fake.objects[$id]) { throw 'Mock budget failed.' }
    $Plan.budgetState = 'VerifiedUSD'
    $Plan.budgetCheckedUtc = [datetime]::UtcNow.ToString('o')
    $Plan.budgetStartMonth = [datetime]::UtcNow.ToString('yyyy-MM')
}
'@
    Add-Content -LiteralPath "$access/Access.Arm.ps1" -Value @'

function Connect-BootstrapAccount($Plan) {
    $script:ApprovalSubscription = "/subscriptions/$($Plan.subscriptionId)"
    $script:AdminBearer = ConvertTo-SecureString 'offline' -AsPlainText -Force
}
function Start-Sleep { param($Seconds) }
function Invoke-WebRequest {
    param($Method,$Uri,$Authentication,$Token,$MaximumRedirection,$SkipHttpErrorCheck,$TimeoutSec,
        $ErrorAction,$Verbose,$Debug,$Body,$ContentType)
    $u = [uri]$Uri
    if ($u.Host -ne 'management.azure.com' -or $u.Scheme -ne 'https' -or $MaximumRedirection -ne 0 -or
        $Authentication -ne 'Bearer' -or $Token -isnot [securestring] -or
        !$u.AbsolutePath.StartsWith("$($fake.paths.Subscription)/")) { throw 'Invalid HTTP parameters.' }
    $key = $u.AbsolutePath
    $fake.calls.Add("$Method $key")
    $status = 200
    $response = @{}
    if ($Method -eq 'GET') {
        if ($key.EndsWith('/locations')) { $response.value = @(@{name='westeurope'}) }
        elseif ($key -match '/providers/Microsoft\.[a-z]+$') { $response.registrationState='Registered' }
        elseif ($key.EndsWith('/policyExemptions')) { $response.value = @() }
        elseif ($key.EndsWith('/roleAssignments')) {
            # Never mix watchdog and agent RBAC views.
            if ([uri]::UnescapeDataString($u.Query) -notmatch "principalId eq '([0-9a-f-]{36})'") {
                throw 'Missing principal filter.'
            }
            $principal = $Matches[1]
            if ($principal -notin $fake.agentId,$fake.watchdogId) { throw 'Unexpected principal.' }
            $fake.queries[$principal] = $true
            $response.value = @(Get-TestAssignments $principal)
            if ($fake.extraPrincipal -eq $principal) { $response.value += @{id='unexpected'} }
        }
        elseif ($key.EndsWith('/federatedIdentityCredentials')) {
            $response.value = @($fake.objects.Values | Where-Object { $_.id.StartsWith("$key/") })
        }
        elseif ($key.EndsWith('/resources')) {
            # The ARM inventory lists resources, excluding policy and role assignments.
            $prefix = $key.Substring(0,$key.Length - '/resources'.Length) + '/providers/'
            $response.value = @($fake.objects.Values | Where-Object {
                $_.id.StartsWith($prefix) -and $_.id -notmatch '/Microsoft.Authorization/'
            })
        }
        elseif ($key -eq "$($fake.workflow)/runs") { $response.value = $fake.runs }
        elseif ($fake.objects[$key]) { $response=$fake.objects[$key] }
        else { $status=404 }
    } elseif ($Method -eq 'DELETE') {
        $fake.objects.Remove($key)
    } elseif ($Method -eq 'PUT') {
        $response=[Text.Encoding]::UTF8.GetString($Body) | ConvertFrom-Json -AsHashtable -Depth 80
        $response.id=$key
        if ($key -eq $fake.paths.Identity) {
            $response.properties=@{tenantId=$fake.tenantId; principalId=$fake.agentId; clientId=[guid]::NewGuid().ToString()}
        }
        if ($key -match '/Microsoft.Logic/workflows/[^/]+$') {
            if (!$key.StartsWith("$($fake.paths.Control)/") -or $response.identity.type -ne 'SystemAssigned') {
                throw 'Expected independent system identity in control group.'
            }
            $fake.workflow=$key
            $response.identity.principalId=$fake.watchdogId
            $response.identity.tenantId=$fake.tenantId
            $response.properties.provisioningState='Succeeded'
            $response.properties.version='1234'
        }
        if ($key -match '/roleAssignments/') {
            $response.properties.scope=$key.Split('/providers/Microsoft.Authorization/roleAssignments/')[0]
        }
        if ($key -eq $fake.paths.Probe) {
            $response=@{error=@{code='RequestDisallowedByPolicy';additionalInfo=@(@{info=@{policyAssignmentId=$fake.paths.Guard}})}}
            $status=403
        } else { $fake.objects[$key]=$response }
    } else { throw 'Unexpected method.' }
    return @{StatusCode=$status;Content=($response | ConvertTo-Json -Depth 80 -Compress)}
}
'@
}

function Get-TestAssignments($Principal) {
    $fake.objects.Values | Where-Object {
        $_.id -match '/roleAssignments/' -and $_.properties.principalId -eq $Principal
    }
}
function Set-TestRun($Status='Succeeded',$Version='1234',$AgeMinutes=0) {
    $fake.runs = @(@{properties=@{
        status=$Status; workflow=@{id="$($fake.workflow)/versions/$Version"}
        startTime=[datetime]::UtcNow.AddMinutes(-$AgeMinutes).ToString('o')
    }})
}
function Remove-TestTree($Path) {
    # Emulate completed Azure removal of the group (or identity) and nested assignments.
    foreach ($id in @($fake.objects.Keys)) {
        if ($id -eq $Path -or $id.StartsWith("$Path/")) { $fake.objects.Remove($id) }
    }
}
function New-TestCloud($Record,$Paths) {
    return @{
        objects=@{}; calls=[Collections.Generic.List[string]]::new(); paths=$Paths; tenantId=$Record.tenantId
        agentId=[guid]::NewGuid().ToString(); watchdogId=[guid]::NewGuid().ToString()
        preflightFailure=$false; budgetFailure=$false; queries=@{}; extraPrincipal=''; workflow=''; runs=@()
    }
}

function Test-CompletedExpiry($BaseOptions) {
    $folder = Join-Path $root expired
    $options = $BaseOptions.Clone()
    $options.Directory = $folder
    $proposal = & $new @options
    $record = Read-Control
    $paths = Get-AccessPaths $record
    $fake = New-TestCloud $record $paths
    $null = Invoke-TestAccess Prepare
    Set-TestRun
    $null = Invoke-TestAccess Grant
    # Simulate the two asynchronous deletes completing in different orders.
    Remove-TestTree $paths.Lab
    Expect-Error { Invoke-TestAccess VerifyCleanup } '*federation*'
    Remove-TestTree $paths.Fic
    $unknown = "$($paths.Identity)/federatedIdentityCredentials/unexpected"
    $fake.objects[$unknown] = @{id=$unknown}
    Expect-Error { Invoke-TestAccess VerifyCleanup } '*federation*'
    $fake.objects.Remove($unknown)
    $fake.extraPrincipal = $fake.agentId
    Expect-Error { Invoke-TestAccess VerifyCleanup } '*assignment*'
    $fake.extraPrincipal = ''
    $result = Invoke-TestAccess VerifyCleanup
    Assert-Test ($result.labAbsent -and $result.federationAbsent -and $result.directAgentRolesRemaining -eq 0 -and
        $result.controlRemaining -and (Read-Control).phase -eq 'Active') 'Verification modified the lease or missed residual objects'
    Expect-Error { Invoke-TestAccess Cleanup } '*revoke*'
    $null = Invoke-TestAccess Revoke
    Remove-TestTree $paths.Identity
    $null = Invoke-TestAccess Cleanup
    $result = Invoke-TestAccess VerifyCleanup
    Assert-Test (!$result.controlRemaining -and !$fake.objects.Count) 'Control objects remain after automatic deletion'
    $http = @($fake.calls | Where-Object { $_ -match '^(PUT|DELETE|GET) ' })
    Write-Host "PASS VisualStudio50 verification before and after revocation with $($http.Count) simulated ARM requests"
}

try {
    Install-TestAdapter
    . "$access/Access.Model.ps1"
    $folder = Join-Path $root lease
    $options = @{
        TenantId=[guid]::NewGuid(); SubscriptionId=[guid]::NewGuid(); Location='westeurope'
        Subject='repo:example@123/hpc@456:environment:hpc-lab'; Directory=$folder
        VisualStudio50=$true; NewPrefix='hpctest'; OfferConfirmed=$true
        RemainingUsd=50; BudgetEmail='contact@example.com'
    }
    $proposal = & $new @options
    $record = Read-Control
    $paths = Get-AccessPaths $record
    $fake = New-TestCloud $record $paths
    $fake.preflightFailure = $true
    Assert-Test ($record.phase -eq 'Planned' -and !$record.expiresUnix) 'Unexpected start state'
    Expect-Error { & $admin -Directory $folder -Action Prepare -ConfirmLab $proposal.labId } '*acknowledg*'
    Assert-Test (!$fake.calls.Count) 'Unconfirmed automatic deletion reached Azure'
    Expect-Error { Invoke-TestAccess Prepare } '*Mock preflight*'
    Assert-Test (!$fake.objects.Count) 'Preflight failure left resources'
    $fake.preflightFailure = $false
    $null = Invoke-TestAccess Prepare
    $first = Read-Control
    Assert-Test ($first.phase -eq 'Prepared' -and !$fake.objects[$paths.Fic] -and
        !$fake.objects[$paths.Assignments.Group.id]) 'Premature access'
    Assert-Test ($first.principalId -eq $fake.agentId -and $first.watchdogId -eq $fake.watchdogId -and
        $fake.queries[$fake.agentId] -and $fake.queries[$fake.watchdogId]) 'Independent RBAC checks missing'
    Assert-Test ($first.budgetState -eq 'VerifiedUSD' -and $fake.calls.Contains('Budget create=True')) 'Missing budget'
    $deadline = [datetimeoffset]::FromUnixTimeSeconds($first.expiresUnix).UtcDateTime
    Assert-Test ($deadline -gt [datetime]::UtcNow -and $deadline -le [datetime]::UtcNow.AddMinutes(360) -and
        $fake.objects[$paths.Lab].tags.hpcExpiry -eq [string]$first.expiresUnix) 'Expiry outside the planned window'
    $null = Invoke-TestAccess Prepare
    Assert-Test ((Read-Control).expiresUnix -eq $first.expiresUnix) 'Prepare extended the deadline'
    $manifestText = Get-Content -Raw "$folder/agent.json"
    $manifest = $manifestText | ConvertFrom-Json -AsHashtable
    Assert-Test ($manifest.edition -ceq 'VisualStudio50' -and [datetime]$manifest.expiresUtc -eq $deadline -and
        !$manifestText.Contains($options.BudgetEmail) -and !$manifestText.Contains($fake.watchdogId) -and
        !$manifest['grants'] -and !$manifest['remainingUsd']) 'Wrong or overexposed agent manifest'

    $workflow = $fake.objects[$fake.workflow]
    $assignments = @(Get-TestAssignments $fake.watchdogId)
    $scopes = @($assignments | ForEach-Object { $_.properties.scope })
    Assert-Test ($assignments.Count -eq 2 -and $paths.Lab -in $scopes -and
        $paths.Identity -in $scopes) 'Unexpected watchdog permissions'
    $actions = $workflow.properties.definition.actions
    Assert-Test ($actions.ExpireLab.actions.DeleteLab.inputs.method -eq 'DELETE' -and
        $actions.ExpireLab.actions.DeleteLab.inputs.uri -eq "https://management.azure.com$($paths.Lab)?api-version=2022-09-01" -and
        $actions.ExpireTrust.actions.DeleteTrust.inputs.method -eq 'DELETE' -and
        $actions.ExpireTrust.actions.DeleteTrust.inputs.uri -eq "https://management.azure.com$($paths.Fic)?api-version=2023-01-31") 'Unexpected expiry target'
    # Inspect the serialized workflow actually sent to ARM, independently of its generator.
    $triggers = $workflow.properties.definition.triggers
    Assert-Test ($triggers.Count -eq 1 -and $triggers.Clock.type -eq 'Recurrence' -and
        $triggers.Clock.recurrence.frequency -eq 'Minute' -and $triggers.Clock.recurrence.interval -eq 3 -and
        $actions.Count -eq 4) 'Only a fixed Azure clock may start the expiry workflow'
    foreach ($branch in 'Lab','Trust') {
        $read = "Read$branch"
        $get = $actions[$read]
        $gate = $actions["Expire$branch"]
        $delete = $gate.actions["Delete$branch"]
        $source = if ($branch -eq 'Lab') { $paths.Lab } else { $paths.Identity }
        Assert-Test ($get.inputs.method -eq 'GET' -and $get.runAfter.Count -eq 0 -and
            $get.inputs.uri.StartsWith("https://management.azure.com$($source)?api-version=") -and
            $gate.type -eq 'If' -and $gate.runAfter.Count -eq 1 -and $gate.runAfter[$read].Count -eq 1 -and
            $gate.runAfter[$read][0] -eq 'Succeeded' -and $gate.actions.Count -eq 1 -and
            !$gate.else.actions.Count -and $delete.operationOptions -eq 'DisableAsyncPattern') 'Unsafe dependency or expiry action'
        foreach ($httpAction in $get,$delete) {
            Assert-Test ($httpAction.inputs.retryPolicy.type -eq 'None' -and
                $httpAction.inputs.authentication.type -eq 'ManagedServiceIdentity' -and
                $httpAction.inputs.authentication.audience -ceq 'https://management.azure.com/') 'Unsafe workflow authentication or retry'
        }
        $stamp = $deadline.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
        $expr = $gate.expression
        Assert-Test ($expr.StartsWith("@and(greaterOrEquals(ticks(utcNow()),ticks('$stamp')),") -and
            $expr.Contains("equals(toLower(coalesce(body('$read')?['id'],'')),'$($source.ToLowerInvariant())')")) 'Wrong expiry time or resource condition'
        foreach ($tag in 'hpcLab','hpcLease','hpcExpiry') {
            $value = $fake.objects[$source].tags[$tag]
            Assert-Test ($value -and $expr.Contains("equals(body('$read')?['tags']?['$tag'],'$value')")) "Missing marker $tag"
        }
        if ($branch -eq 'Trust') {
            Assert-Test ($expr.Contains("equals(body('$read')?['properties']?['principalId'],'$($first.principalId)')")) 'Missing principal guard'
        }
    }

    Expect-Error { Invoke-TestAccess Grant } '*run*'
    Set-TestRun -Status Failed
    Expect-Error { Invoke-TestAccess Grant } '*run*'
    Set-TestRun -Version '1233'
    Expect-Error { Invoke-TestAccess Grant } '*run*'
    Set-TestRun -AgeMinutes 120
    Expect-Error { Invoke-TestAccess Grant } '*run*'
    Set-TestRun -AgeMinutes -10
    Expect-Error { Invoke-TestAccess Grant } '*run*'
    Set-TestRun
    $workflow.properties.state = 'Disabled'
    Expect-Error { Invoke-TestAccess Grant } '*expiry workflow*'
    $workflow.properties.state = 'Enabled'
    $workflow.identity.principalId = $fake.agentId
    Expect-Error { Invoke-TestAccess Grant } '*expiry identity*'
    $workflow.identity.principalId = $fake.watchdogId
    $savedExpression = $actions.ExpireLab.expression
    $actions.ExpireLab.expression = '@true()'
    Expect-Error { Invoke-TestAccess Grant } '*expiry workflow*'
    $actions.ExpireLab.expression = $savedExpression
    $rights = $fake.objects[$assignments[0].properties.roleDefinitionId].properties.permissions[0]
    $savedActions = $rights.actions
    $rights.actions += '*'
    Expect-Error { Invoke-TestAccess Grant } '*expiry permissions*'
    $rights.actions = $savedActions
    $fake.budgetFailure = $true
    Expect-Error { Invoke-TestAccess Grant } '*Mock budget*'
    $fake.budgetFailure = $false
    $fake.extraPrincipal = $fake.watchdogId
    Expect-Error { Invoke-TestAccess Grant } '*assignment*'
    $fake.extraPrincipal = ''
    Assert-Test ((Read-Control).phase -eq 'Prepared' -and !$fake.objects[$paths.Fic] -and
        !@(Get-TestAssignments $fake.agentId).Count) 'Failed gates opened access'

    $null = Invoke-TestAccess Grant
    $writes = @($fake.calls | Where-Object { $_ -like 'PUT *' })
    Assert-Test ($writes[-1] -eq "PUT $($paths.Fic)" -and (Read-Control).phase -eq 'Active' -and
        @(Get-TestAssignments $fake.agentId).Count -eq 1 -and $fake.objects[$paths.Assignments.Group.id]) 'Unsafe grant'
    $null = Invoke-TestAccess Audit
    $fake.objects[$paths.Lab].tags.hpcExpiry='0'
    Expect-Error { Invoke-TestAccess Audit } '*expiry*'
    $fake.objects[$paths.Lab].tags.hpcExpiry=[string]$first.expiresUnix
    $fake.extraPrincipal = $fake.agentId
    Expect-Error { Invoke-TestAccess Audit } '*assignment*'
    $fake.extraPrincipal = ''
    $fake.budgetFailure = $true
    Expect-Error { Invoke-TestAccess Audit } '*Mock budget*'
    $fake.budgetFailure = $false
    Set-TestRun -Status Failed
    Expect-Error { Invoke-TestAccess Audit } '*run*'

    # Neither a broken watchdog nor failed cost checks may prevent revocation.
    $fake.budgetFailure = $true
    $null = Invoke-TestAccess Revoke
    Assert-Test ((Read-Control).phase -eq 'Revoked' -and !$fake.objects[$paths.Identity] -and
        !$fake.objects[$paths.Fic] -and !@(Get-TestAssignments $fake.agentId).Count -and
        $fake.objects[$fake.workflow] -and $fake.objects[$paths.Guard]) 'Revocation or protection failed'
    Expect-Error { Invoke-TestAccess VerifyCleanup } '*lab*'
    Expect-Error { Invoke-TestAccess Cleanup } '*keep policy*'
    Remove-TestTree $paths.Identity
    Remove-TestTree $paths.Lab
    $null = Invoke-TestAccess VerifyCleanup
    $null = Invoke-TestAccess Cleanup
    Assert-Test ((Read-Control).phase -eq 'Cleaned' -and !$fake.objects.Count) 'Control objects remain'
    $http = @($fake.calls | Where-Object { $_ -match '^(PUT|DELETE|GET) ' })
    Write-Host "PASS VisualStudio50 administrator lifecycle and independent watchdog gates with $($http.Count) simulated ARM requests"
    Test-CompletedExpiry $options
} finally { Remove-Item -LiteralPath $root -Force -Recurse }
