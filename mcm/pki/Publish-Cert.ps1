#requires -Version 7.4
# Run only on the trusted operator. Keep both paths outside the package source.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InventoryPath,
    [Parameter(Mandatory)][string]$RuntimePath,
    [Parameter(Mandatory)][ValidatePattern('\A[a-f0-9]{32}\z')][string]$RunId,
    [Parameter(Mandatory)][ValidateSet('Probe','Issue')][string]$Phase,
    [switch]$ConfirmProbePassed,
    [switch]$SelfSignedV1
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($env:TF_LOG -or $env:TF_LOG_PATH -or $env:AZURE_CORE_LOG_LEVEL -eq 'debug' -or
    $DebugPreference -ne 'SilentlyContinue') { throw 'Disable tracing before reading secrets.' }
if (($Phase -eq 'Issue') -ne [bool]$ConfirmProbePassed -or ($Phase -eq 'Probe' -and $SelfSignedV1)) {
    throw 'Issue requires -ConfirmProbePassed after all three MCM Probe receipts. Select the v1 mode only at Issue.'
}
. "$PSScriptRoot/../../src/Azure.ps1"
. "$PSScriptRoot/../../src/Certificates.ps1"
. "$PSScriptRoot/../../src/Workflow.ps1"
. "$PSScriptRoot/Bridge.ps1"
. "$PSScriptRoot/../common/Plan.ps1"
. "$PSScriptRoot/../common/Operator.ps1"

$InventoryPath = Assert-McmPrivatePath $InventoryPath
$runtime = Assert-McmPrivatePath $RuntimePath -Directory
$tf = Get-Content -Raw -LiteralPath $InventoryPath | ConvertFrom-Json
$lab = $tf.lab.value
Assert-McmInventory $lab
if ($RunId -cnotmatch '\A[a-f0-9]{32}\z' -or !$tf.credentials.sensitive -or $tf.credentials.value.pfx_password.Length -lt 20) {
    throw 'Missing protected Run 08 credentials.'
}
# The shared Get-PhaseConfig reads both Azure SQL fields even for public CA requests.
$lab | Add-Member -NotePropertyName head_principal_id -NotePropertyValue ''
$lab | Add-Member -NotePropertyName sql_admin -NotePropertyValue ''
$binding = Get-McmDomainBinding $lab $RunId
$account = az account show --only-show-errors --output json | ConvertFrom-Json
if ($LASTEXITCODE -or $account.id -ne $lab.subscription_id -or $account.environmentName -ne 'AzureCloud') {
    throw 'Select the Terraform subscription in the public Azure cloud first.'
}
Assert-LabAzureInventory -Lab $lab
$dir = Join-Path $runtime 'pki'
if (!(Test-Path -LiteralPath $dir)) {
    if ($IsWindows) { $null = [IO.Directory]::CreateDirectory($dir) }
    else { $null = [IO.Directory]::CreateDirectory($dir,[IO.UnixFileMode]'UserRead,UserWrite,UserExecute') }
}
$dir = Assert-McmPrivatePath $dir -Directory
$lock = [IO.File]::Open("$runtime/controller.lock",'OpenOrCreate','ReadWrite','None')
try {
    foreach ($path in "$runtime/pending.json","$runtime/state.new","$dir/pending.json","$dir/state.new") {
        if (Test-Path -LiteralPath $path) { throw 'Inspect pending operations first.' }
    }
    $recipients = Get-Content -LiteralPath "$runtime/transport.json" -Raw | ConvertFrom-Json -AsHashtable
    $domain = Get-Content -LiteralPath "$runtime/state.json" -Raw | ConvertFrom-Json -AsHashtable
    if ($domain.phase -cne 'domain' -or $domain.binding -cne $binding) {
        throw 'Require completed domain bootstrap for this exact run and VM set.'
    }
    $pins = Get-McmTransportPins $recipients $lab.lab_id $domain.recipients
    $state = @{
        lab=$lab.lab_id; machines=$binding; run=$RunId; subscription=$lab.subscription_id
        recipients=$pins; phase='domain'; certs=@{}
    }
    if (Test-Path -LiteralPath "$dir/state.json") {
        $saved = Get-Content -Raw -LiteralPath "$dir/state.json" | ConvertFrom-Json -AsHashtable
        foreach ($key in 'lab','machines','run','subscription','recipients','phase') {
            if ($saved[$key] -cne $state[$key]) { throw "Changed CA journal binding ($key)." }
        }
        $state = $saved
    } elseif ($Phase -ne 'Probe') { throw 'Run Probe first.' }
    $ctx = @{
        Lab=$lab; Directory=$dir; Journal=$state; SeparateCa=$true; LocalCrl=$true
        RequestedMode='Adcs'; HeadClientId=''; Credentials=@{pfx_password=$tf.credentials.value.pfx_password}
    }
    $tf = $null
    try {
        Invoke-McmAuthority $ctx $Phase -SelfSignedV1:$SelfSignedV1
        Export-McmEnvelopes $ctx $Phase $recipients
        $digest = & "$PSScriptRoot/Import-CertDrop.ps1" -SourcePath "$dir/out" -Phase $Phase -Measure
        Write-Host "SHA256 $digest"
        Write-Host "Prepared $Phase. Transfer only the indicated encrypted files from pki/out to the per-machine private folders."
    } finally { if ($ctx['Issuer']) { $ctx.Issuer.Dispose() } }
} finally { $lock.Dispose() }
