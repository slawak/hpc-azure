# Windows PowerShell 5.1. Member-side trust, no CA private key or CA administration.
# .NET Framework has no managed CRL reader. Keep CryptoAPI ownership inside this adapter.
# https://learn.microsoft.com/windows/win32/api/wincrypt/ns-wincrypt-crl_info
# https://learn.microsoft.com/windows/win32/api/wincrypt/nf-wincrypt-cryptverifycertificatesignatureex
# https://learn.microsoft.com/windows/win32/api/wincrypt/nf-wincrypt-certfindcertificateincrl
function Initialize-LabCrlReader {
    if ('HpcLab.CrlReader' -as [type]) { return }
    Add-Type -Language CSharp -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Security.Cryptography;

namespace HpcLab {
    public static class CrlReader {
        [StructLayout(LayoutKind.Sequential)] struct Blob { public uint Size; public IntPtr Data; }
        [StructLayout(LayoutKind.Sequential)] struct Algorithm { public IntPtr Oid; public Blob Parameters; }
        [StructLayout(LayoutKind.Sequential)] struct FileTime {
            public uint Low, High;
            public DateTime Utc { get { return DateTime.FromFileTimeUtc(((long)High << 32) | Low); } }
        }
        [StructLayout(LayoutKind.Sequential)] struct CrlContext {
            public uint Encoding; public IntPtr Data; public uint Size; public IntPtr Info, Store;
        }
        [StructLayout(LayoutKind.Sequential)] struct CrlInfo {
            public uint Version; public Algorithm Signature; public Blob Issuer;
            public FileTime ThisUpdate, NextUpdate;
            public uint EntryCount; public IntPtr Entries; public uint ExtCount; public IntPtr Extensions;
        }
        [StructLayout(LayoutKind.Sequential)] struct Extension {
            public IntPtr Oid; public int Critical; public Blob Value;
        }
        [DllImport("crypt32.dll")] static extern IntPtr CertCreateCRLContext(uint enc, byte[] raw, int size);
        [DllImport("crypt32.dll")] static extern bool CertFreeCRLContext(IntPtr crl);
        [DllImport("crypt32.dll")] static extern bool CryptVerifyCertificateSignatureEx(
            IntPtr provider, uint enc, uint subjectType, IntPtr subject, uint issuerType,
            IntPtr issuer, uint flags, IntPtr extra);
        [DllImport("crypt32.dll")] static extern bool CertFindCertificateInCRL(
            IntPtr cert, IntPtr crl, uint flags, IntPtr reserved, out IntPtr entry);
        [DllImport("crypt32.dll")] static extern bool CertAddCRLContextToStore(
            IntPtr store, IntPtr crl, uint disposition, IntPtr result);

        const uint X509 = 1, SubjectCert = 2, SubjectCrl = 3, IssuerCert = 2, ReplaceExisting = 3;
        static void Verify(uint type, IntPtr subject, IntPtr issuer) {
            if (subject == IntPtr.Zero || issuer == IntPtr.Zero ||
                !CryptVerifyCertificateSignatureEx(IntPtr.Zero, X509, type, subject,
                                                  IssuerCert, issuer, 0, IntPtr.Zero))
                throw new CryptographicException("Invalid issuer signature.");
        }
        public static void VerifyRoot(IntPtr root) { Verify(SubjectCert, root, root); }

        // Accept an unpartitioned, direct, numbered base CRL only.
        static long ReadNumber(CrlInfo info) {
            long result = -1;
            for (int i = 0; i < info.ExtCount; i++) {
                IntPtr ptr = IntPtr.Add(info.Extensions, checked(i * Marshal.SizeOf(typeof(Extension))));
                Extension ext = (Extension)Marshal.PtrToStructure(ptr, typeof(Extension));
                string oid = Marshal.PtrToStringAnsi(ext.Oid);
                if (ext.Critical != 0 || oid == "2.5.29.27" || oid == "2.5.29.28")
                    throw new CryptographicException("Unsupported CRL scope or critical extension.");
                if (oid != "2.5.29.20") continue;
                // CryptoAPI returns the inner DER INTEGER. A disposable CA never needs large numbers.
                IntPtr data = ext.Value.Data;
                if (result >= 0 || ext.Value.Size < 3 || ext.Value.Size > 10 ||
                    Marshal.ReadByte(data) != 2 || Marshal.ReadByte(data, 1) != ext.Value.Size - 2 ||
                    Marshal.ReadByte(data, 2) > 127)
                    throw new CryptographicException("Invalid CRL number.");
                result = 0;
                for (int j = 2; j < ext.Value.Size; j++) result = (result << 8) | Marshal.ReadByte(data, j);
            }
            if (result < 0) throw new CryptographicException("CRL number missing.");
            return result;
        }

        // An expired old CRL is usable only as a rollback watermark, never for a trust decision.
        public static long Inspect(byte[] raw, IntPtr root, byte[] issuer,
                                   IntPtr leaf, bool expectedRevoked, bool watermark, IntPtr store) {
            if (raw == null || raw.Length < 64 || raw.Length > 16384 ||
                (watermark && (store != IntPtr.Zero || leaf != IntPtr.Zero)))
                throw new CryptographicException("Invalid CRL input.");
            IntPtr ctx = CertCreateCRLContext(X509, raw, raw.Length);
            if (ctx == IntPtr.Zero) throw new CryptographicException("Cannot decode CRL.");
            try {
                Verify(SubjectCrl, ctx, root);
                CrlContext context = (CrlContext)Marshal.PtrToStructure(ctx, typeof(CrlContext));
                CrlInfo info = (CrlInfo)Marshal.PtrToStructure(context.Info, typeof(CrlInfo));
                DateTime now = DateTime.UtcNow;
                if (info.Issuer.Size != issuer.Length || info.Version != 1 ||
                    Marshal.PtrToStringAnsi(info.Signature.Oid) != "1.2.840.113549.1.1.11" ||
                    info.ThisUpdate.Utc > now || info.ThisUpdate.Utc >= info.NextUpdate.Utc ||
                    (!watermark && info.NextUpdate.Utc <= now))
                    throw new CryptographicException("Unexpected issuer, signature or stale CRL.");
                for (int i = 0; i < issuer.Length; i++)
                    if (issuer[i] != Marshal.ReadByte(info.Issuer.Data, i))
                        throw new CryptographicException("CRL issuer mismatch.");
                long number = ReadNumber(info);
                if (leaf != IntPtr.Zero) {
                    Verify(SubjectCert, leaf, root);
                    IntPtr entry;
                    if (!CertFindCertificateInCRL(leaf, ctx, 0, IntPtr.Zero, out entry) ||
                        (entry != IntPtr.Zero) != expectedRevoked)
                        throw new CryptographicException("Unexpected certificate status in signed CRL.");
                }
                // https://learn.microsoft.com/windows/win32/api/wincrypt/nf-wincrypt-certaddcrlcontexttostore
                if (store != IntPtr.Zero && !CertAddCRLContextToStore(store, ctx, ReplaceExisting, IntPtr.Zero))
                    throw new CryptographicException("Failed to update machine CRL store.");
                return number;
            } finally { CertFreeCRLContext(ctx); }
        }
    }
}
'@
}

