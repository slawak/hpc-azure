#requires -Version 7.4
# Run once from a reviewed WSL operator checkout, outside the agent session.
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$Workspace,
    [string]$TerraformPath,
    [string]$CodexPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if (!$IsLinux) { throw 'Run this operator step on WSL or Linux.' }
. "$PSScriptRoot/Sandbox.ps1"
. "$PSScriptRoot/Publisher.ps1"

$source = Get-OperatorPath "$PSScriptRoot/../../.."
$repo = Get-OperatorPath $Workspace
$null = Get-OperatorPath "$repo/.codex"
$configPath = Get-OperatorPath "$repo/.codex/config.toml" -New
$paths = Get-McmSandboxPaths
if (Test-Path -LiteralPath $paths.Root) {
    throw 'Stop existing sessions, revoke and clean up their access and archive previous hpc-azure-mcm state first.'
}
if ([Text.Encoding]::UTF8.GetByteCount($paths.Scratch) -gt 75) { throw 'Private Terraform socket path too long.' }
if (!$TerraformPath) { $TerraformPath = (Get-Command terraform -CommandType Application).Source }
if ($TerraformPath -ceq '/snap/bin/terraform') { $TerraformPath = '/snap/terraform/current/terraform' }
$terraform = Resolve-McmProgram $TerraformPath
if ([IO.Path]::GetFileName($terraform) -cne 'terraform') { throw 'Use an installed Terraform executable.' }
$pwsh = Resolve-McmProgram "$PSHOME/pwsh"
$base = @()
if ($pwsh.StartsWith('/snap/powershell/','Ordinal')) {
    $headers = & /usr/bin/readelf -l $pwsh
    $match = [regex]::Match(($headers -join "`n"),'interpreter:\s*(/snap/core[0-9]+)(?:/|\])')
    if ($LASTEXITCODE -or !$match.Success) { throw 'Cannot identify PowerShell Snap base.' }
    $base += Get-OperatorPath $match.Groups[1].Value -OutsideGit
}
$codexHome = if ($env:CODEX_HOME) { Get-OperatorPath $env:CODEX_HOME } else { Join-Path $HOME '.codex' }
$cache = if ($env:AZURE_CONFIG_DIR) { Get-OperatorPath $env:AZURE_CONFIG_DIR -OutsideGit }
$codex = Get-McmCodexBinary $CodexPath
$config = New-McmConfig -Paths $paths -Workspace $repo -Source $source -Codex $codex -Terraform $terraform `
    -CodexHome $codexHome -AzureCache $cache -SnapBase $base
$launcher = New-McmLauncher $paths $pwsh
& "$PSScriptRoot/Update-McmPins.ps1" -Check
if (!$PSCmdlet.ShouldProcess($repo,'Publish a private hpc-mcm runtime, isolated workspace profile and launcher')) { return }

$null = [IO.Directory]::CreateDirectory((Join-Path $HOME '.local/state'))
$null = Get-OperatorPath $paths.Root -OutsideGit -New
if (Test-Path -LiteralPath $paths.Operator) {
    Assert-OperatorPrivate $paths.Operator
    if (Get-ChildItem -LiteralPath $paths.Operator -Force) { throw 'Archive the previous operator journal after verified cleanup.' }
} else { New-OperatorDirectory $paths.Operator }
foreach ($dir in $paths.Root,$paths.Tools,$paths.Mirror,$paths.Handoff,$paths.Auth,$paths.Work,$paths.Scratch) {
    New-OperatorDirectory $dir
    Assert-OperatorPrivate $dir
}
Publish-McmSandboxSource $paths.Source
$mirror = ConvertTo-Json -InputObject $paths.Mirror -Compress
Write-LocalHpcFile $paths.TerraformConfig @"
disable_checkpoint = true
provider_installation {
  filesystem_mirror {
    path = $mirror
    include = ["registry.terraform.io/hashicorp/azurerm", "registry.terraform.io/hashicorp/random"]
  }
}
"@
$tools = @{
    terraform=$terraform; workspace=$repo
    pinDigest=(Get-FileHash -LiteralPath "$PSScriptRoot/Mcm.files.json").Hash
}
Write-LocalHpcFile $paths.ToolConfig ($tools | ConvertTo-Json -Compress)
Write-LocalHpcFile $paths.Launcher $launcher -Executable
# No overwrite of a hand-authored configuration or an existing hpc-lab profile.
$stream = [IO.File]::Open($configPath,'CreateNew','Write','None')
try { $stream.Write([Text.Encoding]::UTF8.GetBytes($config)) } finally { $stream.Dispose() }
[pscustomobject]@{
    ConfigPath=$configPath; Launcher=$paths.Launcher; ProviderMirror=$paths.Mirror
    TerraformExecutable=$terraform; Source=$paths.Source; Handoff=$paths.Handoff
}
