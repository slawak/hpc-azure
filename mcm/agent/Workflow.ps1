# WSL phase journal. A guest or CM-ledger checkpoint is authoritative for
# changes on the machines. No secrets or reusable Azure tokens in this file.
. "$PSScriptRoot/../../src/Azure.ps1"
. "$PSScriptRoot/../common/Plan.ps1"
. "$PSScriptRoot/AccessMode.ps1"
. "$PSScriptRoot/Media.ps1"
. "$PSScriptRoot/Remote.ps1"
. "$PSScriptRoot/rollout/Client.ps1"

function Save-McmProgress($Context) {
    Write-LocalHpcFile $Context.Record ($Context.State | ConvertTo-Json -Compress -Depth 10)
}

function New-McmRunContext($Paths,$Manifest) {
    Assert-McmMedia $Paths (Get-McmMediaDeadline $Manifest)
    $tf=Get-Content -Raw -LiteralPath $Paths.Inventory | ConvertFrom-Json
    $lab=$tf.lab.value
    Assert-McmInventory $lab
    if ($lab.subscription_id -ne $Manifest.subscriptionId -or $lab.lab_id -cne $Manifest.labId -or
        $tf.credentials.sensitive -ne $true) { throw 'Incorrect lab or inventory.' }
    $context=@{
        Paths=$Paths; Manifest=$Manifest; Lab=$lab; Credentials=$tf.credentials.value
        Media=(Get-Content -Raw -LiteralPath $Paths.Media | ConvertFrom-Json -AsHashtable)
        Record=Join-Path $Paths.Work 'workflow.json'
    }
    $binding=Get-McmDomainBinding $lab $Manifest.runId
    if (Test-Path -LiteralPath $context.Record) {
        Assert-OperatorPrivate $context.Record
        $state=Get-Content -Raw -LiteralPath $context.Record | ConvertFrom-Json -AsHashtable
        $package=New-McmAgentPackage $context $state['CmSignature']
        if ($package.Revision -eq 'pending' -and ($state.Index -or 'CM01/Bootstrap' -in $state.Done)) {
            throw 'Missing CM01 signature checkpoint.'
        }
        if ($state.Binding -cne $binding -or $state.Revision -cne $package.Revision -or
            $state.MediaSha256 -cne $Manifest.mediaSha256 -or $state.Index -lt 0 -or
            $state.Index -gt $package.Plan.Steps.Count) { throw 'New lease, VM set, media or plan. No replay.' }
        $context.State=$state
    } else {
        $package=New-McmAgentPackage $context
        $context.State=@{Binding=$binding;Revision=$package.Revision;MediaSha256=$Manifest.mediaSha256
            Done=@();Index=0;Transport=@{};SqlOpen=$false;Site=@{};Boot=@{}}
        Save-McmProgress $context
    }
    $context.Package=$package
    $context
}

function Complete-McmCheckpoint($Context,$Name) {
    if ($Name -in $Context.State.Done) { throw 'Duplicate checkpoint.' }
    $Context.State.Done+=@($Name)
    Save-McmProgress $Context
}

function Assert-McmOk($Result) {
    if ($null -eq $Result -or $Result -is [array] -or $Result.ready -isnot [bool] -or !$Result.ready) {
        throw 'Missing positive acknowledgement.'
    }
}

