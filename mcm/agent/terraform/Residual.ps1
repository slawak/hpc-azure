# Run 10 only. A matching name is insufficient after Terraform releases a resource.
# The topology and the ARM object instance captured after verified deployment must agree.
function Get-McmResidualTarget($Context,[string]$Id) {
    $t=$Context.Topology
    if (!$t.Run10 -or $Id -notin (@($t.Ids.Values)+@($t.Nodes.Values.Disk)) -or
        $Id -ieq $t.Ids['azurerm_subnet.nodes']) { throw 'Residual target is outside the reviewed topology.' }
    $version=switch -Regex ($Id) {
        '/providers/Microsoft\.Compute/virtualMachines/' { '2025-04-01' }
        '/providers/Microsoft\.Compute/disks/' { '2024-03-02' }
        '/providers/Microsoft\.Network/' { '2025-05-01' }
        default { throw 'No reviewed resource API.' }
    }
    $live=Read-McmTfArm $Context $Id $version
    $p=$live.properties
    $value=switch -Regex ($Id) {
        '/providers/Microsoft\.Compute/virtualMachines/' { $p['vmId'] }
        '/providers/Microsoft\.Compute/disks/' { $p['uniqueId'] }
        '/providers/Microsoft\.Network/' { $p['resourceGuid'] }
    }
    # Some types do not return stable IDs. They remain operator-only on partial deletion.
    $instance=[guid]::Empty
    if (![guid]::TryParse([string]$value,[ref]$instance) -or $instance -eq [guid]::Empty) { return }
    if ($Id -notin $t.Nodes.Values.Disk -and (!$live['tags'] -or $live.tags['lab_id'] -cne $Context.Manifest.labId -or
        $live.tags['purpose'] -cne 'McmStandard24' -or $live.tags['build'] -cne '6.3.8364')) { return }
    if ($Id -ieq $t.Ids['azurerm_virtual_network.lab'] -and ($p['virtualNetworkPeerings'] -or
        @($p['subnets'] | Where-Object { $_ -and $_.id -ine $t.Ids['azurerm_subnet.nodes'] }).Count)) { return }
    @{Id=$Id;Api=$version;Instance=$instance.ToString();Attached=[bool]($live['managedBy'] -or $live['managedByExtended'])}
}

function Save-McmInstanceJournal($Context) {
    $file="$($Context.Paths.Work)/run10-instances.json"
    if (Test-Path -LiteralPath $file) { throw 'Run 10 instance journal already exists.' }
    $t=$Context.Topology
    $entries=@{}
    foreach ($id in @($t.Ids.Values)+@($t.Nodes.Values.Disk)) {
        if ($id -ieq $t.Ids['azurerm_subnet.nodes']) { continue }
        $target=Get-McmResidualTarget $Context $id
        if ($target) { $entries[$id.ToLowerInvariant()]=$target.Instance }
    }
    $record=@{Run=$Context.Manifest.runId;Lease=$Context.Manifest.lease;Instances=$entries}
    Write-LocalHpcFile $file ($record | ConvertTo-Json -Compress)
}

function Get-McmResidualInventory($Context) {
    $t=$Context.Topology
    $list=Read-McmTfArm $Context "$($t.Scope)/resources" '2021-04-01'
    if ($list.value -isnot [array] -or $list['nextLink']) { throw 'Incomplete cleanup inventory.' }
    $known=@($t.Ids.Values)+@($t.Nodes.Values.Disk)
    foreach ($entry in $list.value) {
        if ($entry.id -in $Context.Manifest.accessResourceIds) { continue }
        if ($entry.id -notin $known) { throw "Unknown resource requires operator review: $($entry.id)" }
        $entry.id
    }
}

function Remove-McmResidualTarget($Context,$Target) {
    $uri="https://management.azure.com$($Target.Id)?api-version=$($Target.Api)"
    & /usr/bin/az rest --method delete --url $uri --subscription $Context.Manifest.subscriptionId --output none --only-show-errors
    if ($LASTEXITCODE) { throw 'Targeted deletion failed. Notify the operator.' }
}

function Clear-McmResiduals($Context) {
    $t=$Context.Topology
    if (!$Context.Manifest['run10'] -or !$t.Run10) { throw 'Residual cleanup is restricted to Run 10.' }
    $ids=@(Get-McmResidualInventory $Context)
    if (!$ids.Count) { return }
    $file="$($Context.Paths.Work)/run10-instances.json"
    if (!(Test-Path -LiteralPath $file)) { throw 'No instance journal. Operator review required.' }
    Assert-OperatorPrivate $file
    $record=Read-OperatorJson $file
    if ($record.Run -cne $Context.Manifest.runId -or $record.Lease -cne $Context.Manifest.lease) {
        throw 'Foreign instance journal. Operator review required.'
    }
    # Parent removal includes the reviewed subnet. Never remove a nested object by arbitrary path.
    $order=@($t.Nodes.Values.Vm)+@($t.Nodes.Values.Disk)+@($t.Nodes.Values.Nic)+@(
        $t.Ids['azurerm_managed_disk.directory'],$t.Ids['azurerm_virtual_network.lab'],
        $t.Ids['azurerm_network_security_group.nodes'],$t.Ids['azurerm_nat_gateway.egress'],$t.Ids['azurerm_public_ip.egress'])
    foreach ($id in $order) {
        if ($id -notin $ids) { continue }
        Assert-McmTfLease $Context 120
        $expected=$record.Instances[$id.ToLowerInvariant()]
        $live=Get-McmResidualTarget $Context $id
        if (!$live -or !$expected -or $live.Instance -cne $expected -or $live.Attached) {
            throw "Replaced, attached or unverified resource requires operator review: $id"
        }
        Write-Host "Removing verified Run 10 residual $id"
        Remove-McmResidualTarget $Context $live
        $until=[math]::Min([long]$Context.Manifest.expiresUtc-60,[datetimeoffset]::UtcNow.AddMinutes(10).ToUnixTimeSeconds())
        do {
            $ids=@(Get-McmResidualInventory $Context)
            if ($id -notin $ids) { break }
            if ([datetimeoffset]::UtcNow.ToUnixTimeSeconds() -ge $until) { throw "Deletion unconfirmed. Notify operator: $id" }
            Start-Sleep -Seconds 10
        } while ($true)
    }
    if ($ids.Count) { throw 'Residual resources require manual review.' }
}
