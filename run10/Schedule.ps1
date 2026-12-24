# PowerShell 5.1 and 7. The plan number is the only selectable operation.
function Get-Run10Schedule {
    $rows = @(
        'B Install  A - SelfSigned   6'
        'B Stage    B - EnterpriseCA 2'
        'B Rotate   B A -            3'
        'B Rollback A B -            3'
        'B Rotate   B A -            3'
        'C Stage    C - ExternalPfx  2'
        'C Rotate   C B -            3'
        'C Validate C - -            2'
        'D Stage    D - ExternalCSR  2'
        'D Rotate   D C -            3'
        'D Stage    E - ExistingStore 2'
        'D Rotate   E D -            3'
        'D Retire   E A -            2'
    )
    $i=0
    foreach ($row in $rows) {
        $phase,$mode,$target,$prior,$source,$hours=$row -split '\s+'
        [pscustomobject]@{
            Number=(++$i); Phase="10$phase"; Mode=$mode; Target=$target
            Previous=$(if ($prior -ne '-') { $prior })
            Source=$(if ($source -ne '-') { $source })
            Hours=[int]$hours
        }
    }
}

function Get-Run10Trials {
    # Never damage the active certificate to test rejection. Use the isolated
    # fixture set first, then recoverable clones. Timer expiry is a separate drill.
    [ordered]@{
        BadPfx='ImportRejected'; WrongSan='BindingRejected'; Revoked='ChainRejected'
        NoKey='SwitchBlocked'; Tampered='PackageRejected'; Unauthorized='DeniedNoJob'
        Controller='SingleAssignment'; SlowClient='VerifiedSameAssignment'
        Rotation='RecoveredConsistent'; DamagedSetup='RestoredVerified'
        HeadDown='HeadRecovered'; SqlDown='SqlRecovered'; AgentDown='IndependentDeletion'
    }
}
