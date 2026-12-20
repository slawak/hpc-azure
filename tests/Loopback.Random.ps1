#requires -Version 7.4
# Linux only. The caller verifies the local provider binaries first. Terraform's
# dev_overrides bypass lockfile verification, so never use them for deployment.
# https://developer.hashicorp.com/terraform/cli/config/config-file#development-overrides-for-provider-developers
function Test-LoopbackRandom($Context, [string]$Root, [string]$Main) {
    $RandomVersion = $Context.Random
    # Copy only the two Random resources and their node map from the approved lab.
    # No lab backend, Azure provider, user variables or existing state are loaded.
    $nodes = [regex]::Match($main, '(?ms)^  hpc_nodes = \{.*?^  \}\r?\n  nodes += merge\([^\r\n]+\)')
    $blocks = [regex]::Matches($main, '(?ms)^resource "random_(?:id|password)" "lab" \{\r?\n.*?^\}')
    if (!$nodes.Success -or $blocks.Count -ne 2) { throw 'Review the Random test fixture against infra/main.tf.' }
    $fixture = @"
terraform {
  required_providers {
    random = {
      source  = "hashicorp/random"
      version = "$RandomVersion"
    }
  }
}

# Exercise the default four-VM topology and its nine passwords.
variable "workgroup_ca" {
  type    = bool
  default = false
}

locals {
$($nodes.Value)
}
$($blocks[0].Value)
$($blocks[1].Value)

# A persisted output also makes a change to the generated ID visible to plan.
output "fixture_id" {
  value     = random_id.lab.hex
  sensitive = true

  precondition {
    condition = (
      can(regex("^[0-9a-f]{8}$", random_id.lab.hex)) &&
      length(random_password.lab) == 9 &&
      length(distinct([for p in random_password.lab : p.result])) == 9 &&
      alltrue([for p in random_password.lab : (
        issensitive(p.result) &&
        length(p.result) == 32 &&
        length(regexall("[a-z]", p.result)) >= 4 &&
        length(regexall("[A-Z]", p.result)) >= 4 &&
        length(regexall("[0-9]", p.result)) >= 4 &&
        length(regexall("[_!+-]", p.result)) >= 2 &&
        length(regexall("[^a-zA-Z0-9_!+-]", p.result)) == 0
      )])
    )
    error_message = "The generated lab ID or password set failed the contract."
  }
}
"@

    # Never capture provider diagnostics, output or state in the parent session.
    function Invoke-RandomTerraform([string[]]$Arguments) {
        $info = [Diagnostics.ProcessStartInfo]::new($Context.Terraform)
        $info.WorkingDirectory = $scratch
        $info.UseShellExecute = $false
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $info.Environment.Clear()
        foreach ($pair in $Context.Environment) {
            $key, $value = $pair -split '=',2
            $info.Environment[$key] = $value
        }
        foreach ($item in $Arguments) { $info.ArgumentList.Add($item) }
        $process = [Diagnostics.Process]::Start($info)
        try {
            $stdout = $process.StandardOutput.BaseStream.CopyToAsync([IO.Stream]::Null)
            $stderr = $process.StandardError.BaseStream.CopyToAsync([IO.Stream]::Null)
            if (!$process.WaitForExit(120000)) { throw "Random $($Arguments[0]) timed out." }
            $null = $stdout.GetAwaiter().GetResult()
            $null = $stderr.GetAwaiter().GetResult()
            if ($process.ExitCode -ne 0) { throw "Random $($Arguments[0]) returned exit code $($process.ExitCode)." }
        } finally {
            if (!$process.HasExited) { $process.Kill($true); $process.WaitForExit() }
            $process.Dispose()
        }
    }

    $scratch = Join-Path $Root "random"
    $null = [IO.Directory]::CreateDirectory($scratch, [IO.UnixFileMode]'UserRead,UserWrite,UserExecute')
    try {
        [IO.File]::WriteAllText("$scratch/main.tf", $fixture)
        Invoke-RandomTerraform @('validate')
        Invoke-RandomTerraform @('apply','-auto-approve')
        if (![IO.File]::Exists("$scratch/terraform.tfstate")) { throw 'Missing disposable local Random state.' }
        # With -detailed-exitcode both errors (1) and changes (2) fail this test.
        Invoke-RandomTerraform @('plan','-detailed-exitcode')
    } finally {
        [IO.Directory]::Delete($scratch, $true)
    }
    Write-Host "PASS Random $RandomVersion generated nine unique compliant passwords and a stable four-byte ID. Replan found no changes."
}
