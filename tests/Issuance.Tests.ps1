#requires -Version 7.4
# Exercise real RSA, signed PKCS#10, X.509 parsing and receipt files. Only AD CS and the DC are simulated.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../src/Certificates.ps1"
. "$PSScriptRoot/../src/guest/RequestPolicy.ps1"
. "$PSScriptRoot/../src/guest/Issuance.ps1"

function Assert-Blocked {
    param([scriptblock]$Operation,[string]$Expected)
    try { $null = & $Operation }
    catch {
        if ($_.Exception.Message -like $Expected) { return }
        throw
    }
    throw "Expected rejection matching $Expected"
}

function Get-LabIssueExtensions($Info,$Id) {
    if ($Id -ne 73 -or $sim.disposition -ne 5) { throw 'Wrong pending readback target' }
    return $sim.readback.Clone()
}
function Set-LabPendingExtension($Info,$Id,$Extension,$Path) {
    if ($Id -ne 73 -or $sim.disposition -ne 5 -or $sim.approved) { throw 'Wrong extension target' }
    $bytes = [IO.File]::ReadAllBytes($Path)
    if ($Extension.oid -eq '2.5.29.19') {
        if ($Extension.flags -ne 1 -or [BitConverter]::ToString($bytes) -ne '30-00') { throw 'Wrong end entity' }
    } elseif ($Extension.oid -eq '2.5.29.31') {
        $cdp = [Security.Cryptography.X509Certificates.CertificateRevocationListBuilder]::BuildCrlDistributionPointExtension(
            [string[]]@("file:///C:/ProgramData/Hpc8364Lab/pki/$($Info.Name).crl"),$false)
        if ($Extension.flags -ne 0 -or [Convert]::ToBase64String($bytes) -cne [Convert]::ToBase64String($cdp.RawData)) {
            throw 'Unexpected pending CDP'
        }
        if ($sim.rejectExtension) { throw 'Pending extension rejected' }
    } else { throw 'Unexpected extension' }
    $sim.readback[$Extension.oid] = @{flags=$Extension.flags;value=[Convert]::ToBase64String($bytes)}
    if ($sim.mismatch) { $sim.readback[$Extension.oid].flags = 2 }
    $sim.extensions++
}

function Get-LabCaInfo { param($Config) return $caInfo }
function Publish-LabCaCrl {
    param($Info)
    if ($sim.status -ne 2) { throw 'CRL published before revocation' }
    $sim.published++
    if ($sim.crlError) { throw 'CRL write interrupted' }
}

# COM doubles check IDs at every call and emulate a lost response after approval.
function New-Object {
    param([string]$ComObject)
    $api = [pscustomobject]@{}
    switch ($ComObject) {
        'CertificateAuthority.Request' {
            $api | Add-Member ScriptMethod Submit {
                param($Flags,$Csr,$Attributes,$Server)
                if ($Server -ne $caInfo.ConfigString -or $Flags -ne 0x101 -or $Attributes -cne '' -or
                    $Csr -cne $cfg.csr) { throw 'Unexpected submission' }
                $sim.submitted++
                if ($sim.submitError) { throw 'Submission interrupted' }
                return $sim.disposition
            }
            $api | Add-Member ScriptMethod GetRequestId { return 73 }
            $api | Add-Member ScriptMethod RetrievePending {
                param($Id,$Server)
                if ($Id -ne 73 -or $Server -ne $caInfo.ConfigString) { throw 'Incorrect retrieval' }
                return $sim.disposition
            }
            $api | Add-Member ScriptMethod GetCertificate {
                param($Flags)
                if ($Flags -ne 1 -or $sim.disposition -ne 3) { throw 'Incorrect encoding or status' }
                return $sim.der
            }
        }
        'CertificateAuthority.Admin' {
            $api | Add-Member ScriptMethod ResubmitRequest {
                param($Server,$Id)
                if ($Server -ne $caInfo.ConfigString -or $Id -ne 73 -or $sim.disposition -ne 5) { throw 'Incorrect approval' }
                $sim.approved++
                $sim.disposition = 3
                if ($sim.approvalError) { throw 'Approval interrupted' }
                return 3
            }
            $api | Add-Member ScriptMethod IsValidCertificate {
                param($Server,$Serial)
                if ($Server -ne $caInfo.ConfigString -or $Serial -cne $leaf.SerialNumber) { throw 'Incorrect lookup' }
                return $sim.status
            }
            $api | Add-Member ScriptMethod RevokeCertificate {
                param($Server,$Serial,$Reason,$Date)
                if ($Server -ne $caInfo.ConfigString -or $Serial -cne $leaf.SerialNumber -or
                    $Reason -ne 4 -or $Date.ToOADate() -ne 0) { throw 'Incorrect revocation' }
                $sim.revoked++
                $sim.status = 2
            }
            $api | Add-Member ScriptMethod GetRevocationReason { return $sim.reason }
        }
        'CertificateAuthority.View' {
            $api | Add-Member ScriptMethod OpenConnection {
                param($Server)
                if ($Server -ne $caInfo.ConfigString) { throw 'Unexpected connection' }
            }
            $api | Add-Member ScriptMethod GetColumnIndex { param($Index,$Name) return $Name }
            $api | Add-Member ScriptMethod SetResultColumnCount { param($Count) if ($Count -ne 1) { throw 'Wrong column count' } }
            $api | Add-Member ScriptMethod SetResultColumn { param($Column) $sim.column = $Column }
            $api | Add-Member ScriptMethod SetRestriction {
                param($Index,$Seek,$Sort,$Id)
                if ($Index -ne 'Request.RequestID' -or $Seek -ne 1 -or $Sort -ne 0 -or $Id -ne 73) { throw 'Unsafe CA filter' }
            }
            $api | Add-Member ScriptMethod OpenView { $sim.row = -1; return $this }
            $api | Add-Member ScriptMethod EnumCertViewColumn { $sim.row = -1; return $this }
            $api | Add-Member ScriptMethod Next {
                $sim.row++
                if ($sim.row -eq 0 -or $sim.duplicate) { return $sim.row }
                return -1
            }
            $api | Add-Member ScriptMethod GetValue {
                param($Flags)
                if ($Flags -ne 1) { throw 'Expected base64' }
                if ($sim.column -eq 'Request.RawRequest') { return $sim.raw }
                if ($sim.column -eq 'RawCertificate') { return $sim.der }
                throw 'Unknown column'
            }
        }
        default { throw "Unexpected COM class $ComObject" }
    }
    return $api
}

