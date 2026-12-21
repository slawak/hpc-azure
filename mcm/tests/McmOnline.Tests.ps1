#requires -Version 7.4
# Offline only. Exercise the public approval and the actual controller with synthetic guest replies.
using namespace System.Security.Cryptography
using namespace System.Security.Cryptography.X509Certificates
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/Fixtures.ps1"
. "$PSScriptRoot/../agent/sandbox/Sandbox.ps1"
. "$PSScriptRoot/../agent/Workflow.ps1"
. "$PSScriptRoot/../agent/Online.ps1"

$catalog=Get-McmDownloadCatalog
$schedule=@(Get-McmSiteSchedule)
if ($schedule.IndexOf('CM01/Prerequisites') -lt 0 -or
    $schedule.IndexOf('CM01/Media/Site') -le $schedule.IndexOf('CM01/Prerequisites') -or
    $schedule.IndexOf('CM01/Site') -le $schedule.IndexOf('CM01/Media/Site')) {
    throw 'Install ODBC before Setup Downloader and acquire the baseline before site setup.'
}
if ($catalog.Count -ne 7) { throw 'Expected seven pinned download inputs.' }
if ($catalog.Sql.File -cne 'SQLServer2022-x64-ENU.iso' -or
    !$catalog.Sql.Uri.EndsWith('/'+$catalog.Sql.File,[StringComparison]::Ordinal)) {
    throw 'Require direct SQL evaluation ISO acquisition.'
}
foreach ($entry in $catalog.Values) {
    if ($entry.Uri -cnotmatch '^https://(download\.microsoft\.com|cdn\.powershellgallery\.com|www\.7-zip\.org)/[a-zA-Z0-9._/-]+$' -or
        $entry.Hash -cnotmatch '^[a-f0-9]{64}$' -or $entry.File -cnotmatch '^[\w.-]+$') { throw 'Invalid download catalog.' }
}
Assert-Blocked { Get-McmRemoteIdentity SQL01 SignPackage } 'authorized'
Assert-Blocked { Get-McmRemoteIdentity HN01 Acquire } 'authorized'
Assert-Blocked { Get-McmAcquisitionTarget SQL01 Site } 'target'
Assert-Blocked { Get-McmAcquisitionTarget CM01 '../x' } 'target'
Assert-Blocked { Get-McmAcquisitionTarget CM01 SqlModule } 'target'
foreach ($action in 'SignPackage','Acquire') {
    $null=[scriptblock]::Create((New-McmGuestSource @{Action=$action;Payload=@{}}))
}
$media=@{Schema=2;VmEvaluation=$true;TrustLabSigner=$true;AllowUnsignedLabScripts=$false
    AcceptLicenseTerms=$true;ApproveTemporarySqlAdmin=$true;ExerciseRollback=$false;SelfSignedV1=$false;Retire=$false
    Recipe=(Get-FileHash "$PSScriptRoot/../agent/Online.ps1").Hash}
Assert-McmApproval $media 0
foreach ($key in $media.Keys | Where-Object { $media[$_] -is [bool] }) {
    $bad=$media.Clone()
    $bad[$key]=!$bad[$key]
    Assert-Blocked { Assert-McmApproval $bad 0 } 'approval'
}
$bad=$media.Clone();$bad.Recipe='0'*64
Assert-Blocked { Assert-McmApproval $bad 0 } 'recipe'
$bad=$media.Clone();$bad.Blobs=@{}
Assert-Blocked { Assert-McmApproval $bad 0 } 'inputs'

