# Windows PowerShell 5.1, SYSTEM on the assigned CA host. No private HPC key ever reaches the CA.
# COM constants: https://github.com/microsoft/win32metadata/tree/main/generation/WinSDK/RecompiledIdlHeaders/um
function Get-IssueDigest {
    param([string]$Base64)
    $hash = [Security.Cryptography.SHA256]::Create()
    try { return [Convert]::ToBase64String($hash.ComputeHash([Convert]::FromBase64String($Base64))) }
    finally { $hash.Dispose() }
}

function Save-IssueReceipt {
    param($Path,$Record)
    # Write on the same protected NTFS volume. An incomplete transaction stays blocked.
    $temporary = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    [IO.File]::WriteAllText($temporary,($Record | ConvertTo-Json -Compress))
    if ([IO.File]::Exists($Path)) { [IO.File]::Replace($temporary,$Path,"$temporary.bak"); [IO.File]::Delete("$temporary.bak") }
    else { [IO.File]::Move($temporary,$Path) }
}

# https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-csra/07e92aa5-b7d4-446a-b5b8-cfe775993388
# https://learn.microsoft.com/en-us/windows/win32/api/certview/nf-certview-icertview-setrestriction
function Get-IssueField {
    param($Info,[int]$Id,[ValidateSet('Request.RawRequest','RawCertificate')]$Column)
    $view = New-Object -ComObject CertificateAuthority.View
    $null = $view.OpenConnection($Info.ConfigString)
    $null = $view.SetResultColumnCount(1)
    $null = $view.SetResultColumn($view.GetColumnIndex(0,$Column))
    $null = $view.SetRestriction($view.GetColumnIndex(0,'Request.RequestID'),1,0,$Id) # CVR_SEEK_EQ
    $rows = $view.OpenView()
    if ($rows.Next() -lt 0) { throw 'AD CS request missing.' }
    $fields = $rows.EnumCertViewColumn()
    if ($fields.Next() -lt 0) { throw 'Missing CA database value.' }
    $base64 = [string]$fields.GetValue(1) # CV_OUT_BASE64
    if (!$base64 -or $rows.Next() -ge 0) { throw 'Empty or ambiguous CA record.' }
    return [Convert]::ToBase64String([Convert]::FromBase64String($base64))
}

# https://learn.microsoft.com/en-us/windows/win32/api/certcli/nf-certcli-icertrequest-submit
function Submit-LabCsr {
    param($Info,[string]$Csr)
    $request = New-Object -ComObject CertificateAuthority.Request
    $status = $request.Submit(0x101,$Csr,'',$Info.ConfigString) # CR_IN_PKCS10 | CR_IN_BASE64
    $id = [int]$request.GetRequestId()
    if ($status -ne 5 -or $id -le 0) { throw 'AD CS must return a pending request and a positive ID.' }
    return $id
}

# Run 05 AD CS stripped basicConstraints and rewrote the file URI.
# Supply fixed DER only for the already matched, pending request. The signed
# response must still pass the independent issuer, profile and exact CDP checks.
# https://learn.microsoft.com/windows-server/administration/windows-commands/certutil#setextension
function Set-LabPendingExtension {
    param($Info,$Id,$Extension,$Path)
    $null = & "$env:windir\System32\certutil.exe" -config $Info.ConfigString -setextension $Id $Extension.oid $Extension.flags "@$Path"
    if ($LASTEXITCODE -ne 0) { throw "Pending extension rejected: $($Extension.oid)" }
}

# Inspect only the bound request, including origin and disabled/critical bits.
function Get-LabIssueExtensions {
    param($Info,[int]$Id)
    $view = New-Object -ComObject CertificateAuthority.View
    $null = $view.OpenConnection($Info.ConfigString)
    $column = $view.GetColumnIndex(0,'Request.RequestID')
    $null = $view.SetResultColumnCount(1)
    $null = $view.SetResultColumn($column)
    $null = $view.SetRestriction($column,1,0,$Id)
    $rows = $view.OpenView()
    if ($rows.Next() -lt 0) { throw 'CA request unavailable.' }
    $extensions = $rows.EnumCertViewExtension(0)
    $profile = @{}
    while ($extensions.Next() -ge 0) {
        $oid = [string]$extensions.GetName()
        if ($oid -notin '2.5.29.19','2.5.29.31') { continue }
        if ($profile.ContainsKey($oid)) { throw 'Duplicate request extension.' }
        $bytes = [Convert]::FromBase64String($extensions.GetValue(3,1)) # PROPTYPE_BINARY, CV_OUT_BASE64
        $profile[$oid] = @{flags=[int]$extensions.GetFlags(); value=[Convert]::ToBase64String($bytes)}
    }
    if ($rows.Next() -ge 0) { throw 'Ambiguous request row.' }
    return $profile
}

