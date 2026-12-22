# Configuration Manager provider operations. All CM cmdlets run on the H08 drive.
function Connect-Run08Site {
    if (!$env:SMS_ADMIN_UI_PATH) { throw 'Install the Configuration Manager console on CM01.' }
    Import-Module "$env:SMS_ADMIN_UI_PATH\..\ConfigurationManager.psd1" -Scope Global
    $drive = Get-PSDrive -Name H08 -ErrorAction SilentlyContinue
    if (!$drive) {
        $drive = New-PSDrive -Name H08 -PSProvider CMSite -Root 'CM01.hpc.test' -Scope Script
    }
    if ($drive.Provider.Name -ne 'CMSite' -or $drive.Root -notin 'CM01','CM01.hpc.test') {
        throw 'Unexpected site server.'
    }
}

function Assert-Run08Device {
    param([string]$Node, [int]$ResourceId)
    $clients = @(Get-CMDevice -Name $Node)
    if ($clients.Count -ne 1 -or $clients[0].ResourceID -ne $ResourceId -or
        !$clients[0].IsClient -or [int]$clients[0].IsApproved -ne 1 -or $clients[0].IsBlocked) {
        throw "Expected one approved, unblocked client for $Node."
    }
    $devices = @(Get-CimInstance -Namespace root\SMS\site_H08 -ClassName SMS_R_System -Filter "Name='$Node'")
    if ($devices.Count -ne 1 -or $devices[0].ResourceID -ne $ResourceId -or
        $devices[0].ResourceDomainORWorkgroup -ine 'HPCLAB' -or $devices[0].Client -ne 1 -or
        $devices[0].Obsolete -eq 1 -or $devices[0].Decommissioned -eq 1) {
        throw "Expected one active HPCLAB client with approved ResourceID for $Node."
    }
}

function New-Run08Objects {
    param($Plan, $ResourceId)
    $map = @{}
    foreach ($node in $ResourceId.Keys) {
        $name = "H08-$($Plan.RunId)-$node"
        if (Get-CMDeviceCollection -Name $name) { throw "Collection exists for $node." }
        # The limiting collection alone never receives a deployment.
        $collection = New-CMDeviceCollection -Name $name -LimitingCollectionId SMS00001
        Assert-Run08Id $collection.CollectionID
        Add-CMDeviceCollectionDirectMembershipRule -CollectionId $collection.CollectionID -ResourceId $ResourceId[$node] | Out-Null
        Invoke-CMCollectionUpdate -CollectionId $collection.CollectionID | Out-Null
        $map[$node] = $collection.CollectionID
    }
    $name = "H08-$($Plan.RunId)"
    if (Get-CMPackage -Name $name) { throw 'A package already exists for this run.' }
    $source = '\\CM01.hpc.test\Hpc08Source$\' + $Plan.RunId
    $package = New-CMPackage -Name $name -Path $source -Description $Plan.Revision
    Assert-Run08Id $package.PackageID
    Start-CMContentDistribution -PackageId $package.PackageID -DistributionPointName 'CM01.hpc.test' | Out-Null
    return @{ PackageId=$package.PackageID; Collections=$map; Revision=$Plan.Revision; ResourceId=$ResourceId }
}

function Assert-Run08Collection {
    param([string]$Id, [string]$Node, [int]$ResourceId, [string]$RunId)
    Assert-Run08Id $Id
    Assert-Run08Device $Node $ResourceId
    $collection = Get-CMDeviceCollection -Id $Id
    $direct = @(Get-CMDeviceCollectionDirectMembershipRule -CollectionId $Id)
    if ($collection.Name -cne "H08-$RunId-$Node" -or $collection.LimitToCollectionID -ne 'SMS00001' -or
        $direct.Count -ne 1 -or $direct[0].ResourceID -ne $ResourceId -or
        (Get-CMDeviceCollectionQueryMembershipRule -CollectionId $Id) -or
        (Get-CMDeviceCollectionIncludeMembershipRule -CollectionId $Id) -or
        (Get-CMDeviceCollectionExcludeMembershipRule -CollectionId $Id)) {
        throw "Only a single direct rule for $Node is permitted."
    }
    $limit = [datetime]::UtcNow.AddMinutes(3)
    do {
        $members = @(Get-CMCollectionMember -CollectionId $Id)
        if ($members.Count) { break }
        Start-Sleep -Seconds 5
    } while ([datetime]::UtcNow -lt $limit)
    Assert-Run08Members $members $Node $ResourceId
}

