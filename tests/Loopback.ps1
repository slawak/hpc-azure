#requires -Version 7.4
# Test-only helpers. Do not source from deployment, login or CI setup scripts.
# https://slawak.github.io/opentofu-sandbox-enabled/
# https://developer.hashicorp.com/terraform/cli/config/config-file#development-overrides-for-provider-developers

function Assert-LoopbackOptions([bool]$Enabled) {
    if (!$Enabled) { throw 'Specify -LoopbackProviders to enable test-only provider overrides.' }
    if (!$IsLinux) { throw 'The optional loopback providers require Linux.' }
    # Preparation and the existing projections also call terraform fmt.
    # Reject ambient overrides before any of these commands can use them.
    $ambient = Get-ChildItem Env: | Where-Object Name -Match '^TF_(CLI_|REATTACH_PROVIDERS|DATA_DIR|WORKSPACE|VAR_|LOG|PLUGIN_CACHE)'
    if ($ambient -or (Test-Path -LiteralPath "$HOME/.terraformrc")) {
        throw 'Use a clean shell without Terraform environment overrides or ~/.terraformrc for loopback tests.'
    }
}

function Assert-LoopbackVersions($Pins, [string]$Lock, $Manifest) {
    foreach ($name in 'azurerm','random') {
        $pin = $Pins.providers[$name]
        $source = "hashicorp/$name"
        $record = @($Manifest | Where-Object source -CEQ $source)
        $block = '(?ms)^provider "registry\.terraform\.io/' + $source + '" \{\s*version\s*=\s*"([^"]+)"'
        if ($Lock -cnotmatch $block -or $Matches[1] -cne $pin.version -or
            $record.Count -ne 1 -or $record[0].version -cne $pin.version -or
            $record[0].repo -cne "hashicorp/terraform-provider-$name" -or
            $record[0].sha -cne $pin.sha -or $pin.sha -cnotmatch '^[a-f0-9]{40}$') {
            throw "Loopback build for $source does not match the reviewed release and lock. Review tests/loopback.providers.json."
        }
    }
}

function Expand-LoopbackArchive([string]$Archive, [string]$Digest, [string]$Destination) {
    # Never extract paths supplied by the tarball. No installer or configure.sh runs.
    $wanted = @('providers.json','terraform-provider-azurerm','terraform-provider-random')
    $reader = $gzip = $null
    $file = [IO.File]::OpenRead($Archive)
    try {
        $actual = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($file))
        if ($actual -ne $Digest) { throw 'Loopback archive SHA-256 mismatch.' }
        $file.Position = 0
        $gzip = [IO.Compression.GZipStream]::new($file,[IO.Compression.CompressionMode]::Decompress)
        $reader = [System.Formats.Tar.TarReader]::new($gzip)
        while ($entry = $reader.GetNextEntry()) {
            $name = $entry.Name -creplace '^\./',''
            if ($name -cnotin $wanted) { continue }
            if ($entry.EntryType -notin 'RegularFile','V7RegularFile' -or
                $entry.Length -lt 1 -or $entry.Length -gt 512MB) {
                throw "Invalid loopback archive entry for $name."
            }
            $path = Join-Path $Destination $name
            $entry.ExtractToFile($path,$false)
            if ($name -ne 'providers.json') {
                [IO.File]::SetUnixFileMode($path,[IO.UnixFileMode]'UserRead,UserExecute')
            }
        }
        foreach ($name in $wanted) {
            if (![IO.File]::Exists("$Destination/$name")) { throw "Missing $name in loopback archive." }
        }
    } finally {
        if ($null -ne $reader) { $reader.Dispose() }
        if ($null -ne $gzip) { $gzip.Dispose() }
        $file.Dispose()
    }
}

