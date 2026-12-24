#requires -Version 7.4
# Parse only local helper definitions. Never register a task or use a real credential.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$source="$PSScriptRoot/../run10/PrepareClient.ps1"
$issues=$null
$ast=[Management.Automation.Language.Parser]::ParseFile($source,[ref]$null,[ref]$issues)
if ($issues) { throw "Probe provisioner parse error: $issues" }
foreach ($definition in $ast.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.FunctionDefinitionAst] }) {
    . ([scriptblock]::Create($definition.Extent.Text))
}
function Reject-Probe([scriptblock]$Test,$Pattern) {
    try { $null=& $Test } catch {
        if ($_.Exception.Message -like $Pattern) { return }
        throw
    }
    throw "Accepted an invalid probe case: $Pattern"
}
$run='a'*32
$hash='1'*64
$base='\\CM01.hpc.test\HpcPackages$'
if ((Get-Run10ProbeSource $base $run $hash) -cne "$base\$run") { throw 'Wrong share layout.' }
foreach ($bad in 'C:\Users','\\OTHER.hpc.test\HpcPackages$',"$base\..",'\\CM01.hpc.test\HPC$','\\CM01.hpc.test\ADMIN$') {
    Reject-Probe { Get-Run10ProbeSource $bad $run $hash } '*approval*'
}
Reject-Probe { Get-Run10ProbeSource $base '../other' $hash } '*approval*'
Reject-Probe { Get-Run10ProbeSource $base $run 'untrusted' } '*approval*'
$secret=ConvertTo-SecureString ([guid]::NewGuid().ToString()) -AsPlainText -Force
$client=@{Submit=[pscredential]::new('HPCLAB\hpcsubmit',$secret);Denied=[pscredential]::new('HPCLAB\hpcdenied',$secret)}
$head=@{Verify=[pscredential]::new('HPCLAB\hpcsetup',$secret)}
Assert-Run10ProbeAccounts CL01 $client
Assert-Run10ProbeAccounts HN01 $head
Reject-Probe { Assert-Run10ProbeAccounts CL01 $head } '*credentials*'
Reject-Probe { Assert-Run10ProbeAccounts HN01 $client } '*credentials*'
Reject-Probe { Assert-Run10ProbeAccounts OPS01 $head } '*host*'
Reject-Probe { Assert-Run10ProbeAccounts CL01 @{Submit=$head.Verify;Denied=$client.Denied} } '*credential*'
$script:signature='Valid'
function Get-AuthenticodeSignature($LiteralPath) {
    [pscustomobject]@{Status=$script:signature;SignerCertificate=@{Thumbprint='b'*40}}
}
$folder=[IO.Directory]::CreateDirectory((Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))))
try {
    function Save-TestJson($Path,$Value) {
        [IO.File]::WriteAllText($Path,(ConvertTo-Json -InputObject $Value -Depth 10))
        (Get-FileHash -LiteralPath $Path).Hash.ToLowerInvariant()
    }
    $stage=$folder.FullName
    $kit="$stage/UserCheck"
    $null=[IO.Directory]::CreateDirectory("$kit/Client")
    $names=@('Common.ps1','Client/Profile.ps1','Client/Install.ps1','Client/Access.ps1','Client/Test-ClientAccess.ps1')
    $files=@(foreach ($n in $names) {
        [IO.File]::WriteAllText("$kit/$n","# $n")
        @{Path=$n;Hash=(Get-FileHash -LiteralPath "$kit/$n").Hash}
    })
    $config=Get-Content -LiteralPath "$PSScriptRoot/../sccm/examples/Client.json" -Raw | ConvertFrom-Json
    $profileHash=Save-TestJson "$kit/Client.json" $config
    $files+=@{Path='Client.json';Hash=$profileHash}
    $manifest=@{Kind='UserCheck';Id='b'*32;Files=$files}
    $kitHash=Save-TestJson "$kit/Manifest.json" $manifest
    $approval=@{RunId=$run;KitSha256=$kitHash;ProfileSha256=$profileHash}
    foreach ($n in 'Client','ClientTransport') {
        [IO.File]::WriteAllText("$stage/$n.ps1","# $n")
        $field=if ($n -eq 'Client') { 'ClientSha256' } else { 'TransportSha256' }
        $approval[$field]=(Get-FileHash -LiteralPath "$stage/$n.ps1").Hash
    }
    $pin=Save-TestJson "$stage/ClientApproval.json" $approval
    $review={ Assert-Run10ProbeBundle $stage $run $pin }
    if ((& $review) -ne 'b'*40) { throw 'Unexpected signer.' }
    Reject-Probe { Assert-Run10ProbeBundle $stage ('b'*32) $pin } '*wrong probe*'
    Reject-Probe { Assert-Run10ProbeBundle $stage $run ('c'*64) } '*unapproved*'
    $script:signature='NotSigned'
    Reject-Probe $review '*signature*'
    $script:signature='Valid'
    $path="$kit/Client/Access.ps1"
    [IO.File]::AppendAllText($path,'changed')
    Reject-Probe $review '*unapproved*'
    [IO.File]::WriteAllText($path,'# Client/Access.ps1')
    $manifest.Files[1]=$manifest.Files[0]
    $approval.KitSha256=Save-TestJson "$kit/Manifest.json" $manifest
    $pin=Save-TestJson "$stage/ClientApproval.json" $approval
    Reject-Probe $review '*duplicate*'
    $script:clean=$false
    function New-ScheduledTaskAction { param($Execute,$Argument) 'probe' }
    function Register-ScheduledTask { param($TaskName,$Action,$User,$Password,$RunLevel) }
    function Start-ScheduledTask { param($TaskName) }
    function Get-ScheduledTaskInfo { param($TaskName) @{LastTaskResult=1;LastRunTime=[datetime]::Now} }
    function Get-ScheduledTask { param($TaskName) @{State='Ready'} }
    function Unregister-ScheduledTask { param($TaskName,[switch]$Confirm) $script:clean=$true }
    function Start-Sleep { param($Seconds) }
    Reject-Probe { Test-Run10TaskLogon $client.Submit Submit $run } '*batch logon failed*'
    if (!$script:clean) { throw 'Failed logon task not removed.' }
} finally { $secret.Dispose(); $folder.Delete($true) }
'PASS client prerequisites, host and account isolation, sealed probe layout, signature/digest rejection and task cleanup.'