$root=[IO.Directory]::CreateTempSubdirectory('h08-online-').FullName
if ($IsWindows) {
    function Write-LocalHpcFile($Path,$Content) { [IO.File]::WriteAllText($Path,$Content) }
    function Assert-OperatorPrivate($Path) { if (!(Test-Path $Path)) { throw 'Missing test file.' } }
}
$paths=@{Work=$root;Inventory="$root/inventory.json";Media="$root/media.json";Runtime="$root/runtime"}
$tf=New-TestInventory
$now=[datetimeoffset]::UtcNow
$run=[guid]::NewGuid().ToString('N')
$keyPair=[RSA]::Create(2048)
try {
    Write-LocalHpcFile $paths.Inventory ($tf | ConvertTo-Json -Depth 8)
    Write-LocalHpcFile $paths.Media ($media | ConvertTo-Json)
    $manifest=@{subscriptionId=$tf.lab.value.subscription_id;labId=$tf.lab.value.lab_id;runId=$run
        expiresUtc=$now.AddHours(5).ToUnixTimeSeconds();mediaSha256=(Get-FileHash $paths.Media).Hash}
    $ctx=New-McmRunContext $paths $manifest
    if ($ctx.Package.Revision -ne 'pending' -or !$ctx.Package.Plan.Signed) { throw 'Premature package.' }
    $req=[CertificateRequest]::new("CN=H08-$run",$keyPair,[HashAlgorithmName]::SHA256,[RSASignaturePadding]::Pkcs1)
    $oids=[OidCollection]::new()
    $null=$oids.Add([Oid]::new('1.3.6.1.5.5.7.3.3'))
    $req.CertificateExtensions.Add([X509EnhancedKeyUsageExtension]::new($oids,$false))
    $cert=$req.CreateSelfSigned($now.AddMinutes(-3),$now.AddDays(1))
    $expectedThumb=$cert.Thumbprint
    $fake=@{ready=$true;PublicDer=[Convert]::ToBase64String($cert.RawData);Signer=Get-McmDigest $cert.RawData
        Digests=[Convert]::ToBase64String([RandomNumberGenerator]::GetBytes(14*32))}
    $wrong=$fake.Clone();$wrong.Signer='0'*64
    Assert-Blocked { New-McmAgentPackage $ctx $wrong } 'receipt'
    $wrong=$fake.Clone();$wrong.Digests='AA=='
    Assert-Blocked { New-McmAgentPackage $ctx $wrong } 'digest'
    $seen=@{signed=0;downloads=0;trust=0;package=0;drift=$true}
    function Invoke-McmBootstrap($Context,$Node) {}
    function Invoke-McmRemote($Context,$Node,$Action,$Payload) {
        $null=Get-McmRemoteIdentity $Node $Action
        $reply=@{ready=$true;reboot=$false}
        switch ($Action) {
            SignPackage {
                if ($Payload.Files.Count -ne 14 -or $Payload.Files.Contains('Manifest.json')) { throw 'Signing inputs.' }
                $seen.signed++
                return [pscustomobject]$fake
            }
            Publisher {
                if (!$Payload.TrustLabSigner -or $Payload.Signer -cne $fake.Signer) { throw 'Publisher mismatch.' }
                $seen.trust++;$reply.signer=$fake.Signer
            }
            Media { throw 'Unexpected blob handoff.' }
            Acquire {
                $null=Get-McmAcquisitionTarget $Node $Payload.Name
                if ($Payload.Count -ne 1) { throw 'No caller-supplied URLs.' }
                $seen.downloads++
                $reply.Name=$Payload.Name
                $reply.Tree=if ($seen.drift -and $Node -eq 'SQL01') {'B'*64} else {'A'*64}
            }
            Sql { if ($Payload.MediaSha256 -cne 'A'*64) { throw 'Unbound SQL.' } }
            SqlTls { $reply.certificate=$fake.PublicDer; $reply.sha256=$fake.Signer }
            Boundary { $reply.clientHash='b'*64 }
            Validate { $reply.resourceIds=@{CN01=1;CN02=2;SQL01=3;HN01=4} }
            Shares { $reply.ok=$true;$reply.RunId=$Context.Manifest.runId }
            Package {
                $seen.package++
                if (!$Payload.Signed -or !$Payload.LocalSigner -or $Payload.Files.Count -ne 2 -or
                    $Payload.Thumbprint -cne $expectedThumb) { throw 'Invalid package.' }
                $reply.Revision=$Payload.Revision
            }
        }
        [pscustomobject]$reply
    }
    Assert-Blocked { Initialize-McmAgentSite $ctx } 'mismatched SQL'
    $seen.drift=$false
    $ctx=New-McmRunContext $paths $manifest
    Initialize-McmAgentSite $ctx
    $again=New-McmRunContext $paths $manifest
    Initialize-McmAgentSite $again
    if ($again.Package.Revision -cne $ctx.Package.Revision -or $again.Package.Revision -cnotmatch '^[a-f0-9]{64}$' -or
        $seen.signed -ne 1 -or $seen.trust -ne 5 -or $seen.downloads -ne 6 -or $seen.package -ne 1) { throw 'Replay mismatch.' }
    Write-Host 'PASS VM evaluation approval, download boundaries, replay, SQL comparison and CM01 signature binding'
} finally {
    $keyPair.Dispose()
    if (Get-Variable cert -ErrorAction SilentlyContinue) { $cert.Dispose() }
    [IO.Directory]::Delete($root,$true)
}
