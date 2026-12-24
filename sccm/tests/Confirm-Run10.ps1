#requires -Version 7.4
# Read-only verification of a protected journal snapshot and independently
# approved plan hashes. No SMS provider, share, live cluster or CMS keys needed.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ClusterPath,
    [Parameter(Mandatory)][string]$ReleasePath,
    [Parameter(Mandatory)][string]$JournalRoot,
    [Parameter(Mandatory)][string[]]$PlanPaths,
    [Parameter(Mandatory)][string[]]$PlanSha256,
    [switch]$Extended
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../ConfigMgr/Rollout.ps1"

function Get-LocalPath([string]$Path) {
    if ($Path -match '^[\\/]{2}') { throw 'Use a local journal snapshot.' }
    $full = [IO.Path]::GetFullPath($Path,(Get-Location).Path)
    if ($full -match '^[\\/]{2}' -or ([IO.File]::GetAttributes($full) -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Use regular files and directories on local storage.'
    }
    $full
}

function Assert-GenerationBinding($Actual,$Expected) {
    Assert-HpcReceiptShape $Actual @('Name','Id','Source','Trust','Thumbprint','LeafSha256')
    foreach ($field in 'Name','Id','Source','Trust','Thumbprint','LeafSha256') {
        if ($Actual.$field -isnot [string] -or $Actual.$field -cne $Expected.$field) {
            throw "Unexpected certificate generation ($field)."
        }
    }
}

# The production writer uses Write-HpcOnce for the original receipt. Its compact
# UTF-8 bytes must reproduce the archived digest, including property order.
function Get-ReceiptDigest($Receipt) {
    $json = ConvertTo-Json -InputObject $Receipt -Compress -Depth 20 -WarningAction Stop
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
}

function Read-Acceptance($File,$Plan,$Digest) {
    $entry = Read-HpcJson $File
    Assert-HpcReceiptShape $entry @('Plan','Hash','Mode','Confirmed','Complete','Generation','JobIds','Checked')
    Assert-HpcReceiptInteger $entry.Confirmed $Plan.Steps.Count $Plan.Steps.Count
    if ($entry.Complete -isnot [bool] -or !$entry.Complete -or $entry.Plan -isnot [string] -or
        $entry.Plan -cne $Plan.Id -or $entry.Hash -isnot [string] -or $entry.Hash -cne $Digest -or
        $entry.Mode -isnot [string] -or $entry.Mode -cne $Plan.Mode -or $entry.JobIds -isnot [array]) {
        throw 'Acceptance record does not confirm the entire approved plan.'
    }
    Assert-GenerationBinding $entry.Generation $Plan.Generation
    # ConvertFrom-Json in PowerShell 7 normally materializes ISO timestamps as DateTime.
    if ($entry.Checked -is [string]) {
        $entry.Checked = [datetime]::ParseExact($entry.Checked,'o',[cultureinfo]::InvariantCulture,'RoundtripKind')
    }
    if ($entry.Checked -isnot [datetime] -or $entry.Checked.Kind -ne 'Utc') { throw 'Expected UTC acceptance time.' }
    $checkedAt = ([datetimeoffset]$entry.Checked).ToUnixTimeSeconds()
    if ($checkedAt -lt $Plan.Issued-60 -or $checkedAt -gt $Plan.Expires+60) {
        throw 'Acceptance outside the approved window.'
    }
    $entry
}

function Read-InstallationAssignment($Stem,$Step) {
    $intent = Read-HpcJson "$Stem.intent"
    $assigned = Read-HpcJson "$Stem.assignment"
    Assert-HpcReceiptShape $intent @('Sequence','Node','Id')
    Assert-HpcReceiptShape $assigned @('Sequence','Deployment')
    if ($intent.Node -isnot [string] -or $intent.Node -cne $Step.Node -or
        $intent.Id -isnot [string] -or $intent.Id -cne $Step.Id -or
        $intent.Sequence -isnot [string] -or $intent.Sequence -cnotmatch '\A[A-Z0-9]{8}\z' -or
        $assigned.Sequence -isnot [string] -or $assigned.Sequence -cne $intent.Sequence -or
        $assigned.Deployment -isnot [string]) { throw 'Mismatched dispatch or assignment.' }
    $prefix = $intent.Sequence.Substring(0,3)
    if (!$script:siteCode) { $script:siteCode = $prefix }
    if ($prefix -eq 'SMS' -or $prefix -cne $script:siteCode) { throw 'Unexpected site code.' }
    Assert-HpcSiteId @{SiteCode=$prefix} $assigned.Deployment
    if (!$script:sequences.Add($intent.Sequence) -or !$script:deployments.Add($assigned.Deployment)) {
        throw 'Reused sequence or deployment ID.'
    }
    $assigned
}

function Read-CompletedStep($Stem,$Step,$Mode) {
    if ($Mode -ceq 'Install' -and $Step.Action -cin 'Stage','Setup') {
        $assigned = Read-InstallationAssignment $Stem $Step
    } elseif ([IO.File]::Exists("$Stem.assignment") -or [IO.File]::Exists("$Stem.intent")) {
        throw 'Unexpected task sequence for direct operation.'
    }
    if ($Step.Action -cne 'Setup') {
        Assert-HpcCommand (Read-HpcJson "$Stem.command") $Step
        $assigned = @{Sequence='Direct';Deployment=$Step.Id}
    } elseif ([IO.File]::Exists("$Stem.command")) { throw 'Unexpected direct setup.' }
    $done = Read-HpcJson "$Stem.done"
    Assert-HpcReceiptShape $done @('Hash','Receipt')
    if ($done.Hash -isnot [string] -or $done.Hash -cne (Get-ReceiptDigest $done.Receipt)) {
        throw 'Archived receipt hash mismatch.'
    }
    Assert-HpcReceipt $done.Receipt $Step $assigned.Sequence $assigned.Deployment $script:allJobs
    $done.Receipt
}

# One row per approved plan. The third column is the generation supplied as
# Previous. In particular Rollback must return to the original generation A.
$path = @(
    @{ Mode='Install';  Target='A'; Source='SelfSigned' }
    @{ Mode='Stage';    Target='B'; Source='LabCA' }
    @{ Mode='Rotate';   Target='B'; Previous='A' }
    @{ Mode='Rollback'; Target='A'; Previous='B' }
    @{ Mode='Rotate';   Target='B'; Previous='A' }
    @{ Mode='Stage';    Target='C'; Source='LabPfx' }
    @{ Mode='Rotate';   Target='C'; Previous='B' }
    @{ Mode='Validate'; Target='C' }
)
if ($Extended) {
    $path += @(
        @{ Mode='Stage';  Target='D'; Source='LabCSR' }
        @{ Mode='Rotate'; Target='D'; Previous='C' }
        @{ Mode='Stage';  Target='E'; Source='ExistingStore' }
        @{ Mode='Rotate'; Target='E'; Previous='D' }
        @{ Mode='Retire'; Target='E'; Previous='A' }
    )
}
if ($PlanPaths.Count -ne $path.Count -or $PlanSha256.Count -ne $path.Count) {
    throw "Expected $($path.Count) ordered plans and independent digests."
}
$cluster = Read-HpcJson (Get-LocalPath $ClusterPath)
Assert-HpcProfile $cluster
if ($cluster.RootSha256.Count -ne 1 -or $cluster.IssuerSha256.Count -ne 1 -or
    $cluster.RootSha256[0] -ine $cluster.IssuerSha256[0]) { throw 'Run 10 requires a single direct workgroup issuer.' }
$release = Read-HpcJson (Get-LocalPath $ReleasePath)
$root = Get-LocalPath $JournalRoot
$generationByName = @{}
$allJobs = @{}
$planIds = [Collections.Generic.HashSet[string]]::new()
$operations = [Collections.Generic.HashSet[string]]::new()
$sequences = [Collections.Generic.HashSet[string]]::new()
$deployments = [Collections.Generic.HashSet[string]]::new()
$siteCode = $null
$previousTime = [datetime]::MinValue
$reboots = $sqlChecks = $tasks = 0

$evidence = @(for ($index=0; $index -lt $path.Count; $index++) {
    $rule = $path[$index]
    $digest = $PlanSha256[$index]
    if (![IO.Path]::IsPathFullyQualified($PlanPaths[$index])) { throw 'Use absolute plan paths.' }
    $plan = Read-HpcApprovedPlan $cluster $release (Get-LocalPath $PlanPaths[$index]) $digest
    if (!$planIds.Add($plan.Id) -or $plan.Mode -cne $rule.Mode) { throw "Unexpected plan at position $($index+1)." }
    $name = $rule.Target
    $generation = Get-HpcPublicGeneration $cluster $plan.Generation
    if ($rule.ContainsKey('Source')) {
        if ($generation.Source -cne $rule.Source -or ($name -ne 'A' -and $generation.Trust -cne 'CA')) { throw "Unexpected source for generation $name." }
        foreach ($old in $generationByName.Values) {
            if ($generation.Id -eq $old.Id -or $generation.Thumbprint -eq $old.Thumbprint -or
                $generation.LeafSha256 -eq $old.LeafSha256) { throw 'Reused certificate or generation ID.' }
        }
        $generationByName[$name] = $generation
    }
    Assert-GenerationBinding $plan.Generation $generationByName[$name]
    if ($rule.ContainsKey('Previous')) { Assert-GenerationBinding $plan.Previous $generationByName[$rule.Previous] }
    elseif ($null -ne $plan.Previous) { throw 'Unexpected previous generation.' }

    $journal = Get-LocalPath ([IO.Path]::Combine($root,$plan.Id))
    $accepted = Read-Acceptance ([IO.Path]::Combine($journal,'accepted.json')) $plan $digest
    if ($accepted.Checked -lt $previousTime) { throw 'Plans accepted out of order.' }
    $previousTime = $accepted.Checked
    $jobs = [Collections.Generic.List[int]]::new()
    $planTasks = 0
    foreach ($step in $plan.Steps) {
        if (!$operations.Add($step.Id)) { throw 'Reused operation ID.' }
        $receipt = Read-CompletedStep ([IO.Path]::Combine($journal,$step.Id)) $step $plan.Mode
        if ($step.Reboot) { $reboots++ }
        if ($step.Action -eq 'SqlMachine') { $sqlChecks++ }
        foreach ($job in $receipt.Jobs) {
            $jobs.Add($job.Id)
            $planTasks += $job.Tasks.Count
        }
    }
    foreach ($id in $accepted.JobIds) { Assert-HpcReceiptInteger $id 1 }
    if (($accepted.JobIds -join ',') -cne (($jobs | Sort-Object) -join ',')) { throw 'Accepted job IDs differ from receipts.' }
    $tasks += $planTasks
    [pscustomobject]@{
        Id=$plan.Id; Hash=$digest; Checked=$accepted.Checked; Mode=$plan.Mode; Target=$name
        GenerationId=$generation.Id; Source=$generation.Source; Trust=$generation.Trust
        Receipts=$plan.Steps.Count; Jobs=$jobs.Count; Tasks=$planTasks
    }
})

[pscustomobject]@{
    Profile=if ($Extended) { 'Extended' } else { 'Standard' }
    Cluster=$cluster.Name; Build=$release.Build; ReleaseId=$release.Id
    Nodes=$cluster.Computes.Count+1; Plans=$evidence.Count; Generations=$generationByName.Count
    InstallationAssignments=$sequences.Count; DirectCommands=$operations.Count-$cluster.Computes.Count-1
    Receipts=$operations.Count; Reboots=$reboots; SqlChecks=$sqlChecks
    ClusterJobIds=@($allJobs.Keys | Sort-Object)
    Jobs=$allJobs.Count; Tasks=$tasks; FinalGeneration=$generation; Evidence=$evidence
}
