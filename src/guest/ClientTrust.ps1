# Run 09, CL01 only. No cluster roles or HPC service keys on this path.
# Reuse the CRL signature, freshness, rollback and chain checks from Trust.ps1.
function Assert-ClientTrustSystem {
    if (![Environment]::Is64BitProcess -or ![Security.Principal.WindowsIdentity]::GetCurrent().IsSystem) {
        throw 'Client machine trust requires x64 SYSTEM.'
    }
}

function Invoke-ClientTrust($Config) {
    Assert-ClientTrustSystem
    $machine = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
    if ($Config.node -cne 'CL01' -or $env:COMPUTERNAME -ne 'CL01' -or
        $Config.private_ips.CL01 -cne '10.77.0.20' -or $Config.private_ips.CA01 -cne '10.77.0.5' -or
        $Config.domain_fqdn -ne 'hpc.test' -or $machine.Domain -ne 'hpc.test' -or
        !$machine.PartOfDomain -or $machine.DomainRole -ne 3 -or $Config.lab_id -cnotmatch '\A[a-z0-9-]{3,48}\z' -or
        $Config.local_crl -isnot [bool] -or !$Config.local_crl -or
        $Config.ca_thumbprint -cnotmatch '\A[0-9A-F]{40}\z' -or
        $Config.action -cnotin 'ClientRoot','ClientProbe','ClientRevoked') {
        throw 'Client trust requires CL01 joined to the expected domain.'
    }
    $pin = $Config.ca_thumbprint
    $install = $Config.action -ceq 'ClientRoot'
    $root = if ($install) { ConvertFrom-LabPublicDer $Config.ca_der }
            else { Get-Item -LiteralPath "Cert:\LocalMachine\Root\$pin" -ErrorAction Stop }
    try {
        Assert-LabTrustAnchor -Root $root -Pin $pin -ExpectedName "HPC8364-$($Config.lab_id)"
        [byte[]]$bytes = if ($install) { [Convert]::FromBase64String($Config.crl_der) }
                        else { [IO.File]::ReadAllBytes((Get-LabCrlPath -Root $root)) }
        $number = Read-LabCrl -Bytes $bytes -Root $root
        if ($number -ne $Config.crl_number) { throw 'Unexpected CRL number on CL01.' }
        if ($install) {
            $number = Install-LabTrust -Root $root -Crl $bytes
            return [pscustomobject]@{ready=$true; thumbprint=$root.Thumbprint; crl_number=$number}
        }
    } finally { $root.Dispose() }

    $retired = $Config.action -ceq 'ClientRevoked'
    if ($Config.generation -cnotin 'clientprobe','v1','v2' -or ($retired -and $Config.generation -cne 'clientprobe')) {
        throw 'Unexpected client trust generation.'
    }
    $leaf = ConvertFrom-LabPublicDer $Config.leaf_der
    try {
        if ($leaf.Thumbprint -cne $Config.leaf_thumbprint -or
            (Test-Path -LiteralPath "Cert:\LocalMachine\My\$($leaf.Thumbprint)" -ErrorAction Stop)) {
            throw 'Unexpected client leaf pin or installed HPC certificate.'
        }
        Assert-LabPkiChain -Certificate $leaf -CaThumbprint $pin -ExpectRevoked:$retired -LocalCrl
        $verdict = if ($retired) { 'Revoked' } else { 'Issued' }
        return [pscustomobject]@{ready=$true; thumbprint=$leaf.Thumbprint; crl_number=$number; verdict=$verdict}
    } finally { $leaf.Dispose() }
}