function Assert-LabAnchorProfile {
    param($Root,[string]$Pin,[string]$ExpectedName)
    $name = $Root.GetNameInfo('SimpleName',$false)
    $now = [datetime]::UtcNow
    if ($Pin -notmatch '\A[0-9A-Fa-f]{40}\z' -or $Root.Thumbprint -ne $Pin -or $Root.HasPrivateKey -or
        $name -cnotmatch '\AHPC8364-[a-z0-9-]{3,48}\z' -or ($ExpectedName -and $name -cne $ExpectedName) -or
        $Root.Subject -cne $Root.Issuer -or $Root.SignatureAlgorithm.Value -ne '1.2.840.113549.1.1.11' -or
        $Root.PublicKey.Oid.Value -ne '1.2.840.113549.1.1.1' -or
        $Root.Extensions['2.5.29.31'] -or $Root.Extensions['1.3.6.1.5.5.7.1.1'] -or
        ($Root.NotAfter - $Root.NotBefore).TotalDays -gt 732 -or
        $Root.NotBefore.ToUniversalTime() -gt $now -or $Root.NotAfter.ToUniversalTime() -le $now -or
        !$Root.Extensions['2.5.29.19'].CertificateAuthority -or
        ([int]$Root.Extensions['2.5.29.15'].KeyUsages -band 6) -ne 6) {
        throw 'Unexpected lab CA, pin, validity or key usage.'
    }
    $key = [Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPublicKey($Root)
    try { if ($key.ExportParameters($false).Modulus.Length -ne 384) { throw 'Expected RSA 3072 lab CA.' } }
    finally { $key.Dispose() }
}

function Assert-LabTrustAnchor {
    param($Root,[string]$Pin,[string]$ExpectedName)
    Assert-LabAnchorProfile -Root $Root -Pin $Pin -ExpectedName $ExpectedName
    Initialize-LabCrlReader
    try { [HpcLab.CrlReader]::VerifyRoot($Root.Handle) }
    finally { [GC]::KeepAlive($Root) }
}

function Get-LabCrlPath {
    param($Root,[switch]$Create)
    $dir = Join-Path (Get-GuestWorkPath) 'pki'
    if ($dir -ne 'C:\ProgramData\Hpc8364Lab\pki') { throw 'Unexpected lab CDP path.' }
    if ($Create -and !(Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir }
    $item = Get-Item -LiteralPath $dir -Force -ErrorAction Stop
    if (!$item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Unsafe lab CDP directory.'
    }
    $path = Join-Path $dir ($Root.GetNameInfo('SimpleName',$false) + '.crl')
    if (Test-Path -LiteralPath $path) {
        $file = Get-Item -LiteralPath $path -Force -ErrorAction Stop
        if ($file.PSIsContainer -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $file.Length -gt 16384) {
            throw 'Unexpected file at lab CDP.'
        }
    }
    return $path
}


function Read-LabCrl {
    param([byte[]]$Bytes,$Root,$Certificate,[switch]$ExpectRevoked,[switch]$Watermark,$Store)
    $leafHandle = if ($Certificate) { $Certificate.Handle } else { [IntPtr]::Zero }
    $storeHandle = if ($Store) { $Store.StoreHandle } else { [IntPtr]::Zero }
    try {
        return [HpcLab.CrlReader]::Inspect($Bytes,$Root.Handle,$Root.SubjectName.RawData,
            $leafHandle,[bool]$ExpectRevoked,[bool]$Watermark,$storeHandle)
    } finally {
        [GC]::KeepAlive($Root)
        [GC]::KeepAlive($Certificate)
        [GC]::KeepAlive($Store)
    }
}

function Assert-LabCrlUpdate {
    param([long]$OldNumber,[long]$NewNumber,[byte[]]$Old,[byte[]]$New)
    if ($NewNumber -lt $OldNumber -or ($NewNumber -eq $OldNumber -and
        [Convert]::ToBase64String($Old) -cne [Convert]::ToBase64String($New))) {
        throw 'Stale or conflicting lab CRL.'
    }
}

function Install-LabTrust {
    param($Root,[byte[]]$Crl)
    $number = Read-LabCrl -Bytes $Crl -Root $Root
    $path = Get-LabCrlPath -Root $Root -Create
    $exists = Test-Path -LiteralPath $path
    $location = "Cert:\LocalMachine\Root\$($Root.Thumbprint)"
    if (!$exists -and (Test-Path -LiteralPath $location)) {
        throw 'Missing CRL watermark for a previously installed lab root.'
    }
    if ($exists) {
        $old = [IO.File]::ReadAllBytes($path)
        $previous = Read-LabCrl -Bytes $old -Root $Root -Watermark
        Assert-LabCrlUpdate -OldNumber $previous -NewNumber $number -Old $old -New $Crl
    }
    # The SYS/Admin-only parent is protected by Get-GuestWorkPath. Never follow links.
    $temporary = "$path.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        $file = [IO.File]::Open($temporary,'CreateNew','Write','None')
        try { $file.Write($Crl,0,$Crl.Length) } finally { $file.Dispose() }
        if ($exists) {
            [IO.File]::Replace($temporary,$path,"$temporary.bak")
            [IO.File]::Delete("$temporary.bak")
        }
        else { [IO.File]::Move($temporary,$path) }
    } finally { if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force } }

    $store = [Security.Cryptography.X509Certificates.X509Store]::new('CA','LocalMachine')
    try {
        $store.Open('ReadWrite')
        $null = Read-LabCrl -Bytes $Crl -Root $Root -Store $store
    } finally { $store.Dispose() }

    if (!(Test-Path -LiteralPath $location)) {
        $store = [Security.Cryptography.X509Certificates.X509Store]::new('Root','LocalMachine')
        try { $store.Open('ReadWrite'); $store.Add($Root) }
        finally { $store.Dispose() }
    }
    $installed = Get-Item -LiteralPath $location -ErrorAction Stop
    try {
        if ($installed.HasPrivateKey -or
            [Convert]::ToBase64String($installed.RawData) -cne [Convert]::ToBase64String($Root.RawData)) {
            throw 'Unexpected certificate in machine Root.'
        }
    } finally { $installed.Dispose() }
    return $number
}

