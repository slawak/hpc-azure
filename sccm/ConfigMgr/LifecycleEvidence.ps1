# Portable, dependency-free evidence checks for the station and the independent observer.
function Get-HpcLifecycleTargets([ValidateSet('Update','Uninstall','Restore','VerifyRestore')]$Action) {
    $rows='Management OPS01','Operations HN01','Operations CN01','Operations CN02',
          'Setup HN01','Setup CN01','Setup CN02','Client CL01'
    if ($Action -ceq 'Uninstall') { [array]::Reverse($rows) }
    foreach ($row in $rows) {
        $kind,$node=$row.Split(' ')
        [pscustomobject]@{Kind=$kind;Node=$node}
    }
}

function Get-HpcLifecycleEvidence($RunId,$Action,$Details,$Checks,$Jobs) {
    $targets=@(Get-HpcLifecycleTargets $Action)
    $proofCount=if ($Action -ceq 'Restore') { 5 } else { 1 }
    $jobCount=if ($Action -cin 'Update','VerifyRestore') { 2 } else { 0 }
    if ($RunId -isnot [string] -or $RunId -cnotmatch '^[a-f0-9]{32}\z' -or
        $Details -isnot [array] -or $Details.Count -ne 8 -or
        $Checks -isnot [array] -or $Checks.Count -ne $proofCount -or
        $Jobs -isnot [array] -or $Jobs.Count -ne $jobCount) { throw 'Missing lifecycle evidence.' }
    $ids=@{}
    foreach ($hash in $Checks) {
        if ($hash -isnot [string] -or $hash -cnotmatch '^[a-f0-9]{64}\z' -or $ids[$hash]) { throw 'Invalid order proof.' }
        $ids[$hash]=$true
    }
    foreach ($id in $Jobs) {
        if (($id -isnot [int] -and $id -isnot [long]) -or $id -lt 1 -or $id -gt [int]::MaxValue -or $ids[[string]$id]) {
            throw 'Invalid package verification job.'
        }
        $ids[[string]$id]=$true
    }
    $packages=@{}
    $rows=@(for ($i=0;$i -lt 8;$i++) {
        $row=$Details[$i]
        $kind=$targets[$i].Kind
        foreach ($field in 'Node','Kind','Action','Sequence','Deployment','Revision','PackageId') {
            if ($row.$field -isnot [string]) { throw 'Non-string lifecycle field.' }
        }
        if ($row.Node -cne $targets[$i].Node -or $row.Kind -cne $kind -or $row.Action -cne $Action -or
            $row.Revision -cnotmatch '^[a-f0-9]{64}\z' -or $row.PackageId -cnotmatch '^H08[A-Z0-9]{5}\z' -or
            ($row.SourceVersion -isnot [int] -and $row.SourceVersion -isnot [long]) -or
            $row.SourceVersion -lt 2 -or $row.SourceVersion -gt [int]::MaxValue) { throw 'Wrong package binding.' }
        foreach ($field in 'Sequence','Deployment') {
            $key="$field-$($row.$field)"
            if ($row.$field -cnotmatch '^H08[A-Z0-9]{5}\z' -or $ids[$key]) { throw 'Invalid or duplicate assignment.' }
            $ids[$key]=$true
        }
        $binding=$row.PackageId+$row.Revision+$row.SourceVersion
        if ($packages[$kind] -and $packages[$kind] -cne $binding) { throw 'Revision drift between devices.' }
        $packages[$kind]=$binding
        [ordered]@{Node=$row.Node;Kind=$kind;Action=$Action;Sequence=$row.Sequence;Deployment=$row.Deployment
            Revision=$row.Revision;PackageId=$row.PackageId;SourceVersion=$row.SourceVersion}
    })
    if (@($rows.PackageId | Sort-Object -Unique).Count -ne 4 -or @($rows.Revision | Sort-Object -Unique).Count -ne 4) {
        throw 'Four different packages required.'
    }
    [ordered]@{RunId=$RunId;Action=$Action;Results=$rows;Checks=$Checks;Jobs=$Jobs}
}

function Get-HpcLifecycleDigest($Evidence) {
    $sha=[Security.Cryptography.SHA256]::Create()
    try {
        $bytes=[Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $Evidence -Compress -Depth 20))
        [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','').ToLowerInvariant()
    } finally { $sha.Dispose() }
}

function Assert-HpcLifecycleReply($Result) {
    $data=Get-HpcLifecycleEvidence $Result.RunId $Result.Action $Result.Details $Result.Checks $Result.Jobs
    if ((Get-HpcLifecycleDigest $data) -cne $Result.Digest) { throw 'Package journal differs from the exported proof.' }
}
