#requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../run10/PrepareStation.ps1"
function Expect-Blocked([scriptblock]$Body) {
    try { $null=& $Body } catch { return }
    throw 'Expected preparation to fail closed.'
}
$run='a'*32
$policy=[pscustomobject]@{
    RunId=$run; Expires=20000; ApproveRetireA=$true; DeviceIds=[pscustomobject]@{HN01=1;CN01=2;CN02=3;OPS01=4;CL01=5;SQL01=6}
    SourceRoot='\\CM01.hpc.test\Source$'; CodeSigner='a'*40; OrderSigner='b'*40; OrderSignerSha256='f'*64
    CLeaf='5'*64; CFileSha256='6'*64; BLeaf='7'*64; DLeaf='4'*64; ELeaf='8'*64; EThumbprint='9'*40
    RootSha256=@('a'*64); IssuerSha256=@('a'*64)
    Recipients=[pscustomobject]@{HN01='1'*64; CN01='2'*64; CN02='3'*64}
}
$old=$policy.PSObject.Copy()
$old | Add-Member NoteProperty Template 'HpcTls'
Expect-Blocked { New-Run10Profiles $old $run 9000 }
$profiles=New-Run10Profiles $policy $run 9000
if ($profiles.Client.ClientAddress -cne '10.77.0.8' -or $profiles.Cluster.Management -cne 'OPS01' -or
    $profiles.Client.PSObject.Properties['Recipients']) { throw 'Wrong Run 10 profile split.' }
Expect-Blocked { New-Run10Profiles $policy $run 20000 }
Expect-Blocked { New-Run10Profiles $policy ('f'*32) 9000 }
foreach ($change in @(@('ApproveRetireA',$false),@('CodeSigner',$policy.OrderSigner),
    @('SourceRoot','\\CM01.hpc.test\HPC$'),@('IssuerSha256',@('b'*64)),@('CLeaf',$policy.ELeaf))) {
    $mutant=$policy.PSObject.Copy()
    $mutant.($change[0])=$change[1]
    Expect-Blocked { New-Run10Profiles $mutant $run 9000 }
}
$dir=[IO.Directory]::CreateTempSubdirectory().FullName
try {
    foreach ($name in 'Cluster','Client') {
        Write-HpcOnce "$dir/$name.json" $profiles.$name
        $options=@{CheckOnly=$true}
        $options["$($name)Path"]="$dir/$name.json"
        $result=& "$PSScriptRoot/../sccm/Build.ps1" @options
        if ($result.Profile -cne 'HPC8364') { throw 'Profile failed build.' }
    }
} finally { [IO.Directory]::Delete($dir,$true) }
$key=New-Run10KeyPassword
try { if ($key.Length -ne 32 -or !$key.IsReadOnly()) { throw 'Wrong CSR password.' } }
finally { $key.Dispose() }
$fixtureIds=@{HN01=1;CN01=2;CN02=3;OPS01=4;CL01=5}
$groups=@{}
$seen=@{}
function Connect-HpcSite($Site) { Assert-HpcProviderConfig $Site }
function Push-Location($Path) { if ($Path -cne 'H08:\') { throw 'Wrong site.' } }
function Pop-Location {}
function Get-CMDeviceCollection($Name) { $groups[$Name] }
function Get-CMDevice($Name) {
    [pscustomobject]@{Name=$Name; ResourceID=$fixtureIds[$Name]; IsClient=$true; IsApproved=1; IsBlocked=$false}
}
function New-CMDeviceCollection($Name,$LimitingCollectionId) {
    if ($LimitingCollectionId -ne 'SMS00001') { throw 'Wrong limiting group.' }
    $groups[$Name]=[pscustomobject]@{CollectionID='H081000'+$groups.Count}
    $groups[$Name]
}
function Add-CMDeviceCollectionDirectMembershipRule($CollectionId,$ResourceId) { $seen.Add($CollectionId,$ResourceId) }
function Invoke-CMCollectionUpdate($CollectionId) {}
function Get-CMCollectionMember($CollectionId) { $seen[$CollectionId] }
function Assert-HpcTarget($Site,$Node) {
    $dev=$Site.Devices.$Node
    if ($seen[$dev.CollectionId] -ne $fixtureIds[$Node] -or $dev.ResourceId -ne $fixtureIds[$Node]) { throw 'Wrong device.' }
}
$fixtureIds.CL01=8
Expect-Blocked { New-Run10SiteInventory $run $policy.DeviceIds }
if ($groups.Count) { throw 'Collection created before checking changed ResourceID.' }
$fixtureIds.CL01=4
Expect-Blocked { New-Run10SiteInventory $run $policy.DeviceIds }
if ($groups.Count) { throw 'Mutation before preflight.' }
$fixtureIds.CL01=5
$inventory=New-Run10SiteInventory $run $policy.DeviceIds
if ($groups.Count -ne 5 -or $inventory.Site.Devices.PSObject.Properties['CL01'] -or
    $inventory.ClientSite.Devices.CL01.ResourceId -ne 5 -or $inventory.Site.Devices.OPS01.ResourceId -ne 4) {
    throw 'Wrong enrollment split.'
}
Expect-Blocked { New-Run10SiteInventory $run $policy.DeviceIds }
Write-Host 'PASS Run 10 station policy, two package profiles, direct device collections, conflicts and CSR secret'
