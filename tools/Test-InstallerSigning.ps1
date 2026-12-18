Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'New-InstallerPayload.ps1')
. (Join-Path $PSScriptRoot 'TestFixtures\InstallerBundle.ps1')

$repoRoot = Split-Path $PSScriptRoot -Parent
$testRoot = Join-Path $repoRoot ('out\installer-signing-test-' + [Guid]::NewGuid().ToString('N'))
$project = Join-Path $repoRoot 'installer\AutoBIMFusion.Installer.wixproj'
$source = New-InstallerTestBundle -Root $testRoot -Year 2026
$payload = Join-Path $testRoot 'AutoBIMFusion.bundle'

# Add a real Microsoft-signed managed DLL to verify third-party valid signatures are preserved.
$msDllSource = Join-Path ([Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()) 'System.Xml.Linq.dll'
$msOriginalSig = Get-AuthenticodeSignature -LiteralPath $msDllSource
if ($msOriginalSig.Status -ne [System.Management.Automation.SignatureStatus]::Valid) {
    throw "Expected valid Microsoft signature on '$msDllSource', got $($msOriginalSig.Status)."
}
Copy-Item -LiteralPath $msDllSource -Destination (Join-Path $source 'Contents\System.Xml.Linq.dll')

$savedEnv = @{
    AUTOBIMFUSION_SIGN_THUMBPRINT    = $env:AUTOBIMFUSION_SIGN_THUMBPRINT
    AUTOBIMFUSION_SIGN_PFX           = $env:AUTOBIMFUSION_SIGN_PFX
    AUTOBIMFUSION_SIGN_PFX_PASSWORD  = $env:AUTOBIMFUSION_SIGN_PFX_PASSWORD
    AUTOBIMFUSION_SIGN_TIMESTAMP_URL = $env:AUTOBIMFUSION_SIGN_TIMESTAMP_URL
}
$tempPfxThumbprint = $null

function Invoke-SigningBuild {
    param(
        [string]$Name,
        [string]$Configuration = 'ReleaseA26',
        [string[]]$ExtraArgs = @()
    )

    $dir = Join-Path $testRoot $Name
    if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force }
    [void](New-InstallerPayload -SourceBundle $source -Destination $payload -Version '1.0.0' -Year 2026)

    $out = & dotnet build $project -c $Configuration --nologo -p:Platform=x64 -p:SkipInstallerDependencyBuild=true `
        "-p:PayloadDir=$payload" "-p:OutputPath=$dir\bin\" "-p:IntermediateOutputPath=$dir\obj\" `
        "-p:PublishMsiDir=$dir\pub\" @ExtraArgs 2>&1
    return @{
        ExitCode   = $LASTEXITCODE
        Output     = ($out -join "`n")
        BinMsiPath = Join-Path $dir 'bin\en-US\AutoBIMFusion-AutoCAD2026.msi'
        MsiPath    = Join-Path $dir 'pub\AutoBIMFusion-AutoCAD2026-1.0.0.msi'
    }
}

function Assert-Signed {
    param([string]$Path, [string]$Thumbprint)

    $sig = Get-AuthenticodeSignature -LiteralPath $Path
    if ($null -eq $sig.SignerCertificate -or $sig.SignerCertificate.Thumbprint -ne $Thumbprint -or
        $sig.Status -in @('NotSigned', 'HashMismatch')) {
        throw "Invalid signature for '$Path': Status=$($sig.Status), Msg=$($sig.StatusMessage)"
    }
}

function Assert-PreservedMicrosoftSignature {
    param([string]$Path, [string]$ExpectedThumbprint)

    $sig = Get-AuthenticodeSignature -LiteralPath $Path
    if ($sig.Status -ne [System.Management.Automation.SignatureStatus]::Valid -or
        $null -eq $sig.SignerCertificate -or
        $sig.SignerCertificate.Thumbprint -ne $ExpectedThumbprint) {
        throw "Third-party Microsoft signature was altered on '$Path': Status=$($sig.Status), Thumbprint=$($sig.SignerCertificate.Thumbprint)"
    }
}

