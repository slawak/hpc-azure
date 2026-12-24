# OPS01, native Windows PowerShell. Deployment actions are deliberately separate
# from signed device orders. No inline script, credential or arbitrary target in policy.
. "$PSScriptRoot/Client.ps1"
. "$PSScriptRoot/Rollout.ps1"
. "$PSScriptRoot/../Operations/Envelope.ps1"

function Assert-HpcReleaseSignature($Source,$Hash,$Signer) {
    $file=[IO.Path]::Combine($Source,'ReleaseApproval.ps1')
    $sig=Get-AuthenticodeSignature -LiteralPath $file
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Thumbprint -ine $Signer -or
        [IO.File]::ReadAllLines($file)[0] -cne "# Release SHA256 $Hash" -or
        (Get-HpcDigest ([IO.Path]::Combine($Source,'Release.json'))) -cne $Hash) {
        throw 'Package manifest approval is missing or changed.'
    }
}

. "$PSScriptRoot/LifecycleEvidence.ps1"

function Get-HpcLifecycleSteps($Target,$Package,$Action,$Order) {
    $kind=$Target.Kind
    if ($Action -ceq 'Restore') {
        if ($kind -eq 'Client') { return Get-HpcClientSequenceSteps $Package }
        if ($kind -eq 'Setup') { return Get-HpcSequenceSteps $Order @{Setup=$Package} }
        return [pscustomobject]@{Kind='Script';Name='Restore tools';PackageId=$Package.Id
            ScriptName='Install-Tools.ps1';Arguments="-Revision $($Package.Revision)"}
    }
    $phases=switch ($Action) {
        Update { 'Update' }
        VerifyRestore { 'VerifyRestore' }
        Uninstall { if ($kind -in 'Setup','Client') { 'Remove','Removed' } else { 'RemoveTools' } }
        default { throw 'Unknown lifecycle action.' }
    }
    foreach ($phase in $phases) {
        if ($phase -eq 'Removed') { [pscustomobject]@{Kind='Reboot';Name='Restart Windows'} }
        [pscustomobject]@{Kind='Script';Name=$phase;PackageId=$Package.Id
            ScriptName='Invoke-Lifecycle.ps1';Arguments="-Revision $($Package.Revision) -Phase $phase"}
    }
}

# https://learn.microsoft.com/powershell/module/configurationmanager/set-cmpackage
# https://learn.microsoft.com/powershell/module/configurationmanager/update-cmdistributionpoint
function Update-HpcDistribution($Site,$Root,$Prior,$Next) {
    foreach ($kind in 'Management','Operations','Setup','Client') {
        $old=$Prior.$kind
        $new=$Next.$kind
        $file="$Root\R2-$kind.json"
        if ($new.Id -cne $old.Id -or $new.Revision -ceq $old.Revision) { throw 'Not an in-place package revision.' }
        Assert-HpcSourceRevision $new.SourcePath $new.Revision
        if (![IO.File]::Exists($file)) {
            $null=Test-HpcDistribution $Site $old
            # A crash between reservation and provider response never starts a second update.
            Write-HpcOnce $file $new
            $null=Set-CMPackage -Id $new.Id -Path $new.SourcePath -Description $new.Revision -Confirm:$false
            $null=Update-CMDistributionPoint -PackageId $new.Id -Confirm:$false
        }
        $saved=Read-HpcJson $file
        if ($saved.Id -cne $new.Id -or $saved.Revision -cne $new.Revision -or $saved.SourcePath -ine $new.SourcePath) {
            throw 'Changed package reservation.'
        }
    }
    $until=[datetime]::UtcNow.AddMinutes(15)
    foreach ($kind in 'Management','Operations','Setup','Client') {
        $new=$Next.$kind
        do {
            $new.SourceVersion=Get-HpcDistributionVersion $Site $new
            if ($new.SourceVersion -gt $Prior.$kind.SourceVersion) { break }
            if ([datetime]::UtcNow -ge $until) { throw "No new version at distribution point for $kind." }
            Start-Sleep -Seconds 10
        } while ($true)
        $null=Test-HpcDistribution $Site $new
    }
    Write-HpcOnce "$Root\PublishR2.json" $Next
}

