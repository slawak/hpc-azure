#requires -Version 7.4
<#
.SYNOPSIS
    Locally combines the pinned HPC lab archive with the committed agent extension.
.EXAMPLE
    ./Join-LabRepository.ps1 -LabZip ./HPC8364-ADCS-Labor.zip -Destination ./hpc-azure-ad
.NOTES
    Run from the trusted extension checkout as an unprivileged user. No Azure
    login, deployment, remote repository or publication is required.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$LabZip,
    [Parameter(Mandatory)][string]$Destination
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$releaseHash = '476e7f1025f492549e188b48bf85abee354b0888068b0a763569cdc952cb8913'
$originalMain = '6e97e41'
$originalWorkgroup = '1b8a8c3'
$target = $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Destination)
$parent = [IO.Path]::GetDirectoryName($target)
if (!$parent -or !(Test-Path -LiteralPath $parent -PathType Container) -or (Test-Path -LiteralPath $target)) {
    throw 'Destination must be new with an existing private parent directory.'
}
$archive = Get-Item -LiteralPath $LabZip -Force
if ($archive.PSIsContainer -or $archive.Length -gt 2MB) { throw 'Expected the original lab ZIP.' }
# Check and unzip the same in-memory buffer to avoid a pathname race.
$bytes = [IO.File]::ReadAllBytes($archive.FullName)
if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) -ne $releaseHash) {
    throw 'Unrecognized release. Use the original unmodified HPC8364-ADCS-Labor.zip.'
}
if (!(Test-Path -LiteralPath "$PSScriptRoot/.git" -PathType Container)) {
    throw 'Run this script from the trusted agent repository with its own .git directory.'
}
$git = (Get-Command git -CommandType Application)[0].Source

# No shell, pager, user's global configuration, inherited GIT_DIR, hooks, remote
# protocols or credential helpers. stdout is a byte stream for git cat-file.
# https://git-scm.com/docs/git#Documentation/git.txt-GIT_CONFIG_NOSYSTEM
function Invoke-IsolatedGit {
    param([string]$Repository,[string[]]$Arguments,[switch]$Binary)
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = $git
    $info.WorkingDirectory = $Repository
    $info.UseShellExecute = $false
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.Environment.Clear()
    foreach ($key in 'PATH','SystemRoot','SystemDrive','WINDIR','COMSPEC','TMP','TEMP','TMPDIR') {
        $value = [Environment]::GetEnvironmentVariable($key)
        if ($value) { $info.Environment[$key] = $value }
    }
    $info.Environment['HOME'] = $isolated
    $info.Environment['XDG_CONFIG_HOME'] = $isolated
    $info.Environment['GIT_CONFIG_NOSYSTEM'] = '1'
    $info.Environment['GIT_CONFIG_GLOBAL'] = (Join-Path $isolated 'empty')
    $info.Environment['GIT_ATTR_NOSYSTEM'] = '1'
    $info.Environment['GIT_TERMINAL_PROMPT'] = '0'
    $info.Environment['GIT_ALLOW_PROTOCOL'] = 'none'
    $info.Environment['GIT_NO_LAZY_FETCH'] = '1'
    $info.Environment['GIT_NO_REPLACE_OBJECTS'] = '1'
    $info.Environment['LC_ALL'] = 'C'
    foreach ($arg in @('--no-pager','-c',"core.hooksPath=$isolated",'-c','core.fsmonitor=false',
        '-c','core.autocrlf=false','-c','core.untrackedCache=false','-c','commit.gpgSign=false',
        '-c','maintenance.auto=false','-c','gc.auto=0','-c','credential.helper=',
        '-c','user.name=HPC Lab','-c','user.email=lab@example.invalid') + $Arguments) {
        $info.ArgumentList.Add($arg)
    }
    $process = [Diagnostics.Process]::Start($info)
    $buffer = [IO.MemoryStream]::new()
    try {
        $stderr = $process.StandardError.ReadToEndAsync()
        $stdout = $process.StandardOutput.BaseStream.CopyToAsync($buffer)
        if (!$process.WaitForExit(30000)) { $process.Kill($true); throw 'Local Git command timed out.' }
        $stdout.GetAwaiter().GetResult() | Out-Null
        $null = $stderr.GetAwaiter().GetResult()
        if ($process.ExitCode) { throw "Local git $($Arguments[0]) failed ($($process.ExitCode))." }
        if ($Binary) { return ,$buffer.ToArray() }
        return [Text.Encoding]::UTF8.GetString($buffer.ToArray()).TrimEnd("`r","`n")
    } finally { $buffer.Dispose(); $process.Dispose() }
}

