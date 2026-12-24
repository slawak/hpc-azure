# Windows PowerShell 5.1 and PowerShell 7.4+. No Azure or lab inventory.
function Assert-HpcProfile($Cluster) {
    $hostPattern = '\A[A-Za-z][A-Za-z0-9-]{0,14}\z'
    $fqdn = '\A(?=.{1,253}\z)(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}\z'
    foreach ($field in 'Name','Head','Domain','NetBios','SetupUser','JobUser','SqlServer','SqlAddress','Management','Exchange','OrderSignerSha256') {
        if ($Cluster.$field -isnot [string]) { throw "String expected for $field." }
    }
    foreach ($field in 'MinDays','SqlPort') {
        if ($Cluster.$field -isnot [int] -and $Cluster.$field -isnot [long]) { throw "Integer required for $field." }
    }
    if ($Cluster.Name -notmatch '\A[A-Za-z][A-Za-z0-9-]{0,31}\z' -or
        $Cluster.Domain -notmatch $fqdn -or $Cluster.NetBios -notmatch $hostPattern -or
        $Cluster.SqlServer -notmatch $fqdn -or $Cluster.SqlPort -lt 1 -or $Cluster.SqlPort -gt 65535 -or
        $Cluster.Management -notmatch $hostPattern -or
        $Cluster.Exchange -notmatch '\A\\\\[A-Za-z0-9.-]+\\[A-Za-z0-9_-]+\$?\z' -or
        $Cluster.MinDays -notin (1..365) -or $Cluster.Computes -isnot [array] -or
        $Cluster.Computes.Count -lt 2 -or $Cluster.Computes.Count -gt 8) { throw 'Invalid cluster profile.' }
    $accounts = '^' + [regex]::Escape($Cluster.NetBios) + '\\[A-Za-z0-9._-]{1,20}\z'
    if ($Cluster.SetupUser -notmatch $accounts -or $Cluster.JobUser -notmatch $accounts -or
        $Cluster.JobUser -eq $Cluster.SetupUser) { throw 'Separate setup and job accounts required.' }
    $members = @($Cluster.Head) + $Cluster.Computes
    $seen = @{}
    $ips = @($Cluster.SqlAddress)
    $pins = @($Cluster.OrderSignerSha256)
    foreach ($node in $members) {
        if ($node -isnot [string] -or $node -notmatch $hostPattern -or $seen[$node] -or $node -eq $Cluster.Management -or
            "$node.$($Cluster.Domain)" -eq $Cluster.SqlServer) { throw 'Invalid or duplicate HPC member.' }
        $seen[$node] = $true
        if ($Cluster.Addresses.$node -isnot [string] -or $Cluster.Recipients.$node -isnot [string]) { throw 'Invalid inventory entry.' }
        $ips += $Cluster.Addresses.$node
        $pins += $Cluster.Recipients.$node
    }
    foreach ($ip in $ips) {
        $parsed = [ipaddress]::Parse($ip)
        if ($parsed.AddressFamily -ne 'InterNetwork' -or $parsed.ToString() -cne $ip -or
            [ipaddress]::IsLoopback($parsed) -or $ip -eq '0.0.0.0') { throw 'Invalid inventory IP.' }
    }
    if (@($ips | Sort-Object -Unique).Count -ne $ips.Count -or
        @($pins | Sort-Object -Unique).Count -ne $pins.Count) { throw 'Duplicate IP or transport identity.' }
    foreach ($list in 'IssuerSha256','RootSha256') {
        if ($Cluster.$list -isnot [array]) { throw "Array required for $list." }
        $pins += $Cluster.$list
    }
    foreach ($pin in $pins) {
        if ($pin -isnot [string] -or $pin -notmatch '\A[0-9a-f]{64}\z' -or $pin -match '^0+$') { throw 'Invalid SHA-256 pin.' }
    }
}
function Get-HpcPublicGeneration($Cluster,$Generation) {
    foreach ($field in 'Name','Id','Source','Trust','Thumbprint','LeafSha256') {
        if ($Generation.$field -isnot [string]) { throw 'Invalid generation metadata.' }
    }
    if ($Generation.Name -ine $Cluster.Name -or $Generation.Id -cnotmatch '\A[a-f0-9]{32}\z' -or
        $Generation.Thumbprint -notmatch '\A[a-f0-9]{40}\z' -or $Generation.LeafSha256 -notmatch '\A[a-f0-9]{64}\z' -or
        $Generation.Trust -cnotin 'SelfSigned','CA' -or
        $Generation.Source -cnotin 'SelfSigned','EnterpriseCA','ExternalPfx','ExternalCSR','ExistingStore','LabCA','LabPfx','LabCSR' -or
        ($Generation.Source -eq 'SelfSigned' -and $Generation.Trust -ne 'SelfSigned') -or
        ($Generation.Source -in 'EnterpriseCA','ExternalCSR','LabCA','LabPfx','LabCSR' -and $Generation.Trust -ne 'CA') -or
        ($Generation.Trust -eq 'CA' -and (!$Cluster.IssuerSha256.Count -or !$Cluster.RootSha256.Count))) {
        throw 'Invalid generation or missing CA policy.'
    }
    # Never serialize the input object. It can contain the shared private key.
    [pscustomobject][ordered]@{
        Name=$Cluster.Name; Id=$Generation.Id; Source=$Generation.Source; Trust=$Generation.Trust
        Thumbprint=$Generation.Thumbprint; LeafSha256=$Generation.LeafSha256
    }
}
function Write-HpcOnce([string]$Path,$Value) {
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes((ConvertTo-Json -InputObject $Value -Depth 20 -Compress))
    $stream = [IO.File]::Open($Path,'CreateNew','Write','None')
    try { $stream.Write($bytes,0,$bytes.Length); $stream.Flush($true) } finally { $stream.Dispose() }
}
function Read-HpcJson([string]$Path) {
    $file = [IO.FileInfo]::new($Path)
    if (!$file.Exists -or $file.Length -gt 4MB -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Missing or invalid JSON file $Path"
    }
    [IO.File]::ReadAllText($file.FullName) | ConvertFrom-Json
}
function Get-HpcDigest([string]$Path) {
    $stream = [IO.File]::OpenRead($Path)
    try { (Get-FileHash -InputStream $stream -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant() }
    finally { $stream.Dispose() }
}
function Confirm-HpcContent([string]$Root,[string]$Revision) {
    $file = Join-Path $Root 'Manifest.json'
    if ($Revision -cnotmatch '\A[a-f0-9]{64}\z' -or (Get-HpcDigest $file) -cne $Revision) { throw 'Unexpected release.' }
    $manifest = Read-HpcJson $file
    if ($manifest.Kind -cnotin 'Setup','Operations','Management','Client','UserCheck' -or
        $manifest.Id -cnotmatch '\A[0-9a-f]{32}\z') { throw 'Invalid manifest.' }
    $queue = [Collections.Generic.Queue[string]]::new()
    $queue.Enqueue('')
    $paths = @('Manifest.json')
    foreach ($entry in $manifest.Files) {
        # A file stem such as Hpc.Pki is valid. Never allow empty path
        # segments, dot directories or traversal components.
        if ($entry.Path -isnot [string] -or $entry.Hash -isnot [string] -or
            $entry.Path -cnotmatch '\A(?:[A-Za-z0-9_-]+/)*[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*\.(?:ps1|zip|json)\z' -or
            $entry.Path -in $paths -or $entry.Hash -cnotmatch '\A[0-9a-f]{64}\z') { throw 'Bad manifest entry.' }
        $paths += $entry.Path
    }
    $found = @()
    while ($queue.Count) {
        $rel = $queue.Dequeue()
        foreach ($item in Get-ChildItem -LiteralPath (Join-Path $Root $rel) -Force -ErrorAction Stop) {
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'No indirect content.' }
            $name = $rel + $item.Name
            if ($item.PSIsContainer) { $queue.Enqueue("$name/") }
            elseif ($name -cnotin $paths) { throw "Unexpected file $name." }
            else { $found += $name }
        }
    }
    if ($found.Count -ne $paths.Count) { throw 'Incomplete content.' }
    foreach ($entry in $manifest.Files) {
        if ((Get-HpcDigest (Join-Path $Root $entry.Path)) -cne $entry.Hash) { throw "Modified $($entry.Path)." }
    }
    return $manifest
}
function Initialize-HpcPrivateDirectory([string]$Path) {
    # Under a trusted parent. Reject precreated junctions and permissive folders.
    $system = [Security.Principal.SecurityIdentifier]::new('S-1-5-18')
    $admins = [Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
    if (![IO.Directory]::Exists($Path)) {
        $acl = [Security.AccessControl.DirectorySecurity]::new()
        $acl.SetAccessRuleProtection($true,$false)
        $acl.SetOwner($admins)
        foreach ($id in $system,$admins) {
            $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
                $id,'FullControl','ContainerInherit,ObjectInherit','None','Allow'))
        }
        # The DirectorySecurity overload is a .NET Framework API (WinPS 5.1).
        $null = [IO.Directory]::CreateDirectory($Path,$acl)
    }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    $actual = Get-Acl -LiteralPath $Path
    $rules = @($actual.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier]))
    $sids = @($rules | ForEach-Object { $_.IdentityReference.Value })
    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or !$actual.AreAccessRulesProtected -or
        $actual.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin $admins.Value,$system.Value -or
        $rules.Count -ne 2 -or $admins.Value -notin $sids -or
        $system.Value -notin $sids) { throw 'Unsafe operations directory.' }
    foreach ($rule in $rules) {
        if ($rule.AccessControlType -ne 'Allow' -or $rule.FileSystemRights -ne 'FullControl' -or
            [int]$rule.InheritanceFlags -ne 3 -or [int]$rule.PropagationFlags -ne 0) { throw 'Unsafe rule.' }
    }
}

# Windows PowerShell x64, SYSTEM inside a native task sequence.
function Assert-HpcClientReady {
    param([switch]$AfterRestart)
    if ($AfterRestart) {
        # A native TS can resume before the delayed client and Netlogon.
        try {
            (Get-Service -Name CcmExec -ErrorAction Stop).WaitForStatus('Running',[timespan]::FromMinutes(5))
        } catch {
            # PowerShell can wrap WaitForStatus in a MethodInvocationException.
            $cause = $_.Exception.GetBaseException()
            if ($cause -is [System.ServiceProcess.TimeoutException] -or $cause -is [System.TimeoutException]) {
                throw 'CcmExecTimeout'
            }
            throw 'CcmExecUnavailable'
        }
        for ($i=1; $i -le 24; $i++) {
            try { if (Test-ComputerSecureChannel -ErrorAction Stop) { break } } catch { }
            if ($i -eq 24) { throw 'DomainChannelTimeout' }
            Start-Sleep -Seconds 5
        }
    }
    # Query the live status again after waiting for the domain.
    try { $client = Get-Service -Name CcmExec -ErrorAction Stop }
    catch { throw 'CcmExecUnavailable' }
    if ($client.Status -ne 'Running') { throw 'CcmExecUnavailable' }
}
