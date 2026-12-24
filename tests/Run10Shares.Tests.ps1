#requires -Version 7.4
# Offline only. No shares, AD objects or ACLs are changed.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../run10/PrepareShares.ps1"

function Assert-Rejected([scriptblock]$Test) {
    try { $null=& $Test } catch { return }
    throw "Accepted an unsafe share operation $Test"
}
$run='4'*32
$server=[pscustomobject]@{DNSHostName='CM01';Domain='hpc.test';PartOfDomain=$true;DomainRole=3}
$actor='HPCLAB\McmAdmin'
$plan=Get-Run10SharePlan $server $actor $run $run
if ($plan.SourceRoot -cne '\\CM01.hpc.test\HpcPackages$' -or
    $plan.Group -cne 'HPCLAB\HpcOperators' -or $plan.Site -cne 'HPCLAB\CM01$' -or
    ($plan.Readers -join ',') -cne 'HPCLAB\HN01$,HPCLAB\CL01$') { throw 'Incorrect identities.' }
foreach ($change in @(@('DNSHostName','OPS01'),@('Domain','other.test'),@('PartOfDomain',$false),@('DomainRole',5))) {
    $mutant=$server.PSObject.Copy()
    $mutant.($change[0])=$change[1]
    Assert-Rejected { Get-Run10SharePlan $mutant $actor $run $run }
}
Assert-Rejected { Get-Run10SharePlan $server $actor $run ('3'*32) }
Assert-Rejected { Get-Run10SharePlan $server 'HPCLAB\hpcsetup' $run $run }
Assert-Rejected { Get-Run10SharePlan $server $actor '..' '..' }

foreach ($relative in '',$run,"$run\Client") {
    if ((Get-Run10ProbeRight $relative $run) -cne 'Traverse') { throw 'Wrong parent rights.' }
}
foreach ($relative in "$run\Probes","$run\Probes\Client.ps1","$run\Client\UserCheck","$run\Client\UserCheck\Client\Access.ps1") {
    if ((Get-Run10ProbeRight $relative $run) -cne 'ReadAndExecute') { throw 'Probe access missing.' }
}
foreach ($relative in "$run\ProbesOther","$run\Server","$run\Client\Client","$run\Client\UserCheckBackup","other\Probes") {
    if (Get-Run10ProbeRight $relative $run) { throw 'Overbroad device permissions.' }
}
$share=[pscustomobject]@{
    Name=$plan.Name;Path=$plan.Path;Description=$plan.Description
    EncryptData=$true;FolderEnumerationMode='AccessBased';CachingMode='None'
}
function New-TestAce($Account,$Right) {
    [pscustomobject]@{AccountName=$Account;AccessControlType='Allow';AccessRight=$Right}
}
$open=@((New-TestAce $actor Change),(New-TestAce $plan.Site Read))
$sealed=@($actor,$plan.Site)+$plan.Readers | ForEach-Object { New-TestAce $_ Read }
Assert-Run10Share $plan $share $open $false
Assert-Run10Share $plan $share $sealed $true
Assert-Rejected { Assert-Run10Share $plan $share $open $true }
Assert-Rejected { Assert-Run10Share $plan $share ($sealed + (New-TestAce 'Everyone' Read)) $true }
Assert-Rejected { Assert-Run10Share $plan $share $sealed[0..2] $true }
$sealed[0].AccessRight='Change'
Assert-Rejected { Assert-Run10Share $plan $share $sealed $true }
foreach ($change in @(@('Description','foreign'),@('Path','C:\other'),@('EncryptData',$false),@('CachingMode','Manual'))) {
    $mutant=$share.PSObject.Copy()
    $mutant.($change[0])=$change[1]
    Assert-Rejected { Assert-Run10Share $plan $mutant $open $false }
}
'PASS Run 10 CM01 role binding, fresh share contract, encrypted SMB readback and restricted device access'
