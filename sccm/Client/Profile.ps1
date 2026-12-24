# Windows PowerShell 5.1 and PowerShell 7. No cluster credentials or CMS recipients.
function Get-HpcClientPackageFiles {
    'Common.ps1','Invoke-Client.ps1','Media.ps1','Client/Profile.ps1','Client/Install.ps1',
    'Client/Runtime.ps1','Client.json','v8364.zip'
}

function Assert-HpcClientProfile {
    param([Parameter(Mandatory)]$Profile)
    $strings = 'Name','Domain','NetBios','Client','ClientAddress','Head','HeadAddress','SqlServer','SqlAddress'
    $fields = $strings + @('SqlPort','RootSha256')
    $actual = @($Profile.PSObject.Properties | ForEach-Object Name)
    if ($Profile -isnot [pscustomobject] -or $actual.Count -ne $fields.Count -or
        @($actual | Where-Object { $_ -cnotin $fields }).Count) {
        throw 'Use only the documented public client fields.'
    }
    foreach ($name in $strings) {
        if ($Profile.$name -isnot [string]) { throw "Invalid client field $name." }
    }
    $fqdn = '\A(?=.{1,253}\z)(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}\z'
    foreach ($name in 'NetBios','Client','Head') {
        if ($Profile.$name -notmatch '\A[a-z](?:[a-z0-9-]{0,13}[a-z0-9])?\z') { throw 'Invalid host or domain name.' }
    }
    if ($Profile.Name -notmatch '\A[a-z][a-z0-9-]{0,31}\z' -or
        $Profile.Domain -notmatch $fqdn -or $Profile.SqlServer -notmatch $fqdn -or
        $Profile.NetBios -eq $Profile.Client -or $Profile.Client -eq $Profile.Head -or $Profile.SqlServer.Split('.')[0] -in $Profile.Client,$Profile.Head -or
        ($Profile.SqlPort -isnot [int] -and $Profile.SqlPort -isnot [long]) -or
        $Profile.SqlPort -lt 1 -or $Profile.SqlPort -gt 65535) { throw 'Expected a separate client, head and SQL host.' }
    $addresses = @($Profile.ClientAddress,$Profile.HeadAddress,$Profile.SqlAddress)
    foreach ($value in $addresses) {
        $ip = [ipaddress]::Parse($value)
        if ($ip.AddressFamily -ne 'InterNetwork' -or $ip.ToString() -cne $value -or
            $ip.GetAddressBytes()[0] -in 0,127 -or $ip.GetAddressBytes()[0] -ge 224) { throw 'Expected unicast IPv4.' }
    }
    if (@($addresses | Sort-Object -Unique).Count -ne 3) { throw 'Address collision.' }
    $pins = $Profile.RootSha256
    if ($pins -isnot [array] -or !$pins.Count -or @($pins | Sort-Object -Unique).Count -ne $pins.Count) {
        throw 'Provide distinct CA root SHA-256 pins.'
    }
    foreach ($pin in $pins) {
        if ($pin -isnot [string] -or $pin -notmatch '\A[0-9a-f]{64}\z' -or $pin -match '^0+$') {
            throw 'Invalid CA pin.'
        }
    }
}

function Assert-HpcClientDns([string]$Name,[string]$Address) {
    $ips = @([Net.Dns]::GetHostAddresses($Name) | ForEach-Object IPAddressToString | Sort-Object -Unique)
    if ($ips.Count -ne 1 -or $ips[0] -cne $Address) { throw "Unexpected DNS result for $Name." }
}

# Check pre-provisioned corporate trust. Do not install an anchor, change the
# system trust policy or pretend this proves which TLS peer the scheduler uses.
function Assert-HpcClientTrust {
    param([Parameter(Mandatory)]$Profile)
    Assert-HpcClientProfile $Profile
    Assert-HpcClientDns $Profile.Head $Profile.HeadAddress
    Assert-HpcClientDns "$($Profile.Head).$($Profile.Domain)" $Profile.HeadAddress
    $matched = @{}
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        foreach ($cert in Get-ChildItem -LiteralPath 'Cert:\LocalMachine\Root' -ErrorAction Stop) {
            $pin = [BitConverter]::ToString($sha.ComputeHash($cert.RawData)).Replace('-','')
            if ($pin -notin $Profile.RootSha256) { continue }
            $ca = $cert.Extensions['2.5.29.19']
            if (!$ca -or !$ca.CertificateAuthority -or $cert.HasPrivateKey -or
                $cert.NotBefore -gt [datetime]::Now -or $cert.NotAfter -le [datetime]::Now) {
                throw 'Expected valid public CA certificate.'
            }
            $matched[$pin] = $true
        }
    } finally { $sha.Dispose() }
    if ($matched.Count -ne $Profile.RootSha256.Count) { throw 'Provision approved CA roots by policy before deployment.' }
}

function Assert-HpcClientSqlTimeout([string]$Address,[int]$Port) {
    $tcp = [Net.Sockets.TcpClient]::new()
    try {
        $op = $tcp.BeginConnect([ipaddress]::Parse($Address),$Port,$null,$null)
        if (!$op.AsyncWaitHandle.WaitOne(5000)) { return }
        try { $tcp.EndConnect($op) }
        catch [Net.Sockets.SocketException] {
            if ($_.Exception.SocketErrorCode -eq 'TimedOut') { return }
            throw 'ClientSqlInconclusive'
        }
        throw 'ClientSqlReachable'
    } finally { $tcp.Dispose() }
}
