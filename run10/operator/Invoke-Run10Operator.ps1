#requires -Version 7.4
# Trusted WSL terminal only. Do not copy this process or its credentials into the agent workspace.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Preflight','Start','Status','Retry','Wait','Stop','Emergency','Cleanup',IgnoreCase=$false)]
    [string]$Action,
    [string]$SubscriptionId,[string]$TenantId,[string]$Directory,[string]$Storage,[string]$Container,
    [string]$ManifestSha256,[string]$SourceManifest,[string]$Commit,[string]$ConfirmTicket,[string]$ConfirmLab,[string]$Reason,
    [switch]$AcceptLicenseTerms,[switch]$ConfirmCompatibility,[switch]$ConfirmSupervision
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$true
if (!$IsLinux -or $env:HPC_MCM_PROFILE) { throw 'Operator WSL outside the sandbox required.' }
$repo=[IO.Path]::GetFullPath("$PSScriptRoot/../..")
. "$repo/mcm/agent/sandbox/Sandbox.ps1"
. "$PSScriptRoot/Media.ps1"
. "$repo/mcm/infra/Lease.ps1"
. "$PSScriptRoot/Supervisor.ps1"
$paths=Get-McmSandboxPaths
Assert-OperatorPrivate $paths.Operator
$journal="$($paths.Operator)/launch.json"
$blocked="$($paths.Operator)/blocked.json"
$access="$repo/mcm/agent/access/Initialize-McmAccess.ps1"
function Get-LaunchDigest {
    $values=foreach ($rel in 'mcm/agent/sandbox/Mcm.files.json','run10/Run10Fixtures.psm1',
        'run10/operator/Media.ps1','run10/operator/Invoke-Run10Operator.ps1','run10/operator/Supervisor.ps1',
        'mcm/infra/New-McmLease.ps1','mcm/infra/Remove-Run10Lab.ps1','mcm/infra/Lease.ps1',
        'run10/Register-Run10Integration.ps1','run10/Watch-Run10Evidence.ps1','run10/Confirm-Run10Evidence.ps1',
        'agent/access/Access.Arm.ps1','agent/access/Access.Model.ps1','agent/access/Access.Lifecycle.ps1',
        'agent/access/VS50.Watchdog.ps1','mcm/agent/sandbox/Update-McmPins.ps1','mcm/infra/Test-McmCapacity.ps1',
        'mcm/agent/Register-McmMedia.ps1','mcm/agent/access/Initialize-McmAccess.ps1',
        'mcm/agent/access/Directory.ps1','mcm/agent/access/Guard.ps1','mcm/agent/access/Lifecycle.ps1') {
        (Get-FileHash -LiteralPath (Get-OperatorPath "$repo/$rel")).Hash
    }
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::ASCII.GetBytes(($values -join '/'))))
}
function Save-Launch { Write-LocalHpcFile $journal ($plan | ConvertTo-Json -Compress -Depth 6) }
$lock=$null
$started=$false
try {
    if ($Action -cin 'Preflight','Start','Emergency','Cleanup') {
        if (![IO.Directory]::Exists("$($paths.Operator)/supervisor")) { New-OperatorDirectory "$($paths.Operator)/supervisor" }
        $lock=Enter-LocalHpcLock "$($paths.Operator)/supervisor"
    }
    if ($Action -ceq 'Preflight') {
        if (!$AcceptLicenseTerms -or !$ConfirmCompatibility -or !$ConfirmSupervision -or
            $SubscriptionId -cne ([guid]$SubscriptionId).ToString() -or $TenantId -cne ([guid]$TenantId).ToString() -or
            $Storage -cnotmatch '^[a-z0-9]{3,24}\z' -or $Container -cnotmatch '^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]\z' -or
            $Commit -cnotmatch '^[a-f0-9]{40}\z' -or $ManifestSha256 -notmatch '^[a-f0-9]{64}\z') {
            throw 'Confirm license terms, tested compatibility, supervision and the reviewed source inputs.'
        }
        if ((Test-Path $paths.Control) -or (Test-Path $paths.Media) -or (Test-Path $paths.Manifest) -or
            ((Test-Path $journal) -and (Read-OperatorJson $journal).Stage -ne 'Ready')) { throw 'Reconcile previous run first.' }
        if ($SourceManifest) {
            $manifest=Read-OperatorJson (Get-OperatorPath $SourceManifest -OutsideGit)
            if ($manifest.commit -cne $Commit -or !$manifest.pull_request -or !$manifest.archives['hpc-azure.zip']) {
                throw 'Wrong Run 10 release manifest.'
            }
            $zip=[IO.Compression.ZipFile]::OpenRead((Get-OperatorPath (Join-Path (Split-Path $SourceManifest) 'hpc-azure.zip')))
            try {
                if ($zip.Entries.Count -ne $manifest.archives['hpc-azure.zip']) { throw 'Incomplete release.' }
                foreach ($entry in $zip.Entries) {
                    if ($entry.FullName -cnotmatch '^[A-Za-z0-9._/-]+\z' -or $entry.FullName.StartsWith('/') -or
                        $entry.FullName.Split('/') -contains '..') { throw 'Invalid release entry.' }
                    $inputStream=$entry.Open()
                    try { $expected=(Get-FileHash -InputStream $inputStream).Hash } finally { $inputStream.Dispose() }
                    if ((Get-FileHash -LiteralPath (Get-OperatorPath "$repo/$($entry.FullName)")).Hash -cne $expected) {
                        throw 'Working files differ from reviewed ZIP.'
                    }
                }
            } finally { $zip.Dispose() }
        } elseif ((git -C $repo rev-parse HEAD) -cne $Commit -or (git -C $repo status --porcelain)) {
            throw 'Use an unmodified checkout of the reviewed commit.'
        }
        Connect-BootstrapAccount @{subscriptionId=$SubscriptionId;tenantId=$TenantId}
        & "$repo/mcm/agent/sandbox/Update-McmPins.ps1" -Check
        Assert-McmSource $paths.Source
        $tools=Read-OperatorJson $paths.ToolConfig
        $config=Get-OperatorPath "$($tools.workspace)/.codex/config.toml"
        if (![IO.File]::ReadAllText($config).Contains('default_permissions = "hpc-mcm"') -or
            $tools.pinDigest -ine (Get-FileHash "$repo/mcm/agent/sandbox/Mcm.files.json").Hash) { throw 'Profile or source drift.' }
        if ((Get-Item -LiteralPath $paths.Work).PSDrive.Free -lt 4GB) { throw 'Insufficient WSL space.' }
        $plan=@{Ticket=[guid]::NewGuid().ToString('N');Commit=$Commit;SubscriptionId=$SubscriptionId;TenantId=$TenantId
            Workspace=$tools.workspace;ConfigHash=(Get-FileHash -LiteralPath $config).Hash
            Storage=$Storage;Container=$Container;Directory=Get-OperatorPath $Directory -OutsideGit
            ManifestSha256=$ManifestSha256;Codex=(Get-Command codex -CommandType Application)[0].Source
            Engine="$PSHOME/pwsh";Release=Get-LaunchDigest;Stage='Ready';License=$true;Compatibility=$true;Supervised=$true}
        foreach ($test in 'Probe','TestProviders') {
            $limit=[datetimeoffset]::UtcNow.AddMinutes(20).ToUnixTimeSeconds()
            if ((Invoke-Run10Sandbox $plan $paths $test $limit '') -ne 0) { throw "Sandbox check failed at $test." }
        }
        $null=Get-Run10Sources $plan.Directory $ManifestSha256
        Assert-Run10Storage $plan
        $preview=& "$repo/mcm/infra/New-McmLease.ps1" -SubscriptionId $SubscriptionId -TenantId $TenantId -Run10 -WhatIf
        if (!$preview.Preview -or $preview.ImageVersion -cnotmatch '^\d+\.\d+\.\d+\z') { throw 'No pinned image.' }
        $plan.ImageVersion=$preview.ImageVersion
        $plan.LeaseId=$preview.LeaseId
        Save-Launch
        [pscustomobject]@{Stage='Ready';Ticket=$plan.Ticket;Image=$plan.ImageVersion;Commit=$Commit;Region='swedencentral'}
        return
    }
    Assert-OperatorPrivate $journal
    $plan=Read-OperatorJson $journal
    $account=@{SubscriptionId=$plan.SubscriptionId;TenantId=$plan.TenantId}
    if ($Action -eq 'Status') {
        $plan|Select-Object Stage,Commit,ImageVersion,LabId,ExpiresUtc
        if (Test-Path $blocked) { Read-OperatorJson $blocked }
        return
    }
    if ($Action -in 'Retry','Wait','Stop') {
        $request=Read-OperatorJson $blocked
        if ($ConfirmLab -cne $plan.LabId -or $request.Lab -cne $ConfirmLab -or $request.Run -cne $plan.RunId -or
            $request.Until -le [datetimeoffset]::UtcNow.ToUnixTimeSeconds() -or
            ($Action -eq 'Wait' -and [string]::IsNullOrWhiteSpace($Reason))) { throw 'Invalid decision or missing justification.' }
        Write-LocalHpcFile "$($paths.Operator)/decision.json" (@{Run=$request.Run;Nonce=$request.Nonce;Action=$Action
            Reason=$Reason}|ConvertTo-Json -Compress)
        return
    }
    if ($Action -eq 'Start') {
        if ($plan.Stage -cne 'Ready' -or $ConfirmTicket -cne $plan.Ticket -or $plan.Ticket -cnotmatch '^[a-f0-9]{32}\z' -or
            $plan.Release -cne (Get-LaunchDigest) -or !$plan.License -or !$plan.Compatibility -or !$plan.Supervised) {
            throw 'Fresh preflight and explicit ticket required.'
        }
        Assert-McmSource $paths.Source
        & "$repo/mcm/agent/sandbox/Update-McmPins.ps1" -Check
        $limit=[datetimeoffset]::UtcNow.AddMinutes(10).ToUnixTimeSeconds()
        if ((Invoke-Run10Sandbox $plan $paths Probe $limit '') -ne 0) { throw 'Sandbox preflight failed.' }
        Connect-BootstrapAccount @{subscriptionId=$plan.SubscriptionId;tenantId=$plan.TenantId}
        $plan.Stage='Uploading'
        $plan.LabId="hpcmcm08-$($plan.LeaseId.Substring(0,8))"
        $started=$true
        Save-Launch
        Publish-Run10Sources $plan $paths
        $plan.MediaHash=(Get-FileHash -LiteralPath $paths.Media).Hash
        Save-Launch
        $lease=& "$repo/mcm/infra/New-McmLease.ps1" @account -Run10 -ImageVersion $plan.ImageVersion -LeaseId $plan.LeaseId
        $plan.LeaseId=$lease.LeaseId
        $plan.LabId=$lease.ResourceGroupName.Substring(3)
        $plan.ExpiresUtc=$lease.ExpiresUtc.ToUnixTimeSeconds()
        $plan.Stage='Preparing'
        Save-Launch
        $null=& "$repo/mcm/infra/Test-McmCapacity.ps1" @account -ResourceGroupName $lease.ResourceGroupName
        $null=& $access @account -LeaseId $plan.LeaseId -Run10 -Action Prepare
        $null=& $access @account -LeaseId $plan.LeaseId -Run10 -Action Audit -ConfirmLab $plan.LabId
        $m=Read-OperatorJson $paths.Manifest
        if ($m.labId -cne $plan.LabId -or $m.lease -cne $plan.LeaseId -or $m.expiresUnix -ne $plan.ExpiresUtc -or
            $m.imageVersion -cne $plan.ImageVersion) { throw 'Access binding changed.' }
        $plan.RunId=$m.runId
        $plan.Stage='Running'
        Save-Launch
        $pins=Get-McmPinSet "$repo/mcm/agent/sandbox/Mcm.files.json"
        & "$repo/run10/Register-Run10Integration.ps1" -ModuleSha256 $pins['run10/LabIntegration.ps1'] `
            -ConfirmLab $m.labId -RetireSelfSignedA -IsolatedFailureTests -DestroyOnExit
        $driver="$($paths.Operator)/Run10Fixtures.psm1"
        Write-LocalHpcFile $driver ([IO.File]::ReadAllText("$repo/run10/Run10Fixtures.psm1"))
        $hash=(Get-FileHash "$repo/run10/Run10Fixtures.psm1").Hash
        $observer=Start-Run10Child $plan.Engine @('-NoProfile','-NonInteractive','-File',"$repo/run10/Watch-Run10Evidence.ps1",
            '-FixtureModule',$driver,'-FixtureSha256',$hash,'-ConfirmLab',$m.labId)
        $complete=$false
        try {
            $limit=[datetimeoffset]::UtcNow.AddMinutes(5).ToUnixTimeSeconds()
            while (![IO.File]::Exists("$($paths.Handoff)/$($m.runId)-observer.json")) {
                if ($observer.HasExited -or [datetimeoffset]::UtcNow.ToUnixTimeSeconds() -gt $limit) { throw 'Observer unavailable.' }
                Start-Sleep -Seconds 1
            }
            if ((Invoke-Run10Sandbox $plan $paths Check $limit $m.labId) -ne 0) { throw 'Boundary check failed.' }
            Write-LocalHpcFile "$($paths.Handoff)/$($m.runId)-supervised.json" (@{Run=$m.runId}|ConvertTo-Json)
            $complete=Invoke-Run10Supervised $plan $paths $m $observer
        } finally {
            if (!$observer.HasExited) { $observer.Kill($true);$observer.WaitForExit() }
            $observer.Dispose()
            # Teardown has its own two-hour window even if the last acceptance
            # job finishes seconds before the end of the work window.
            $plan.Stage='Stopping'
            Save-Launch
            if ((Invoke-Run10Sandbox $plan $paths Destroy $m.expiresUtc $m.labId) -ne 0) {
                throw 'Agent teardown failed. Use Emergency in the operator terminal.'
            }
            $plan.Stage='Destroyed'
            Save-Launch
            Write-LocalHpcFile "$($paths.Operator)/destroyed-$($m.runId).json" (@{
                runId=$m.runId;empty=$true;utc=[datetime]::UtcNow
            }|ConvertTo-Json -Compress)
        }
        $archive="$($paths.Operator)/evidence-$($m.runId)"
        $through=@('10E','10D','10C','10B','10A'|Where-Object { [IO.File]::Exists("$archive/$_.json") })|Select-Object -First 1
        if ($through) {
            & "$repo/run10/Confirm-Run10Evidence.ps1" -Results "$archive/phases" -Archive $archive -RunId $m.runId -Through $through
        }
        $plan.AcceptedThrough=$through
        $plan.Complete=$complete -and $through -ceq '10E'
        Save-Launch
    } elseif ($plan.Stage -ceq 'Uploading' -and $Action -eq 'Cleanup' -and $ConfirmTicket -ceq $plan.Ticket) {
        Remove-Run10Sources $plan $paths
        Write-Warning 'Check the media handoff and any interrupted lease creation before another start.'
        return
    } elseif (!$ConfirmLab -or $ConfirmLab -cne $plan.LabId) { throw 'Confirm the exact lab ID.' }

    $scope=$account.Clone()
    $scope.LeaseId=$plan.LeaseId
    $scope.Run10=$true
    $scope.ConfirmLab=$plan.LabId
    $revokeFailure=$false
    if (Test-Path $paths.Control) {
        try {
            if ((Read-OperatorJson $paths.Control).phase -notin 'Revoked','Cleaned') { & $access @scope -Action Revoke }
        } catch {
            if ($Action -ne 'Emergency') { throw }
            $revokeFailure=$true
        }
    }
    if ($Action -eq 'Emergency') {
        & "$repo/mcm/infra/Remove-Run10Lab.ps1" @account -LeaseId $plan.LeaseId -ConfirmLab $plan.LabId -Confirm:$false
    }
    if ($revokeFailure) { throw 'Group removed. Identity revocation still needs attention.' }
    if (Test-Path $paths.Control) {
        if ((Read-OperatorJson $paths.Control).phase -ne 'Cleaned') { & $access @scope -Action Cleanup }
    } elseif ($Action -ne 'Emergency') { throw 'No access journal. Inspect the lab before emergency cleanup.' }
    Remove-Run10Sources $plan $paths
    $plan.Stage='Cleaned'
    Save-Launch
    if ($Action -ceq 'Start' -and !$plan.Complete) { throw 'Lab removed. Acceptance incomplete.' }
} catch {
    $failure=$_
    if ($started -and $plan.Stage -ne 'Cleaned') {
        Write-Warning "Run 10 interrupted in $($plan.Stage). Inspect $($plan.LabId). No automatic deletion timer."
        # Never destroy a populated group from the operator error handler.
        # Cleanup checks for an empty, lease-bound group. A lost response before
        # the identity was created must be reconciled via the recorded lab ID.
        if ($plan.Stage -in 'Uploading','Preparing','Destroyed' -or
            ($plan.Stage -eq 'Running' -and !(Test-Path "$($paths.Work)/infra/terraform.tfstate"))) {
            try {
                if (Test-Path $paths.Control) {
                    $scope=$account.Clone()
                    $scope.LeaseId=$plan.LeaseId
                    $scope.Run10=$true
                    $scope.ConfirmLab=$plan.LabId
                    if ((Read-OperatorJson $paths.Control).phase -notin 'Revoked','Cleaned') { & $access @scope -Action Revoke }
                    if ((Read-OperatorJson $paths.Control).phase -ne 'Cleaned') { & $access @scope -Action Cleanup }
                } else {
                    if ($plan['MediaHash'] -and (Test-Path $paths.Media) -and
                        (Get-FileHash -LiteralPath (Get-OperatorPath $paths.Media)).Hash -ceq $plan.MediaHash) {
                        [IO.File]::Delete($paths.Media)
                    }
                    if ($plan.Stage -ceq 'Preparing') {
                        $labPath="/subscriptions/$($plan.SubscriptionId)/resourceGroups/rg-$($plan.LabId)"
                        $context=Get-McmLease $plan.SubscriptionId $plan.TenantId $plan.LeaseId $plan.ExpiresUtc $null -Run10 -Cleanup -ImageVersion $plan.ImageVersion
                        Assert-McmGroup (Invoke-AdminArm GET $labPath '2022-09-01') $context $labPath
                        $items=Invoke-AdminArm GET "$labPath/resources" '2021-04-01'
                        if ($items['nextLink'] -or $items.value -isnot [array] -or $items.value.Count) { throw 'Group not empty.' }
                        Remove-AdminObject $labPath '2022-09-01'
                    }
                }
                Remove-Run10Sources $plan $paths
            } catch { Write-Warning 'Cleanup not confirmed. Inspect status and use the manual emergency procedure.' }
        }
    }
    throw $failure
} finally { if ($lock) { $lock.Dispose() } }
