# Windows PowerShell 5.1. The operator on PowerShell 7.4+ reuses the same policy.
# DC01 never participates in HPC communication or receives the shared HPC key.
function Get-LabCertificateDnsName {
    'HN01', 'CN01', 'CN02', 'hn01.hpc.test', 'cn01.hpc.test', 'cn02.hpc.test'
}

function Get-LabCertificateSanEncoding {
    # Windows PowerShell 5.1 lacks an X509SubjectAlternativeNameExtension decoder.
    # Compare the exact DER sequence, including order and absence of extra names.
    # Only the fixed ASCII names and short-form lengths are valid in this lab.
    # https://www.rfc-editor.org/rfc/rfc5280.html#section-4.2.1.6
    $names = [Collections.Generic.List[byte]]::new()
    foreach ($dnsName in Get-LabCertificateDnsName) {
        if ($dnsName -cnotmatch '^[A-Za-z0-9.]{1,63}$') { throw 'Invalid lab DNS name.' }
        $names.Add(0x82) # dNSName, context-specific tag 2
        $names.Add([byte]$dnsName.Length)
        $names.AddRange([Text.Encoding]::ASCII.GetBytes($dnsName))
    }
    if ($names.Count -ge 128) { throw 'The lab SAN sequence must use short-form length.' }
    $sequence = [byte[]](0x30, $names.Count) + $names.ToArray()
    return [Convert]::ToBase64String($sequence)
}

