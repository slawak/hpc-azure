# OPS01. Run Issue in PowerShell 7.4+, publication/dispatch in Windows PowerShell.
# Dependencies are provisioned by the site before the first publication.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Publish','Issue','Dispatch','Client','Update','Uninstall','Restore','VerifyRestore')][string]$Action,
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{32}\z')][string]$RunId,
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{64}\z')][string]$ApprovalSha256,
    [ValidateRange(1,13)][int]$Number,
    [ValidatePattern('^[0-9a-f]{64}\z')][string]$PlanSha256,
    [ValidateRange(1,30)][int]$Through,
    [switch]$ContinueStage
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if ($env:COMPUTERNAME -cne 'OPS01' -or ![Environment]::Is64BitProcess -or
    ($Action -eq 'Issue' -and $PSVersionTable.PSVersion -lt [version]'7.4') -or
    ($Action -ne 'Issue' -and $PSVersionTable.PSEdition -ne 'Desktop')) { throw 'Wrong Run 10 station or engine.' }
. "$PSScriptRoot\Schedule.ps1"
$src="$PSScriptRoot\..\sccm"
. "$src\ConfigMgr\Rollout.ps1"
$root="C:\Hpc10\$RunId"
$approval="$root\Approved.json"
if ((Get-HpcDigest $approval) -cne $ApprovalSha256) { throw 'Station approval changed.' }
$a=Read-HpcJson $approval
if ($a.RunId -cne $RunId -or (Get-HpcDigest $approval) -cne $ApprovalSha256 -or
    $a.Expires -le [datetimeoffset]::UtcNow.ToUnixTimeSeconds() -or
    $a.ApproveRetireA -isnot [bool] -or !$a.ApproveRetireA) { throw 'Invalid station approval.' }
foreach ($name in 'Cluster','Site','ClientSite','Release','Client') {
    if ((Get-HpcDigest "$root\$name.json") -cne $a.Hashes.$name) { throw "Changed $name." }
}
$c=Read-HpcJson "$root\Cluster.json"
$r=Read-HpcJson "$root\Release.json"
Assert-HpcProfile $c
if ($c.Management -cne 'OPS01' -or $c.Head -cne 'HN01' -or ($c.Computes -join ',') -cne 'CN01,CN02' -or
    $c.Domain -ine 'hpc.test') { throw 'Wrong acceptance topology.' }