function Assert-LabHistory {
    param([string]$Main,[string]$Workgroup)
    $branches = Invoke-IsolatedGit $lab @('for-each-ref','--format=%(refname)','refs/heads/')
    if (($branches -replace "`r",'') -cne "refs/heads/main`nrefs/heads/workgroup" -or
        (Invoke-IsolatedGit $lab @('symbolic-ref','HEAD')) -cne 'refs/heads/main' -or
        (Invoke-IsolatedGit $lab @('rev-parse','refs/heads/main')) -cne $Main -or
        (Invoke-IsolatedGit $lab @('rev-parse','refs/heads/workgroup')) -cne $Workgroup -or
        (Invoke-IsolatedGit $lab @('remote')) -or
        (Invoke-IsolatedGit $lab @('status','--porcelain','--untracked-files=all'))) {
        throw 'Unexpected branches, remote, HEAD or working tree changes.'
    }
    $null = Invoke-IsolatedGit $lab @('fsck','--strict','--full')
}

function Copy-AgentSnapshot {
    param([string]$Revision)
    # ls-tree reads HEAD, not the staging area or external files. Every included
    # path must be a regular Git blob. No .git, local plans, tokens or controller state.
    # https://git-scm.com/docs/git-ls-tree
    # https://git-scm.com/docs/git-cat-file
    $paths = @('access/','docs/','research/','tests/','examples/','README.md','.gitignore','Join-LabRepository.ps1')
    $tree = Invoke-IsolatedGit $PSScriptRoot (@('ls-tree','-r','--full-tree',$Revision,'--') + $paths)
    $approved = @(
        '\A(?:README\.md|\.gitignore|Join-LabRepository\.ps1)\z',
        '\Aaccess/(?:[A-Za-z0-9._-]+\.ps1|(?:Guard\.rules|Operate\.actions|Infra\.actions)\.json)\z',
        '\A(?:docs|research)/[A-Za-z0-9._-]+\.(?:md|pdf)\z',
        '\Atests/[A-Za-z0-9._-]+\.(?:ps1|py)\z',
        '\Aexamples/[A-Za-z0-9._-]+\.(?:ps1|md|yml|yaml)\z'
    ) -join '|'
    $blobs = @{}
    foreach ($row in $tree -split '\r?\n') {
        if ($row -cnotmatch '\A(100644|100755) blob ([a-f0-9]{40})\t(.+)\z') {
            throw 'Unexpected Git object, symlink or submodule in extension.'
        }
        $name = $Matches[3]
        $id = $Matches[2]
        if ($name -cnotmatch $approved) { continue }
        if ($blobs.ContainsKey($name) -or $blobs.Count -ge 200) { throw 'Unexpected extension inventory.' }
        $raw = Invoke-IsolatedGit $PSScriptRoot @('cat-file','blob',$id) -Binary
        if ($raw.Length -gt 8MB -or [Text.Encoding]::ASCII.GetString($raw) -match '-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----') {
            throw 'Refusing unexpected binary size or private key material.'
        }
        $file = Join-Path $lab "agent/$name"
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file))
        [IO.File]::WriteAllBytes($file,$raw)
        $blobs[$name] = $id
    }
    foreach ($required in 'README.md','.gitignore','Join-LabRepository.ps1','access/New-AgentAccess.ps1','access/Initialize-AgentWorkspace.ps1') {
        if (!$blobs.ContainsKey($required)) { throw "Missing committed extension file $required." }
    }
    return $blobs
}