function Assert-LabCertificateProfile {
    param([Parameter(Mandatory)] [Security.Cryptography.X509Certificates.X509Certificate2] $Certificate,
          [switch] $AllowExpired,
          [Security.Cryptography.X509Certificates.X509Certificate2] $Issuer,[switch]$LocalCrl)

    $now = [DateTime]::UtcNow
    # This profile checks the expected issuer name and CA properties. The
    # controller and guest perform actual chain validation separately.
    if ($Issuer) {
        $issuerKey = [Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPublicKey($Issuer)
        try {
            if (!$issuerKey -or $issuerKey.ExportParameters($false).Modulus.Length -ne 384 -or
                !$Issuer.Extensions['2.5.29.19'].CertificateAuthority -or
                [Convert]::ToBase64String($Certificate.IssuerName.RawData) -cne
                    [Convert]::ToBase64String($Issuer.SubjectName.RawData)) {
                throw 'Expected a leaf from the pinned RSA-3072 lab CA.'
            }
        } finally { if ($issuerKey) { $issuerKey.Dispose() } }
    } elseif ($Certificate.Issuer -cne 'CN=HN01') { throw 'Expected the self-signed HPC lab certificate.' }

    if ($Certificate.Subject -cne 'CN=HN01' -or
        $Certificate.SignatureAlgorithm.Value -ne '1.2.840.113549.1.1.11' -or
        $Certificate.PublicKey.Oid.Value -ne '1.2.840.113549.1.1.1' -or
        $Certificate.NotBefore.ToUniversalTime() -gt $now -or
        (!$AllowExpired -and $Certificate.NotAfter.ToUniversalTime() -le $now) -or
        ($Certificate.NotAfter.ToUniversalTime() - $Certificate.NotBefore.ToUniversalTime()).TotalDays -gt 90) {
        throw 'Unexpected certificate identity, algorithm or validity period.'
    }
    $public = [Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPublicKey($Certificate)
    try { if ($public.ExportParameters($false).Modulus.Length -ne 256) { throw 'Expected a 2048-bit RSA key.' } }
    finally { $public.Dispose() }

    $extensions = $Certificate.Extensions
    # https://www.rfc-editor.org/rfc/rfc5280.html#section-4.2
    if ($LocalCrl -and $Issuer -and (Test-LabLocalCrlLeaf $Certificate $Issuer)) { return }
    # Require the four leaf extensions. Only noncritical AD CS metadata
    # (AKI, SKI, CDP and CA version) may accompany them in CA mode.
    $required = @('2.5.29.19','2.5.29.15','2.5.29.37','2.5.29.17')
    $optional = @('2.5.29.35','2.5.29.14','2.5.29.31','1.3.6.1.4.1.311.21.1')
    $seen = @{}
    foreach ($extension in $extensions) {
        $oid = $extension.Oid.Value
        if ($seen[$oid] -or ($oid -notin $required -and
            (!$Issuer -or $extension.Critical -or $oid -notin $optional))) {
            throw 'Unexpected or duplicate HPC certificate extension.'
        }
        $seen[$oid] = $true
    }
    foreach ($oid in $required) {
        if (!$seen[$oid]) { throw 'Missing required HPC certificate extension.' }
    }
    $eku = @($extensions['2.5.29.37'].EnhancedKeyUsages | ForEach-Object { $_.Value })
    if (!$extensions['2.5.29.19'].Critical -or $extensions['2.5.29.19'].CertificateAuthority -or
        [int]$extensions['2.5.29.15'].KeyUsages -ne 0xA0 -or
        $eku.Count -ne 2 -or $eku -notcontains '1.3.6.1.5.5.7.3.1' -or
        $eku -notcontains '1.3.6.1.5.5.7.3.2' -or
        [Convert]::ToBase64String($extensions['2.5.29.17'].RawData) -cne (Get-LabCertificateSanEncoding)) {
        throw 'Certificate does not match the fixed HPC lab profile.'
    }
}

function Add-LabStoreCertificate {
    param([string] $Name, $Certificate)
    $store = [Security.Cryptography.X509Certificates.X509Store]::new($Name, 'LocalMachine')
    try {
        $store.Open('ReadWrite')
        $Certificate.FriendlyName = 'HPC8364-lab-' + $Certificate.Thumbprint
        $store.Add($Certificate)
    } finally { $store.Dispose() }
}

# The key is imported into a fresh machine container, never into an existing one.
# https://learn.microsoft.com/dotnet/api/system.security.cryptography.cspproviderflags
function Get-LabKeyFile {
    param($Key)
    if ($Key -isnot [Security.Cryptography.RSACryptoServiceProvider]) {
        throw 'Expected a legacy CSP RSA key.'
    }
    $info = $Key.CspKeyContainerInfo
    if (!$info.MachineKeyStore -or $info.Exportable -or [int]$info.KeyNumber -ne 1 -or
        $info.ProviderType -ne 24 -or $info.KeyContainerName -notlike 'HPC8364-lab-*') {
        throw 'Expected non-exportable AT_KEYEXCHANGE in the lab machine CSP.'
    }
    Join-Path "$env:ProgramData\Microsoft\Crypto\RSA\MachineKeys" $info.UniqueKeyContainerName
}

function Add-LabMachineKey {
    param($Source)
    $parameters = [Security.Cryptography.CspParameters]::new(
        24, 'Microsoft Enhanced RSA and AES Cryptographic Provider', "HPC8364-lab-$([guid]::NewGuid())"
    )
    $parameters.KeyNumber = 1
    $parameters.Flags = 'UseMachineKeyStore,UseNonExportableKey,NoPrompt'
    $sourceKey = [Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($Source)
    $machineKey = [Security.Cryptography.RSACryptoServiceProvider]::new($parameters)
    $leaf = [Security.Cryptography.X509Certificates.X509Certificate2]::new($Source.RawData)
    try {
        $machineKey.PersistKeyInCsp = $false
        $private = $sourceKey.ExportParameters($true)
        try { $machineKey.ImportParameters($private) }
        finally {
            foreach ($part in 'D','P','Q','DP','DQ','InverseQ') {
                [Array]::Clear($private.$part, 0, $private.$part.Length)
            }
        }

        # Empty MSI ServiceInstall.StartName defaults to LocalSystem. No Service Fabric here.
        # https://learn.microsoft.com/en-us/windows/win32/msi/serviceinstall-table
        $path = Get-LabKeyFile $machineKey
        $acl = Get-Acl -LiteralPath $path
        $acl.SetSecurityDescriptorSddlForm('D:P(A;;FA;;;SY)(A;;FA;;;BA)', 'Access')
        Set-Acl -LiteralPath $path -AclObject $acl -ErrorAction Stop
        # The PrivateKey setter is available on .NET Framework (Windows PowerShell 5.1).
        $leaf.PrivateKey = $machineKey
        Add-LabStoreCertificate -Name My -Certificate $leaf
        $machineKey.PersistKeyInCsp = $true
    } finally {
        $leaf.Dispose()
        $machineKey.Dispose()
        $sourceKey.Dispose()
    }
}

function Install-LabCertificate {
    param([string] $Thumbprint, $Secrets, $Issuer,[switch]$LocalCrl)
    $pfx = [Convert]::FromBase64String($Secrets.pfx)
    $flags = [Security.Cryptography.X509Certificates.X509KeyStorageFlags]'EphemeralKeySet,Exportable'
    $source = [Security.Cryptography.X509Certificates.X509Certificate2]::new(
        $pfx, [string]$Secrets.pfx_password, $flags
    )
    try {
        Assert-LabCertificateProfile -Certificate $source -Issuer $Issuer -LocalCrl:$LocalCrl
        if (!$source.HasPrivateKey -or $source.Thumbprint -ne $Thumbprint) {
            throw 'The PFX does not match the expected key and thumbprint.'
        }
        if ($Issuer) {
            if (Test-Path -LiteralPath "Cert:\LocalMachine\Root\$Thumbprint") {
                throw 'CA-issued leaf must not be in Root.'
            }
            # Validate before persisting a private key, then verify the store independently.
            Assert-LabPkiChain -Certificate $source -CaThumbprint $Issuer.Thumbprint -LocalCrl:$LocalCrl
        }
        if (!(Test-Path -LiteralPath "Cert:\LocalMachine\My\$Thumbprint")) {
            # .NET Framework in Windows PowerShell 5.1 can verify the ephemeral
            # PFX but cannot reliably transfer that handle to the legacy CSP.
            # RunAs may lack a user profile. Use the machine store without
            # PersistKeySet and dispose this temporary exportable key after copying.
            # https://learn.microsoft.com/dotnet/api/system.security.cryptography.x509certificates.x509keystorageflags
            if ($PSVersionTable.PSEdition -eq 'Desktop') {
                $transfer = [Security.Cryptography.X509Certificates.X509Certificate2]::new(
                    $pfx, [string]$Secrets.pfx_password,
                    [Security.Cryptography.X509Certificates.X509KeyStorageFlags]'MachineKeySet,Exportable'
                )
                try {
                    if (!$transfer.HasPrivateKey -or $transfer.Thumbprint -ne $Thumbprint) {
                        throw 'Unexpected PFX transfer identity.'
                    }
                    Add-LabMachineKey -Source $transfer
                } finally { $transfer.Dispose() }
            } else {
                Add-LabMachineKey -Source $source
            }
        }
        if (!$Issuer -and !(Test-Path -LiteralPath "Cert:\LocalMachine\Root\$Thumbprint")) {
            $public = [Security.Cryptography.X509Certificates.X509Certificate2]::new($source.RawData)
            try { Add-LabStoreCertificate -Name Root -Certificate $public }
            finally { $public.Dispose() }
        }
    } finally { $source.Dispose(); [Array]::Clear($pfx, 0, $pfx.Length) }
}

function Assert-LabStoredCertificate {
    param([string] $Thumbprint, $Issuer,[switch]$LocalCrl)
    $leaf = Get-Item -LiteralPath "Cert:\LocalMachine\My\$Thumbprint" -ErrorAction Stop
    $anchor = $null
    try {
        Assert-LabCertificateProfile -Certificate $leaf -Issuer $Issuer -LocalCrl:$LocalCrl
        if (!$leaf.HasPrivateKey -or $leaf.Thumbprint -ne $Thumbprint -or
            $leaf.FriendlyName -ne "HPC8364-lab-$Thumbprint") {
            throw 'Certificate store mismatch or foreign certificate.'
        }
        if ($Issuer) {
            if (Test-Path -LiteralPath "Cert:\LocalMachine\Root\$Thumbprint") {
                throw 'CA-issued leaf must not be in Root.'
            }
            Assert-LabPkiChain -Certificate $leaf -CaThumbprint $Issuer.Thumbprint -LocalCrl:$LocalCrl
        } else {
            $anchor = Get-Item -LiteralPath "Cert:\LocalMachine\Root\$Thumbprint" -ErrorAction Stop
            if ($anchor.HasPrivateKey -or $anchor.FriendlyName -ne "HPC8364-lab-$Thumbprint" -or
                [Convert]::ToBase64String($leaf.RawData) -cne [Convert]::ToBase64String($anchor.RawData)) {
                throw 'Unexpected self-signed HPC trust anchor.'
            }
        }
        $path = Get-LabKeyFile $leaf.PrivateKey
        $acl = Get-Acl -LiteralPath $path -ErrorAction Stop
        $rules = $acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier])
        $sids = @($rules | ForEach-Object { $_.IdentityReference.Value })
        if (!$acl.AreAccessRulesProtected -or $sids.Count -ne 2 -or
            $sids -notcontains 'S-1-5-18' -or $sids -notcontains 'S-1-5-32-544') {
            throw 'Unexpected ACL on the private key.'
        }
        foreach ($rule in $rules) {
            if ($rule.AccessControlType -ne 'Allow' -or
                $rule.FileSystemRights -ne [Security.AccessControl.FileSystemRights]::FullControl) {
                throw 'Expected SYSTEM and Administrators full access on the private key.'
            }
        }
    } finally { $leaf.Dispose(); if ($anchor) { $anchor.Dispose() } }
}

function Assert-LabCertificateRole {
    param($Local, [bool] $IsHead)
    $role = if ($IsHead) { 'HN' } else { 'CN' }
    # The 8364 chainer passes NONDOMAINJOIN="#0" for AD members. Both MSI
    # packages map it to a DWORD. Do not silently coerce a missing value to 0.
    # https://learn.microsoft.com/en-us/windows/win32/msi/registry-table
    if ($Local.InstalledRole -notcontains $role -or
        !$Local.PSObject.Properties['NonDomainRole'] -or $Local.NonDomainRole -isnot [int] -or
        $Local.NonDomainRole -ne 0 -or (!$IsHead -and $Local.ClusterConnectionString -ne 'HN01')) {
        throw 'Unexpected node role, domain mode or HPC cluster.'
    }
}

# Read both local registry views and, on HN01 only, the cluster property store.
# https://github.com/Azure/hpcpack-template/blob/dea762e0b8150a2fcf9788a8226a48e74f9cd366/Scripts/Update-HpcNodeCertificate.ps1#L317-L326
# https://github.com/Azure/hpcpack/blob/25374c26eadcbc6a206c5db89bee4aa3271a596b/CHANGELOG.md#L15-L33
function Get-LabCertificateState {
    $paths = @('HKLM:\SOFTWARE\Microsoft\HPC', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\HPC')
    $isHead = $env:COMPUTERNAME -eq 'HN01'
    $local = Get-ItemProperty -LiteralPath $paths[0] -ErrorAction Stop
    Assert-LabCertificateRole -Local $local -IsHead $isHead

    $values = [ordered]@{}
    foreach ($path in $paths) {
        if (!(Test-Path -LiteralPath $path)) { continue }
        $key = Get-Item -LiteralPath $path -ErrorAction Stop
        if ($key.GetValue('TrustedClusterCertThumbprints')) { throw 'Unexpected local multi-cert configuration.' }
        $value = $key.GetValue('SSLThumbprint')
        if ($path -eq $paths[0] -or $value) { $values[$path] = $value }
    }

    if ($isHead) {
        if (!(Get-Command Get-HpcClusterRegistry -ErrorAction SilentlyContinue)) {
            $homePath = [Environment]::GetEnvironmentVariable('CCP_HOME', 'Machine')
            Import-Module (Join-Path $homePath 'Bin\ccppsh.dll') -Global -ErrorAction Stop
        }
        $properties = @(Get-HpcClusterRegistry -Scheduler HN01 -ErrorAction Stop)
        $active = @($properties | Where-Object { $_.Name -eq 'SSLThumbprint' })
        if ($active.Count -ne 1) { throw 'No unique cluster SSLThumbprint.' }
        if ($properties | Where-Object { $_.Name -eq 'TrustedClusterCertThumbprints' -and $_.Value }) {
            throw 'Unexpected cluster multi-cert configuration.'
        }
        $values['cluster'] = $active[0].Value
    }
    return $values
}

function Set-LabCertificateBinding {
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact='Low')]
    param([string] $Thumbprint, $State)
    if (!$PSCmdlet.ShouldProcess($env:COMPUTERNAME, 'Switch HPC certificate binding')) {
        throw 'Certificate switch cancelled.'
    }
    # Update the cluster first, while the old client binding can still be used.
    if ($State.Contains('cluster') -and $State['cluster'] -ne $Thumbprint) {
        $null = Set-HpcClusterRegistry -Scheduler HN01 -PropertyName SSLThumbprint -PropertyValue $Thumbprint -ErrorAction Stop
    }
    foreach ($path in @($State.Keys)) {
        if ($path -ne 'cluster' -and $State[$path] -ne $Thumbprint) {
            Set-ItemProperty -LiteralPath $path -Name SSLThumbprint -Value $Thumbprint -ErrorAction Stop
        }
    }
}

