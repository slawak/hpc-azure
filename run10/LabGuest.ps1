# Windows PowerShell. These entry points are embedded in fixed, run-bound VM actions.
function Assert-Run10MicrosoftInstaller($Path) {
    $file=Get-Item -LiteralPath $Path -Force
    if ($file.PSIsContainer -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Unexpected installer.' }
    $sig=Get-AuthenticodeSignature -LiteralPath $Path
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch '(^|, )O=Microsoft Corporation(,|$)') {
        throw 'Microsoft installer signature required.'
    }
}

function Invoke-Run10Installer($Path,$Arguments) {
    $p=Start-Process -FilePath $Path -ArgumentList $Arguments -PassThru
    try {
        if (!$p.WaitForExit(1800000) -or $p.ExitCode -ne 0) { throw 'Installation did not complete cleanly.' }
    } finally { $p.Dispose() }
}

function Install-Run10Tools($Request) {
    if ($Request.Node -cnotin 'CA01','OPS01' -or $Request.Identity -cne 'SYSTEM') { throw 'Wrong tools target.' }
    $exe='C:\Program Files\PowerShell\7\pwsh.exe'
    if (!(Test-Path -LiteralPath $exe)) {
        # https://github.com/PowerShell/PowerShell/releases/tag/v7.4.13
        $digest='B5C32EC7902748648624F97C70A6D5637D93E9DB4F21F9713868D7933E419EFB'
        Set-McmPrivateFolder 'C:\Hpc08Media'
        $msi='C:\Hpc08Media\PowerShell-7.4.13-win-x64.msi'
        $uri='https://github.com/PowerShell/PowerShell/releases/download/v7.4.13/PowerShell-7.4.13-win-x64.msi'
        if (!(Test-Path -LiteralPath $msi)) {
            $tmp="$msi.$([guid]::NewGuid().ToString('N'))"
            try {
                Invoke-WebRequest -UseBasicParsing -Uri $uri -MaximumRedirection 3 -TimeoutSec 600 -OutFile $tmp
                if ((Get-FileHash -LiteralPath $tmp).Hash -cne $digest) { throw 'Unexpected MSI download.' }
                [IO.File]::Move($tmp,$msi)
            } finally { [IO.File]::Delete($tmp) }
        }
        if ((Get-FileHash -LiteralPath $msi).Hash -cne $digest) { throw 'PowerShell MSI drift.' }
        Assert-Run10MicrosoftInstaller $msi
        Invoke-Run10Installer "$env:SystemRoot\System32\msiexec.exe" "/i $msi /qn /norestart USE_MU=0 ENABLE_MU=0"
    }
    Assert-Run10MicrosoftInstaller $exe
    $v=& $exe -NoProfile -NonInteractive -Command '$PSVersionTable.PSVersion.ToString()'
    if ($LASTEXITCODE -or $v -is [array] -or [version]$v -lt [version]'7.4.13') { throw 'Missing supported PowerShell.' }
    [pscustomobject]@{ready=$true;Version=$v;RunId=$Request.RunId;Node=$Request.Node}
}

