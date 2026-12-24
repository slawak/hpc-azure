#requires -Version 7.4
# Shared by the trusted publisher, access manager and the read-only runner.
. "$PSScriptRoot/../../../agent/access/Operator.Common.ps1"
. "$PSScriptRoot/../../../agent/access/LocalHpc.Common.ps1"

function Get-McmSandboxPaths {
    $root = Join-Path $HOME '.local/state/hpc-azure-mcm'
    $operator = "$root-operator"
    @{
        Root=$root; Operator=$operator; Control="$operator/control.json"
        Tools="$root/tools"; ToolConfig="$root/tools/tools.json"
        TerraformConfig="$root/tools/terraform.rc"; Mirror="$root/tools/providers"
        Source="$root/tools/source"; Handoff="$root/handoff"; Manifest="$root/handoff/agent.json"
        Media="$root/handoff/media.json"; Certificate="$root/handoff/certificate.pem"
        Auth="$root/auth"; Scratch="$root/tmp"; Work="$root/work"
        Runtime="$root/work/runtime"; Inventory="$root/work/run08-inventory.json"
    }
}

# The pin file is trusted only in the reviewed operator checkout or the published
# read-only tree. It is never obtained from a writable agent workspace.
function Test-McmRuntimeName([string]$Name) {
    # The legacy CL01 controller and guest scripts are not dependencies of the MCM runner.
    if ($Name -cmatch '\Asrc/(guest/)?Client[A-Za-z0-9_-]*\.ps1\z') { return $false }
    if ($Name -cmatch '(\.Tests|/Test-Orchestration)\.ps1\z') { return $false }
    if ($Name -cmatch '\Amcm/agent/(New-McmArchives|New-McmSignedScripts|Register-McmMedia)\.ps1\z') { return $false }
    $Name -cmatch '\Arun10/[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)?\.ps1\z' -or
    $Name -cmatch '\Asccm/((Client|ConfigMgr|Management|Operations|Setup)/)?[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)?\.ps1\z' -or
    $Name -ceq 'sccm/tests/Confirm-Run10.ps1' -or
    $Name -cmatch '\Aagent/access/(Operator\.Common|LocalHpc\.Common|Access\.Model)\.ps1\z' -or
    $Name -cmatch '\Asrc/(guest/)?[A-Za-z0-9_-]+\.ps1\z' -or
    $Name -cmatch '\Amcm/(agent/|agent/(terraform|site|rollout)/|bootstrap/|common/|guest/|orchestration/|pki/|site/)?[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)?\.ps1\z' -or
    $Name -cmatch '\Amcm/agent/(sandbox/Sandbox|access/Agent)\.ps1\z' -or
    $Name -cmatch '\Amcm/infra/([a-z0-9_]+\.tf|\.terraform\.lock\.hcl|tests/profile\.tftest\.hcl)\z'
}

function Get-McmPinSet([string]$PinPath) {
    $pins = Read-OperatorJson -Path $PinPath
    foreach ($file in $pins.Keys) {
        if (!(Test-McmRuntimeName $file) -or $pins[$file] -cnotmatch '\A[0-9a-f]{64}\z') {
            throw "Unexpected runtime pin for $file."
        }
    }
    foreach ($required in 'mcm/agent/Invoke-McmAgent.ps1','mcm/agent/access/Agent.ps1',
        'mcm/agent/terraform/Terraform.ps1','mcm/agent/sandbox/Sandbox.ps1','mcm/common/Plan.ps1',
        'mcm/infra/.terraform.lock.hcl','mcm/infra/tests/profile.tftest.hcl',
        'mcm/Initialize-McmDomain.ps1','mcm/orchestration/Invoke-McmRollout.ps1','src/Workflow.ps1') {
        if ($required -cnotin $pins.Keys) { throw "Required runtime pin missing for $required." }
    }
    return $pins
}

