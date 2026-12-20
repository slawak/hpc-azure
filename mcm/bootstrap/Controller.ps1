# Operator only. These overrides live strictly inside the site bootstrap scope.
# Reuse Managed Run Command envelope encryption, journal, polling and restart logic.
function Initialize-McmMembers {
    param($Context)
    function Get-LabVmUri {
        param($Lab,[ValidateSet('DC01','CM01','SQL01')]$Node)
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
        param($Node,$Action,[hashtable]$Values=@{})
        $config = Get-PhaseConfig $Context $Node $Action ad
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

    foreach ($node in 'CM01','SQL01') {
        $endpoint = (Get-LabVmUri $Context.Lab $node) + '?api-version=2025-04-01'
        $vm = Invoke-LabArm -Method GET -Uri $endpoint -Subscription $Context.Lab.subscription_id
        if ($vm.properties.vmId -ne $Context.Lab.vm_ids.$node -or
            $vm.properties.osProfile.computerName -ine $node -or $vm.properties.provisioningState -ne 'Succeeded') {
            throw 'MCM VM inventory changed.'
        }
    }
    if (!$Context.Journal['siteOpen']) {
        Invoke-SiteJoin DC01 Directory @{
            join_password=$Context.Credentials.mcm_join_password
            admin_password=$Context.Credentials.mcm_admin_password
        }
        $Context.Journal.siteOpen = $true
        Save-LabJournal $Context
    }
    foreach ($node in 'CM01','SQL01') {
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
