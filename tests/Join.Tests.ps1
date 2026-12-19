#requires -Version 7.4
# Synthetic repositories and ZIP only. The production digest and commit checks
# stay fixed. A disposable script copy is pinned to each deliberately small fixture.
[CmdletBinding()]
param([string]$LabZip)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$scriptFile = Join-Path $PSScriptRoot '../Join-LabRepository.ps1'
$git = (Get-Command git -CommandType Application)[0].Source
$base = [IO.Directory]::CreateTempSubdirectory('hpc-join-').FullName
$lab = Join-Path $base 'hpc-azure-ad'
$extension = Join-Path $base 'agent source'
$isolated = Join-Path $base 'empty'
$archive = Join-Path $base 'lab.zip'
$joined = Join-Path $base 'joined lab'
$fixtureScript = Join-Path $extension 'Join-LabRepository.ps1'
function Assert-Test($Ok,$Message) { if (!$Ok) { throw $Message } }
function Expect-Error($Block,$Pattern) {
    try { & $Block } catch { if ($_.Exception.Message -like $Pattern) { return }; throw }
    throw "Expected $Pattern"
}
function Invoke-FixtureGit($Folder,[string[]]$Arguments) {
    $out = & $git -C $Folder -c "core.hooksPath=$isolated" -c core.fsmonitor=false -c core.autocrlf=false `
        -c user.name=Fixture -c user.email=fixture@example.invalid -c commit.gpgSign=false @Arguments
    if ($LASTEXITCODE) { throw "Git fixture setup failed at $($Arguments[0])." }
    return $out
}
function New-TestArchive {
    if (Test-Path -LiteralPath $archive) { Remove-Item -LiteralPath $archive }
    [IO.Compression.ZipFile]::CreateFromDirectory($lab,$archive,'Optimal',$true)
    $text = (Get-Content -Raw -LiteralPath $scriptFile).Replace(
        '476e7f1025f492549e188b48bf85abee354b0888068b0a763569cdc952cb8913',(Get-FileHash $archive).Hash)
    $text = $text.Replace("'6e97e41'","'$($head.Substring(0,7))'").Replace("'1b8a8c3'","'$($workgroup.Substring(0,7))'")
    [IO.File]::WriteAllText($fixtureScript,$text)
}
$old = @{}
try {
    # Git setup and postconditions must not touch the user's Git config or checkout.
    foreach ($item in Get-ChildItem Env: | Where-Object Name -like 'GIT_*') {
        $old[$item.Name]=$item.Value
        [Environment]::SetEnvironmentVariable($item.Name,$null)
    }
    $env:GIT_CONFIG_NOSYSTEM='1'
    $env:GIT_CONFIG_GLOBAL=Join-Path $base 'test.gitconfig'
    $env:GIT_ALLOW_PROTOCOL='none'
    $null = [IO.Directory]::CreateDirectory($isolated)
    foreach ($repo in $lab,$extension) {
        $null = [IO.Directory]::CreateDirectory($repo)
        $null = Invoke-FixtureGit $repo @('init','--initial-branch=main',"--template=$isolated")
    }
    Set-Content "$lab/README.md" 'workgroup'
    $null = Invoke-FixtureGit $lab @('add','README.md')
    $null = Invoke-FixtureGit $lab @('commit','-m','workgroup fixture')
    $null = Invoke-FixtureGit $lab @('branch','workgroup')
    $workgroup = Invoke-FixtureGit $lab @('rev-parse','HEAD')
    Set-Content "$lab/README.md" 'original main'
    $null = Invoke-FixtureGit $lab @('commit','-am','AD fixture')
    $head = Invoke-FixtureGit $lab @('rev-parse','HEAD')
    # Pack history as in the released Git archive. No network or remote clone.
    $null = Invoke-FixtureGit $lab @('repack','-ad')
    $null = Invoke-FixtureGit $lab @('pack-refs','--all')
    New-TestArchive
    foreach ($folder in 'research','docs','access','tests','examples','.lab','.github') {
        $null=[IO.Directory]::CreateDirectory((Join-Path $extension $folder))
    }
    foreach ($name in '.gitignore','README.md','access/New-AgentAccess.ps1','access/Initialize-AgentWorkspace.ps1',
            'access/Guard.rules.json','examples/deploy.yml','tests/Local.Tests.ps1','docs/guide.md','research/source.md',
            'access/agent.json','.lab/state.json','.github/workflow.yml','tests/secret.pfx') {
        [IO.File]::WriteAllText((Join-Path $extension $name),"# fixture $name")
    }
    [IO.File]::WriteAllBytes("$extension/docs/guide.pdf",[byte[]](0,127,255,1,0,13,10))
    $null = Invoke-FixtureGit $extension @('add','--force','.')
    $null = Invoke-FixtureGit $extension @('commit','-m','trusted agent fixture')
    $extensionHead = Invoke-FixtureGit $extension @('rev-parse','HEAD')
    Set-Content "$extension/README.md" 'staged value'
    $null = Invoke-FixtureGit $extension @('add','README.md')
    Set-Content "$extension/README.md" 'uncommitted value'
    Set-Content "$extension/access/extra.ps1" 'untracked value'
    Expect-Error { & $scriptFile -LabZip $archive -Destination $joined } '*Unrecognized release*'
    Assert-Test (!(Test-Path -LiteralPath $joined)) 'Unknown ZIP extracted'
    # These hostile inherited settings would direct Git at a different checkout.
    $env:GIT_DIR = Join-Path $lab '.git'
    $env:GIT_WORK_TREE = $lab
    $env:GIT_CONFIG_COUNT = '1'
    $env:GIT_CONFIG_KEY_0 = 'commit.gpgSign'
    $env:GIT_CONFIG_VALUE_0 = 'true'
    try { $result = & $fixtureScript -LabZip $archive -Destination $joined }
    finally {
        foreach ($k in 'GIT_DIR','GIT_WORK_TREE','GIT_CONFIG_COUNT','GIT_CONFIG_KEY_0','GIT_CONFIG_VALUE_0') {
            [Environment]::SetEnvironmentVariable($k,$null)
        }
    }
    Assert-Test ($result.previousMain -eq $head -and $result.workgroup -eq $workgroup -and
        $result.extension -eq $extensionHead -and $result.files -eq 11 -and !$result.published) 'Incorrect merged inventory'
    Assert-Test ((Invoke-FixtureGit $joined @('rev-parse','main^')) -eq $head -and
        (Invoke-FixtureGit $joined @('rev-parse','workgroup')) -eq $workgroup -and
        (Invoke-FixtureGit $joined @('rev-list','--count','main')) -eq '3' -and
        (Invoke-FixtureGit $joined @('show','main:README.md')) -eq 'original main' -and
        (Invoke-FixtureGit $joined @('show','workgroup:README.md')) -eq 'workgroup') 'History changed'
    Assert-Test (!(Invoke-FixtureGit $joined @('status','--porcelain')) -and
        !(Invoke-FixtureGit $joined @('remote')) -and
        (Invoke-FixtureGit $extension @('rev-parse','HEAD')) -eq $extensionHead -and
        (Invoke-FixtureGit $lab @('rev-parse','HEAD')) -eq $head) 'Checkout altered or remote found'
    Assert-Test ((Get-Content -Raw "$joined/agent/README.md") -ceq '# fixture README.md' -and
        (Get-FileHash "$joined/agent/docs/guide.pdf").Hash -eq (Get-FileHash "$extension/docs/guide.pdf").Hash -and
        (Test-Path "$joined/agent/examples/deploy.yml")) 'Working-tree leak or binary corruption'
    foreach ($item in '.git','.lab','.github','access/extra.ps1','access/agent.json','tests/secret.pfx') {
        Assert-Test (!(Test-Path -LiteralPath "$joined/agent/$item")) "Unexpected file $item"
    }
    Expect-Error { & $fixtureScript -LabZip $archive -Destination $joined } '*Destination must be new*'
    $null = Invoke-FixtureGit $lab @('remote','add','origin','https://invalid.example.invalid/repo')
    New-TestArchive
    $bad = Join-Path $base 'rejected'
    Expect-Error { & $fixtureScript -LabZip $archive -Destination $bad } '*Unexpected local Git configuration*'
    $null = Invoke-FixtureGit $lab @('remote','remove','origin')
    $null = [IO.Directory]::CreateDirectory("$lab/.git/hooks")
    Set-Content "$lab/.git/hooks/pre-commit" 'inert fixture'
    New-TestArchive
    Expect-Error { & $fixtureScript -LabZip $archive -Destination $bad } '*Unexpected lab archive path*'
    Assert-Test (!(Test-Path -LiteralPath $bad) -and !(Get-ChildItem -LiteralPath $base -Filter '.lab-join-*' -Force)) 'Unclean failure'
    Write-Host 'PASS isolated Git fixture join, ancestry, approved HEAD blobs, byte preservation, remote/hook/hash rejection'
    if ($LabZip) {
        $real = & $scriptFile -LabZip $LabZip -Destination (Join-Path $base 'real')
        Assert-Test ($real.previousMain.StartsWith('6e97e41') -and $real.workgroup.StartsWith('1b8a8c3')) 'Wrong real lab'
        Write-Host 'PASS original pinned lab ZIP joined with committed extension'
    } else { Write-Host 'SKIP actual Git integration. Supply -LabZip with the original HPC8364-ADCS-Labor.zip.' }
} finally {
    foreach ($item in Get-ChildItem Env: | Where-Object Name -like 'GIT_*') {
        [Environment]::SetEnvironmentVariable($item.Name,$null)
    }
    foreach ($key in $old.Keys) { [Environment]::SetEnvironmentVariable($key,$old[$key]) }
    Remove-Item -LiteralPath $base -Recurse -Force
}
