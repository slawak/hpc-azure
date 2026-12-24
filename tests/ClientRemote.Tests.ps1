#requires -Version 7.4
using namespace System.Security.Cryptography
using namespace System.Security.Cryptography.X509Certificates
using namespace System.Management.Automation.Language
# Exercise dispatcher, composed scripts, CMS and ARM polling. Replace the Azure
# endpoint, certificate lookup and polling delay. No Windows store is changed.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../src/Azure.ps1"
. "$PSScriptRoot/../src/Workflow.ps1"
. "$PSScriptRoot/../src/ClientRemote.ps1"
. "$PSScriptRoot/../src/guest/Main.ps1"

function Assert-Test($Ok,$Message) { if (!$Ok) { throw $Message } }
function Expect-Error($Block,$Pattern) {
    try { & $Block } catch { if ($_.Exception.Message -like $Pattern) { return }; throw }
    throw "Expected $Pattern"
}

$folder = [IO.Directory]::CreateTempSubdirectory()
$lab = @{
    lab_id='hpc-12345678'; location='swedencentral'; resource_group='rg-client09'
    subscription_id=[guid]::NewGuid().ToString()
    sql_admin='operator'; sql_private_ip='10.77.1.10'; head_principal_id='head'
    domain_fqdn='hpc.test'; domain_netbios='HPCLAB'; admin_user='labadmin'
    private_ips=@{DC01='10.77.0.4';CA01='10.77.0.5';HN01='10.77.0.10';CL01='10.77.0.20'}
    sql_fqdn='lab.database.windows.net'; vm_names=@{}; vm_ids=@{}
}
foreach ($node in 'DC01','CA01','HN01','CN01','CN02','CL01') {
    $lab.vm_names[$node] = "lab-$node"
    $lab.vm_ids[$node] = [guid]::NewGuid().ToString()
}
$credentials = @{}
foreach ($name in 'submit','deny','setup','join','client_join','pfx','job','admin') {
    $credentials["$($name)_password"] = [guid]::NewGuid().ToString()
}
$client = @{submitSid='S-1-5-21-1-2-3-1101';denySid='S-1-5-21-1-2-3-1102'}
$ctx = @{
    Directory=$folder.FullName; Lab=$lab; HeadClientId='head-client'; Credentials=$credentials
    Journal=@{phase='v1';certs=@{v1='A'*40};pki=@{pin='B'*40;root_der='public'};client=$client;recipients=@{}}
    LocalCrl=$true; Transport=@{}
}
# A matrix independent of the production route table.
$targets = @{
    'DC01/SYSTEM'='ClientDirectory','ClientSeal','ClientDirectoryCheck','ClientGroups','ClientDisable'
    'HN01/hpcsetup'='ClientRole','ClientRemove','ClientAudit'
    'CL01/SYSTEM'='ClientJoin','ClientMember','ClientSetup','ClientCheck','ClientRoot','ClientProbe',
                  'ClientRevoked','ClientCapture','ClientNetwork','ClientCaptureEnd'
    'CL01/hpcsubmit09'='ClientKey','ClientTrustDenied','ClientTrustOk','ClientSubmit','ClientRead'
    'CL01/hpcdeny09'='ClientDenyKey','ClientReject'
}
$expectedSecrets = @{
    ClientDirectory=@{client_join_password='client_join';submit_password='submit';deny_password='deny'}
    ClientJoin=@{client_join_password='client_join'}
    ClientSubmit=@{job_password='submit'}
    ClientReject=@{job_password='deny'}
}
$keys = @{}
$certs = @{}
function New-TransportFixture($Name,$Slot,[switch]$Expired,[switch]$WrongEku) {
    $keys[$Slot] = [RSA]::Create(2048)
    $req = [CertificateRequest]::new("CN=$Name",$keys[$Slot],[HashAlgorithmName]::SHA256,[RSASignaturePadding]::Pkcs1)
    $eku = [OidCollection]::new()
    $oid = if ($WrongEku) { '1.3.6.1.5.5.7.3.1' } else { '1.3.6.1.4.1.311.80.1' }
    $null = $eku.Add([Oid]::new($oid))
    $req.CertificateExtensions.Add([X509EnhancedKeyUsageExtension]::new($eku,$false))
    $req.CertificateExtensions.Add([X509KeyUsageExtension]::new(0x30,$true))
    $days = if ($Expired) { -1 } else { 2 }
    $certs[$Slot] = $req.CreateSelfSigned([datetimeoffset]::UtcNow.AddDays(-2),[datetimeoffset]::UtcNow.AddDays($days))
}

