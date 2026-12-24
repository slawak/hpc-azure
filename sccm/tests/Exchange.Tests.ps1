#requires -Version 7.4
# Exercise the real validation and ACL plan. Never create a share or change the system.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$source = Join-Path $PSScriptRoot '../ConfigMgr/Initialize-Exchange.ps1'
$script = [scriptblock]::Create([IO.File]::ReadAllText($source))
foreach ($fn in $script.Ast.EndBlock.Statements) {
    if ($fn -is [Management.Automation.Language.FunctionDefinitionAst]) {
        . ([scriptblock]::Create($fn.Extent.Text))
    }
}
function Assert-Blocked([scriptblock]$Test) {
    try { $null = & $Test } catch { return }
    throw "Invalid exchange accepted: $Test"
}
$cluster = [pscustomobject]@{
    Exchange='\\cm01.hpc.test\HPC$';NetBios='HPC';Domain='hpc.test'
    Head='HEAD';Computes=@('C01','C02')
}
$server = [pscustomobject]@{DNSHostName='CM01';Domain='hpc.test';PartOfDomain=$true;DomainRole=3}
$operators = 'HPC\Operators'
$path = 'D:\HpcExchange'
$plan = Get-HpcExchangePlan $cluster $server $operators $path @('Other$')
if ($plan.Share -cne 'HPC$' -or $plan.Machines.Count -ne 3 -or $plan.Machines['C02'] -cne 'HPC\C02$') {
    throw 'Wrong share or machine principal.'
}
$rules = @(Get-HpcExchangeRules $plan)
if ($rules.Count -ne 9) { throw 'Incorrect number of directories.' }
foreach ($container in '','Orders','Evidence') {
    $r = $rules | Where-Object Folder -eq $container
    if ($r.Here[$operators] -ne 'ReadAndExecute' -or $r.Here.Count -ne 4 -or $r.Files.Count) {
        throw 'Incorrect parent rights.'
    }
    foreach ($account in $plan.Machines.Values) {
        if ($r.Here[$account] -ne 'Traverse') { throw 'Nodes can access parent directories.' }
    }
}
foreach ($node in $plan.Machines.Keys) {
    $account = $plan.Machines[$node]
    $orders = $rules | Where-Object Folder -eq "Orders\$node"
    $evidence = $rules | Where-Object Folder -eq "Evidence\$node"
    if ($orders.Here[$account] -ne 'Traverse' -or $orders.Files[$account] -ne 'Read' -or
        $orders.Here[$operators] -ne 'ReadAndExecute,CreateFiles' -or $orders.Files[$operators] -ne 'Read,Write' -or
        $evidence.Here[$account] -ne 'Traverse,CreateFiles' -or $evidence.Files[$account] -ne 'Write,ReadPermissions,ReadAttributes' -or
        $evidence.Here[$operators] -ne 'ReadAndExecute' -or $evidence.Files[$operators] -ne 'Read') {
        throw "Unexpected permissions for $node."
    }
    foreach ($r in $orders,$evidence) {
        if ($r.Here.Count -ne 2 -or $r.Files.Count -ne 2) { throw "Cross-node access: $node" }
    }
}
. "$PSScriptRoot/../Common.ps1"
foreach ($filename in 'Cluster.json','Cluster-8.json') {
    $fixture = Read-HpcJson (Join-Path $PSScriptRoot "../examples/$filename")
    Assert-HpcProfile $fixture
    $sample = Get-HpcExchangePlan $fixture $server 'HPCLAB\HpcOperators' $path @()
    $tree = @(Get-HpcExchangeRules $sample)
    if ($tree.Count -ne (5 + 2 * $fixture.Computes.Count)) { throw "Bad exchange for $filename" }
}
Assert-Blocked { Get-HpcExchangePlan $cluster $server $operators $path @('hpc$') }
Assert-Blocked { Get-HpcExchangePlan $cluster $server 'HPC\Domain Users' $path @() }
Assert-Blocked { Get-HpcExchangePlan $cluster $server 'Wrong\Group' $path @() }
foreach ($invalid in 'D:\','D:\A\B','D:\Hpc\..\Windows','D:\NUL','\\host\share','D:\Data:stream') {
    Assert-Blocked { Get-HpcExchangePlan $cluster $server $operators $invalid @() }
}
foreach ($invalid in '\\other.hpc.test\HPC$','\\cm01.hpc.test\ADMIN$','\\cm01.hpc.test\HPC$\child') {
    $cluster.Exchange=$invalid
    Assert-Blocked { Get-HpcExchangePlan $cluster $server $operators $path @() }
}
$cluster.Exchange='\\cm01.hpc.test\HPC$'
$server.DomainRole=5
Assert-Blocked { Get-HpcExchangePlan $cluster $server $operators $path @() }
if ($IsWindows) {
    # Exercise in-memory Windows descriptors without touching AD, SMB or NTFS.
    $ids = @{
        Admins=[Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
        System=[Security.Principal.SecurityIdentifier]::new('S-1-5-18')
        OwnerRights=[Security.Principal.SecurityIdentifier]::new('S-1-3-4')
    }
    foreach ($account in @($operators) + @($plan.Machines.Values)) {
        $ids[$account] = [Security.Principal.SecurityIdentifier]::new("S-1-5-21-99-88-77-100$($ids.Count)")
    }
    foreach ($r in $rules) {
        $acl = New-HpcExchangeAcl $r $ids
        $count = if ($r.Files.Count) { 7 } else { 6 }
        if (!$acl.AreAccessRulesProtected -or @(Get-HpcExchangeAces $acl).Count -ne $count) {
            throw "Incorrect Windows ACL: $($r.Folder)"
        }
    }
} else { 'SKIP in-memory Windows access descriptors.' }
'PASS target checks, isolated directory rules, 13 unsafe inputs rejected.'
