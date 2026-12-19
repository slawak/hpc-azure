# Run from tests/Run.ps1 with pwsh. The same file is the Windows PowerShell
# 5.1 consumer. Only throwaway fixtures cross the anonymous stdin pipe.
using namespace System.Security.Cryptography
using namespace System.Security.Cryptography.X509Certificates
param([switch]$Consumer)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($Consumer) {
    $script:step = 10
    try {
        $version = $PSVersionTable.PSVersion
        if ($version.Major -ne 5 -or $version.Minor -ne 1 -or ![Environment]::Is64BitProcess) { exit 10 }
        . "$PSScriptRoot/../src/guest/Certificates.ps1"
        . "$PSScriptRoot/../src/guest/RequestPolicy.ps1"
        $data = [Console]::In.ReadLine() | ConvertFrom-Json
        $script:step = 15
        Assert-LabHpcCsr -Csr $data.issued.csr
        $issuer = [X509Certificate2]::new([Convert]::FromBase64String($data.issuer))
        $script:tested = 0

        # Exercise the real Install-LabCertificate and profile check. Substitute
        # only store access, machine persistence and the separate chain test.
        function Test-Path($LiteralPath) {
            if ($LiteralPath -notlike 'Cert:\LocalMachine\*') { throw 'Unexpected path.' }
            return $false
        }
        function Add-LabStoreCertificate($Name, $Certificate) {
            if ($Name -ne 'Root' -or $Certificate.HasPrivateKey) { throw 'Unexpected root.' }
        }
        function Assert-LabPkiChain($Certificate, $CaThumbprint) {
            if ($CaThumbprint -ne $issuer.Thumbprint -or $Certificate.Issuer -ne $issuer.Subject) {
                throw 'Unexpected issuer.'
            }
        }
        function Add-LabMachineKey($Source) {
            # Same CNG -> RSAParameters -> legacy CSP bridge as the guest,
            # with an unnamed ephemeral AT_KEYEXCHANGE destination.
            # https://learn.microsoft.com/dotnet/api/system.security.cryptography.cspproviderflags
            $script:step++
            $privateKey = [RSACertificateExtensions]::GetRSAPrivateKey($Source)
            $publicKey = [RSACertificateExtensions]::GetRSAPublicKey($Source)
            $settings = [CspParameters]::new(24,'Microsoft Enhanced RSA and AES Cryptographic Provider')
            $settings.KeyNumber = 1
            $settings.Flags = 'CreateEphemeralKey,UseNonExportableKey,NoPrompt'
            $target = [RSACryptoServiceProvider]::new($settings)
            try {
                $script:step++
                # Map failures to fixed stage codes. Never expose a key, payload or exception.
                if ($null -eq $privateKey) { exit 51 }
                try { $parts = $privateKey.ExportParameters($true) }
                catch {
                    $failure = $_.Exception.GetBaseException()
                    if ($failure -is [CryptographicException]) { exit 52 }
                    if ($failure -is [NotSupportedException]) { exit 53 }
                    exit 54
                }
                try {
                    $script:step++
                    $target.ImportParameters($parts)
                } finally {
                    foreach ($part in 'D','P','Q','DP','DQ','InverseQ') {
                        [Array]::Clear($parts.$part,0,$parts.$part.Length)
                    }
                }
                $script:step++
                $message = [guid]::NewGuid().ToByteArray()
                $signature = $target.SignData($message,[HashAlgorithmName]::SHA256,[RSASignaturePadding]::Pkcs1)
                if (!$publicKey.VerifyData($message,$signature,[HashAlgorithmName]::SHA256,[RSASignaturePadding]::Pkcs1)) {
                    throw 'Key mismatch.'
                }
                $script:tested++
            } finally {
                $target.Dispose()
                $publicKey.Dispose()
                $privateKey.Dispose()
            }
        }
        try {
            $script:step = 20
            Install-LabCertificate -Thumbprint $data.self.thumbprint -Secrets $data.self
            $script:step = 30
            Install-LabCertificate -Thumbprint $data.issued.thumbprint -Secrets $data.issued -Issuer $issuer
            if ($script:tested -ne 2) { exit 40 }
        } finally { $issuer.Dispose() }
    } catch { exit $script:step }
    exit 0
}

