#requires -Version 7.4
<#
.SYNOPSIS
    Provision a private AD DS forest and three HPC members, rotate the lab certificate and test both nodes.
.EXAMPLE
    ./Invoke-Lab.ps1 -Action All -LabId $lab.lab_id -AcceptHpcLicense
.EXAMPLE
    ./Invoke-Lab.ps1 -Action Domain -LabId $lab.lab_id
    ./Invoke-Lab.ps1 -Action CaTest -LabId $lab.lab_id
    ./Invoke-Lab.ps1 -Action Install -LabId $lab.lab_id -AcceptHpcLicense
.PARAMETER CertificateMode
    Select Adcs for the isolated standalone CA. A pre-install CaTest selects Adcs.
    For the five-VM self-signed proof, explicitly select SelfSigned on Install.
    After v2, CaTest uses a separate CA journal and RotateCa can switch to v3.
    The original choice remains locked for v1 and v2. Default is SelfSigned.
.PARAMETER ClientExpiresUnix
    Absolute access deadline from the Run 09 launcher. Direct operation may omit it.
.PARAMETER PrepareCaInParallel
    During self-signed Install, prepare the independent CA and probe on CA01.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Domain','CaTest','Install','Test','Workloads','SqlSessions','Rotate','Rollback','Retire','All','RotateCa','RollbackCa',
        'ClientInstall','ClientTest','ClientCleanup','ClientExport')][string]$Action,
    [Parameter(Mandatory)][ValidatePattern('^[a-z0-9-]{3,48}$')][string]$LabId,
    [ValidateSet('SelfSigned','Adcs')][string]$CertificateMode,
    [switch]$PrepareCaInParallel,
    [switch]$UseLocalCrlProfile,
    [ValidateRange(1,[long]::MaxValue)][long]$ClientExpiresUnix,
    [switch]$AcceptHpcLicense
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($Action -in 'All','Install','ClientInstall' -and !$AcceptHpcLicense) {
    throw 'Review the HPC Pack 2019 terms first. Install, ClientInstall and All require -AcceptHpcLicense.'
}
if ($CertificateMode -and $Action -notin 'Install','All','CaTest') {
    throw 'Select the certificate mode with Install, All or CaTest.'
}
if ($PrepareCaInParallel -and ($Action -ne 'Install' -or $CertificateMode -ne 'SelfSigned')) {
    throw 'Parallel CA preparation requires Install with explicit SelfSigned mode.'
}
if ($Action -eq 'CaTest' -and $CertificateMode -eq 'SelfSigned') { throw 'CaTest requires AD CS.' }
if ($env:TF_LOG -or $env:TF_LOG_PATH -or $env:AZURE_CORE_LOG_LEVEL -eq 'debug' -or
    $DebugPreference -ne 'SilentlyContinue') {
    throw 'Disable debug/trace logs before reading credentials.'
}
. "$PSScriptRoot/src/Azure.ps1"
. "$PSScriptRoot/src/Certificates.ps1"
. "$PSScriptRoot/src/Workflow.ps1"
if ($Action -eq 'ClientExport') {
    . "$PSScriptRoot/src/ClientExport.ps1"
    $dir = Join-Path $PSScriptRoot ".lab/$LabId"
    $lock = [IO.File]::Open((Join-Path $dir 'controller.lock'),'OpenOrCreate','ReadWrite','None')
    try { Export-ClientEvidence -Directory $dir -LabId $LabId }
    finally { $lock.Dispose() }
    return
}
$raw = terraform "-chdir=$PSScriptRoot/infra" output -json
if ($LASTEXITCODE) { throw 'Cannot read Terraform output.' }
$tf = ($raw -join [Environment]::NewLine) | ConvertFrom-Json
$raw = $null
$lab = $tf.lab.value
$nodes = @('DC01','HN01','CN01','CN02')
if ($lab.vm_names.PSObject.Properties['CA01']) { $nodes += 'CA01' }
$clientEnabled = [bool]$lab.vm_names.PSObject.Properties['CL01']
if ($ClientExpiresUnix -and !$clientEnabled) { throw 'Access deadline is for Run 09 only.' }
if ($clientEnabled) {
    if ('CA01' -notin $nodes -or !$UseLocalCrlProfile -or $PrepareCaInParallel -or $CertificateMode -eq 'SelfSigned') {
        throw 'CL01 requires CA01 and -UseLocalCrlProfile. Follow docs/Run09.md.'
    }
    $nodes += 'CL01'
    . "$PSScriptRoot/src/Client.ps1"
} elseif ($Action -like 'Client*') { throw 'Client actions require client_enabled=true.' }
if (!$tf.credentials.sensitive -or $lab.lab_id -cne $LabId -or
    $lab.subscription_id -notmatch '^[0-9a-f-]{36}$' -or
    $lab.domain_fqdn -cne 'hpc.test' -or $lab.domain_netbios -cne 'HPCLAB' -or
    (@($lab.vm_names.PSObject.Properties.Name | Sort-Object) -join ',') -cne (($nodes | Sort-Object) -join ',')) {
    throw 'Expected the selected AD lab, matching VM inventory and a sensitive credentials output.'
}
$expectedIP = @{DC01='10.77.0.4'; HN01='10.77.0.10'; CN01='10.77.0.11'; CN02='10.77.0.12'}
if ('CA01' -in $nodes) { $expectedIP.CA01 = '10.77.0.5' }
if ($clientEnabled) { $expectedIP.CL01 = '10.77.0.20' }
foreach ($node in $expectedIP.Keys) {
    if ($lab.vm_names.$node -ne "$LabId-$node" -or $lab.private_ips.$node -ne $expectedIP[$node] -or
        [guid]$lab.vm_ids.$node -eq [guid]::Empty) { throw 'Terraform inventory mismatch.' }
}
$vmIds = @($expectedIP.Keys | ForEach-Object { $lab.vm_ids.$_ } | Sort-Object -Unique)
if ($vmIds.Count -ne $nodes.Count) { throw 'Expected unique VM IDs.' }
$binding = ($nodes | ForEach-Object { "$_=$($lab.vm_ids.$_)" }) -join ','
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
        LocalCrl=([bool]$UseLocalCrlProfile -and (Test-LabWorkgroupCa $lab))
        ParallelCa=[bool]$PrepareCaInParallel; Directory=$dir; Lab=$lab; RequestedMode=$CertificateMode; Credentials=$tf.credentials.value; Transport=@{}; HeadClientId=''
    }
    if ($clientEnabled) {
        $context.Run09 = $true
        $context.ClientExpiresUnix = $ClientExpiresUnix
    }
    $journal = Join-Path $dir 'state.json'
    if (Test-Path -LiteralPath $journal) {
        $state = Get-Content -Raw -LiteralPath $journal | ConvertFrom-Json -AsHashtable
        if ($state.machines -ne $binding -or $state.subscription -ne $lab.subscription_id -or $state.group -ne $lab.resource_group -or
            $state.identity -ne $lab.head_principal_id -or $state.sql -ne $lab.sql_fqdn -or $state.lab -cne $LabId) {
            throw 'Different resources or identity. Do not reuse the existing lab journal.'
        }
        $context.Journal = $state
    } else {
        if (($clientEnabled -and $Action -ne 'Domain') -or $Action -notin 'Domain','Install','All') { throw 'No journal. Start with Domain.' }
        $context.Journal = @{
            lab=$LabId; subscription=$lab.subscription_id; group=$lab.resource_group
            identity=$lab.head_principal_id; sql=$lab.sql_fqdn
            machines=$binding; phase='joining'; done=@(); certs=@{}; recipients=@{}; restart=@{}; drained=$false
        }
        Save-LabJournal $context
    }
    if ((Test-Path -LiteralPath (Join-Path $dir 'pending-seal.json')) -or
        (Test-Path -LiteralPath (Join-Path $dir 'pending.json')) -or (Test-Path -LiteralPath (Join-Path $dir 'ca/pending.json'))) {
        throw 'Unresolved previous Run Command. Reconcile pending.json and any pending-seal.json as described in README.md.'
    }
    # Revocation validates each target on its own, even if a compute VM is lost.
    if ($Action -ne 'ClientCleanup') { Assert-LabAzureInventory -Lab $lab -ExpiresUnix $ClientExpiresUnix }
    if ($context.Journal['head_client_id']) {
        $context.HeadClientId = ([guid]$context.Journal.head_client_id).ToString()
    } elseif ($env:HPC_LAB_SKIP_DIRECTORY_LOOKUP -ne '1') {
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
    if ($clientEnabled) { Invoke-Run09 -Context $context -Action $Action }
    else { Invoke-LabWorkflow -Context $context -Action $Action }
    Write-Host "Completed $Action. State $($context.Journal.phase). Evidence in .lab/$LabId/evidence.jsonl."
} finally {
    $lock.Dispose()
    if ($context -and $context['Issuer']) { $context.Issuer.Dispose() }
    $tf = $null
    $context = $null
}