function Set-LabPendingProfile {
    param($Info,[int]$Id)
    if ($Id -le 0 -or $Info.ConfigString -cne "CA01\$($Info.Name)" -or
        $Info.Name -cnotmatch '\AHPC8364-[a-z0-9-]{3,48}\z') { throw 'Unexpected pending request target.' }
    $uri = [Text.Encoding]::ASCII.GetBytes("file:///C:/ProgramData/Hpc8364Lab/pki/$($Info.Name).crl")
    $n = $uri.Length
    if ($n + 8 -ge 128) { throw 'Unexpected CDP length.' }
    $cdp = [byte[]](0x30,($n+8),0x30,($n+6),0xA0,($n+4),0xA0,($n+2),0x86,$n) + $uri
    $expected = @(
        @{oid='2.5.29.19'; flags=1; der=[byte[]](0x30,0)}
        @{oid='2.5.29.31'; flags=0; der=[byte[]]$cdp}
    )
    $before = Get-LabIssueExtensions $Info $Id
    foreach ($extension in $expected) {
        $path = Join-Path $Info.Directory ("pending-" + [guid]::NewGuid().ToString('N') + '.der')
        try {
            [IO.File]::WriteAllBytes($path,$extension.der)
            Set-LabPendingExtension $Info $Id $extension $path
        } finally { [IO.File]::Delete($path) }
    }
    $after = Get-LabIssueExtensions $Info $Id
    $trace = @{id=$Id; before=$before; after=$after}
    Save-IssueReceipt (Join-Path $Info.Directory "profile-$Id.json") $trace
    foreach ($extension in $expected) {
        $value = $after[$extension.oid]
        if (!$value -or ($value.flags -band 3) -ne $extension.flags -or
            $value.value -cne [Convert]::ToBase64String($extension.der)) {
            throw "Pending extension mismatch: $($extension.oid)"
        }
    }
}

# https://learn.microsoft.com/en-us/windows/win32/api/certadm/nf-certadm-icertadmin-resubmitrequest
# https://learn.microsoft.com/en-us/windows/win32/api/certcli/nf-certcli-icertrequest-retrievepending
function Get-IssuedLabLeaf {
    param($Info,[int]$Id,[bool]$MayApprove)
    $request = New-Object -ComObject CertificateAuthority.Request
    $status = $request.RetrievePending($Id,$Info.ConfigString)
    if ($status -eq 5 -and $MayApprove) {
        if ($Info.ConfigString -like 'CA01\*') { Set-LabPendingProfile $Info $Id }
        $admin = New-Object -ComObject CertificateAuthority.Admin
        if ($admin.ResubmitRequest($Info.ConfigString,$Id) -ne 3) { throw 'Lab request was not issued.' }
        $status = $request.RetrievePending($Id,$Info.ConfigString)
    }
    if ($status -ne 3) { throw 'Expected an issued certificate for this request.' }
    return [Convert]::ToBase64String([Convert]::FromBase64String($request.GetCertificate(1)))
}

# https://learn.microsoft.com/en-us/windows/win32/api/certadm/nf-certadm-icertadmin-revokecertificate
# https://learn.microsoft.com/en-us/windows/win32/api/certadm/nf-certadm-icertadmin-isvalidcertificate
function Revoke-LabSerial {
    param($Info,[string]$Serial)
    $admin = New-Object -ComObject CertificateAuthority.Admin
    $status = $admin.IsValidCertificate($Info.ConfigString,$Serial)
    if ($status -eq 3) { # CA_DISP_VALID
        # CRL_REASON_SUPERSEDED. OLE DATE zero means immediate revocation.
        $null = $admin.RevokeCertificate($Info.ConfigString,$Serial,4,[datetime]::FromOADate(0))
        $status = $admin.IsValidCertificate($Info.ConfigString,$Serial)
    }
    if ($status -ne 2 -or $admin.GetRevocationReason() -ne 4) {
        throw 'Missing or unexpected CA revocation status.'
    }
}

