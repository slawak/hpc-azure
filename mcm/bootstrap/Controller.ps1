# Operator only. These overrides live strictly inside the site bootstrap scope.
# Reuse Managed Run Command envelope encryption, journal, polling and restart logic.
function Initialize-McmMembers {
    param($Context)
    $members=@('CM01','SQL01')
    if ($Context['Run10Deadline']) {
        $members+=@('CL01','OPS01')
        # McmJoin cannot outlive the 10 h media window (access expires at T+47:45).
        if (!$Context.Journal['siteJoinUntil']) {
            $Context.Journal.siteJoinUntil=[math]::Min([long]$Context.Run10Deadline-135900,
                [datetimeoffset]::UtcNow.AddHours(6).ToUnixTimeSeconds())
            Save-LabJournal $Context
        }
        # The isolated CA01 is never a domain member.
        # This local adapter never accepts a caller-selected script or identity.
        function Invoke-GuestCommand($Context,$Node,$Config,[hashtable]$Values=@{}) {
            if ($Node -notin ($members+@('DC01')) -or $Config.node -cne $Node -or
                $Config.action -notin 'Directory','Seal','Transport','DomainJoin','Member','Boot') { throw 'Invalid join action.' }
            $Config.Run10Deadline=$Context.Run10Deadline
            $Config.Run10JoinDeadline=$Context.Journal.siteJoinUntil
            if ($Config.action -ceq 'Directory' -and $Config.Run10JoinDeadline -le
                [datetimeoffset]::UtcNow.AddMinutes(5).ToUnixTimeSeconds()) { throw 'Insufficient join window.' }
            $properties=@{source=@{script=New-GuestSource $Config -HasEnvelope:($Values.Count -gt 0)}
                asyncExecution=$true;timeoutInSeconds=3900}
            if ($Values.Count) {
                $protected=Protect-LabPayload $Context.Transport[$Config.transportSlot] $Values
                $properties.protectedParameters=@(@{name='Envelope';value=$protected})
            }
            Invoke-LabRunCommand $Context $Node $Config $properties
        }
    }
    function Get-LabVmUri {
        param($Lab,[ValidateSet('DC01','CM01','SQL01','OPS01','CL01')]$Node)
        if ($Node -ne 'DC01' -and $Node -notin $members) { throw 'Unexpected site member.' }
        $name = $Lab.vm_names.$Node
        if ($Lab.resource_group -cnotmatch '^rg-hpcmcm08-[a-f0-9]{8}\z' -or
            $name -ne "$($Lab.lab_id)-$Node") { throw 'Site VM scope mismatch.' }
        "https://management.azure.com/subscriptions/$($Lab.subscription_id)/resourceGroups/$($Lab.resource_group)/providers/Microsoft.Compute/virtualMachines/$name"
    }
    function New-GuestSource {
        param([hashtable]$Config,[switch]$HasEnvelope)
        $raw = $Config | ConvertTo-Json -Compress -Depth 6
        $data = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($raw))
        $parts = @(
            if ($HasEnvelope) { 'param([string]$Envelope="")' } else { '$Envelope=""' }
            'Set-StrictMode -Version Latest'
            '$ErrorActionPreference="Stop"'
            '$WarningPreference=$ProgressPreference="SilentlyContinue"'
            '$config=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String("' + $data + '")) | ConvertFrom-Json'
            foreach ($module in 'Main','Member','Forest') {
                Get-Content -Raw -Encoding utf8 -LiteralPath "$PSScriptRoot/../../src/guest/$module.ps1"
            }
            Get-Content -Raw -Encoding utf8 -LiteralPath "$PSScriptRoot/Join.ps1"
            'Start-McmJoin $config $Envelope'
        )
        $parts -join [Environment]::NewLine
    }
    function Invoke-SiteJoin {
        param($Node,$Action,[hashtable]$Values=@{},[switch]$Emergency)
        $config = Get-PhaseConfig $Context $Node $Action ad
        if ($Emergency) { $config.Emergency=$true }
        if ($Values.Count) { Connect-LabGuest $Context $Node $config }
        $reply = Invoke-GuestCommand $Context $Node $config $Values
        if ($Action -eq 'DomainJoin') {
            if (!$reply.boot -or $reply.reboot -isnot [bool]) { throw 'Missing domain join evidence.' }
            if ($reply.reboot) {
                $Context.Journal.restart[$Node] = $reply.boot
                Save-LabJournal $Context
            }
        } elseif ($reply.ready -ne $true) { throw 'MCM member setup failed.' }
    }

    foreach ($node in $members) {
        $endpoint = (Get-LabVmUri $Context.Lab $node) + '?api-version=2025-04-01'
        $vm = Invoke-LabArm -Method GET -Uri $endpoint -Subscription $Context.Lab.subscription_id
        if ($vm.properties.vmId -ne $Context.Lab.vm_ids.$node -or
            $vm.properties.osProfile.computerName -ine $node -or $vm.properties.provisioningState -ne 'Succeeded') {
            throw 'MCM VM inventory changed.'
        }
    }
    $sealed=$false
    try {
        if (!$Context.Journal['siteOpen']) {
            $accounts=@{
                join_password=$Context.Credentials.mcm_join_password
                admin_password=$Context.Credentials.mcm_admin_password
            }
            if ($Context['Run10Deadline']) {
                $accounts.submit_password=$Context.Credentials.hpcsubmit_password
                $accounts.deny_password=$Context.Credentials.hpcdenied_password
            }
            Invoke-SiteJoin DC01 Directory $accounts
            $Context.Journal.siteOpen = $true
            Save-LabJournal $Context
        }
        foreach ($node in $members) {
            $slot = "site-$node"
            if (!$Context.Journal[$slot]) {
                if (!$Context.Journal.restart[$node]) {
                    Invoke-SiteJoin $node DomainJoin @{join_password=$Context.Credentials.mcm_join_password}
                }
                Complete-DomainRestart $Context $node
                $Context.Journal[$slot] = $true
                Save-LabJournal $Context
            }
            Invoke-SiteJoin $node Member
        }
        Invoke-SiteJoin DC01 Seal
        $sealed=$true
    } finally {
        if ($Context['Run10Deadline'] -and !$sealed) {
            # No partial membership is ever accepted for the normal rollout.
            # A separate DC failsafe still applies if transport is unavailable.
            try { Invoke-SiteJoin DC01 Seal -Emergency }
            catch { Write-Warning 'DC delegation removal unconfirmed. Verify the independent DC timer.' }
        }
    }
}

