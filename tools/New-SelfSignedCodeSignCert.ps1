param(
    [string]$Subject = 'CN=AutoBIMFusion Local Dev',
    [string]$FriendlyName = 'AutoBIMFusion Local Dev Code Signing',
    [ValidateRange(1, 20)][int]$ValidYears = 5,
    [switch]$Force,
    [switch]$SkipUserEnv,
    [string]$ExportCerPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$codeSigningOid = '1.3.6.1.5.5.7.3.3'
$minExpiry = (Get-Date).AddDays(30)
$cert = $null

if (-not $Force) {
    $cert = Get-ChildItem -LiteralPath 'Cert:\CurrentUser\My' |
        Where-Object {
            $_.HasPrivateKey -and
            $_.Subject -eq $Subject -and
            $_.FriendlyName -eq $FriendlyName -and
            $_.NotAfter -gt $minExpiry -and
            ($_.EnhancedKeyUsageList | Where-Object { $_.ObjectId -eq $codeSigningOid })
        } |
        Sort-Object -Property NotAfter -Descending |
        Select-Object -First 1
}

$createdNew = $false
if ($null -eq $cert) {
    $cert = New-SelfSignedCertificate `
        -Type CodeSigningCert `
        -Subject $Subject `
        -FriendlyName $FriendlyName `
        -KeyAlgorithm RSA `
        -KeyLength 2048 `
        -HashAlgorithm SHA256 `
        -CertStoreLocation 'Cert:\CurrentUser\My' `
        -NotAfter (Get-Date).AddYears($ValidYears)
    $createdNew = $true
}

if (-not [string]::IsNullOrWhiteSpace($ExportCerPath)) {
    $cerFullPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ExportCerPath)
    New-Item -ItemType Directory -Path ([IO.Path]::GetDirectoryName($cerFullPath)) -Force | Out-Null
    [void](Export-Certificate -Cert $cert -FilePath $cerFullPath -Force)
}

if (-not $SkipUserEnv) {
    [Environment]::SetEnvironmentVariable('AUTOBIMFUSION_SIGN_THUMBPRINT', $cert.Thumbprint, 'User')
    $env:AUTOBIMFUSION_SIGN_THUMBPRINT = $cert.Thumbprint
}

$actionText = if ($createdNew) { 'Created' } else { 'Reusing existing' }
Write-Host "$actionText local code-signing certificate:"
Write-Host "  Subject:    $($cert.Subject)"
Write-Host "  Thumbprint: $($cert.Thumbprint)"
Write-Host "  Expires:    $($cert.NotAfter.ToString('yyyy-MM-dd'))"
if (-not $SkipUserEnv) {
    Write-Host '  Set AUTOBIMFUSION_SIGN_THUMBPRINT in the current session and saved to User environment variables (reopen other terminals/IDEs to pick it up).'
}
if (-not [string]::IsNullOrWhiteSpace($ExportCerPath)) {
    Write-Host "  Exported public certificate: $cerFullPath"
    Write-Host "  Optional local trust (if you want Windows to treat self-signed MSIs as trusted): Import-Certificate -FilePath '$cerFullPath' -CertStoreLocation Cert:\CurrentUser\Root"
}

return $cert
