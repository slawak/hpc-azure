#requires -Version 5.1
# Dot-source from a trusted checkout. Start on a filesystem drive, never CMSite.
. "$PSScriptRoot/../Common.ps1"
. "$PSScriptRoot/Provider.ps1"

function Read-HpcPublication {
    param([string]$SourceRoot, [string]$ReleaseSha256)
    $path = [IO.Path]::Combine($SourceRoot, 'Release.json')
    if ($ReleaseSha256 -cnotmatch '^[0-9a-f]{64}\z' -or (Get-HpcDigest $path) -cne $ReleaseSha256) {
        throw 'Release hash does not match the independent approval.'
    }
    $release = Read-HpcJson $path
    if ($release.Id -cnotmatch '^[0-9a-f]{32}\z' -or $release.Build -cne '6.3.8364.0') {
        throw 'Invalid release ID or HPC build.'
    }
    # Perform full, recursive validation, including unexpected files, before
    # exposing even the first package to the site server or its DP.
    $clusterHash = $null
    $entryPoints = @{
        Operations = @('Install-Tools.ps1','Invoke-Step.ps1')
        Setup = @('Invoke-Step.ps1','v8364.zip')
        Management = @('Install-Tools.ps1','ConfigMgr/Provider.ps1','ConfigMgr/Rollout.ps1')
    }
    foreach ($kind in 'Operations','Setup','Management') {
        $folder = [IO.Path]::Combine($SourceRoot, $kind)
        if ([IO.File]::GetAttributes($folder) -band [IO.FileAttributes]::ReparsePoint) {
            throw 'Indirect package folder.'
        }
        $manifest = Confirm-HpcContent $folder $release.$kind.Revision
        $expected = if ($kind -eq 'Operations') { '' } else { $release.Operations.Revision }
        if ($manifest.Id -cne $release.Id -or $manifest.Kind -cne $kind -or
            $manifest.Operations -cne $expected) {
            throw "Wrong package identity or operations dependency for $kind."
        }
        foreach ($name in @('Cluster.json','Common.ps1') + $entryPoints[$kind]) {
            if ($name -cnotin $manifest.Files.Path) { throw "Missing $name in $kind." }
        }
        $profile = [IO.Path]::Combine($folder, 'Cluster.json')
        $digest = Get-HpcDigest $profile
        if (!$clusterHash) {
            $clusterHash = $digest
            $cluster = Read-HpcJson $profile
            Assert-HpcProfile $cluster
        }
        if ($digest -cne $clusterHash -or $cluster.Name -cne $release.Cluster) {
            throw 'Inconsistent cluster profile.'
        }
    }
    return [pscustomobject]@{ Release=$release; Cluster=$cluster }
}

function Assert-HpcPublishJournal {
    param([string]$Journal)
    if ($Journal -notmatch '^[a-z]:\\(?:[^\\/:*?"<>|]+\\)+[a-z0-9_-]+\.json\z' -or
        [IO.Path]::GetFullPath($Journal) -ine $Journal -or $Journal -match '[. ]\\') {
        throw 'Use an absolute local path to a new JSON journal in a private directory.'
    }
    Initialize-HpcPrivateDirectory ([IO.Path]::GetDirectoryName($Journal))
}

