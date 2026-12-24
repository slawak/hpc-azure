# Mock Windows boundaries only. The guard, CSV parsing, marker lifetime, XML
# parsing and connection correlation run unchanged on Linux and Windows.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../src/guest/ClientNetwork.ps1"

function Require($Condition,$Label) { if (!$Condition) { throw "Failed: $Label" } }
function Reject([scriptblock]$Block,$Pattern) {
    try { & $Block } catch { if ($_.Exception.Message -like $Pattern) { return }; throw }
    throw "Expected $Pattern"
}

$root = [IO.Directory]::CreateTempSubdirectory('client-audit-').FullName
$flag = Join-Path $root 'client-wfp-success.flag'
$state = @{
    system=$true; success=$false; failure=$true; settings=@(); ignore=$false
    events=@(); badCsv=$false
}
$config = @{
    node='CL01'; private_ips=@{CL01='10.77.0.20'; HN01='10.77.0.10'}
    processId=123; startUnix=1760000000; endUnix=1760000060
}
function Run($Action) {
    $config.action = $Action
    $answer = Invoke-ClientNetwork $config
    Require ($answer.ready -and $answer -isnot [array]) 'exactly one response'
    $answer
}
function Assert-ClientNetworkSystem { if (!$state.system) { throw 'SYSTEM required' } }
function Get-GuestWorkPath { $root }
function Invoke-ClientAuditTool([string[]]$Arguments) {
    $guid = '{0CCE9226-69AE-11D9-BED3-505054503030}'
    Require ($Arguments.Count -eq 3 -and $Arguments[1] -eq "/subcategory:$guid") 'exact subcategory'
    if ($Arguments[0] -eq '/get') {
        Require ($Arguments[2] -eq '/r') 'CSV audit report'
        $value = if ($state.success) { if ($state.failure) { 'Success and Failure' } else { 'Success' } }
                 elseif ($state.failure) { 'Failure' } else { 'No Auditing' }
        if ($state.badCsv) { $guid = 'wrong' }
        'Machine Name,Policy Target,Subcategory,Subcategory GUID,Inclusion Setting,Exclusion Setting'
        "CL01,System,Filtering Platform Connection,$guid,$value,"
        return
    }
    Require ($Arguments[0] -eq '/set' -and $Arguments[2] -in '/success:enable','/success:disable') 'success change only'
    Require (Test-Path -LiteralPath $flag) 'restore marker precedes mutation'
    $state.settings += $Arguments[2]
    if (!$state.ignore) { $state.success = $Arguments[2] -eq '/success:enable' }
}
function Get-WinEvent($FilterHashtable,$ErrorAction) {
    Require ($FilterHashtable.Id -eq 5156 -and $FilterHashtable.LogName -eq 'Security' -and
        $FilterHashtable.ProviderName -eq 'Microsoft-Windows-Security-Auditing' -and $ErrorAction -eq 'Stop' -and
        ([datetimeoffset]$FilterHashtable.StartTime).ToUnixTimeSeconds() -eq $config.startUnix -and
        ([datetimeoffset]$FilterHashtable.EndTime).ToUnixTimeSeconds() -eq $config.endUnix + 1) 'bounded event query'
    $state.events
}
function New-TestRecord($Changes=@{}) {
    $record = [pscustomobject]@{
        LogName='Security'; ProviderName='Microsoft-Windows-Security-Auditing'; Id=5156
        MachineName='CL01.hpc.test'; RecordId=4294967300L
        TimeCreated=[datetimeoffset]::FromUnixTimeMilliseconds(1760000060999).UtcDateTime
        fields=@{
            ProcessID='123'; Application='\device\harddiskvolume3\windows\system32\windowspowershell\v1.0\powershell.exe'
            Direction='%%14593'; SourceAddress='10.77.0.20'; DestAddress='10.77.0.10'; DestPort='5802'
            Protocol='6'; SourcePort='49731'; RemoteUserID='must-not-log'
        }
    }
    foreach ($key in $Changes.Keys) {
        if ($record.fields.ContainsKey($key)) { $record.fields[$key] = $Changes[$key] }
        else { $record.$key = $Changes[$key] }
    }
    Add-Member -InputObject $record -MemberType ScriptMethod -Name ToXml -Value {
        $items = foreach ($key in $this.fields.Keys) {
            '<Data Name="{0}">{1}</Data>' -f $key,$this.fields[$key]
        }
        '<Event xmlns="http://schemas.microsoft.com/win/2004/08/events/event"><System><Execution ProcessID="4"/></System><EventData>' +
            ($items -join '') + '</EventData></Event>'
    }
    $record
}

