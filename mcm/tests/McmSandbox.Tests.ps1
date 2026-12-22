# Offline only. No real operator directories, credentials, site or cloud account.
#requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$module = "$PSScriptRoot/../agent/sandbox"
. "$module/Sandbox.ps1"
. "$module/Publisher.ps1"
& "$module/Update-McmPins.ps1" -Check

function Assert-McmRejected([scriptblock]$Block,[string]$Expected) {
    try { $null = & $Block }
    catch {
        if ($_.Exception.Message -like $Expected) { return }
        throw
    }
    throw "Expected sandbox rejection $Expected"
}

$paths = Get-McmSandboxPaths
$bad = $paths.Clone()
$bad.Auth = $paths.Operator
Assert-McmRejected { Assert-McmSandbox $bad } '*Wrong sandbox path*'
Assert-McmRejected { Assert-McmSandbox $paths } '*run-hpc-mcm*'
foreach ($name in 'src/Client.ps1','src/guest/ClientJobs.ps1','../Guard.ps1','mcm/agent/../bootstrap.ps1','mcm/agent/access/Directory.ps1',
    'mcm/infra/credentials.tfvars','mcm/infra/terraform.tfstate','mcm/agent/access/Guard.ps1',
    'mcm/.gitignore','mcm/tests/McmSandbox.Tests.ps1','mcm/site/Site.Tests.ps1',
    'mcm/agent/sandbox/Initialize-McmSandbox.ps1','mcm/agent/credentials.pem','mcm/agent/media.json') {
    if (Test-McmRuntimeName $name) { throw "Unexpected source admission $name." }
}
$base = [IO.Directory]::CreateTempSubdirectory('hpc08-sandbox-').FullName
try {
    $source = Join-Path $base 'published'
    Publish-McmSandboxSource -Destination $source
    Assert-McmSource -Source $source
    Assert-McmRejected { Publish-McmSandboxSource -Destination $source } '*new private handoff*'
    $extra = "$source/mcm/infra/override.tf"
    [IO.File]::WriteAllText($extra,'unexpected')
    Assert-McmRejected { Assert-McmSource $source } '*Unapproved*'
    [IO.File]::Delete($extra)
    $runner = "$source/mcm/agent/Invoke-McmAgent.ps1"
    if ($IsLinux) {
        $null = [IO.File]::CreateSymbolicLink($extra,$runner)
        Assert-McmRejected { Assert-McmSource $source } '*Linked runtime path*'
        [IO.File]::Delete($extra)
    }
    [IO.File]::AppendAllText($runner,'# tamper')
    Assert-McmRejected { Assert-McmSource $source } '*changed runtime file*'
    [IO.File]::Delete($runner)
    Assert-McmRejected { Assert-McmSource $source } '*Incomplete*'
    Write-Host 'PASS approved runtime publication, no operator bootstrap, no overwrite, extra, changed or missing file'

    if (!$IsLinux) { Write-Host 'SKIP WSL profile tests require Linux.'; return }
    $options = @{
        Paths=$paths; Workspace="$base/agent"; Source="$base/operator"; Codex="$base/bin/codex"
        Terraform="$base/bin/terraform"; CodexHome="$base/codex-home"; AzureCache="$base/operator-az"
    }
    $config = New-McmConfig @options
    foreach ($rule in @(
        @('read',$paths.Tools),@('read',$paths.Handoff),
        @('write',$paths.Auth),@('write',$paths.Scratch),@('write',$paths.Work),
        @('deny',$paths.Operator),@('deny',"$HOME/.azure"),@('deny',"$HOME/.local/state/hpc-azure-lab"),
        @('deny',"$HOME/.local/state/hpc-azure-lab-operator"),@('deny',$options.AzureCache),
        @('deny',$options.Source)
    )) {
        $key = ConvertTo-Json -InputObject $rule[1] -Compress
        if (!$config.Contains($key + ' = "' + $rule[0] + '"')) { throw "Missing $($rule[0]) rule." }
    }
    if ($config.Contains('__') -or !$config.Contains('default_permissions = "hpc-mcm"') -or
        ($config -split ' = "allow"').Count -ne 3 -or !$config.Contains('"login.microsoftonline.com" = "allow"') -or
        !$config.Contains('"management.azure.com" = "allow"')) { throw 'Unexpected permissions or network targets.' }
    $options.AzureCache = "$($paths.Work)/credential"
    Assert-McmRejected { New-McmConfig @options } '*overlap*'
    $options.AzureCache = "$base/operator-az"
    $options.Workspace = $paths.Tools
    Assert-McmRejected { New-McmConfig @options } '*separate clean*'
    $options.Workspace = "$base/operator/repo"
    Assert-McmRejected { New-McmConfig @options } '*overlap*'

    # Run a harmless stand-in for pwsh to prove argument quoting, environment
    # and the umask. Redirect all writable paths into this temporary fixture.
    $mock = "$base/agent's pwsh"
    Write-LocalHpcFile $mock @'
#!/bin/sh
printf '%s\n' "$(umask)" "$TMPDIR" "$AZURE_CONFIG_DIR" "$TF_CLI_CONFIG_FILE" "$HPC_MCM_PROFILE" "$@"
'@ -Executable
    $paths.Scratch = "$base/tmp's files"
    $paths.Auth = "$base/auth"
    $paths.TerraformConfig = "$base/terraform.rc"
    $launch = "$base/run-hpc-mcm"
    Write-LocalHpcFile $launch (New-McmLauncher $paths $mock)
    $observed = @(& /bin/sh $launch -Action Probe)
    $expected = @('0077',$paths.Scratch,$paths.Auth,$paths.TerraformConfig,'hpc-mcm',
        '-NoLogo','-NoProfile','-File',"$($paths.Source)/mcm/agent/Invoke-McmAgent.ps1",'-Action','Probe')
    if ($LASTEXITCODE -or ($observed -join '|') -cne ($expected -join '|')) { throw 'Untrusted launcher state.' }
    Assert-McmRejected { Assert-McmReadOnlyFile $launch } '*Read-only*'
    Write-Host 'PASS Linux hpc-mcm profile, denied overlap, private launcher, read-only gate and quoting'
} finally { [IO.Directory]::Delete($base,$true) }
