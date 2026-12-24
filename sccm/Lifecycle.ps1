# Revision 2 only. The MSI allowlist comes from the same signed and pinned
# original media used by Setup and Client. No registry UninstallString is run.
function Assert-HpcLifecycleTarget($Manifest,$RunId,$Node,$Phase) {
    $policy=$Manifest.Maintenance
    $targets=@{Management='OPS01';Operations=@('HN01','CN01','CN02');Setup=@('HN01','CN01','CN02');Client='CL01'}
    $tool=$Manifest.Kind -cin 'Management','Operations'
    if ($RunId -cnotmatch '^[a-f0-9]{32}\z' -or $policy.RunId -cne $RunId -or
        $policy.Revision -ne 2 -or $policy.Previous -cnotmatch '^[a-f0-9]{64}\z' -or
        $policy.Thumbprint -notmatch '^[a-f0-9]{40}\z' -or
        $policy.Expires -le [datetimeoffset]::UtcNow.ToUnixTimeSeconds()+7200 -or
        $Node -cnotin $targets[$Manifest.Kind] -or
        $Phase -cnotin 'Update','Remove','Removed','RemoveTools','VerifyRestore' -or
        ($tool -and $Phase -in 'Remove','Removed') -or (!$tool -and $Phase -eq 'RemoveTools')) {
        throw 'Wrong run, package kind, target, phase or deadline.'
    }
}

function Assert-HpcToolTree($Path,$Revision,$Kind,$ClusterHash) {
    if (![IO.Directory]::Exists($Path)) { throw 'Missing tool installation.' }
    Initialize-HpcPrivateDirectory $Path
    $installed=Confirm-HpcContent $Path $Revision
    if ($installed.Kind -cne $Kind -or (Get-HpcDigest "$Path\Cluster.json") -cne $ClusterHash) {
        throw 'Unexpected tools or configuration.'
    }
    if ($Kind -eq 'Operations') {
        $task=Get-ScheduledTask -TaskPath '\' -TaskName 'HPC-Operations-Command'
        if (@($task.Actions).Count -ne 1 -or $task.Actions[0].Arguments -cnotlike "*-Revision $Revision" -or
            $task.Actions[0].Arguments -inotlike "*$Path\Operations\Invoke-Command.ps1*" -or
            $task.Principal.UserId -notin 'SYSTEM','S-1-5-18','NT AUTHORITY\SYSTEM' -or $task.State -eq 'Disabled') {
            throw 'Unexpected operations receiver.'
        }
    }
}

