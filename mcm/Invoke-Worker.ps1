#requires -Version 5.1
# Restricted child of Invoke-Step.ps1. The MCM SYSTEM parent owns all network receipts.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[0-9]{2}-[a-z0-9-]+\z')][string]$StepId,
    [Parameter(Mandatory)][ValidateSet('Execute','Verify')][string]$Phase,
    [Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{64}\z')][string]$ExpectedRevision
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
$base=$null
try {
    $principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if (![Environment]::Is64BitProcess -or $principal.Identity.Name -ine 'HPCLAB\hpcsetup' -or
        !$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Wrong worker context.' }
    . "$PSScriptRoot/Content.ps1"
    Test-McmContent -SourcePath $PSScriptRoot -ExpectedRevision $ExpectedRevision
    $plan = Get-Content -LiteralPath "$PSScriptRoot/Plan.json" -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($module in 'Main','Database','Setup','Cluster','RequestPolicy','Trust','Certificates') {
        . "$PSScriptRoot/baseline/$module.ps1"
    }
    foreach ($module in 'Runtime','Sql','Cert','Hpc') { . "$PSScriptRoot/guest/$module.ps1" }
    $config = Get-McmContext $plan $StepId $Phase $env:COMPUTERNAME $PSScriptRoot
    $base = Join-Path (Get-GuestWorkPath) "Hpc08-$($plan.RunId)-$StepId-$Phase"
    $request = Get-Content -Raw -LiteralPath "$base.request" | ConvertFrom-Json
    Assert-McmRecipient $request.recipient 'HpcTransport' $config
    $payload = Read-GuestEnvelope $request.envelope $request.recipient
    if ($payload.runId -cne $plan.RunId -or $payload.lab -cne $plan.LabId -or
        $payload.node -cne $env:COMPUTERNAME) { throw 'Foreign delivery.' }
    try {
        if ($env:COMPUTERNAME -eq 'HN01') {
            if ($payload.admin_password -isnot [securestring] -or $payload.job_password -isnot [securestring]) {
                throw 'Missing head credentials.'
            }
        } elseif ($payload.PSObject.Properties['admin_password'] -or $payload.PSObject.Properties['job_password']) {
            throw 'Unexpected head credentials on compute.'
        }
        if ($config.action -eq 'Preflight') { $result = Confirm-GuestDomain $config }
        else { $result = Invoke-McmHpc -Config $config -Payload $payload }
    } finally {
        foreach ($prop in $payload.PSObject.Properties) {
            if ($prop.Value -is [securestring]) { $prop.Value.Dispose() }
        }
        $payload=$null
    }
    if ($null -eq $result -or $result -is [array]) { throw 'Unexpected result.' }
    [IO.File]::WriteAllText("$base.result",($result | ConvertTo-Json -Depth 12 -Compress))
    exit 0
} catch {
    if ($base) {
        $message = '{0} line={1} type={2} hresult={3}' -f
            (Split-Path $_.InvocationInfo.ScriptName -Leaf),$_.InvocationInfo.ScriptLineNumber,
            $_.Exception.GetType().Name,$_.Exception.HResult
        [IO.File]::WriteAllText("$base.failure",$message)
    }
    exit 1
}