function Export-McmAccess {
    param($Context,$RunId)
    $recipientMap = @{}
    foreach ($node in 'HN01','CN01','CN02') {
        # Use distinct SYSTEM and elevated domain-user keys. Binding includes
        # RunId and node on both layers, so ciphertext cannot be replayed across runs.
        $outer = Get-PhaseConfig $Context $node DomainJoin ad
        $inner = Get-PhaseConfig $Context $node Configure ad
        Connect-LabGuest $Context $node $outer
        Connect-LabGuest $Context $node $inner
        $recipientMap[$node] = $Context.Transport[$outer.transportSlot]
        $binding = @{node=$node;lab=$Context.Lab.lab_id;runId=$RunId}
        $worker = $binding.Clone()
        if ($node -eq 'HN01') {
            $worker.job_password = $Context.Credentials.job_password
            $worker.admin_password = $Context.Credentials.setup_password
        }
        $values = $binding.Clone()
        $values.setup_password = $Context.Credentials.setup_password
        $values.worker = @{
            recipient=$inner.recipient
            envelope=Protect-LabPayload $Context.Transport[$inner.transportSlot] $worker
        }
        $drop = $binding.Clone()
        $drop.recipient = $outer.recipient
        $drop.envelope = Protect-LabPayload $recipientMap[$node] $values
        $dir = [IO.Directory]::CreateDirectory((Join-Path $Context.Directory "access/$node")).FullName
        [IO.File]::WriteAllText("$dir/access.cms.json",($drop | ConvertTo-Json -Compress))
    }
    [IO.File]::WriteAllText("$($Context.Directory)/transport.json",($recipientMap | ConvertTo-Json -Compress))
}
