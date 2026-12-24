# Controller-supplied values here are public. The keys, transport passwords
# and decrypted envelopes never pass through the controller or command line.
function Invoke-Run10Enrollment($Request) {
    if ($Request.Node -cne 'OPS01' -or $Request.Identity -ine 'HPCLAB\McmAdmin') { throw 'Wrong request owner.' }
    Set-McmPrivateFolder 'C:\Hpc08Media\LabInput'
    $data=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($Request|ConvertTo-Json -Compress -Depth 6)))
    $program=". 'C:\Program Files\Hpc08Agent\run10\LabEnrollment.ps1'; Invoke-Run10EnrollmentEngine ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('$data')) | ConvertFrom-Json) | ConvertTo-Json -Compress"
    $answer=& 'C:\Program Files\PowerShell\7\pwsh.exe' -NoProfile -NoLogo -NonInteractive -Command $program
    if ($LASTEXITCODE -ne 0 -or !$answer -or $answer -is [array]) { throw 'Lab enrollment failed.' }
    $answer | ConvertFrom-Json
}

function Invoke-Run10EnrollmentEngine($Request) {
    Set-StrictMode -Version Latest
    $ErrorActionPreference='Stop'
    $run=$Request.RunId
    $p=$Request.Payload
    if ($PSVersionTable.PSVersion -lt [version]'7.4' -or $env:COMPUTERNAME -cne 'OPS01' -or
        [Security.Principal.WindowsIdentity]::GetCurrent().Name -ine 'HPCLAB\McmAdmin' -or
        [IO.File]::ReadAllText('C:\Program Files\Hpc08Agent\run.txt') -cne $run -or
        $p.RootSha256 -cnotmatch '^[a-f0-9]{64}\z') { throw 'Wrong enrollment context.' }
    . "$PSScriptRoot\PrepareStation.ps1"
    . "$PSScriptRoot\..\sccm\Management\Hpc.Pki.ps1"
    $dir='C:\Hpc08Media\LabInput'
    $cluster=@{Name='HPC8364';Domain='hpc.test';Head='HN01';Computes=@('CN01','CN02');MinDays=30
        RootSha256=@($p.RootSha256);IssuerSha256=@($p.RootSha256)}
    if ($p.Mode -cin 'Request','Receive') {
        $slot=$p.Generation
        if ($slot -isnot [string] -or $slot -cnotin 'Probe','B','C','D','E') { throw 'Unexpected CSR generation.' }
        $file="$dir\$slot.req"
        $secret=if ($slot -eq 'C') { "$dir\C-request.xml" } else { "$dir\$slot.xml" }
        if ($p.Mode -ceq 'Request' -and ![IO.File]::Exists($secret)) {
            $password=New-Run10KeyPassword
            try { Export-Clixml -InputObject $password -LiteralPath $secret -NoClobber } finally { $password.Dispose() }
        }
        $password=Import-Clixml -LiteralPath $secret
        try {
            if ($p.Mode -ceq 'Request') {
                if (![IO.File]::Exists($file)) {
                    $null=New-HpcCertificateRequest -Cluster $cluster -RequestPath $file -KeyPassword $password
                } else { (Open-HpcRequestKey $cluster $file $password).Dispose() }
                return @{ready=$true;Generation=$slot;Csr=[Convert]::ToBase64String((Read-HpcPkiFile $file));RequestSha256=Get-HpcDigest $file}
            }
            if ($slot -eq 'Probe' -or (Get-HpcDigest $file) -cne $p.RequestSha256) { throw 'Unexpected response.' }
            $cert="$dir\$slot.cer"
            if (![IO.File]::Exists($cert)) { Write-HpcPkiFile $cert ([Convert]::FromBase64String($p.Der)) }
            $leaf=Complete-HpcCertificateRequest -Cluster $cluster -RequestPath $file -KeyPassword $password `
                -CertificatePath $cert -ExpectedLeafSha256 $p.Leaf -Source LabCA
            try {
                $out=@{ready=$true;Generation=$slot;Leaf=$leaf.LeafSha256.ToLowerInvariant();Thumbprint=$leaf.Thumbprint}
                if ($slot -eq 'C') {
                    if (![IO.File]::Exists("$dir\C.pfx")) {
                        Write-HpcPkiFile "$dir\C.pfx" $leaf.Pfx
                        Export-Clixml -InputObject $leaf.Password -LiteralPath "$dir\C.xml" -NoClobber
                    }
                    $check=Import-Clixml -LiteralPath "$dir\C.xml"
                    try {
                        $again=Import-HpcExternalCertificate $cluster "$dir\C.pfx" $check CA $p.Leaf -Source LabPfx
                        Clear-HpcGenerationSecret $again
                    } finally { $check.Dispose() }
                    $out.CFileSha256=Get-HpcDigest "$dir\C.pfx"
                }
                return $out
            } finally { Clear-HpcGenerationSecret $leaf }
        } finally { $password.Dispose() }
    }
    # Preinstallation of E is a separate, signed and per-device encrypted handoff.
    # Return bounded, repeatable slices of the ciphertext under the ARM output limit.
    $node=$p.Target
    if ($node -isnot [string] -or $node -cnotin 'HN01','CN01','CN02' -or $p.Mode -cne 'Preinstall' -or
        $p.OrderSigner -notmatch '^[a-f0-9]{40}\z' -or $p.OrderSignerSha256 -cnotmatch '^[a-f0-9]{64}\z' -or
        $p.Offset -notin (0..15) -or $p.Offset -isnot [long] -and $p.Offset -isnot [int]) { throw 'Invalid preinstallation.' }
    $path="$dir\$node.cer"
    if (![IO.File]::Exists($path)) { Write-HpcPkiFile $path ([Convert]::FromBase64String($p.RecipientDer)) }
    $recipient=Get-HpcTransportCertificate $path $p.RecipientSha256
    $signer=Get-Item -LiteralPath "Cert:\CurrentUser\My\$($p.OrderSigner)"
    try {
        if ((Get-HpcEnvelopeSha256 $signer) -ine $p.OrderSignerSha256 -or
            $recipient.Subject -cne "CN=Hpc10-Recipient-$node-$run") { throw 'Wrong E recipient or signer.' }
        $cipher="$dir\$node-E.cms"
        if (![IO.File]::Exists($cipher)) {
            if ($p.Offset -ne 0) { throw 'Expected initial encrypted preinstallation block.' }
            $password=Import-Clixml -LiteralPath "$dir\E.xml"
            try {
                $leaf=Complete-HpcCertificateRequest -Cluster $cluster -RequestPath "$dir\E.req" -KeyPassword $password `
                    -CertificatePath "$dir\E.cer" -ExpectedLeafSha256 $p.Leaf -Source LabCA
                try {
                    $order=@{RunId=$run;Node=$node;Action='PreinstallE';Leaf=$p.Leaf;Root=$p.RootSha256
                        Password=[Net.NetworkCredential]::new('',$leaf.Password).Password;Pfx=[Convert]::ToBase64String($leaf.Pfx)}
                    $message=Protect-HpcOrder $order $recipient $signer
                    Write-HpcPkiFile $cipher ([Text.Encoding]::ASCII.GetBytes($message))
                } finally { $order=$null;Clear-HpcGenerationSecret $leaf }
            } finally { $password.Dispose() }
        }
        $message=[Text.Encoding]::ASCII.GetString((Read-HpcPkiFile $cipher))
        $start=2000*$p.Offset
        if ($start -ge $message.Length -or $message.Length -gt 32000) { throw 'Invalid preinstallation length.' }
        @{ready=$true;Length=$message.Length;Offset=$p.Offset;Digest=Get-HpcDigest $cipher
            Block=$message.Substring($start,[math]::Min(2000,($message.Length-$start)))}
    } finally { $recipient.Dispose();$signer.Dispose() }
}