function Read-TestConfig($Properties) {
    $scriptText = $Properties.source.script
    $errors = $null
    $ast = [Parser]::ParseInput($scriptText,[ref]$null,[ref]$errors)
    Assert-Test (!$errors) "Invalid composed script $errors"
    $definitions = $ast.FindAll({param($item) $item -is [FunctionDefinitionAst]},$true).Name
    $encoded = [regex]::Match($scriptText,'FromBase64String\("([a-zA-Z0-9+/=]+)"\)').Groups[1].Value
    $json = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($encoded))
    $cfg = $json | ConvertFrom-Json
    $action = $cfg.action
    foreach ($password in $credentials.Values) {
        Assert-Test (!$scriptText.Contains($password) -and !$json.Contains($password)) "Secret in script $action"
    }
    $withSecret = $expectedSecrets.ContainsKey($action)
    Assert-Test ($withSecret -eq $scriptText.StartsWith('param([string]$Envelope')) "Envelope binding $action"
    Assert-Test ($withSecret -eq $Properties.ContainsKey('protectedParameters')) "Unexpected protected parameters $action"
    if ($action -eq 'Transport') { return $cfg }
    Assert-Test ($cfg.request -cmatch '^[a-f0-9]{32}\z' -and $cfg.local_crl -and $cfg.ca_thumbprint -ceq $ctx.Journal.pki.pin) 'Missing request/PKI binding'
    Assert-Test (!($cfg.PSObject.Properties.Name -match 'password|pfx|sql_admin|sql_fqdn|head_principal_id|head_client_id|admin_user')) 'Extra config data'
    Assert-Test ($scriptText -match '(?m)^Start-ClientRequest -Config \$config' -and
        $scriptText -notmatch '(?m)^Start-GuestRequest -Config ') 'Wrong entry point'
    $required = switch ($action) {
        { $_ -in 'ClientKey','ClientDenyKey' } { 'Get-ClientRecipient' }
        { $_ -in 'ClientDirectory','ClientSeal','ClientDirectoryCheck','ClientGroups','ClientDisable','ClientJoin','ClientMember' } {
            'Invoke-ClientDirectory';'Sync-ForestDelegation';'Get-LabMemberSid';'Assert-LabFreshComputer'
        }
        { $_ -in 'ClientRole','ClientAudit','ClientRemove','ClientSubmit','ClientRead','ClientReject' } {
            'Invoke-ClientJobs';'Wait-LabHpc';'Test-LabJobCacheDisabled';'Import-LabHpcCommands'
        }
        { $_ -in 'ClientSetup','ClientCheck','ClientTrustDenied','ClientTrustOk','ClientSubmit','ClientRead','ClientReject' } {
            'Invoke-ClientSetup';'Assert-ClientUtilities';'Get-HpcSetupMedia';'Confirm-GuestCertificateValidation'
        }
        { $_ -in 'ClientRoot','ClientProbe','ClientRevoked' } {
            'Invoke-ClientTrust';'Test-LabLocalCrlLeaf';'Assert-LabPkiChain';'Get-GuestWorkPath'
        }
        { $_ -in 'ClientCapture','ClientNetwork','ClientCaptureEnd' } { 'Invoke-ClientNetwork' }
    }
    foreach ($fn in @($required) + 'Get-ClientRoute','Assert-ClientToken','Start-ClientRequest','Read-GuestEnvelope') {
        Assert-Test ($fn -cin $definitions) "$action missing $fn"
    }
    Assert-Test ('Invoke-LabIssue' -notin $definitions -and 'Add-LabMachineKey' -notin $definitions) 'CA or PFX code in client dispatch'
    return $cfg
}

