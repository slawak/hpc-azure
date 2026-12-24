#requires -Version 7.4
# Exercise real policy generation and journals. No ConfigMgr, HPC or MSI changes.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../ConfigMgr/Lifecycle.ps1"
. "$PSScriptRoot/../Lifecycle.ps1"
function Reject([scriptblock]$Test) {
    try { $null=& $Test } catch { return }
    throw "Invalid lifecycle operation accepted: $Test"
}

$run='4'*32
$now=[datetimeoffset]::UtcNow.ToUnixTimeSeconds()
$site=[pscustomobject]@{SiteCode='H08'}
$package=[pscustomobject]@{Id='H0800001';Revision='e'*64;SourceVersion=2}
$order=[pscustomobject]@{Id='a'*32;Kind='Setup';Revision=$package.Revision;Reboot=$true;Action='Setup'}
$policy=[pscustomobject]@{RunId=$run;Thumbprint='b'*40;Revision=2;Previous='a'*64;Expires=$now+10800}
$manifest=[pscustomobject]@{Kind='Setup';Maintenance=$policy}
$total=0
foreach ($phase in 'Update','Uninstall','Restore','VerifyRestore') {
    $targets=@(Get-HpcLifecycleTargets $phase)
    if ($targets.Count -ne 8 -or ($targets.Kind | Sort-Object -Unique).Count -ne 4) { throw 'Target count.' }
    foreach ($target in $targets) {
        $steps=@(Get-HpcLifecycleSteps $target $package $phase $order)
        Assert-HpcSequenceSteps $site $steps
        if ($phase -ne 'Restore') {
            $manifest.Kind=$target.Kind
            foreach ($s in $steps) {
                if ($s.Kind -ceq 'Reboot') { continue }
                Assert-HpcLifecycleTarget $manifest $run $target.Node ($s.Arguments.Split(' ')[-1])
            }
        }
        $total++
    }
}
$remove=@(Get-HpcLifecycleTargets Uninstall)
if (($remove.Node -join ',') -cne 'CL01,CN02,CN01,HN01,CN02,CN01,HN01,OPS01' -or
    ($remove.Kind -join ',') -cne 'Client,Setup,Setup,Setup,Operations,Operations,Operations,Management') { throw 'Removal order.' }
$steps=@(Get-HpcLifecycleSteps $remove[0] $package Uninstall $null)
Reject { Assert-HpcSequenceSteps $site @($steps[0]) }
Reject { Assert-HpcSequenceSteps $site @($steps[2]) }
$steps[2].Arguments=$steps[2].Arguments.Replace('e'*64,'d'*64)
Reject { Assert-HpcSequenceSteps $site $steps }
$steps[0].Arguments+=' -Extra'
Reject { Assert-HpcSequenceSteps $site $steps }
$manifest.Kind='Setup'
Reject { Assert-HpcLifecycleTarget $manifest ('5'*32) HN01 Remove }
Reject { Assert-HpcLifecycleTarget $manifest $run SQL01 Remove }
Reject { Assert-HpcLifecycleTarget $manifest $run HN01 RemoveTools }
$policy.Expires=$now+7100
Reject { Assert-HpcLifecycleTarget $manifest $run HN01 Remove }