if (!$IsWindows) {
    Write-Host 'SKIP PFX bridge requires Windows PowerShell 5.1 with the Windows CSP.'
    return
}

. "$PSScriptRoot/../src/Certificates.ps1"

function New-TestPfx($Authority) {
    $rsa = [RSA]::Create(2048)
    $leaf = $null
    try {
        $request = New-LabHpcRequest -Rsa $rsa
        $start = [datetimeoffset]::UtcNow.AddMinutes(-2)
        $leaf = if ($Authority) { $request.Create($Authority,$start,$start.AddDays(1),[byte[]](42,1)) }
                else { $request.CreateSelfSigned($start,$start.AddDays(1)) }
        $password = [Convert]::ToBase64String([RandomNumberGenerator]::GetBytes(32))
        $bytes = Export-LabPfx -Certificate $leaf -Rsa $rsa -Password $password
        try {
            return @{thumbprint=$leaf.Thumbprint; csr=[Convert]::ToBase64String($request.CreateSigningRequest())
                pfx=[Convert]::ToBase64String($bytes); pfx_password=$password}
        } finally { [Array]::Clear($bytes,0,$bytes.Length) }
    } finally {
        if ($leaf) { $leaf.Dispose() }
        $rsa.Dispose()
    }
}

$caKey = [RSA]::Create(3072)
$ca = $null
try {
    $request = [CertificateRequest]::new('CN=HPC8364-test-12345678',$caKey,[HashAlgorithmName]::SHA256,[RSASignaturePadding]::Pkcs1)
    $request.CertificateExtensions.Add([X509BasicConstraintsExtension]::new($true,$false,0,$true))
    $request.CertificateExtensions.Add([X509KeyUsageExtension]::new('KeyCertSign,CrlSign',$true))
    $now = [datetimeoffset]::UtcNow
    $ca = $request.CreateSelfSigned($now.AddHours(-1),$now.AddDays(3))
    $fixtures = @{issuer=[Convert]::ToBase64String($ca.RawData); self=New-TestPfx; issued=New-TestPfx $ca}
} finally {
    if ($ca) { $ca.Dispose() }
    $caKey.Dispose()
}

# No PFX file, environment variable or password in argv. Suppress both
# child streams even on failure. Only fixed numerical stage codes escape.
$info = [Diagnostics.ProcessStartInfo]::new()
$info.FileName = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
foreach ($arg in '-NoLogo','-NoProfile','-NonInteractive','-File',$PSCommandPath,'-Consumer') {
    $info.ArgumentList.Add($arg)
}
$info.UseShellExecute = $false
$info.RedirectStandardInput = $true
$info.StandardInputEncoding = [Text.Encoding]::ASCII
$info.RedirectStandardOutput = $true
$info.RedirectStandardError = $true
$child = [Diagnostics.Process]::Start($info)
try {
    $null = $child.StandardOutput.BaseStream.CopyToAsync([IO.Stream]::Null)
    $null = $child.StandardError.BaseStream.CopyToAsync([IO.Stream]::Null)
    $child.StandardInput.WriteLine(($fixtures | ConvertTo-Json -Compress))
    $child.StandardInput.Close()
    if (!$child.WaitForExit(60000)) { throw 'Windows PFX bridge timed out.' }
    if ($child.ExitCode -ne 0) {
        # 10 startup, 15 CSR, 20 self-signed, 30 issued. Last digit 1 CSP creation,
        # 2 private parameter export, 3 import, 4 sign/verify. 40 incomplete.
        # 51 missing key, 52 cryptographic provider, 53 unsupported, 54 other.
        throw "Windows PowerShell PFX bridge failed at stage $($child.ExitCode)."
    }
} finally {
    if (!$child.HasExited) { $child.Kill() }
    $child.Dispose()
    $fixtures = $null
}
Write-Host 'PASS Windows PowerShell 5.1 bridged self-signed and issued PFX into ephemeral CSP keys.'
