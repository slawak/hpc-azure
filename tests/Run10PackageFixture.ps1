# Synthetic values only. Keep the same schema and ordering as OPS01.
function New-TestRun10PackageReply($Run,$Action) {
    . "$PSScriptRoot/../sccm/ConfigMgr/LifecycleEvidence.ps1"
    $phase=1+@('Update','Uninstall','Restore','VerifyRestore').IndexOf($Action)
    $kinds=@{Client='1';Management='2';Operations='3';Setup='4'}
    $i=0
    $rows=@(foreach ($target in Get-HpcLifecycleTargets $Action) {
        $k=$kinds[$target.Kind]
        $i++
        [pscustomobject]@{
            Node=$target.Node;Kind=$target.Kind;Action=$Action;Sequence="H08$($phase)000$i";Deployment="H08$($phase)100$i"
            Revision=$k*64;PackageId="H083300$k";SourceVersion=2
        }
    })
    $checks=@('a'*64)
    if ($Action -ceq 'Restore') { foreach ($value in 'b','c','d','e') { $checks+=$value*64 } }
    $jobs=@()
    if ($phase -in 1,4) { $jobs=@((100+$phase),(200+$phase)) }
    $evidence=Get-HpcLifecycleEvidence $Run $Action $rows $checks $jobs
    @{ready=$true;Action=$Action;RunId=$Run;Digest=Get-HpcLifecycleDigest $evidence;Packages=4;Complete=$true
        Assignments=8;Revision=2;Build='6.3.8364.0';Details=$rows;Checks=$checks;Jobs=$jobs}
}