function Test-Envelope($Properties,$Config) {
    $action = $Config.action
    $personal = $action -in 'ClientSubmit','ClientReject'
    $scope = if ($personal) { 'CurrentUser' } else { 'LocalMachine' }
    $slot = switch ($action) {
        'ClientSubmit' { 'CL01/ClientKey' }
        'ClientReject' { 'CL01/ClientDenyKey' }
        default { "$($Config.node)/Transport" }
    }
    $fixture = $certs[$slot]
    Assert-Test ($Properties.protectedParameters.Count -eq 1 -and $Properties.protectedParameters[0].name -ceq 'Envelope' -and
        $Config.transportSlot -ceq $slot -and $Config.recipient -ceq $fixture.Thumbprint) "Wrong CMS recipient $action"
    function Get-Item($LiteralPath) {
        Assert-Test ($LiteralPath -ceq "Cert:\$scope\My\$($fixture.Thumbprint)") 'Wrong certificate store'
        return $fixture
    }
    $cipher = $Properties.protectedParameters[0].value
    $cms = [Pkcs.EnvelopedCms]::new()
    $cms.Decode([Convert]::FromBase64String($cipher))
    Assert-Test ($cms.RecipientInfos.Count -eq 1 -and
        $cms.ContentEncryptionAlgorithm.Oid.Value -ceq '2.16.840.1.101.3.4.1.42') 'Unexpected CMS parameters'
    if ($personal) {
        $other = Protect-LabPayload ([Convert]::ToBase64String($certs.replaced.RawData)) @{request='unexpected'}
        Expect-Error { Read-GuestEnvelope $other $Config.recipient -CurrentUser } '*CMS recipient*'
    }
    $payload = Read-GuestEnvelope $cipher $Config.recipient -CurrentUser:$personal
    $fields = $expectedSecrets[$action]
    Assert-Test ($payload.request -ceq $Config.request -and
        @($payload.PSObject.Properties).Count -eq ($fields.Count + 1)) 'Wrong envelope fields or request ID'
    foreach ($field in $fields.Keys) {
        $value = $payload.$field
        try {
            Assert-Test ($value -is [securestring] -and $value.IsReadOnly() -and
                [pscredential]::new('test',$value).GetNetworkCredential().Password -ceq $credentials[$fields[$field] + '_password']) "Wrong protected value $field"
        } finally { $value.Dispose() }
    }
}