function Remove-LabPreviousCertificate {
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact='Low')]
    param([string] $Previous, $Issuer,[switch]$LocalCrl)
    if (!$PSCmdlet.ShouldProcess($Previous, 'Retire old lab certificate and key')) {
        throw 'Certificate retirement cancelled.'
    }
    $root = "Cert:\LocalMachine\Root\$Previous"
    $my = "Cert:\LocalMachine\My\$Previous"
    if ($Issuer -and ($Issuer.Thumbprint -eq $Previous -or (Test-Path -LiteralPath $root))) {
        throw 'Refusing to retire a CA or a CA-issued leaf in Root.'
    }
    # Check every remaining object before deleting either one. A partial cleanup can be repeated.
    foreach ($path in $root,$my) {
        if (!(Test-Path -LiteralPath $path)) { continue }
        $old = Get-Item -LiteralPath $path -ErrorAction Stop
        try {
            Assert-LabCertificateProfile -Certificate $old -AllowExpired -Issuer $Issuer -LocalCrl:$LocalCrl
            if ($old.FriendlyName -ne "HPC8364-lab-$Previous" -or $old.Thumbprint -ne $Previous) {
                throw 'Refusing to delete a certificate not created by this lab.'
            }
            if ($path -eq $my) { $null = Get-LabKeyFile $old.PrivateKey }
            elseif ($old.HasPrivateKey) { throw 'Unexpected private key in Root.' }
        } finally { $old.Dispose() }
    }
    if (!$Issuer -and (Test-Path -LiteralPath $root)) { Remove-Item -Path $root -Confirm:$false -ErrorAction Stop }
    if (Test-Path -LiteralPath $my) { Remove-Item -Path $my -DeleteKey -Confirm:$false -ErrorAction Stop }
    if ((Test-Path -LiteralPath $root) -or (Test-Path -LiteralPath $my)) {
        throw 'Failed to remove retired lab certificate.'
    }
}

