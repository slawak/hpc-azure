# Local only. No CertSvc, real registry, certificate stores or network.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../src/guest/Authority.ps1"
function Assert-True($ok,$note) { if (!$ok) { throw $note } }
function Expect-Error([scriptblock]$Block,$Pattern) {
    try { & $Block } catch { if ($_.Exception.Message -like $Pattern) { return }; throw }
    throw "Expected $Pattern"
}

$cfg=@{lab_id='hpcad8364-1234abcd';node='DC01';domain_fqdn='hpc.test';domain_netbios='HPCLAB';ca_thumbprint=''}
$workgroup=@{Name='CA01';PartOfDomain=$false;DomainRole=2}
Assert-WorkgroupCa $workgroup '10.77.0.5'
$workgroup.PartOfDomain=$true
Expect-Error { Assert-WorkgroupCa $workgroup '10.77.0.5' } '*workgroup*'
$standalone=$cfg.Clone()
$standalone.node='CA01'
Assert-True ((Get-AuthorityPlan $standalone).ConfigString -ceq 'CA01\HPC8364-hpcad8364-1234abcd') 'Wrong workgroup CA'
$standalonePlan=Get-AuthorityPlan $standalone
Assert-True ($standalonePlan.CaSettings.CRLPublicationURLs.Count -eq 1 -and
    $standalonePlan.CaSettings.CRLPublicationURLs[0] -eq "1:$($standalonePlan.CrlPath)") 'CA01 local publication only'
$plan=Get-AuthorityPlan $cfg
Assert-True ($plan.ConfigString -ceq 'DC01\HPC8364-hpcad8364-1234abcd') 'Wrong local CA name'
Assert-True ($plan.Cdp -ceq 'file:///C:/ProgramData/Hpc8364Lab/pki/HPC8364-hpcad8364-1234abcd.crl') 'Wrong CDP'
Assert-True ($plan.CaSettings.CRLPublicationURLs.Count -eq 2 -and
    $plan.CaSettings.CRLPublicationURLs[0] -eq "1:$($plan.CrlPath)" -and
    $plan.CaSettings.CRLPublicationURLs[1] -eq "2:$($plan.Cdp)" -and
    $plan.CaSettings.CACertPublicationURLs.Count -eq 1 -and $plan.CaSettings.CACertPublicationURLs[0] -like '1:C:\*') 'Unexpected publishing'
Assert-True ($plan.CaSettings.CRLDeltaPeriodUnits -eq 0 -and $plan.CaSettings.CRLPeriodUnits -eq 7 -and
    $plan.CaSettings.ValidityPeriodUnits -eq 59 -and $plan.CaSettings.ValidityPeriod -eq 'Days') 'Wrong validity'
Assert-True ($plan.PolicySettings.RequestDisposition -eq 0x101 -and
    ($plan.PolicySettings.EnableRequestExtensionList -join ',') -ceq
    '2.5.29.14,2.5.29.15,2.5.29.17,2.5.29.19,2.5.29.37') 'Bad pending or signed request policy'
foreach ($field in 'node','domain_fqdn','domain_netbios','lab_id') {
    $changed=$cfg.Clone()
    $changed[$field]='bad/path'
    Expect-Error { Get-AuthorityPlan $changed } '*target*'
}
foreach ($flags in 0,0x483AB,0x40000,0xCAFEF) {
    $result=Get-AuthorityEditMask $flags
    Assert-True (($result -band 0x482A9) -eq 0 -and ($result -band 0x146) -eq 0x146 -and
        (Get-AuthorityEditMask $result) -eq $result) 'Unsafe policy flags'
}

$key=[pscustomobject]@{values=@{};kinds=@{};writes=0}
$key | Add-Member ScriptMethod SetValue {param($Name,$Value,$Kind)
    $this.values[$Name]=$Value; $this.kinds[$Name]=$Kind; $this.writes++
}
$key | Add-Member ScriptMethod GetValue {param($Name) return ,$this.values[$Name]}
$key | Add-Member ScriptMethod GetValueKind {param($Name) $this.kinds[$Name]}
foreach ($settings in $plan.PolicySettings,$plan.CaSettings) {
    Confirm-AuthorityConfiguration -Key $key -Settings $settings -Initialize
    $writes=$key.writes
    Confirm-AuthorityConfiguration -Key $key -Settings $settings
    Assert-True ($key.writes -eq $writes) 'Read-only settings check wrote data'
}
$key.values.RequestDisposition=1
Expect-Error { Confirm-AuthorityConfiguration $key $plan.PolicySettings } '*RequestDisposition*'
$key.values.CRLPublicationURLs=@('2:http://example.invalid/unwanted')
Expect-Error { Confirm-AuthorityConfiguration $key $plan.CaSettings } '*CRLPublicationURLs*'

