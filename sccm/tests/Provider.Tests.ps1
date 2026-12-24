# Standalone offline tests. All CM operations below are test doubles.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../ConfigMgr/Provider.ps1"

$script:checks = 0
function Check([bool]$Condition, [string]$Label) {
    if (!$Condition) { throw "Failed: $Label" }
    $script:checks++
}
function Reject([scriptblock]$Action, [string]$Message) {
    try { & $Action | Out-Null }
    catch {
        if ($_.Exception.Message -notlike "*$Message*") { throw }
        $script:checks++
        return
    }
    throw "Expected rejection: $Message"
}
$site = [pscustomobject]@{
    SiteCode='LAB'; NetbiosDomain='LAB'; Provider='CM01.lab.test'; DistributionPoint='DP01.lab.test'
    Devices=[pscustomobject]@{
        HN01=[pscustomobject]@{ ResourceId=101; CollectionId='LAB00011' }
        CN01=[pscustomobject]@{ ResourceId=102; CollectionId='LAB00012' }
    }
}
$driveStub = [pscustomobject]@{
    Name='LAB'; Provider=[pscustomobject]@{ Name='CMSite' }; Root='cm01.lab.test'
}
& {
    $old=$env:COMPUTERNAME
    $state=@{closed=0}
    $remote=$site.PSObject.Copy()
    $remote | Add-Member -NotePropertyName CimProtocol -NotePropertyValue Dcom
    function New-CimSessionOption {
        [CmdletBinding()]param([switch]$PacketPrivacy,[switch]$PacketIntegrity)
        if (!$PacketPrivacy -or !$PacketIntegrity) { throw 'Unprotected DCOM.' }
        'protected'
    }
    function New-CimSession($ComputerName,$SessionOption) {
        if ($ComputerName -cne $remote.Provider -or $SessionOption -cne 'protected') { throw 'Wrong remote.' }
        'session'
    }
    function Remove-CimSession($CimSession) {
        if ($CimSession -cne 'session') { throw 'Wrong session.' }
        $state.closed++
    }
    function Get-CimInstance($CimSession,$ComputerName,$Namespace,$ClassName) {
        if ($ComputerName -or $Namespace -cne 'root\SMS\site_LAB') { throw 'Unexpected WinRM or namespace.' }
        if ($ClassName -eq 'Broken') { throw 'Provider failure.' }
        if ($CimSession) { return $CimSession }
        'local'
    }
    try {
        $env:COMPUTERNAME='OPS01'
        Check ((Get-HpcSiteRow $remote SMS_R_System 'Name=1') -ceq 'session') 'protected DCOM query'
        Reject { Get-HpcSiteRow $remote Broken 'Name=1' } 'Provider failure'
        $remote.CimProtocol='other'
        Reject { Get-HpcSiteRow $remote SMS_R_System 'Name=1' } 'protocol'
        $env:COMPUTERNAME='CM01'
        Check ((Get-HpcSiteRow $site SMS_R_System 'Name=1') -ceq 'local') 'local query'
        Check ($state.closed -eq 2) 'session cleanup on success and failure'
    } finally { $env:COMPUTERNAME=$old }
}
function Get-Location { [pscustomobject]@{ Drive=$driveStub } }
$client = [pscustomobject]@{ Name='HN01'; ResourceID=101; IsClient=$true; IsApproved=1; IsBlocked=$false }
$systemStub = [pscustomobject]@{ ResourceID=101; Client=1; Obsolete=0; Decommissioned=0; ResourceDomainORWorkgroup='LAB' }
$dpStub = [pscustomobject]@{ SiteCode='LAB'; ServerNALPath='["Display=DP01.lab.test"]\\DP01.lab.test\'; State=0; SourceVersion=2 }
$membersStub = @($client)
$ruleStub = $null
$advertStub = @()
$statusStub = @()
$script:sent = 0
$script:created = @()
$script:distributed = @()
$script:sequence = $null
$script:actions = @()

function Get-CMDevice {
    param($CollectionId,$Name)
    if ($CollectionId -ne 'LAB00011' -or $Name -ne 'HN01') { throw 'Unscoped device lookup.' }
    $client
}
function Get-CMDeviceCollection { param($Id) [pscustomobject]@{ CollectionID=$Id } }
function Get-CMDeviceCollectionDirectMembershipRule { param($CollectionId) $client }
function Get-CMDeviceCollectionQueryMembershipRule { param($CollectionId) $ruleStub }
function Get-CMDeviceCollectionExcludeMembershipRule { param($CollectionId) }
function Get-CMDeviceCollectionIncludeMembershipRule { param($CollectionId) }
function Get-CMCollectionMember { param($CollectionId) $membersStub }
function Start-Sleep { param($Seconds) }
function Get-CimInstance {
    param($Namespace, $ComputerName, $ClassName, $Filter, $ErrorAction, $Property)
    if ($Namespace -cne 'root\SMS\site_LAB' -or !$Filter) { throw 'Unexpected site query.' }
    switch ($ClassName) {
        SMS_R_System { $systemStub }
        SMS_PackageStatusDistPointsSummarizer { $dpStub }
        SMS_Advertisement { $advertStub }
        SMS_ClassicDeploymentAssetDetails { $statusStub }
        default { throw 'Unexpected class.' }
    }
}
function New-CMPackage {
    param($Name, $Path, $Description)
    $id = 'LAB{0:D5}' -f (200 + $script:created.Count)
    $script:created += [pscustomobject]@{
        Name=$Name; PkgSourcePath=$Path; Description=$Description; SourceVersion=2; PackageID=$id
    }
    $script:created[-1]
}
function Get-CMPackage {
    param($Name, $Id)
    $script:created | Where-Object { $_.PackageID -eq $Id -or $_.Name -eq $Name }
}
function Start-CMContentDistribution {
    param($PackageId, $DistributionPointName)
    $script:distributed += "$PackageId@$DistributionPointName"
}
function Get-CMTaskSequence {
    param($Name, $TaskSequencePackageId)
    if ($script:sequence -and ($script:sequence.Name -eq $Name -or $script:sequence.PackageID -eq $TaskSequencePackageId)) {
        $script:sequence
    }
}
function New-CMTaskSequence {
    param($Name, [switch]$CustomTaskSequence, $Description)
    if (!$CustomTaskSequence) { throw 'Not a custom task sequence.' }
    $script:sequence = [pscustomobject]@{ PackageID='LAB00051'; Name=$Name; Description=$Description }
    $script:sequence
}
function New-CMTSStepRunPowerShellScript {
    param($Name,$PackageId,$ScriptName,$Parameter,$ExecutionPolicy,$TimeoutMins,$SuccessCode)
    [pscustomobject]$PSBoundParameters
}
function New-CMTSStepReboot { param($Name, $RunAfterRestart) [pscustomobject]$PSBoundParameters }
function Add-CMTaskSequenceStep { param($InputObject, $Step) $script:actions = $Step }
function New-CMTaskSequenceDeployment {
    param(
        $InputObject,$CollectionId,$Availability,$DeployPurpose,$ScheduleEvent,$DeadlineDateTime,
        $UseUtcForExpireSchedule,$RerunBehavior,$DeploymentOption,$AllowFallback,$AllowSharedContent,
        $SoftwareInstallation,$SystemRestart,$RunFromSoftwareCenter,$ShowTaskSequenceProgress,$InternetOption,$Confirm
    )
    $script:sent++
    $script:optionsStub = [pscustomobject]$PSBoundParameters
}

# Name, site, rules and actual evaluated membership are checked independently.
Assert-HpcTarget $site HN01
Reject { Assert-HpcTarget $site "HN01' OR 1" } 'device name'
Reject { Assert-HpcTarget $site CN99 } 'device name'
$driveStub.Root = 'external.lab.test'
Reject { Assert-HpcTarget $site HN01 } 'drive'
$driveStub.Root = 'CM01'
$site.Devices.HN01.CollectionId = 'SMS00001'
Reject { Assert-HpcTarget $site HN01 } 'foreign'
$site.Devices.HN01.CollectionId = 'LAB00011'
$site.Devices.CN01.ResourceId = 101
Reject { Assert-HpcTarget $site HN01 } 'unique'
$site.Devices.CN01.ResourceId = 102
$client.IsBlocked = $true
Reject { Assert-HpcTarget $site HN01 } 'unblocked'
$client.IsBlocked = $false
$systemStub.Obsolete = 1
Reject { Assert-HpcTarget $site HN01 } 'active'
$systemStub.Obsolete = 0
$systemStub.ResourceDomainORWorkgroup = 'FOREIGN'
Reject { Assert-HpcTarget $site HN01 } 'approved'
$systemStub.ResourceDomainORWorkgroup = 'LAB'
$ruleStub = 'all devices'
Reject { Assert-HpcTarget $site HN01 } 'direct rule'
$ruleStub = $null
$membersStub = @($client, $client)
Reject { Assert-HpcTarget $site HN01 } 'evaluated member'
$membersStub = @($client)

# Exercise the real hash function locally before substituting the UNC read.
$hash = (Get-FileHash -LiteralPath $PSCommandPath -Algorithm SHA256).Hash.ToLowerInvariant()
$temp = [IO.Directory]::CreateDirectory([IO.Path]::Combine([IO.Path]::GetTempPath(), [guid]::NewGuid().ToString('N')))
try {
    [IO.File]::Copy($PSCommandPath, [IO.Path]::Combine($temp.FullName, 'Manifest.json'))
    Assert-HpcSourceRevision $temp.FullName $hash
    Reject { Assert-HpcSourceRevision $temp.FullName ('f' * 64) } 'Manifest changed'
} finally { $temp.Delete($true) }
function Assert-HpcSourceRevision {
    param([string]$Path, [string]$Revision)
    if ($Path -notlike '\\CM01.lab.test\Source$\Release\*' -or $Revision -cne $hash) { throw 'Unexpected source.' }
}
$release = [pscustomobject]@{
    Id='d' * 32
    Operations=[pscustomobject]@{ Revision=$hash }
    Setup=[pscustomobject]@{ Revision=$hash }
    Management=[pscustomobject]@{ Revision=$hash }
}
$root = '\\CM01.lab.test\Source$\Release'
Reject { Publish-HpcPackages $site "$root\..\Other" $release } 'UNC'
$release.Management.Revision = 'b' * 64
Reject { Publish-HpcPackages $site $root $release } 'Unexpected source'
Check ($script:created.Count -eq 0) 'preflight before first write'
$release.Management.Revision = $hash
$packages = Publish-HpcPackages $site $root $release
Check ($script:created.Count -eq 3 -and $script:distributed.Count -eq 3) 'three packages'
Check ($script:distributed[1] -eq 'LAB00201@DP01.lab.test') 'exact DP'
Check ($packages.Setup.SourcePath -ceq "$root\Setup" -and $packages.Setup.SourceVersion -eq 2) 'source pin'
Check (Test-HpcDistribution $site $packages.Management) 'distribution success'
Reject { Publish-HpcPackages $site $root $release } 'Existing package'
$dpStub.ServerNALPath = '["Display=DP01.lab.test"]\\other\'
Reject { Test-HpcDistribution $site $packages.Operations } 'distribution point'
$dpStub.ServerNALPath = '\\DP01\'
$dpStub.State = 3
Reject { Test-HpcDistribution $site $packages.Operations } 'distribution failure'
$dpStub.State = 0
$dpStub.SourceVersion = 3
Reject { Test-HpcDistribution $site $packages.Operations } 'version changed'
$dpStub.SourceVersion = 2
$script:created[0].Description = 'changed'
Reject { Test-HpcDistribution $site $packages.Operations } 'revision changed'
$script:created[0].Description = $hash

$tools = [pscustomobject]@{ Kind='Script'; Name='Install tools'; PackageId=$packages.Operations.Id; ScriptName='Install-Tools.ps1'; Arguments="-Revision $hash" }
$prefix = "-Revision $hash -OperationId $($release.Id) -Phase"
$execute = [pscustomobject]@{ Kind='Script'; Name='Execute'; PackageId=$packages.Setup.Id; ScriptName='Invoke-Step.ps1'; Arguments="$prefix Execute" }
$verify = [pscustomobject]@{ Kind='Script'; Name='Verify'; PackageId=$packages.Setup.Id; ScriptName='Invoke-Step.ps1'; Arguments="$prefix Verify" }
$reboot = [pscustomobject]@{ Kind='Reboot'; Name='Restart Windows' }
Assert-HpcSequenceSteps $site @($tools)
Reject { Assert-HpcSequenceSteps $site @($execute) } 'order'
Reject { New-HpcSequence $site Test @($verify) } 'order'
Reject { New-HpcSequence $site Test @($tools,$execute,$reboot,$verify) } 'step count'
Reject { New-HpcSequence $site Test @($tools,$execute) } 'order'
$stage = $execute.PSObject.Copy()
$stage.PackageId = $tools.PackageId
Reject { Assert-HpcSequenceSteps $site @($tools,$stage) } 'order'
$stage.Arguments = $stage.Arguments.Replace($hash,('3'*64))
Reject { New-HpcSequence $site Test @($tools,$stage) } 'order'
Reject { New-HpcSequence $site ('N' * 51) @($execute) } 'name'
Reject { New-HpcSequence $site Test @($execute,$reboot) } 'order'
$verify.Arguments += ' -Password dummy'
Reject { New-HpcSequence $site Test @($verify) } 'arguments'
$verify.Arguments = "$prefix Verify"
$verify.PackageId = 'LAB00021'
Reject { New-HpcSequence $site Test @($execute,$reboot,$verify) } 'do not match'
$verify.PackageId = $execute.PackageId
$sequenceId = New-HpcSequence $site Test @($execute,$reboot,$verify)
Reject { New-HpcSequence $site Test @($tools) } 'duplicate'
Check ($sequenceId -ceq 'LAB00051' -and $script:actions.Count -eq 3) 'single ID and three native steps'
Check ($script:actions[1].RunAfterRestart -eq 'HardDisk') 'native full OS restart'
Check ($script:actions[0].ExecutionPolicy -ceq 'AllSigned' -and ($script:actions[0].SuccessCode -join ',') -ceq '0') 'signature and success code'

$expiry = [datetime]::UtcNow.AddMinutes(45)
Reject { Start-HpcAssignment $site HN01 $sequenceId ([datetime]::UtcNow.AddMinutes(-1)) } 'expired'
Start-HpcAssignment $site HN01 $sequenceId $expiry
Check ($script:optionsStub.CollectionId -eq 'LAB00011' -and $script:optionsStub.DeadlineDateTime -eq $expiry) 'assignment bounds'
Check ($script:optionsStub.RerunBehavior -ceq 'NeverRerunDeployedProgram' -and !$script:optionsStub.AllowFallback -and !$script:optionsStub.SystemRestart) 'no rerun or maintenance override'
Reject { Get-HpcAssignment $site HN01 $sequenceId } 'Missing'
$ad = [pscustomobject]@{ CollectionID='LAB00011'; PackageID=$sequenceId; AdvertisementID='LAB20001' }
$advertStub = @($ad,$ad)
Reject { Get-HpcAssignment $site HN01 $sequenceId } 'duplicate'
$advertStub = @($ad)
Reject { Start-HpcAssignment $site HN01 $sequenceId $expiry } 'prior deployment'
Check ($script:sent -eq 1) 'exactly one deployment request'
$deploymentId = Get-HpcAssignment $site HN01 $sequenceId
Check ($deploymentId -ceq 'LAB20001') 'resolved advertisement'
Reject { Test-HpcAssignment $site HN01 $sequenceId LAB20002 } 'Deployment changed'
Check (!(Test-HpcAssignment $site HN01 $sequenceId $deploymentId)) 'no status is pending'
$detail = [pscustomobject]@{
    DeploymentID=$deploymentId; PackageID=$sequenceId; CollectionID=$ad.CollectionID
    DeviceName='HN01'; DeviceID=101; StatusType=1
}
$statusStub = @($detail)
Check (Test-HpcAssignment $site HN01 $sequenceId $deploymentId) 'device-level success'
foreach ($state in 2,4) {
    $detail.StatusType = $state
    Check (!(Test-HpcAssignment $site HN01 $sequenceId $deploymentId)) "pending $state"
}
$detail.StatusType = 5
Reject { Test-HpcAssignment $site HN01 $sequenceId $deploymentId } 'failed'
$detail.StatusType = 9
Reject { Test-HpcAssignment $site HN01 $sequenceId $deploymentId } 'Unexpected'
$detail.StatusType = 1
$detail.DeviceID = 102
Reject { Test-HpcAssignment $site HN01 $sequenceId $deploymentId } 'mismatch'
$detail.DeviceID = 101
$statusStub = @($detail,$detail)
Reject { Test-HpcAssignment $site HN01 $sequenceId $deploymentId } 'Ambiguous'

# Simulate delayed package policy and later progress on the existing deployment.
# No client schedule trigger, status fabrication or real wait is involved.
& {
    $script:polls = 0
    $script:notifications = 0
    function Invoke-CMClientAction($DeviceId,$NotificationType) {
        if ($DeviceId -ne 101 -or $NotificationType -cne 'RequestMachinePolicyNow') { throw 'Wrong notification.' }
        $script:notifications++
    }
    function Start-Sleep($Seconds) {
        if ($Seconds -ne 10 -or $script:polls -ge 4) { throw 'Unexpected policy poll.' }
        $detail.StatusType = @(4,2,2,1)[$script:polls]
        $script:polls++
    }
    $statusStub = @($detail)
    $wait = @{
        Site=$site; Package=$packages.Setup; Node='HN01'; SequenceId=$sequenceId
        DeploymentId=$deploymentId; UntilUtc=$expiry; RequestPolicy=$true
    }
    $detail.StatusType = 4
    Wait-HpcAssignment @wait
    Check ($script:polls -eq 4 -and $script:notifications -eq 1 -and $script:sent -eq 1) 'one policy refresh for delayed dependency'
    $script:polls = 2
    $detail.StatusType = 2
    Wait-HpcAssignment @wait
    Check ($script:notifications -eq 1) 'no policy notification during active execution'
    $dpStub.SourceVersion++
    Reject { Wait-HpcAssignment @wait } 'version changed'
    $detail.StatusType = 4
    Reject { Wait-HpcAssignment @wait } 'version changed'
    $dpStub.SourceVersion--
    Reject { Wait-HpcAssignment @wait -PreviouslyAccepted } 'no longer reports success'
    $detail.StatusType = 5
    Reject { Wait-HpcAssignment @wait } 'failed'
    $wait.UntilUtc = [datetime]::UtcNow.AddSeconds(-1)
    Reject { Wait-HpcAssignment @wait } 'Observation window closed'
    Check ($script:notifications -eq 1 -and $script:sent -eq 1) 'no action after drift, lost status, failure or expiration'
}


# Publication bootstrap. Use real release, manifest and journal I/O with temporary
# fixtures. Never create a PSDrive, issue CM calls or touch a Windows share.
& {
    . "$PSScriptRoot/../ConfigMgr/Publish.ps1"
    Reject { Assert-HpcPublishJournal '..\public.json' } 'absolute local'
    $folder = [IO.Directory]::CreateDirectory([IO.Path]::Combine([IO.Path]::GetTempPath(), [guid]::NewGuid().ToString('N')))
    try {
        $profile = [pscustomobject]@{
            Name='HpcLab'; Domain='lab.test'; NetBios='LAB'; Head='HN01'; Computes=@('CN01','CN02')
            Management='ADM01'; SqlServer='sql01.lab.test'; SqlPort=1433; SqlAddress='10.1.1.7'
            SetupUser='LAB\setup'; JobUser='LAB\job'; Exchange='\\fs.lab.test\Exchange$'; MinDays=30
            OrderSignerSha256='1'*64; IssuerSha256=@(); RootSha256=@()
            Addresses=@{ HN01='10.1.1.1'; CN01='10.1.1.2'; CN02='10.1.1.3' }
            Recipients=@{ HN01='2'*64; CN01='3'*64; CN02='4'*64 }
        }
        $releaseStub = [ordered]@{ Id='a'*32; Cluster=$profile.Name; Build='6.3.8364.0' }
        $packageStub = [ordered]@{}
        $sourceDir = $folder.FullName
        foreach ($kind in 'Operations','Setup','Management') {
            $pkg = [IO.Directory]::CreateDirectory("$sourceDir/$kind").FullName
            Write-HpcOnce "$pkg/Cluster.json" $profile
            $files = @(@{ Path='Cluster.json'; Hash=(Get-HpcDigest "$pkg/Cluster.json") })
            $entries = switch ($kind) {
                Operations { 'Install-Tools.ps1','Operations/Invoke-Command.ps1' }
                Setup { 'Invoke-Step.ps1','Media.ps1','v8364.zip' }
                Management { 'Install-Tools.ps1','ConfigMgr/Provider.ps1','ConfigMgr/Rollout.ps1' }
            }
            foreach ($name in @('Common.ps1') + $entries) {
                $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName("$pkg/$name"))
                [IO.File]::WriteAllText("$pkg/$name",'# fixture')
                $files += @{ Path=$name; Hash=(Get-HpcDigest "$pkg/$name") }
            }
            $ops = if ($kind -eq 'Operations') { '' } else { $releaseStub.Operations.Revision }
            Write-HpcOnce "$pkg/Manifest.json" @{ Id=$releaseStub.Id; Kind=$kind; Operations=$ops; Files=$files }
            $rev = Get-HpcDigest "$pkg/Manifest.json"
            $releaseStub[$kind] = @{ Revision=$rev }
            $packageStub[$kind] = [pscustomobject]@{
                Id=('LAB0010' + $packageStub.Count); Revision=$rev; SourceVersion=1; SourcePath="$root\$kind"
            }
        }
        Write-HpcOnce "$sourceDir/Release.json" $releaseStub
        $digest = Get-HpcDigest "$sourceDir/Release.json"
        Reject { Read-HpcPublication $sourceDir ('0'*64) } 'Release hash'
        $checked = Read-HpcPublication $sourceDir $digest
        Check ($checked.Cluster.Management -eq 'ADM01') 'verified management profile'
        [IO.File]::WriteAllText("$sourceDir/Management/unexpected.bin",'dummy')
        Reject { Read-HpcPublication $sourceDir $digest } 'Unexpected file'
        [IO.File]::Delete("$sourceDir/Management/unexpected.bin")
        [IO.File]::AppendAllText("$sourceDir/Setup/Cluster.json",' ')
        Reject { Read-HpcPublication $sourceDir $digest } 'Modified'

        $site.Devices | Add-Member CN02 ([pscustomobject]@{ ResourceId=103; CollectionId='LAB00013' })
        $site.Devices | Add-Member ADM01 ([pscustomobject]@{ ResourceId=104; CollectionId='LAB00014' })
        $script:publishCalls = 0
        $script:managementCalls = 0
        $script:remaining = 0
        $script:partial = $true
        $script:adId = 'LAB21001'
        function Read-HpcPublication { $checked }
        function Assert-HpcPublishJournal {}
        function Connect-HpcSite {}
        function Push-Location { param($Path) $script:remaining++ }
        function Pop-Location { $script:remaining-- }
        function Assert-HpcTarget {}
        function Publish-HpcPackages {
            $script:publishCalls++
            [pscustomobject]$packageStub
        }
        function New-HpcSequence {
            param($Site,$Name,$Steps)
            Assert-HpcSequenceSteps $Site $Steps
            if ($Steps.Count -ne 1 -or $Steps[0].PackageId -ne $packageStub.Management.Id -or
                $Steps[0].Arguments -cne "-Revision $($packageStub.Management.Revision)") {
                throw 'Expected an isolated management installation.'
            }
            return 'LAB00199'
        }
        function Start-HpcAssignment {
            param($Site,$Node,$SequenceId,$Deadline)
            if ($Node -ne 'ADM01' -or $SequenceId -ne 'LAB00199') { throw 'Wrong deployment target.' }
            $script:managementCalls++
        }
        function Get-HpcAssignment { $script:adId }
        function Test-HpcDistribution { $true }
        function Get-HpcAssignmentState {
            if ($script:partial) { throw 'Simulated interruption.' }
            return 'Success'
        }
        $journalPath = "$sourceDir/packages.json"
        $parameters = @{ Site=$site; SourceRoot=$root; ReleaseSha256=$digest; Journal=$journalPath }
        $site.NetbiosDomain = 'OTHER'
        Reject { Publish-HpcRelease @parameters } 'domain differs'
        $site.NetbiosDomain = 'LAB'
        Reject { Publish-HpcRelease @parameters } 'Simulated interruption'
        Check (![IO.File]::Exists($journalPath)) 'no final journal before success'
        Check ([IO.File]::Exists("$journalPath.intent.json")) 'intent retained'
        Reject { Publish-HpcRelease @parameters } 'Previous assignment'
        $site.Devices.ADM01.ResourceId = 111
        Reject { Publish-HpcRelease @parameters -Resume } 'binding changed'
        $site.Devices.ADM01.ResourceId = 104
        $site.Devices.CN02.CollectionId = 'LAB00199'
        Reject { Publish-HpcRelease @parameters -Resume } 'binding changed'
        $site.Devices.CN02.CollectionId = 'LAB00013'
        $script:adId = 'LAB21002'
        Reject { Publish-HpcRelease @parameters -Resume } 'deployment changed'
        $script:adId = 'LAB21001'
        $script:partial = $false
        $result = Publish-HpcRelease @parameters -Resume
        Check ($result.Management.Id -eq 'LAB00102' -and (Read-HpcJson $journalPath).Setup.Id -eq 'LAB00101') 'published journal'
        Check ($script:publishCalls -eq 1 -and $script:managementCalls -eq 1) 'resume without reissue'
        Check ($script:remaining -eq 0) 'restored site drive'
        Reject { Publish-HpcRelease @parameters -Resume } 'already exists'
    } finally { $folder.Delete($true) }
}
"Provider and publication: $script:checks offline checks passed."