function Publish-HpcRelease {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Site,
        [Parameter(Mandatory)][string]$SourceRoot,
        [Parameter(Mandatory)][string]$ReleaseSha256,
        [Parameter(Mandatory)][string]$Journal,
        [ValidateRange(1,240)][int]$TimeoutMinutes = 60,
        [switch]$RequestPolicy,
        [switch]$Resume
    )
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    Assert-HpcProviderConfig $Site
    $SourceRoot = $SourceRoot.TrimEnd('\')
    Assert-HpcSourceRoot $SourceRoot
    Assert-HpcPublishJournal $Journal
    if ([IO.File]::Exists($Journal)) { throw 'Completed publication journal already exists.' }
    $source = Read-HpcPublication $SourceRoot $ReleaseSha256
    $cluster = $source.Cluster
    $release = $source.Release
    $node = $cluster.Management
    $nodes = @($cluster.Head) + $cluster.Computes + @($node)
    $approved = @($Site.Devices.PSObject.Properties.Name)
    if ($cluster.NetBios -ine $Site.NetbiosDomain -or $approved.Count -ne $nodes.Count -or
        @($nodes | Where-Object { $_ -notin $approved }).Count) {
        throw 'Approved device inventory or domain differs from the release.'
    }
    $identity = foreach ($target in $nodes) {
        $device = $Site.Devices.$target
        '{0}={1}/{2}' -f $target,$device.ResourceId,$device.CollectionId
    }
    $binding = [ordered]@{
        Site=$Site.SiteCode; Provider=$Site.Provider; DP=$Site.DistributionPoint
        SourceRoot=$SourceRoot; ReleaseSha256=$ReleaseSha256; Node=$node
        Inventory=($identity -join ',')
        ResourceId=$Site.Devices.$node.ResourceId; CollectionId=$Site.Devices.$node.CollectionId
    }
    $reservation = "$Journal.reserved.json"
    $intentPath = "$Journal.intent.json"
    $assignedPath = "$Journal.assignment.json"
    Connect-HpcSite $Site
    Push-Location -Path ($Site.SiteCode + ':\')
    try {
        foreach ($target in $nodes) { Assert-HpcTarget $Site $target }
        if (!$Resume) {
            if ([IO.File]::Exists($intentPath) -or [IO.File]::Exists($assignedPath)) {
                throw 'Previous assignment evidence exists. Reconcile before continuing.'
            }
            # CreateNew reservation precedes every site write, including package creation.
            Write-HpcOnce $reservation $binding
            $packages = Publish-HpcPackages $Site $SourceRoot $release
            $step = [pscustomobject]@{
                Kind='Script'; Name='Install tools'; ScriptName='Install-Tools.ps1'
                PackageId=$packages.Management.Id; Arguments="-Revision $($packages.Management.Revision)"
            }
            $sequence = New-HpcSequence $Site "HPC-MGMT-$($release.Id)" @($step)
            $expires = [datetime]::UtcNow.AddMinutes($TimeoutMinutes)
            Write-HpcOnce $intentPath @{
                Packages=$packages; SequenceId=$sequence; ExpiresUtc=$expires.ToString('o')
            }
            Start-HpcAssignment $Site $node $sequence $expires
        }

        # A resumed call only observes the existing assignment. It never issues a second one.
        $record = Read-HpcJson $reservation
        foreach ($key in $binding.Keys) {
            if ($record.$key -cne $binding[$key]) { throw "Publication binding changed: $key." }
        }
        $intent = Read-HpcJson $intentPath
        $sequence = $intent.SequenceId
        $expires = ([datetimeoffset]$intent.ExpiresUtc).UtcDateTime
        $packages = $intent.Packages
        foreach ($kind in 'Operations','Setup','Management') {
            $package = $packages.$kind
            if ($package.Revision -cne $release.$kind.Revision -or $package.SourcePath -ine "$SourceRoot\$kind") {
                throw 'Package and release no longer match.'
            }
            $null = Test-HpcDistribution $Site $package
        }
        $deployment = Get-HpcAssignment $Site $node $sequence
        if (![IO.File]::Exists($assignedPath)) {
            Write-HpcOnce $assignedPath @{ DeploymentId=$deployment; SequenceId=$sequence }
        }
        $assigned = Read-HpcJson $assignedPath
        if ($assigned.DeploymentId -cne $deployment -or $assigned.SequenceId -cne $sequence) {
            throw 'Management deployment changed.'
        }
        $notify = [datetime]::MinValue
        do {
            if ([datetime]::UtcNow -ge $expires) { throw 'Management deployment expired. Reconcile manually.' }
            $success = Test-HpcAssignment $Site $node $sequence $deployment
            if ([datetime]::UtcNow -ge $expires) { throw 'Management deployment expired. Reconcile manually.' }
            if ($success) { break }
            if ($RequestPolicy -and [datetime]::UtcNow -ge $notify) {
                Invoke-CMClientAction -DeviceId $binding.ResourceId -NotificationType RequestMachinePolicyNow | Out-Null
                $notify = [datetime]::UtcNow.AddMinutes(1)
            }
            Start-Sleep -Seconds 10
        } while ($true)

        Write-HpcOnce $Journal $packages
        return Read-HpcJson $Journal
    }
    finally { Pop-Location }
}