$sim = @{mode='';puts=0;deletes=0;reply=$null;seen=@{}}
function Start-Sleep {}
function Invoke-LabArm($Method,$Uri,$Subscription,$Body,[switch]$AllowMissing) {
    Assert-Test ($Subscription -eq $lab.subscription_id) 'Cross-subscription request'
    if ($Uri -notmatch '/runCommands/') {
        $node = [regex]::Match($Uri,'/virtualMachines/lab-(\w+)\?').Groups[1].Value
        $id = $lab.vm_ids.$node
        if ($sim.mode -eq "replace-$node") { $id=[guid]::NewGuid().ToString() }
        return @{properties=@{vmId=$id;osProfile=@{computerName=$node};provisioningState='Succeeded'}}
    }
    if ($Method -eq 'DELETE') { $sim.deletes++; $sim.reply=$null; return }
    if ($Method -eq 'GET') { return $sim.reply }
    Assert-Test ($Method -eq 'PUT') 'Unexpected request'
    $sim.puts++
    $props = $Body.properties
    $cfg = Read-TestConfig $props
    $action = $cfg.action
    $node = $cfg.node
    Assert-Test ($Uri.StartsWith((Get-LabVmUri $lab $node) + '/runCommands/hpc-' + $action.ToLowerInvariant() + '-')) 'Wrong VM or action'
    $account = 'SYSTEM'
    if ($action -ne 'Transport') {
        $target = @($targets.Keys | Where-Object { $action -cin $targets[$_] })
        Assert-Test ($target.Count -eq 1 -and $target[0].StartsWith("$node/")) 'Unexpected route'
        $account = $target[0].Split('/')[1]
        $sim.seen[$action]=$true
    }
    if ($account -eq 'SYSTEM') {
        Assert-Test (!$props.ContainsKey('runAsUser') -and !$props.ContainsKey('runAsPassword')) 'Credentials on SYSTEM action'
    } else {
        $name = @{hpcsetup='setup';hpcsubmit09='submit';hpcdeny09='deny'}[$account]
        Assert-Test ($props.runAsUser -ceq "HPCLAB\$account" -and
            $props.runAsPassword -ceq $credentials["$($name)_password"]) "Wrong RunAs credentials for $action"
    }
    if ($expectedSecrets[$action]) { Test-Envelope $props $cfg }
    if ($action -eq 'Transport') {
        $data = @{der=[Convert]::ToBase64String($certs["$node/Transport"].RawData)}
    } else {
        $sid = @{SYSTEM='S-1-5-18';hpcsubmit09=$client.submitSid;hpcdeny09=$client.denySid;hpcsetup='S-1-5-21-1-2-3-1200'}[$account]
        $result = @{ready=$true}
        if ($action -eq 'ClientGroups') { $result.groupSids = @('S-1-5-21-1-2-3-513') }
        if ($action -in 'ClientRole','ClientRemove','ClientAudit') {
            Assert-Test ('S-1-5-21-1-2-3-513' -in $cfg.groupSids) 'Missing DC group evidence'
        }
        if ($action -in 'ClientKey','ClientDenyKey') {
            $slot = if ($sim.mode -eq 'otherKey') { 'CL01/ClientDenyKey' }
                    elseif ($sim.mode -in 'replaced','wrongEku','expired') { $sim.mode } else { "CL01/$action" }
            $result.der = [Convert]::ToBase64String($certs[$slot].RawData)
        }
        if ($action -eq 'ClientRead') {
            $result.receipt = @{ready=$true;jobName=$cfg.jobName;jobId=$cfg.jobId}
            $result.origin = @{jobName=$cfg.jobName;processId=44;startUnix=1700000000;endUnix=1700000001}
        }
        $data = @{request=$cfg.request;sid=$sid;result=$result}
        switch ($sim.mode) {
            'sid' { $data.sid = 'S-1-5-21-1-2-3-500' }
            'replay' { $data.request = [guid]::NewGuid().ToString('N') }
            'foreign' { $node = 'CN02' }
            'action' { $action = 'ClientJoin' }
            'notReady' { $result.ready = $false }
            'string' { $result.ready = 'true' }
        }
    }
    $json = @{node=$node;action=$action;data=$data} | ConvertTo-Json -Compress -Depth 8
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json))
    Assert-Test ($encoded.Length -le 3700) 'Oversized reply'
    $view = @{executionState='Succeeded';exitCode=0;output="LAB_RESULT:$encoded"}
    $sim.reply = [pscustomobject]@{properties=[pscustomobject]@{provisioningState='Succeeded';instanceView=[pscustomobject]$view}}
}