function Assert-McmSource {
    param([Parameter(Mandatory)][string]$Source)
    $sourceDir = Get-OperatorPath $Source
    $pins = Get-McmPinSet "$PSScriptRoot/Mcm.files.json"
    $pins['mcm/agent/sandbox/Mcm.files.json'] = (Get-FileHash -LiteralPath "$PSScriptRoot/Mcm.files.json").Hash
    $found = 0
    $directories = [Collections.Generic.Stack[string]]::new()
    $directories.Push($sourceDir)
    while ($directories.Count) {
        foreach ($entry in Get-ChildItem -LiteralPath ($directories.Pop()) -Force -ErrorAction Stop) {
            $name = [IO.Path]::GetRelativePath($sourceDir,$entry.FullName).Replace('\','/')
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Linked runtime path $name." }
            if ($entry.PSIsContainer) {
                if ($name -cnotmatch '\A(run10|[a-z]+(/[A-Za-z]+)*)\z' -or !($pins.Keys -clike "$name/*")) {
                    throw "Unexpected runtime directory $name."
                }
                $directories.Push($entry.FullName)
            } else {
                if ($name -cnotin $pins.Keys -or (Get-FileHash -LiteralPath $entry.FullName).Hash -ne $pins[$name]) {
                    throw "Unapproved or changed runtime file $name."
                }
                $found++
            }
        }
    }
    if ($found -ne $pins.Count) { throw 'Incomplete MCM runtime.' }
}

function Publish-McmSandboxSource {
    param([Parameter(Mandatory)][string]$Destination)
    $repo = [IO.Path]::GetFullPath("$PSScriptRoot/../../..")
    $pins = Get-McmPinSet "$PSScriptRoot/Mcm.files.json"
    # Never replace a live runtime. Build and verify privately, then rename.
    $path = Get-OperatorPath $Destination -New
    $staging = "$path.$([guid]::NewGuid().ToString('N')).tmp"
    New-OperatorDirectory $staging
    try {
        foreach ($name in $pins.Keys) {
            $source = Get-OperatorPath (Join-Path $repo $name)
            $dest = Join-Path $staging $name
            $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dest))
            [IO.File]::Copy($source,$dest)
        }
        [IO.File]::Copy("$PSScriptRoot/Mcm.files.json","$staging/mcm/agent/sandbox/Mcm.files.json")
        Assert-McmSource -Source $staging
        [IO.Directory]::Move($staging,$path)
    } finally {
        if ([IO.Directory]::Exists($staging)) { [IO.Directory]::Delete($staging,$true) }
    }
}

# File.Open probes the mount without truncation or changes to its contents.
function Assert-McmReadOnlyFile([string]$Path) {
    $null = Get-OperatorPath $Path
    try {
        $stream = [IO.File]::Open($Path,'Open','Write','ReadWrite')
        $stream.Dispose()
    } catch [UnauthorizedAccessException] { return }
    catch [IO.IOException] {
        # EROFS on a read-only Linux bind mount.
        if (($_.Exception.GetBaseException().HResult -band 0xffff) -eq 30) { return }
        throw
    }
    throw "Read-only sandbox mount expected for $Path."
}

function Set-McmPrivateCreationMask {
    # Set 0077 in this dedicated Linux process and its Terraform/Azure CLI children.
    if (!('HpcMcm.Unix' -as [type])) {
        Add-Type -Namespace HpcMcm -Name Unix -MemberDefinition @'
        [System.Runtime.InteropServices.DllImport("libc", EntryPoint="umask")]
        public static extern uint SetMask(uint mask);
'@
    }
    $null = [HpcMcm.Unix]::SetMask(63)
}

