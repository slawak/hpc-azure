# The same mode, deadline and group tags are checked by the operator and the agent.
# Existing timed journals and handoffs predate the manualCleanup field.
function Get-McmAccessDeadline($Model) {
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
    if ($Model['manualCleanup']) {
        return $Tags['hpcCleanup'] -ceq 'Manual' -and !$Tags.Contains('hpcGrant')
    }
    return !$Tags.Contains('hpcCleanup') -and $Tags['hpcGrant'] -ceq $Model.timerGrant
}
