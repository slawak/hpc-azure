# Operator functions for local WSL publishing. Do not copy into tools/source.
function Test-McmOverlap([string]$Left,[string]$Right) {
    return "$Left/".StartsWith("$Right/",'Ordinal') -or "$Right/".StartsWith("$Left/",'Ordinal')
}

function Resolve-McmProgram([string]$Program) {
    $absolute = [IO.Path]::GetFullPath($Program,$PWD.ProviderPath)
    $path = & /usr/bin/realpath -e -- $absolute
    if ($LASTEXITCODE -or !$path -or ![IO.File]::Exists($path)) { throw "Cannot resolve $absolute." }
    Get-OperatorPath $path -OutsideGit
}

function Get-McmCodexBinary([string]$CodexPath) {
    if (!$CodexPath) { $CodexPath = (Get-Command codex -CommandType Application).Source }
    $entry = Resolve-McmProgram $CodexPath
    $candidates = @($entry)
    if ([IO.Path]::GetFileName($entry) -ceq 'codex.js') {
        $package = [IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($entry))
        $scope = [IO.Path]::GetDirectoryName($package)
        foreach ($prefix in $package,"$package/node_modules/@openai/codex-linux-*","$scope/codex-linux-*") {
            foreach ($binary in Get-Item -Path "$prefix/vendor/*/bin/codex","$prefix/vendor/*/codex/codex" -ErrorAction SilentlyContinue) {
                $candidates += Resolve-McmProgram $binary.FullName
            }
        }
    }
    foreach ($candidate in $candidates) {
        $stream = [IO.File]::OpenRead($candidate)
        try {
            $magic = [byte[]]::new(4)
            if ($stream.Read($magic,0,4) -eq 4 -and [Convert]::ToHexString($magic) -ceq '7F454C46') { return $candidate }
        } finally { $stream.Dispose() }
    }
    throw 'Supply the installed native Codex Linux binary with -CodexPath.'
}

function New-McmConfig {
    param($Paths,[string]$Workspace,[string]$Source,[string]$Codex,[string]$Terraform,
        [string]$CodexHome,[string]$AzureCache,[string[]]$SnapBase=@())
    $state = Join-Path $HOME '.local/state'
    $hidden = @("$HOME/.azure","$state/hpc-azure-agent-az","$state/hpc-azure-lab",
        "$state/hpc-azure-lab-operator",$Source,$Paths.Operator)
    if ($AzureCache) { $hidden += $AzureCache }
    $read = @($Paths.Tools,$Paths.Handoff,$PSHOME,$Terraform,$Codex,"$CodexHome/tmp/arg0","$CodexHome/tmp/arg0-linux") + $SnapBase
    $write = @($Paths.Auth,$Paths.Work,$Paths.Scratch)
    foreach ($item in @($read + $write + $Workspace + $hidden)) {
        if (!$item -or $item -cmatch '[\p{C}*?\[\]]' -or !$item.StartsWith('/') -or $item -ceq '/') {
            throw 'Use ordinary absolute Linux paths without glob or control characters.'
        }
    }
    foreach ($allowed in @($read + $write + $Workspace + $Paths.Root)) {
        foreach ($deny in $hidden) {
            if (Test-McmOverlap $allowed $deny) { throw 'Operator, Azure and agent paths overlap.' }
        }
    }
    foreach ($mount in @($read + $write + $Paths.Root + $CodexHome)) {
        if (Test-McmOverlap $mount $Workspace) { throw 'Use a separate clean agent checkout.' }
    }
    foreach ($tool in @($CodexHome,$Terraform,$Codex,$PSHOME)) {
        if (Test-McmOverlap $tool $Paths.Root) { throw 'Tool is inside agent state.' }
    }
    $rules = foreach ($group in (@{read=$read;write=$write;deny=$hidden}).GetEnumerator()) {
        foreach ($path in $group.Value) {
            (ConvertTo-Json -InputObject $path -Compress) + ' = "' + $group.Key + '"'
        }
    }
    $template = [IO.File]::ReadAllText("$PSScriptRoot/hpc-mcm.toml.template")
    $template.Replace('__AUTH_DIRECTORY__',($Paths.Auth | ConvertTo-Json -Compress)).
        Replace('# __FILESYSTEM_RULES__',(($rules | Sort-Object -Unique -CaseSensitive) -join "`n"))
}

function New-McmLauncher($Paths,[string]$Pwsh) {
    $content = [IO.File]::ReadAllText("$PSScriptRoot/run-hpc-mcm.sh.template")
    $values = @{
        SCRATCH=$Paths.Scratch; AUTH=$Paths.Auth; TERRAFORM_CONFIG=$Paths.TerraformConfig
        PWSH=$Pwsh; RUNNER="$($Paths.Source)/mcm/agent/Invoke-McmAgent.ps1"
    }
    # Embedded apostrophes survive shell parsing, including in the home path.
    foreach ($entry in $values.GetEnumerator()) {
        $quoted = "'" + $entry.Value.Replace("'", "'`"'`"'") + "'"
        $content = $content.Replace("__$($entry.Key)__",$quoted)
    }
    return $content
}
