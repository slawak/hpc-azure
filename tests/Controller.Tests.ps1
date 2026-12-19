# Run the real CLI entry point with fixture Terraform/az functions in an isolated copy.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$null = New-Item -ItemType Directory $root
$entry = Join-Path $root 'Invoke-Lab.ps1'
$sub = [guid]::NewGuid().ToString()
$secret = [guid]::NewGuid().ToString()
$fixture = @{
    lab = @{value=@{lab_id='lab-1234';subscription_id=$sub;sql_fqdn='lab.database.windows.net'
        resource_group='rg-lab';head_principal_id=[guid]::NewGuid().ToString()
        vm_names=@{HN01='lab-1234-hn01';CN01='lab-1234-cn01';CN02='lab-1234-cn02'}}}
    credentials = @{sensitive=$true;value=@{job_password=$secret}}
}
$cli = @{id=$sub;environmentName='AzureCloud'}
$clientId = [guid]::NewGuid().ToString()
function terraform {
    if ($args[-2] -ne 'output' -or $args[-1] -ne '-json') { throw 'Unexpected Terraform command.' }
    $global:LASTEXITCODE=0
    $fixture | ConvertTo-Json -Depth 7
}
function az {
    $global:LASTEXITCODE=0
    switch ($args[0]) {
        'account' { $cli | ConvertTo-Json }
        'ad' { if ($directoryUnavailable) { throw 'Directory not available' }; $clientId }
        default { throw 'Unexpected CLI command.' }
    }
}
function Expect-Failure([scriptblock]$Block,[string]$Pattern) {
    try { & $Block } catch { if ($_.Exception.Message -like $Pattern) { return }; throw }
    throw "Expected $Pattern"
}
try {
    Copy-Item "$PSScriptRoot/../Invoke-Lab.ps1" $entry
    Copy-Item "$PSScriptRoot/../src" $root -Recurse
    # Replace the actual workflow only in the temporary copy. No calls to Azure.
    Add-Content -LiteralPath "$root/src/Workflow.ps1" -Value @'
function Invoke-LabWorkflow {
    param($Context,$Action)
    if ($Context.Credentials.job_password -ne $secret -or $Context.HeadClientId -ne $expectedClient) {
        throw 'Controller wiring mismatch.'
    }
    if ($Action -eq 'Install') { Set-LabPhase $Context 'v1' }
}
'@
    $env:TF_LOG = $env:TF_LOG_PATH = $env:AZURE_CORE_LOG_LEVEL = $null
    $install = @{Action='Install';LabId='lab-1234';AcceptHpcLicense=$true}
    Expect-Failure { & $entry -Action All -LabId lab-1234 } '*-AcceptHpcLicense*'
    Expect-Failure { & $entry -Action Test -LabId lab-1234 } '*No journal*'
    $env:TF_LOG='trace'
    Expect-Failure { & $entry @install } '*Disable debug*'
    $env:TF_LOG=$null
    $cli.id='wrong'
    Expect-Failure { & $entry @install } '*subscription*'
    $cli.id=$sub
    $fixture.credentials.sensitive=$false
    Expect-Failure { & $entry @install } '*sensitive*'
    $fixture.credentials.sensitive=$true
    $directoryUnavailable=$true
    $expectedClient=''
    & $entry @install
    $directoryUnavailable=$false
    $expectedClient=$clientId
    & $entry -Action Test -LabId lab-1234
    $directoryUnavailable=$true
    & $entry -Action Test -LabId lab-1234
    $dir = "$root/.lab/lab-1234"
    if ((Get-Content -Raw "$dir/state.json").Contains($secret)) { throw 'Secret persisted.' }
    Set-Content "$dir/pending.json" '{}'
    Expect-Failure { & $entry @install } '*Unresolved*'
    Remove-Item "$dir/pending.json"
    $fixture.lab.value.head_principal_id = [guid]::NewGuid().ToString()
    Expect-Failure { & $entry @install } '*Different resources*'
    Write-Host 'PASS CLI guardrails, journal re-open, pending operation and resource replacement'
} finally { Remove-Item -LiteralPath $root -Recurse -Force }