# Product IDs come only from the reviewed full media. Reject a matching
# ProductCode when PackageCode identifies a different full installation.
function Get-HpcMsiIdentity($Installer,$Path) {
    [pscustomobject]@{Product=($Path.Split('\')[-1].Split('.')[0]);Package='Pinned'}
}
$installer=[pscustomobject]@{Installed=@('HpcClient_x64','HpcServer_x64','HpcWebComponents','HpcKsp_x64');Package='Pinned'}
$installer | Add-Member ScriptMethod ProductState { param($Name) if ($Name -in $this.Installed) { return 5 }; return -1 }
$installer | Add-Member ScriptMethod ProductInfo { param($Name,$Property) if ($Property -cne 'PackageCode') {throw 'Bad property.'}; $this.Package }
$plan=@(Get-HpcMsiRemovalPlan $installer 'fixture' Setup)
if (($plan.Feature -join ',') -cne 'HpcWebComponents,HpcKsp_x64,HpcServer_x64,HpcClient_x64') { throw 'Wrong feature order.' }
Reject { Get-HpcMsiRemovalPlan $installer 'fixture' Client }
$installer.Installed=@('HpcClient_x64')
if ((Get-HpcMsiRemovalPlan $installer 'fixture' Client).Feature -cne 'HpcClient_x64') { throw 'Missing client.' }
Reject { Get-HpcMsiRemovalPlan $installer 'fixture' Setup }
$installer.Package='Other'
Reject { Get-HpcMsiRemovalPlan $installer 'fixture' Client }

# Simulate all 32 MCM assignments and controller restart against durable
# journals. Setup credential and CMS transport tests live in separate suites.
$dir=[IO.Directory]::CreateTempSubdirectory('hpc-lifecycle')
try {
    $root="$($dir.FullName)/ops"
    $null=[IO.Directory]::CreateDirectory($root)
    foreach ($sub in 'Plans','State',('State\'+('b'*32))) { $null=[IO.Directory]::CreateDirectory("$root\$sub") }
    $cluster=Read-HpcJson "$PSScriptRoot/../examples/Cluster.json"
    $generation=[pscustomobject]@{Name=$cluster.Name;Id='8'*32;Source='ExistingStore';Trust='CA';Thumbprint='b'*40;LeafSha256='7'*64}
    $approval=[pscustomobject]@{RunId=$run;Expires=$now+14400;EThumbprint=$generation.Thumbprint;ELeaf=$generation.LeafSha256}
    $ref=@{Id='b'*32;Hash='9'*64}
    Write-HpcOnce "$root\Plans\13.ref" $ref
    Write-HpcOnce "$root\State\$($ref.Id)\accepted.json" @{Plan=$ref.Id;Hash=$ref.Hash;Mode='Retire';Complete=$true;Generation=$generation}
    foreach ($name in 'Site','ClientSite') { Write-HpcOnce "$root\$name.json" $site }
    # Real point-to-point publication of an inert setup order. Only replace
    # the store, DPAPI and CMS operation here. Re-opening must reuse the ID.
    & {
        $binding=$approval.PSObject.Copy()
        $binding | Add-Member OrderSigner ('a'*40)
        $local=$cluster.PSObject.Copy()
        $local.Exchange=[IO.Path]::Combine($root,'exchange')
        $share=[IO.Path]::Combine($local.Exchange,'Orders','HN01')
        $private=[IO.Path]::Combine($root,'orders')
        $null=[IO.Directory]::CreateDirectory($share)
        $null=[IO.Directory]::CreateDirectory($private)
        function Get-Item($LiteralPath) { [IO.MemoryStream]::new() }
        function Get-HpcTransportCertificate { [IO.MemoryStream]::new() }
        function Get-HpcEnvelopeSha256 { $local.OrderSignerSha256 }
        function Import-Clixml {
            [pscredential]::new($local.SetupUser,(ConvertTo-SecureString 'inert' -AsPlainText -Force))
        }
        function Protect-HpcOrder($Order) {
            if ($Order.RestoreRun -cne $run -or $Order.SetupPassword -cne 'inert' -or
                $Order.Generation.Thumbprint -cne $binding.EThumbprint) { throw 'Incorrect restoration order.' }
            'placeholder'
        }
        $stem=[IO.Path]::Combine($private,'Setup')
        $original=New-HpcLifecycleOrder $root $binding $local $generation @{Setup=$package} HN01 Setup $stem
        $repeat=New-HpcLifecycleOrder $root $binding $local $generation @{Setup=$package} HN01 Setup $stem
        $published=[IO.Path]::Combine($share,"$($original.Id).cms")
        if ($repeat.Id -cne $original.Id -or (Get-HpcDigest $published) -cne $original.OrderSha256) {
            throw 'Lost or reissued recovery envelope.'
        }
        [IO.File]::AppendAllText($published,'x')
        Reject { New-HpcLifecycleOrder $root $binding $local $generation @{Setup=$package} HN01 Setup $stem }
    }
    function Initialize-HpcPrivateDirectory($Path) { $null=[IO.Directory]::CreateDirectory($Path) }
    function Push-Location($Path) { if ($Path -cne 'H08:\') { throw 'Wrong drive.' } }
    function Pop-Location {}
    $script:count=0
    $script:updates=@{}
    $script:assignments=@{}
    $script:direct=@()
    $script:interrupt=$true
    $prior=@{}
    $next=@{}
    foreach ($kind in 'Management','Setup','Client','Operations') {
        $id='H080000'+$prior.Count
        $prior[$kind]=[pscustomobject]@{Id=$id;Revision='d'*64;SourceVersion=1;SourcePath="Old$kind"}
        $next[$kind]=[pscustomobject]@{Id=$id;Revision=([string]$prior.Count)*64;SourceVersion=0;SourcePath="New$kind"}
    }
    function Assert-HpcSourceRevision {}
    function Set-CMPackage($Id,$Path,$Description,$Confirm) {
        if ($Path -notlike 'New*' -or $Description -cnotmatch '^[1-4]{64}\z') { throw 'Wrong package.' }
        $script:updates.Add($Id,1)
    }
    function Update-CMDistributionPoint($PackageId,$Confirm) { $script:updates[$PackageId]++ }
    function Test-HpcDistribution { $true }
    function Get-HpcDistributionVersion { 2 }
    Update-HpcDistribution $site $root $prior $next
    if ($script:updates.Count -ne 4 -or @($script:updates.Values | Where-Object { $_ -ne 2 }).Count) { throw 'Missing revision.' }
    function Get-HpcLifecyclePackages { Read-HpcJson "$root\PublishR2.json" }
    function Assert-HpcTarget {}
    function New-HpcSequence($Site,$Name,$Steps) {
        Assert-HpcSequenceSteps $Site $Steps
        $script:count++
        'H08{0:D5}' -f $script:count
    }
    function Start-HpcAssignment($Site,$Node,$Sequence,$Deadline) {
        $script:assignments.Add($Sequence,$Node)
    }
    function Get-HpcAssignment($Site,$Node,$Sequence) {
        if ($script:assignments[$Sequence] -cne $Node) { throw 'Wrong target.' }
        if ($script:interrupt) { $script:interrupt=$false;throw 'Lost response.' }
        $Sequence.Replace('H080','H081')
    }
    function Wait-HpcAssignment([switch]$RequestPolicy) { if (!$RequestPolicy) { throw 'Policy request absent.' } }
    function New-HpcLifecycleOrder($Root,$Approval,$Cluster,$Generation,$Packages,$Node,$Action,$Stem) {
        $step=[pscustomobject]@{Id=[guid]::NewGuid().ToString('N');Action=$Action;Reboot=$true;Kind='Setup';Revision=$Packages.Setup.Revision}
        Write-HpcOnce "$Stem.order" $step
        $step
    }
    function Invoke-HpcDirectStep($Step,$Cluster,$Plan,$Journal) {
        $script:direct+=$Step.Action
        Write-HpcOnce "$Journal\$($Step.Id).done" @{Hash=$Step.Id*2;Receipt=@{Jobs=@(@{Id=2147483646},@{Id=2147483647})}}
    }
    function Get-HpcCommittedReceipt { @{Path='fixture';Hash='f'*64} }
    function Confirm-HpcStep($Order,$Path,$Stem) { Write-HpcOnce "$Stem.done" @{Hash=$Order.Id*2} }
    Reject { Invoke-HpcLifecycleStation $root $approval $cluster $null Uninstall }
    try { Invoke-HpcLifecycleStation $root $approval $cluster $null Update }
    catch { if ($_.Exception.Message -cne 'Lost response.') { throw } }
    foreach ($phase in 'Update','Uninstall','Restore','VerifyRestore') {
        foreach ($index in 1..8) {
            $answer=Invoke-HpcLifecycleStation $root $approval $cluster $null $phase
            if ($answer.Complete -ne ($index -eq 8) -or $answer.Assignments -ne $index -or
                $answer.Action -cne $phase -or $answer.Digest -cnotmatch '^[a-f0-9]{64}\z') { throw 'Progress drift.' }
        }
        $json=@{node='OPS01';action='Run10Station';id='a'*32;data=$answer} | ConvertTo-Json -Compress -Depth 10
        $bytes=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json)).Length
        if ($bytes -gt 3850) { throw "Oversized station reply $bytes." }
        $roundtrip=($json | ConvertFrom-Json -AsHashtable).data
        Assert-HpcLifecycleReply $roundtrip
        $roundtrip.Details[0].SourceVersion='2'
        Reject { Assert-HpcLifecycleReply $roundtrip }
        $roundtrip.Details[0].SourceVersion=2
        $roundtrip.Details[0].Deployment=$roundtrip.Details[1].Deployment
        Reject { Assert-HpcLifecycleReply $roundtrip }
        "$phase evidence and wrapper fit in $bytes bytes"
        if ((Invoke-HpcLifecycleStation $root $approval $cluster $null $phase).Digest -cne $answer.Digest) { throw 'Reply changed.' }
    }
    if ($script:count -ne $total -or $script:assignments.Count -ne 32 -or
        ($script:direct -join ',') -cne 'Job,Drain,Configure,Join,Job') { throw 'Missing or repeated lifecycle action.' }
    'PASS 4 package revisions, 32 assignments, interrupted deployment reconciliation, 5 direct commands and MSI identity checks.'
} finally { $dir.Delete($true) }
