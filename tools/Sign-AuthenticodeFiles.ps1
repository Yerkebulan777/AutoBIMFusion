param(
    [string[]]$Files = @(),
    [string]$Directory,
    [string]$Filter = '*.dll',
    [string]$SignThumbprint,
    [string]$SignPfx,
    [string]$SignPfxPassword = $env:AUTOBIMFUSION_SIGN_PFX_PASSWORD,
    [string]$TimestampUrl = $env:AUTOBIMFUSION_SIGN_TIMESTAMP_URL,
    [switch]$RequireSigning,
    [switch]$SkipAlreadySigned
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Find-SignToolPath {
    $cmd = Get-Command signtool.exe -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }

    $kitRoot = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\bin'
    if (Test-Path -LiteralPath $kitRoot) {
        $found = Get-ChildItem -LiteralPath $kitRoot -Directory |
            ForEach-Object { Join-Path $_.FullName 'x64\signtool.exe' } |
            Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } |
            Sort-Object -Descending |
            Select-Object -First 1
        if ($found) { return $found }
    }
    return $null
}

function Test-CodeSigningEku {
    param([Parameter(Mandatory = $true)][System.Security.Cryptography.X509Certificates.X509Certificate2]$Cert)

    foreach ($ext in $Cert.Extensions) {
        if ($ext -is [System.Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension]) {
            foreach ($oid in $ext.EnhancedKeyUsages) {
                if ($oid.Value -eq '1.3.6.1.5.5.7.3.3') { return $true }
            }
        }
    }
    return $false
}

function Assert-UsableCodeSigningCert {
    param([Parameter(Mandatory = $true)][System.Security.Cryptography.X509Certificates.X509Certificate2]$Cert)

    $now = Get-Date
    if ($now -lt $Cert.NotBefore -or $now -gt $Cert.NotAfter) {
        throw "Code signing certificate '$($Cert.Subject)' ($($Cert.Thumbprint)) is outside its validity window ($($Cert.NotBefore.ToString('u')) .. $($Cert.NotAfter.ToString('u')))."
    }
    if (-not (Test-CodeSigningEku -Cert $Cert)) {
        throw "Certificate '$($Cert.Subject)' ($($Cert.Thumbprint)) does not have the Code Signing EKU (1.3.6.1.5.5.7.3.3)."
    }
}

function Resolve-SigningCertificate {
    param([string]$Thumbprint, [string]$PfxPath, [string]$PfxPassword)

    if (-not [string]::IsNullOrWhiteSpace($Thumbprint)) {
        $foundWithoutKey = $false
        foreach ($location in @(
                [System.Security.Cryptography.X509Certificates.StoreLocation]::CurrentUser,
                [System.Security.Cryptography.X509Certificates.StoreLocation]::LocalMachine)) {
            $store = [System.Security.Cryptography.X509Certificates.X509Store]::new('My', $location)
            $store.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadOnly)
            try {
                $matches = $store.Certificates.Find(
                    [System.Security.Cryptography.X509Certificates.X509FindType]::FindByThumbprint,
                    $Thumbprint,
                    $false)
                foreach ($candidate in $matches) {
                    if ($candidate.HasPrivateKey) {
                        Assert-UsableCodeSigningCert -Cert $candidate
                        return $candidate
                    }
                    $foundWithoutKey = $true
                    $candidate.Dispose()
                }
            }
            finally { $store.Close() }
        }
        if ($foundWithoutKey) {
            throw "Certificate '$Thumbprint' was found in CurrentUser\My or LocalMachine\My, but does not have a private key."
        }
        throw "Code signing certificate with thumbprint '$Thumbprint' was not found in CurrentUser\My or LocalMachine\My."
    }

    if (-not (Test-Path -LiteralPath $PfxPath -PathType Leaf)) {
        throw "Code signing PFX file not found: $PfxPath"
    }
    $collection = [System.Security.Cryptography.X509Certificates.X509Certificate2Collection]::new()
    $collection.Import(
        $PfxPath,
        $PfxPassword,
        [System.Security.Cryptography.X509Certificates.X509KeyStorageFlags]::DefaultKeySet)

    $selected = $null
    foreach ($candidate in $collection) {
        if (-not $candidate.HasPrivateKey) { continue }
        if ($null -eq $selected -or (Test-CodeSigningEku -Cert $candidate)) {
            $selected = $candidate
            if (Test-CodeSigningEku -Cert $candidate) { break }
        }
    }
    foreach ($item in $collection) {
        if ($null -eq $selected -or -not [object]::ReferenceEquals($item, $selected)) {
            $item.Dispose()
        }
    }
    if ($null -eq $selected) {
        throw "PFX file '$PfxPath' does not contain a certificate with a private key."
    }
    try {
        Assert-UsableCodeSigningCert -Cert $selected
        return $selected
    }
    catch {
        $selected.Dispose()
        throw
    }
}

