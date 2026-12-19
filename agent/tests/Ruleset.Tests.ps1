#requires -Version 7.4
# Hosted CI runs this only with a synthetic gh executable isolated by PATH.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (!$IsLinux) { Write-Host 'SKIP synthetic gh uses a Linux shell.'; return }
$entry = Join-Path $PSScriptRoot '../access/Set-HpcCiRule.ps1'
$rule = Join-Path $PSScriptRoot '../../.github/rulesets/hpc-ci-main.json'
$tmp = [IO.Directory]::CreateTempSubdirectory('hpc-ci-test-').FullName
$saved = @{}
$sha = 'a' * 40
function Write-Reply($Name, $Value) {
    ConvertTo-Json -InputObject $Value -Depth 20 | Set-Content -LiteralPath "$tmp/$Name"
}
function Require-Blocked([scriptblock]$Operation,[string]$Expected) {
    try { & $Operation } catch {
        if ($_.Exception.Message -like $Expected -and !(Test-Path "$tmp/submitted")) { return }
        throw
    }
    throw "Failed to reject $Expected"
}
try {
    @'
#!/bin/sh
set -eu
[ "$1" = api ] && [ "$2" = --hostname ] && [ "$3" = github.com ] && [ "$4" = --method ] || exit 11
cd "$TEST_REPLIES"
if [ "$5" = POST ]; then
    [ "$6" = --input ] && [ "$7" = - ] && [ "$8" = repos/slawak/hpc-azure/rulesets ] || exit 12
    [ ! -f submitted ] || exit 13
    /bin/cat > submitted
    echo '{"id":42}'
    exit 0
fi
[ "$5" = GET ] || exit 14
case "$6" in
    repos/slawak/hpc-azure) /bin/cat metadata ;;
    repos/slawak/hpc-azure/branches/main)
        if [ -f advance ] && [ -f seen ]; then /bin/cat advanced; else /bin/cat branch; fi
        : > seen ;;
    repos/slawak/hpc-azure/rulesets\?includes_parents=true\&per_page=100) /bin/cat list ;;
    repos/slawak/hpc-azure/rulesets/42) /bin/cat rule ;;
    repos/slawak/hpc-azure/commits/*/check-runs\?check_name=HPC%20CI\&filter=latest\&per_page=100) /bin/cat checks ;;
    repos/slawak/hpc-azure/actions/runs/99) /bin/cat run ;;
    *) exit 15 ;;
esac
'@ | Set-Content -LiteralPath "$tmp/gh"
    [IO.File]::SetUnixFileMode("$tmp/gh",[IO.UnixFileMode]'UserRead,UserExecute,UserWrite')
    foreach ($k in 'CI','GITHUB_ACTIONS','ACTIONS_ID_TOKEN_REQUEST_URL','GH_TOKEN','GITHUB_TOKEN','GH_DEBUG','PATH','TEST_REPLIES') {
        $saved[$k]=[Environment]::GetEnvironmentVariable($k)
        Remove-Item "Env:$k" -ErrorAction SilentlyContinue
    }
    $env:PATH = $env:TEST_REPLIES = $tmp
    if ((Get-Command gh -CommandType Application)[0].Source -cne "$tmp/gh") { throw 'Mock gh unavailable.' }
    $meta = @{id=1502927080;owner=@{id=5278810};full_name='slawak/hpc-azure';default_branch='main';permissions=@{admin=$true}}
    $branch = @{name='main';commit=@{sha=$sha};protected=$false}
    $check = @{name='HPC CI';app=@{id=15368;slug='github-actions'};head_sha=$sha;status='completed';conclusion='success'
               details_url='https://github.com/slawak/hpc-azure/actions/runs/99/job/123'}
    $checks = @{total_count=1;check_runs=@($check)}
    $run = @{repository=@{id=1502927080};head_sha=$sha;head_branch='main';event='push';path='.github/workflows/validate.yml'
             status='completed';conclusion='success'}
    $installed = Get-Content -Raw -LiteralPath $rule | ConvertFrom-Json -AsHashtable
    $installed.id = 42
    Write-Reply metadata $meta
    Write-Reply branch $branch
    Write-Reply list @()
    Write-Reply checks $checks
    Write-Reply run $run
    Write-Reply rule $installed
    $preview = & $entry
    $null = & $entry -Apply -WhatIf
    if ($preview.result -ne 'Dry run' -or (Test-Path "$tmp/submitted")) { throw 'Unexpected write.' }
    $env:CI = 'true'
    Require-Blocked { & $entry -Apply } '*operator*'
    Remove-Item Env:CI
    foreach ($bad in 'failure','skipped','cancelled') {
        $check.conclusion = $bad
        Write-Reply checks $checks
        Require-Blocked { & $entry -Apply } '*successful*'
    }
    $check.conclusion = 'success'
    $check.app.id = 1
    Write-Reply checks $checks
    Require-Blocked { & $entry -Apply } '*successful*'
    $check.app.id = 15368
    Write-Reply checks $checks
    $run.path = '.github/workflows/other.yml'
    Write-Reply run $run
    Require-Blocked { & $entry -Apply } '*workflow run*'
    $run.path = '.github/workflows/validate.yml'
    Write-Reply run $run
    $meta.permissions.admin = $false
    Write-Reply metadata $meta
    Require-Blocked { & $entry -Apply } '*administrator*'
    $meta.permissions.admin = $true
    Write-Reply metadata $meta
    $branch.protected = $true
    Write-Reply branch $branch
    Require-Blocked { & $entry -Apply } '*already has protection*'
    $branch.protected = $false
    Write-Reply branch $branch
    Write-Reply advanced @{name='main';protected=$false;commit=@{sha='b'*40}}
    Remove-Item "$tmp/seen"
    New-Item -ItemType File -Path "$tmp/advance" | Out-Null
    Require-Blocked { & $entry -Apply } '*changed*'
    Remove-Item "$tmp/advance"

    $created = & $entry -Apply
    if ($created.result -ne 'Installed' -or $created.id -ne 42 -or
        (Get-Content -Raw "$tmp/submitted").Trim() -cne (Get-Content -Raw $rule).Trim()) { throw 'Wrong submitted rule.' }
    Remove-Item "$tmp/submitted"
    Write-Reply list @(@{name=$installed.name;id=42})
    if ((& $entry -Apply).result -ne 'Already installed' -or (Test-Path "$tmp/submitted")) { throw 'Duplicate rule.' }
    $installed.bypass_actors = @(@{actor_type='RepositoryRole'})
    Write-Reply rule $installed
    Require-Blocked { & $entry -Apply } '*existing ruleset*'
    Write-Host 'PASS isolated gh ruleset dry run, explicit create, readback, duplicate and rejection tests.'
} finally {
    foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k,$saved[$k]) }
    Remove-Item -LiteralPath $tmp -Recurse -Force
}