$directory = [IO.Directory]::CreateTempSubdirectory('issuance-')
$rootKey = [Security.Cryptography.RSA]::Create(2048)
$leafKey = [Security.Cryptography.RSA]::Create(2048)
$otherKey = [Security.Cryptography.RSA]::Create(2048)
$issuer = $leaf = $wrong = $null
try {
    $request = [Security.Cryptography.X509Certificates.CertificateRequest]::new(
        'CN=HPC8364-test, DC=hpc, DC=test',$rootKey,'SHA256',[Security.Cryptography.RSASignaturePadding]::Pkcs1)
    $request.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new(
        $true,$true,0,$true))
    $now = [datetimeoffset]::UtcNow
    $issuer = $request.CreateSelfSigned($now.AddMinutes(-5),$now.AddDays(5))
    $client = New-LabHpcRequest -Rsa $leafKey
    $csr = [Convert]::ToBase64String($client.CreateSigningRequest())
    $other = New-LabHpcRequest -Rsa $otherKey
    $foreign = [Convert]::ToBase64String($other.CreateSigningRequest())
    $leaf = $client.Create($issuer,$now,$now.AddDays(2),[byte[]](3,25,11))
    $wrong = $other.Create($issuer,$now,$now.AddDays(2),[byte[]](3,25,12))
    $caInfo = [pscustomobject]@{
        Directory=$directory.FullName; Thumbprint=$issuer.Thumbprint; PublicDer=[Convert]::ToBase64String($issuer.RawData)
        ConfigString='CA01\HPC8364-test'; Name='HPC8364-test'
    }
    $cfg = [pscustomobject]@{
        node='CA01'; domain_fqdn='hpc.test'; domain_netbios='HPCLAB'; lab_id='test'; ca_thumbprint=$issuer.Thumbprint
        generation='v1'; csr=$csr; revoke_thumbprint=$leaf.Thumbprint
    }
    $sim = @{
        readback=@{}; mismatch=$true; extensions=0; rejectExtension=$true; disposition=5; raw=$foreign; der=[Convert]::ToBase64String($wrong.RawData); duplicate=$false
        status=3; reason=4; submitted=0; approved=0; published=0; revoked=0
        submitError=$false; approvalError=$true; crlError=$true
    }
    $issue = { Invoke-LabIssue -Action CaIssue -Config $cfg }
    $revoke = { Invoke-LabIssue -Action CaRevoke -Config $cfg }
    $cfg.ca_thumbprint = '0' * 40
    Assert-Blocked $issue '*Unexpected lab CA*'
    $cfg.ca_thumbprint = $issuer.Thumbprint
    $cfg.csr = 'invalid'
    Assert-Blocked $issue '*length*'
    $cfg.csr = $csr
    Assert-Blocked $revoke '*without local*'
    if ($sim.submitted) { throw 'Early submission' }

    Assert-Blocked $issue '*hash mismatch*'
    $sim.raw = $csr
    $sim.duplicate = $true
    Assert-Blocked $issue '*ambiguous*'
    if ($sim.approved) { throw 'Unexpected approval' }
    $sim.duplicate = $false
    Assert-Blocked $issue '*Pending extension rejected*'
    if ($sim.approved -or (Test-Path "$directory/*.der")) { throw 'Unsafe pending extension failure' }
    $sim.rejectExtension=$false
    Assert-Blocked $issue '*Pending extension mismatch*'
    if ($sim.approved) { throw 'Approval despite incorrect readback' }
    $sim.mismatch=$false
    Assert-Blocked $issue '*Approval interrupted*'
    if ($sim.extensions -ne 5) { throw 'Missing fixed pending extensions' }
    Assert-Blocked $issue '*Unexpected leaf*'
    # Run 05 returned the right key and subject but omitted basicConstraints.
    $missing = New-LabHpcRequest -Rsa $leafKey
    $bc = $missing.CertificateExtensions | Where-Object { $_.Oid.Value -eq '2.5.29.19' }
    if (!$missing.CertificateExtensions.Remove($bc)) { throw 'Missing test extension' }
    $incomplete = $missing.Create($issuer,$now,$now.AddDays(2),[byte[]](3,25,13))
    try {
        $sim.der = [Convert]::ToBase64String($incomplete.RawData)
        Assert-Blocked $issue '*Unexpected leaf missingBC*'
        $receipt = Get-Content -Raw (Join-Path $directory.FullName 'issue-v1.json') | ConvertFrom-Json
        if ($receipt.stage -ne 'pending' -or $sim.submitted -ne 1 -or $sim.approved -ne 1) {
            throw 'Invalid leaf changed the receipt or triggered duplicate issuance'
        }
    } finally { $incomplete.Dispose() }
    $sim.der = [Convert]::ToBase64String($leaf.RawData)
    1..2 | ForEach-Object {
        $result = @(& $issue)
        if ($result.Count -ne 1 -or $result[0].request_id -ne 73 -or $result[0].der -cne $sim.der -or
            $result[0].thumbprint -ne $leaf.Thumbprint) { throw 'Incorrect issuance result' }
    }
    $sim.status = 2
    Assert-Blocked $issue '*no longer valid*'
    $sim.status = 3
    $cfg.csr = $foreign
    Assert-Blocked $issue '*request altered*'
    $cfg.csr = $csr
    $cfg.generation = 'v2'
    Assert-Blocked $issue '*key reuse*'
    Assert-Blocked $revoke '*retired v1*'
    $cfg.generation = 'v3'
    Assert-Blocked $revoke '*retired v1*'
    if ($sim.submitted -ne 1 -or $sim.approved -ne 1) { throw 'Duplicate request or approval' }
    $cfg.generation = 'v1'
    $cfg.revoke_thumbprint = $issuer.Thumbprint
    Assert-Blocked $revoke '*Incorrect revocation target*'
    $cfg.revoke_thumbprint = $leaf.Thumbprint
    Assert-Blocked $revoke '*CRL write interrupted*'
    Assert-Blocked $issue '*Generation already used*'
    $sim.crlError = $false
    $sim.reason = 1
    Assert-Blocked $revoke '*unexpected CA revocation status*'
    $sim.reason = 4
    1..2 | ForEach-Object {
        $result = @(& $revoke)
        if ($result.Count -ne 1 -or !$result[0].revoked -or $result[0].request_id -ne 73 -or
            $result[0].thumbprint -ne $leaf.Thumbprint) { throw 'Incorrect revocation result' }
    }
    if ($sim.revoked -ne 1 -or $sim.published -ne 3) { throw 'Revocation retry failed' }

    $cfg.generation = 'probe'
    $cfg.csr = $foreign
    $sim.submitError = $true
    Assert-Blocked $issue '*Submission interrupted*'
    Assert-Blocked $issue '*Unresolved*'
    if ($sim.submitted -ne 2) { throw 'Ambiguous request was resubmitted' }
    $sim.submitError = $false
    $cfg.generation = 'v2'
    $third = [Security.Cryptography.RSA]::Create(2048)
    try { $cfg.csr = [Convert]::ToBase64String((New-LabHpcRequest -Rsa $third).CreateSigningRequest()) }
    finally { $third.Dispose() }
    Assert-Blocked $issue '*must return a pending request*'
    Assert-Blocked $issue '*Unresolved*'
    if ($sim.submitted -ne 3 -or $sim.approved -ne 1) { throw 'Unexpected automatic approval' }
    Write-Host 'PASS AD CS simulated submission, CA row check, approval, key binding, revocation and retries'
} finally {
    foreach ($resource in $issuer,$leaf,$wrong,$rootKey,$leafKey,$otherKey) { if ($resource) { $resource.Dispose() } }
    $directory.Delete($true)
}
