#requires -Version 5.1
# Disposable CI fixture from Envelope.Tests.ps1. No domain, key store or MCM access.
param([Parameter(Mandatory)][string]$Fixture)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if ($PSVersionTable.PSEdition -ne 'Desktop') { throw 'Requires Windows PowerShell.' }
. "$PSScriptRoot/../Operations/Envelope.ps1"
. "$PSScriptRoot/../ConfigMgr/Rollout.ps1"
$data=Read-HpcJson $Fixture
$cert=[Security.Cryptography.X509Certificates.X509Certificate2]::new(
    [Convert]::FromBase64String($data.Pfx),'test-only',[Security.Cryptography.X509Certificates.X509KeyStorageFlags]::UserKeySet)
try {
    $order=Unprotect-HpcOrder -Envelope $data.Message -Recipient $cert -SignerSha256 $data.Signer
    if ($order.Id -cne $data.Expected -or $order.Inner.Label -cne "Test $([char]0xE4)") { throw 'Cross-engine mismatch.' }
} finally { $cert.Dispose() }
$sample = (Resolve-Path "$PSScriptRoot/../examples/Cluster.json").Path
$null = & "$PSScriptRoot/../Build.ps1" -ClusterPath $sample -CheckOnly
$client = & "$PSScriptRoot/../Build.ps1" -ClientPath "$PSScriptRoot/../examples/Client.json" -CheckOnly
if (($client.Packages -join ',') -cne 'Client') { throw 'Wrong client package list.' }
'PASS Windows PowerShell 5.1 standalone client preflight.'
$c = Read-HpcJson $sample
$r = [pscustomobject]@{
    Id='a'*32; Cluster=$c.Name; Build='6.3.8364.0'
    Setup=@{Revision='b'*64}; Management=@{Revision='c'*64}; Operations=@{Revision='d'*64}
}
$g = [pscustomobject]@{
    Name=$c.Name;Id='a'*32;Source='SelfSigned';Trust='SelfSigned';Thumbprint='b'*40;LeafSha256='c'*64
}
$p=New-HpcPlan $c $r Install $g
foreach ($step in $p.Steps) { $step | Add-Member NoteProperty OrderSha256 ('d'*64) }
$path="$Fixture.plan"
Write-HpcOnce $path $p
$plan=Read-HpcApprovedPlan $c $r $path (Get-HpcDigest $path)
if ($plan.Steps.Count -ne 16) { throw 'Native plan mismatch.' }
'PASS Windows PowerShell 5.1 decrypts PS 7 CMS and executes package preflight and plan approval.'
