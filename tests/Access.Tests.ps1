#requires -Version 7.4
# Execute both administrator CLIs with synthetic ARM responses. No login, network or real IDs.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root = [IO.Directory]::CreateTempSubdirectory('hpc-grant-').FullName
Copy-Item -Recurse "$PSScriptRoot/../access" -Destination $root
$access = Join-Path $root access
$admin = Join-Path $access 'Invoke-AgentAccess.ps1'
$new = Join-Path $access 'New-AgentAccess.ps1'
$subject='repo:example@123/hpc@456:environment:hpc-lab'
function Assert-Test($ok,$msg) { if (!$ok) { throw $msg } }
function Expect-Error($task,$pattern) {
    try { & $task } catch { if ($_.Exception.Message -like $pattern) { return }; throw }
    throw "Expected error $pattern"
}

# Patch ONLY the copy. A fixed token can never reach a real server.
Add-Content -LiteralPath "$access/Access.Arm.ps1" -Value @'
function Connect-BootstrapAccount($Plan) {
    $script:ApprovalSubscription = "/subscriptions/$($Plan.subscriptionId)"
    $script:AdminBearer = ConvertTo-SecureString 'test' -AsPlainText -Force
}
function Start-Sleep { param($Seconds) }
function Invoke-WebRequest {
    param($Method,$Uri,$Authentication,$Token,$MaximumRedirection,$SkipHttpErrorCheck,$TimeoutSec,
        $ErrorAction,$Verbose,$Debug,$Body,$ContentType)
    $u = [uri]$Uri
    if ($u.Host -ne 'management.azure.com' -or $u.Scheme -ne 'https' -or $MaximumRedirection -ne 0 -or
        $Authentication -ne 'Bearer' -or $Token -isnot [securestring]) { throw 'Invalid HTTP parameters.' }
    $key = $u.AbsolutePath
    $fake.calls.Add("$Method $key")
    $status = 200
    $response = @{}
    if ($Method -eq 'GET') {
        if ($key.EndsWith('/locations')) { $response.value = @(@{name='westeurope'}) }
        elseif ($key -match '/providers/Microsoft\\?\.[a-z]+$') { $response.registrationState='Registered' }
        elseif ($key.EndsWith('/policyExemptions')) {
            $response.value = @()
            if ($fake.exempt) { $response.value = @(@{properties=@{policyAssignmentId=$paths.Guard}}) }
        }
        elseif ($key.EndsWith('/roleAssignments')) {
            if ([uri]::UnescapeDataString($u.Query).Contains("principalId eq '$($fake.head)'")) {
                $response.value = @()
                if ($fake.headAccess) { $response.value += @{id='excess'} }
            } else {
            if (![uri]::UnescapeDataString($u.Query).Contains("principalId eq '$($record.principalId)'")) { throw 'Missing principal filter' }
            $response.value = @($fake.objects.Values | Where-Object { $_.id -match '/roleAssignments/' })
            if ($fake.extra) { $response.value += @{id='foreign'} }
            }
        }
        elseif ($key.EndsWith('/federatedIdentityCredentials')) {
            $response.value = @($fake.objects.Values | Where-Object { $_.id -match '/federatedIdentityCredentials/' })
        }
        elseif ($key.EndsWith('/resources')) {
            $response.value = @()
            if ($fake.populated) { $response.value += @{id='other'} }
        }
        elseif ($fake.objects[$key]) { $response=$fake.objects[$key] }
        else { $status=404 }
    } elseif ($Method -eq 'DELETE') {
        $fake.objects.Remove($key)
    } elseif ($Method -eq 'PUT') {
        $response=[Text.Encoding]::UTF8.GetString($Body) | ConvertFrom-Json -AsHashtable -Depth 80
        $response.id=$key
        if ($key -eq $paths.Identity) {
            $response.properties=@{tenantId=$record.tenantId;principalId=[guid]::NewGuid().ToString();clientId=[guid]::NewGuid().ToString()}
        }
        if ($key -match '/roleAssignments/') {
            $response.properties.scope=$key.Split('/providers/Microsoft.Authorization/roleAssignments/')[0]
        }
        if ($key -eq $paths.Probe) {
            $response=@{error=@{code='RequestDisallowedByPolicy';additionalInfo=@(@{info=@{policyAssignmentId=$paths.Guard}})}}
            $status=403
            if ($fake.wrongDeny) { $response.error.additionalInfo[0].info.policyAssignmentId='other' }
        } elseif ($key -eq $paths.Fic -and $fake.interrupt) {
            $fake.objects[$key]=$response
            throw 'Lost FIC reply'
        } else { $fake.objects[$key]=$response }
    } else { throw 'Unexpected method.' }
    return @{StatusCode=$status;Content=($response | ConvertTo-Json -Depth 80 -Compress)}
}
'@

