#requires -Version 7.4
# Operator frontend for Terraform output. No MCM deployment and no HPC setup here.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InventoryPath,
    [Parameter(Mandatory)][string]$RuntimePath,
    [Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{32}\z')][string]$RunId,
    [Parameter(Mandatory)][string]$ConfirmLab,
    [long]$Run10Deadline=0
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($env:TF_LOG -or $env:TF_LOG_PATH -or $env:AZURE_CORE_LOG_LEVEL -eq 'debug' -or
    $DebugPreference -ne 'SilentlyContinue') { throw 'Disable tracing before reading secrets.' }
. "$PSScriptRoot/../src/Azure.ps1"
. "$PSScriptRoot/../src/Workflow.ps1"
. "$PSScriptRoot/common/Plan.ps1"
. "$PSScriptRoot/bootstrap/Controller.ps1"
. "$PSScriptRoot/common/Operator.ps1"

$InventoryPath = Assert-McmPrivatePath $InventoryPath
$dir = Assert-McmPrivatePath $RuntimePath -Directory
$tf = Get-Content -LiteralPath $InventoryPath -Raw | ConvertFrom-Json
$lab = $tf.lab.value
$run10=$Run10Deadline -ne 0
if ($run10) {
    $now=[datetimeoffset]::UtcNow.ToUnixTimeSeconds()
    if ($Run10Deadline -le $now -or $Run10Deadline -gt $now+172800) { throw 'Invalid Run 10 directory lifetime.' }
}
Assert-McmInventory $lab -Run10:$run10
if ($ConfirmLab -cne $lab.lab_id -or $RunId -cnotmatch '^[a-f0-9]{32}\z' -or
    $tf.credentials.sensitive -ne $true) { throw 'Check lab confirmation, run ID and credentials.' }
foreach ($key in 'dsrm','join','job','setup','mcm_join','mcm_admin') {
    if ($tf.credentials.value."$($key)_password".Length -lt 20) { throw "Missing $key password." }
}
$account = az account show -o json --only-show-errors | ConvertFrom-Json
if ($LASTEXITCODE -or $account.id -ne $lab.subscription_id -or $account.environmentName -ne 'AzureCloud') {
    throw 'Select the Terraform subscription in the public Azure cloud first.'
}
# The shared Get-PhaseConfig also reads these fields for AD actions.
$lab | Add-Member -NotePropertyMembers @{sql_admin='';head_principal_id=''}
$lock = [IO.File]::Open("$dir/controller.lock",'OpenOrCreate','ReadWrite','None')
try {
    $ctx = @{
        Run10Deadline=$Run10Deadline; Directory=$dir; Lab=$lab; Transport=@{}; Credentials=$tf.credentials.value; HeadClientId=''
        Journal=@{phase='joining'; done=@(); restart=@{}; certs=@{}; recipients=@{}}
    }
    $binding = Get-McmDomainBinding $lab $RunId
    $ctx.Journal.binding = $binding
    foreach ($path in 'pending.json','state.new','pki/pending.json','pki/state.new') {
        if (Test-Path -LiteralPath (Join-Path $dir $path)) { throw 'Reconcile pending operations before resuming.' }
    }
    if (Test-Path -LiteralPath "$dir/state.json") {
        $ctx.Journal = Get-Content -Raw -LiteralPath "$dir/state.json" | ConvertFrom-Json -AsHashtable
        if ($ctx.Journal.binding -cne $binding) { throw 'Wrong lab, RunId or replacement VM.' }
    } else {
        if (Get-ChildItem -LiteralPath $dir -Force | Where-Object Name -ne 'controller.lock') {
            throw 'Start in an empty private runtime directory.'
        }
        Save-LabJournal $ctx
    }
    Assert-LabAzureInventory $lab
    if ($ctx.Journal.phase -eq 'joining') {
        Invoke-LabStep $ctx DC01 Promote ad -Once
        Complete-DomainRestart $ctx DC01
        Invoke-LabStep $ctx DC01 Directory ad -Once
        foreach ($node in 'HN01','CN01','CN02') {
            Invoke-LabStep $ctx $node Bootstrap ad -Once
            Invoke-LabStep $ctx $node DomainJoin ad -Once
            Complete-DomainRestart $ctx $node
            Invoke-LabStep $ctx $node Member ad -Once
        }
        Invoke-LabStep $ctx DC01 Seal ad -Once
        Set-LabPhase $ctx 'site'
    }
    Initialize-McmMembers $ctx
    Confirm-LabDomain $ctx
    if (!$run10) { Export-McmAccess $ctx $RunId }
    Set-LabPhase $ctx 'domain'
    if ($run10) { Write-Host "Run 10 directory sealed."; return }
    Write-Host "Domain sealed. Transfer only the three access CMS files to the protected CM01 drop."
} finally { $lock.Dispose() }
