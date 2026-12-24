#requires -Version 7.4
# Run the pinned synthetic 1+2 fixture through OPS01 and the Linux verifier.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. "$PSScriptRoot/Fixtures.ps1"
. "$PSScriptRoot/../agent/sandbox/Sandbox.ps1"
. "$PSScriptRoot/../agent/Guest.ps1"
. "$PSScriptRoot/../../run10/Archive.ps1"
$testRun=@{Verified=$false}
$verify= {
    param($Fixture)
    $source=[IO.Directory]::CreateTempSubdirectory('station').FullName
    $dest=[IO.Directory]::CreateTempSubdirectory('evidence').FullName
    try {
        $state=@{Calls=0;Fault='';Root=$source}
        $plans=Join-Path $source 'Plans'
        $ledger=Join-Path $source 'State'
        New-OperatorDirectory $plans
        New-OperatorDirectory $ledger
        $ref=@(foreach ($file in $Fixture.PlanPaths) {
            $id=[IO.Path]::GetFileNameWithoutExtension($file)
            Copy-Item -LiteralPath $file -Destination $plans
            Copy-Item -LiteralPath "$($Fixture.JournalRoot)/$id" -Destination $ledger -Recurse
            @{Id=$id;Hash=Get-HpcDigest $file}
        })
        Copy-Item -LiteralPath $Fixture.ClusterPath,$Fixture.ReleasePath -Destination $source
        $approved=@{
            RunId='a'*32;Expires=[datetimeoffset]::UtcNow.AddHours(1).ToUnixTimeSeconds()
            Hashes=@{Cluster=Get-HpcDigest $Fixture.ClusterPath;Release=Get-HpcDigest $Fixture.ReleasePath}
        }
        Write-HpcOnce "$source/Approved.json" $approved
        [IO.File]::WriteAllText("$plans/private.cms",'forbidden')
        [IO.File]::WriteAllText("$ledger/private.pfx",'forbidden')
        $ctx=@{Approval=Get-HpcDigest "$source/Approved.json";Plans=$ref;ClusterSha256=$approved.Hashes.Cluster;ReleaseSha256=$approved.Hashes.Release}
        function Invoke-McmRemote($Context,$Node,$Action,$Payload) {
            if ($Node -cne 'OPS01' -or $Action -cne 'Run10Archive') { throw 'Wrong station.' }
            $state.Calls++
            $request=[pscustomobject]@{
                Node=$Node;Identity='HPCLAB\McmAdmin';RunId=$approved.RunId
                Payload=($Payload | ConvertTo-Json -Depth 10 | ConvertFrom-Json)
            }
            $part=Get-Run10ArchivePart $state.Root $request
            $json=@{id='a'*32;node=$Node;action=$Action;data=$part}|ConvertTo-Json -Depth 10 -Compress
            if ([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json)).Length -gt 3850) { throw 'Oversized reply.' }
            if ($state.Fault -eq 'changed' -and $part.Offset -gt 0) { $part.Digest='a'*64 }
            $part
        }
        $early=Join-Path $source 'early'
        New-OperatorDirectory $early
        $ctx.Plans=@($ref[0])
        Export-Run10Archive $ctx $early -Single
        if (!(Test-Path -LiteralPath "$early/State/$($ref[0].Id)/accepted.json") -or
            @(Get-ChildItem "$early/Plans").Count -ne 1) { throw 'Early plan checkpoint missing.' }
        $ctx.Plans=$ref
        $firstId=$ref[0].Id
        $ref[0].Id='../foreign'
        Assert-Blocked { Export-Run10Archive $ctx $dest } 'reference'
        $ref[0].Id=$firstId
        $state.Fault='changed'
        Assert-Blocked { Export-Run10Archive $ctx $dest } 'changed during download'
        if (Get-ChildItem -LiteralPath $dest -Recurse -File) { throw 'Published unverified bytes.' }
        $state.Fault=''
        $state.Calls=0
        Export-Run10Archive $ctx $dest
        if (@(Get-ChildItem -Recurse -LiteralPath $dest -File).Count -ne 365 -or $state.Calls -lt 2) {
            throw 'Unexpected public evidence set.'
        }
        $argsConfirm=@{
            ClusterPath="$dest/Cluster.json";ReleasePath="$dest/Release.json";JournalRoot="$dest/State"
            PlanPaths=@($ref | ForEach-Object { "$dest/Plans/$($_.Id).json" });PlanSha256=$Fixture.PlanSha256
        }
        $results=& "$PSScriptRoot/../../sccm/tests/Confirm-Run10.ps1" @argsConfirm -Extended
        if ($results.Receipts -ne 164 -or $results.Tasks -ne 387) { throw 'Invalid extracted evidence.' }
        $testRun.Verified=$true
        Write-Host "PASS constrained station evidence, $($state.Calls) chunks, 365 files, 13 approved plans."
    } finally { [IO.Directory]::Delete($source,$true); [IO.Directory]::Delete($dest,$true) }
}
$null=& "$PSScriptRoot/../../sccm/tests/Run10.Tests.ps1" -TestSnapshot $verify
if (!$testRun.Verified) { throw 'Missing Run 10 archive fixture.' }