$explicitThumb = $PSBoundParameters.ContainsKey('SignThumbprint') -and -not [string]::IsNullOrWhiteSpace($SignThumbprint)
$explicitPfx = $PSBoundParameters.ContainsKey('SignPfx') -and -not [string]::IsNullOrWhiteSpace($SignPfx)
if ($explicitThumb -and $explicitPfx) {
    throw 'Specify only one of -SignThumbprint or -SignPfx, not both.'
}
if (-not $explicitThumb -and -not $explicitPfx) {
    $SignThumbprint = $env:AUTOBIMFUSION_SIGN_THUMBPRINT
    $SignPfx = $env:AUTOBIMFUSION_SIGN_PFX
    if (-not [string]::IsNullOrWhiteSpace($SignThumbprint) -and -not [string]::IsNullOrWhiteSpace($SignPfx)) {
        throw 'Both AUTOBIMFUSION_SIGN_THUMBPRINT and AUTOBIMFUSION_SIGN_PFX are set; configure only one.'
    }
}

$targetFiles = @(if (-not [string]::IsNullOrWhiteSpace($Directory)) {
    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) {
        throw "Directory to sign not found: $Directory"
    }
    Get-ChildItem -LiteralPath $Directory -Recurse -Filter $Filter -File |
        Sort-Object FullName |
        Select-Object -ExpandProperty FullName
}
else {
    $Files | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object {
        if (-not (Test-Path -LiteralPath $_ -PathType Leaf)) { throw "File to sign not found: $_" }
        (Resolve-Path -LiteralPath $_).ProviderPath
    }
})
if ($targetFiles.Count -eq 0) { throw 'No target files specified or found to sign.' }

$scopeLabel = if (-not [string]::IsNullOrWhiteSpace($Directory)) { 'payload' } else { [IO.Path]::GetFileName($targetFiles[0]) }
$normalizedThumbprint = if ($null -ne $SignThumbprint) { ($SignThumbprint -replace '[\s\u200E\u200F\uFEFF]+', '').ToUpperInvariant() } else { '' }
$normalizedPfx = if ($null -ne $SignPfx) { $SignPfx.Trim() } else { '' }

if ([string]::IsNullOrWhiteSpace($normalizedThumbprint) -and [string]::IsNullOrWhiteSpace($normalizedPfx)) {
    if ($RequireSigning) {
        throw 'Code signing is required (-p:RequireSigning=true), but no certificate is configured. Set AUTOBIMFUSION_SIGN_THUMBPRINT or AUTOBIMFUSION_SIGN_PFX (or run tools\New-SelfSignedCodeSignCert.ps1 for local testing).'
    }
    Write-Host "warning ABF0001: Skipping Authenticode signing ($scopeLabel) because no certificate is configured. Set AUTOBIMFUSION_SIGN_THUMBPRINT or AUTOBIMFUSION_SIGN_PFX, or run tools\New-SelfSignedCodeSignCert.ps1."
    return
}

if ($PSVersionTable.PSEdition -eq 'Desktop' -and -not (Get-Command Set-AuthenticodeSignature -ErrorAction SilentlyContinue)) {
    Import-Module (Join-Path $PSHOME 'Modules\Microsoft.PowerShell.Security') -ErrorAction Stop
}

