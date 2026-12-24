# Windows PowerShell, SYSTEM on CA01. The isolated HTTP service publishes a
# single signed CRL. Private keys remain with the machine KSP throughout.
function Publish-Run10Crl($RunId,$Source,$Digest) {
    $site="HPC10-$RunId"
    $folder="C:\inetpub\$site"
    $file="$folder\$RunId.crl"
    if (!(Get-WindowsFeature Web-Static-Content).Installed) {
        $result=Install-WindowsFeature Web-Static-Content,Web-Scripting-Tools
        if (!$result.Success -or $result.RestartNeeded -eq 'Yes') { throw 'Static CRL service unavailable.' }
    }
    Import-Module WebAdministration
    $default=Get-Website -Name 'Default Web Site'
    if ($default) {
        if ($default.State -eq 'Started') { Stop-Website -Name 'Default Web Site' }
        Set-ItemProperty -LiteralPath 'IIS:\Sites\Default Web Site' -Name serverAutoStart -Value $false
    }
    if (Get-Website | Where-Object { $_.Name -notin 'Default Web Site',$site }) { throw 'Unexpected web server.' }
    $null=[IO.Directory]::CreateDirectory($folder)
    if ((Get-Item -LiteralPath $folder).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Indirect CRL path.' }
    Write-McmPinnedBytes $file ([IO.File]::ReadAllBytes($Source))
    if ((Get-FileHash -LiteralPath $file).Hash -ine $Digest) { throw 'Changed CRL.' }
    $config='<configuration><system.webServer><staticContent><remove fileExtension=".crl"/><mimeMap fileExtension=".crl" mimeType="application/pkix-crl"/></staticContent></system.webServer></configuration>'
    Write-McmPinnedBytes "$folder\web.config" ([Text.Encoding]::ASCII.GetBytes($config))
    if (!(Get-Website -Name $site)) {
        $null=New-Website -Name $site -IPAddress '10.77.0.5' -Port 80 -PhysicalPath $folder
    }
    if ((Get-Website -Name $site).PhysicalPath -ine $folder) { throw 'Unexpected CRL site.' }
    if ((Get-Website -Name $site).State -ne 'Started') { Start-Website -Name $site }
    if (!(Get-NetFirewallRule -Name $site -ErrorAction SilentlyContinue)) {
        $allowed='10.77.0.8','10.77.0.9','10.77.0.10','10.77.0.11','10.77.0.12'
        $null=New-NetFirewallRule -Name $site -DisplayName $site -Direction Inbound -Action Allow -Protocol TCP -LocalPort 80 -LocalAddress '10.77.0.5' -RemoteAddress $allowed
    }
}

function Invoke-Run10Authority($Request) {
    $run=$Request.RunId
    $machine=Get-CimInstance Win32_ComputerSystem
    if ($Request.Node -cne 'CA01' -or $Request.Identity -cne 'SYSTEM' -or $machine.Name -ine 'CA01' -or
        $machine.PartOfDomain -or $machine.DomainRole -ne 2 -or $run -cnotmatch '^[a-f0-9]{32}\z' -or
        !(Get-NetIPAddress -IPAddress '10.77.0.5') -or (Get-WindowsFeature ADCS-Cert-Authority).Installed) {
        throw 'Expected a fresh workgroup CA01.'
    }
    $directory="C:\Hpc08Media\Issuer-$run"
    Set-McmPrivateFolder $directory
    if ($Request.Payload.Mode -ceq 'Initialize') {
        $subject="CN=HPC10-$run"
        $ca=@(Get-ChildItem Cert:\LocalMachine\My | Where-Object Subject -CEQ $subject)
        if (!$ca.Count) {
            $ca=@(New-SelfSignedCertificate -Type Custom -Subject $subject -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA256 `
                -CertStoreLocation Cert:\LocalMachine\My -Provider 'Microsoft Software Key Storage Provider' -KeyExportPolicy NonExportable `
                -KeyUsage CertSign,CRLSign -TextExtension @('2.5.29.19={critical}{text}ca=1&pathlength=0') `
                -NotBefore (Get-Date).AddMinutes(-10) -NotAfter (Get-Date).AddDays(90))
        }
        if ($ca.Count -ne 1 -or !$ca[0].HasPrivateKey -or !$ca[0].Extensions['2.5.29.19'].CertificateAuthority) {
            throw 'Missing or ambiguous lab root.'
        }
        return @{ready=$true;Der=[Convert]::ToBase64String($ca[0].RawData)}
    }
    $data=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($Request|ConvertTo-Json -Compress -Depth 6)))
    $program=". 'C:\Program Files\Hpc08Agent\run10\LabCaEngine.ps1'; Invoke-Run10CaEngine ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('$data')) | ConvertFrom-Json) | ConvertTo-Json -Compress"
    $answer=& 'C:\Program Files\PowerShell\7\pwsh.exe' -NoProfile -NoLogo -NonInteractive -Command $program
    if ($LASTEXITCODE -ne 0 -or !$answer -or $answer -is [array]) { throw 'Lab signing failed.' }
    $record=$answer | ConvertFrom-Json
    if ($Request.Payload.Mode -ceq 'RevokeProbe') { Publish-Run10Crl $run "$directory\$run.crl" $record.CrlSha256 }
    $record
}
