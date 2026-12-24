# A single plan compiler for the issuing station and the independent dispatch check.
function New-HpcPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Cluster, [Parameter(Mandatory)]$Release,
        [Parameter(Mandatory)][ValidateSet('Install','Stage','Rotate','Rollback','Validate','Retire')][string]$Mode,
        [Parameter(Mandatory)]$Generation, $Previous,
        [ValidateRange(1,24)][int]$Hours=8
    )
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    Assert-HpcProfile $Cluster
    if ($Release.Cluster -ne $Cluster.Name -or $Release.Build -ne '6.3.8364.0' -or
        $Release.Id -cnotmatch '\A[a-f0-9]{32}\z') { throw 'Wrong HPC release.' }
    foreach ($kind in 'Setup','Management','Operations') {
        if ($Release.$kind.Revision -cnotmatch '\A[a-f0-9]{64}\z') { throw 'Bad release revision.' }
    }
    $new = Get-HpcPublicGeneration $Cluster $Generation
    $old = $null
    if ($Mode -in 'Rotate','Rollback','Retire') {
        $old = Get-HpcPublicGeneration $Cluster $Previous
        if ($new.Id -eq $old.Id -or $new.LeafSha256 -eq $old.LeafSha256 -or $new.Thumbprint -eq $old.Thumbprint) {
            throw 'Two distinct generations required.'
        }
        if ($Mode -eq 'Retire' -and $old.Source -notin 'SelfSigned','EnterpriseCA') {
            throw 'External certificates must be retired by their owner.'
        }
    } elseif ($Previous) { throw 'Unexpected previous generation.' }
    $head = $Cluster.Head
    $nodes = @($head) + $Cluster.Computes
    # A separate sequence per device is deliberate. No implicit success of a collection.
    function Add-Action($Action,$Targets,$Active,$Prior=$null) {
        $kind = if ($Action -eq 'Setup') { 'Setup' } else { 'Operations' }
        foreach ($node in $Targets) {
            [pscustomobject]@{
                Id=[guid]::NewGuid().ToString('N'); Node=$node; Head=$head
                Computes=$Cluster.Computes; JobUser=$Cluster.JobUser; Action=$Action
                Generation=$Active; Previous=$Prior; Reboot=$Action -in 'Setup','Switch'
                Kind=$kind; Revision=$Release.$kind.Revision
            }
        }
    }
    $steps = @(
        if ($Mode -in 'Install','Stage') {
            Add-Action Stage $nodes $new
        }
        if ($Mode -eq 'Install') {
            Add-Action Setup $head $new
            Add-Action Configure $head $new
            Add-Action Setup $Cluster.Computes $new
        }
        if ($Mode -in 'Rotate','Rollback') {
            Add-Action Check $nodes $old
            Add-Action Test $nodes $new
            Add-Action Drain $head $old
            Add-Action Switch ($Cluster.Computes + @($head)) $new $old
        }
        if ($Mode -eq 'Retire') {
            Add-Action Check $nodes $new
            Add-Action Retire ($Cluster.Computes + @($head)) $new $old
        }
        if ($Mode -ne 'Stage') {
            Add-Action Check $nodes $new
            Add-Action SqlMachine $head $new
            if ($Mode -eq 'Install') { Add-Action Join $head $new }
            if ($Mode -in 'Rotate','Rollback') { Add-Action Resume $head $new }
            foreach ($job in 'Job','Automatic','Multi','Sweep') { Add-Action $job $head $new }
        }
    )
    $now = [DateTimeOffset]::UtcNow
    [pscustomobject]@{
        Id=[guid]::NewGuid().ToString('N'); Cluster=$Cluster.Name; ReleaseId=$Release.Id
        Issued=$now.ToUnixTimeSeconds(); Expires=$now.AddHours($Hours).ToUnixTimeSeconds()
        Generation=$new; Previous=$old; Mode=$Mode; Steps=$steps
    }
}