function New-LoopbackContext([string]$Root, [string]$Archive, [switch]$WithOpenTofu) {
    $arch = switch ([Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture.ToString()) {
        'X64' { 'amd64' }
        'Arm64' { 'arm64' }
        default { throw 'Use an AMD64 or ARM64 Linux host.' }
    }
    $terraform = (Get-Command terraform -CommandType Application)[0].Source
    $tofu = if ($WithOpenTofu) { (Get-Command tofu -CommandType Application)[0].Source }
    $pins = Get-Content -Raw -LiteralPath "$PSScriptRoot/loopback.providers.json" | ConvertFrom-Json -AsHashtable
    $tag = $pins.tag
    if ($tag -cnotmatch '^[a-z0-9][a-z0-9._-]+$') { throw 'Invalid loopback release tag.' }
    $bin = [IO.Directory]::CreateDirectory("$Root/bin").FullName
    $homeDir = [IO.Directory]::CreateDirectory("$Root/home").FullName
    $local = "$Root/providers-linux-$arch.tar.gz"
    if ($Archive) {
        $path = Get-Item -LiteralPath $Archive -Force
        if ($path.PSIsContainer -or $path.LinkTarget -or $path.Length -gt 150MB) { throw 'Expected a regular provider archive.' }
        [IO.File]::Copy($path.FullName,$local)
    } else {
        $url = "https://github.com/slawak/opentofu-sandbox-enabled/releases/download/$tag/providers-linux-$arch.tar.gz"
        & (Get-Command curl -CommandType Application)[0].Source -q --proto '=https' --proto-redir '=https' -fsSL --retry 2 --max-time 180 --output $local $url
        if ($LASTEXITCODE) { throw 'Loopback download failed. Use -LoopbackArchive for a local copy.' }
    }
    Expand-LoopbackArchive $local $pins.archiveSha256[$arch] $bin
    $manifest = Get-Content -LiteralPath "$bin/providers.json" -Raw | ConvertFrom-Json -AsHashtable
    $lock = Get-Content -LiteralPath "$PSScriptRoot/../infra/.terraform.lock.hcl" -Raw
    Assert-LoopbackVersions $pins $lock $manifest

    # Explicitly map both provider registries. OpenTofu must
    # additionally resolve the registry.terraform.io addresses from our lock.
    # https://opentofu.org/docs/cli/config/config-file/
    # Quote paths as HCL and escape template introducers in a custom TMPDIR.
    $dir = ($bin | ConvertTo-Json -Compress).Replace('$'+'{','$$'+'{').Replace('%{','%%{')
    $config = "$Root/providers.tfrc"
    [IO.File]::WriteAllText($config,@"
disable_checkpoint = true
provider_installation {
  dev_overrides {
    "registry.terraform.io/hashicorp/azurerm" = $dir
    "registry.terraform.io/hashicorp/random" = $dir
    "registry.opentofu.org/hashicorp/azurerm" = $dir
    "registry.opentofu.org/hashicorp/random" = $dir
  }
}
"@)
    # Only these variables reach CLI/provider processes. Never export overrides.
    $settings = @('PATH=/usr/bin:/bin',"HOME=$homeDir","TMPDIR=$homeDir",
        'TF_IN_AUTOMATION=true','CHECKPOINT_DISABLE=1','TF_INPUT=false',
        'ARM_USE_CLI=false','ARM_USE_OIDC=false','ARM_USE_MSI=false',
        "TF_CLI_CONFIG_FILE=$config",'PLUGIN_FORCE_TCP=1')
    Write-Host "LOOPBACK TEST ONLY $tag ($arch), AzureRM $($pins.providers.azurerm.version), Random $($pins.providers.random.version)."
    return @{ Terraform=$terraform; Tofu=$tofu; Environment=$settings; Random=$pins.providers.random.version }
}

function Test-LoopbackSchema([string]$Cli, [string]$Module, [string[]]$Settings, [string]$Registry) {
    $json = & /usr/bin/env -i @Settings $Cli "-chdir=$Module" providers schema -json
    if ($LASTEXITCODE) { throw "Cannot load the $Registry schemas over loopback." }
    $doc = [Text.Json.JsonDocument]::Parse(($json -join "`n"))
    try {
        $schemas = $doc.RootElement.GetProperty('provider_schemas')
        $azure = $schemas.GetProperty("$Registry/hashicorp/azurerm").GetProperty('resource_schemas')
        $random = $schemas.GetProperty("$Registry/hashicorp/random").GetProperty('resource_schemas')
        $link = $azure.GetProperty('azurerm_private_dns_zone_virtual_network_link').GetProperty('block').GetProperty('attributes')
        $password = $random.GetProperty('random_password').GetProperty('block').GetProperty('attributes')
        if (!$link.GetProperty('private_dns_zone_id').GetProperty('required').GetBoolean() -or
            !$password.GetProperty('result').GetProperty('sensitive').GetBoolean()) {
            throw "Unexpected DNS or password schema from $Registry."
        }
        Write-Host "PASS live provider schemas via $Registry addresses. DNS zone ID required, password result sensitive."
    } finally { $doc.Dispose() }
}

function Test-LoopbackModule($Context, [string]$Module, [string]$Suite, [int]$Count, [switch]$Base) {
    $profileName = if ($Base) { 'Base' } else { Split-Path (Split-Path $Module) -Leaf }
    Write-Host "LOOPBACK $profileName / $Suite ($Count runs)"
    $settings = $Context.Environment
    $terraform = $Context.Terraform
    $lock = "$Module/.terraform.lock.hcl"
    $before = (Get-FileHash -LiteralPath $lock).Hash
    # dev_overrides supplies both plugins directly. Do not initialize a backend,
    # access registries, rewrite the lock or run a real Azure plan/apply.
    & /usr/bin/env -i @settings $terraform "-chdir=$Module" validate -no-color
    if ($LASTEXITCODE) { throw 'Loopback Terraform validation failed.' }
    if ($Base) { Test-LoopbackSchema $terraform $Module $settings 'registry.terraform.io' }
    if ($Context.Tofu) {
        # The lab uses Terraform-specific mocks, not OpenTofu test syntax.
        # https://opentofu.org/docs/cli/commands/validate/
        & /usr/bin/env -i @settings $Context.Tofu "-chdir=$Module" validate -no-tests -no-color
        if ($LASTEXITCODE) { throw 'Loopback OpenTofu validation failed.' }
        if ($Base) { Test-LoopbackSchema $Context.Tofu $Module $settings 'registry.opentofu.org' }
    }
    $result = & /usr/bin/env -i @settings $terraform "-chdir=$Module" test -no-color "-filter=tests/$Suite"
    $code = $LASTEXITCODE
    $result | Write-Host
    if ($code -or $result -cnotcontains "Success! $Count passed, 0 failed.") {
        throw 'Loopback Terraform mock suite did not pass all expected cases.'
    }
    if ((Get-FileHash -LiteralPath $lock).Hash -ne $before) { throw 'Loopback test changed a lockfile.' }
}

function Test-LoopbackBase($Context, [string]$Root, $Sources, [string]$Mocks) {
    # Use only the approved HCL files, the lock and the exact test fixture.
    # No user tfvars, plugins, plans, credentials, local state or other suites.
    $module = "$Root/base"
    $null = [IO.Directory]::CreateDirectory("$module/tests")
    foreach ($path in $Sources.Keys) {
        if ($path -cmatch '^infra/([a-z0-9_]+\.tf|\.terraform\.lock\.hcl)$') {
            [IO.File]::WriteAllText("$module/$($Matches[1])",$Sources[$path])
        }
    }
    [IO.File]::WriteAllText("$module/tests/lab.tftest.hcl",$Mocks)
    Test-LoopbackModule $Context $module 'lab.tftest.hcl' 5 -Base

    . "$PSScriptRoot/Loopback.Random.ps1"
    Test-LoopbackRandom $Context $Root $Sources['infra/main.tf']
}

function Test-LoopbackInventory($Context, [string]$Module, [string]$Mocks) {
    # A test_plan event contains real Terraform changes with synthetic providers.
    # It is NOT the full terraform show JSON required by Invoke-VS50Terraform.
    # Keep verbose plan output in memory only, even when a test fails.
    $path = "$Module/tests/initial.tftest.hcl"
    [IO.File]::WriteAllText($path,$Mocks + "`n" + 'run "inventory" { command = plan }')
    $settings = $Context.Environment
    $json = & /usr/bin/env -i @settings $Context.Terraform "-chdir=$Module" test -json -verbose '-filter=tests/initial.tftest.hcl' 2>$null
    if ($LASTEXITCODE) { throw 'Mock initial planning failed.' }
    $events = @($json | ForEach-Object {
        $event = $_ | ConvertFrom-Json -AsHashtable -Depth 100
        if ($event.type -ceq 'test_plan' -and $event['@testrun'] -ceq 'inventory') { $event }
    })
    if ($events.Count -ne 1) { throw 'Expected one mock initial plan.' }
    $changes = $events[0].test_plan.resource_changes
    $azure = @($changes | Where-Object provider_name -CEQ 'registry.terraform.io/hashicorp/azurerm')
    $random = @($changes | Where-Object provider_name -CEQ 'registry.terraform.io/hashicorp/random')
    if ($changes.Count -ne 41 -or $azure.Count -ne 32 -or $random.Count -ne 9 -or
        @($random | Where-Object type -CNE 'random_password').Count -or
        @($azure | Where-Object type -CEQ 'azurerm_resource_group').Count -or
        @($azure | Where-Object type -CEQ 'azurerm_windows_virtual_machine').Count -ne 4 -or
        @($azure | Where-Object type -CEQ 'azurerm_mssql_database').Count -ne 7) {
        throw 'Unexpected VisualStudio50 inventory in the mock plan.'
    }
    foreach ($item in $changes) {
        if ($item.mode -cne 'managed' -or $item.change.actions.Count -ne 1 -or
            $item.change.actions[0] -cne 'create' -or $null -ne $item.change.before) {
            throw 'The first deployment must contain only creates.'
        }
    }
    Write-Host 'PASS VisualStudio50 mock plan: 41 creates, 32 Azure resources and 9 passwords. No resource group.'
}