function Get-HpcLifecyclePackages($Root,$Approval,$Release,$Site,$ClientSite) {
    $a=$Approval
    Assert-HpcReleaseSignature $a.ServerR2 $a.ReleaseR2 $a.CodeSigner
    Assert-HpcReleaseSignature $a.ClientR2 $a.ClientReleaseR2 $a.CodeSigner
    if ((Get-HpcDigest "$Root\ReleaseR2.json") -cne $a.ReleaseR2) { throw 'Wrong R2 package list.' }
    $prior=Read-HpcJson "$Root\Publish.json"
    $client=Read-HpcJson "$Root\ClientPublication.json"
    if ($client.SiteSuccess -isnot [bool] -or !$client.SiteSuccess -or $client.Node -cne 'CL01' -or
        $client.ReleaseSha256 -cne $a.Hashes.ClientRelease -or $client.SourceRoot -ine $a.ClientSource) { throw 'Client not accepted.' }
    $prior | Add-Member NoteProperty Client ([pscustomobject]@{Id=$client.PackageId; Revision=$client.Revision
        SourceVersion=$client.SourceVersion; SourcePath="$($a.ClientSource)\Client"})
    $file="$Root\PublishR2.json"
    if (![IO.File]::Exists($file)) {
        $null=Read-HpcPublication $a.ServerR2 $a.ReleaseR2
        $null=Read-HpcClientPublication $a.ClientR2 $a.ClientReleaseR2
    }
    $server=Read-HpcJson "$Root\ReleaseR2.json"
    $client2=Read-HpcJson "$($a.ClientR2)\Release.json"
    $next=[ordered]@{}
    foreach ($kind in 'Management','Operations','Setup','Client') {
        $old=$prior.$kind
        $isClient=$kind -eq 'Client'
        $source=if ($isClient) { $a.ClientR2 } else { $a.ServerR2 }
        $profile=if ($isClient) { 'Client' } else { 'Cluster' }
        $rev=if ($isClient) { $client2.Client.Revision } else { $server.$kind.Revision }
        $path="$source\$kind"
        if (!$isClient -and ($old.Revision -cne $Release.$kind.Revision -or $old.SourcePath -ine "$($a.ServerSource)\$kind")) {
            throw 'Unexpected server publication.'
        }
        Assert-HpcSourceRevision $path $rev
        $m=Read-HpcJson "$path\Manifest.json"
        if ($m.Kind -cne $kind -or $m.Maintenance.Revision -ne 2 -or $m.Maintenance.Previous -cne $old.Revision -or $rev -ceq $old.Revision -or
            $m.Maintenance.RunId -cne $a.RunId -or $m.Maintenance.Expires -ne $a.Expires -or
            $m.Maintenance.Thumbprint -ine $a.EThumbprint -or
            (Get-HpcDigest "$path\$profile.json") -cne $a.Hashes.$profile -or
            'Invoke-Lifecycle.ps1' -cnotin $m.Files.Path -or 'Lifecycle.ps1' -cnotin $m.Files.Path) {
            throw 'Missing second revision or changed profile.'
        }
        $next[$kind]=[pscustomobject]@{Id=$old.Id;Revision=$rev;SourceVersion=0;SourcePath=$path}
    }
    if (@($next.Values.Id | Sort-Object -Unique).Count -ne 4) { throw 'Expected four original package IDs.' }
    Connect-HpcSite $Site
    Push-Location ($Site.SiteCode + ':\')
    try {
        foreach ($node in 'HN01','CN01','CN02','OPS01') { Assert-HpcTarget $Site $node }
        Assert-HpcTarget $ClientSite 'CL01'
        if (![IO.File]::Exists($file)) { Update-HpcDistribution $Site $Root $prior $next }
        $result=Read-HpcJson $file
        foreach ($kind in $next.Keys) {
            $item=$result.$kind
            if ($item.Id -cne $next[$kind].Id -or $item.Revision -cne $next[$kind].Revision -or
                $item.SourcePath -ine $next[$kind].SourcePath -or $item.SourceVersion -le $prior.$kind.SourceVersion) {
                throw 'MCM did not update the existing package.'
            }
            $null=Test-HpcDistribution $Site $item
        }
        return $result
    } finally { Pop-Location }
}

function New-HpcLifecycleOrder($Root,$Approval,$Cluster,$Generation,$Packages,$Node,$Action,$Stem) {
    $kind=if ($Action -ceq 'Setup') { 'Setup' } else { 'Operations' }
    $revision=$Packages.$kind.Revision
    $path="$Stem.order"
    if (![IO.File]::Exists($path)) {
        $now=[datetimeoffset]::UtcNow.ToUnixTimeSeconds()
        $step=[ordered]@{
            Id=[guid]::NewGuid().ToString('N'); Node=$Node; Head=$Cluster.Head; Computes=$Cluster.Computes
            JobUser=$Cluster.JobUser; Action=$Action; Kind=$kind; Revision=$revision; Reboot=($Action -eq 'Setup')
            Generation=$Generation; Previous=$null; Issued=$now; Expires=[math]::Min([long]$Approval.Expires-7200,$now+5400)
        }
        if ($step.Expires -le $now) { throw 'Order deadline exceeded.' }
        $signer=Get-Item -LiteralPath "Cert:\CurrentUser\My\$($Approval.OrderSigner)"
        $key=Get-HpcTransportCertificate "$Root\Devices\$Node.cer" $Cluster.Recipients.$Node
        $setup=Import-Clixml -LiteralPath "$Root\Setup.xml"
        $job=$null
        try {
            if ($setup.UserName -ine $Cluster.SetupUser -or (Get-HpcEnvelopeSha256 $signer) -ine $Cluster.OrderSignerSha256) {
                throw 'Wrong recovery identity.'
            }
            $order=[ordered]@{
                Id=$step.Id; Node=$Node; Cluster=$Cluster.Name; Revision=$revision; Action=$Action
                Generation=$Generation; Previous=$null; Issued=$now; Expires=$step.Expires
                Pfx=''; PfxPassword=''; SetupPassword=$setup.GetNetworkCredential().Password; JobPassword=''
            }
            if ($Action -eq 'Setup') { $order.RestoreRun=$Approval.RunId }
            if ($Action -eq 'Job') {
                $job=Import-Clixml -LiteralPath "$Root\Job.xml"
                if ($job.UserName -ine $Cluster.JobUser) { throw 'Wrong job identity.' }
                $order.JobPassword=$job.GetNetworkCredential().Password
            }
            $bytes=[Text.Encoding]::ASCII.GetBytes((Protect-HpcOrder $order $key $signer))
            $dest=[IO.Path]::Combine([IO.Path]::GetDirectoryName($path),"$($step.Id).cms")
            $file=[IO.File]::Open($dest,'CreateNew','Write','None')
            try { $file.Write($bytes,0,$bytes.Length);$file.Flush($true) } finally { $file.Dispose() }
            $step.OrderSha256=Get-HpcDigest $dest
            Write-HpcOnce $path $step
        } finally {
            $order=$null; $setup.Password.Dispose(); $key.Dispose(); $signer.Dispose()
            if ($job) { $job.Password.Dispose() }
        }
    }
    $step=Read-HpcJson $path
    if ($step.Node -cne $Node -or $step.Kind -cne $kind -or $step.Revision -cne $revision -or
        $step.Id -cnotmatch '^[a-f0-9]{32}\z' -or $step.Action -cne $Action -or
        $step.Generation.Id -cne $Generation.Id -or $step.Generation.Thumbprint -cne $Generation.Thumbprint) {
        throw 'Wrong lifecycle order binding.'
    }
    Assert-HpcPlanTime $step
    Publish-HpcOrder $path $Cluster $step
    $step
}

function Invoke-HpcLifecycleAssignment($Site,$Target,$Package,$Action,$Stem,$Order,$Deadline) {
    $node=$Target.Node
    Assert-HpcTarget $Site $node
    $null=Test-HpcDistribution $Site $Package
    if (![IO.File]::Exists("$Stem.intent")) {
        $steps=@(Get-HpcLifecycleSteps $Target $Package $Action $Order)
        Write-HpcOnce "$Stem.claim" @{Node=$node;Action=$Action;Revision=$Package.Revision}
        $seq=New-HpcSequence $Site ("HPC-R2-"+[guid]::NewGuid().ToString('N')) $steps
        Write-HpcOnce "$Stem.intent" @{Node=$node;Action=$Action;Revision=$Package.Revision;Sequence=$seq}
        Start-HpcAssignment $Site $node $seq $Deadline
    }
    $intent=Read-HpcJson "$Stem.intent"
    if ($intent.Node -cne $node -or $intent.Action -cne $Action -or $intent.Revision -cne $Package.Revision) {
        throw 'Lifecycle assignment changed.'
    }
    $seq=$intent.Sequence
    $id=Get-HpcAssignment $Site $node $seq
    if (![IO.File]::Exists("$Stem.assignment")) { Write-HpcOnce "$Stem.assignment" @{Sequence=$seq;Id=$id} }
    $assigned=Read-HpcJson "$Stem.assignment"
    if ($assigned.Sequence -cne $seq -or $assigned.Id -cne $id) { throw 'Changed deployment.' }
    Wait-HpcAssignment $Site $Package $node $seq $id $Deadline -RequestPolicy
    [pscustomobject]@{Node=$node;Kind=$Target.Kind;Action=$Action;Sequence=$seq;Deployment=$id;Revision=$Package.Revision
        PackageId=$Package.Id;SourceVersion=$Package.SourceVersion}
}

function Invoke-HpcLifecycleStation($Root,$Approval,$Cluster,$Release,[ValidateSet('Update','Uninstall','Restore','VerifyRestore')]$Action) {
    Set-StrictMode -Version Latest
    $ErrorActionPreference='Stop'
    $ref=Read-HpcJson "$Root\Plans\13.ref"
    if ($ref.Id -cnotmatch '^[a-f0-9]{32}\z') { throw 'Invalid final plan.' }
    $last=Read-HpcJson "$Root\State\$($ref.Id)\accepted.json"
    $generation=Get-HpcPublicGeneration $Cluster $last.Generation
    if ($last.Plan -cne $ref.Id -or $last.Hash -cne $ref.Hash -or $last.Mode -cne 'Retire' -or
        $last.Complete -isnot [bool] -or !$last.Complete -or $generation.Source -cne 'ExistingStore' -or
        $generation.Thumbprint -ine $Approval.EThumbprint -or $generation.LeafSha256 -ine $Approval.ELeaf) {
        throw 'No accepted release with generation E.'
    }
    $journal="$Root\Lifecycle"
    Initialize-HpcPrivateDirectory $journal
    $lock=[IO.File]::Open("$journal\deployment.lock",'OpenOrCreate','Write','None')
    try {
        $previous=@{Uninstall='Update';Restore='Uninstall';VerifyRestore='Restore'}[$Action]
        if ($previous -and ![IO.File]::Exists("$journal\$previous.json")) { throw 'Missing previous package phase.' }
        $site=Read-HpcJson "$Root\Site.json"
        $clientSite=Read-HpcJson "$Root\ClientSite.json"
        $packages=Get-HpcLifecyclePackages $Root $Approval $Release $site $clientSite
        $targets=@(Get-HpcLifecycleTargets $Action)
        $seen=@{}
        $results=@()
        $new=$false
        $until=[datetimeoffset]::FromUnixTimeSeconds($Approval.Expires-7200).UtcDateTime
        if ($until -gt [datetime]::UtcNow.AddMinutes(70)) { $until=[datetime]::UtcNow.AddMinutes(70) }
        if ($until -le [datetime]::UtcNow) { throw 'No remaining deployment window.' }
        foreach ($target in $targets) {
            $kind=$target.Kind
            $node=$target.Node
            $stem="$journal\$Action-$kind-$node"
            $pkg=$packages.$kind
            $file="$stem.done"
            if (![IO.File]::Exists($file)) {
                if ($new) { break }
                $new=$true
                if ($Action -eq 'Uninstall' -and !$results.Count) {
                    $step=New-HpcLifecycleOrder $Root $Approval $Cluster $generation $packages HN01 Drain "$journal\Drain"
                    Invoke-HpcDirectStep $step $Cluster $step $journal @{} 15 $until
                }
                $order=$null
                if ($Action -eq 'Restore' -and $kind -eq 'Setup') {
                    $order=New-HpcLifecycleOrder $Root $Approval $Cluster $generation $packages $node Setup $stem
                }
                $provider=if ($kind -eq 'Client') { $clientSite } else { $site }
                Push-Location ($provider.SiteCode + ':\')
                try { $record=Invoke-HpcLifecycleAssignment $provider $target $pkg $Action $stem $order $until }
                finally { Pop-Location }
                if ($order) {
                    $base=[IO.Path]::Combine($Cluster.Exchange,'Evidence',$node,"$($order.Id).json")
                    $proof=Get-HpcCommittedReceipt $base
                    if (!$proof) { throw 'Missing signed-order restoration proof.' }
                    Confirm-HpcStep $order $proof.Path "$journal\$($order.Id)" $record.Sequence $record.Deployment @{} $proof.Hash
                    if ($node -eq $Cluster.Head) {
                        $step=New-HpcLifecycleOrder $Root $Approval $Cluster $generation $packages HN01 Configure "$journal\Configure"
                        Invoke-HpcDirectStep $step $Cluster $step $journal @{} 15 $until
                    }
                }
                Write-HpcOnce $file $record
            }
            $saved=Read-HpcJson $file
            if ($saved.Node -cne $node -or $saved.Kind -cne $kind -or $saved.Action -cne $Action -or
                $saved.Revision -cne $pkg.Revision -or $saved.PackageId -cne $pkg.Id -or
                $saved.SourceVersion -ne $pkg.SourceVersion -or $seen[$saved.Deployment]) { throw 'Invalid lifecycle record.' }
            Assert-HpcSiteId $site $saved.Deployment
            Assert-HpcSiteId $site $saved.Sequence
            $seen[$saved.Deployment]=$true
            $results+=$saved
        }
        $count=$results.Count
        $file="$journal\$Action.json"
        if ($count -eq 8 -and ![IO.File]::Exists($file)) {
            $command=switch ($Action) {
                Update { 'Job' }
                Restore { 'Join' }
                VerifyRestore { 'Job' }
            }
            if ($command) {
                $step=New-HpcLifecycleOrder $Root $Approval $Cluster $generation $packages HN01 $command "$journal\$Action-$command"
                Invoke-HpcDirectStep $step $Cluster $step $journal @{} 15 $until
            }
            $stems=switch ($Action) {
                Update { 'Update-Job' }
                Uninstall { 'Drain' }
                Restore { 'Restore-Setup-HN01','Configure','Restore-Setup-CN01','Restore-Setup-CN02','Restore-Join' }
                VerifyRestore { 'VerifyRestore-Job' }
            }
            $checks=@()
            $jobs=@()
            foreach ($name in $stems) {
                $order=Read-HpcJson "$journal\$name.order"
                if ($order.Id -cnotmatch '^[a-f0-9]{32}\z') { throw 'Invalid stored order.' }
                $proof=Read-HpcJson "$journal\$($order.Id).done"
                $checks+=$proof.Hash
                if ($order.Action -eq 'Job') { $jobs+=@($proof.Receipt.Jobs.Id) }
            }
            $evidence=Get-HpcLifecycleEvidence $Approval.RunId $Action $results $checks $jobs
            Write-HpcOnce $file $evidence
        }
        if ($count -ne 8) { $file="$journal\$Action-$($targets[$count-1].Kind)-$($targets[$count-1].Node).done" }
        $reply=[ordered]@{ready=$true;Action=$Action;RunId=$Approval.RunId;Digest=Get-HpcDigest $file
            Packages=4;Assignments=$count;Complete=($count -eq 8);Revision=2;Build='6.3.8364.0'}
        if ($reply.Complete) {
            $saved=Read-HpcJson $file
            $reply.Details=$results
            $reply.Checks=$saved.Checks
            $reply.Jobs=$saved.Jobs
            Assert-HpcLifecycleReply $reply
        }
        [pscustomobject]$reply
    } finally { $lock.Dispose() }
}
