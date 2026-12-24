#requires -Version 7.4
# Dot-source on the issuing station. Only NEW, independently approved plans.
. "$PSScriptRoot/../Common.ps1"
. "$PSScriptRoot/../Operations/Envelope.ps1"

. "$PSScriptRoot/../ConfigMgr/Plan.ps1"

function New-HpcOrders {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Cluster, [Parameter(Mandatory)]$Release,
        [Parameter(Mandatory)][ValidateSet('Install','Stage','Rotate','Rollback','Validate','Retire')][string]$Mode,
        [Parameter(Mandatory)]$Generation, $Previous,
        [Parameter(Mandatory)][string]$Directory, [Parameter(Mandatory)][string]$RecipientDirectory,
        [Parameter(Mandatory)][Security.Cryptography.X509Certificates.X509Certificate2]$Signer,
        [pscredential]$SetupCredential,[pscredential]$JobCredential,
        [ValidateRange(1,24)][int]$Hours=8
    )
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    if (![IO.Path]::IsPathRooted($Directory) -or $Directory -match '^[\\/]{2}' -or
        ([IO.File]::GetAttributes($Directory) -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Use an existing, protected local plan directory.'
    }
    $plan = New-HpcPlan $Cluster $Release $Mode $Generation $Previous -Hours $Hours
    if ((Get-HpcEnvelopeSha256 $Signer) -ine $Cluster.OrderSignerSha256) { throw 'Wrong order signer.' }
    if ($Mode -ne 'Stage' -and (!$SetupCredential -or !$JobCredential -or
        $SetupCredential.UserName -ine $Cluster.SetupUser -or $JobCredential.UserName -ine $Cluster.JobUser -or
        !$SetupCredential.Password.Length -or !$JobCredential.Password.Length)) { throw 'Missing or wrong credentials.' }
    $keys = @{}
    # Contains only references, no CMS blobs or secrets. Publish the plan last.
    $path = [IO.Path]::Combine($Directory,"$($plan.Id).json")
    try {
        foreach ($node in @($Cluster.Head) + $Cluster.Computes) {
            $keys[$node] = Get-HpcTransportCertificate -Path ([IO.Path]::Combine($RecipientDirectory,"$node.cer")) -Sha256 $Cluster.Recipients.$node
        }
        foreach ($step in $plan.Steps) {
            $order = [ordered]@{
                Id=$step.Id; Node=$step.Node; Cluster=$Cluster.Name; Revision=$step.Revision
                Action=$step.Action; Generation=$step.Generation; Previous=$step.Previous
                Issued=$plan.Issued; Expires=$plan.Expires; Pfx=''; PfxPassword=''; SetupPassword=''; JobPassword=''
            }
            if ($step.Action -eq 'Stage' -and $Generation.Source -ne 'ExistingStore') {
                if (!$Generation.PSObject.Properties['Pfx'] -or !$Generation.PSObject.Properties['Password'] -or
                    !$Generation.Pfx -or !$Generation.Password -or !$Generation.Password.Length) { throw 'A new stage needs a private transport payload.' }
                $order.Pfx = [Convert]::ToBase64String($Generation.Pfx)
                $order.PfxPassword = [Net.NetworkCredential]::new('pfx',$Generation.Password).Password
            }
            if ($step.Action -notin 'Stage','Test','SqlMachine') {
                $order.SetupPassword = $SetupCredential.GetNetworkCredential().Password
            }
            if ($step.Action -in 'Job','Automatic','Multi','Sweep') {
                $order.JobPassword = $JobCredential.GetNetworkCredential().Password
            }
            $envelope = Protect-HpcOrder -Order $order -Recipient $keys[$step.Node] -Signer $Signer
            $order = $null
            # Withhold future commands from the mailbox operator until the
            # controller has accepted the preceding step in the approved plan.
            $dest = [IO.Path]::Combine($Directory,"$($step.Id).cms")
            $bytes = [Text.Encoding]::ASCII.GetBytes($envelope)
            $file = [IO.File]::Open($dest,'CreateNew','Write','None')
            try { $file.Write($bytes,0,$bytes.Length); $file.Flush($true) } finally { $file.Dispose() }
            $step | Add-Member NoteProperty OrderSha256 (Get-HpcDigest $dest)
        }
        Write-HpcOnce $path $plan
        [pscustomobject]@{PlanPath=$path;PlanSha256=Get-HpcDigest $path;Mode=$Mode;Steps=$plan.Steps.Count}
    } finally {
        $order=$null
        foreach ($key in $keys.Values) { $key.Dispose() }
    }
}