if (!$PSCmdlet.ShouldProcess($target,'Create a local lab checkout and one new main commit')) { return }
$staging = Join-Path $parent ('.lab-join-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $staging
try {
    if (!$IsWindows) { [IO.File]::SetUnixFileMode($staging,[IO.UnixFileMode]'UserRead,UserWrite,UserExecute') }
    $isolated = Join-Path $staging 'empty-config'
    $null = [IO.Directory]::CreateDirectory($isolated)
    [IO.File]::WriteAllBytes((Join-Path $isolated 'empty'),[byte[]]@())
    $lab = Join-Path $staging 'hpc-azure-ad'
    $stream = [IO.MemoryStream]::new($bytes,$false)
    $zip = [IO.Compression.ZipArchive]::new($stream,[IO.Compression.ZipArchiveMode]::Read)
    try {
        foreach ($entry in $zip.Entries) {
            if ($entry.FullName -cnotmatch '\Ahpc-azure-ad/' -or $entry.FullName -match '(?:\\|:|/\.\./|/\.git/(?:hooks/|objects/info/alternates)|/agent/)' -or
                (($entry.ExternalAttributes -shr 16) -band 0xf000) -eq 0xa000) {
                throw 'Unexpected lab archive path, hook or symlink.'
            }
        }
        [IO.Compression.ZipFileExtensions]::ExtractToDirectory($zip,$staging)
    } finally { $zip.Dispose(); $stream.Dispose() }
    $settings = [IO.File]::ReadAllText((Join-Path $lab '.git/config'))
    if ($settings -match '(?im)^\s*(?:\[(?:remote|include|filter|alias)|hooksPath\s*=|fsmonitor\s*=)') {
        throw 'Unexpected local Git configuration.'
    }
    $main = Invoke-IsolatedGit $lab @('rev-parse','refs/heads/main')
    $workgroup = Invoke-IsolatedGit $lab @('rev-parse','refs/heads/workgroup')
    if (!$main.StartsWith($originalMain) -or !$workgroup.StartsWith($originalWorkgroup)) { throw 'Unexpected lab revisions.' }
    Assert-LabHistory $main $workgroup
    $revision = Invoke-IsolatedGit $PSScriptRoot @('rev-parse','--verify','HEAD^{commit}')
    $included = Copy-AgentSnapshot $revision
    $null = Invoke-IsolatedGit $lab @('add','--force','--','agent')
    $null = Invoke-IsolatedGit $lab @('commit','--no-gpg-sign','-m',"Add isolated Azure agent access from $revision")
    $head = Invoke-IsolatedGit $lab @('rev-parse','HEAD')
    Assert-LabHistory $head $workgroup
    if ((Invoke-IsolatedGit $lab @('rev-parse','HEAD^')) -cne $main) { throw 'Lab ancestry changed.' }
    $diff = Invoke-IsolatedGit $lab @('diff','--no-ext-diff','--name-only',$main,$head)
    if (@($diff -split '\r?\n').Count -ne $included.Count) { throw 'Unexpected number of committed files.' }
    foreach ($name in $included.Keys) {
        if ((Invoke-IsolatedGit $lab @('rev-parse',"HEAD:agent/$name")) -cne $included[$name]) {
            throw 'Committed extension does not match the source blob.'
        }
    }
    if (!$IsWindows) { [IO.File]::SetUnixFileMode($lab,[IO.UnixFileMode]'UserRead,UserWrite,UserExecute') }
    [IO.Directory]::Move($lab,$target)
    [pscustomobject]@{
        destination=$target; main=$head; previousMain=$main; workgroup=$workgroup
        extension=$revision; files=$included.Count; published=$false
    }
} finally {
    if (Test-Path -LiteralPath $staging) { Remove-Item -LiteralPath $staging -Force -Recurse }
}