# Require independent agreement between the signed file and Windows chain evaluation.
# https://learn.microsoft.com/dotnet/api/system.security.cryptography.x509certificates.x509revocationmode
function Assert-LabChainVerdict {
    param([bool]$Valid,[string[]]$Thumbprints,[string]$LeafPin,[string]$CaPin,[string[]]$Status,[switch]$ExpectRevoked)
    if ($Thumbprints.Count -ne 2 -or $Thumbprints[0] -ne $LeafPin -or $Thumbprints[1] -ne $CaPin) {
        throw 'Expected a direct chain to the pinned lab CA.'
    }
    if ($ExpectRevoked) {
        if ($Valid -or $Status.Count -ne 1 -or $Status[0] -ne 'Revoked') {
            throw 'Windows did not explicitly reject the retired leaf as revoked.'
        }
    } elseif (!$Valid -or $Status.Count -ne 0) { throw 'Windows could not verify the active certificate.' }
}

# One direct FullName URI, no network mirror, no alternate issuer or restricted reasons.
# https://www.rfc-editor.org/rfc/rfc5280.html#section-4.2.1.13
function Assert-LabCdp {
    param($Certificate,$Root)
    $name = $Root.GetNameInfo('SimpleName',$false)
    $uri = [Text.Encoding]::ASCII.GetBytes("file:///C:/ProgramData/Hpc8364Lab/pki/$name.crl")
    $n = $uri.Length
    if ($n + 8 -ge 128) { throw 'Unexpected lab CDP length.' }
    $expected = [byte[]](0x30,($n+8),0x30,($n+6),0xA0,($n+4),0xA0,($n+2),0x86,$n) + $uri
    $cdp = @($Certificate.Extensions | Where-Object { $_.Oid.Value -eq '2.5.29.31' })
    if ($cdp.Count -ne 1 -or $cdp[0].Critical -or
        [Convert]::ToBase64String($cdp[0].RawData) -cne [Convert]::ToBase64String([byte[]]$expected)) {
        throw 'Expected a single local lab CDP.'
    }
}

