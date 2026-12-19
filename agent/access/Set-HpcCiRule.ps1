#requires -Version 7.4
# Operator-only helper for one repository. No token argument, update or delete.
# https://docs.github.com/en/rest/repos/rules#create-a-repository-ruleset
# https://cli.github.com/manual/gh_api
[CmdletBinding(SupportsShouldProcess)]
param([switch]$Apply)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($env:CI -or $env:GITHUB_ACTIONS -or $env:ACTIONS_ID_TOKEN_REQUEST_URL -or
    $env:GH_TOKEN -or $env:GITHUB_TOKEN -or $env:GH_DEBUG) {
    throw 'Use an isolated operator machine with an interactive gh login outside CI.'
}
$gh = (Get-Command gh -CommandType Application -ErrorAction Stop)[0].Source
$repo = 'slawak/hpc-azure'
$repoId = 1502927080
$ruleFile = Join-Path $PSScriptRoot '../../.github/rulesets/hpc-ci-main.json'
$bytes = [IO.File]::ReadAllBytes($ruleFile)
if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)) -ne
    'b11ab19bdff94f9f1ec241df3dcead530292179221ddf12fa5ade346ad5bd153') {
    throw 'Ruleset template changed. Review the intended protection before updating the approved hash.'
}
$payload = [Text.Encoding]::UTF8.GetString($bytes)
$template = $payload | ConvertFrom-Json -AsHashtable

function Invoke-RepositoryApi([string]$Path, [switch]$Create) {
    $PSNativeCommandUseErrorActionPreference = $false
    $endpoint = "repos/$repo$Path"
    if ($Create) {
        if (!$Apply -or $Path -cne '/rulesets') { throw 'Unexpected ruleset request.' }
        $reply = $payload | & $gh api --hostname github.com --method POST --input - $endpoint 2>$null
    } else {
        $reply = & $gh api --hostname github.com --method GET $endpoint 2>$null
    }
    if ($LASTEXITCODE) { throw "GitHub API request failed for $endpoint. Check the server state before retrying." }
    return ,(($reply -join "`n") | ConvertFrom-Json -AsHashtable -NoEnumerate)
}

function Assert-InstalledRule($Id) {
    if ([string]$Id -cnotmatch '^[1-9][0-9]*$') { throw 'Missing ruleset ID.' }
    $remote = Invoke-RepositoryApi "/rulesets/$Id"
    $pr = @($remote.rules | Where-Object type -eq 'pull_request')
    $status = @($remote.rules | Where-Object type -eq 'required_status_checks')
    if ($remote.id -ne $Id -or $remote.name -cne $template.name -or $remote.target -cne 'branch' -or
        $remote.enforcement -cne 'active' -or $remote.bypass_actors.Count -ne 0 -or
        ($remote.conditions.ref_name.include -join ',') -cne 'refs/heads/main' -or
        $remote.conditions.ref_name.exclude.Count -or $remote.rules.Count -ne 2 -or
        $pr.Count -ne 1 -or $status.Count -ne 1) { throw 'Unexpected existing ruleset. Review in GitHub.' }
    foreach ($key in $template.rules[0].parameters.Keys) {
        if (!$pr[0].parameters.Contains($key) -or $pr[0].parameters[$key] -ne $template.rules[0].parameters[$key]) {
            throw 'Unexpected pull request requirements. Review in GitHub.'
        }
    }
    $checks = $status[0].parameters.required_status_checks
    if (!$status[0].parameters.strict_required_status_checks_policy -or $checks.Count -ne 1 -or
        $checks[0].context -cne 'HPC CI' -or $checks[0].integration_id -ne 15368) {
        throw 'Unexpected required check. Review in GitHub.'
    }
}

$metadata = Invoke-RepositoryApi ''
if ($metadata.id -ne $repoId -or $metadata.owner.id -ne 5278810 -or $metadata.full_name -cne $repo -or
    $metadata.default_branch -cne 'main' -or !$metadata.permissions.admin) {
    throw 'Require the repository administrator of the original slawak/hpc-azure with default branch main.'
}
$branch = Invoke-RepositoryApi '/branches/main'
$sha = $branch.commit.sha
if ($branch.name -cne 'main' -or $sha -cnotmatch '^[a-f0-9]{40}$') { throw 'Invalid main branch.' }
$rules = Invoke-RepositoryApi '/rulesets?includes_parents=true&per_page=100'
if ($rules -isnot [array] -or $rules.Count -ge 100) { throw 'Cannot verify the complete ruleset list.' }
$matchesByName = @($rules | Where-Object name -eq $template.name)
if ($matchesByName.Count -gt 1) { throw 'Duplicate rules. Review in GitHub.' }
if ($matchesByName.Count -eq 1) {
    Assert-InstalledRule $matchesByName[0].id
    return [pscustomobject]@{repository=$repo; main=$sha; result='Already installed'; id=$matchesByName[0].id}
}
if ($branch.protected) { throw 'main already has protection. Reconcile existing rules manually.' }

# Verify the named check, its originating app and the exact workflow run for main.
# https://docs.github.com/en/rest/checks/runs#list-check-runs-for-a-git-reference
$checks = Invoke-RepositoryApi "/commits/$sha/check-runs?check_name=HPC%20CI&filter=latest&per_page=100"
if ($checks.total_count -ne 1 -or $checks.check_runs.Count -ne 1) { throw 'Expected one recent HPC CI check.' }
$check = $checks.check_runs[0]
if ($check.name -cne 'HPC CI' -or $check.app.id -ne 15368 -or $check.app.slug -cne 'github-actions' -or
    $check.head_sha -cne $sha -or $check.status -cne 'completed' -or $check.conclusion -cne 'success' -or
    $check.details_url -cnotmatch '^https://github\.com/slawak/hpc-azure/actions/runs/([0-9]+)/job/[0-9]+$') {
    throw 'Require a successful GitHub Actions HPC CI check on the current main commit.'
}
$run = Invoke-RepositoryApi "/actions/runs/$($Matches[1])"
if ($run.repository.id -ne $repoId -or $run.head_sha -cne $sha -or $run.head_branch -cne 'main' -or
    $run.path -cne '.github/workflows/validate.yml' -or $run.event -cnotin 'push','workflow_dispatch' -or
    $run.status -cne 'completed' -or $run.conclusion -cne 'success') { throw 'Unexpected HPC CI workflow run.' }

$result = [ordered]@{repository=$repo; main=$sha; check='HPC CI'; result='Dry run'; id=$null}
if ($Apply -and $PSCmdlet.ShouldProcess("$repo main", 'Require PRs and strict HPC CI with no bypass')) {
    $latest = Invoke-RepositoryApi '/branches/main'
    if ($latest.commit.sha -cne $sha -or $latest.protected) { throw 'main changed during verification. Check again.' }
    # Only create. Never overwrite another rule or retry a write with an unknown outcome.
    $created = Invoke-RepositoryApi '/rulesets' -Create
    Assert-InstalledRule $created.id
    $result.result = 'Installed'
    $result.id = $created.id
}
[pscustomobject]$result
