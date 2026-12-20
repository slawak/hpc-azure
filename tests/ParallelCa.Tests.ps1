# Exercise the real thread boundary with a private fixture that has no Azure client.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = [IO.Directory]::CreateTempSubdirectory('parallel-ca-').FullName
try {
    Copy-Item "$PSScriptRoot/../src" "$root/src" -Recurse
    Set-Content "$root/src/Azure.ps1" @'
function Invoke-GuestCommand($Context,$Node,$Config) {
    if (!$Context.PreparingCa -or $Node -ne 'DC01' -or $Config.action -ne 'PkiAudit') { throw 'Unexpected target' }
    if ($Context.Credentials.Count -ne 1) { throw 'Overbroad credential access' }
    Set-Content "$($Context.Directory)/started" 'audit'
    while (!(Test-Path "$($Context.Directory)/release")) { Start-Sleep -Milliseconds 50 }
    throw 'simulated audit failure'
}
'@
    . "$root/src/Workflow.ps1"
    $state = @{phase='installing';certificate_mode='SelfSigned';machines='fixture';subscription='sub'
        group='group';identity='head';sql='sql';lab='lab';certs=@{}}
    $ctx = @{Directory=$root; Journal=$state; Credentials=@{pfx_password='fixture';job_password='excluded'}
        Lab=@{private_ips=@{CA01='10.77.0.5'};lab_id='lab';sql_fqdn='sql';sql_admin='admin'
            sql_private_ip='10.77.1.10';head_principal_id='head';admin_user='admin'
            domain_fqdn='hpc.test';domain_netbios='HPCLAB'}}
    Save-LabJournal $ctx
    $worker = Start-LabCaPreparation $ctx
    try {
        for ($i=0; $i -lt 200 -and !(Test-Path "$root/ca/started"); $i++) {
            if ($worker.State -eq 'Failed') { Receive-Job $worker }
            Start-Sleep -Milliseconds 50
        }
        if (!(Test-Path "$root/ca/started")) { throw 'Missing concurrent audit' }
        Set-LabPhase $ctx v1
        Set-Content "$root/ca/release" 'continue'
        $messages = @(Complete-LabCaPreparation $worker 3>&1)
        if (($messages -join ' ') -notlike '*simulated audit failure*') { throw 'Worker failure lost' }
        $main = Get-Content -Raw "$root/state.json" | ConvertFrom-Json -AsHashtable
        $caState = Get-Content -Raw "$root/ca/state.json" | ConvertFrom-Json -AsHashtable
        if ($main.phase -ne 'v1' -or $main['pki'] -or $caState.pki.probeState -ne 'started') {
            throw 'Worker affected self-signed journal'
        }
        $state.machines = 'replacement'
        try { $null = Open-LabCaContext $ctx; throw 'Accepted different VMs' }
        catch { if ($_.Exception.Message -notlike '*Foreign CA journal*') { throw } }
    } finally {
        if (Get-Job -Id $worker.Id -ErrorAction SilentlyContinue) { Remove-Job $worker -Force }
    }
    Write-Host 'PASS concurrent CA worker, isolated journals, failure reporting and VM binding'
} finally { Remove-Item -LiteralPath $root -Recurse -Force }
