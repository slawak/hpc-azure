# Windows PowerShell 5.1, x64, full Configuration Manager console.
# Dot-source this file. Only the coordinator writes deployment intent and receipts.
# https://learn.microsoft.com/powershell/sccm/overview
function Assert-HpcProviderConfig {
    param($Site)
    if ($Site.SiteCode -cnotmatch '^[A-Z0-9]{3}\z' -or $Site.SiteCode -eq 'SMS') {
        throw 'Expected a non-reserved three-character site code.'
    }
    if ($Site.NetbiosDomain -notmatch '^[a-z0-9][a-z0-9-]{0,14}\z') {
        throw 'Invalid NetBIOS domain.'
    }
    foreach ($server in @($Site.Provider, $Site.DistributionPoint)) {
        if ($server -notmatch '^[a-z0-9-]+(\.[a-z0-9-]+)+\z' -or
            [uri]::CheckHostName($server) -ne [System.UriHostNameType]::Dns) {
            throw 'Provider and distribution point must be DNS FQDNs.'
        }
    }
}

function Assert-HpcSiteDrive {
    param($Site, $Drive = (Get-Location).Drive)
    Assert-HpcProviderConfig $Site
    if (!$Drive -or $Drive.Provider.Name -ne 'CMSite' -or $Drive.Name -cne $Site.SiteCode -or
        $Drive.Root -notin @($Site.Provider, $Site.Provider.Split('.')[0])) {
        throw 'Wrong Configuration Manager drive or provider.'
    }
}

function Connect-HpcSite {
    param($Site)
    $ErrorActionPreference = 'Stop'
    Assert-HpcProviderConfig $Site
    if ($PSVersionTable.PSEdition -ne 'Desktop' -or ![Environment]::Is64BitProcess -or !$env:SMS_ADMIN_UI_PATH) {
        throw 'Use x64 Windows PowerShell 5.1 with the Configuration Manager console installed.'
    }
    Import-Module "$env:SMS_ADMIN_UI_PATH\..\ConfigurationManager.psd1" -Scope Global
    $drive = Get-PSDrive -Name $Site.SiteCode -ErrorAction SilentlyContinue
    if (!$drive) {
        $drive = New-PSDrive -Name $Site.SiteCode -PSProvider CMSite -Root $Site.Provider -Scope Script
    }
    Assert-HpcSiteDrive $Site $drive
}

function Assert-HpcSiteId {
    param($Site, [string]$Id)
    if ($Id -cnotmatch ('^' + [regex]::Escape($Site.SiteCode) + '[A-Z0-9]{5}\z')) {
        throw 'Invalid, built-in or foreign Configuration Manager ID.'
    }
}

function Get-HpcSiteRow {
    param($Site, [string]$Class, [string]$Filter, [string[]]$Property)
    $query = @{
        Namespace = "root\SMS\site_$($Site.SiteCode)"
        ClassName = $Class
        Filter = $Filter
        ErrorAction = 'Stop'
    }
    if ($Property) { $query.Property = $Property }
    if ($Site.Provider.Split('.')[0] -ieq $env:COMPUTERNAME) { return Get-CimInstance @query }
    # Remote CIM defaults to WSMan. Run 10 permits only DCOM to the SMS
    # Provider. Select that transport explicitly and never retry over WinRM.
    if (!$Site.PSObject.Properties['CimProtocol']) {
        return Get-CimInstance @query -ComputerName $Site.Provider
    }
    if ($Site.CimProtocol -cne 'Dcom') { throw 'Unexpected SMS Provider CIM protocol.' }
    # These options select DcomParameterSet. -Protocol belongs to a different
    # parameter set in Windows PowerShell 5.1.
    $option=New-CimSessionOption -PacketPrivacy -PacketIntegrity -ErrorAction Stop
    $session=New-CimSession -ComputerName $Site.Provider -SessionOption $option -ErrorAction Stop
    try { Get-CimInstance @query -CimSession $session }
    finally { Remove-CimSession -CimSession $session -ErrorAction Stop }
}

