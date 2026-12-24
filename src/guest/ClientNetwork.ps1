# Windows PowerShell 5.1, SYSTEM on CL01 only. Leave audit failures and all
# unrelated subcategories untouched. Never export the Security log or raw XML.
function Assert-ClientNetworkSystem {
    $token = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        if (!$token.IsSystem) { throw 'Client network auditing requires SYSTEM.' }
    } finally { $token.Dispose() }
}

function Invoke-ClientAuditTool([string[]]$Arguments) {
    & "$env:windir\System32\auditpol.exe" @Arguments
    if ($LASTEXITCODE) { throw 'WFP audit policy command failed.' }
}

# https://learn.microsoft.com/windows/win32/fwp/auditing-and-logging
# https://learn.microsoft.com/windows-server/administration/windows-commands/auditpol-get
# https://learn.microsoft.com/windows-server/administration/windows-commands/auditpol-set
function Invoke-ClientAuditPolicy {
    param([ValidateSet('get','enable','disable')][string]$Mode)
    $guid = '{0CCE9226-69AE-11D9-BED3-505054503030}'
    if ($Mode -eq 'get') {
        $csv = Invoke-ClientAuditTool @('/get',"/subcategory:$guid",'/r')
        $rows = @($csv | ConvertFrom-Csv)
        # Initialize-Guest requires Windows Server 2025 en-US.
        if ($rows.Count -ne 1 -or $rows[0].'Subcategory GUID' -ne $guid -or
            $rows[0].'Inclusion Setting' -notin 'No Auditing','Failure','Success','Success and Failure') {
            throw 'Unexpected WFP audit policy report.'
        }
        return $rows[0].'Inclusion Setting' -in 'Success','Success and Failure'
    }
    $null = Invoke-ClientAuditTool @('/set',"/subcategory:$guid","/success:$Mode")
}

function Set-ClientAuditSuccess([bool]$Enabled) {
    if ((Invoke-ClientAuditPolicy get) -eq $Enabled) { return }
    if ($Enabled) { Invoke-ClientAuditPolicy enable }
    else { Invoke-ClientAuditPolicy disable }
    if ((Invoke-ClientAuditPolicy get) -ne $Enabled) {
        throw 'The requested WFP audit policy did not take effect.'
    }
}

# 5156 means WFP permitted a connection. Confirm job execution independently.
# EventData.ProcessID identifies the application. System.Execution.ProcessID
# identifies the event provider and must never be used for job correlation.
# https://learn.microsoft.com/previous-versions/windows/it-pro/windows-10/security/threat-protection/auditing/event-5156
function Get-ClientNetworkEvidence($Config) {
    foreach ($number in $Config.processId,$Config.startUnix,$Config.endUnix) {
        if (($number -isnot [int] -and $number -isnot [long]) -or $number -lt 1) {
            throw 'Expected a positive submitter PID and UTC time window.'
        }
    }
    $start = [long]$Config.startUnix
    $end = [long]$Config.endUnix
    if ($end -lt $start -or $end - $start -gt 3600 -or $Config.processId -gt [int]::MaxValue) {
        throw 'Invalid submitter PID or audit time window.'
    }
    # The submitter returns integral Unix seconds. Include all of the final second.
    $filter = @{
        LogName='Security'; ProviderName='Microsoft-Windows-Security-Auditing'; Id=5156
        StartTime=[DateTimeOffset]::FromUnixTimeSeconds($start).UtcDateTime
        EndTime=[DateTimeOffset]::FromUnixTimeSeconds($end + 1).UtcDateTime
    }
    $ports = '443','5800','5801','5802','5969','5999'
    foreach ($event in Get-WinEvent -FilterHashtable $filter -ErrorAction Stop) {
        if ($event.LogName -ne 'Security' -or $event.ProviderName -ne $filter.ProviderName -or
            $event.Id -ne 5156 -or $event.MachineName -notin 'CL01','CL01.hpc.test' -or $event.RecordId -lt 1) {
            continue
        }
        $time = ([DateTimeOffset]$event.TimeCreated).ToUnixTimeSeconds()
        if ($time -lt $start -or $time -gt $end) { continue }
        $data = @{}
        foreach ($field in ([xml]$event.ToXml()).Event.EventData.Data) {
            $data.Add($field.GetAttribute('Name'), $field.InnerText)
        }
        if ($data.ProcessID -notmatch '\A(?:[0-9]{1,10}|0x[0-9a-f]{1,8})\z' -or
            [long]$data.ProcessID -ne $Config.processId -or
            $data.Application -notmatch '\A(?:\\device\\harddiskvolume[0-9]+|C:)\\windows\\system32\\windowspowershell\\v1\.0\\powershell\.exe\z' -or
            $data.Direction -cne '%%14593' -or $data.Protocol -cne '6' -or
            $data.SourceAddress -cne '10.77.0.20' -or $data.DestAddress -cne '10.77.0.10' -or
            $data.DestPort -cnotin $ports) { continue }
        return [pscustomobject]@{
            ready=$true; source=$data.SourceAddress; destination=$data.DestAddress; port=[int]$data.DestPort
            processId=[int]$Config.processId; startUnix=$start; endUnix=$end
            eventUnix=$time; recordId=[long]$event.RecordId
        }
    }
    throw 'Missing Security 5156 from the submitting PowerShell process to HN01.'
}

function Invoke-ClientNetwork($Config) {
    Assert-ClientNetworkSystem
    if ($env:COMPUTERNAME -ne 'CL01' -or $Config.node -cne 'CL01' -or
        $Config.private_ips.CL01 -cne '10.77.0.20' -or $Config.private_ips.HN01 -cne '10.77.0.10' -or
        $Config.action -cnotin 'ClientCapture','ClientNetwork','ClientCaptureEnd') {
        throw 'Invalid client network request.'
    }
    $path = Join-Path (Get-GuestWorkPath) 'client-wfp-success.flag'
    $saved = Test-Path -LiteralPath $path
    if ($saved) {
        $item = Get-Item -LiteralPath $path -Force
        if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $item.Length -ne 1) {
            throw 'Unsafe WFP restore marker.'
        }
        $original = [IO.File]::ReadAllText($path)
        if ($original -cnotin '0','1') { throw 'Invalid WFP restore marker.' }
    }
    switch ($Config.action) {
        'ClientCapture' {
            if (!$saved) {
                # Atomic create without replacement. A retry must retain the first baseline.
                $original = [int](Invoke-ClientAuditPolicy get)
                $tmp = "$path.$([guid]::NewGuid().ToString('N'))"
                try {
                    [IO.File]::WriteAllText($tmp,[string]$original)
                    [IO.File]::Move($tmp,$path)
                } finally {
                    if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) }
                }
            }
            Set-ClientAuditSuccess $true
        }
        'ClientNetwork' {
            if (!$saved) { throw 'No active client audit capture.' }
            return Get-ClientNetworkEvidence $Config
        }
        'ClientCaptureEnd' {
            if ($saved) {
                Set-ClientAuditSuccess ($original -ceq '1')
                [IO.File]::Delete($path)
            }
        }
    }
    [pscustomobject]@{ready=$true}
}