function Invoke-TestAccess($Action) {
    & $admin -Directory $folder -Action $Action -ConfirmLab $proposal.labId -AcknowledgeGuestControl -AcknowledgeInfrastructureControl
}
function Read-Control { Get-Content -Raw "$folder/control.json" | ConvertFrom-Json -AsHashtable }
function Get-FakeAzure {
    @{objects=@{}; calls=[Collections.Generic.List[string]]::new(); extra=$false; exempt=$false
      head=[guid]::NewGuid().ToString();headAccess=$false;wrongDeny=$false;populated=$false;interrupt=$false}
}
try {
    $options = @{TenantId=[guid]::NewGuid();SubscriptionId=[guid]::NewGuid();Location='westeurope';Subject=$subject}
    foreach ($bad in 'repo:org/name:pull_request','repo:org/name:environment:*','repo:org@1/name:environment:lab','repo:org/name:ref:refs/heads/main') {
        $wrong = $options.Clone()
        $wrong.Subject = $bad
        Expect-Error { & $new @wrong -ExistingLabId 'ab-01234567' -Directory "$root/invalid" } '*subject*'
    }
    Expect-Error { & $new @options -NewPrefix '../abc' -VmSizes Standard_D4s_v5 -Directory "$root/invalid" } '*Invalid control*'
    foreach ($profileName in 'Infra','Operate','Interrupted') {
        $folder = Join-Path $root $profileName
        $fake = Get-FakeAzure
        $building = $profileName -ne 'Operate'
        if ($building) {
            $proposal = & $new @options -NewPrefix 'hpctest' -VmSizes Standard_D4s_v5 -Directory $folder
        } else {
            $proposal = & $new @options -ExistingLabId 'hpctest-12345678' -Directory $folder
        }
        $definition = Get-Content -Raw "$folder/role.preview.json" | ConvertFrom-Json -AsHashtable
        $actions = $definition.properties.permissions[0].actions
        Assert-Test ($actions.Count -eq $(if ($building) {71} else {5})) 'Incorrect role count'
        $record = Read-Control
        . "$access/Access.Model.ps1"
        $paths = Get-AccessPaths $record
        if (!$building) {
            $fake.objects[$paths.Lab]=@{id=$paths.Lab;location='westeurope'}
            foreach ($node in $paths.Assignments.Keys) {
                $id = $paths.Assignments[$node].scope
                $fake.objects[$id]=@{id=$id;location='westeurope';properties=@{
                    vmId=[guid]::NewGuid().ToString();osProfile=@{computerName=$node};provisioningState='Succeeded'
                }}
                if ($node -eq 'HN01') {
                    $fake.objects[$id].identity=@{type='SystemAssigned';tenantId=$record.tenantId;principalId=$fake.head}
                }
            }
        } else {
            $fake.objects[$paths.Lab]=@{id=$paths.Lab;location='westeurope'}
            Expect-Error { Invoke-TestAccess Prepare } '*fresh resource group*'
            $fake.objects.Remove($paths.Lab)
        }
        Expect-Error { & $admin -Directory $folder -Action Prepare -ConfirmLab wrong } '*exact lab*'
        $null = & $admin -Directory $folder -Action Prepare -ConfirmLab $proposal.labId -WhatIf
        Assert-Test ((Read-Control).phase -eq 'Planned') 'WhatIf made changes'
        $null = Invoke-TestAccess Prepare
        $null = Invoke-TestAccess Prepare
        Assert-Test ((Read-Control).phase -eq 'Prepared' -and !$fake.objects[$paths.Fic]) 'Premature access'
        $null = Invoke-TestAccess Audit
        $manifest=Get-Content -Raw "$folder/agent.json" | ConvertFrom-Json -AsHashtable
        Assert-Test (!$manifest['grants'] -and $manifest.subject -ceq $subject) 'Manifest leakage'
        Expect-Error { & $admin -Directory $folder -Action Grant -ConfirmLab $proposal.labId } '*acknowledgement*'
        $fake.extra=$true
        Expect-Error { Invoke-TestAccess Grant } '*assignment count*'
        $fake.extra=$false
        $fake.objects[$paths.Role].properties.permissions[0].actions += '*'
        Expect-Error { Invoke-TestAccess Grant } '*role allowlist*'
        $fake.objects[$paths.Role].properties.permissions[0].actions=$actions
        if ($building) {
            $fake.populated=$true
            Expect-Error { Invoke-TestAccess Grant } '*empty*'
            $fake.populated=$false
            $fake.exempt=$true
            Expect-Error { Invoke-TestAccess Grant } '*exemption*'
            $fake.exempt=$false
            $fake.wrongDeny=$true
            Expect-Error { Invoke-TestAccess Grant } '*expected deny*'
            $fake.wrongDeny=$false
            $fake.objects[$paths.Guard].properties.enforcementMode='DoNotEnforce'
            Expect-Error { Invoke-TestAccess Grant } '*not enforced*'
            $fake.objects[$paths.Guard].properties.enforcementMode='Default'
        } else {
            $vm = $fake.objects[$paths.Assignments['DC01'].scope]
            $fake.headAccess=$true
            Expect-Error { Invoke-TestAccess Grant } '*Azure RBAC grants*'
            $fake.headAccess=$false
            $backup=$vm.properties.vmId
            $vm.properties.vmId=[guid]::NewGuid().ToString()
            Expect-Error { Invoke-TestAccess Grant } '*VM replaced*'
            $vm.properties.vmId=$backup
        }
        if ($profileName -eq 'Interrupted') {
            $fake.interrupt=$true
            Expect-Error { Invoke-TestAccess Grant } '*interrupted*'
            Assert-Test ((Read-Control).phase -eq 'Revoked' -and !$fake.objects[$paths.Fic]) 'No automatic revocation'
        } else {
            $null = Invoke-TestAccess Grant
            $assignment = $fake.objects[@($paths.Assignments.Values)[0].id]
            $short = "/providers/Microsoft.Authorization/roleDefinitions/$($record.role)"
            $assignment.properties.roleDefinitionId='/subscriptions/' + [guid]::NewGuid().ToString() + $short
            Expect-Error { Invoke-TestAccess Audit } '*unexpected role*'
            $assignment.properties.roleDefinitionId=$short
            $null = Invoke-TestAccess Audit
            Assert-Test ((Read-Control).phase -eq 'Active' -and $fake.objects[$paths.Fic]) 'Expected activation'
            $puts=@($fake.calls | Where-Object { $_ -like 'PUT *' })
            Assert-Test ($puts[-1] -eq "PUT $($paths.Fic)") 'FIC was not last'
            $fake.objects[$paths.Fic].properties.subject = 'foreign'
            Expect-Error { Invoke-TestAccess Audit } '*OIDC*'
            $null=Invoke-TestAccess Revoke
        }
        $null=Invoke-TestAccess Revoke
        $null=Invoke-TestAccess Audit
        Assert-Test (!$fake.objects[$paths.Identity] -and !$fake.objects[$paths.Fic]) 'Stale identity'
        if ($building) {
            Expect-Error { Invoke-TestAccess Cleanup } '*keep policy*'
            $fake.objects.Remove($paths.Lab) # Simulate externally completed, explicitly approved deletion.
            $fake.objects.Remove($paths.Guard)
        } else { Expect-Error { Invoke-TestAccess DestroyLab } '*restricted*' }
        $null=Invoke-TestAccess Cleanup
        Assert-Test ((Read-Control).phase -eq 'Cleaned' -and !$fake.objects[$paths.Role] -and
            !$fake.objects[$paths.Control]) 'Control residue'
        if (!$building) { Assert-Test ($fake.objects.ContainsKey($paths.Lab)) 'Operate removed existing lab' }
        Write-Host "PASS $profileName administrator lifecycle with $($fake.calls.Count) simulated ARM requests"
    }
} finally { Remove-Item -LiteralPath $root -Force -Recurse }
