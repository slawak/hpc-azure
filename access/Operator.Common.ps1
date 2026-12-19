#requires -Version 7.4
# Shared by the trusted exporter and the disposable VM operator. No Azure writes.
function Get-OperatorPath {
    param([string]$Path,[switch]$New,[switch]$OutsideGit)
    if ($PWD.Provider.Name -ne 'FileSystem' -or !$Path) { throw 'Expected a filesystem path.' }
    $full = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($Path,$PWD.ProviderPath))
    if ($New -and (Test-Path -LiteralPath $full)) { throw 'Use a new private handoff directory.' }
    $item = $full
    do {
        if (!$New -or $item -ne $full) {
            $entry = Get-Item -LiteralPath $item -Force -ErrorAction Stop
            if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Links are not accepted.' }
        }
        if ($OutsideGit -and ((Test-Path -LiteralPath (Join-Path $item '.git') -PathType Leaf) -or
            (Test-Path -LiteralPath (Join-Path $item '.git/HEAD')))) {
            throw 'Keep the handoff outside all Git working trees.'
        }
        $item = [IO.Path]::GetDirectoryName($item)
    } while ($item)
    return $full
}

function New-OperatorDirectory {
    param([string]$Path)
    if (Test-Path -LiteralPath $Path) { throw 'Private destination already exists.' }
    # The parent directory must be controlled exclusively by the invoking user.
    if (!$IsWindows) {
        $null = [IO.Directory]::CreateDirectory($Path,[IO.UnixFileMode]'UserRead,UserWrite,UserExecute')
    } else {
        $acl = [Security.AccessControl.DirectorySecurity]::new()
        $acl.SetAccessRuleProtection($true,$false)
        $user = [Security.Principal.WindowsIdentity]::GetCurrent().User
        $acl.SetOwner($user)
        foreach ($sid in $user,([Security.Principal.SecurityIdentifier]::new('S-1-5-18'))) {
            $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
                $sid,'FullControl','ContainerInherit,ObjectInherit','None','Allow'))
        }
        [IO.FileSystemAclExtensions]::Create([IO.DirectoryInfo]::new($Path),$acl)
    }
}

function Assert-OperatorPrivate {
    param([string]$Path)
    $null = Get-OperatorPath $Path
    if (!$IsWindows) {
        if (([int][IO.File]::GetUnixFileMode($Path) -band 63) -ne 0) { throw 'Restrict private directory to its owner (0700).' }
    } else {
        $acl = Get-Acl -LiteralPath $Path
        $sid = [Security.Principal.SecurityIdentifier]
        $owner = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        if (!$acl.AreAccessRulesProtected -or $acl.GetOwner($sid).Value -ne $owner) { throw 'Use an owner-only private ACL.' }
        foreach ($rule in $acl.GetAccessRules($true,$true,$sid)) {
            if ($rule.AccessControlType -eq 'Allow' -and $rule.IdentityReference.Value -notin $owner,'S-1-5-18') {
                throw 'Private directory admits another principal.'
            }
        }
    }
}

function Read-OperatorJson {
    param([string]$Path)
    $file = Get-OperatorPath $Path
    try { $obj = [IO.File]::ReadAllText($file) | ConvertFrom-Json -AsHashtable -Depth 20 -ErrorAction Stop }
    catch { throw 'Invalid handoff, journal or manifest JSON.' }
    if ($obj -isnot [Collections.IDictionary]) { throw 'Expected a JSON object.' }
    return $obj
}

function Get-OperatorBinding {
    param([string]$Manifest,[string]$Repository,[string]$Handoff,[switch]$Export)
    if ($env:TF_LOG -or $env:TF_LOG_PATH -or $env:AZURE_CORE_LOG_LEVEL -eq 'debug' -or
        $DebugPreference -ne 'SilentlyContinue' -or (Get-ChildItem 'Env:TF_CLI_ARGS*')) {
        throw 'Disable diagnostic logs and Terraform argument injection.'
    }
    $repo = Get-OperatorPath $Repository
    $null = Get-OperatorPath (Join-Path $repo 'Invoke-Lab.ps1')
    $null = Get-OperatorPath (Join-Path $repo 'infra')
    $dest = Get-OperatorPath $Handoff -New:$Export -OutsideGit
    $sep = [IO.Path]::DirectorySeparatorChar
    if ($dest -eq $repo -or $dest.StartsWith("$repo$sep",'OrdinalIgnoreCase') -or
        $repo.StartsWith("$dest$sep",'OrdinalIgnoreCase')) { throw 'Handoff and repository must be separate.' }
    $m = Read-OperatorJson $Manifest
    if ($m.profile -cne 'Operate' -or $m.labId -cnotmatch '\A[a-z][a-z0-9]{1,14}-[a-f0-9]{8}\z' -or
        $m.resourceGroup -cne "rg-$($m.labId)" -or $m.vmIds.Count -ne 4) { throw 'Expected a dedicated Operate lab.' }
    $parts = @($m.labId,$m.resourceGroup)
    foreach ($id in @($m.tenantId,$m.subscriptionId,$m.clientId,$m.principalId) +
        @($m.vmIds.DC01,$m.vmIds.HN01,$m.vmIds.CN01,$m.vmIds.CN02)) {
        if ([guid]$id -eq [guid]::Empty -or $id -ne ([guid]$id).ToString() -or $id -in $parts) {
            throw 'Invalid or duplicate manifest identifier.'
        }
        $parts += $id
    }
    return @{manifest=$m; repo=$repo; handoff=$dest; binding=($parts -join '|')
        work=(Join-Path $repo ".lab/$($m.labId)")}
}

