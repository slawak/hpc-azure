#requires -Version 5.1
# Deployed in the package root. Native task sequence step, never a Run Command.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[0-9]{2}-[a-z0-9-]+\z')][string]$StepId,
    [Parameter(Mandatory)][ValidateSet('Execute','Verify')][string]$Phase,
    [Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{64}\z')][string]$ExpectedRevision
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
try {
    if (![Environment]::Is64BitProcess -or ![Security.Principal.WindowsIdentity]::GetCurrent().IsSystem) {
        throw 'Requires the native x64 SYSTEM step.'
    }
    # https://learn.microsoft.com/intune/configmgr/osd/understand/task-sequence-variables
    $ts = New-Object -ComObject Microsoft.SMS.TSEnvironment
    $sequence = $ts.Value('_SMSTSPackageID')
    $deployment = $ts.Value('_SMSTSAdvertID')
    if ($sequence -cnotmatch '^H08[A-Z0-9]{5}\z' -or $deployment -cnotmatch '^H08[A-Z0-9]{5}\z' -or
        $ts.Value('_SMSTSInWinPE') -eq 'true') { throw 'Expected a site-managed full OS deployment.' }
    . "$PSScriptRoot/Content.ps1"
    Test-McmContent -SourcePath $PSScriptRoot -ExpectedRevision $ExpectedRevision
    $plan = Get-Content -Raw -LiteralPath "$PSScriptRoot/Plan.json" -Encoding UTF8 | ConvertFrom-Json
    foreach ($module in 'Main','Database','Setup','Cluster','RequestPolicy','Trust','Certificates') {
        . "$PSScriptRoot/baseline/$module.ps1"
    }
    foreach ($module in 'Runtime','Sql','Cert','Hpc') { . "$PSScriptRoot/guest/$module.ps1" }
    $node = $env:COMPUTERNAME
    $config = Get-McmContext $plan $StepId $Phase $node $PSScriptRoot
    Assert-McmMachine $config
    $path = '\\CM01.hpc.test\Hpc08$\' + $node + '\' + $plan.RunId + '-' + $StepId + '.json'
    if (Test-Path -LiteralPath $path) { throw 'Evidence already exists. Never overwrite.' }
    $result = switch ($config.action) {
        Preflight { Test-McmPrerequisites $config $plan }
        { $_ -in 'Probe','Revoked','Stage' } { Invoke-McmCert -Config $config -Payload $null }
        { $_ -in 'SqlInit','SqlMachine' } { Invoke-McmSql -Config $config -Payload $null }
        default { Invoke-McmWorker $config $plan }
    }
    if ($null -eq $result -or $result -is [array]) { throw 'Expected one result.' }
    if ($config.reboot -and $Phase -eq 'Execute') {
        if ($result.code -notin 0,3010) { throw 'Unapproved restart result.' }
        # The following native Restart Computer step resumes into Verify.
        exit 0
    }
    $proof = [ordered]@{
        RunId=$plan.RunId; Revision=$plan.Revision; StepId=$StepId; Node=$node
        Action=$config.action; Generation=$config.generation; Success=$true
        TaskSequenceId=$sequence; DeploymentId=$deployment; CompletedUtc=[datetime]::UtcNow.ToString('o')
        Result=$result
    }
    $text = $proof | ConvertTo-Json -Compress -Depth 14
    if ($text -match '(?i)password|connectionstring|privatekey|envelope|pfx|bearer |access_token' -or
        $text.Length -gt 65536) { throw 'Unsafe evidence.' }
    $tmp = "$path.$([guid]::NewGuid().ToString('N')).tmp"
    [IO.File]::WriteAllText($tmp,$text)
    [IO.File]::Move($tmp,$path)
    exit 0
} catch {
    # Never echo credential-bearing command arguments or SQL exceptions into smsts.log.
    Write-Output ("Run08 failed step={0} phase={1} line={2} type={3}" -f
        $StepId,$Phase,$_.InvocationInfo.ScriptLineNumber,$_.Exception.GetType().Name)
    exit 1
}