$filesToSign = New-Object System.Collections.Generic.List[string]
$skippedCount = 0
foreach ($file in $targetFiles) {
    if ($SkipAlreadySigned -and ([IO.Path]::GetFileName($file) -notmatch '^AutoBIMFusion(\.|$)')) {
        $existing = Get-AuthenticodeSignature -LiteralPath $file
        if ($null -ne $existing -and $existing.Status -eq [System.Management.Automation.SignatureStatus]::Valid) {
            $skippedCount++
            continue
        }
    }
    [void]$filesToSign.Add($file)
}

if ($filesToSign.Count -eq 0) {
    Write-Host "All $($targetFiles.Count) file(s) ($scopeLabel) already have valid signatures; nothing to sign."
    return
}

$cert = Resolve-SigningCertificate -Thumbprint $normalizedThumbprint -PfxPath $normalizedPfx -PfxPassword $SignPfxPassword
try {
    $isSelfSigned = ($cert.Subject -eq $cert.Issuer)
    $effectiveTimestampUrl = if (-not [string]::IsNullOrWhiteSpace($TimestampUrl)) { $TimestampUrl.Trim() }
        elseif (-not $isSelfSigned) { 'http://timestamp.digicert.com' }
        else { '' }

    $signTool = Find-SignToolPath
    $signedResults = @{}
    if ($signTool) {
        $signArgs = @(
            'sign', '/fd', 'SHA256',
            '/d', 'AutoBIMFusion',
            '/du', 'https://github.com/Yerkebulan777/AutoBIMFusion'
        )
        if ($effectiveTimestampUrl) { $signArgs += @('/td', 'SHA256', '/tr', $effectiveTimestampUrl) }
        if ($normalizedThumbprint) { $signArgs += @('/sha1', $normalizedThumbprint) }
        else {
            $signArgs += @('/f', $normalizedPfx)
            if (-not [string]::IsNullOrEmpty($SignPfxPassword)) { $signArgs += @('/p', $SignPfxPassword) }
        }
        $batchSize = 25
        for ($i = 0; $i -lt $filesToSign.Count; $i += $batchSize) {
            $end = [Math]::Min($i + $batchSize - 1, $filesToSign.Count - 1)
            $batch = @($filesToSign.GetRange($i, $end - $i + 1))
            & $signTool @signArgs @batch
            if ($LASTEXITCODE -ne 0) {
                throw "Authenticode signing via signtool.exe failed with exit code $LASTEXITCODE."
            }
        }
        foreach ($file in $filesToSign) { $signedResults[$file] = Get-AuthenticodeSignature -LiteralPath $file }
    }
    else {
        foreach ($file in $filesToSign) {
            $signParams = @{ LiteralPath = $file; Certificate = $cert; HashAlgorithm = 'SHA256' }
            if ($effectiveTimestampUrl) { $signParams['TimestampServer'] = $effectiveTimestampUrl }
            $signedResults[$file] = Set-AuthenticodeSignature @signParams
        }
    }

    foreach ($file in $filesToSign) {
        $sig = $signedResults[$file]
        $validStatus = $null -ne $sig -and ($sig.Status -eq 'Valid' -or ($isSelfSigned -and $sig.Status -eq 'UnknownError'))
        if ($null -eq $sig -or $null -eq $sig.SignerCertificate -or
            $sig.SignerCertificate.Thumbprint -ne $cert.Thumbprint -or
            $sig.Status -in @('NotSigned', 'HashMismatch') -or -not $validStatus) {
            $statusText = if ($null -eq $sig) { 'null' } else { "$($sig.Status): $($sig.StatusMessage)" }
            throw "Authenticode signing failed for '$file' ($statusText)."
        }
        if ($effectiveTimestampUrl -and $null -eq $sig.TimeStamperCertificate) {
            throw "Authenticode signing succeeded without an embedded timestamp for '$file' (requested '$effectiveTimestampUrl')."
        }
    }

    $skipSuffix = if ($skippedCount -gt 0) { " (preserved $skippedCount already-signed)" } else { '' }
    Write-Host "Signed $($filesToSign.Count) file(s) ($scopeLabel)$skipSuffix with certificate $($cert.Subject) ($($cert.Thumbprint))."
}
finally {
    if ($null -ne $cert) { $cert.Dispose() }
}
