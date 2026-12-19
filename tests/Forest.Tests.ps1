# Tests computer delegation flow with in-memory doubles. Never invoke actual AD or disk cmdlets.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/../src/guest/Forest.ps1"

function Assert-True($ok,$note) { if (!$ok) { throw $note } }
function Expect-Error([scriptblock]$Block,$Pattern) {
    try { & $Block } catch { if ($_.Exception.Message -like $Pattern) { return }; throw }
    throw "Expected $Pattern"
}

$config = @{lab_id='test-dc'}
$metadata = @{name='test-dc-dc01';storageProfile=@{
    dataDisks=@(@{name='disk-test-dc-adds';lun=0;diskSizeGB=32;caching='None'})
}}
$candidate = @{Number=2;Size=32GB;IsBoot=$false;IsSystem=$false;PartitionStyle='RAW';IsReadOnly=$false}
$drive = @{Index=2;InterfaceType='SCSI';SCSILogicalUnit=0}
Assert-ForestDisk $config $metadata $candidate $drive
foreach ($field in 'IsBoot','IsSystem','IsReadOnly') {
    $changed=$candidate.Clone()
    $changed[$field]=$true
    Expect-Error { Assert-ForestDisk $config $metadata $changed $drive } '*fresh SCSI*'
}
$candidate.PartitionStyle='GPT'
Expect-Error { Assert-ForestDisk $config $metadata $candidate $drive } '*fresh SCSI*'
$candidate.PartitionStyle='RAW'
$drive.SCSILogicalUnit=1
Expect-Error { Assert-ForestDisk $config $metadata $candidate $drive } '*fresh SCSI*'
$drive.SCSILogicalUnit=0
$metadata.storageProfile.dataDisks[0].caching='ReadWrite'
Expect-Error { Assert-ForestDisk $config $metadata $candidate $drive } '*Azure data disk*'

# Dry-run promotion with a local receipt and in-memory role/disk doubles.
function Initialize-ForestDisk { param($Config) $promotion.disk=$true }
function Install-WindowsFeature {
    param($Name,[switch]$IncludeManagementTools)
    Assert-True ($promotion.disk -and $Name -contains 'AD-Domain-Services' -and
        $Name -contains 'DNS' -and $IncludeManagementTools) 'Wrong role settings'
    return @{Success=$true;RestartNeeded='No'}
}
function Import-Module { param($Name) }
function Install-ADDSForest {
    param($DomainName,$DomainNetbiosName,$InstallDns,$CreateDnsDelegation,$DatabasePath,$LogPath,$SysvolPath,
        $SafeModeAdministratorPassword,$NoRebootOnCompletion,$Force,$ErrorAction)
    Assert-True ($DomainName -eq 'hpc.test' -and $DomainNetbiosName -eq 'HPCLAB' -and
        $InstallDns -and !$CreateDnsDelegation -and $NoRebootOnCompletion -and
        $SafeModeAdministratorPassword -is [securestring] -and
        $DatabasePath -eq 'F:\NTDS' -and $LogPath -eq 'F:\NTDSLogs' -and $SysvolPath -eq 'F:\SYSVOL') 'Promotion parameters'
    if ($promotion.fail) { throw 'injected unreconciled promotion' }
}
$promotion=@{disk=$false;fail=$false}
$sentinel=[guid]::NewGuid().ToString()
$private=@{dsrm_password=(ConvertTo-SecureString $sentinel -AsPlainText -Force)}
foreach ($fail in $false,$true) {
    $file=[IO.Path]::GetTempFileName()
    try {
        $promotion.fail=$fail
        if ($fail) { Expect-Error { Install-ForestRoot $config $private $file '123' } '*unreconciled*' }
        else { Install-ForestRoot $config $private $file '123' }
        $json = Get-Content -Raw -LiteralPath $file
        $record = $json | ConvertFrom-Json
        Assert-True ($record.boot -eq '123' -and $record.completed -eq (!$fail) -and
            !$json.Contains($sentinel)) 'Unexpected receipt'
    } finally { Remove-Item -LiteralPath $file -Force }
}

