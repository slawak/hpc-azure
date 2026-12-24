#requires -Version 7.4
# Exercise the exact operator entry point in a temporary tree. No CLI or Azure connection.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (!$IsLinux) { Write-Host 'SKIP Run 09 local operator requires Linux'; return }
$root = [IO.Directory]::CreateTempSubdirectory('hpc09-timer-').FullName
$labPaths = @{Operator="$root/operator"; Control="$root/operator/control.json"}
$entry = "$root/examples/Set-Client09Expiry.ps1"
function Require($Condition,$Reason) { if (!$Condition) { throw $Reason } }
function Reject([scriptblock]$Body,$Pattern) {
    try { & $Body } catch { if ($_.Exception.Message -like $Pattern) { return }; throw }
    throw "Expected $Pattern"
}
function New-TestGuid { [guid]::NewGuid().ToString() }
function Save-Plan { Write-LocalHpcFile $labPaths.Control ($record | ConvertTo-Json -Depth 10) }
function Setup-Timer { & $entry @options -Action Setup -AcknowledgeAutoDelete }
function Audit-Timer { & $entry @options -Action Audit }
function Remove-Timer { & $entry @options -Action Remove }

try {
    Copy-Item -Recurse "$PSScriptRoot/../access", "$PSScriptRoot/../examples" $root
    . "$root/access/Access.Model.ps1"
    . "$root/access/Operator.Common.ps1"
    . "$root/access/LocalHpc.Common.ps1"
    $null = [IO.Directory]::CreateDirectory($labPaths.Operator,[IO.UnixFileMode]'UserRead,UserWrite,UserExecute')
    Add-Content "$root/access/LocalHpc.Common.ps1" 'function Get-LocalHpcPaths { $labPaths }'
    Add-Content "$root/access/Access.Arm.ps1" @'
function Connect-BootstrapAccount($Plan) { $cloud.sessions++ }
function Invoke-AdminArm($Method,$Path,$Version,$Body,[switch]$Optional,$PrincipalFilter) {
    $items = $cloud.items
    if ($Method -eq 'GET') {
        if ($Path -eq "$($paths.Subscription)/providers/Microsoft.Logic") { return @{registrationState='Registered'} }
        if ($Path -eq "$($paths.Control)/resources") {
            return @{value=@($items.Values | Where-Object { $_.id.StartsWith("$($paths.Control)/") })}
        }
        if ($Path.EndsWith('/roleAssignments')) {
            if ($PrincipalFilter -ne $cloud.id) { throw 'Wrong principal filter.' }
            return @{value=@($items.Values | Where-Object { $_.id -match '/roleAssignments/' })}
        }
        if ($Path.EndsWith('/runs') -and $Path -eq "$($cloud.workflowId)/runs") { return @{value=$cloud.runs} }
        if ($items[$Path]) { return $items[$Path] }
        if ($Optional) { return }
        throw "Unexpected read $Path"
    }
    $cloud.calls.Add("$Method $Path")
    if ($Method -eq 'DELETE') { $items.Remove($Path); return }
    if ($Method -ne 'PUT' -or $items[$Path]) { throw "Unexpected write $Method $Path" }
    $Body.id=$Path
    if ($Path -eq $workflow) {
        $cloud.workflowId=$Path
        $Body.identity.principalId=$cloud.id
        $Body.identity.tenantId=$plan.tenantId
        $Body.properties.provisioningState='Succeeded'
        $Body.properties.version='0001'
    } elseif ($Path -match '/roleAssignments/') {
        $Body.properties.scope=$Path.Split('/providers/Microsoft.Authorization/roleAssignments/')[0]
    }
    $items[$Path]=$Body | ConvertTo-Json -Depth 60 | ConvertFrom-Json -AsHashtable
}
'@
    $record = @{
        labId='hpcwsl-1234abcd'; format=1; profile='Infra'; authentication='LocalCertificate'; phase='Active'
        caNode='CA01'; location='swedencentral'; clientVmSize='Standard_D2as_v7'
        vmSizes=@('Standard_D4s_v5','Standard_D2as_v7')
        resourceGroup='rg-09-test'; boundaryResourceGroup='rg-probe'
        subscriptionId=New-TestGuid; tenantId=New-TestGuid; principalId=New-TestGuid; clientId=New-TestGuid
        role=New-TestGuid; grants=@{Group=New-TestGuid}; lease=New-TestGuid
        expiresUtc=[datetimeoffset]::UtcNow.AddHours(2).ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
    }
    Save-Plan
    $azure = Get-AccessPaths $record
    $options = @{ConfirmLab=$record.labId;TenantId=$record.tenantId;SubscriptionId=$record.subscriptionId}
    $cloud = @{sessions=0;id=New-TestGuid;items=@{};calls=[Collections.Generic.List[string]]::new();runs=@()}
    $lab = @{id=$azure.Lab;location=$record.location;tags=$azure.Marker.Clone()}
    $cloud.items[$azure.Lab]=$lab
    & $entry @options -Action Setup -AcknowledgeAutoDelete -WhatIf
    Reject { & $entry @options -Action Setup } '*Acknowledge*'
    $record.clientVmSize='Standard_D16s_v5'; Save-Plan
    Reject { Setup-Timer } '*Run 09*'
    $record.clientVmSize='Standard_D2as_v7'
    $record.boundaryResourceGroup=$record.resourceGroup; Save-Plan
    Reject { Setup-Timer } '*distinct*'
    $record.boundaryResourceGroup='rg-probe'; Save-Plan
    Require (!$cloud.sessions -and !(Test-Path "$root/operator/expiry09.json")) 'Preview or validation mutated state.'
    $lab.tags.hpcLease=New-TestGuid
    Reject { Setup-Timer } '*foreign lab*'
    $lab.tags.hpcLease=$record.lease
    $cloud.items[$azure.Control]=@{id=$azure.Control}
    Reject { Setup-Timer } '*fresh control*'
    $cloud.items.Remove($azure.Control)
    Require (!$cloud.calls.Count) 'Unapproved write.'
    $scheduled=Setup-Timer
    $null=Setup-Timer
    $receipt=Read-OperatorJson "$root/operator/expiry09.json"
    $workflow=$scheduled.Workflow
    $role="$($azure.Subscription)/providers/Microsoft.Authorization/roleDefinitions/$($receipt.role)"
    $grant="$($azure.Lab)/providers/Microsoft.Authorization/roleAssignments/$($receipt.grant)"
    $expected=@($azure.Control,$workflow,$role,$grant) | ForEach-Object { "PUT $_" }
    Require (($cloud.calls -join ';') -ceq ($expected -join ';') -and !$scheduled.HealthyRunVerified) 'Unexpected setup.'
    $logic=$cloud.items[$workflow]
    $def=$logic.properties.definition
    $check=$def.actions.ExpireLab
    $delete=$check.actions.DeleteLab
    $uri="https://management.azure.com$($azure.Lab)?api-version=2022-09-01"
    Require ($def.triggers.Count -eq 1 -and $def.triggers.Clock.type -eq 'Recurrence' -and
        $def.triggers.Clock.recurrence.interval -eq 3 -and $def.actions.Count -eq 2 -and
        $def.actions.ReadLab.inputs.method -eq 'GET' -and $def.actions.ReadLab.inputs.uri -ceq $uri -and
        $check.type -eq 'If' -and $check.runAfter.ReadLab[0] -eq 'Succeeded' -and
        $check.expression.Contains($record.lease) -and $check.expression.Contains($record.labId) -and
        $check.expression.Contains($record.expiresUtc) -and $check.expression.Contains($azure.Lab.ToLowerInvariant()) -and
        $delete.inputs.method -eq 'DELETE' -and $delete.inputs.uri -ceq $uri -and
        $delete.inputs.authentication.type -eq 'ManagedServiceIdentity' -and $delete.operationOptions -eq 'DisableAsyncPattern') 'Unsafe workflow.'
    $rights=$cloud.items[$role].properties
    $allowed='Microsoft.Resources/subscriptions/resourceGroups'
    Require (($rights.permissions[0].actions -join ',') -ceq "$allowed/read,$allowed/delete" -and
        ($rights.assignableScopes -join ',') -ceq $azure.Lab -and
        $cloud.items[$grant].properties.principalId -eq $cloud.id) 'Unsafe permissions.'
    Reject { Audit-Timer } '*recent successful run*'
    $cloud.runs=@(@{properties=@{workflow=@{id="$workflow/versions/0001"};status='Succeeded';startTime=[datetime]::UtcNow}})
    Require (Audit-Timer).HealthyRunVerified 'Healthy run rejected.'
    $logic.identity.principalId=New-TestGuid
    Reject { Audit-Timer } '*identity replaced*'
    $logic.identity.principalId=$cloud.id
    $delete.inputs.uri='https://invalid.example'
    Reject { Audit-Timer } '*drift*'
    $delete.inputs.uri=$uri
    $grantProperties=$cloud.items[$grant].properties
    $grantProperties.scope=$azure.Subscription
    Reject { Audit-Timer } '*expiry assignment*'
    $grantProperties.scope=$azure.Lab
    $cloud.items["$($azure.Subscription)/providers/Microsoft.Authorization/roleAssignments/extra"]=@{id='/roleAssignments/extra'}
    Reject { Audit-Timer } '*exactly one*'
    $cloud.items.Remove("$($azure.Subscription)/providers/Microsoft.Authorization/roleAssignments/extra")
    $record.expiresUtc=[datetimeoffset]::UtcNow.AddHours(3).ToString('o'); Save-Plan
    Reject { Setup-Timer } '*receipt*'
    $record.expiresUtc=$scheduled.ExpiresUtc; Save-Plan
    Reject { Remove-Timer } '*Cleanup first*'
    $record.phase='Cleaned'; Save-Plan
    Reject { Remove-Timer } '*lab group is gone*'
    $cloud.items.Remove($azure.Lab)
    $cloud.items[$azure.Control].tags.hpcOwner='foreign'
    Reject { Remove-Timer } '*Foreign expiry*'
    $cloud.items[$azure.Control].tags.hpcOwner='Client09Expiry'
    $other="$($azure.Control)/unrelated"
    $cloud.items[$other]=@{id=$other}
    Reject { Remove-Timer } '*unexpected resources*'
    $cloud.items.Remove($other)
    Require ($cloud.calls.Count -eq 4) 'Audit or negative test mutated resources.'
    $cloud.items.Remove($grant)
    $null=Remove-Timer
    Require ((Remove-Timer).Removed -and !$cloud.items.Count -and $cloud.calls.Count -eq 7) 'Incomplete or repeated cleanup.'
    Write-Host 'PASS local 09 timer, isolated scope, one fixed DELETE, entitlement drift, ownership, health and safe cleanup'
} finally { [IO.Directory]::Delete($root,$true) }