function Assert-HpcTarget {
    param($Site, [string]$Node)
    $ErrorActionPreference = 'Stop'
    Assert-HpcSiteDrive $Site
    $configured = @($Site.Devices.PSObject.Properties)
    if ($Node -notmatch '^[a-z0-9][a-z0-9-]{0,14}\z' -or $Node -notin $configured.Name) {
        throw 'Missing or invalid approved device name.'
    }
    $id = $Site.Devices.$Node.CollectionId
    $resource = $Site.Devices.$Node.ResourceId
    Assert-HpcSiteId $Site $id
    if (($resource -isnot [int] -and $resource -isnot [long]) -or $resource -lt 1 -or $resource -gt 2147483647 -or
        @($configured | Where-Object { $_.Value.ResourceId -eq $resource -or $_.Value.CollectionId -eq $id }).Count -ne 1) {
        throw "Expected a unique resource and collection for $Node."
    }
    # Avoid the implicit All Systems scope (SMS00001) on restricted accounts.
    # https://learn.microsoft.com/powershell/module/configurationmanager/get-cmdevice
    $clients = @(Get-CMDevice -CollectionId $id -Name $Node)
    $systems = @(Get-HpcSiteRow $Site SMS_R_System "Name='$Node'")
    if ($clients.Count -ne 1 -or $clients[0].Name -ine $Node -or $clients[0].ResourceID -ne $resource -or
        !$clients[0].IsClient -or [int]$clients[0].IsApproved -ne 1 -or $clients[0].IsBlocked -or
        $systems.Count -ne 1 -or $systems[0].ResourceID -ne $resource -or $systems[0].Client -ne 1 -or
        $systems[0].ResourceDomainORWorkgroup -ine $Site.NetbiosDomain -or
        $systems[0].Obsolete -eq 1 -or $systems[0].Decommissioned -eq 1) {
        throw "Expected one active, approved, unblocked client for $Node."
    }

    $collections = @(Get-CMDeviceCollection -Id $id)
    $direct = @(Get-CMDeviceCollectionDirectMembershipRule -CollectionId $id)
    $members = @(Get-CMCollectionMember -CollectionId $id)
    if ($collections.Count -ne 1 -or $collections[0].CollectionID -cne $id -or
        $direct.Count -ne 1 -or $direct[0].ResourceID -ne $resource -or
        (Get-CMDeviceCollectionQueryMembershipRule -CollectionId $id) -or
        (Get-CMDeviceCollectionIncludeMembershipRule -CollectionId $id) -or
        (Get-CMDeviceCollectionExcludeMembershipRule -CollectionId $id) -or
        $members.Count -ne 1 -or $members[0].Name -ine $Node -or $members[0].ResourceID -ne $resource) {
        throw "Expected one direct rule and exactly one evaluated member for $Node."
    }
}

function Assert-HpcSourceRevision {
    param([string]$Path, [string]$Revision)
    if ($Revision -cnotmatch '^[a-f0-9]{64}\z') { throw 'Invalid release manifest hash.' }
    # Avoid resolving UNC paths through the current CMSite drive.
    $stream = [IO.File]::OpenRead([IO.Path]::Combine($Path, "Manifest.json"))
    try { $hash = (Get-FileHash -InputStream $stream -Algorithm SHA256 -ErrorAction Stop).Hash }
    finally { $stream.Dispose() }
    if ($hash -ine $Revision) { throw "Manifest changed in $Path." }
}

