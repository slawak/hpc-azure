#requires -Version 7.4
# Offline checks for this module's two literal provider pins. Terraform init
# -lockfile=readonly checks the actual packages and Terraform validates the HCL.
# https://developer.hashicorp.com/terraform/language/files/dependency-lock
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Join-Path $PSScriptRoot '..'
$versions = Get-Content -Raw -LiteralPath "$root/infra/versions.tf"
$lock = Get-Content -Raw -LiteralPath "$root/infra/.terraform.lock.hcl"
$approved = Get-Content -Raw -LiteralPath "$root/agent/access/Lab.files.json" | ConvertFrom-Json -AsHashtable

$providerBlocks = [regex]::Matches($lock, '(?ms)^provider "([^"]+)" \{(.*?)^\}')
if ($providerBlocks.Count -ne 2) { throw 'Review changes to the provider set.' }
foreach ($name in 'azurerm','random') {
    $package = "hashicorp/$name"
    $literal = '(?m)^\s*' + $name + '\s*=\s*\{\s*source\s*=\s*"' + $package +
        '"\s*version\s*=\s*"([0-9]+\.[0-9]+\.[0-9]+)"\s*\}'
    if ($versions -cnotmatch $literal) { throw "Require an exact, stable $package pin in infra/versions.tf." }
    $version = $Matches[1]
    $provider = @($providerBlocks | Where-Object { $_.Groups[1].Value -ceq "registry.terraform.io/$package" })
    if ($provider.Count -ne 1) { throw "Require a single $package entry in infra/.terraform.lock.hcl." }
    $body = $provider[0].Groups[2].Value
    foreach ($field in 'version','constraints') {
        if ($body -cnotmatch ('(?m)^\s*' + $field + '\s*=\s*"' + [regex]::Escape($version) + '"\s*$')) {
            throw "$package $field differs from $version. Regenerate and review infra/.terraform.lock.hcl."
        }
    }
    if ($body -cnotmatch '"h1:[A-Za-z0-9+/]{43}="' -or $body -cnotmatch '"zh:[0-9a-f]{64}"') {
        throw "$package is missing package checksums."
    }
    Write-Host "PASS exact dependency $package $version"
}

# Dependabot updates the active workflow. Manually reconcile the private
# example only after reviewing the upstream commit. Never enable it here.
$pins = foreach ($path in '.github/workflows/validate.yml','agent/examples/agent-check.yml') {
    $yaml = Get-Content -Raw -LiteralPath "$root/$path"
    $steps = [regex]::Matches($yaml, '(?m)^\s*(?:-\s+)?uses:\s+([^\s#]+)')
    if (!$steps.Count) { throw "Missing pinned actions in $path." }
    foreach ($step in $steps) {
        if ($step.Groups[1].Value -cnotmatch '^actions/checkout@([a-f0-9]{40})$') {
            throw "Review new actions and pin checkout by full SHA in $path."
        }
        $Matches[1]
    }
}
if (@($pins | Sort-Object -Unique).Count -ne 1) {
    throw 'Review checkout, then synchronize all pins including agent/examples/agent-check.yml.'
}

# Dependabot cannot authorize changes to the runtime manifest.
foreach ($path in 'infra/versions.tf','infra/.terraform.lock.hcl') {
    $actual = (Get-FileHash -LiteralPath "$root/$path" -Algorithm SHA256).Hash
    if ($actual -ne $approved[$path]) {
        throw "Unreviewed change to $path. See agent/research/dependabot.md before updating Lab.files.json."
    }
}

# Check the stored ruleset, independent of whether it is installed on GitHub.
$policy = Get-Content -Raw -LiteralPath "$root/.github/rulesets/hpc-ci-main.json" | ConvertFrom-Json
$checks = @($policy.rules | Where-Object type -eq 'required_status_checks')
$prs = @($policy.rules | Where-Object type -eq 'pull_request')
if ($policy.target -cne 'branch' -or $policy.enforcement -cne 'active' -or
    ($policy.conditions.ref_name.include -join ',') -cne 'refs/heads/main' -or
    $policy.conditions.ref_name.exclude.Count -or $policy.bypass_actors.Count -or
    $prs.Count -ne 1 -or $checks.Count -ne 1 -or
    !$checks[0].parameters.strict_required_status_checks_policy) {
    throw 'Require strict PR checks on main without bypasses.'
}
$required = @($checks[0].parameters.required_status_checks)
if ($required.Count -ne 1 -or $required[0].context -cne 'HPC CI' -or $required[0].integration_id -ne 15368) {
    throw 'Require the HPC CI check from GitHub Actions.'
}
Write-Host 'PASS matching checkout commit, provider manifest, reviewed runtime hashes and main ruleset template.'
