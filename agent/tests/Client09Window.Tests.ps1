#requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../access/Access.Model.ps1"
. "$PSScriptRoot/../access/LocalHpc.Common.ps1"

function Expect-Stop([scriptblock]$Body,[string]$Pattern) {
    try { & $Body } catch { if ($_.Exception.Message -like $Pattern) { return }; throw }
    throw "Expected stop matching $Pattern."
}

$manifest = @{
    authentication='LocalCertificate'; profile='Infra'; caNode='CA01'; location='swedencentral'
    labId='lab-1234abcd'; subscriptionId='sub'; resourceGroup='rg-test'
    clientVmSize='Standard_D2as_v7'; vmSizes=@('Standard_D4s_v5','Standard_D2as_v7')
}
$now = [datetimeoffset]'2026-12-22T10:00:00Z'
$minutes = @{
    Apply=35; Domain=75; CaTestFirst=65; CaTest=65; Install=85; Test=45; Workloads=30
    ClientInstall=70; ClientTest=65; Rotate=65; SqlSessions=25
}
foreach ($stage in $minutes.Keys) {
    $manifest.localExpiresUtc = $now.AddMinutes($minutes[$stage])
    Assert-Client09Window $manifest $stage $now
    Expect-Stop { Assert-Client09Window $manifest $stage $now.AddSeconds(1) } "*$($minutes[$stage]) minutes*$stage*"
}
$manifest.localExpiresUtc = $now.AddSeconds(1)
foreach ($stage in 'Check','ClientExport','Destroy','ClientCleanup','Plan','Initialize') {
    Assert-Client09Window $manifest $stage $now
}
$prior = $manifest.Clone()
$prior.Remove('clientVmSize')
Assert-Client09Window $prior Install $now

# Test the date as returned by ConvertFrom-Json and as an ISO timestamp.
$fresh = '{"timestamp":"2026-12-22T09:45:01Z"}' | ConvertFrom-Json -AsHashtable
Assert-Client09PlanTime $fresh $now
Assert-Client09PlanTime @{timestamp='2026-12-22T09:45:00.001Z'} $now
foreach ($bad in $null,'not-a-time',12345,'2026-12-22T09:59:59',[datetime]::new(2026,12,22,9,59,59)) {
    Expect-Stop { Assert-Client09PlanTime @{timestamp=$bad} $now } '*plan timestamp*'
}
foreach ($bad in $now.AddMinutes(-15),$now.AddMinutes(-16),$now.AddSeconds(1)) {
    Expect-Stop { Assert-Client09PlanTime @{timestamp=$bad} $now } '*15 minutes old*'
}

# Load the three actual launcher functions without executing its login/bootstrap.
# The fixture has no credentials, no Azure and no Terraform process.
$path = "$PSScriptRoot/../access/Invoke-LocalHpcLab.ps1"
$ast = [Management.Automation.Language.Parser]::ParseFile($path,[ref]$null,[ref]$null)
foreach ($name in 'Get-LabPlanChanges','Invoke-LabApply','Invoke-LabGuestStage') {
    $fn = $ast.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -ceq $name},$true)
    . ([scriptblock]::Create($fn.Extent.Text))
}
$paths = @{Work=[IO.Directory]::CreateTempSubdirectory().FullName}
$plan = Join-Path $paths.Work 'lab.tfplan'
$runtime = $paths.Work
$manifestHash = 'fixture'
$client = $true
$calls = @{apply=0;show=0;guest=0;mutate=$false}
$projection = @{timestamp=[datetimeoffset]::UtcNow.AddMinutes(-16);resource_changes=@()}
function Read-OperatorJson { $review }
function Get-OperatorPath { $plan }
function Invoke-LocalHpcController { $calls.guest++ }
function Invoke-LabTerraform($Arguments,[switch]$ReadJson) {
    switch ($Arguments[0]) {
        'show' {
            if (!$ReadJson -or $Arguments[1] -ne '-json' -or $Arguments[2] -ne $plan) { throw 'Unexpected plan read.' }
            $calls.show++
            if ($calls.mutate) { Set-Content -LiteralPath $plan -Value 'changed' }
            $projection
        }
        'apply' { $calls.apply++ }
        'output' {
            @{subscription_id='sub';resource_group='rg-test';lab_id='lab-1234abcd'
              vm_names=@{CL01='lab-1234abcd-cl01'};private_ips=@{CL01='10.77.0.20'}}
        }
        default { throw 'Unexpected automatic Terraform operation.' }
    }
}
try {
    Set-Content -LiteralPath $plan -Value 'reviewed'
    $review = @{labId=$manifest.labId;manifestSha256=$manifestHash;planSha256=(Get-FileHash $plan).Hash}
    $manifest.localExpiresUtc = [datetimeoffset]::UtcNow.AddHours(1)
    $null = Get-LabPlanChanges $plan -Destroy
    Expect-Stop { Invoke-LabApply } '*15 minutes old*'
    $projection.Remove('timestamp')
    Expect-Stop { Invoke-LabApply } '*plan timestamp*'
    $projection.timestamp = [datetimeoffset]::UtcNow.AddMinutes(-1)
    $manifest.localExpiresUtc = [datetimeoffset]::UtcNow.AddMinutes(21)
    Expect-Stop { Invoke-LabApply } '*35 minutes*'
    Expect-Stop { Invoke-LabGuestStage ClientTest } '*65 minutes*'
    Invoke-LabGuestStage ClientCleanup
    $manifest.localExpiresUtc = [datetimeoffset]::UtcNow.AddHours(2)
    Invoke-LabGuestStage ClientTest
    $calls.mutate = $true
    Expect-Stop { Invoke-LabApply } '*differs*'
    if ($calls.apply -or $calls.guest -ne 2) { throw 'Unsafe action or cleanup blocked.' }
    $calls.mutate = $false
    Set-Content -LiteralPath $plan -Value 'reviewed'
    $null = Invoke-LabApply
    if ($calls.apply -ne 1 -or (Test-Path -LiteralPath $plan)) { throw 'Expected one consumed plan.' }
    # Legacy Apply still accepts its original projection without timestamp.
    $client = $false
    $manifest = $prior
    $projection.Remove('timestamp')
    Set-Content -LiteralPath $plan -Value 'reviewed'
    $null = Invoke-LabApply
    if ($calls.apply -ne 2) { throw 'Legacy Apply regression.' }
} finally { Remove-Item -LiteralPath $paths.Work -Recurse -Force }
Write-Host 'PASS Run 09 admission estimates, cleanup reserve, saved plan TTL, changed plan and legacy Apply.'
