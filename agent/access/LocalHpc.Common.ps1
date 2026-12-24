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

# Admission estimates in minutes, not command timeouts. Source for server steps:
# docs/experiment-logs/20261220-07/console.txt (07B, elapsed time plus margin).
# Domain includes CL01. ClientInstall and ClientTest are initial estimates.
# Leave 20 minutes for account revocation, Destroy and the inventory readback.
function Assert-Client09Window($Manifest,[string]$Stage,[datetimeoffset]$Now = [datetimeoffset]::UtcNow) {
    if (!(Test-Client09 $Manifest)) { return }
    $estimates = @{
        Apply=15; Domain=55; CaTestFirst=45; CaTest=45; Install=65; Test=25; Workloads=10
        ClientInstall=50; ClientTest=45; Rotate=45; SqlSessions=5
    }
    # Check, offline export and cleanup remain available under existing access rules.
    if (!$estimates.ContainsKey($Stage)) { return }
    $required = $estimates[$Stage] + 20
    $expiry = [datetimeoffset]$Manifest.localExpiresUtc
    if ($expiry -lt $Now.AddMinutes($required)) {
        throw "Run 09 requires at least $required minutes remaining for $Stage including a 20-minute cleanup reserve. Pause and check the operator deadline."
    }
}

# Terraform show -json reads the creation time from the signed-off plan bytes.
# Never use the file modification time or the time of the most recent review.
function Assert-Client09PlanTime($Projection,[datetimeoffset]$Now = [datetimeoffset]::UtcNow) {
    $stamp = $Projection['timestamp']
    if ($stamp -is [string] -and $stamp -cmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,7})?Z\z') {
        try { $stamp = [datetimeoffset]$stamp } catch { throw 'Invalid Run 09 plan timestamp.' }
    }
    if ($stamp -isnot [datetimeoffset] -and ($stamp -isnot [datetime] -or $stamp.Kind -ne 'Utc')) {
        throw 'Missing or invalid Run 09 plan timestamp.'
    }
    $age = $Now - [datetimeoffset]$stamp
    if ($age.TotalSeconds -lt 0 -or $age.TotalMinutes -ge 15) {
        throw 'Run 09 requires a saved plan less than 15 minutes old. Check the clock, then run Plan and review it again.'
    }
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