$previous = $env:COMPUTERNAME
try {
    $env:COMPUTERNAME = 'CN01'
    Reject { Run ClientCapture } '*Invalid client network*'
    $env:COMPUTERNAME = 'CL01'
    $state.system = $false
    Reject { Run ClientCapture } '*SYSTEM*'
    $state.system = $true
    $state.badCsv = $true
    Reject { Run ClientCapture } '*Unexpected WFP*'
    $state.badCsv = $false
    Reject { Run ClientNetwork } '*No active*'
    $state.ignore = $true
    Reject { Run ClientCapture } '*did not take effect*'
    Require ([IO.File]::ReadAllText($flag) -eq '0') 'durable policy baseline'
    $state.ignore = $false
    $null = Run ClientCapture
    $null = Run ClientCapture
    Require ($state.success -and $state.failure -and [IO.File]::ReadAllText($flag) -eq '0') 'retry retains original state'

    $state.events = foreach ($bad in @(
        @{TimeCreated=[datetimeoffset]::FromUnixTimeSeconds(1760000061).UtcDateTime}
        @{TimeCreated=[datetimeoffset]::FromUnixTimeSeconds(1759999999).UtcDateTime}
        @{LogName='Application'},@{ProviderName='Other'},@{Id=5157},@{MachineName='CN01'},@{RecordId=0}
        @{ProcessID='124'},@{Application='C:\Temp\powershell.exe'},@{Direction='%%14592'}
        @{SourceAddress='10.77.0.11'},@{DestAddress='10.77.0.11'},@{Protocol='17'},@{DestPort='445'}
    )) { New-TestRecord $bad }
    Reject { Run ClientNetwork } '*Missing Security 5156*'
    $state.events += New-TestRecord
    $evidence = Run ClientNetwork
    Require ($evidence.source -eq '10.77.0.20' -and $evidence.destination -eq '10.77.0.10' -and
        $evidence.port -eq 5802 -and $evidence.processId -eq 123 -and $evidence.eventUnix -eq $config.endUnix -and
        $evidence.recordId -eq 4294967300L -and $evidence.startUnix -eq $config.startUnix -and
        $evidence.endUnix -eq $config.endUnix -and ($evidence | ConvertTo-Json) -notmatch 'must-not-log') 'correlated evidence'
    foreach ($port in '443','5800','5801','5802','5969','5999') {
        $state.events = @(New-TestRecord @{ProcessID='0x7b'; DestPort=$port})
        Require ((Run ClientNetwork).port -eq [int]$port) "scheduler port $port"
    }
    $config.endUnix = $config.startUnix + 3601
    Reject { Run ClientNetwork } '*Invalid submitter*'
    $config.endUnix = $config.startUnix
    $config.processId = 0
    Reject { Run ClientNetwork } '*positive submitter*'

    $state.ignore = $true
    Reject { Run ClientCaptureEnd } '*did not take effect*'
    Require (Test-Path -LiteralPath $flag) 'restore marker survives failed verification'
    $state.ignore = $false
    $null = Run ClientCaptureEnd
    $null = Run ClientCaptureEnd
    Require (!$state.success -and $state.failure -and !(Test-Path -LiteralPath $flag)) 'restore and idempotent retry'

    $state.success = $true
    $state.failure = $false
    $state.settings = @()
    $null = Run ClientCapture
    $null = Run ClientCaptureEnd
    Require ($state.success -and !$state.failure -and !$state.settings.Count) 'keep existing success auditing'
    [IO.File]::WriteAllText($flag,'?')
    Reject { Run ClientCaptureEnd } '*Invalid WFP restore*'
} finally {
    $env:COMPUTERNAME = $previous
    [IO.Directory]::Delete($root,$true)
}
Write-Host 'PASS CL01 WFP audit restoration and Security 5156 process, time, direction, TCP and endpoint checks.'