function Select-OperatorOutput {
    param($Context,$OutputData)
    $m = $Context.manifest
    if ($OutputData.credentials.sensitive -isnot [bool] -or !$OutputData.credentials.sensitive) {
        throw 'Expected sensitive Terraform credentials.'
    }
    $src = $OutputData.lab.value
    if ($src.lab_id -cne $m.labId -or $src.resource_group -cne $m.resourceGroup -or
        $src.subscription_id -ne $m.subscriptionId -or $src.head_principal_id -ne $m.headId -or $src.domain_fqdn -cne 'hpc.test' -or $src.domain_netbios -cne 'HPCLAB') {
        throw 'Terraform lab does not match Operate manifest.'
    }
    $lab = @{vm_names=@{};vm_ids=@{};private_ips=@{}}
    foreach ($key in 'lab_id','resource_group','subscription_id','location','domain_fqdn','domain_netbios',
        'sql_admin','sql_fqdn','sql_private_ip','head_principal_id','admin_user') {
        if ($src[$key] -isnot [string] -or !$src[$key]) { throw 'Missing required lab field.' }
        $lab[$key] = $src[$key]
    }
    $ips = @{DC01='10.77.0.4';HN01='10.77.0.10';CN01='10.77.0.11';CN02='10.77.0.12'}
    foreach ($name in $ips.Keys) {
        if ($src.vm_ids[$name] -ne $m.vmIds[$name] -or $src.vm_names[$name] -ne "$($m.labId)-$name" -or
            $src.private_ips[$name] -ne $ips[$name]) { throw 'VM inventory mismatch.' }
        foreach ($field in 'vm_names','vm_ids','private_ips') { $lab[$field][$name] = $src[$field][$name] }
    }
    $secrets = @{}
    foreach ($key in 'setup_password','job_password','pfx_password') {
        $value = $OutputData.credentials.value[$key]
        if ($value -isnot [string] -or $value.Length -lt 20 -or $value.Length -gt 128) {
            throw 'Unexpected operator credential format.'
        }
        $secrets[$key] = $value
    }
    return @{lab=@{value=$lab};credentials=@{sensitive=$true;value=$secrets}}
}

function Test-OperatorCheckpoint {
    param($Context,$Snapshot,[string]$Path,[string]$Action='Export')
    foreach ($name in 'pending.json','state.new') {
        if (Test-Path -LiteralPath (Join-Path $Path $name)) { throw 'Resolve pending or incomplete controller operation first.' }
    }
    $state = Read-OperatorJson (Join-Path $Path 'state.json')
    $lab = $Snapshot.lab.value
    $binding = (@('DC01','HN01','CN01','CN02') | ForEach-Object { "$_=$($lab.vm_ids[$_])" }) -join ','
    if ($state.machines -cne $binding -or $state.group -cne $lab.resource_group -or $state.lab -cne $lab.lab_id -or
        $state.subscription -ne $lab.subscription_id -or $state.sql -ne $lab.sql_fqdn -or
        $state.identity -ne $lab.head_principal_id -or $state.certificate_mode -notin 'SelfSigned','Adcs') {
        throw 'Stale or foreign lab journal.'
    }
    $stable = $state.phase -in 'v1','v2','done'
    if ($stable -and ($state.drained -or $state.restart.Count -or $state.done.Count)) { throw 'Incomplete checkpoint.' }
    if (!$stable -and !(($state.phase -eq 'rotating' -and $Action -in 'Rotate','Rollback') -or
        ($state.phase -eq 'rollback' -and $Action -eq 'Rollback') -or
        ($state.phase -eq 'retiring' -and $Action -eq 'Retire'))) { throw 'Wrong phase for handoff or action.' }
    if ($state.certificate_mode -eq 'Adcs' -and
        ($state.pki.pin -notmatch '\A[a-f0-9]{40}\z' -or $state.pki.probeState -notin 'unused','complete')) {
        throw 'Invalid CA checkpoint.'
    }
    $files = @('state.json')
    foreach ($gen in 'v1','v2') {
        if ($gen -eq 'v1' -and $state.phase -eq 'done') { continue }
        if ($gen -eq 'v2' -and !$state.certs[$gen] -and $state.phase -in 'v1','rotating') { continue }
        $pfx = Join-Path $Path "$gen.pfx"
        if ($gen -eq 'v1' -and $state.phase -eq 'retiring' -and !(Test-Path -LiteralPath $pfx)) { continue }
        $null = Get-OperatorPath $pfx
        try {
            $cert = [Security.Cryptography.X509Certificates.X509Certificate2]::new(
                [IO.File]::ReadAllBytes($pfx),$Snapshot.credentials.value.pfx_password,
                [Security.Cryptography.X509Certificates.X509KeyStorageFlags]::EphemeralKeySet)
        } catch { throw 'Cannot open encrypted generation.' }
        try {
            if (!$cert.HasPrivateKey -or $cert.Thumbprint -ne $state.certs[$gen] -or $cert.Subject -cne 'CN=HN01' -or
                $cert.NotBefore -gt (Get-Date) -or $cert.NotAfter -le (Get-Date)) { throw 'Expired or mismatched generation.' }
        } finally { $cert.Dispose() }
        $files += "$gen.pfx"
    }
    foreach ($item in Get-ChildItem -LiteralPath $Path -Force) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked checkpoint file.' }
        if ($item.Name -like '*.pfx' -and $item.Name -notin $files) { throw 'Unexpected PFX in journal.' }
        if ($item.Name -like '*.key' -and $stable) { throw 'Unfinished CA request.' }
    }
    return $files
}