function New-Run10Signers($Request) {
    if ($Request.Node -cne 'OPS01' -or $Request.Identity -ine 'HPCLAB\McmAdmin') { throw 'Wrong signer account.' }
    # Site's own version of ConsoleSetup, from the approved H08 server.
    # https://learn.microsoft.com/en-us/intune/configmgr/core/servers/deploy/install/install-consoles
    if (!$env:SMS_ADMIN_UI_PATH) {
        $setup='\\CM01.hpc.test\SMS_H08\tools\ConsoleSetup\ConsoleSetup.exe'
        Assert-Run10MicrosoftInstaller $setup
        Invoke-Run10Installer $setup '/q "TargetDir=C:\Program Files\ConfigMgr Console" DefaultSiteServerName=CM01.hpc.test'
        $env:SMS_ADMIN_UI_PATH=[Environment]::GetEnvironmentVariable('SMS_ADMIN_UI_PATH','Machine')
    }
    if (!$env:SMS_ADMIN_UI_PATH -or !(Test-Path -LiteralPath "$env:SMS_ADMIN_UI_PATH\..\ConfigurationManager.psd1")) {
        throw 'Missing Configuration Manager console.'
    }
    $keys=@{}
    foreach ($role in 'Code','Order','Build') {
        $subject="CN=Hpc10-$role-$($Request.RunId)"
        $certs=@(Get-ChildItem Cert:\CurrentUser\My | Where-Object Subject -ceq $subject)
        if (!$certs.Count) {
            $opts=@{Subject=$subject;CertStoreLocation='Cert:\CurrentUser\My';NotAfter=(Get-Date).AddDays(7)
                KeyExportPolicy='NonExportable';HashAlgorithm='SHA256';KeyLength=2048}
            switch ($role) {
                Code { $opts.Type='CodeSigningCert' }
                Order {
                    $opts.Type='Custom';$opts.KeyUsage='DigitalSignature'
                    $opts.TextExtension=@('2.5.29.37={text}1.3.6.1.4.1.311.10.3.12')
                }
                Build { $opts.Type='DocumentEncryptionCertLegacyCsp' }
            }
            $certs=@(New-SelfSignedCertificate @opts)
        }
        if ($certs.Count -ne 1 -or !$certs[0].HasPrivateKey -or $certs[0].NotAfter -le (Get-Date).AddDays(2)) {
            throw 'Invalid local signing or transport identity.'
        }
        $keys[$role]=$certs[0]
    }
    if ($Request.Payload.Kind -ceq 'Transport') {
        return [pscustomobject]@{ready=$true;RunId=$Request.RunId;BuildDer=[Convert]::ToBase64String($keys.Build.RawData)}
    }
    if ($Request.Payload.Kind -cne 'Signing') { throw 'Wrong key request.' }
    $sha=[Security.Cryptography.SHA256]::Create()
    try {
        [pscustomobject]@{
            ready=$true;RunId=$Request.RunId;CodeSigner=$keys.Code.Thumbprint;OrderSigner=$keys.Order.Thumbprint
            OrderSignerSha256=[BitConverter]::ToString($sha.ComputeHash($keys.Order.RawData)).Replace('-','').ToLowerInvariant()
            CodeDer=[Convert]::ToBase64String($keys.Code.RawData)
        }
    } finally { $sha.Dispose() }
}

function Install-Run10Publisher($Request) {
    if ($Request.Node -cnotin 'CL01','HN01','CN01','CN02','OPS01' -or $Request.Identity -cne 'SYSTEM' -or
        $Request.Payload.TrustLabSigner -isnot [bool] -or !$Request.Payload.TrustLabSigner) { throw 'Invalid trust target.' }
    $cert=[Security.Cryptography.X509Certificates.X509Certificate2]::new([Convert]::FromBase64String($Request.Payload.PublicDer))
    try {
        if ($cert.Subject -cne "CN=Hpc10-Code-$($Request.RunId)") { throw 'Foreign code signer.' }
    } finally { $cert.Dispose() }
    Install-McmPublisher $Request
}

function Start-Run10Build($Request) {
    if ($Request.Node -cne 'OPS01' -or $Request.Identity -ine 'HPCLAB\McmAdmin') { throw 'Wrong builder.' }
    $data=Read-GuestEnvelope $Request.Payload.Envelope $Request.Payload.Recipient -CurrentUser
    try {
        $policy=$data.Policy
        if ($policy.RunId -cne $Request.RunId -or $policy.SourceRoot -cne '\\CM01.hpc.test\HpcPackages$') { throw 'Wrong build.' }
        . 'C:\Program Files\Hpc08Agent\run10\PrepareStation.ps1'
        $inputDir='C:\Hpc08Media\LabInput'
        $file="$inputDir\Station.json"
        Write-HpcOnce $file $policy
        $options=@{
            InputDirectory=$inputDir;InputSha256=Get-HpcDigest $file;RunId=$Request.RunId
            MediaPath='C:\Hpc08Media\media\v8364.zip'
            SetupCredential=[pscredential]::new('HPCLAB\hpcsetup',$data.setup_password)
            JobCredential=[pscredential]::new('HPCLAB\hpcjob',$data.job_password)
        }
        Initialize-Run10Station @options
    } finally {
        foreach ($field in $data.PSObject.Properties) {
            if ($field.Value -is [securestring]) { $field.Value.Dispose() }
        }
    }
}
