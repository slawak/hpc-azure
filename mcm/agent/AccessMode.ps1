# The same mode, deadline and group tags are checked by the operator and the agent.
# Existing timed journals and handoffs predate the manualCleanup field.
function Get-McmLeaseLimit($Model) {
    if (!$Model.Contains('run10')) { return 36000 }
    if ($Model.run10 -isnot [bool] -or !$Model.run10 -or $Model['manualCleanup'] -or
        $Model['mediaUntil'] -ne ([long]$Model.expiresUnix - 38*3600) -or
        [decimal]$Model['estimatedHourlyUsd'] -lt 0.01d -or [decimal]$Model['estimatedHourlyUsd'] -gt 50d -or
        [decimal]$Model['remainingUsd'] -lt [math]::Ceiling(48.5d * [decimal]$Model['estimatedHourlyUsd'] * 110d)/100d -or
        [decimal]$Model['remainingUsd'] -gt 10000d) { throw 'Invalid Run 10 time or cost approval.' }
    return 172800
}

function Get-McmMediaDeadline($Model) {
    if ($Model['run10']) {
        $null = Get-McmLeaseLimit $Model
        return [long]$Model.mediaUntil
    }
    if ($Model.Contains('accessEpoch')) { return [long]$Model.accessEpoch }
    return [long]$Model.expiresUtc
}

function Get-McmAccessDeadline($Model) {
    $null = Get-McmLeaseLimit $Model
    if ($Model.Contains('manualCleanup') -and $Model.manualCleanup -isnot [bool]) {
        throw 'Invalid cleanup mode.'
    }
    if ($Model['manualCleanup']) {
        if ($null -ne $Model.timerGrant) { throw 'Manual cleanup cannot have a timer assignment.' }
        return [long]$Model.expiresUnix
    }
    Assert-AccessGuid $Model.timerGrant
    return [long]$Model.expiresUnix - 900
}

function Test-McmGroupMode($Model,$Tags) {
    if ($Model['run10']) {
        if ($Tags['hpcRun'] -cne '10' -or
            $Tags['hpcHourlyUsd'] -cne ([decimal]$Model.estimatedHourlyUsd).ToString('G29',[cultureinfo]::InvariantCulture) -or
            $Tags['hpcRemainingUsd'] -cne ([decimal]$Model.remainingUsd).ToString('G29',[cultureinfo]::InvariantCulture)) {
            return $false
        }
    } elseif ($Tags.Contains('hpcRun')) { return $false }
    if ($Model['manualCleanup']) {
        return $Tags['hpcCleanup'] -ceq 'Manual' -and !$Tags.Contains('hpcGrant')
    }
    return !$Tags.Contains('hpcCleanup') -and $Tags['hpcGrant'] -ceq $Model.timerGrant
}