function Initialize-McmDirectory($Context) {
    $paths=$Context.Paths
    if (!(Test-Path -LiteralPath $paths.Runtime)) { New-OperatorDirectory $paths.Runtime }
    & "$PSScriptRoot/../Initialize-McmDomain.ps1" -InventoryPath $paths.Inventory -RuntimePath $paths.Runtime `
        -RunId $Context.Manifest.runId -ConfirmLab $Context.Manifest.labId -Run10Deadline $Context.State['Run10Deadline']
}

function Invoke-McmBootstrap($Context,$Node) {
    $run10=[bool]$Context.State['Run10Deadline']
    $payload=@{Files=Get-McmSupportFiles $Node -Run10:$run10}
    if ($run10) { $payload.Run10=$true }
    $answer=Invoke-McmRemote $Context $Node Bootstrap $payload
    Assert-McmOk $answer
    if ($Node -in 'CM01','SQL01' -or ($run10 -and $Node -in 'CL01','HN01','OPS01','CA01')) {
        $expected=$null
        if ($Node -ceq 'CA01') {
            # Isolated workgroup VM: the VM-ID-bound bootstrap is the initial pin.
            if ($Context.State.Transport[$Node]) { $expected=$Context.State.Transport[$Node].Pin }
        } else {
            $domain=Get-Content -Raw -LiteralPath "$($Context.Paths.Runtime)/state.json" | ConvertFrom-Json -AsHashtable
            $expected=$domain.recipients["$Node/Transport"]
            if (!$expected) { throw 'Missing domain CMS recipient.' }
        }
        $cert=[Security.Cryptography.X509Certificates.X509Certificate2]::new([Convert]::FromBase64String($answer.der))
        try {
            if ($cert.HasPrivateKey -or ($expected -and $cert.Thumbprint -cne $expected) -or
                $answer.der -cne [Convert]::ToBase64String($cert.RawData) -or
                $cert.Subject -cne "CN=Transport-$($Context.Lab.lab_id)-$Node") { throw 'Changed CMS recipient.' }
            $Context.State.Transport[$Node]=@{Der=$answer.der;Pin=$cert.Thumbprint}
        } finally { $cert.Dispose() }
    }
}

function Invoke-McmSiteStep($Context,$Node,$Action,$Payload) {
    $key="$Node/$Action"
    for ($i=0;$i -lt 4;$i++) {
        if ($Context.State.Boot[$key]) {
            $boot=$Context.State.Boot[$key]
            if (!$boot.Sent) {
                # Write intent before POST. Never restart a second time on a lost response.
                $boot.Sent=$true
                Save-McmProgress $Context
                & {
                    function Get-LabVmUri($Lab,$Node) { Get-McmMemberUri $Context $Node }
                    Restart-LabVM $Context $Node
                }
            }
            $check=Invoke-McmRemote $Context $Node Boot
            if ([long]$check.boot -le [long]$boot.Before) { throw 'Restart unconfirmed. Reconcile before resuming.' }
            $Context.State.Boot.Remove($key)
            Save-McmProgress $Context
        }
        $answer=Invoke-McmRemote $Context $Node $Action $Payload
        if ($answer.reboot -isnot [bool]) { throw 'Ambiguous installer result.' }
        if (!$answer.reboot) { Assert-McmOk $answer; return $answer }
        if ($answer.ready -or $Action -notin 'Sql','Prerequisites','Site','Client' -or
            [string]$answer.boot -notmatch '^\d{15,20}\z' -or $i -eq 3) { throw 'Unexpected restart request.' }
        $Context.State.Boot[$key]=@{Before=$answer.boot;Sent=$false}
        Save-McmProgress $Context
    }
}

function Get-McmSiteSchedule {
    param([switch]$Run10)
    if ($Run10) { 'CL01/Bootstrap','OPS01/Bootstrap','CA01/Bootstrap' }
    foreach ($hostName in 'CM01','SQL01','HN01','CN01','CN02') { "$hostName/Bootstrap" }
    'CM01/Media/Sql','SQL01/Media/Sql','SQL01/Media/SqlModule','CM01/Media/Prerequisites'
    'SQL01/Sql','CM01/Sql','SQL01/SqlTls','HN01/PinSqlTls'
    # ConfigMgr 2509 setupdl.exe requires ODBC 18 even in /NOUI mode.
    'CM01/Prerequisites','CM01/Media/Site','CM01/Site','CM01/Boundary'
    'SQL01/Client','HN01/Client','CN01/Client','CN02/Client'
    if ($Run10) { 'CL01/Client','OPS01/Client','CM01/Validate'; return }
    'CM01/Validate'
    'CM01/Shares','CM01/Package'
}

function Initialize-McmAgentSite($Context) {
    $media=$Context.Media
    $site=$Context.State.Site
    $online=$media.Schema -eq 2 -or ($media.Schema -eq 3 -and $media.VmEvaluation)
    if ($online -and !$site['Trees']) { $site.Trees=@{} }
    $run10=[bool]$Context.State['Run10Deadline']
    foreach ($key in Get-McmSiteSchedule -Run10:$run10) {
        if ($key -in $Context.State.Done) { continue }
        $node,$action,$name=$key.Split('/')
        Write-Host "H08 $key"
        switch ($action) {
            Bootstrap {
                if ("Support/$node" -notin $Context.State.Done) {
                    Invoke-McmBootstrap $Context $node
                    Complete-McmCheckpoint $Context "Support/$node"
                }
                if ($run10) { break } # No Run 08 package or publisher.
                if ($online -and !$Context.State['CmSignature']) {
                    if ($node -ne 'CM01') { throw 'Missing CM01 signing receipt.' }
                    $signed=Invoke-McmRemote $Context CM01 SignPackage @{Files=$Context.Package.Files}
                    Assert-McmOk $signed
                    $receipt=@{PublicDer=$signed.PublicDer;Signer=$signed.Signer;Digests=$signed.Digests}
                    $Context.Package=New-McmAgentPackage $Context $receipt
                    $Context.State.CmSignature=$receipt
                    $Context.State.Revision=$Context.Package.Revision
                    Save-McmProgress $Context
                    Write-Host 'CM01 signed the HPC package scripts and removed the temporary signing key.'
                }
                if (!$media.AllowUnsignedLabScripts) {
                    $signer=if ($online) { $Context.State.CmSignature } else { $media.Bundle }
                    $answer=Invoke-McmRemote $Context $node Publisher @{
                        PublicDer=$signer.PublicDer;Signer=$signer.Signer;TrustLabSigner=$media.TrustLabSigner
                    }
                    Assert-McmOk $answer
                    if ($answer.signer -cne $signer.Signer) { throw 'Unexpected publisher.' }
                }
            }
            Media {
                if ($online) {
                    $answer=Invoke-McmRemote $Context $node Acquire @{Name=$name}
                    Assert-McmOk $answer
                    if ($answer.Name -cne $name -or $answer.Tree -notmatch '^[a-f0-9]{64}$' -or
                        ($site.Trees[$name] -and $site.Trees[$name] -cne $answer.Tree)) {
                        throw 'Unexpected media receipt or mismatched SQL sources.'
                    }
                    $site.Trees[$name]=$answer.Tree
                } else {
                    $blob=$media.Blobs[$name]
                    # Remote.ps1 encrypts this payload before it can enter an ARM request.
                    $payload=[ordered]@{RunId=$Context.Manifest.runId;Node=$node;Name=$name
                        Uri=$blob.Uri;Sha256=$blob.Sha256;TreeSha256=$blob.TreeSha256}
                    Assert-McmOk (Invoke-McmRemote $Context $node Media $payload)
                }
            }
            Shares {
                $answer=Invoke-McmRemote $Context CM01 Shares
                if ($answer.ok -ne $true -or $answer.RunId -cne $Context.Manifest.runId) { throw 'Share initialization failed.' }
            }
            Package {
                $pkg=$Context.Package
                $thumb=''
                if ($pkg.Plan.Signed) {
                    $signer=if ($online) { $Context.State.CmSignature } else { $media.Bundle }
                    $cert=[Security.Cryptography.X509Certificates.X509Certificate2]::new([Convert]::FromBase64String($signer.PublicDer))
                    try { $thumb=$cert.Thumbprint } finally { $cert.Dispose() }
                }
                $answer=Invoke-McmRemote $Context CM01 Package @{
                    Files=$pkg.Files;Revision=$pkg.Revision;Signed=$pkg.Plan.Signed;Thumbprint=$thumb;LocalSigner=$online
                }
                Assert-McmOk $answer
                if ($answer.Revision -cne $pkg.Revision) { throw 'Unexpected package revision.' }
            }
            default {
                $payload=@{}
                if ($action -in 'Sql','Prerequisites','Site') {
                    $payload=@{AcceptLicenseTerms=$true}
                    $payload.MediaSha256=if ($online) { $site.Trees[$action] } else { $media.Blobs[$action].TreeSha256 }
                    if ($key -eq 'SQL01/Sql') {
                        $payload.ModuleSha256=if ($online) { $site.Trees.SqlModule } else { $media.Blobs.SqlModule.TreeSha256 }
                    }
                } elseif ($action -eq 'PinSqlTls') { $payload=$site.SqlPin }
                elseif ($action -eq 'Client') { $payload=@{AcceptLicenseTerms=$true;MediaSha256=$site.ClientHash} }
                if ($run10 -and $action -in 'Client','Boundary','Validate') { $payload.Run10=$true }
                $answer=Invoke-McmSiteStep $Context $node $action $payload
                switch ($action) {
                    SqlTls {
                        if ((Get-McmDigest ([Convert]::FromBase64String($answer.certificate))) -ne $answer.sha256) { throw 'Invalid SQL pin.' }
                        $site.SqlPin=@{certificate=$answer.certificate;sha256=$answer.sha256}
                    }
                    Boundary {
                        if ($answer.clientHash -notmatch '^[a-f0-9]{64}\z') { throw 'Missing client hash.' }
                        $site.ClientHash=$answer.clientHash
                    }
                    Validate {
                        $site.Ids=@{}
                        $targets=@('SQL01','HN01','CN01','CN02')
                        if ($run10) { $targets+=@('CL01','OPS01') }
                        foreach ($target in $targets) { $site.Ids[$target]=[int]$answer.resourceIds.$target }
                        if (@($site.Ids.Values | Sort-Object -Unique).Count -ne $targets.Count -or
                            @($site.Ids.Values | Where-Object { $_ -le 0 }).Count) { throw 'Invalid client identities.' }
                    }
                }
            }
        }
        Complete-McmCheckpoint $Context $key
    }
}

function Publish-McmAuthority($Context,$Phase) {
    $options=@{
        InventoryPath=$Context.Paths.Inventory;RuntimePath=$Context.Paths.Runtime
        RunId=$Context.Manifest.runId;Phase=$Phase
    }
    if ($Phase -eq 'Issue') {
        if ($Context.State.Index -ne 2 -or !$Context.State.ProbeVerified) { throw 'Three verified probe receipts required.' }
        $options.ConfirmProbePassed=$true
        $options.SelfSignedV1=$Context.Media.SelfSignedV1
    }
    & "$PSScriptRoot/../pki/Publish-Cert.ps1" @options
}

function Send-McmDelivery($Context,$Phase) {
    $dir=$Context.Paths.Runtime
    if ($Phase -eq 'Access') { $folder="$dir/access" }
    else {
        $folder="$dir/pki/out"
        if ("CA/$Phase" -notin $Context.State.Done) {
            Publish-McmAuthority $Context $Phase
            Complete-McmCheckpoint $Context "CA/$Phase"
        }
    }
    $digest=& "$PSScriptRoot/../pki/Import-CertDrop.ps1" -SourcePath $folder -Phase $Phase -Measure
    $files=[ordered]@{}
    $names=switch ($Phase) { Access {'access'} Probe {'probe'} Issue {'revoked','stage-v1','stage-v2'} }
    foreach ($node in 'HN01','CN01','CN02') {
        foreach ($name in $names) {
            $file="$node/$name.cms.json"
            $files[$file]=[Convert]::ToBase64String([IO.File]::ReadAllBytes("$folder/$file"))
        }
    }
    if ("Stage/$Phase" -notin $Context.State.Done) {
        Assert-McmOk (Invoke-McmRemote $Context CM01 StageInbox @{Files=$files;Phase=$Phase})
        Complete-McmCheckpoint $Context "Stage/$Phase"
    }
    $receipt=Invoke-McmRemote $Context CM01 ImportDrop @{Phase=$Phase;Digest=$digest}
    if ($receipt.ok -ne $true -or $receipt.RunId -cne $Context.Manifest.runId) { throw 'Unconfirmed CM01 handoff.' }
}

function Test-McmPending($Context,$Node,$Action) {
    $file=Join-Path $Context.Paths.Work "pending-$Node.json"
    if (!(Test-Path -LiteralPath $file)) { return $false }
    $intent=Get-Content -Raw -LiteralPath $file | ConvertFrom-Json
    return ($intent.Node -ceq $Node -and $intent.Action -ceq $Action)
}

function Revoke-McmSql($Context) {
    # Never submit another grant in recovery. A terminal failure may still
    # have changed SQL membership. Revoke even after a failed guest response.
    if (Test-McmPending $Context SQL01 EnableSqlInit) {
        try {
            $null=Invoke-McmRemote $Context SQL01 EnableSqlInit @{ApproveTemporarySqlAdmin=$true} -PollOnly
        } catch {
            if (Test-McmPending $Context SQL01 EnableSqlInit) { throw }
            Write-Warning 'SQL grant returned an error. Checking removal now.'
        }
    }
    if ($Context.Manifest['run10'] -and (Test-McmPending $Context SQL01 Run10SqlInit)) {
        try {
            $null=Invoke-McmRemote $Context SQL01 Run10SqlInit @{} -PollOnly
        } catch {
            if (Test-McmPending $Context SQL01 Run10SqlInit) { throw }
            Write-Warning 'SQL initialization returned an error. Checking removal now.'
        }
    }
    # RevokeSqlInit verifies effective membership on SQL01 using a fresh
    # connection. A pending revoke is polled under its original command ID.
    $null=Invoke-McmSiteStep $Context SQL01 RevokeSqlInit @{}
    $Context.State.SqlOpen=$false
    Save-McmProgress $Context
}

# Restore just enough context to revoke the fixed grant after a hard crash.
# Media access may already have expired. Never open a grant or run SQL setup here.
function Restore-Run10Sql($Paths,$Manifest) {
    if (!$Manifest['run10']) { throw 'Run 10 recovery only.' }
    $record=Join-Path $Paths.Work 'workflow.json'
    $state=Read-OperatorJson $record
    if ($state.SqlOpen -isnot [bool]) { throw 'Missing grant state.' }
    if (!$state.SqlOpen) { return }
    Assert-OperatorPrivate $Paths.Inventory
    $tf=Get-Content -Raw -LiteralPath $Paths.Inventory | ConvertFrom-Json
    $lab=$tf.lab.value
    Assert-McmInventory $lab -Run10
    if ($lab.subscription_id -ne $Manifest.subscriptionId -or $lab.lab_id -cne $Manifest.labId -or
        $tf.credentials.sensitive -ne $true -or $state.Binding -cne (Get-McmDomainBinding $lab $Manifest.runId) -or
        $state.Run10Deadline -ne $Manifest.expiresUtc -or $state.Boot['SQL01/RevokeSqlInit']) {
        throw 'Unbound Run 10 SQL recovery.'
    }
    Revoke-McmSql @{Paths=$Paths;Manifest=$Manifest;Lab=$lab;State=$state;Credentials=$tf.credentials.value;Record=$record}
}

function Invoke-McmDeployment($Context,[string]$Through) {
    $state=$Context.State
    if ($state.SqlOpen) { Revoke-McmSql $Context; throw 'Interrupted SQL grant removed. Reconcile SQL01 and CM01 before proceeding.' }
    if ('Domain' -notin $state.Done) {
        Initialize-McmDirectory $Context
        Complete-McmCheckpoint $Context Domain
    }
    if ($Through -eq 'Domain') { return }
    Initialize-McmAgentSite $Context
    if ($Through -eq 'Site') { return }
    $pkg=$Context.Package
    $stop=switch ($Through) {
        Preflight {1}
        Install {21}
        Rotate {if ($Context.Media.ExerciseRollback) {51} else {31}}
        default {$pkg.Plan.Steps.Count}
    }
    while ($state.Index -lt $stop) {
        $step=$pkg.Plan.Steps[$state.Index]
        Write-Host "H08 $($step.Id) [$($step.Nodes -join ', ')]"
        # Match the guest reserve before sending a fresh deployment or its
        # handoff. A previously submitted command must remain pollable.
        $reserve=if (!$state.Index) { 90 } elseif ($step.Action -eq 'SqlInit') { 85 } else { 75 }
        if ($Context.Manifest.expiresUtc -lt [datetimeoffset]::UtcNow.AddMinutes($reserve).ToUnixTimeSeconds() -and
            !(Test-McmPending $Context CM01 Rollout)) {
            throw "Renew the lab lease before $($step.Id). Need $reserve minutes of access. Checkpoint $($state.Index) retained."
        }
        $phase=@{'01-preflight'='Access';'02-probe'='Probe';'03-revoked'='Issue'}[$step.Id]
        if ($phase -and "Import/$phase" -notin $state.Done) {
            Send-McmDelivery $Context $phase
            Complete-McmCheckpoint $Context "Import/$phase"
        }
        $sql=$step.Action -eq 'SqlInit'
        try {
            # A pending site request is only polled. Do not grant the role
            # again to retrieve its result after an interrupted controller.
            if ($sql -and !(Test-McmPending $Context CM01 Rollout)) {
                if ($Context.Manifest.expiresUtc -lt [datetimeoffset]::UtcNow.AddMinutes(85).ToUnixTimeSeconds()) {
                    throw 'Insufficient time to open a temporary SQL grant.'
                }
                $state.SqlOpen=$true
                Save-McmProgress $Context
                $null=Invoke-McmSiteStep $Context SQL01 EnableSqlInit @{ApproveTemporarySqlAdmin=$true}
            }
            $null=Invoke-McmBarrier -Context $Context -StepId $step.Id -Revision $pkg.Revision -ResourceId $state.Site.Ids `
                -RuntimePath $Context.Paths.Runtime -AllowUnsignedLabScripts:$Context.Media.AllowUnsignedLabScripts
        } finally { if ($sql -and $state.SqlOpen) { Revoke-McmSql $Context } }
        if ($step.Id -eq '02-probe') { $state.ProbeVerified=$true }
        $state.Index++
        Save-McmProgress $Context
    }
    if ($Through -in 'Run','Full','Export') {
        $dir=Join-Path $Context.Paths.Work 'results'
        if ('Export' -notin $state.Done) {
            if (Test-McmPending $Context CM01 ReadResult) {
                $null=Invoke-McmRemote $Context CM01 ReadResult -PollOnly
            }
            $summary=Export-McmAgentResults -Context $Context -Revision $pkg.Revision -OutputDirectory $dir
            $summary
            Complete-McmCheckpoint $Context Export
        }
        Write-Host "Checked reports in $dir"
    }
}