function Confirm-IssueLeaf {
    param($Certificate,$Info,$Record,[switch]$LocalCrl)
    $issuer = [Security.Cryptography.X509Certificates.X509Certificate2]::new(
        [Convert]::FromBase64String($Info.PublicDer))
    try {
        $bc = $Certificate.Extensions['2.5.29.19']
        if ($issuer.Thumbprint -ne $Info.Thumbprint) { throw 'Unexpected leaf pin.' }
        if ([Convert]::ToBase64String($Certificate.IssuerName.RawData) -cne [Convert]::ToBase64String($issuer.SubjectName.RawData)) {
            throw 'Unexpected leaf issuer.'
        }
        if ($Certificate.Subject -cne 'CN=HN01') { throw 'Unexpected leaf subject.' }
        if ($Certificate.HasPrivateKey) { throw 'Unexpected leaf privatekey.' }
        if ($null -eq $bc) {
            if (!$LocalCrl -or !(Test-LabLocalCrlLeaf $Certificate $issuer)) { throw 'Unexpected leaf missingBC.' }
        } elseif ($bc.CertificateAuthority -or !$bc.Critical -or [Convert]::ToBase64String($bc.RawData) -cne 'MAA=') {
            throw 'Unexpected leaf constraints.'
        }
        if ((Get-IssueDigest ([Convert]::ToBase64String($Certificate.GetPublicKey()))) -cne $Record.keyHash) {
            throw 'Unexpected leaf publickey.'
        }
        if ($Record.thumbprint -and ($Certificate.Thumbprint -ne $Record.thumbprint -or $Certificate.SerialNumber -ne $Record.serial)) {
            throw 'Unexpected leaf receipt.'
        }
    } finally { $issuer.Dispose() }
}

