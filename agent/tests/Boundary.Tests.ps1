#requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=[IO.Directory]::CreateTempSubdirectory('boundary-').FullName
$spec=@{tenantId=[guid]::NewGuid().ToString();subscriptionId=[guid]::NewGuid().ToString()
    labId='lab-12345678';resourceGroup='rg-lab-12345678';controlResourceGroup='rg-hpcctl-abcdef12'
    clientId=[guid]::NewGuid().ToString();profile='Infra';location='westeurope';vmIds=@{};headId=[guid]::NewGuid().ToString()}
foreach ($node in 'DC01','HN01','CN01','CN02') { $spec.vmIds[$node]=[guid]::NewGuid().ToString() }
$env:ARM_SUBSCRIPTION_ID=$spec.subscriptionId
$env:ARM_TENANT_ID=$spec.tenantId
$env:ARM_CLIENT_ID=$spec.clientId
function az {
    if ($args[0] -ne 'account' -or $args[1] -ne 'get-access-token') { throw 'Unexpected command.' }
    $global:LASTEXITCODE=0
    return 'mock'
}
function Invoke-WebRequest {
    param($Uri,$Method,$Authentication,$Token,$MaximumRedirection,$SkipHttpErrorCheck,$TimeoutSec,$Verbose,$Debug)
    if ($Method -ne 'GET' -or $MaximumRedirection -ne 0 -or $Token -isnot [securestring]) { throw 'Unexpected request.' }
    $id=([uri]$Uri).AbsolutePath
    $probe = if ($spec['authentication'] -ceq 'LocalCertificate') { $spec.boundaryResourceGroup } else { $spec.controlResourceGroup }
    if ($id.EndsWith("/$probe")) {
        return @{StatusCode=$http;Content='{"error":{"code":"AuthorizationFailed"}}'}
    }
    if ($id.Contains("/$($spec.controlResourceGroup)/providers/")) {
        $code=if ($id -like $allowedRead) {200} else {403}
        return @{StatusCode=$code;Content='{"error":{"code":"AuthorizationFailed"}}'}
    }
    if ($id.EndsWith('/instanceView')) {
        return @{StatusCode=$viewHttp;Content=[Text.Encoding]::UTF8.GetBytes('{"statuses":[{"code":"PowerState/running"}]}')}
    }
    $body=@{id=$id;location=$spec.location}
    if ($spec['authentication'] -ceq 'LocalCertificate') {
        if (!$id.EndsWith("/$($spec.resourceGroup)")) { throw 'Expected to read the exact deployment group.' }
        $body.tags=@{hpcLease=$spec.localLease;hpcLab=$spec.labId}
    }
    if ($spec['edition']) {
        $body.tags=@{hpcLease='abcdef12-d4bf-4e45-a28b-249a853ead6b';hpcLab=$spec.labId;hpcExpiry=$expiry}
    }
    if ($id.Contains('/virtualMachines/')) {
        $node=$id.Split('-')[-1].ToUpperInvariant()
        $body.properties=@{vmId=$spec.vmIds[$node];osProfile=@{computerName=$node}}
        if ($node -eq 'HN01') { $body.identity=@{principalId=$principal} }
    }
    return @{StatusCode=200; Content=($body|ConvertTo-Json -Depth 6)}
}
function Test-Smoke($MustFail) {
    $spec|ConvertTo-Json -Depth 5|Set-Content "$root/manifest.json"
    try { & "$PSScriptRoot/../access/Test-AgentBoundary.ps1" -Manifest "$root/manifest.json" }
    catch {
        if ($MustFail -and $_.Exception.Message -like $MustFail) { return }
        throw
    }
    if ($MustFail) { throw 'Accepted excessive rights, replaced VM or missing denial.' }
}
try {
    foreach ($http in 200,404,401,500) { Test-Smoke '*explicit authorization*' }
    $http=403
    Test-Smoke
    $spec.authentication='LocalCertificate'
    $spec.resourceGroup='rg-hpc-test-05'
    $spec.boundaryResourceGroup='rg-hpc-test-probe'
    $spec.localLease=[guid]::NewGuid().ToString()
    Test-Smoke
    $http=200
    Test-Smoke '*explicit authorization denial on the probe group*'
    $http=403
    $spec.Remove('authentication')
    $spec.resourceGroup='rg-lab-12345678'
    $spec.edition='VisualStudio50'
    $deadline=[datetimeoffset]::UtcNow.AddHours(1)
    $spec.expiresUtc=$deadline.UtcDateTime.ToString('o')
    $expiry=[string]$deadline.ToUnixTimeSeconds()
    $allowedRead='none'
    Test-Smoke
    foreach ($allowedRead in '*/Microsoft.Logic/*','*/Microsoft.ManagedIdentity/*') {
        Test-Smoke '*explicit authorization*'
    }
    $allowedRead='none'
    $expiry='0'
    Test-Smoke '*deadline*'
    $spec.Remove('edition')
    $spec.profile='Operate'
    $principal=$spec.headId
    $viewHttp=403
    Test-Smoke '*Cannot read VM instanceView*'
    $viewHttp=200
    Test-Smoke
    $principal=[guid]::NewGuid().ToString()
    Test-Smoke '*head identity changed*'
    # Separate local timer with no Azure client, verify revocation even when wait fails.
    Copy-Item "$PSScriptRoot/../access/Open-AgentWindow.ps1" $root
    Set-Content "$root/Invoke-AgentAccess.ps1" @'
param($Action,$Directory,$ConfirmLab,[switch]$AcknowledgeGuestControl,[switch]$AcknowledgeInfrastructureControl)
$actions.Add($Action)
@{phase='Active'}
'@
    function Start-Sleep { param($Seconds); if ($Seconds -ne 60) { throw 'Duration mismatch' }; throw 'simulated interruption' }
    $actions=[Collections.Generic.List[string]]::new()
    try { $null = & "$root/Open-AgentWindow.ps1" -Directory $root -ConfirmLab $spec.labId -Minutes 1 -AcknowledgeGuestControl }
    catch { if ($_.Exception.Message -ne 'simulated interruption') { throw } }
    if (($actions -join ',') -ne 'Grant,Revoke,Audit') { throw 'No timer cleanup.' }
    Write-Host 'PASS simulated ARM boundary, head principal and interrupted admin timer.'
} finally { Remove-Item -Recurse -Force -LiteralPath $root }