try {
    foreach ($slot in 'DC01/Transport','CL01/Transport','CL01/ClientKey','CL01/ClientDenyKey') {
        $node,$action = $slot.Split('/')
        New-TransportFixture "$action-$($lab.lab_id)-$node" $slot
    }
    $subject = "ClientKey-$($lab.lab_id)-CL01"
    New-TransportFixture $subject 'replaced'
    New-TransportFixture $subject 'expired' -Expired
    New-TransportFixture $subject 'wrongEku' -WrongEku
    Assert-LabAzureInventory $lab
    $sim.mode = 'replace-CL01'
    Expect-Error { Assert-LabAzureInventory $lab } '*CL01*reconcile*'
    Expect-Error { Assert-LabAzureInventory ($lab | ConvertTo-Json | ConvertFrom-Json) } '*CL01*reconcile*'
    $job = @{jobName="run09-v1-Pin1-$([guid]::NewGuid().ToString('N'))";mode='Pin1';jobId=1}
    foreach ($mode in 'expired','wrongEku','otherKey') {
        $sim.mode = $mode
        Expect-Error { Invoke-ClientCommand $ctx CL01 ClientSubmit $job } '*transport identity*'
        Assert-Test (!$ctx.Journal.recipients.Count -and !$ctx.Transport.Count) 'Unverified key persisted'
    }
    $sim.mode=''
    foreach ($target in $targets.Keys) {
        $node,$account = $target.Split('/')
        foreach ($action in $targets[$target]) {
            $fields = switch ($action) {
                'ClientRoot' { @{ca_der='public';crl_der='crl';crl_number=1} }
                { $_ -in 'ClientProbe','ClientRevoked' } { @{generation='clientprobe';leaf_der='public';leaf_thumbprint='D'*40;crl_number=1} }
                'ClientNetwork' { @{processId=44;startUnix=1700000000;endUnix=1700000001} }
                'ClientReject' { @{jobName="run09-v1-Reject-$([guid]::NewGuid().ToString('N'))"} }
                { $_ -in 'ClientRead','ClientAudit','ClientSubmit' } { $job }
                default { @{} }
            }
            $result = Invoke-ClientCommand $ctx $node $action $fields
            Assert-Test ($result.ready) "Missing result $action"
            if ($action -eq 'ClientRead') {
                Assert-Test ($result.origin.processId -eq 44 -and $result.receipt.jobName -ceq $job.jobName) 'Read result shape changed'
            }
            Expect-Error { Invoke-ClientCommand $ctx CN01 $action $fields } '*Wrong Run 09*'
        }
    }
    Assert-Test ($sim.seen.Count -eq 25 -and $ctx.Journal.recipients.Count -eq 4) 'Incomplete route/recipient coverage'
    foreach ($slot in $ctx.Journal.recipients.Keys) {
        Assert-Test ($ctx.Journal.recipients[$slot] -ceq $certs[$slot].Thumbprint) 'Unexpected pinned key'
    }
    $ctx.Transport['CL01/ClientKey'] = [Convert]::ToBase64String($certs.replaced.RawData)
    Expect-Error { Invoke-ClientCommand $ctx CL01 ClientSubmit $job } '*transport identity*'
    $ctx.Transport.Clear()
    $sim.mode='replaced'
    Expect-Error { Invoke-ClientCommand $ctx CL01 ClientSubmit $job } '*transport identity*'
    foreach ($mode in 'sid','replay','string','notReady','foreign','action') {
        $sim.mode=$mode
        $message = if ($mode -in 'action','foreign') { '*response mismatch*' } else { '*Unexpected client result*' }
        Expect-Error { Invoke-ClientCommand $ctx CL01 ClientRead $job } $message
    }
    $sim.mode=''
    $count=$sim.puts
    Expect-Error { Invoke-ClientCommand $ctx CL01 ClientSubmit @{pfx='forbidden'} } '*arguments*'
    Expect-Error { Invoke-ClientCommand $ctx CL01 ClientRead @{jobName=$job.jobName} } '*arguments*'
    Expect-Error { Invoke-ClientCommand $ctx CL01 clientread $job } '*Unsupported*'
    Expect-Error { Invoke-ClientCommand $ctx CL01 ClientUnknown } '*Unsupported*'
    Expect-Error { Invoke-GuestCommand $ctx CL01 @{action='Stage'} } '*dispatcher*'
    Expect-Error { Invoke-GuestCommand $ctx HN01 @{action='ClientRole'} } '*dispatcher*'
    $client.submitSid=''
    Expect-Error { Invoke-ClientCommand $ctx CL01 ClientRead $job } '*identity missing*'
    $client.closing=$true
    Expect-Error { Invoke-ClientCommand $ctx HN01 ClientRole } '*Cleanup only*'
    foreach ($pair in 'HN01/ClientRemove','DC01/ClientDisable','CL01/ClientCaptureEnd') {
        $node,$action=$pair.Split('/')
        $sim.mode = "replace-$node"
        Expect-Error { Invoke-ClientCommand $ctx $node $action } '*reconcile*'
    }
    $ctx.LocalCrl=$false
    Expect-Error { Invoke-ClientCommand $ctx DC01 ClientDirectory } '*Wrong Run 09*'
    Assert-Test ($count -eq $sim.puts -and $sim.puts -eq $sim.deletes) 'Invalid request sent or cleanup incomplete'
    $saved = Get-Content -Raw (Join-Path $ctx.Directory state.json)
    foreach ($secret in $credentials.Values) { Assert-Test (!$saved.Contains($secret)) 'Plaintext journal credential' }
    Write-Host 'PASS 25 client routes, guest dependencies, targeted RunAs, CMS round trips, recipient pins, replay and identity guards'
} finally {
    foreach ($cert in $certs.Values) { $cert.Dispose() }
    foreach ($key in $keys.Values) { $key.Dispose() }
    $folder.Delete($true)
}