function Invoke-LabCertificate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [ValidateSet('Stage','Switch','Check','Retire')] [string] $Action,
        [Parameter(Mandatory)] $Config,
        $Secrets
    )
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    $localCrl = $Config.PSObject.Properties['local_crl'] -and $Config.local_crl -eq $true
    $target = [string]$Config.thumbprint
    $previous = [string]$Config.previous
    if ($env:COMPUTERNAME -notin 'HN01','CN01','CN02') { throw 'Unexpected lab computer name.' }
    # Require an AD member server even for Stage, before the HPC MSI is installed.
    # https://learn.microsoft.com/en-us/windows/win32/cimwin32prov/win32-computersystem
    $system = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
    if (!$system.PartOfDomain -or $system.DomainRole -ne 3 -or $system.Domain -ne 'hpc.test') {
        throw 'Expected an AD member server of hpc.test.'
    }
    if ($target -notmatch '\A[0-9a-f]{40}\z' -or
        (($previous -or $Action -in 'Switch','Retire') -and
            ($previous -notmatch '\A[0-9a-f]{40}\z' -or $previous -eq $target))) {
        throw 'Expected valid, distinct certificate thumbprints.'
    }

    $caPin = if ($Config -is [Collections.IDictionary]) { [string]$Config['ca_thumbprint'] }
             elseif ($Config.PSObject.Properties['ca_thumbprint']) { [string]$Config.ca_thumbprint }
    $issuer = $null
    try {
        if ($caPin) {
            if ($caPin -notmatch '\A[0-9a-f]{40}\z' -or $caPin -in $target,$previous) {
                throw 'Invalid or conflicting CA thumbprint.'
            }
            $issuer = Get-Item -LiteralPath "Cert:\LocalMachine\Root\$caPin" -ErrorAction Stop
            if (!$issuer -or $issuer.Thumbprint -ne $caPin -or $issuer.HasPrivateKey) {
                throw 'Expected the public pinned root in the machine store.'
            }
        }
        if ($Action -eq 'Stage') { Install-LabCertificate $target $Secrets -Issuer $issuer -LocalCrl:$localCrl }
        Assert-LabStoredCertificate $target -Issuer $issuer -LocalCrl:$localCrl
        if ($Action -ne 'Stage') {
            $state = Get-LabCertificateState
            foreach ($current in $state.Values) {
                if ($current -eq $target) { continue }
                if ($Action -ne 'Switch' -or $current -ne $previous) {
                    throw 'Unexpected active certificate. Refusing to change bindings or remove keys.'
                }
            }
            if ($Action -eq 'Switch') { Set-LabCertificateBinding $target $state }
            if ($Action -eq 'Retire') { Remove-LabPreviousCertificate $previous -Issuer $issuer -LocalCrl:$localCrl }
        }
    } finally { if ($issuer) { $issuer.Dispose() } }
    # Switch writes the binding only. The caller reboots and then runs Check.
    [pscustomobject]@{ action = $Action; thumbprint = $target; computer = $env:COMPUTERNAME }
}