$journal="$root\State"
$plans="$root\Plans"
. "$src\ConfigMgr\Lifecycle.ps1"
Assert-HpcReleaseSignature $a.ServerSource $a.Hashes.Release $a.CodeSigner
Assert-HpcReleaseSignature $a.ClientSource $a.Hashes.ClientRelease $a.CodeSigner
if ($Action -in 'Update','Uninstall','Restore','VerifyRestore') {
    return Invoke-HpcLifecycleStation $root $a $c $r $Action
}
if ($Action -in 'Publish','Client') {
    $isClient=$Action -eq 'Client'
    $file=if ($isClient) { "$root\ClientSite.json" } else { "$root\Site.json" }
    $options=@{
        Site=Read-HpcJson $file
        SourceRoot=$(if ($isClient) { $a.ClientSource } else { $a.ServerSource })
        ReleaseSha256=$(if ($isClient) { $a.Hashes.ClientRelease } else { $a.Hashes.Release })
        Journal=Get-Run10PublicationPath $root $Action
        RequestPolicy=$true; TimeoutMinutes=60
    }
    if ($isClient -or ![IO.File]::Exists($options.Journal)) {
        $options.Resume=[IO.File]::Exists("$($options.Journal).intent.json")
        if ($isClient) {
            . "$src\ConfigMgr\Client.ps1"
            $options.VerifyExisting=[IO.File]::Exists($options.Journal)
            $null=Publish-HpcClient @options
        } else { $null=Publish-HpcRelease @options }
    }
    $result=Read-HpcJson $options.Journal
    if ($isClient) {
        if (!$result.SiteSuccess -or $result.Node -cne 'CL01') { throw 'Unconfirmed CL01 installation.' }
    } else {
        foreach ($kind in 'Setup','Management','Operations') {
            if ($result.$kind.Revision -cne $r.$kind.Revision) { throw 'Incorrect publication.' }
        }
    }
    return [pscustomobject]@{ready=$true;Digest=Get-HpcDigest $options.Journal}
}
if (!$Number) { throw 'Plan number required.' }
$rules=@(Get-Run10Schedule)
$rule=$rules[$Number-1]
$known=@{}
for ($j=1;$j -lt $Number;$j++) {
    $prior=Read-HpcJson "$plans\$j.ref"
    $accepted=Read-HpcJson "$journal\$($prior.Id)\accepted.json"
    if (!$accepted.Complete -or $accepted.Plan -cne $prior.Id -or $accepted.Hash -cne $prior.Hash -or
        $accepted.Mode -cne $rules[$j-1].Mode) { throw 'Unaccepted predecessor.' }
    if ($rules[$j-1].Source) { $known[$rules[$j-1].Target]=$accepted.Generation }
}
$ref="$plans\$Number.ref"
if ($Action -eq 'Issue' -and ![IO.File]::Exists($ref)) {
    $base=Join-Path $env:ProgramFiles "HPC-Certificate-Management\$($r.Management.Revision)"
    $content=Confirm-HpcContent $base $r.Management.Revision
    if ($content.Kind -cne 'Management' -or $content.Id -cne $r.Id -or
        (Get-HpcDigest "$base\Cluster.json") -cne $a.Hashes.Cluster) { throw 'Wrong management package.' }
    . "$base\Management\Hpc.Pki.ps1"
    . "$base\Management\Orders.ps1"
    $target=$null
    $key=$null
    $order=@{
        Cluster=$c; Release=$r; Mode=$rule.Mode; Hours=$rule.Hours
        Directory=$plans; RecipientDirectory="$root\Devices"
        Signer=Get-Item -LiteralPath "Cert:\CurrentUser\My\$($a.OrderSigner)"
    }
    try {
        # Only the issuing identity can decrypt these DPAPI-protected inputs.
        if ($rule.Mode -ne 'Stage') {
            $order.SetupCredential=Import-Clixml -LiteralPath "$root\Setup.xml"
            $order.JobCredential=Import-Clixml -LiteralPath "$root\Job.xml"
        }
        if ($rule.Previous) { $order.Previous=$known[$rule.Previous] }
        if ($rule.Source) {
            $target=switch ($rule.Source) {
                SelfSigned { New-HpcSelfSignedCertificate -Cluster $c -ValidityDays 90 }
                { $_ -cin 'LabCA','LabCSR' } {
                    $letter=$rule.Target
                    $key=Import-Clixml -LiteralPath "$root\$letter.xml"
                    $field=$letter+'Leaf'
                    Complete-HpcCertificateRequest -Cluster $c -RequestPath "$root\$letter.req" -KeyPassword $key `
                        -CertificatePath "$root\$letter.cer" -ExpectedLeafSha256 $a.$field -Source $rule.Source
                }
                LabPfx {
                    if ((Get-HpcDigest "$root\C.pfx") -cne $a.Hashes.CFile) { throw 'Changed lab PFX.' }
                    $key=Import-Clixml -LiteralPath "$root\C.xml"
                    Import-HpcExternalCertificate -Cluster $c -Path "$root\C.pfx" -Password $key -Trust CA -ExpectedLeafSha256 $a.CLeaf -Source LabPfx
                }
                ExistingStore {
                    Register-HpcExistingCertificate -Cluster $c -Thumbprint $a.EThumbprint -LeafSha256 $a.ELeaf -Trust CA
                }
            }
        } else { $target=$known[$rule.Target] }
        if ($rule.Target -ne 'A' -and $target.Trust -cne 'CA') { throw 'Expected a CA generation.' }
        $issued=New-HpcOrders @order -Generation $target
        Write-HpcOnce $ref @{Id=[IO.Path]::GetFileNameWithoutExtension($issued.PlanPath); Hash=$issued.PlanSha256}
    } finally {
        if ($target -and $rule.Source) { Clear-HpcGenerationSecret $target }
        if ($key) { $key.Dispose() }
        foreach ($name in 'SetupCredential','JobCredential') { if ($order[$name]) { $order[$name].Password.Dispose() } }
        $order.Signer.Dispose()
    }
}
$record=Read-HpcJson $ref
if ($record.Id -cnotmatch '^[a-f0-9]{32}\z') { throw 'Invalid reference.' }
$path="$plans\$($record.Id).json"
$plan=Read-HpcApprovedPlan $c $r $path $record.Hash
if ($plan.Id -cne $record.Id -or $plan.Mode -cne $rule.Mode -or
    $plan.Expires-$plan.Issued -ne 3600*$rule.Hours -or $plan.Expires -gt $a.Expires -or
    ($rule.Source -and $plan.Generation.Source -cne $rule.Source) -or
    (!$rule.Source -and $plan.Generation.Id -cne $known[$rule.Target].Id) -or
    ($rule.Previous -and $plan.Previous.Id -cne $known[$rule.Previous].Id)) { throw 'Plan differs from scheduled transition.' }
if ($Action -eq 'Issue') {
    return Get-Run10PlanReply $plan $record.Hash
}
if ($PlanSha256 -cne $record.Hash -or !$Through -or $Through -gt $plan.Steps.Count) { throw 'Missing independent approval.' }
$options=@{Cluster=$c;Release=$r;PlanPath=$path;PlanSha256=$PlanSha256;JournalRoot=$journal;Through=$Through;TimeoutMinutes=65}
$stage=$rule.Mode -eq 'Install' -and $plan.Steps[$Through-1].Action -ceq 'Stage'
if ($ContinueStage -and !$stage) { throw 'Only installation Stage can be continued.' }
if ([IO.File]::Exists("$journal\$($plan.Id)\accepted.json")) {
    if ($ContinueStage) { throw 'Cannot continue a completed stage.' }
    . "$PSScriptRoot\Archive.ps1"
    return Get-Run10CompletedReply $root $plan $PlanSha256 $a.Hashes $Through
}
$pending=$stage -and !$ContinueStage
if ($rule.Mode -eq 'Install') {
    if ($stage) { $options.StagePhase=if ($pending) { 'Assignment' } else { 'Command' } }
    $answer=Invoke-HpcRollout @options -Site (Read-HpcJson "$root\Site.json") -Packages (Read-HpcJson "$root\Publish.json") -RequestPolicy
} else { $answer=Invoke-HpcOperations @options -ApproveRetire:($rule.Mode -eq 'Retire') }
if ($answer.Plan -cne $plan.Id -or $answer.Hash -cne $PlanSha256 -or $answer.Confirmed -ne ($Through-[int]$pending)) {
    throw 'Unexpected completion.'
}
[pscustomobject]@{ready=$true;Pending=$pending;Confirmed=$answer.Confirmed;Complete=$answer.Complete;Jobs=$answer.JobIds}