# State=0 is INSTALLED on this DP. Compare source versions before accepting it.
# https://learn.microsoft.com/intune/configmgr/develop/reference/core/servers/configure/sms_packagestatusdistpointssummarizer-server-wmi-class
function Get-HpcDistributionVersion {
    param($Site, $Package)
    $ErrorActionPreference = 'Stop'
    Assert-HpcSiteDrive $Site
    $id = $Package.Id
    Assert-HpcSiteId $Site $id
    $objects = @(Get-CMPackage -Id $id)
    if ($objects.Count -ne 1 -or $objects[0].PackageID -cne $id -or
        $objects[0].Description -cne $Package.Revision -or
        $objects[0].PkgSourcePath.TrimEnd('\') -ine $Package.SourcePath) {
        throw "Package $id source or revision changed."
    }
    $rows = @(Get-HpcSiteRow $Site SMS_PackageStatusDistPointsSummarizer "PackageID='$id'")
    if (!$rows.Count) { return 0 }
    $dp = $rows[0]
    $fqdn = [regex]::Escape($Site.DistributionPoint)
    $short = [regex]::Escape($Site.DistributionPoint.Split('.')[0])
    if ($rows.Count -ne 1 -or $dp.SiteCode -cne $Site.SiteCode -or
        $dp.ServerNALPath -notmatch "(^|\])\\\\($fqdn|$short)\\\z" -or
        $null -eq $dp.State -or $dp.State -notin 0,1,2,7,8) {
        throw "Unexpected distribution point or distribution failure for $id."
    }
    if ($dp.State -eq 0 -and $dp.SourceVersion -gt 0 -and $dp.SourceVersion -eq $objects[0].SourceVersion) {
        return [int]$dp.SourceVersion
    }
    return 0
}

function Test-HpcDistribution {
    param($Site, $Package)
    $version = Get-HpcDistributionVersion $Site $Package
    if ($version -le 0 -or $version -ne $Package.SourceVersion) {
        throw "Distribution pending or version changed for $($Package.Id)."
    }
    Assert-HpcSourceRevision $Package.SourcePath $Package.Revision
    return $true
}

function Assert-HpcSourceRoot {
    param([string]$SourceRoot)
    if ($SourceRoot -notmatch '^\\\\[a-z0-9.-]+\\[a-z0-9_$-]+(\\[a-z0-9_-][a-z0-9_. -]*)*\z' -or
        $SourceRoot -match '[. ](\\|\z)') {
        throw 'Use a reviewed UNC release directory.'
    }
}

# https://learn.microsoft.com/powershell/module/configurationmanager/new-cmpackage
function Publish-HpcPackages {
    param($Site, [string]$SourceRoot, $Release, [switch]$ClientOnly)
    $ErrorActionPreference = 'Stop'
    Assert-HpcSiteDrive $Site
    $SourceRoot = $SourceRoot.TrimEnd('\')
    Assert-HpcSourceRoot $SourceRoot
    if ($Release.Id -cnotmatch '^[a-f0-9]{32}\z') { throw 'Invalid release ID.' }
    $packages = [ordered]@{}
    $names = @{}
    # Preflight the entire publication before writing anything to the site.
    $kinds = if ($ClientOnly) { 'Client' } else { 'Operations','Setup','Management' }
    foreach ($kind in $kinds) {
        $path = "$SourceRoot\$kind"
        $revision = $Release.$kind.Revision
        Assert-HpcSourceRevision $path $revision
        $names[$kind] = "HPC8364-$($Release.Id)-$kind"
        if (Get-CMPackage -Name $names[$kind]) { throw "Existing package for $kind. Reconcile manually." }
        $packages[$kind] = [pscustomobject]@{ Id=''; Revision=$revision; SourceVersion=0; SourcePath=$path }
    }
    foreach ($kind in $packages.Keys) {
        $item = $packages[$kind]
        $created = New-CMPackage -Name $names[$kind] -Description $item.Revision -Path $item.SourcePath
        Assert-HpcSiteId $Site $created.PackageID
        $item.Id = $created.PackageID
        Start-CMContentDistribution -PackageId $item.Id -DistributionPointName $Site.DistributionPoint | Out-Null
    }
    $limit = [datetime]::UtcNow.AddMinutes(15)
    foreach ($item in $packages.Values) {
        do {
            $item.SourceVersion = Get-HpcDistributionVersion $Site $item
            if ($item.SourceVersion -gt 0) { break }
            if ([datetime]::UtcNow -ge $limit) { throw "Distribution timeout for $($item.Id)." }
            Start-Sleep -Seconds 10
        } while ($true)
        Assert-HpcSourceRevision $item.SourcePath $item.Revision
    }
    return [pscustomobject]$packages
}


# Only these argument lists can enter policy, client logs or the process command line.
function Assert-HpcSequenceSteps {
    param($Site, [object[]]$Steps)
    if (!$Steps.Count -or $Steps.Count -gt 3) { throw 'Invalid step count.' }
    $phases = @(
        foreach ($step in $Steps) {
            if ($step.Name -cnotmatch '^[A-Za-z0-9][A-Za-z0-9 _-]{0,49}\z') { throw 'Invalid step name.' }
            if ($step.Kind -ceq 'Reboot') { 'Restart'; continue }
            if ($step.Kind -ceq 'ClientReboot') { 'ClientRestart'; continue }
            if ($step.Kind -cne 'Script') { throw 'Unexpected task sequence step type.' }
            Assert-HpcSiteId $Site $step.PackageId
            if ($step.ScriptName -ceq 'Install-Tools.ps1' -and
                $step.Arguments -cmatch '^-Revision [0-9a-f]{64}\z') {
                'Install'
            } elseif ($step.ScriptName -ceq 'Invoke-Step.ps1' -and
                $step.Arguments -cmatch '^-Revision [0-9a-f]{64} -OperationId [0-9a-f]{32} -Phase (Execute|Verify)\z') {
                $Matches[1]
            } elseif ($step.ScriptName -ceq 'Invoke-Client.ps1' -and
                $step.Arguments -cmatch '^-Revision [0-9a-f]{64} -Phase (Execute|Verify)\z') {
                'Client' + $Matches[1]
            } elseif ($step.ScriptName -ceq 'Invoke-Lifecycle.ps1' -and
                $step.Arguments -cmatch '^-Revision [0-9a-f]{64} -Phase (Update|Remove|Removed|VerifyRestore|RemoveTools)\z') {
                'Package' + $Matches[1]
            } else {
                throw 'Unapproved script or arguments.'
            }
        }
    )
    $pattern = $phases -join ' '
    # Keep the optional Client sequence separate from all cluster sequences.
    # A new stand-alone Verify assignment could not own the original boot marker.
    $allowed = 'Install','Execute Restart Verify','ClientExecute ClientRestart ClientVerify',
        'PackageUpdate','PackageRemove Restart PackageRemoved','PackageRemoveTools','PackageVerifyRestore'
    if ($pattern -cnotin $allowed -or
        @($Steps.Name | Sort-Object -Unique).Count -ne $Steps.Count) {
        throw 'Invalid task sequence order or duplicate step name.'
    }
    # Reboot must end in verification of exactly the same package and operation.
    if ($Steps.Count -eq 3 -and ($Steps[-3].PackageId -cne $Steps[-1].PackageId -or
        ($Steps[-3].Arguments -creplace ' Execute\z',' Verify' -creplace ' Remove\z',' Removed') -cne $Steps[-1].Arguments)) {
        throw 'Verification and execution do not match.'
    }
}

# https://learn.microsoft.com/powershell/module/configurationmanager/new-cmtssteprunpowershellscript
function New-HpcSequence {
    param($Site, [string]$Name, [object[]]$Steps)
    $ErrorActionPreference = 'Stop'
    Assert-HpcSiteDrive $Site
    if ($Name -cnotmatch '^[A-Za-z0-9][A-Za-z0-9 _-]{0,49}\z' -or (Get-CMTaskSequence -Name $Name)) {
        throw 'Invalid or duplicate task sequence name. Reconcile manually.'
    }
    Assert-HpcSequenceSteps $Site $Steps
    $actions = @(
        foreach ($step in $Steps) {
            if ($step.Kind -ceq 'Reboot') {
                New-CMTSStepReboot -Name $step.Name -RunAfterRestart HardDisk
            } elseif ($step.Kind -ceq 'ClientReboot') {
                # Only a client installer return code of 3010 requests a native reboot.
                # https://learn.microsoft.com/powershell/module/configurationmanager/new-cmtsstepconditionvariable
                # https://learn.microsoft.com/powershell/module/configurationmanager/new-cmtsstepreboot
                $condition = New-CMTSStepConditionVariable -ConditionVariableName 'HpcClientReboot' `
                    -OperatorType Equals -ConditionVariableValue 'Yes'
                if (!$condition -or $condition -is [array]) { throw 'Missing or ambiguous client reboot condition.' }
                New-CMTSStepReboot -Name $step.Name -RunAfterRestart HardDisk -Condition $condition
            } else {
                $options = @{
                    Name = $step.Name
                    PackageId = $step.PackageId
                    ScriptName = $step.ScriptName
                    Parameter = $step.Arguments
                    ExecutionPolicy = 'AllSigned'
                    TimeoutMins = 45
                    SuccessCode = @(0)
                }
                New-CMTSStepRunPowerShellScript @options
            }
        }
    )
    if ($actions.Count -ne $Steps.Count) { throw 'Incomplete task sequence.' }
    $sequence = New-CMTaskSequence -Name $Name -CustomTaskSequence -Description 'HPC8364 managed sequence'
    Assert-HpcSiteId $Site $sequence.PackageID
    Add-CMTaskSequenceStep -InputObject $sequence -Step $actions | Out-Null
    return [string]$sequence.PackageID
}

# DeadlineDateTime is the expiration time. The assignment itself is ASAP.
# https://learn.microsoft.com/powershell/module/configurationmanager/new-cmtasksequencedeployment
function Start-HpcAssignment {
    param($Site, [string]$Node, [string]$SequenceId, [datetime]$Deadline)
    $ErrorActionPreference = 'Stop'
    Assert-HpcTarget $Site $Node
    Assert-HpcSiteId $Site $SequenceId
    $ts = @(Get-CMTaskSequence -TaskSequencePackageId $SequenceId)
    if ($ts.Count -ne 1 -or $ts[0].PackageID -cne $SequenceId -or
        $ts[0].Description -cne 'HPC8364 managed sequence' -or
        (Get-HpcSiteRow $Site SMS_Advertisement "PackageID='$SequenceId'")) {
        throw 'Unexpected task sequence or prior deployment. Never reassign automatically.'
    }
    if ($Deadline.ToUniversalTime() -le [datetime]::UtcNow) { throw 'Deployment has expired.' }
    $options = @{
        InputObject = $ts[0]
        CollectionId = $Site.Devices.$Node.CollectionId
        Availability = 'Clients'
        DeployPurpose = 'Required'
        ScheduleEvent = 'AsSoonAsPossible'
        DeadlineDateTime = $Deadline.ToUniversalTime()
        UseUtcForExpireSchedule = $true
        RerunBehavior = 'NeverRerunDeployedProgram'
        DeploymentOption = 'DownloadAllContentLocallyBeforeStartingTaskSequence'
        AllowFallback = $false
        AllowSharedContent = $false
        SoftwareInstallation = $false
        SystemRestart = $false
        RunFromSoftwareCenter = $false
        ShowTaskSequenceProgress = $false
        InternetOption = $false
    }
    New-CMTaskSequenceDeployment @options -Confirm:$false | Out-Null
}

function Get-HpcAssignment {
    param($Site, [string]$Node, [string]$SequenceId)
    Assert-HpcTarget $Site $Node
    Assert-HpcSiteId $Site $SequenceId
    for ($i = 0; $i -le 12; $i++) {
        $ads = @(Get-HpcSiteRow $Site SMS_Advertisement "PackageID='$SequenceId'")
        if ($ads.Count -or $i -eq 12) { break }
        Start-Sleep -Seconds 5
    }
    if ($ads.Count -ne 1 -or $ads[0].PackageID -cne $SequenceId -or
        $ads[0].CollectionID -cne $Site.Devices.$Node.CollectionId) {
        throw 'Missing, duplicate or wrong deployment. Do not retry the assignment automatically.'
    }
    Assert-HpcSiteId $Site $ads[0].AdvertisementID
    return [string]$ads[0].AdvertisementID
}

# https://learn.microsoft.com/intune/configmgr/develop/reference/core/servers/configure/sms_classicdeploymentassetdetails-server-wmi-class
function Get-HpcAssignmentState {
    param($Site, [string]$Node, [string]$SequenceId, [string]$DeploymentId)
    $current = Get-HpcAssignment $Site $Node $SequenceId
    if ($current -cne $DeploymentId) { throw 'Deployment changed.' }
    $fields = 'DeploymentID','PackageID','CollectionID','DeviceID','DeviceName','StatusType'
    $rows = @(Get-HpcSiteRow $Site SMS_ClassicDeploymentAssetDetails "DeploymentID='$DeploymentId'" $fields)
    if (!$rows.Count) { return 'Unknown' }
    $row = $rows[0]
    if ($rows.Count -ne 1 -or $row.DeploymentID -cne $DeploymentId -or $row.PackageID -cne $SequenceId -or
        $row.CollectionID -cne $Site.Devices.$Node.CollectionId -or $row.DeviceName -ine $Node -or
        $row.DeviceID -ne $Site.Devices.$Node.ResourceId) {
        throw 'Ambiguous status or deployment identity mismatch.'
    }
    switch ($row.StatusType) {
        1 { return 'Success' }
        2 { return 'InProgress' }
        4 { return 'Unknown' }
        5 { throw 'Task sequence failed. Inspect smsts.log and reconcile before continuing.' }
        default { throw 'Unexpected device-level status.' }
    }
}

function Test-HpcAssignment {
    param($Site, [string]$Node, [string]$SequenceId, [string]$DeploymentId)
    return (Get-HpcAssignmentState $Site $Node $SequenceId $DeploymentId) -ceq 'Success'
}

# Observe a single, already assigned sequence. Client-side WaitingRetry and
# WaitingContent are not authorization to trigger a schedule or create a retry.
function Wait-HpcAssignment {
    param($Site, $Package, [string]$Node, [string]$SequenceId, [string]$DeploymentId,
        [datetime]$UntilUtc, [switch]$RequestPolicy, [switch]$PreviouslyAccepted)
    $notifyAt = [datetime]::MinValue
    while ([datetime]::UtcNow -lt $UntilUtc) {
        $state = Get-HpcAssignmentState $Site $Node $SequenceId $DeploymentId
        if ($state -ceq 'Success') {
            # The package dependency may have arrived after the sequence policy.
            $null = Test-HpcDistribution $Site $Package
            if ([datetime]::UtcNow -lt $UntilUtc) { return }
            break
        }
        if ($PreviouslyAccepted) { throw "Previously accepted deployment $DeploymentId no longer reports success." }
        if ($state -cnotin 'Unknown','InProgress') { throw 'Unexpected assignment state.' }
        if ($RequestPolicy -and $state -ceq 'Unknown' -and [datetime]::UtcNow -ge $notifyAt) {
            $null = Test-HpcDistribution $Site $Package
            if ([datetime]::UtcNow -ge $UntilUtc) { break }
            # https://learn.microsoft.com/powershell/module/configurationmanager/invoke-cmclientaction
            Invoke-CMClientAction -DeviceId $Site.Devices.$Node.ResourceId -NotificationType RequestMachinePolicyNow | Out-Null
            $notifyAt = [datetime]::UtcNow.AddMinutes(1)
        }
        if ([datetime]::UtcNow -ge $UntilUtc) { break }
        Start-Sleep -Seconds 10
    }
    throw "Observation window closed for $Node, sequence $SequenceId, deployment $DeploymentId, package $($Package.Id). Check both policies, content and smsts.log before resuming the same assignment."
}
