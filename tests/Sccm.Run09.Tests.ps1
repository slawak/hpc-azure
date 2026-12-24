#requires -Version 7.4
# Repository only. Keep the deployable sccm/ tree independent of the lab.
# The partial archive has no private job identity, full journal or MCM receipts.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = "$PSScriptRoot/.."
$data = "$root/docs/experiment-logs/20261222-09/partial"
. "$root/sccm/Common.ps1"
. "$root/sccm/Client/Profile.ps1"
. "$root/sccm/Client/Install.ps1"
. "$root/sccm/Client/Access.ps1"
. "$root/sccm/Operations/Health.ps1"

# Import just the two reference pin functions, never run the guest entry point.
$issues = $null
$ast = [Management.Automation.Language.Parser]::ParseFile("$root/src/guest/Main.ps1",[ref]$null,[ref]$issues)
if ($issues) { throw 'Invalid guest source.' }
foreach ($name in 'Get-HpcBuildHashes','Get-HpcFullInstallHashes') {
    $decl = @($ast.EndBlock.Statements | Where-Object {
        $_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -ceq $name
    })
    if ($decl.Count -ne 1) { throw "Expected one reference function $name." }
    Set-Item -LiteralPath "Function:\$name" -Value $decl[0].Body.GetScriptBlock()
}

# The archive records file names and verified status. The actual SHA-256 pins
# are compared independently against the lab code, not inferred from that flag.
$versions = @(Import-Csv -LiteralPath "$data/versions.csv")
$roles = @{HN01='HN'; CN01='CN'; CN02='CN'; CL01='Client'}
if ($versions.Count -ne 16) { throw 'Unexpected Run 09 file count.' }
foreach ($node in $roles.Keys) {
    $role = $roles[$node]
    $lab = Get-HpcFullInstallHashes -Role $role
    $pins = if ($role -eq 'Client') { Get-HpcClientFileHashes } else { Get-HpcServerBuildHashes -Role $role }
    $expected = if ($role -eq 'Client') { 7 } else { 3 }
    if ($pins.Count -ne $expected -or $lab.Count -ne $expected) { throw "Incomplete pins for $role." }
    foreach ($file in $lab.Keys) {
        $row = @($versions | Where-Object { $_.node -ceq $node -and $_.file -ceq $file })
        if ($row.Count -ne 1 -or $row[0].role -cne $role -or $row[0].generation -cne 'v1' -or
            $row[0].version -cne '6.3.8364.0' -or $row[0].sha256_verified -cne 'True' -or
            $lab[$file] -cnotmatch '\A[a-f0-9]{64}\z' -or $pins[$file] -cne $lab[$file]) {
            throw "Run 09 build mismatch for $node / $file."
        }
    }
}

$profile = Read-HpcJson "$root/sccm/examples/Client.json"
Assert-HpcClientProfile $profile
$install = Read-HpcJson "$data/client-install.json"
$trust = Read-HpcJson "$data/trust.json"
if ($install.role -cne 'Client' -or $install.version -cne '6.3.8364.0' -or
    $install.code -isnot [long] -or $install.code -ne 0 -or $install.validation -ne 2 -or
    $install.firewall -ne $true -or $install.sql_tcp -cne 'timeout' -or
    $install.complete_run -isnot [bool] -or $install.complete_run -or $install.cleaned -ne $true -or
    $trust.generation -cne 'v1' -or !$trust.initial_untrusted_root_denied -or !$trust.trusted_query -or
    $trust.probe_before -cne 'Issued' -or $trust.probe_after -cne 'Revoked' -or
    $trust.crl_after -le $trust.crl_before -or $trust.active_leaf -cne 'Issued') {
    throw 'Wrong client setup or trust evidence.'
}
# No negative job is not affirmative evidence of a scheduler authorization fault.
if ($null -ne $trust.unauthorized_submission_denied -or $trust.rotation_tested -isnot [bool] -or
    $trust.rotation_tested -or $null -ne (Get-HpcClientDenial ([Exception]::new('Permission or availability fault')))) {
    throw 'Ambiguous authorization must remain unresolved. No client rotation was observed.'
}

$jobs = @(Import-Csv -LiteralPath "$data/jobs.csv")
$client = @($jobs | Where-Object origin -CEQ $profile.Client)
$head = @($jobs | Where-Object origin -CEQ $profile.Head)
$submissions = @(Import-Csv -LiteralPath "$data/submissions.csv")
$flows = @(Import-Csv -LiteralPath "$data/network.csv")
if ($install.client_jobs -ne 3 -or $install.client_tasks -ne 3 -or $client.Count -ne 3 -or
    $submissions.Count -ne 3 -or $flows.Count -ne 3 -or $jobs.Count -ne 48 -or
    $install.control_tasks -ne 45 -or $install.control_jobs -ne 7 -or $head.Count -ne 45 -or
    ($head.job_id | Sort-Object -Unique) -join ',' -cne '1,2,3,4,5,6,7' -or
    @($jobs | Where-Object {
        $_.generation -cne 'v1' -or $_.state -cne 'Finished' -or $_.exit_code -cne '0' -or
        $_.hostname -cne $_.allocated_node -or $_.hostname -cnotin 'CN01','CN02'
    }).Count) { throw 'Wrong v1 task or job totals.' }

# The two larger workloads were run only on HN01. Check precisely the three
# client submissions and their independent readback and WFP observations.
foreach ($id in '8','9','10') {
    $rows = @($client | Where-Object job_id -CEQ $id)
    $sub = @($submissions | Where-Object job_id -CEQ $id)
    $net = @($flows | Where-Object job_id -CEQ $id)
    if ($rows.Count -ne 1 -or $sub.Count -ne 1 -or $net.Count -ne 1) { throw "Ambiguous client job $id." }
    $task = $rows[0]
    $submission = $sub[0]
    $event = $net[0]
    $scenario = @{'8'='Pin1'; '9'='Pin2'; '10'='Automatic'}[$id]
    $target = @{'8'='CN01'; '9'='CN02'; '10'=''}[$id]
    $mode = if ($target) { 'Pinned' } else { 'Automatic' }
    $count = Get-HpcClientTaskCount $profile $mode @('CN01','CN02') $target
    if ($task.scenario -cne $scenario -or $task.requested_node -cne $target -or
        ($target -and $task.hostname -cne $target) -or $task.input -cne '1' -or $task.square -cne '1' -or
        $count -ne 1 -or $submission.tasks -cne [string]$count -or $submission.scenario -cne $scenario -or
        $submission.generation -cne 'v1' -or $submission.owner -cne 'submitter' -or
        $submission.run_as -cne 'submitter' -or $submission.independent_readback -cne 'True' -or
        $submission.origin -cne $profile.Client -or $submission.scheduler -cne $profile.Head -or
        $submission.state -cne 'Finished') { throw "Inconsistent CL01 submission $id." }
    $start = [long]$event.start_unix
    $end = [long]$event.end_unix
    if ($event.generation -cne 'v1' -or $event.source -cne $profile.Client -or
        $event.destination -cne $profile.Head -or $event.tcp_port -cne '5999' -or $event.event_id -cne '5156' -or
        $start -le 0 -or [long]$event.event_unix -lt $start -or [long]$event.event_unix -gt $end -or
        [long]$submission.submitted_unix -lt $start-120 -or [long]$submission.submitted_unix -gt $end+120) {
        throw "Uncorrelated WFP evidence for job $id."
    }
}
'PASS Run 09 partial v1: 16 role/file checks and 3 CL01 jobs with WFP 5156 to HN01 TCP 5999. Authorization unresolved, no rotation or MCM acceptance.'
