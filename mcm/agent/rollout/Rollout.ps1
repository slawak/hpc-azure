# Windows PowerShell 5.1, CM01. Only the local site administrator may drive H08.
# The shared coordinator still owns all provider operations and deployment decisions.
function Initialize-McmAgentInbox {
    param($Root,$RunId)
    Assert-Run08Host
    $fresh = !(Test-Path -LiteralPath $Root)
    Set-Run08Shares -Initialize:$fresh
    $inbox = Join-Path $Root 'Inbox'
    if ($fresh) {
        # The protected base grants inherited rights to SYSTEM and Administrators
        # only. The site and client traverse rules do not propagate to children.
        $null = [IO.Directory]::CreateDirectory($inbox)
        foreach ($kind in 'Access','Probe','Issue') {
            foreach ($node in 'HN01','CN01','CN02') {
                $null = [IO.Directory]::CreateDirectory("$inbox/$kind/$node")
            }
        }
        Save-Run08Record "$inbox/run.json" @{ RunId=$RunId }
    }
    foreach ($path in @($inbox) + @(
        foreach ($kind in 'Access','Probe','Issue') {
            "$inbox/$kind"
            foreach ($node in 'HN01','CN01','CN02') { "$inbox/$kind/$node" }
        }
    )) {
        $item = Get-Item -LiteralPath $path -Force
        if (!$item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Indirect or missing CM inbox.'
        }
        $acl = Get-Acl -LiteralPath $path
        $sid = [Security.Principal.SecurityIdentifier]
        $trusted = @('S-1-5-18','S-1-5-32-544',[Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
        if ($acl.GetOwner($sid).Value -notin $trusted) { throw 'Foreign inbox owner.' }
        foreach ($rule in $acl.GetAccessRules($true,$true,$sid)) {
            if ($rule.AccessControlType -eq 'Allow' -and $rule.IdentityReference.Value -notin $trusted) {
                throw 'Foreign principal on CM inbox.'
            }
        }
    }
    if ((Read-Run08Record "$inbox/run.json").RunId -cne $RunId) { throw 'Foreign site handoff.' }
}

function Get-McmRolloutPosition {
    param($Plan,$Root,$StepId,[long]$ExpiresUtc)
    # A retry may verify the latest barrier, or finish the first unfinished one.
    # Gaps or later assignments indicate an ambiguous previous operation.
    $count = 0
    $index = 0
    $target = 0
    $pending = 0
    $site = [IO.File]::Exists("$Root/Ledger/site.json")
    foreach ($step in $Plan.Steps) {
        $index++
        if ($step.Id -ceq $StepId) { $target = $index }
        $complete = [IO.File]::Exists("$Root/Ledger/$($step.Id)-complete.json")
        if ($complete -and (!$site -or $index -ne $count + 1)) { throw 'Gap in CM01 journal.' }
        foreach ($node in $step.Nodes) {
            $prefix = "$Root/Ledger/$($step.Id)-$node"
            $intent = [IO.File]::Exists("$prefix-intent.json")
            $assigned = [IO.File]::Exists("$prefix-assigned.json")
            if (($assigned -and !$intent) -or ($complete -and !$assigned) -or
                ($intent -and (!$site -or $index -gt $count+1))) { throw 'Inconsistent assignment journal.' }
            if ($intent -and !$complete) { $pending = $index }
        }
        if ($complete) { $count++ }
    }
    if (!$target -or $target -lt $count -or $target -gt $count+1 -or $target -lt $pending) {
        throw 'Expected one consecutive barrier.'
    }
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $reserve = if (!$site) { 5400 } else { 4500 }
    if ($ExpiresUtc -le $now -or ($target -gt $count -and $ExpiresUtc -lt $now+$reserve)) {
        throw 'Not enough time for a new CM deployment.'
    }
    [pscustomobject]@{Resume=$site;Completed=$count;Target=$target}
}

function Invoke-McmAgentBarrier {
    param($Request,$Root,$Mcm)
    $payload = $Request.Payload
    $source = [IO.Path]::Combine($Root,'Source',$Request.RunId)
    $plan = Read-Run08Record "$source/Plan.json"
    if ($plan.RunId -cne $Request.RunId -or $payload.AllowUnsignedLabScripts -isnot [bool]) {
        throw 'Wrong CM source or missing signing mode.'
    }
    $ids = @{}
    foreach ($field in $payload.ResourceId.PSObject.Properties) { $ids.Add($field.Name,$field.Value) }
    Assert-Run08Plan $plan $ids $payload.Revision $payload.StepId
    $position = Get-McmRolloutPosition $plan $Root $payload.StepId $payload.ExpiresUtc
    $opts = @{
        ResourceId=$ids; ThroughStepId=$payload.StepId; ExpectedRevision=$payload.Revision
        SourcePath=$source; Execute=$true; Resume=$position.Resume
        AllowUnsignedLabScripts=$payload.AllowUnsignedLabScripts
    }
    # Revalidate previous provider statuses and receipts on every resume. Never
    # advance merely because a local receipt was present before this invocation.
    & "$Mcm/orchestration/Invoke-McmRollout.ps1" @opts *> $null
    $after = Get-McmRolloutPosition $plan $Root $payload.StepId $payload.ExpiresUtc
    if ($after.Completed -ne $position.Target) { throw 'Incomplete CM barrier.' }
    $probe = $null
    if ($payload.StepId -ceq '02-probe') {
        $record = Read-Run08Record "$Root/Ledger/02-probe-complete.json"
        $probe = @(foreach ($name in 'HN01','CN01','CN02') {
            $data = $record.$name.Result
            [pscustomobject]@{ Node=$name; Verdict=$data.verdict; Leaf=$data.thumbprint
                Issuer=$data.ca_thumbprint; Crl=$data.crl_number }
        })
    }
    [pscustomobject]@{ok=$true;RunId=$Request.RunId;StepId=$payload.StepId;Revision=$payload.Revision;Probe=$probe}
}

function Get-McmReportPart {
    param($Root,$Request)
    $p = $Request.Payload
    if ($p.Name -cnotin 'summary.json','jobs.csv','reboots.csv' -or
        $p.ExportId -cnotmatch '\A[a-f0-9]{32}\z' -or $p.Offset -notmatch '\A[0-9]{1,6}\z') {
        throw 'Unknown report or invalid transfer request.'
    }
    $folder = "$Root/Inbox/Results-$($p.ExportId)"
    $manifest = Read-Run08Record "$folder.json"
    if ($manifest.Revision -cne $p.Revision -or $manifest.RunId -cne $Request.RunId) { throw 'Wrong export.' }
    $name = $p.Name
    $offset = [int]$p.Offset
    $file = Get-Item -LiteralPath "$folder/$name.gz" -Force
    if (($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $file.Length -gt 131072 -or
        $offset -ge $file.Length) { throw 'Invalid result transfer offset or length.' }
    $bytes = [IO.File]::ReadAllBytes($file.FullName)
    # instanceView truncates output to 4 KB. Both the data and the outer
    # transport envelope are base64 encoded. Never transfer raw client logs.
    # https://learn.microsoft.com/azure/virtual-machines/windows/run-command-managed
    $size = [Math]::Min(1350, $bytes.Length-$offset)
    [pscustomobject]@{ok=$true;RunId=$Request.RunId;Revision=$p.Revision;ExportId=$p.ExportId
        Name=$name;Offset=$offset;Data=[Convert]::ToBase64String($bytes,$offset,$size)}
}

function New-McmReportTransfer {
    param($Root,$Request,$Mcm)
    $id = [guid]::NewGuid().ToString('N')
    $folder = "$Root/Inbox/Results-$id"
    $source = [IO.Path]::Combine($Root,'Source',$Request.RunId)
    $revision = $Request.Payload.Revision
    if ((Read-Run08Record "$source/Plan.json").RunId -cne $Request.RunId) { throw 'Wrong report run.' }
    $null = & "$Mcm/orchestration/Export-McmResults.ps1" -SourcePath $source -LedgerPath "$Root/Ledger" `
        -ExpectedRevision $revision -OutputDirectory $folder
    $items = foreach ($name in 'summary.json','jobs.csv','reboots.csv') {
        $path = "$folder/$name"
        $bytes = [IO.File]::ReadAllBytes($path)
        if (!$bytes.Length -or $bytes.Length -gt 65536) { throw 'Unexpected report size.' }
        $stream = [IO.File]::Open("$path.gz",'CreateNew','Write','None')
        try {
            $zip = [IO.Compression.GZipStream]::new($stream,[IO.Compression.CompressionMode]::Compress)
            try { $zip.Write($bytes,0,$bytes.Length) } finally { $zip.Dispose() }
        } finally { $stream.Dispose() }
        [pscustomobject]@{Name=$name;Length=$bytes.Length;Sha256=(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
            PackedLength=(Get-Item -LiteralPath "$path.gz").Length}
    }
    $metadata = [pscustomobject]@{ok=$true;RunId=$Request.RunId;Revision=$revision;ExportId=$id;Files=@($items)}
    Save-Run08Record "$folder.json" $metadata
    $metadata
}

function Invoke-McmRolloutPhase {
    param($Request)
    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    if ($Request.Node -cne 'CM01' -or $Request.RunId -cnotmatch '\A[a-f0-9]{32}\z' -or
        $Request.Action -cnotin 'Shares','ImportDrop','Rollout','Export','ReadResult' -or
        $PSVersionTable.PSEdition -ne 'Desktop' -or ![Environment]::Is64BitProcess) {
        throw 'Expected a controlled request on CM01 in Windows PowerShell x64.'
    }
    $mcm = 'C:\Program Files\Hpc08Agent\mcm'
    $root = 'C:\ProgramData\HpcMcm08'
    . "$mcm\common\Plan.ps1"
    . "$mcm\orchestration\Checks.ps1"
    . "$mcm\orchestration\Shares.ps1"
    . "$mcm\orchestration\Rollout.ps1"
    if ($Request.Action -ne 'Shares' -and !(Test-Path -LiteralPath $root)) { throw 'Initialize shares first.' }
    Initialize-McmAgentInbox $root $Request.RunId
    $lock = [IO.File]::Open("$root\Inbox\agent.lock",'OpenOrCreate','ReadWrite','None')
    try {
        switch ($Request.Action) {
            'Shares' { [pscustomobject]@{ok=$true;RunId=$Request.RunId} }
            'ImportDrop' {
                $kind = $Request.Payload.Phase
                if ($kind -cnotin 'Access','Probe','Issue') { throw 'Unknown delivery phase.' }
                & "$mcm\pki\Import-CertDrop.ps1" -SourcePath "$root\Inbox\$kind" -Phase $kind `
                    -ExpectedSha256 $Request.Payload.Digest *> $null
                [pscustomobject]@{ok=$true;RunId=$Request.RunId}
            }
            'Rollout'    { Invoke-McmAgentBarrier $Request $root $mcm }
            'Export'     { New-McmReportTransfer $root $Request $mcm }
            'ReadResult' { Get-McmReportPart $root $Request }
        }
    } finally { $lock.Dispose() }
}
