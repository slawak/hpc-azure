# Tests the real ARM client against a local HTTP stub. Does not read Azure CLI state.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$WarningPreference = 'Stop'
. "$PSScriptRoot/../src/Azure.ps1"
function Expect-Failure([scriptblock]$Block, [string]$Pattern) {
    try { & $Block } catch {
        if ($_.Exception.Message.Contains($sentinel) -or $_.Exception.Message -notlike $Pattern) { throw }
        return
    }
    throw "Expected $Pattern"
}
$dir = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$null = New-Item -ItemType Directory $dir
$sentinel = [guid]::NewGuid().ToString()
$ctx = @{
    Directory=$dir; Lab=@{subscription_id=[guid]::NewGuid().ToString();resource_group='rg-lab';location='westeurope'
        vm_names=@{HN01='lab-hn01';DC01='lab-dc01'};admin_user='labuser'}
    Credentials=@{setup_password=$sentinel}
}
$cfg = @{action='Health';node='HN01'}
$sim = @{calls=0;mode='ok';deleted=0}
function Get-OperatorToken { return $sentinel }
function Start-Sleep { param($Seconds) }
function Invoke-WebRequest {
    # Named arguments are splatted, no network request will be sent.
    param($Method,$Uri,$MaximumRedirection,$TimeoutSec,$ErrorAction,$SkipHttpErrorCheck,$Verbose,$Debug,$Headers,$ContentType,$Body)
    $sim.calls++
    if ($Headers.Authorization -ne "Bearer $sentinel" -or $MaximumRedirection -ne 0) { throw 'Authentication' }
    $res = @{StatusCode=200; Content=''; Headers=@{'x-ms-correlation-request-id'='test'}}
    if ($sim.calls -eq 1) { $res.StatusCode=429; return $res }
    if ($sim.mode -eq 'denied') { $res.StatusCode=403; $res.Content=$sentinel; return $res }
    if ($Method -eq 'PUT') {
        if ($sim.mode -eq 'lost') { throw $sentinel }
        $prop = ([Text.Encoding]::UTF8.GetString($Body) | ConvertFrom-Json).properties
        if ($sim.mode -in 'system','publication') {
            if ($prop.PSObject.Properties['protectedParameters'] -or $prop.PSObject.Properties['runAsUser'] -or $prop.PSObject.Properties['runAsPassword']) { throw 'User leaked to DC' }
        } elseif (!$prop.asyncExecution -or $prop.runAsUser -ne 'HPCLAB\hpcsetup' -or
            $prop.runAsPassword -ne $sentinel -or $prop.source.script.Contains($sentinel)) {
            throw 'Invalid Run Command request.'
        }
        $sim.poll=0
        $res.StatusCode=202
    } elseif ($Method -eq 'DELETE') {
        $sim.deleted++
        $res.StatusCode=204
    } elseif (!$Uri.EndsWith('&$expand=instanceView') -or (!$sim.poll -and $sim.mode -eq 'missing')) {
        $res.StatusCode=404
        $sim.poll++
    } else {
        $sim.poll++
        $props = @{provisioningState='Succeeded'}
        $payload = @{node='HN01';action='Health';data=@{ok=$true}}
        if ($sim.mode -eq 'system') { $payload.node=$sim.node; $payload.action=$sim.action }
        if ($sim.mode -eq 'wrong') { $payload.node='CN01' }
        if ($sim.mode -eq 'wrapped') { $payload.data.extra='a'*940 }
        $digest = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($payload | ConvertTo-Json)))
        $view = @{executionState='Succeeded';exitCode=0;output="LAB_RESULT:$digest"}
        if ($sim.mode -eq 'wrapped') {
            $view.output=$view.output.Insert(1024,"`n").Insert(256,"`r`n")
        }
        if ($sim.mode -eq 'bad') { $view.output='no output' }
        if ($sim.mode -eq 'exit') { $view.exitCode=1; $view.output=$sentinel }
        if ($sim.mode -eq 'readiness') {
            $view.executionState='Failed'
            $view.output="LAB_ERROR:ClientCheck line=1 type=TestException hresult=-3 readiness=seclogon`n$sentinel"
        }
        if ($sim.mode -eq 'failure') {
            $view.executionState='Failed'
            $view.output="LAB_ERROR:Health line=1 type=TestException hresult=-3`n$sentinel"
        }
        if ($sim.mode -eq 'publication') {
            $view.executionState='Failed'
            $view.output="LAB_ERROR:CaInstall line=52 type=RuntimeException hresult=-3 publication=setup.4`n$sentinel"
        }
        if ($sim.mode -eq 'timeout') { $view.executionState='TimedOut' }
        if ($sim.poll -eq 2) { $view.executionState='Pending' }
        if ($sim.poll -eq 3) { $view.executionState='Running' }
        if ($sim.poll -gt 1) { $props.instanceView=$view }
        $res.Content = @{properties=$props} | ConvertTo-Json -Depth 6
    }
    return $res
}
try {
    Expect-Failure { Invoke-LabArm GET https://example.invalid/x a } '*Unexpected ARM*'
    Expect-Failure { Invoke-GuestCommand $ctx DC01 @{action='Setup';node='DC01'} } '*Wrong VM*'
    Expect-Failure { Invoke-GuestCommand $ctx HN01 @{action='Promote';node='HN01'} } '*Wrong VM*'
    $sim.mode='system'
    foreach ($action in 'DirectoryCheck','CaInstall','CaCheck','CaCrl','CaIssue','CaRevoke','TrustCa','CheckIssued','CheckRevoked') {
        $sim.action = $action
        $member = $action -in 'TrustCa','CheckIssued','CheckRevoked'
        $sim.node = if ($member) { 'HN01' } else { 'DC01' }
        $wrong = if ($member) { 'DC01' } else { 'HN01' }
        Expect-Failure { Invoke-GuestCommand $ctx $wrong @{action=$action;node=$wrong} } '*Wrong VM*'
        $null = Invoke-GuestCommand $ctx $sim.node @{action=$action;node=$sim.node}
    }
    # A pending client join may never block DC-only revocation. No other parallel commands.
    $pending = Join-Path $dir pending.json
    $sim.node = 'DC01'; $sim.action = 'ClientSeal'
    $seal = @{action='ClientSeal';node='DC01'}
    $props = @{asyncExecution=$true;source=@{script='test'}}
    foreach ($node in 'CL01','DC01') {
        @{node=$node;action='ClientJoin'} | ConvertTo-Json | Set-Content -LiteralPath $pending
        Expect-Failure { Invoke-LabRunCommand $ctx DC01 @{action='ClientDisable'} $props } '*Unresolved*'
        if ($node -eq 'CL01') {
            $null = Invoke-LabRunCommand $ctx DC01 $seal $props
            if ((Get-Content $pending -Raw | ConvertFrom-Json).node -ne 'CL01' -or
                (Test-Path "$dir/pending-seal.json")) { throw 'Lost original client receipt.' }
        } else { Expect-Failure { Invoke-LabRunCommand $ctx DC01 $seal $props } '*Unresolved*' }
        Remove-Item -LiteralPath $pending
    }
    Expect-Failure { Invoke-GuestCommand $ctx DC01 @{action='CaIssue';node='DC01'} @{pfx=$sentinel} } '*public data*'
    foreach ($mode in 'ok','missing','wrapped') {
        $sim.mode=$mode
        $data = Invoke-GuestCommand $ctx HN01 $cfg
        if (!$data.ok -or $sim.poll -lt 4) { throw 'Incomplete poll.' }
    }
    foreach ($mode in 'wrong','bad','exit','failure','readiness') {
        $sim.mode=$mode
        $pattern = switch ($mode) {
            'wrong' {'*mismatch*'}
            'bad' {'*Missing or truncated*'}
            'exit' {'*failed*'}
            'failure' {'*hresult=-3*'}
            'readiness' {'*readiness=seclogon*'}
        }
        Expect-Failure { Invoke-GuestCommand $ctx HN01 $cfg } $pattern
    }
    $sim.mode='publication'
    Expect-Failure { Invoke-GuestCommand $ctx DC01 @{action='CaInstall';node='DC01'} } '*publication=setup.4*'
    $ctx.Lab.vm_names.CA01='lab-ca01'
    Expect-Failure { Invoke-GuestCommand $ctx DC01 @{action='CaInstall';node='DC01'} } '*Wrong VM*'
    Expect-Failure { Invoke-GuestCommand $ctx CA01 @{action='Directory';node='CA01'} } '*Wrong VM*'
    Expect-Failure { Invoke-GuestCommand $ctx CA01 @{action='Stage';node='CA01'} } '*Wrong VM*'
    $ctx.PreparingCa=$true
    Expect-Failure { Invoke-GuestCommand $ctx HN01 @{action='TrustCa'} } '*parallel CA preparation*'
    Expect-Failure { Invoke-GuestCommand $ctx DC01 @{action='Seal'} } '*parallel CA preparation*'
    Expect-Failure { Invoke-GuestCommand $ctx CA01 @{action='CaRevoke'} } '*parallel CA preparation*'
    $ctx.Remove('PreparingCa')
    if ($sim.deleted -ne 19) { throw 'Missing ARM cleanup.' }
    $before=$sim.calls
    Expect-Failure { Invoke-LabArm GET https://management.azure.com/subscriptions/a/test a -DeadlineUtc 1 } '*deadline*'
    if ($before -ne $sim.calls) { throw 'Expired work issued an ARM command.' }
    $sim.mode='system'; $sim.node='DC01'; $sim.action='Seal'
    $ctx.Run10Deadline=[datetimeoffset]::UtcNow.AddHours(40).ToUnixTimeSeconds()
    $pending=Join-Path $dir 'pending.json'
    $emergency=@{action='Seal';node='DC01';Emergency=$true}
    foreach ($node in 'CM01','SQL01','OPS01','CL01','DC01','CA01') {
        @{node=$node;action='DomainJoin'} | ConvertTo-Json | Set-Content -LiteralPath $pending
        Expect-Failure { Invoke-LabRunCommand $ctx DC01 @{action='Seal'} $props } '*Unresolved*'
        if ($node -in 'DC01','CA01') {
            Expect-Failure { Invoke-LabRunCommand $ctx DC01 $emergency $props } '*Unresolved*'
        } else {
            $null=Invoke-LabRunCommand $ctx DC01 $emergency $props
            if ((Get-Content $pending -Raw | ConvertFrom-Json).node -ne $node -or
                (Test-Path "$dir/pending-seal.json")) { throw 'Lost original join evidence.' }
        }
        Remove-Item -LiteralPath $pending
    }
    $ctx.Remove('Run10Deadline')
    foreach ($mode in 'denied','lost','timeout') {
        $sim.mode=$mode
        $pattern = switch ($mode) {
            'denied' {'*HTTP 403*'}
            'lost' {'*transport failure*'}
            'timeout' {'*failed*'}
        }
        Expect-Failure { Invoke-GuestCommand $ctx HN01 $cfg } $pattern
        $before = $sim.calls
        Expect-Failure { Invoke-GuestCommand $ctx HN01 $cfg } '*Unresolved*'
        $pending = Join-Path $dir 'pending.json'
        if ((Get-Content -Raw $pending).Contains($sentinel) -or $before -ne $sim.calls) { throw 'Unsafe resume.' }
        Remove-Item -LiteralPath $pending
    }
    Write-Host 'PASS ARM polling, cleanup, response binding, throttling, redaction and pending guard'
} finally { Remove-Item -LiteralPath $dir -Recurse -Force }