$stub=@{quota=10;users=@{};ou=$null;delegated=$false;writes=0;computers=@()}
function Get-ADObject { param($Server,$Identity,$Properties) return @{'ms-DS-MachineAccountQuota'=$stub.quota} }
function Set-ADObject {
    param($Server,$Identity,$Replace)
    $stub.quota=$Replace['ms-DS-MachineAccountQuota']
    $stub.writes++
}
function Get-ADOrganizationalUnit {
    param($Server,$Identity,$Properties,$SearchBase,$SearchScope,$LDAPFilter)
    if ($stub.ou) { return $stub.ou }
}
function New-ADOrganizationalUnit {
    param($Server,$Name,$Path,$Description,$ProtectedFromAccidentalDeletion)
    Assert-True ($ProtectedFromAccidentalDeletion -and $Name -eq 'HPC' -and $Path -eq 'DC=hpc,DC=test') 'Wrong OU'
    $stub.ou = @{Description=$Description}
    $stub.writes++
}
function Get-ADUser {
    param($Server,$LDAPFilter,$Properties)
    $key=($LDAPFilter -replace '^\(sAMAccountName=|\)$','')
    if ($stub.users[$key]) { return $stub.users[$key] }
}
function New-ADUser {
    param($Server,$Name,$SamAccountName,$Path,$Description,$UserPrincipalName,$AccountPassword,
        $Enabled,$ChangePasswordAtLogon,$AccountExpirationDate)
    Assert-True ($AccountPassword -is [securestring]) 'Expected secured AD password'
    if ($Name -eq 'hpcjoin') {
        Assert-True ($AccountExpirationDate -gt (Get-Date) -and $AccountExpirationDate -le (Get-Date).AddDays(1)) 'Expected limited join window'
    }
    $stub.users[$Name]=@{
        DistinguishedName="CN=$Name,$Path";UserPrincipalName=$UserPrincipalName;Description=$Description
        Enabled=$Enabled;PrimaryGroupID=513;MemberOf=@();SID=$Name
    }
    $stub.writes++
}
function Sync-ForestDelegation {
    param($Action,$Ou,$Sid)
    Assert-True ($Sid -eq 'hpcjoin' -and $Ou -eq 'OU=HPC,DC=hpc,DC=test') 'Unexpected delegation'
    if ($Action -ne 'DirectoryCheck') { $stub.delegated=$Action -eq 'Directory';$stub.writes++ }
    elseif ($stub.delegated) { throw 'Unexpected delegation.' }
}
function Get-ADComputer { param($Server,$SearchBase,$Filter) $stub.computers }
function Disable-ADAccount {
    param($Server,$Identity,$Confirm)
    Assert-True ($Identity -eq $stub.users.hpcjoin.DistinguishedName) 'Wrong disable target'
    $stub.users.hpcjoin.Enabled=$false
    $stub.writes++
}
$secrets=@{}
foreach ($key in 'setup_password','job_password','join_password') {$secrets[$key]=ConvertTo-SecureString ([guid]::NewGuid().ToString()) -AsPlainText -Force}
foreach ($attempt in 1,2) {
    $ready = Invoke-ForestDirectory Directory $config $secrets
    Assert-True ($ready.ready -and !$ready.sealed -and $stub.users.Count -eq 3 -and $stub.quota -eq 0 -and $stub.delegated) 'Directory setup'
}
Expect-Error { Invoke-ForestDirectory Seal $config } '*three member*'
$stub.computers = @(foreach ($name in 'HN01','CN01','CN02') {
    @{Name=$name;Enabled=$true;DNSHostName="$name.hpc.test";DistinguishedName="CN=$name,OU=HPC,DC=hpc,DC=test"}
})
$stub.computers[2].Enabled=$false
Expect-Error { Invoke-ForestDirectory Seal $config } '*unexpected AD computer*'
$stub.computers[2].Enabled=$true
foreach ($attempt in 1,2) {
    $sealed = Invoke-ForestDirectory Seal $config
    Assert-True ($sealed.ready -and $sealed.sealed -and !$stub.delegated -and !$stub.users.hpcjoin.Enabled) 'Seal did not close join'
}
$writes=$stub.writes
$check = Invoke-ForestDirectory DirectoryCheck $config
Assert-True ($check.ready -and $writes -eq $stub.writes) 'Read-only verification'
$stub.users.hpcjob.MemberOf=@('unexpected')
Expect-Error { Invoke-ForestDirectory DirectoryCheck $config } '*hpcjob account*'
$stub.users.hpcjob.MemberOf=@()
$stub.users.hpcjob.PrimaryGroupID=512
Expect-Error { Invoke-ForestDirectory DirectoryCheck $config } '*hpcjob account*'
$stub.users.hpcjob.PrimaryGroupID=513
$stub.quota=10
Expect-Error { Invoke-ForestDirectory DirectoryCheck $config } '*quota*'
$stub.quota=0
$stub.users.hpcjoin.Enabled=$true
Expect-Error { Invoke-ForestDirectory DirectoryCheck $config } '*remains enabled*'
$stub.users.hpcjoin.Enabled=$false
Expect-Error { Invoke-ForestDirectory Directory $config $secrets } '*already disabled*'
Write-Host 'PASS AD disk guards, promotion receipt, isolated OU, users, quota, temporary join, sealing and read-only checks'