# Fixture CA in memory and public files only. A receipt must bind it to this lab.
$work=Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$null=New-Item -ItemType Directory -Path $work
$plan.Directory=$work
$plan.RootPath=Join-Path $work 'root.cer'
$plan.Receipt=Join-Path $work 'authority.json'
$plan.CrlPath=Join-Path $work 'fixture.crl'
$state=@{published=0;valid=$false;changes=0}
$rsa=[Security.Cryptography.RSA]::Create(3072)
try {
    $request=[Security.Cryptography.X509Certificates.CertificateRequest]::new(
        "CN=$($plan.Name)",$rsa,[Security.Cryptography.HashAlgorithmName]::SHA256,
        [Security.Cryptography.RSASignaturePadding]::Pkcs1)
    $request.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509BasicConstraintsExtension]::new(
        $true,$true,0,$true))
    $request.CertificateExtensions.Add([Security.Cryptography.X509Certificates.X509KeyUsageExtension]::new(
        'KeyCertSign,CrlSign',$true))
    $root=$request.CreateSelfSigned([datetimeoffset]::UtcNow.AddMinutes(-1),[datetimeoffset]::UtcNow.AddYears(2))
    $thumb=$root.Thumbprint
    $public=[Convert]::ToBase64String($root.RawData)
    # Scope the store mock to this call. The private key never leaves memory.
    $actual = & {
        function Get-Item { param($LiteralPath) return $root }
        Get-AuthorityCertificate $plan $thumb
    }
    Assert-True ($actual -ceq $public) 'Unexpected public certificate bytes'
    function Get-AuthorityPlan { param($Config) return $script:plan.PSObject.Copy() }
    function Assert-AuthorityHost { param($Config) }
    function Get-Service { param($Name) return @{Status='Running'} }
    function Confirm-AuthorityPolicy { param($Plan) return $thumb }
    function Get-AuthorityCertificate { param($Plan,$Thumbprint) return $public }
    function Install-AuthorityRoot {
        param($Config,$Plan)
        $state.changes++
        [IO.File]::WriteAllBytes($Plan.RootPath,[Convert]::FromBase64String($public))
        @{lab=$Config.lab_id;completed=$true;name=$Plan.Name;thumbprint=$thumb} |
            ConvertTo-Json | Set-Content -LiteralPath $Plan.Receipt -Encoding ascii
    }
    function Test-AuthorityCrl { param($Info) return $state.valid }
    function Publish-LabCaCrl {
        param($Info)
        $state.published++
        $state.valid=$true
        [IO.File]::WriteAllBytes($Info.CrlPath,[byte[]]@(1,2,3))
    }
    foreach ($attempt in 1,2) {
        $response=Invoke-LabAuthority CaInstall $cfg
        Assert-True ($response.der -ceq $public -and $response.thumbprint -eq $thumb -and $state.changes -eq 1) 'Unsafe repeat install'
    }
    Expect-Error { Invoke-LabAuthority CaCheck $cfg } '*changed pin*'
    $cfg.ca_thumbprint='D'*40
    Expect-Error { Invoke-LabAuthority CaInstall $cfg } '*changed pin*'
    $cfg.ca_thumbprint=$thumb
    Assert-True ((Invoke-LabAuthority CaCheck $cfg).der -ceq $public) 'Pinned root failed'
    foreach ($attempt in 1,2) {
        $response=Invoke-LabAuthority CaCrl $cfg
        Assert-True ($response.der -ceq 'AQID' -and $state.published -eq 1) 'CRL publishing or reuse failed'
    }
    [IO.File]::WriteAllBytes($plan.RootPath,[byte[]]@(0))
    Expect-Error { Invoke-LabAuthority CaCheck $cfg } '*changed*'
    Set-Content -LiteralPath $plan.Receipt -Value '{"completed":false,"lab":"other"}'
    Expect-Error { Invoke-LabAuthority CaInstall $cfg } '*receipt*'
    Write-Host 'PASS standalone CA plan, pending policy, allowlist, receipt, public DER, pin and simulated CRL reuse'
} finally {
    $rsa.Dispose()
    Remove-Item -LiteralPath $work -Recurse -Force
}
