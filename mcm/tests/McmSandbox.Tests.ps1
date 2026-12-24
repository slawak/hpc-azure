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
Assert-McmRejected { Assert-McmSandbox $paths } '*Invoke-McmAgent.ps1*'
foreach ($name in 'run10/tests/Probe.ps1','run10/Payload.Tests.ps1','run10/../Fake.ps1','src/Client.ps1','src/guest/ClientJobs.ps1','../Guard.ps1','mcm/agent/../bootstrap.ps1','mcm/agent/access/Directory.ps1',
    'sccm/tests/Run.ps1','sccm/Operations/Probe.Tests.ps1','sccm/ConfigMgr/../Build.ps1',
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

    $options.Workspace = "$base/agent"
    $paths.Scratch = "$base/tmp's files"
    $paths.Auth = "$base/auth"
    $paths.TerraformConfig = "$base/terraform.rc"
    $config = New-McmConfig @options
    $environment = @{
        PATH='/usr/bin:/bin'; POWERSHELL_TELEMETRY_OPTOUT='1'; AZURE_CORE_COLLECT_TELEMETRY='no'
        HPC_MCM_PROFILE='hpc-mcm'; AZURE_CONFIG_DIR=$paths.Auth; TF_CLI_CONFIG_FILE=$paths.TerraformConfig
        TMPDIR=$paths.Scratch; XDG_CACHE_HOME=$paths.Scratch; XDG_CONFIG_HOME=$paths.Scratch
        XDG_DATA_HOME=$paths.Scratch
    }
    $section = ($config -split '\[shell_environment_policy\.set\]')[1].Trim().Split('[')[0]
    foreach ($pair in $environment.GetEnumerator()) {
        $line = $pair.Key + ' = ' + (ConvertTo-Json -InputObject $pair.Value -Compress)
        if ($line -cnotin ($section -split '\r?\n')) { throw "Missing $($pair.Key) in hpc-mcm profile." }
    }
    if (Get-ChildItem -LiteralPath $module -Filter '*.sh*') { throw 'Unexpected shell template.' }
    Set-McmPrivateCreationMask
    $maskProbe = "$base/mask-probe"
    [IO.File]::WriteAllText($maskProbe,'probe')
    if ([int][IO.File]::GetUnixFileMode($maskProbe) -band 63) { throw 'Owner-only creation mask expected.' }
    Assert-McmRejected { Assert-McmReadOnlyFile $maskProbe } '*Read-only*'
    Write-Host 'PASS Linux hpc-mcm profile, denied overlap, private creation mask and read-only gate'
} finally { [IO.Directory]::Delete($base,$true) }