try {
    foreach ($key in $savedEnv.Keys) { Set-Item -Path "Env:$key" -Value '' }

    # 1. No certificate, RequireSigning=false -> ABF0001 warning, unsigned MSI & payload DLL.
    $r1 = Invoke-SigningBuild -Name 'sc1'
    if ($r1.ExitCode -ne 0) { throw "Scenario 1 failed: $($r1.Output)" }
    if ($r1.Output -notlike '*warning ABF0001*') { throw "Scenario 1 missing ABF0001: $($r1.Output)" }
    if ((Get-AuthenticodeSignature -LiteralPath $r1.MsiPath).Status -ne 'NotSigned') { throw 'Scenario 1 MSI was signed.' }
    if ((Get-AuthenticodeSignature -LiteralPath (Join-Path $payload 'Contents\2026\AutoBIMFusion.dll')).Status -ne 'NotSigned') {
        throw 'Scenario 1 payload DLL was signed.'
    }

    # 2. No certificate, RequireSigning=true -> fails with hint.
    $r2 = Invoke-SigningBuild -Name 'sc2' -ExtraArgs @('-p:RequireSigning=true')
    if ($r2.ExitCode -eq 0) { throw 'Scenario 2 succeeded despite RequireSigning=true.' }
    if ($r2.Output -notlike '*AUTOBIMFUSION_SIGN_THUMBPRINT*') { throw "Scenario 2 missing hint: $($r2.Output)" }

    # 3. Conflicting RequireSigning=true + SkipSigning=true -> fails.
    $r3 = Invoke-SigningBuild -Name 'sc3' -ExtraArgs @('-p:RequireSigning=true', '-p:SkipSigning=true')
    if ($r3.ExitCode -eq 0) { throw 'Scenario 3 succeeded despite RequireSigning=true + SkipSigning=true.' }

    # 4. Thumbprint signing -> signs plugin DLL, preserves Microsoft DLL, signs bin & pub MSI, embedded DLLs valid.
    $cert = & (Join-Path $PSScriptRoot 'New-SelfSignedCodeSignCert.ps1') -SkipUserEnv
    $env:AUTOBIMFUSION_SIGN_THUMBPRINT = $cert.Thumbprint
    $r4 = Invoke-SigningBuild -Name 'sc4'
    if ($r4.ExitCode -ne 0) { throw "Scenario 4 failed: $($r4.Output)" }
    Assert-Signed -Path (Join-Path $payload 'Contents\2026\AutoBIMFusion.dll') -Thumbprint $cert.Thumbprint
    Assert-PreservedMicrosoftSignature -Path (Join-Path $payload 'Contents\2026\System.Xml.Linq.dll') -ExpectedThumbprint $msOriginalSig.SignerCertificate.Thumbprint
    Assert-Signed -Path $r4.BinMsiPath -Thumbprint $cert.Thumbprint
    Assert-Signed -Path $r4.MsiPath -Thumbprint $cert.Thumbprint

    $extractDir = Join-Path $testRoot 'sc4-extract'
    $proc = Start-Process -FilePath 'msiexec.exe' -ArgumentList @('/a', $r4.MsiPath, '/qn', "TARGETDIR=$extractDir") -Wait -PassThru -NoNewWindow
    if ($proc.ExitCode -ne 0) { throw "Scenario 4 msiexec /a extraction failed with exit code $($proc.ExitCode)." }
    $extractedPluginDll = Get-ChildItem -LiteralPath $extractDir -Recurse -Filter 'AutoBIMFusion.dll' -File | Select-Object -First 1
    $extractedMsDll = Get-ChildItem -LiteralPath $extractDir -Recurse -Filter 'System.Xml.Linq.dll' -File | Select-Object -First 1
    if ($null -eq $extractedPluginDll -or $null -eq $extractedMsDll) { throw 'Scenario 4 extracted MSI missing expected DLLs.' }
    Assert-Signed -Path $extractedPluginDll.FullName -Thumbprint $cert.Thumbprint
    Assert-PreservedMicrosoftSignature -Path $extractedMsDll.FullName -ExpectedThumbprint $msOriginalSig.SignerCertificate.Thumbprint

    # 5. PFX signing + -p:SignPfx overrides ambient AUTOBIMFUSION_SIGN_THUMBPRINT + wrong password fails.
    $pfxCert = New-SelfSignedCertificate -Type CodeSigningCert -Subject 'CN=AutoBIMFusion PFX Test' `
        -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 -CertStoreLocation 'Cert:\CurrentUser\My' `
        -NotAfter (Get-Date).AddDays(7)
    $tempPfxThumbprint = $pfxCert.Thumbprint
    $pfxPath = Join-Path $testRoot 'test.pfx'
    $pfxPass = 'TestPfxPass!2026'
    $secPass = ConvertTo-SecureString -String $pfxPass -Force -AsPlainText
    [void](Export-PfxCertificate -Cert $pfxCert -FilePath $pfxPath -Password $secPass)
    Remove-Item -LiteralPath "Cert:\CurrentUser\My\$tempPfxThumbprint"

    $env:AUTOBIMFUSION_SIGN_PFX_PASSWORD = $pfxPass
    $r5 = Invoke-SigningBuild -Name 'sc5' -ExtraArgs @("-p:SignPfx=$pfxPath")
    if ($r5.ExitCode -ne 0) { throw "Scenario 5 failed: $($r5.Output)" }
    Assert-Signed -Path (Join-Path $payload 'Contents\2026\AutoBIMFusion.dll') -Thumbprint $tempPfxThumbprint
    Assert-Signed -Path $r5.MsiPath -Thumbprint $tempPfxThumbprint

    $env:AUTOBIMFUSION_SIGN_PFX_PASSWORD = 'WrongPassword!'
    $r5bad = Invoke-SigningBuild -Name 'sc5-badpass' -ExtraArgs @("-p:SignPfx=$pfxPath")
    if ($r5bad.ExitCode -eq 0) { throw 'Scenario 5 wrong PFX password succeeded unexpectedly.' }
    $env:AUTOBIMFUSION_SIGN_PFX_PASSWORD = ''

    # 6. SkipSigning=true with cert set -> both payload DLL and MSI are NotSigned.
    $r6 = Invoke-SigningBuild -Name 'sc6' -ExtraArgs @('-p:SkipSigning=true')
    if ($r6.ExitCode -ne 0) { throw "Scenario 6 failed: $($r6.Output)" }
    if ((Get-AuthenticodeSignature -LiteralPath (Join-Path $payload 'Contents\2026\AutoBIMFusion.dll')).Status -ne 'NotSigned') {
        throw 'Scenario 6 expected NotSigned payload DLL.'
    }
    if ((Get-AuthenticodeSignature -LiteralPath $r6.MsiPath).Status -ne 'NotSigned') { throw 'Scenario 6 expected NotSigned MSI.' }

    # 7. DebugA26 (unsigned by default, signed with RequireSigning=true) & headless (CoreConsoleDiagnostics=true skips MSI).
    $r7dbg = Invoke-SigningBuild -Name 'sc7-dbg' -Configuration 'DebugA26'
    if ($r7dbg.ExitCode -ne 0) { throw "Scenario 7 DebugA26 failed: $($r7dbg.Output)" }
    if ((Get-AuthenticodeSignature -LiteralPath $r7dbg.MsiPath).Status -ne 'NotSigned') { throw 'Scenario 7 DebugA26 MSI should be unsigned by default.' }

    $r7dbgReq = Invoke-SigningBuild -Name 'sc7-dbg-req' -Configuration 'DebugA26' -ExtraArgs @('-p:RequireSigning=true')
    if ($r7dbgReq.ExitCode -ne 0) { throw "Scenario 7 DebugA26 RequireSigning failed: $($r7dbgReq.Output)" }
    Assert-Signed -Path (Join-Path $payload 'Contents\2026\AutoBIMFusion.dll') -Thumbprint $cert.Thumbprint
    Assert-Signed -Path $r7dbgReq.MsiPath -Thumbprint $cert.Thumbprint

    $r7headless = Invoke-SigningBuild -Name 'sc7-headless' -ExtraArgs @('-p:CoreConsoleDiagnostics=true')
    if ($r7headless.ExitCode -ne 0) { throw "Scenario 7 headless failed: $($r7headless.Output)" }
    if (Test-Path -LiteralPath $r7headless.MsiPath) { throw 'Scenario 7 headless produced an MSI.' }

    # 8. Empty directory error in Sign-AuthenticodeFiles.ps1 under StrictMode.
    $emptyDir = Join-Path $testRoot 'empty-dir'
    New-Item -ItemType Directory -Path $emptyDir -Force | Out-Null
    $emptyFailed = $false
    try { & (Join-Path $PSScriptRoot 'Sign-AuthenticodeFiles.ps1') -Directory $emptyDir }
    catch {
        $emptyFailed = ($_.Exception.Message -like '*No target files specified or found to sign.*')
        if (-not $emptyFailed) { throw "Scenario 8 unexpected error: $($_.Exception.Message)" }
    }
    if (-not $emptyFailed) { throw 'Scenario 8 empty directory did not throw expected error.' }

    # 9. Combined Release signing -> signs all 9 years' DLLs, preserves Microsoft DLL in 2026, signs bin/pub MSI, extracted DLLs valid.
    $combinedDir = Join-Path $testRoot 'sc9-combined'
    $combinedPayload = Join-Path $testRoot 'combined-payload\AutoBIMFusion.bundle'
    $yearBundles = @{}
    foreach ($year in 2019..2027) {
        $yearBundles[$year] = New-InstallerTestBundle -Root $combinedDir -Year $year
    }
    Copy-Item -LiteralPath $msDllSource -Destination (Join-Path $yearBundles[2026] 'Contents\System.Xml.Linq.dll')
    [void](New-CombinedInstallerPayload -YearBundles $yearBundles -Destination $combinedPayload -Version '1.0.0')

    $r9Out = & dotnet build $project -c Release --nologo -p:Platform=x64 -p:SkipInstallerDependencyBuild=true `
        "-p:PayloadDir=$combinedPayload" "-p:OutputPath=$combinedDir\bin\" "-p:IntermediateOutputPath=$combinedDir\obj\" `
        "-p:PublishMsiDir=$combinedDir\pub\" 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Scenario 9 combined Release signing failed: $($r9Out -join "`n")" }

    $r9BinMsi = Join-Path $combinedDir 'bin\en-US\AutoBIMFusion.msi'
    $r9PubMsi = Join-Path $combinedDir 'pub\AutoBIMFusion-1.0.0.msi'
    Assert-Signed -Path (Join-Path $combinedPayload 'Contents\2019\AutoBIMFusion.dll') -Thumbprint $cert.Thumbprint
    Assert-Signed -Path (Join-Path $combinedPayload 'Contents\2027\AutoBIMFusion.dll') -Thumbprint $cert.Thumbprint
    Assert-PreservedMicrosoftSignature -Path (Join-Path $combinedPayload 'Contents\2026\System.Xml.Linq.dll') -ExpectedThumbprint $msOriginalSig.SignerCertificate.Thumbprint
    Assert-Signed -Path $r9BinMsi -Thumbprint $cert.Thumbprint
    Assert-Signed -Path $r9PubMsi -Thumbprint $cert.Thumbprint

    $r9Extract = Join-Path $testRoot 'sc9-extract'
    $proc = Start-Process -FilePath 'msiexec.exe' -ArgumentList @('/a', $r9PubMsi, '/qn', "TARGETDIR=$r9Extract") -Wait -PassThru -NoNewWindow
    if ($proc.ExitCode -ne 0) { throw "Scenario 9 msiexec /a extraction failed with exit code $($proc.ExitCode)." }
    $ext2019 = Get-ChildItem -LiteralPath $r9Extract -Recurse -Filter 'AutoBIMFusion.dll' -File |
        Where-Object { $_.DirectoryName -like '*\Contents\2019' } | Select-Object -First 1
    $ext2027 = Get-ChildItem -LiteralPath $r9Extract -Recurse -Filter 'AutoBIMFusion.dll' -File |
        Where-Object { $_.DirectoryName -like '*\Contents\2027' } | Select-Object -First 1
    $extMs2026 = Get-ChildItem -LiteralPath $r9Extract -Recurse -Filter 'System.Xml.Linq.dll' -File |
        Where-Object { $_.DirectoryName -like '*\Contents\2026' } | Select-Object -First 1
    if ($null -eq $ext2019 -or $null -eq $ext2027 -or $null -eq $extMs2026) {
        throw 'Scenario 9 extracted combined MSI missing expected year DLLs.'
    }
    Assert-Signed -Path $ext2019.FullName -Thumbprint $cert.Thumbprint
    Assert-Signed -Path $ext2027.FullName -Thumbprint $cert.Thumbprint
    Assert-PreservedMicrosoftSignature -Path $extMs2026.FullName -ExpectedThumbprint $msOriginalSig.SignerCertificate.Thumbprint

    # 10. Non-destructive Build-Installer.ps1 parameter validation for combined vs yearly modes.
    $buildInstaller = Join-Path $PSScriptRoot 'Build-Installer.ps1'
    $debugCombinedFailed = $false
    try { & $buildInstaller -BuildType Debug }
    catch {
        $debugCombinedFailed = ($_.Exception.Message -like '*Combined installer supports only -BuildType Release*')
        if (-not $debugCombinedFailed) { throw "Scenario 10 unexpected Debug error: $($_.Exception.Message)" }
    }
    if (-not $debugCombinedFailed) { throw 'Scenario 10 accepted -BuildType Debug without -Year.' }

    $bothCertsFailed = $false
    try { & $buildInstaller -SignThumbprint 'ABC' -SignPfx 'test.pfx' }
    catch {
        $bothCertsFailed = ($_.Exception.Message -like '*Specify only one of -SignThumbprint or -SignPfx*')
        if (-not $bothCertsFailed) { throw "Scenario 10 unexpected dual-cert error: $($_.Exception.Message)" }
    }
    if (-not $bothCertsFailed) { throw 'Scenario 10 accepted both -SignThumbprint and -SignPfx.' }

    $missingCombinedFailed = $false
    try { & $buildInstaller -Version '99.99.99' -SkipSign }
    catch {
        $missingCombinedFailed = ($_.Exception.Message -like '*dotnet build AutoBIMFusion.slnx -c Release*')
        if (-not $missingCombinedFailed) { throw "Scenario 10 unexpected missing combined error: $($_.Exception.Message)" }
    }
    if (-not $missingCombinedFailed) { throw 'Scenario 10 did not report missing combined MSI.' }

    $missingYearlyFailed = $false
    try { & $buildInstaller -Year 2026 -Version '99.99.99' -SkipSign }
    catch {
        $missingYearlyFailed = ($_.Exception.Message -like '*dotnet build AutoBIMFusion.slnx -c ReleaseA26*')
        if (-not $missingYearlyFailed) { throw "Scenario 10 unexpected missing yearly error: $($_.Exception.Message)" }
    }
    if (-not $missingYearlyFailed) { throw 'Scenario 10 did not report missing yearly MSI.' }

    Write-Host "PASS: MSI automatic signing verified (no-cert, RequireSigning, conflicts, MS sig preservation, PFX override, Debug/headless, empty dir, combined Release, Build-Installer CLI). Artifacts: $testRoot"
}
finally {
    if ($tempPfxThumbprint -and (Test-Path -LiteralPath "Cert:\CurrentUser\My\$tempPfxThumbprint")) {
        Remove-Item -LiteralPath "Cert:\CurrentUser\My\$tempPfxThumbprint"
    }
    foreach ($key in $savedEnv.Keys) { Set-Item -Path "Env:$key" -Value $savedEnv[$key] }
}
