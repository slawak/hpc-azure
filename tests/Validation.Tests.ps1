# Never open the real registry. Verify both logical views on each run.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../src/guest/Main.ps1"
function Expect-Failure([scriptblock]$Block,[string]$Pattern) {
    try { & $Block } catch { if ($_.Exception.Message -like $Pattern) { return }; throw }
    throw "Expected $Pattern"
}
$views = @{}
foreach ($name in 'Registry32','Registry64') {
    $key = [pscustomobject]@{kind='DWord';value=1;writes=0}
    $key | Add-Member ScriptMethod Dispose {}
    $key | Add-Member ScriptMethod GetValue { param($Name) $this.value }
    $key | Add-Member ScriptMethod GetValueKind { param($Name) $this.kind }
    $key | Add-Member ScriptMethod SetValue { param($Name,$Value,$Kind)
        if ($Name -ne 'CertificateValidationType') { throw 'Wrong key' }
        $this.value=$Value; $this.kind="$Kind"; $this.writes++
    }
    $views[$name]=$key
}
function Open-GuestHpcKey { param($View,$Writable) $views[$View] }
function Install-GuestHpc { param($Config) [pscustomobject]@{code=$Config.code} }
$config = @{action='Setup';code=1603}
Expect-Failure { Invoke-GuestPhase $config @{} } '*setup*'
foreach ($code in 0,3010) {
    $config.code=$code
    $result=Invoke-GuestPhase $config @{}
    if ($result.code -ne $code) { throw 'Setup response lost' }
}
Confirm-GuestCertificateValidation
foreach ($key in $views.Values) {
    if ($key.writes -ne 2 -or $key.value -ne 2) { throw 'Write drift' }
    $key.kind='String'
    Expect-Failure { Confirm-GuestCertificateValidation } '*strict*'
    $key.kind='DWord'
    $key.value=1
    Expect-Failure { Confirm-GuestCertificateValidation } '*strict*'
    $key.value=2
}
$env:CCP_CONFIG_CertificateValidationType='0'
try { Expect-Failure { Confirm-GuestCertificateValidation } '*override*' }
finally { Remove-Item Env:CCP_CONFIG_CertificateValidationType }
$views.Remove('Registry32')
Expect-Failure { Confirm-GuestCertificateValidation } '*Missing HPC*'
Write-Host 'PASS certificate validation in both simulated registry views, type, drift and override'