function Assert-McmSandbox {
    param([Parameter(Mandatory)][hashtable]$Paths)
    $expected = Get-McmSandboxPaths
    foreach ($name in $expected.Keys) {
        if ($Paths[$name] -cne $expected[$name]) { throw "Wrong sandbox path $name." }
    }
    if (!$IsLinux -or $env:HPC_MCM_PROFILE -cne 'hpc-mcm' -or
        $env:AZURE_CONFIG_DIR -cne $Paths.Auth -or $env:TMPDIR -cne $Paths.Scratch -or
        $env:XDG_CACHE_HOME -cne $Paths.Scratch -or $env:XDG_CONFIG_HOME -cne $Paths.Scratch -or
        $env:XDG_DATA_HOME -cne $Paths.Scratch -or
        # PowerShell can prepend its own trusted installation directory on startup.
        $env:PATH -cnotin @('/usr/bin:/bin',"$($PSHOME):/usr/bin:/bin") -or
        $env:TF_CLI_CONFIG_FILE -cne $Paths.TerraformConfig -or
        [IO.Path]::GetFullPath("$PSScriptRoot/../../..") -cne $Paths.Source) {
        throw 'Run the published Invoke-McmAgent.ps1 with PowerShell in the hpc-mcm profile.'
    }
    if ((Get-ChildItem Env: | Where-Object { $_.Name -match '^(ARM_|TF_)' -and $_.Name -cne 'TF_CLI_CONFIG_FILE' }) -or
        $env:AZURE_CORE_LOG_LEVEL -eq 'debug' -or $DebugPreference -ne 'SilentlyContinue') {
        throw 'Remove inherited ARM/Terraform overrides and diagnostic tracing.'
    }
    foreach ($dir in $Paths.Work,$Paths.Auth,$Paths.Scratch) { Assert-OperatorPrivate $dir }
    foreach ($dir in $Paths.Operator,"$HOME/.azure","$HOME/.local/state/hpc-azure-lab",
        "$HOME/.local/state/hpc-azure-lab-operator","$HOME/.local/state/hpc-azure-agent-az") {
        try {
            $null = [IO.Directory]::GetFileSystemEntries($dir)
            throw 'Sandbox exposes the operator or another Azure environment.'
        } catch [UnauthorizedAccessException] { continue }
        catch [IO.DirectoryNotFoundException] { continue }
    }
    Assert-McmReadOnlyFile $Paths.ToolConfig
    if ([IO.File]::Exists($Paths.Manifest)) { Assert-McmReadOnlyFile $Paths.Manifest }
    $tools = Read-OperatorJson $Paths.ToolConfig
    if ($tools.workspace -cne $PWD.ProviderPath -or
        $tools.pinDigest -ne (Get-FileHash -LiteralPath "$PSScriptRoot/Mcm.files.json").Hash) {
        throw 'Start in the dedicated agent checkout and use its published source.'
    }
    Assert-McmSource -Source $Paths.Source
    Set-McmPrivateCreationMask
}

function Test-McmSandboxProbe {
    param([Parameter(Mandatory)][hashtable]$Paths)
    Assert-McmSandbox $Paths
    $tools = Read-OperatorJson $Paths.ToolConfig
    $terraform = Get-OperatorPath $tools.terraform -OutsideGit
    $version = (& $terraform version -json | ConvertFrom-Json).terraform_version
    if ($LASTEXITCODE -or $version -cnotmatch '\A\d+\.\d+\.\d+\z' -or
        [version]$version -lt [version]'1.11.4' -or [version]$version -ge [version]'2.0.0') {
        throw 'Expected Terraform 1.11.4 or newer in the 1.x series.'
    }
    # The local provider RPC socket uses a runtime-chosen filename.
    $path = Join-Path $Paths.Scratch "probe-$([guid]::NewGuid().ToString('N').Substring(0,12)).sock"
    $socket = [Net.Sockets.Socket]::new(
        [Net.Sockets.AddressFamily]::Unix,[Net.Sockets.SocketType]::Stream,[Net.Sockets.ProtocolType]::Unspecified)
    try { $socket.Bind([Net.Sockets.UnixDomainSocketEndPoint]::new($path)) }
    finally { $socket.Dispose(); [IO.File]::Delete($path) }
    $null = Get-Command /usr/bin/az -CommandType Application
    $cli = & /opt/az/bin/python3 -I -c 'from importlib.metadata import version; print(version("azure-cli"))'
    if ($LASTEXITCODE -or !$cli) { throw 'Expected a local Azure CLI package under /opt/az.' }
    "hpc-mcm ready. PowerShell $($PSVersionTable.PSVersion), Terraform $version, Azure CLI $cli, private Unix socket."
}
