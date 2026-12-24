#requires -Version 5.1
# Run from the trusted signing/administration checkout, never from downloaded
# package content. The client needs no management package, CMS share or PFX.
. "$PSScriptRoot/Publish.ps1"
. "$PSScriptRoot/../Client/Profile.ps1"

function Read-HpcClientPublication {
    param([string]$SourceRoot, [string]$ReleaseSha256)
    $path = [IO.Path]::Combine($SourceRoot, 'Release.json')
    if ([IO.File]::GetAttributes($SourceRoot) -band [IO.FileAttributes]::ReparsePoint -or
        [IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint) {
        throw 'Indirect client release source.'
    }
    if ($ReleaseSha256 -cnotmatch '^[0-9a-f]{64}\z' -or (Get-HpcDigest $path) -cne $ReleaseSha256) {
        throw 'Client release hash differs from independent approval.'
    }
    $release = Read-HpcJson $path
    if ((Get-HpcDigest $path) -cne $ReleaseSha256 -or $release.Id -isnot [string] -or
        $release.Id -cnotmatch '^[0-9a-f]{32}\z' -or $release.Cluster -isnot [string] -or
        $release.Build -isnot [string] -or $release.Build -cne '6.3.8364.0' -or
        $release.Client.Revision -isnot [string] -or
        @($release.PSObject.Properties.Name | Where-Object { $_ -cnotin 'Id','Build','Cluster','Client' }).Count) {
        throw 'Expected a separate client release for build 6.3.8364.0.'
    }

    $folder = [IO.Path]::Combine($SourceRoot, 'Client')
    if ([IO.File]::GetAttributes($folder) -band [IO.FileAttributes]::ReparsePoint) {
        throw 'Indirect client package folder.'
    }
    $manifest = Confirm-HpcContent $folder $release.Client.Revision
    $required = @(Get-HpcClientPackageFiles)
    if ($manifest.PSObject.Properties['Maintenance']) { $required += @('Invoke-Lifecycle.ps1','Lifecycle.ps1') }
    if ($manifest.Kind -isnot [string] -or $manifest.Kind -cne 'Client' -or
        $manifest.Id -isnot [string] -or $manifest.Id -cne $release.Id -or
        $manifest.Operations -isnot [string] -or $manifest.Operations -cne '' -or
        $manifest.Files.Count -ne $required.Count -or
        @($required | Where-Object { $_ -cnotin $manifest.Files.Path }).Count) {
        throw 'Unexpected client manifest, dependencies or file list.'
    }
    $profile = Read-HpcJson ([IO.Path]::Combine($folder,'Client.json'))
    Assert-HpcClientProfile $profile
    if ($profile.Name -cne $release.Cluster) { throw 'Client profile and release differ.' }
    [pscustomobject]@{ Release=$release; Profile=$profile }
}

function Get-HpcClientSequenceSteps {
    param($Package)
    foreach ($phase in 'Execute','Verify') {
        if ($phase -eq 'Verify') {
            # The provider binds this step to HpcClientReboot = Yes. Verify
            # itself is mandatory, including after a zero installer exit code.
            [pscustomobject]@{ Kind='ClientReboot'; Name='Restart Windows' }
        }
        [pscustomobject]@{
            Kind='Script'; Name=$phase; PackageId=$Package.Id
            ScriptName='Invoke-Client.ps1'; Arguments="-Revision $($Package.Revision) -Phase $phase"
        }
    }
}

function Publish-HpcClient {
    [CmdletBinding(DefaultParameterSetName='Deploy')]
    param(
        [Parameter(Mandatory)]$Site,
        [Parameter(Mandatory)][string]$SourceRoot,
        [Parameter(Mandatory)][string]$ReleaseSha256,
        [Parameter(Mandatory,ParameterSetName='Check')][switch]$CheckOnly,
        [Parameter(Mandatory,ParameterSetName='Deploy')][string]$Journal,
        [Parameter(ParameterSetName='Deploy')][ValidateRange(1,240)][int]$TimeoutMinutes = 90,
        [Parameter(ParameterSetName='Deploy')][switch]$RequestPolicy,
        [Parameter(ParameterSetName='Deploy')][switch]$VerifyExisting,
        [Parameter(ParameterSetName='Deploy')][switch]$Resume
    )
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    Assert-HpcProviderConfig $Site
    if ($PSCmdlet.ParameterSetName -eq 'Check') {
        if (!$CheckOnly) { throw 'Specify -CheckOnly for offline validation.' }
        # File APIs use the process working directory, not the PowerShell location.
        $SourceRoot = (Get-Item -LiteralPath $SourceRoot -Force).FullName
    } else {
        $SourceRoot = $SourceRoot.TrimEnd('\')
        Assert-HpcSourceRoot $SourceRoot
    }
    $source = Read-HpcClientPublication $SourceRoot $ReleaseSha256
    $profile = $source.Profile
    $release = $source.Release
    $node = $profile.Client
    $approved = @($Site.Devices.PSObject.Properties.Name)
    if ($profile.NetBios -ine $Site.NetbiosDomain -or $approved.Count -ne 1 -or $approved[0] -ine $node -or
        $node -in $Site.Provider.Split('.')[0],$Site.DistributionPoint.Split('.')[0]) {
        throw 'Expected exactly the approved client in its domain, separate from the provider and DP.'
    }
    $device = $Site.Devices.$node
    Assert-HpcSiteId $Site $device.CollectionId
    if (($device.ResourceId -isnot [int] -and $device.ResourceId -isnot [long]) -or
        $device.ResourceId -lt 1 -or $device.ResourceId -gt [int]::MaxValue) {
        throw 'Invalid client ResourceId.'
    }
    $binding = [ordered]@{
        Site=$Site.SiteCode; Provider=$Site.Provider; DP=$Site.DistributionPoint
        Node=$node; ResourceId=$device.ResourceId; CollectionId=$device.CollectionId
        SourceRoot=$SourceRoot; ReleaseSha256=$ReleaseSha256
        ReleaseId=$release.Id; Revision=$release.Client.Revision
    }
    if ($CheckOnly) { return [pscustomobject]$binding }
    Assert-HpcPublishJournal $Journal
    if ($VerifyExisting -and (!$Resume -or ![IO.File]::Exists($Journal))) { throw 'Missing completed client journal.' }
    if (!$VerifyExisting -and [IO.File]::Exists($Journal)) { throw 'Client publication already completed.' }
    $reservation = "$Journal.reserved.json"
    $intentPath = "$Journal.intent.json"
    $assignedPath = "$Journal.assignment.json"
    Connect-HpcSite $Site
    Push-Location -Path ($Site.SiteCode + ':\')
    try {
        Assert-HpcTarget $Site $node
        if (!$Resume) {
            if ([IO.File]::Exists($intentPath) -or [IO.File]::Exists($assignedPath)) {
                throw 'Previous client deployment. Reconcile before continuing.'
            }
            # CreateNew before the first site write. No automatic recreation
            # after an interruption, including between intent and assignment.
            Write-HpcOnce $reservation $binding
            $packages = Publish-HpcPackages $Site $SourceRoot $release -ClientOnly
            $steps = @(Get-HpcClientSequenceSteps $packages.Client)
            $sequence = New-HpcSequence $Site "HPC-CL-$($release.Id)" $steps
            $expires = [datetime]::UtcNow.AddMinutes($TimeoutMinutes)
            Write-HpcOnce $intentPath @{
                Package=$packages.Client; SequenceId=$sequence; ExpiresUtc=$expires.ToString('o')
            }
            Start-HpcAssignment $Site $node $sequence $expires
        }

        $record = Read-HpcJson $reservation
        foreach ($key in $binding.Keys) {
            if ($record.$key -cne $binding[$key]) { throw "Client publication binding changed: $key." }
        }
        $intent = Read-HpcJson $intentPath
        $sequence = $intent.SequenceId
        $expires = ([datetimeoffset]$intent.ExpiresUtc).UtcDateTime
        $package = $intent.Package
        if ($package.Revision -cne $release.Client.Revision -or $package.SourcePath -ine "$SourceRoot\Client") {
            throw 'Client package no longer matches release.'
        }
        Assert-HpcSiteId $Site $sequence
        $null = Test-HpcDistribution $Site $package
        $deployment = Get-HpcAssignment $Site $node $sequence
        if ($VerifyExisting -and ![IO.File]::Exists($assignedPath)) { throw 'Missing deployment binding.' }
        if (![IO.File]::Exists($assignedPath)) {
            Write-HpcOnce $assignedPath @{DeploymentId=$deployment; SequenceId=$sequence}
        }
        $assigned = Read-HpcJson $assignedPath
        if ($assigned.DeploymentId -cne $deployment -or $assigned.SequenceId -cne $sequence) {
            throw 'Client deployment changed.'
        }
        if ($VerifyExisting) {
            if (!(Test-HpcAssignment $Site $node $sequence $deployment)) { throw 'Client no longer reports success.' }
        } else { Wait-HpcAssignment $Site $package $node $sequence $deployment $expires -RequestPolicy:$RequestPolicy }
        # Site success is distinct from client job authorization and acceptance.
        $binding.PackageId = $package.Id
        $binding.SourceVersion = $package.SourceVersion
        $binding.SequenceId = $sequence
        $binding.DeploymentId = $deployment
        $binding.SiteSuccess = $true
        if ($VerifyExisting) {
            $saved = Read-HpcJson $Journal
            if ($saved.SiteSuccess -isnot [bool]) { throw 'Invalid client success flag.' }
            foreach ($key in $binding.Keys) {
                if ($saved.$key -cne $binding[$key]) { throw "Completed client publication binding changed: $key." }
            }
            return $saved
        }
        Write-HpcOnce $Journal $binding
        return Read-HpcJson $Journal
    }
    finally { Pop-Location }
}
