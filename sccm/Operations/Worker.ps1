#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('\A[a-f0-9]{32}\z')][string]$OperationId,
    [Parameter(Mandatory)][ValidateSet('Execute','Verify')][string]$Phase,
    [Parameter(Mandatory)][ValidatePattern('\A[a-f0-9]{64}\z')][string]$OpsRevision
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
$base = Join-Path $env:ProgramFiles "HPC-Operations\$OpsRevision"
$root = Join-Path $env:ProgramData 'HPC-Operations'
$name = "Hpc-$OperationId-$Phase"
$ready=$false
try {
    if ($PSScriptRoot -ine "$base\Operations") { throw 'Unexpected installation.' }
    . "$base\Common.ps1"
    $m = Confirm-HpcContent $base $OpsRevision
    if ($m.Kind -ne 'Operations') { throw 'Missing operations.' }
    . "$base\Operations\Health.ps1"
    . "$base\Operations\Certificate.ps1"
    . "$base\Operations\Cluster.ps1"
    $cluster = Read-HpcJson "$base\Cluster.json"
    Assert-HpcProfile $cluster
    if (Test-HpcRunAsSystem $cluster) { throw 'Missing elevated domain identity.' }
    Initialize-HpcPrivateDirectory $root
    $ready=$true
    $ticket = Join-Path $root "$name.request"
    Add-Type -AssemblyName System.Security
    $plain = [Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($ticket),$null,'LocalMachine')
    [IO.File]::Delete($ticket)
    try { $request = [Text.Encoding]::UTF8.GetString($plain) | ConvertFrom-Json }
    finally { [Array]::Clear($plain,0,$plain.Length) }
    $order = $request.Order
    if ($order.Id -cne $OperationId -or $order.Node -ine $env:COMPUTERNAME -or
        $order.Cluster -ine $cluster.Name -or $request.Phase -cne $Phase -or
        $order.Expires -le [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() -or
        ($order.Action -ne 'Setup' -and $order.Revision -cne $OpsRevision)) { throw 'Unexpected task request.' }
    $isHead = $order.Node -ieq $cluster.Head
    $cert = @{Cluster=$cluster;Generation=$order.Generation;StateRoot=$root}
    $result = [ordered]@{Code=0; Jobs=@(); Machine=$false; Databases=0}
    if ($order.Action -eq 'Setup' -and $Phase -eq 'Execute') {
        # Only the setup sequence may access the console-approved full media in the local client cache.
        if ($request.Content -notmatch '\A[A-Za-z]:\\') { throw 'Expected a local package.' }
        $setup = Confirm-HpcContent $request.Content $order.Revision
        if ($setup.Kind -ne 'Setup' -or $setup.Operations -cne $OpsRevision -or $setup.Id -ne $m.Id) {
            throw 'Mismatched setup media.'
        }
        . (Join-Path $request.Content 'Setup\Install.ps1')
        $null = Invoke-HpcNodeCertificate @cert -Action Test
        $recover=[bool]$setup.PSObject.Properties['Maintenance']
        if ($recover) {
            $saved=Read-HpcJson "$env:ProgramData\HPC-Lifecycle\Setup-removed.json"
            if ($order.RestoreRun -cne $setup.Maintenance.RunId -or $saved.RunId -cne $order.RestoreRun -or
                $saved.Revision -cne $order.Revision -or $saved.Node -ine $order.Node -or
                $order.Generation.Thumbprint -ine $setup.Maintenance.Thumbprint) { throw 'Wrong recovery authorization.' }
        } elseif ($order.PSObject.Properties['RestoreRun']) { throw 'Unapproved recovery package.' }
        $installed = Invoke-HpcSetup @cert -Reinstall:$recover -MediaPath (Join-Path $request.Content 'v8364.zip')
        $result.Code = $installed.Code
    } else {
        $health = Invoke-HpcHealth -Cluster $cluster -VerifySql:$isHead
        $expected = $order.Generation.Thumbprint
        if ($order.Action -eq 'Switch' -and $Phase -eq 'Execute') { $expected=$order.Previous.Thumbprint }
        if ($health.Machine -or $health.Version -ne '6.3.8364.0' -or $health.Thumbprint -ine $expected -or
            ($isHead -and (!$health.Persisted -or $health.Databases -ne 7))) { throw 'Worker health gate.' }
        if ($Phase -eq 'Verify' -or $order.Action -eq 'Check') {
            $null = Invoke-HpcNodeCertificate @cert -Action Check
        } elseif ($order.Action -in 'Switch','Retire') {
            $null = Invoke-HpcNodeCertificate @cert -Action $order.Action -Previous $order.Previous
        } else {
            $null = Invoke-HpcNodeCertificate @cert -Action Check
            $params = @{Action=$order.Action;Cluster=$cluster}
            $password = $null
            try {
                if ($order.Action -eq 'Configure') {
                    $password = ConvertTo-SecureString $order.SetupPassword -AsPlainText -Force
                    $params.SetupCredential=[pscredential]::new($cluster.SetupUser,$password)
                } elseif ($order.Action -in 'Job','Automatic','Multi','Sweep') {
                    $password = ConvertTo-SecureString $order.JobPassword -AsPlainText -Force
                    $params.JobCredential=[pscredential]::new($cluster.JobUser,$password)
                }
                $operation = Invoke-HpcClusterAction @params
                if ($operation.Action -cne $order.Action -or $operation.Head -ine $cluster.Head) { throw 'Wrong operation.' }
                $result.Jobs = @($operation.Jobs)
            } finally { if ($password) { $password.Dispose() } }
        }
    }
    Write-HpcOnce "$root\$name.result" $result
    exit 0
} catch {
    if ($ready) {
        Write-HpcOnce "$root\$name.failure" @{
            File=[IO.Path]::GetFileName($_.InvocationInfo.ScriptName); Line=$_.InvocationInfo.ScriptLineNumber
            Type=$_.Exception.GetType().Name
        }
    }
    exit 1
}