function Invoke-LabIssue {
    param([Parameter(Mandatory)][ValidateSet('CaIssue','CaRevoke')][string]$Action, $Config)
    # Get-LabCaInfo verifies the actual SYSTEM token, domain, receipt and local CA.
    $info = Get-LabCaInfo -Config $Config
    $generation = $Config.generation
    if ($generation -isnot [string] -or $Config.node -notin 'DC01','CA01' -or $Config.domain_fqdn -ne 'hpc.test' -or
        $Config.domain_netbios -ne 'HPCLAB' -or $generation -cnotin 'probe','clientprobe','v1','v2','v3' -or
        $Config.ca_thumbprint -notmatch '\A[0-9A-F]{40}\z' -or $Config.ca_thumbprint -ne $info.Thumbprint -or
        $info.Name -ne "HPC8364-$($Config.lab_id)") { throw 'Unexpected lab CA or generation.' }
    $issuing = $Action -eq 'CaIssue'
    if ($issuing) {
        if ($Config.csr -isnot [string]) { throw 'Expected a single CSR.' }
        # The strict PKCS#10 verifier checks proof of possession and the complete fixed profile.
        $keyHash = Get-IssueDigest (Assert-LabHpcCsr -Csr $Config.csr -PassThru)
        $csrHash = Get-IssueDigest $Config.csr
    } elseif ($generation -notin 'probe','clientprobe','v1' -or $Config.revoke_thumbprint -isnot [string] -or
        $Config.revoke_thumbprint -notmatch '\A[0-9A-F]{40}\z') {
        throw 'Only a probe or the retired v1 can be revoked.'
    }
    $file = Join-Path $info.Directory "issue-$generation.json"
    $lock = [IO.File]::Open((Join-Path $info.Directory 'issue.lock'),'OpenOrCreate','ReadWrite','None')
    try {
        # Run 09 may add exactly one independent, disposable generation on CA01.
        if ($generation -ceq 'clientprobe') {
            if ($Config.node -cne 'CA01' -or $Config.local_crl -isnot [bool] -or !$Config.local_crl -or
                $Config.private_ips.CL01 -cne '10.77.0.20') { throw 'Unexpected client probe topology.' }
            foreach ($priorGeneration in 'probe','v1') {
                $priorFile = Join-Path $info.Directory "issue-$priorGeneration.json"
                $receipt = [IO.File]::ReadAllText($priorFile) | ConvertFrom-Json
                $expectedStage = if ($priorGeneration -eq 'probe') { 'revoked' } else { 'issued' }
                if ($receipt.ca -ne $info.Thumbprint -or $receipt.lab -cne $Config.lab_id -or
                    $receipt.generation -cne $priorGeneration -or $receipt.stage -cne $expectedStage) {
                    throw 'Client probe requires the revoked 07B probe and issued v1.'
                }
            }
        }
        if (![IO.File]::Exists($file)) {
            if (!$issuing) { throw 'Cannot revoke without local issue receipt.' }
            foreach ($other in 'v1','v2','v3','probe','clientprobe') {
                $prior = Join-Path $info.Directory "issue-$other.json"
                if ([IO.File]::Exists($prior) -and ([IO.File]::ReadAllText($prior) | ConvertFrom-Json).keyHash -ceq $keyHash) {
                    throw 'Public key reuse across generations.'
                }
            }
            $record = [pscustomobject]@{
                lab=$Config.lab_id; ca=$info.Thumbprint; generation=$generation; keyHash=$keyHash
                csrHash=$csrHash; id=0; stage='submitting'; thumbprint=''; serial=''
            }
            Save-IssueReceipt $file $record
            $record.id = Submit-LabCsr $info $Config.csr
            $record.stage = 'pending'
            Save-IssueReceipt $file $record
        } else {
            $record = [IO.File]::ReadAllText($file) | ConvertFrom-Json
        }
        if ($record.ca -ne $info.Thumbprint -or $record.lab -cne $Config.lab_id -or
            $record.generation -cne $generation -or [int]$record.id -le 0 -or
            $record.stage -notin 'pending','issued','revoking','revoked' -or
            ($record.stage -ne 'pending' -and ($record.thumbprint -notmatch '\A[0-9A-F]{40}\z' -or
                $record.serial -notmatch '\A(?:[0-9A-F]{2}){1,20}\z'))) {
            throw 'Unresolved or foreign CA submission. Inspect the CA database.'
        }
        # Re-read the DER from the CA before every approval and retry. Never enumerate the queue.
        $raw = Get-IssueField -Info $info -Id $record.id -Column Request.RawRequest
        if ((Get-IssueDigest $raw) -cne $record.csrHash) { throw 'CA request hash mismatch.' }
        if ($issuing) {
            if ($record.stage -notin 'pending','issued' -or $record.csrHash -cne $csrHash -or $record.keyHash -cne $keyHash) {
                throw 'Generation already used or request altered.'
            }
            $der = Get-IssuedLabLeaf -Info $info -Id $record.id -MayApprove ($record.stage -eq 'pending')
        } else {
            if ($record.stage -notin 'issued','revoking','revoked' -or $record.thumbprint -ne $Config.revoke_thumbprint) {
                throw 'Incorrect revocation target.'
            }
            $der = Get-IssueField -Info $info -Id $record.id -Column RawCertificate
        }
        if ($issuing -and $Config.node -eq 'CA01') {
            $saved = Get-IssueField -Info $info -Id $record.id -Column RawCertificate
            if ($saved -cne $der) { throw 'Unexpected leaf database.' }
            [IO.File]::WriteAllBytes((Join-Path $info.Directory "issued-$($record.id).cer"),[Convert]::FromBase64String($der))
        }
        $leaf = [Security.Cryptography.X509Certificates.X509Certificate2]::new([Convert]::FromBase64String($der))
        try {
            $localCrl = $Config.node -eq 'CA01' -and $Config.PSObject.Properties['local_crl'] -and $Config.local_crl -eq $true
            Confirm-IssueLeaf -Certificate $leaf -Info $info -Record $record -LocalCrl:$localCrl
            if ($issuing) {
                $admin = New-Object -ComObject CertificateAuthority.Admin
                if ($admin.IsValidCertificate($info.ConfigString,$leaf.SerialNumber) -ne 3) {
                    throw 'Issued leaf is no longer valid in the CA database.'
                }
                if ($record.stage -eq 'pending') {
                    $record.thumbprint = $leaf.Thumbprint
                    $record.serial = $leaf.SerialNumber
                    $record.stage = 'issued'
                    Save-IssueReceipt $file $record
                }
                return [pscustomobject]@{der=$der;request_id=$record.id;thumbprint=$leaf.Thumbprint}
            }
            $record.stage = 'revoking'
            Save-IssueReceipt $file $record
            Revoke-LabSerial -Info $info -Serial $leaf.SerialNumber
            Publish-LabCaCrl -Info $info
            $record.stage = 'revoked'
            Save-IssueReceipt $file $record
            return [pscustomobject]@{revoked=$true;request_id=$record.id;thumbprint=$leaf.Thumbprint}
        } finally { $leaf.Dispose() }
    } finally { $lock.Dispose() }
}
