#requires -Version 7.4
# Compare the published operator tables with actual plan and MCM step generation.
# The Markdown is data. Never execute commands extracted from a handbook.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../ConfigMgr/Rollout.ps1"
$root = Split-Path -Parent $PSScriptRoot
$docs = Join-Path $root 'docs'
$blocks = 0
foreach ($book in 'Design','Betrieb-Setup','Betrieb-Management','Betrieb-Operations','Betrieb-Client') {
    $text = [IO.File]::ReadAllText((Join-Path $docs "$book.md"))
    foreach ($match in [regex]::Matches($text,'(?ims)^```powershell\s*\r?\n(.*?)^```[ \t]*\r?$')) {
        $issues=$null
        $null = [Management.Automation.Language.Parser]::ParseInput($match.Groups[1].Value,[ref]$null,[ref]$issues)
        if ($issues) { throw "$book PS example failed to parse. $issues" }
        $blocks++
    }
    foreach ($link in [regex]::Matches($text,'\]\(([^ )]+)\)')) {
        $relative=$link.Groups[1].Value.Split('#')[0]
        if (!$relative -or $relative.StartsWith('https://')) { continue }
        if (![IO.File]::Exists([IO.Path]::Combine($docs,$relative))) { throw "$book missing link $relative" }
    }
}
"PASS checked five handbook sources and local links, $blocks PowerShell snippets parsed."

$design = [IO.File]::ReadAllText((Join-Path $docs 'Design.md'))
$operations = [IO.File]::ReadAllText((Join-Path $docs 'Betrieb-Operations.md'))
$installation = [IO.File]::ReadAllText((Join-Path $docs 'Betrieb-Setup.md'))
function Get-Span([int]$First,[int]$Last) {
    if ($First -eq $Last) { return [string]$First }
    return "$First$([char]0x2013)$Last"
}
function Get-ActionBlocks($Steps) {
    # Contiguous blocks in planner order, including the second Check after Switch.
    $start=0
    for ($i=1; $i -le $Steps.Count; $i++) {
        if ($i -lt $Steps.Count -and $Steps[$i].Action -ceq $Steps[$start].Action) { continue }
        [pscustomobject]@{Action=$Steps[$start].Action; Span=Get-Span ($start+1) $i}
        $start=$i
    }
}
function Assert-TableRow([string]$Text,[string]$Pattern) {
    if ([regex]::Matches($Text,$Pattern,'Multiline').Count -ne 1) { throw "Missing or ambiguous handbook row $Pattern" }
}
$counters = @{}
foreach ($size in 2,8) {
    $suffix = if ($size -eq 2) { '' } else { '-8' }
    $cluster = Read-HpcJson "$root/examples/Cluster$suffix.json"
    $release = [pscustomobject]@{
        Cluster=$cluster.Name;Id='a'*32;Build='6.3.8364.0'
        Management=@{Revision='1'*64}; Operations=@{Revision='2'*64}; Setup=@{Revision='3'*64}
    }
    $packages = [pscustomobject]@{
        Operations=@{Revision=$release.Operations.Revision;Id='H1012345'}
        Setup=@{Revision=$release.Setup.Revision;Id='H1012346'}
    }
    $a = [pscustomobject]@{
        Name=$cluster.Name; Id='a'*32; Source='SelfSigned'; Trust='SelfSigned'
        Thumbprint='a'*40; LeafSha256='a'*64
    }
    $b = [pscustomobject]@{
        Name=$cluster.Name; Id='b'*32; Source='EnterpriseCA'; Trust='CA'
        Thumbprint='b'*40; LeafSha256='b'*64
    }
    foreach ($mode in 'Install','Stage','Rotate','Rollback','Validate','Retire') {
        $target = if ($mode -in 'Rollback','Install') { $a } else { $b }
        $previous = if ($mode -eq 'Rollback') { $b } elseif ($mode -in 'Rotate','Retire') { $a } else { $null }
        $plan = New-HpcPlan $cluster $release $mode $target $previous
        $reboots=0
        foreach ($step in $plan.Steps) {
            if ($mode -eq 'Install' -and $step.Action -in 'Setup','Stage') {
                $native = @(Get-HpcSequenceSteps $step $packages)
                $reboots += @($native | Where-Object Kind -eq 'Reboot').Count
            } elseif ($step.Reboot) { $reboots++ }
        }
        if (!$counters.ContainsKey($mode)) { $counters[$mode] = @{} }
        $counters[$mode][$size] = @($plan.Steps.Count,$reboots)
        if ($mode -eq 'Install' -and $size -eq 2) {
            foreach ($group in Get-ActionBlocks $plan.Steps) {
                Assert-TableRow $installation ('^\| '+$group.Span+' \| `'+$group.Action+'` ')
            }
        }
        if ($mode -notin 'Rotate','Rollback') { continue }
        $nodes = $size+1
        $beforeDrain = 2*$nodes
        $beforeResume = 4*$nodes+2
        if ($plan.Steps[$beforeDrain].Action -ne 'Drain' -or
            $plan.Steps[$beforeResume-1].Action -ne 'SqlMachine' -or
            $plan.Steps[$beforeResume].Action -ne 'Resume') { throw 'Unsafe handbook stopping point.' }
        foreach ($index in $beforeDrain,$beforeResume) {
            if (!$operations.Contains(('-Through '+$index+'`'))) { throw "Missing pause for $mode at $index." }
        }
        $switches = @($plan.Steps | Where-Object Action -eq Switch)
        if (($switches.Node -join ',') -cne (($cluster.Computes + @($cluster.Head)) -join ',')) {
            throw 'Unexpected switch order.'
        }
        foreach ($step in $switches) {
            if (!$step.Reboot -or $step.Generation.Id -ne $target.Id -or $step.Previous.Id -ne $previous.Id) {
                throw 'Incorrect certificate direction or reboot.'
            }
        }
    }
}
foreach ($mode in $counters.Keys) {
    $counts=$counters[$mode]
    $cells = $mode,$counts[2][0],$counts[8][0],$counts[2][1],$counts[8][1]
    Assert-TableRow $design ('^'+[regex]::Escape('| '+($cells -join ' | ')+' |')+'\r?$')
}
'PASS documented command counts and restarts in six modes, setup sequence, rotation direction and rollback pauses for 1+2 and 1+8.'
