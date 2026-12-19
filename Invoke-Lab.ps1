#requires -Version 7.4
<#
.SYNOPSIS
    Configure the three VMs from Terraform state, rotate the lab certificate and test both nodes.
.EXAMPLE
    ./Invoke-Lab.ps1 -Action All -LabId $lab.lab_id -AcceptHpcLicense
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Install','Test','Rotate','Rollback','Retire','All')][string]$Action,
    [Parameter(Mandatory)][ValidatePattern('^[a-z0-9-]{3,48}$')][string]$LabId,
    [switch]$AcceptHpcLicense
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($Action -in 'All','Install' -and !$AcceptHpcLicense) {
    throw 'Review the HPC Pack 2019 terms first. Install and All require -AcceptHpcLicense.'
}
if ($env:TF_LOG -or $env:TF_LOG_PATH -or $env:AZURE_CORE_LOG_LEVEL -eq 'debug' -or
    $DebugPreference -ne 'SilentlyContinue') {
    throw 'Disable debug/trace logs before reading credentials.'
}
. "$PSScriptRoot/src/Azure.ps1"
. "$PSScriptRoot/src/Certificates.ps1"
. "$PSScriptRoot/src/Workflow.ps1"
$raw = terraform "-chdir=$PSScriptRoot/infra" output -json
if ($LASTEXITCODE) { throw 'Cannot read Terraform output.' }
$tf = ($raw -join [Environment]::NewLine) | ConvertFrom-Json
$raw = $null
$lab = $tf.lab.value
if (!$tf.credentials.sensitive -or $lab.lab_id -cne $LabId -or
    $lab.subscription_id -notmatch '^[0-9a-f-]{36}$' -or
    (@($lab.vm_names.PSObject.Properties.Name | Sort-Object) -join ',') -cne 'CN01,CN02,HN01') {
    throw 'Expected the selected lab, three VMs and a sensitive credentials output.'
}
foreach ($node in 'HN01','CN01','CN02') {
    if ($lab.vm_names.$node -ne "$LabId-$node") { throw 'Terraform inventory mismatch.' }
}
$account = (az account show --only-show-errors --output json) -join [Environment]::NewLine | ConvertFrom-Json
if ($LASTEXITCODE -or $account.id -ne $lab.subscription_id -or $account.environmentName -ne 'AzureCloud') {
    throw 'Select the Terraform subscription in the public Azure cloud first.'
}
$dir = Join-Path $PSScriptRoot ".lab/$LabId"
$null = New-Item -ItemType Directory -Force -Path $dir
if (!$IsWindows) {
    [IO.File]::SetUnixFileMode($dir,[IO.UnixFileMode]'UserRead,UserWrite,UserExecute')
}
$lock = [IO.File]::Open((Join-Path $dir 'controller.lock'),'OpenOrCreate','ReadWrite','None')
try {
    $context = @{
        Directory=$dir; Lab=$lab; Credentials=$tf.credentials.value; Transport=@{}; HeadClientId=''
    }
    $journal = Join-Path $dir 'state.json'
    if (Test-Path -LiteralPath $journal) {
        $state = Get-Content -Raw -LiteralPath $journal | ConvertFrom-Json -AsHashtable
        if ($state.subscription -ne $lab.subscription_id -or $state.group -ne $lab.resource_group -or
            $state.identity -ne $lab.head_principal_id -or $state.sql -ne $lab.sql_fqdn -or $state.lab -cne $LabId) {
            throw 'Different resources or identity. Do not reuse the existing lab journal.'
        }
        $context.Journal = $state
    } else {
        if ($Action -notin 'Install','All') { throw 'No journal. Start with Install.' }
        $context.Journal = @{
            lab=$LabId; subscription=$lab.subscription_id; group=$lab.resource_group
            identity=$lab.head_principal_id; sql=$lab.sql_fqdn
            phase='installing'; done=@(); certs=@{}; recipients=@{}; restart=@{}; drained=$false
        }
        Save-LabJournal $context
    }
    if (Test-Path -LiteralPath (Join-Path $dir 'pending.json')) {
        throw 'Unresolved previous Run Command. Reconcile pending.json as described in README.md.'
    }
    if ($context.Journal['head_client_id']) {
        $context.HeadClientId = ([guid]$context.Journal.head_client_id).ToString()
    } else {
        # Optional read-only lookup. IMDS on HN01 can also identify the client.
        # A caller may have enabled PSNativeCommandUseErrorActionPreference.
        # Directory lookup is optional, even in that case.
        try {
            $appId = az ad sp show --id $lab.head_principal_id --query appId -o tsv --only-show-errors 2>$null
        } catch { $appId = $null }
        if ($appId -and !$LASTEXITCODE) {
            $context.HeadClientId = ([guid]$appId).ToString()
            $context.Journal.head_client_id = $context.HeadClientId
            Save-LabJournal $context
        }
    }
    Invoke-LabWorkflow -Context $context -Action $Action
    Write-Host "Completed $Action. State $($context.Journal.phase). Evidence in .lab/$LabId/evidence.jsonl."
} finally {
    $lock.Dispose()
    $tf = $null
    $context = $null
}