function Assert-LabPkiChain {
    param([Parameter(Mandatory)]$Certificate,
          [Parameter(Mandatory)][ValidatePattern('\A[0-9a-fA-F]{40}\z')][string]$CaThumbprint,
          [switch]$ExpectRevoked,[switch]$LocalCrl)
    $root = Get-Item -LiteralPath "Cert:\LocalMachine\Root\$CaThumbprint" -ErrorAction Stop
    try {
        Assert-LabTrustAnchor -Root $root -Pin $CaThumbprint
        $native = $LocalCrl -and (Test-LabLocalCrlLeaf $Certificate $root)
        if ($Certificate.Issuer -cne $root.Subject -or $Certificate.Subject -cne 'CN=HN01' -or
            (!$native -and (!$Certificate.Extensions['2.5.29.19'] -or $Certificate.Extensions['2.5.29.19'].CertificateAuthority)) -or
            (Test-Path -LiteralPath "Cert:\LocalMachine\Root\$($Certificate.Thumbprint)")) {
            throw 'Unexpected leaf identity, issuer or direct trust.'
        }
        if (!$native) { Assert-LabCdp -Certificate $Certificate -Root $root }
        $bytes = [IO.File]::ReadAllBytes((Get-LabCrlPath -Root $root))
        $null = Read-LabCrl -Bytes $bytes -Root $root -Certificate $Certificate -ExpectRevoked:$ExpectRevoked
        $chain = [Security.Cryptography.X509Certificates.X509Chain]::new($true)
        try {
            $chain.ChainPolicy.RevocationFlag = 'ExcludeRoot'
            $chain.ChainPolicy.RevocationMode = 'Offline'
            $chain.ChainPolicy.VerificationFlags = 'NoFlag'
            $valid = $chain.Build($Certificate)
            $pins = @($chain.ChainElements | ForEach-Object { $_.Certificate.Thumbprint })
            $status = @($chain.ChainStatus | ForEach-Object { $_.Status.ToString() })
            Assert-LabChainVerdict -Valid $valid -Thumbprints $pins -LeafPin $Certificate.Thumbprint `
                -CaPin $CaThumbprint -Status $status -ExpectRevoked:$ExpectRevoked
        } finally { $chain.Dispose() }
    } finally { $root.Dispose() }
}

# Reject private-key containers and extra bytes before accepting a trust anchor.
function ConvertFrom-LabPublicDer {
    param([string]$Der)
    $raw = [Convert]::FromBase64String($Der)
    if ([Security.Cryptography.X509Certificates.X509Certificate2]::GetCertContentType($raw) -ne 'Cert') {
        throw 'Only public DER certificates are accepted.'
    }
    $cert = [Security.Cryptography.X509Certificates.X509Certificate2]::new($raw)
    if ($cert.HasPrivateKey -or [Convert]::ToBase64String($cert.RawData) -cne $Der) {
        $cert.Dispose()
        throw 'Noncanonical public certificate.'
    }
    return $cert
}

function Invoke-LabTrust {
    param([ValidateSet('TrustCa','CheckIssued','CheckRevoked')][string]$Action,$Config)
    $machine = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
    if ($Config.node -notin 'HN01','CN01','CN02' -or $env:COMPUTERNAME -ne $Config.node -or
        $Config.domain_fqdn -ne 'hpc.test' -or $machine.Domain -ne 'hpc.test' -or
        !$machine.PartOfDomain -or $machine.DomainRole -ne 3 -or $Config.lab_id -cnotmatch '\A[a-z0-9-]{3,48}\z') {
        throw 'Trust deployment requires an expected HPC member server.'
    }
    if ($Action -eq 'TrustCa') {
        $root = ConvertFrom-LabPublicDer $Config.ca_der
        try {
            Assert-LabTrustAnchor -Root $root -Pin $Config.ca_thumbprint -ExpectedName "HPC8364-$($Config.lab_id)"
            $number = Install-LabTrust -Root $root -Crl ([Convert]::FromBase64String($Config.crl_der))
            return [pscustomobject]@{ready=$true; thumbprint=$root.Thumbprint; crl_number=$number}
        } finally { $root.Dispose() }
    }
    $retired = $Action -eq 'CheckRevoked'
    if ($retired) {
        $leaf = ConvertFrom-LabPublicDer $Config.revoked_der
        $expected = $Config.revoke_thumbprint
    } else {
        $leaf = ConvertFrom-LabPublicDer $Config.issued_der
        $expected = $Config.issued_thumbprint
    }
    try {
        if ($leaf.Thumbprint -ne $expected) { throw 'HPC leaf pin mismatch.' }
        $localCrl = $Config.PSObject.Properties['local_crl'] -and $Config.local_crl -eq $true
        Assert-LabPkiChain -Certificate $leaf -CaThumbprint $Config.ca_thumbprint -ExpectRevoked:$retired -LocalCrl:$localCrl
        return [pscustomobject]@{ready=$true;thumbprint=$leaf.Thumbprint}
    } finally { $leaf.Dispose() }
}
