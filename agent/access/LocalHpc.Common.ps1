# Paths shared by the WSL setup, operator and sandbox entry points.
function Get-LocalHpcPaths {
    $state = Join-Path $HOME '.local/state'
    $root = Join-Path $state 'hpc-azure-lab'
    $tools = Join-Path $root 'tools'
    $handoff = Join-Path $root 'handoff'
    $operator = Join-Path $state 'hpc-azure-lab-operator'
    @{
        Root = $root
        Tools = $tools
        Mirror = Join-Path $tools 'providers'
        Launcher = Join-Path $tools 'run-hpc-lab'
        ToolConfig = Join-Path $tools 'tools.json'
        TerraformConfig = Join-Path $tools 'terraform.rc'
        Handoff = $handoff
        Manifest = Join-Path $handoff 'agent.json'
        Auth = Join-Path $root 'auth'
        Work = Join-Path $root 'work'
        Runtime = Join-Path $root 'work/runtime'
        Scratch = Join-Path $root 'tmp'
        Operator = $operator
        Control = Join-Path $operator 'control.json'
    }
}

function Write-LocalHpcFile([string]$Path, [string]$Content, [switch]$Executable) {
    $temporary = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        $mode = [IO.UnixFileMode]'UserRead,UserWrite'
        if ($Executable) { $mode = $mode -bor [IO.UnixFileMode]::UserExecute }
        $stream = [IO.FileStream]::new($temporary, [IO.FileStreamOptions]@{
            Mode='CreateNew'; Access='Write'; UnixCreateMode=$mode
        })
        try {
            $bytes = [Text.Encoding]::UTF8.GetBytes($Content)
            $stream.Write($bytes, 0, $bytes.Length)
        } finally { $stream.Dispose() }
        [IO.File]::Move($temporary, $Path, $true)
    } finally { [IO.File]::Delete($temporary) }
}

function Enter-LocalHpcLock([string]$Directory) {
    Assert-OperatorPrivate $Directory
    $path = Join-Path $Directory 'local-hpc.lock'
    if (Test-Path -LiteralPath $path) { $null = Get-OperatorPath $path }
    return [IO.File]::Open($path, 'OpenOrCreate', 'ReadWrite', 'None')
}

# terraform test can call real providers. Validate the entire reviewed fixture
# and return those same bytes decoded as UTF-8, without reopening the file.
function Read-LocalHpcMockSuite([string]$Path) {
    $bytes = [IO.File]::ReadAllBytes($Path)
    $digest = [Security.Cryptography.SHA256]::HashData($bytes)
    if ([Convert]::ToHexString($digest) -ne '030c1288ad038837992508ef6bad0ccdc88941e5f69044b70756e8fee8e891d2') {
        throw 'Review the complete Terraform mock fixture before approving its new hash.'
    }
    return [Text.Encoding]::UTF8.GetString($bytes)
}