# State=0 is INSTALLED on this DP, not an aggregate site summary.
# https://learn.microsoft.com/intune/configmgr/develop/reference/core/servers/configure/sms_packagestatusdistpointssummarizer-server-wmi-class
function Wait-Run08Distribution {
    param($Plan, [string]$PackageId)
    Assert-Run08Id $PackageId
    $limit = [datetime]::UtcNow.AddMinutes(15)
    do {
        $package = Get-CMPackage -Id $PackageId
        $source = '\\CM01.hpc.test\Hpc08Source$\' + $Plan.RunId
        if ($package.Name -cne "H08-$($Plan.RunId)" -or $package.Description -cne $Plan.Revision -or
            $package.PkgSourcePath.TrimEnd('\') -ine $source) { throw 'Package source changed.' }
        $rows = @(Get-CimInstance -Namespace root\SMS\site_H08 -ClassName SMS_PackageStatusDistPointsSummarizer `
            -Filter "PackageID='$PackageId'")
        if ($rows.Count -gt 1) { throw 'Unexpected distribution point.' }
        if ($rows.Count -eq 1) {
            $dp = $rows[0]
            # Match the actual NAL endpoint, not a Display label elsewhere in the string.
            if ($dp.SiteCode -cne 'H08' -or $dp.ServerNALPath -notmatch '(^|\])\\\\CM01(\.hpc\.test)?\\\z' -or
                $dp.State -in 3,4,5,6) { throw 'Wrong distribution point or failed distribution.' }
            if ($dp.State -eq 0 -and $dp.SourceVersion -gt 0 -and $dp.SourceVersion -eq $package.SourceVersion) {
                return [int]$dp.SourceVersion
            }
        }
        Start-Sleep -Seconds 10
    } while ([datetime]::UtcNow -lt $limit)
    throw 'Distribution point not ready.'
}

function Get-Run08SequenceName($Plan,$Step,$Node) {
    # New-CMTaskSequence limits names to 50 characters. Retain the full run
    # identifier and bind the ordinal to the reviewed plan, including options.
    $ordinal = @($Plan.Steps.Id).IndexOf($Step.Id) + 1
    if ($ordinal -lt 1 -or $ordinal -gt 99 -or $Node -cnotin $Step.Nodes) { throw 'Unknown task target.' }
    'H08-{0}-{1:D2}-{2}' -f $Plan.RunId,$ordinal,$Node
}

# https://learn.microsoft.com/powershell/module/configurationmanager/new-cmtssteprunpowershellscript
function New-Run08Sequence {
    param($Plan, $Step, [string]$PackageId, [string]$Node)
    $name = Get-Run08SequenceName $Plan $Step $Node
    if (Get-CMTaskSequence -Name $name) { throw 'Unexpected existing sequence. Reconcile manually.' }
    $sequence = New-CMTaskSequence -Name $name -CustomTaskSequence -Description $Plan.Revision
    Assert-Run08Id $sequence.PackageID
    $policy = if ($Plan.Signed) { 'AllSigned' } else { 'Bypass' }
    $ps = @{
        PackageId=$PackageId
        ScriptName='Invoke-Step.ps1'
        ExecutionPolicy=$policy
        TimeoutMins=45
        SuccessCode=@(0)
    }
    $arguments = "-StepId $($Step.Id) -ExpectedRevision $($Plan.Revision)"
    # The guest checks acceptable setup exits (including 3010) and writes
    # a boot marker. Only Configuration Manager may initiate the reboot.
    $steps = @(
        New-CMTSStepRunPowerShellScript @ps -Name "Execute $($Step.Id)" -Parameter "$arguments -Phase Execute"
        if ($Step.Reboot) {
            New-CMTSStepReboot -Name 'Restart Windows' -RunAfterRestart HardDisk
            New-CMTSStepRunPowerShellScript @ps -Name "Verify $($Step.Id)" -Parameter "$arguments -Phase Verify"
        }
    )
    Add-CMTaskSequenceStep -InputObject $sequence -Step $steps | Out-Null
    return $sequence.PackageID
}

# https://learn.microsoft.com/powershell/module/configurationmanager/new-cmtasksequencedeployment
function Start-Run08Assignment {
    param($Assignment)
    $sequence = Get-CMTaskSequence -TaskSequencePackageId $Assignment.TaskSequenceId
    $options = @{
        InputObject=$sequence
        CollectionId=$Assignment.CollectionId
        Availability='Clients'
        DeployPurpose='Required'
        ScheduleEvent='AsSoonAsPossible'
        DeadlineDateTime=([datetimeoffset]$Assignment.ExpiresUtc).LocalDateTime
        RerunBehavior='NeverRerunDeployedProgram'
        DeploymentOption='DownloadAllContentLocallyBeforeStartingTaskSequence'
        AllowFallback=$false
        AllowSharedContent=$false
        RunFromSoftwareCenter=$false
        ShowTaskSequenceProgress=$false
        InternetOption=$false
    }
    New-CMTaskSequenceDeployment @options -Confirm:$false | Out-Null
}

function Get-Run08DeploymentId {
    param($Assignment)
    Assert-Run08Id $Assignment.TaskSequenceId
    $limit = [datetime]::UtcNow.AddSeconds(60)
    do {
        $ads = @(Get-CimInstance -Namespace root\SMS\site_H08 -ClassName SMS_Advertisement `
            -Filter "PackageID='$($Assignment.TaskSequenceId)'")
        if ($ads.Count -gt 0) { break }
        Start-Sleep -Seconds 5
    } while ([datetime]::UtcNow -lt $limit)
    if ($ads.Count -ne 1 -or $ads[0].CollectionID -cne $Assignment.CollectionId) {
        throw 'Missing, duplicate or wrong deployment. Do not retry the assignment automatically.'
    }
    Assert-Run08Id $ads[0].AdvertisementID
    return $ads[0].AdvertisementID
}