function Invoke-HpcToolLifecycle($Source,$Manifest,$Record,$Phase) {
    $kind=$Manifest.Kind
    $name=if ($kind -eq 'Management') { 'HPC-Certificate-Management' } else { 'HPC-Operations' }
    $parent=Join-Path $env:ProgramFiles $name
    Initialize-HpcPrivateDirectory $parent
    $hash=Get-HpcDigest "$Source\Cluster.json"
    $old="$parent\$($Manifest.Maintenance.Previous)"
    $path="$parent\$($Record.Revision)"
    if ($Phase -eq 'Update') {
        Assert-HpcToolTree $old $Manifest.Maintenance.Previous $kind $hash
        if ([IO.Directory]::Exists($path)) { throw 'Unexpected existing revision.' }
        $exe="$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
        & $exe -NoProfile -NonInteractive -ExecutionPolicy AllSigned -File "$Source\Install-Tools.ps1" -Revision $Record.Revision
        if ($LASTEXITCODE -ne 0) { throw 'Installation of new tools failed.' }
        Assert-HpcToolTree $path $Record.Revision $kind $hash
        # The hash check above refuses unknown files or reparse points.
        [IO.Directory]::Delete($old,$true)
    }
    Assert-HpcToolTree $path $Record.Revision $kind $hash
    if ([IO.Directory]::Exists($old)) { throw 'Obsolete tools retained.' }
    if ($Phase -eq 'RemoveTools') {
        if ($kind -eq 'Operations') {
            $task='HPC-Operations-Command'
            Disable-ScheduledTask -TaskPath '\' -TaskName $task | Out-Null
            $until=[datetime]::UtcNow.AddMinutes(2)
            while ((Get-ScheduledTask -TaskPath '\' -TaskName $task).State -eq 'Running') {
                if ([datetime]::UtcNow -gt $until) { throw 'Active operations task.' }
                Start-Sleep -Seconds 2
            }
            Unregister-ScheduledTask -TaskPath '\' -TaskName $task -Confirm:$false
            if (Get-ScheduledTask -TaskPath '\' | Where-Object TaskName -eq $task) { throw 'Remaining operations task.' }
        }
        [IO.Directory]::Delete($path,$true)
        if ([IO.Directory]::GetFileSystemEntries($parent).Length) { throw 'Unexpected residual tool files.' }
        [IO.Directory]::Delete($parent)
    }
}

function Get-HpcMsiIdentity($Installer,$Path) {
    $db=$Installer.OpenDatabase($Path,0)
    $summary=$null
    $row=$null
    $view=$db.OpenView("SELECT ``Value`` FROM ``Property`` WHERE ``Property``='ProductCode'")
    try {
        $view.Execute()
        $row=$view.Fetch()
        $product=$row.StringData(1)
        $summary=$db.SummaryInformation(0)
        $package=$summary.Property(9)
        foreach ($id in $product,$package) {
            if ($id -notmatch '^\{[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}\}\z') { throw 'Invalid MSI identity.' }
        }
        [pscustomobject]@{Product=$product;Package=$package}
    } finally {
        $view.Close()
        foreach ($obj in $row,$summary,$view,$db) {
            if ($null -ne $obj) { $null=[Runtime.InteropServices.Marshal]::FinalReleaseComObject($obj) }
        }
    }
}

function Get-HpcMsiRemovalPlan($Installer,$SetupDirectory,$Kind) {
    # https://learn.microsoft.com/powershell/high-performance-computing/reinstall-microsoft-hpc-pack-preserving-the-data-in-the-hpc-databases
    $names='HpcWebComponents','HpcKsp_x64','HpcServer_x64','HpcCompute_x64','HpcClient_x64'
    $installed=@()
    foreach ($name in $names) {
        $id=Get-HpcMsiIdentity $Installer "$SetupDirectory\$name.msi"
        $status=$Installer.ProductState($id.Product)
        if ($status -eq -1) { continue }
        if ($status -ne 5 -or $Installer.ProductInfo($id.Product,'PackageCode') -ine $id.Package -or
            ($Kind -eq 'Client' -and $name -in 'HpcWebComponents','HpcServer_x64','HpcCompute_x64')) {
            throw 'Unapproved MSI package or role. No removal attempted.'
        }
        $installed+=[pscustomobject]@{Feature=$name;Product=$id.Product;Package=$id.Package}
    }
    $needed=if ($Kind -ceq 'Client') { 'HpcClient_x64' } else { 'HpcServer_x64' }
    if (!$installed.Count -or $needed -cnotin $installed.Feature -or
        @($installed.Product | Sort-Object -Unique).Count -ne $installed.Count) { throw 'Incomplete MSI profile.' }
    $installed
}

function Remove-HpcRoleProducts($Source,$State,$Kind) {
    $work=Join-Path $State ([guid]::NewGuid().ToString('N'))
    Initialize-HpcPrivateDirectory $work
    try {
        . "$Source\Media.ps1"
        $setup=Expand-HpcFullMedia "$Source\v8364.zip" $work
        $installer=New-Object -ComObject WindowsInstaller.Installer
        try {
            $items=@(Get-HpcMsiRemovalPlan $installer ([IO.Path]::Combine([IO.Path]::GetDirectoryName($setup),'setup')) $Kind)
            Write-HpcOnce "$State\$Kind-msi.json" $items
            foreach ($item in $items) {
                $p=Start-Process -FilePath "$env:SystemRoot\System32\msiexec.exe" -Wait -PassThru `
                    -ArgumentList "/x $($item.Product) /qn /norestart"
                if ($p.ExitCode -isnot [int] -or $p.ExitCode -notin 0,3010) { throw 'MSI removal failed.' }
            }
        } finally { $null=[Runtime.InteropServices.Marshal]::FinalReleaseComObject($installer) }
    } finally { [IO.Directory]::Delete($work,$true) }
}

function Assert-HpcRemoval($State,$Record) {
    $kind=$Record.Kind
    $prior=Read-HpcJson "$State\$kind-Remove.json"
    foreach ($key in 'RunId','Revision','Kind','Node','Sequence','Deployment') {
        if ($prior.$key -cne $Record.$key) { throw 'Wrong removal assignment.' }
    }
    if ($prior.Boot -isnot [long] -or $prior.Boot -ge $Record.Boot) { throw 'Missing native restart after MSI removal.' }
    $installer=New-Object -ComObject WindowsInstaller.Installer
    try {
        $products=@(Read-HpcJson "$State\$kind-msi.json")
        if (!$products.Count) { throw 'Missing removal inventory.' }
        foreach ($item in $products) {
            if ($installer.ProductState($item.Product) -ne -1) { throw 'Residual HPC MSI.' }
        }
    } finally { $null=[Runtime.InteropServices.Marshal]::FinalReleaseComObject($installer) }
    if (Get-Service | Where-Object Name -in 'HpcScheduler','HpcManagement','HpcNodeManager') { throw 'Residual server service.' }
    if ([Environment]::GetEnvironmentVariable('CCP_HOME','Machine')) { throw 'Residual HPC home.' }
    foreach ($name in 'Microsoft HPC Pack 2019','Microsoft (R) HPC Pack 2019') {
        foreach ($file in 'HpcScheduler.exe','HpcNodeManager.exe','job.exe','HpcClientVersion.dll') {
            if ([IO.File]::Exists("$env:ProgramFiles\$name\Bin\$file")) { throw 'Residual HPC binary.' }
        }
    }
    if ($kind -eq 'Client') {
        Assert-HpcClientRegistry -Fresh
    } else { Assert-HpcFreshHost }
}

function Invoke-HpcRoleLifecycle($Source,$Manifest,$Record,$Phase,$State) {
    $kind=$Record.Kind
    $isClient=$kind -eq 'Client'
    if ($isClient) {
        . "$Source\Client\Profile.ps1"
        . "$Source\Client\Install.ps1"
        . "$Source\Client\Runtime.ps1"
        $profile=Read-HpcJson "$Source\Client.json"
        $store="$env:ProgramData\HPC-Client"
    } else {
        . "$Source\Setup\Install.ps1"
        $profile=Read-HpcJson "$Source\Cluster.json"
        Assert-HpcProfile $profile
        $ops="$env:ProgramFiles\HPC-Operations\$($Manifest.Operations)"
        Assert-HpcToolTree $ops $Manifest.Operations 'Operations' (Get-HpcDigest "$Source\Cluster.json")
        . "$ops\Operations\Health.ps1"
        $store="$env:ProgramData\HPC-Operations"
    }
    Initialize-HpcPrivateDirectory $store
    $archive="$State\$kind-R1"
    $probe="$store\PackageValidation.ps1"
    if ($Phase -ceq 'Removed') {
        Assert-HpcRemoval $State $Record
        if ($isClient) { [IO.Directory]::Move($store,$archive) }
        else { [IO.File]::Move("$store\installation.json","$archive.json") }
        return
    }
    $expected=if ($Phase -ceq 'VerifyRestore') { $Record.Revision } else { $Manifest.Maintenance.Previous }
    if ($isClient) {
        $accepted=Read-HpcJson "$store\accepted.json"
        if ($accepted.Revision -cne $expected -or $accepted.Node -ine $Record.Node -or $accepted.Build -cne '6.3.8364.0') {
            throw 'Wrong client revision.'
        }
        Assert-HpcClientNetwork $profile
        if ($Phase -ne 'Remove') { Assert-HpcClientInstalled $profile }
    } else {
        $receipts=@(foreach ($f in [IO.Directory]::GetFiles($store,'*.json')) {
            if ([IO.Path]::GetFileName($f) -cnotmatch '^[a-f0-9]{32}\.json\z') { continue }
            $r=Read-HpcJson $f
            if ($r.PSObject.Properties['Action'] -and $r.Action -ceq 'Setup' -and $r.Revision -ceq $expected -and
                $r.Node -ieq $Record.Node -and $r.Code -in 0,3010 -and $r.Version -ceq '6.3.8364.0') { $r }
        })
        if ($receipts.Count -ne 1) { throw 'Missing or duplicate prior setup proof.' }
        $health=Invoke-HpcHealth $profile -VerifySql:($Record.Node -ceq 'HN01')
        if ($health.Thumbprint -ine $Manifest.Maintenance.Thumbprint) { throw 'Active E binding changed.' }
    }
    if ($Phase -ceq 'Remove') {
        $update=Read-HpcJson "$State\$kind-Update.json"
        if ($update.RunId -cne $Record.RunId -or $update.Revision -cne $Record.Revision -or
            (Get-HpcDigest $probe) -cne (Get-HpcDigest "$Source\Lifecycle.ps1")) { throw 'Update not verified.' }
        Remove-HpcRoleProducts $Source $State $kind
        [IO.File]::Delete($probe)
    } else {
        # The changed executable validation policy is installed with the package
        # revision, without replacing the approved 8364 binaries.
        [IO.File]::Copy("$Source\Lifecycle.ps1",$probe)
        if ((Get-HpcDigest $probe) -cne (Get-HpcDigest "$Source\Lifecycle.ps1")) { throw 'Validation policy drift.' }
    }
}
