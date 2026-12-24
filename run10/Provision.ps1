# Plain Windows PowerShell guest functions and the bounded WSL provisioning sequence.
function Install-Run10Probes($Request) {
    if ($Request.Node -cnotin 'HN01','CL01' -or $Request.Identity -cne 'SYSTEM') { throw 'Wrong task owner.' }
    $values=Read-GuestEnvelope $Request.Payload.Envelope $Request.Payload.Recipient
    try {
        if ($values.RunId -cne $Request.RunId -or $values.Node -cne $Request.Node -or
            $values.Approval -cnotmatch '^[a-f0-9]{64}\z') { throw 'Unbound probe request.' }
        $options=@{RunId=$Request.RunId; SourceRoot='\\CM01.hpc.test\HpcPackages$'; ClientApprovalSha256=$values.Approval}
        if ($Request.Node -ceq 'CL01') {
            $options.SubmitCredential=[pscredential]::new('HPCLAB\hpcsubmit',$values.submit_password)
            $options.DeniedCredential=[pscredential]::new('HPCLAB\hpcdenied',$values.deny_password)
        } else {
            $options.VerifyCredential=[pscredential]::new('HPCLAB\hpcsetup',$values.setup_password)
        }
        & 'C:\Program Files\Hpc08Agent\run10\PrepareClient.ps1' @options
    } finally {
        foreach ($field in $values.PSObject.Properties) {
            if ($field.Value -is [securestring]) { $field.Value.Dispose() }
        }
    }
}

function Set-Run10ShareState($Context,[ValidateSet('Open','Seal','Exchange')]$Mode,[string]$ClusterSha256) {
    $reply=Invoke-McmRemote $Context CM01 Run10Shares @{Action=$Mode;ClusterSha256=$ClusterSha256}
    Assert-McmOk $reply
    if ($reply.RunId -cne $Context.Manifest.runId -or $reply.Mode -cne $Mode -or
        $reply.SourceRoot -ine '\\CM01.hpc.test\HpcPackages$') { throw 'Unexpected CM01 share receipt.' }
}

function Initialize-Run10Workstations($Context) {
    Set-Run10ShareState $Context Open
    try {
        $init=& $Context.Integration['Initialize-Run10Dependencies'] -Context $Context
        Assert-McmOk $init
        if ($init.RunId -cne $Context.Manifest.runId -or $init.ApprovalSha256 -cnotmatch '^[a-f0-9]{64}\z' -or
            $init.ReleaseSha256 -cnotmatch '^[a-f0-9]{64}\z' -or $init.ClusterSha256 -cnotmatch '^[a-f0-9]{64}\z' -or $init.ClientApprovalSha256 -cnotmatch '^[a-f0-9]{64}\z') {
            throw 'Missing OPS01 approval.'
        }
    } finally { Set-Run10ShareState $Context Seal }
    Set-Run10ShareState $Context Exchange $init.ClusterSha256
    foreach ($node in 'CL01','HN01') {
        $values=@{RunId=$Context.Manifest.runId; Node=$node; Approval=$init.ClientApprovalSha256}
        if ($node -ceq 'CL01') {
            $values.submit_password=$Context.Credentials.hpcsubmit_password
            $values.deny_password=$Context.Credentials.hpcdenied_password
        } else { $values.setup_password=$Context.Credentials.setup_password }
        $recipient=$Context.State.Transport[$node]
        $payload=@{Envelope=Protect-LabPayload $recipient.Der $values; Recipient=$recipient.Pin}
        $values.Clear()
        $probe=Invoke-McmRemote $Context $node Run10PrepareClient $payload
        Assert-McmOk $probe
        if ($probe.RunId -cne $Context.Manifest.runId -or $probe.Node -cne $node -or
            $probe.ApprovalSha256 -cne $init.ClientApprovalSha256) { throw 'Missing client installation approval.' }
    }
    $Context.ClusterSha256=$init.ClusterSha256
    $Context.ReleaseSha256=$init.ReleaseSha256
    $Context.Approval=$init.ApprovalSha256
}
