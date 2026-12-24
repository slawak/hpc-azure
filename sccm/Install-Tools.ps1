#requires -Version 5.1
# SCCM Run PowerShell Script, AllSigned, x64, full Windows. No mutable "latest" link.
[CmdletBinding()]
param([Parameter(Mandatory)][ValidatePattern('\A[a-f0-9]{64}\z')][string]$Revision)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
try {
    if (![Environment]::Is64BitProcess -or ![Security.Principal.WindowsIdentity]::GetCurrent().IsSystem) { throw 'Context' }
    . "$PSScriptRoot/Common.ps1"
    $m = Confirm-HpcContent $PSScriptRoot $Revision
    $c = Read-HpcJson "$PSScriptRoot/Cluster.json"
    Assert-HpcProfile $c
    $base = switch ($m.Kind) {
        'Management' {
            if ($env:COMPUTERNAME -ine $c.Management) { throw 'Management host' }
            'HPC-Certificate-Management'
        }
        'Operations' {
            if ($env:COMPUTERNAME -notin (@($c.Head)+$c.Computes)) { throw 'HPC member' }
            'HPC-Operations'
        }
        default { throw 'Invalid package' }
    }
    $machine = Get-CimInstance Win32_ComputerSystem
    if ($machine.Domain -ine $c.Domain -or $machine.DomainRole -notin 1,3 -or !(Test-ComputerSecureChannel)) { throw 'AD' }
    $parent = Join-Path $env:ProgramFiles $base
    Initialize-HpcPrivateDirectory $parent
    $target = Join-Path $parent $Revision
    if (![IO.Directory]::Exists($target)) {
        $temp = Join-Path $parent ([guid]::NewGuid().ToString('N'))
        Initialize-HpcPrivateDirectory $temp
        foreach ($file in @('Manifest.json') + @($m.Files.Path)) {
            $to = Join-Path $temp $file
            $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($to))
            [IO.File]::Copy((Join-Path $PSScriptRoot $file),$to)
        }
        $null = Confirm-HpcContent $temp $Revision
        [IO.Directory]::Move($temp,$target)
    }
    Initialize-HpcPrivateDirectory $target
    $null = Confirm-HpcContent $target $Revision
    Write-Output "Installed and verified $base $Revision"
    exit 0
} catch {
    Write-Output "Tools installation failed at line $($_.InvocationInfo.ScriptLineNumber)."
    exit 1
}
