# Test only the client deployment path. Use real release hashing and journal
# I/O, fake CM commands, and never connect to a site, DP or UNC source.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../ConfigMgr/Client.ps1"

function Assert-Case([bool]$Ok,[string]$Label) {
    if (!$Ok) { throw "Failed: $Label" }
}
function Reject([scriptblock]$Action,[string]$Reason) {
    try { $null = & $Action }
    catch {
        if ($_.Exception.Message -like "*$Reason*") { return }
        throw
    }
    throw "Expected rejection: $Reason"
}

$profile = Read-HpcJson "$PSScriptRoot/../examples/Client.json"
$site = Read-HpcJson "$PSScriptRoot/../examples/Site-Client.json"
$device = $site.Devices.CL01
$root = [IO.Directory]::CreateDirectory([IO.Path]::Combine([IO.Path]::GetTempPath(),[guid]::NewGuid().ToString('N')))
try {
    $packageDir = [IO.Directory]::CreateDirectory("$($root.FullName)/Client").FullName
    # Inert fixtures with real manifest hashes. No Microsoft media needed.
    $files = @(foreach ($name in Get-HpcClientPackageFiles) {
        $path = "$packageDir/$name"
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
        if ($name -eq 'Client.json') { Write-HpcOnce $path $profile }
        else { [IO.File]::WriteAllText($path,'# test only') }
        @{Path=$name; Hash=(Get-HpcDigest $path)}
    })
    $manifestPath = "$packageDir/Manifest.json"
    $releasePath = "$($root.FullName)/Release.json"
    $manifest = @{ Id='9'*32; Kind='Client'; Operations=''; Files=$files }
    function Write-TestRelease {
        if ([IO.File]::Exists($manifestPath)) { [IO.File]::Delete($manifestPath) }
        if ([IO.File]::Exists($releasePath)) { [IO.File]::Delete($releasePath) }
        Write-HpcOnce $manifestPath $manifest
        Write-HpcOnce $releasePath @{
            Id=$manifest.Id; Cluster=$profile.Name; Build='6.3.8364.0'
            Client=@{Revision=(Get-HpcDigest $manifestPath)}
        }
        Get-HpcDigest $releasePath
    }

    $hash = Write-TestRelease
    function Connect-HpcSite { throw 'No site calls in preview.' }
    $preview = @{SourceRoot=$root.FullName; ReleaseSha256=$hash; Site=$site; CheckOnly=$true}
    $check = Publish-HpcClient @preview
    Assert-Case ($check.Node -eq 'CL01' -and $check.Revision -ceq (Get-HpcDigest $manifestPath)) 'offline check'
    Reject { Read-HpcClientPublication $root.FullName ('f'*64) } 'hash'
    Reject { Publish-HpcClient -Site $site -Journal 'bogus' -SourceRoot $root.FullName -ReleaseSha256 $hash } 'UNC'
    $site.Devices | Add-Member CN01 $device
    Reject { Publish-HpcClient @preview } 'exactly the approved client'
    $site.Devices.PSObject.Properties.Remove('CN01')
    $prior = $site.DistributionPoint
    $site.DistributionPoint = 'CL01.hpc.test'
    Reject { Publish-HpcClient @preview } 'separate'
    $site.DistributionPoint = $prior
    $manifest.Operations = '5'*64
    Reject { Read-HpcClientPublication $root.FullName (Write-TestRelease) } 'dependencies'
    $manifest.Operations = ''
    [IO.File]::WriteAllText("$packageDir/Worker.ps1",'# disallowed')
    $manifest.Files = $files + @(@{Path='Worker.ps1';Hash=(Get-HpcDigest "$packageDir/Worker.ps1")})
    Reject { Read-HpcClientPublication $root.FullName (Write-TestRelease) } 'file list'
    $manifest.Files = $files
    Reject { Read-HpcClientPublication $root.FullName (Write-TestRelease) } 'Unexpected file'
    [IO.File]::Delete("$packageDir/Worker.ps1")
    $hash = Write-TestRelease
    $sourceStub = Read-HpcClientPublication $root.FullName $hash
    [IO.File]::AppendAllText("$packageDir/Invoke-Client.ps1",'# altered')
    Reject { Read-HpcClientPublication $root.FullName $hash } 'Modified'
    [IO.File]::WriteAllText("$packageDir/Invoke-Client.ps1",'# test only')

    $packageId = $site.SiteCode + '30001'
    $sequenceId = $site.SiteCode + '40001'
    $steps = @(Get-HpcClientSequenceSteps ([pscustomobject]@{
        Id=$packageId; Revision=$sourceStub.Release.Client.Revision
    }))
    Assert-HpcSequenceSteps $site $steps
    Reject { Assert-HpcSequenceSteps $site @($steps[0]) } 'order'
    Reject { Assert-HpcSequenceSteps $site @($steps[2]) } 'order'
    $mixed = $steps[1].PSObject.Copy()
    $mixed.Kind = 'Reboot'
    Reject { Assert-HpcSequenceSteps $site @($steps[0],$mixed,$steps[2]) } 'order'
    $mixed = $steps[2].PSObject.Copy()
    $mixed.PackageId = $sequenceId
    Reject { Assert-HpcSequenceSteps $site @($steps[0],$steps[1],$mixed) } 'do not match'
    $mixed = $steps[2].PSObject.Copy()
    $mixed.Arguments = "-Revision $('a'*64) -Phase Verify"
    Reject { Assert-HpcSequenceSteps $site @($steps[0],$steps[1],$mixed) } 'do not match'
    $mixed.Arguments += ' -Password dummy'
    Reject { Assert-HpcSequenceSteps $site @($steps[0],$steps[1],$mixed) } 'arguments'
    $mixed.ScriptName = 'Invoke-Step.ps1'
    $mixed.Arguments = "-Revision $('a'*64) -OperationId $('f'*32) -Phase Verify"
    Reject { Assert-HpcSequenceSteps $site @($steps[0],$steps[1],$mixed) } 'order'

    # Keep the actual sequence generator and publication logic. Simulate
    # the site drive, CM responses and UNC manifest read only.
    $script:assigned = 0
    $script:packages = 0
    $script:distributed = 0
    $script:sequences = 0
    $script:sent = $null
    $script:ts = $null
    $script:cmPackage = $null
    $script:deployment = $site.SiteCode + '50001'
    $script:simulateInterruption = $true
    $script:badCondition = $true
    $share = '\\source.hpc.test\Packages$\Client-09'
    function Read-HpcClientPublication($SourceRoot,$ReleaseSha256) {
        if ($SourceRoot -cne $share -or $ReleaseSha256 -cne $hash) { throw 'Wrong source.' }
        $sourceStub
    }
    function Assert-HpcSourceRevision($Path,$Revision) {
        if ($Path -cne "$share\Client" -or $Revision -cne $sourceStub.Release.Client.Revision) { throw 'Wrong manifest.' }
    }
    function Assert-HpcPublishJournal {}
    function Connect-HpcSite {}
    function Push-Location {}
    function Pop-Location {}
    function Assert-HpcSiteDrive {}
    function Assert-HpcTarget($Site,$Node) {
        if ($Node -cne 'CL01') { throw 'Unexpected target.' }
    }
    function Get-CMPackage($Id,$Name) { $script:cmPackage }
    function New-CMPackage($Name,$Description,$Path) {
        $script:packages++
        $script:cmPackage = [pscustomobject]@{
            PackageID=$packageId; Description=$Description; PkgSourcePath=$Path; SourceVersion=1
        }
        $script:cmPackage
    }
    function Start-CMContentDistribution($PackageId,$DistributionPointName) {
        if ($PackageId -ne $script:cmPackage.PackageID -or $DistributionPointName -ne $site.DistributionPoint) {
            throw 'Unexpected DP.'
        }
        $script:distributed++
    }
    function Get-HpcSiteRow($Site,$Class,$Filter,$Property) {
        switch ($Class) {
            SMS_PackageStatusDistPointsSummarizer {
                [pscustomobject]@{
                    SiteCode=$Site.SiteCode; ServerNALPath="\\$($Site.DistributionPoint)\"
                    State=0; SourceVersion=$script:cmPackage.SourceVersion
                }
            }
            SMS_Advertisement {
                if ($script:assigned) {
                    [pscustomobject]@{PackageID=$sequenceId; CollectionID=$device.CollectionId; AdvertisementID=$script:deployment}
                }
            }
            SMS_ClassicDeploymentAssetDetails {
                if ($script:simulateInterruption) { throw 'Simulated monitor interruption.' }
                [pscustomobject]@{
                    DeploymentID=$script:deployment; PackageID=$sequenceId; CollectionID=$device.CollectionId
                    DeviceName='CL01'; DeviceID=$device.ResourceId; StatusType=1
                }
            }
            default { throw 'Unexpected site query.' }
        }
    }
    function Get-CMTaskSequence($Name,$TaskSequencePackageId) { $script:ts }
    function New-CMTaskSequence($Name,$Description,[switch]$CustomTaskSequence) {
        $script:sequences++
        $script:ts = [pscustomobject]@{PackageID=$sequenceId; Description=$Description}
        $script:ts
    }
    function New-CMTSStepConditionVariable($ConditionVariableName,$OperatorType,$ConditionVariableValue) {
        if (!$script:badCondition) { [pscustomobject]$PSBoundParameters }
    }
    function New-CMTSStepReboot($Name,$RunAfterRestart,$Condition) { [pscustomobject]$PSBoundParameters }
    function New-CMTSStepRunPowerShellScript($Name,$PackageId,$ScriptName,$Parameter,$ExecutionPolicy,$TimeoutMins,$SuccessCode) {
        [pscustomobject]$PSBoundParameters
    }
    function Add-CMTaskSequenceStep($InputObject,$Step) { $script:actions = $Step }
    function New-CMTaskSequenceDeployment($CollectionId,$RerunBehavior,$InputObject,$DeployPurpose) {
        if ($CollectionId -ne $device.CollectionId -or $InputObject.PackageID -ne $sequenceId -or
            $RerunBehavior -ne 'NeverRerunDeployedProgram' -or $DeployPurpose -ne 'Required') {
            throw 'Wrong deployment.'
        }
        $script:assigned++
    }
    Reject { New-HpcSequence $site 'Missing condition' $steps } 'reboot condition'
    $script:badCondition = $false
    $journal = "$($root.FullName)/publication.json"
    $deploy = @{Site=$site; SourceRoot=$share; ReleaseSha256=$hash; Journal=$journal}
    Reject { Publish-HpcClient @deploy -Resume } 'Missing or invalid JSON'
    Reject { Publish-HpcClient @deploy } 'monitor interruption'
    Assert-Case (![IO.File]::Exists($journal) -and [IO.File]::Exists("$journal.assignment.json")) 'assignment persisted'
    Assert-Case ($script:actions.Count -eq 3) 'native action count'
    $restart = $script:actions[1]
    Assert-Case ($restart.RunAfterRestart -eq 'HardDisk' -and $restart.Condition.ConditionVariableName -ceq 'HpcClientReboot' -and
        $restart.Condition.OperatorType -ceq 'Equals' -and $restart.Condition.ConditionVariableValue -ceq 'Yes') 'conditional restart'
    foreach ($index in 0,2) {
        $action = $script:actions[$index]
        Assert-Case ($action.ScriptName -ceq 'Invoke-Client.ps1' -and $action.PackageId -ceq $packageId -and
            $action.Parameter -ceq $steps[$index].Arguments -and $action.ExecutionPolicy -ceq 'AllSigned' -and
            ($action.SuccessCode -join ',') -ceq '0' -and !$action.PSObject.Properties['Condition']) 'unconditional signed phase'
    }
    Reject { Publish-HpcClient @deploy } 'Previous client deployment'
    $device.ResourceId++
    Reject { Publish-HpcClient @deploy -Resume } 'binding changed'
    $device.ResourceId--
    $script:cmPackage.SourceVersion++
    Reject { Publish-HpcClient @deploy -Resume } 'version changed'
    $script:cmPackage.SourceVersion--
    $script:deployment = $site.SiteCode + '50002'
    Reject { Publish-HpcClient @deploy -Resume } 'deployment changed'
    $script:deployment = $site.SiteCode + '50001'
    $script:simulateInterruption = $false
    $result = Publish-HpcClient @deploy -Resume
    Assert-Case ($result.SiteSuccess -and $result.Node -ceq 'CL01' -and $result.PackageId -ceq $packageId -and
        $result.SequenceId -ceq $sequenceId -and $result.DeploymentId -ceq $script:deployment) 'site result'
    Assert-Case ($script:packages -eq 1 -and $script:distributed -eq 1 -and $script:sequences -eq 1 -and
        $script:assigned -eq 1) 'exactly one client package, DP distribution, sequence and assignment'
    Reject { Publish-HpcClient @deploy -Resume } 'already completed'
    $accepted=Publish-HpcClient @deploy -Resume -VerifyExisting
    Assert-Case ($accepted.SiteSuccess -and $script:assigned -eq 1) 'read-only replay'
    $device.ResourceId++
    Reject { Publish-HpcClient @deploy -Resume -VerifyExisting } 'binding changed'
    $device.ResourceId--
    $copy=Read-HpcJson $journal
    $copy.DeploymentId=$site.SiteCode+'50003'
    $copy | ConvertTo-Json | Set-Content -LiteralPath $journal
    Reject { Publish-HpcClient @deploy -Resume -VerifyExisting } 'binding changed'
    'PASS client-only publication, release allowlist, native 3010 gate, mandatory Verify, single-assignment recovery and DP drift.'
} finally { $root.Delete($true) }
