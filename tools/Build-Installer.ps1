param(
    [Nullable[int]]$Year = $null,
    [ValidateSet('Debug', 'Release')]
    [string]$BuildType = 'Release',
    [string]$Version = '1.0.0',
    [string]$SignThumbprint,
    [string]$SignPfx,
    [string]$SignPfxPassword = $env:AUTOBIMFUSION_SIGN_PFX_PASSWORD,
    [string]$TimestampUrl = $env:AUTOBIMFUSION_SIGN_TIMESTAMP_URL,
    [switch]$SkipSign
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path $PSScriptRoot -Parent
$wixProject = Join-Path $repoRoot 'installer\AutoBIMFusion.Installer.wixproj'

if ($null -ne $Year) {
    if ($Year -lt 2019 -or $Year -gt 2027) {
        throw "Year must be between 2019 and 2027 (got $Year)."
    }
    $configuration = "$BuildType`A$($Year - 2000)"
    $msiPrefix = "AutoBIMFusion-AutoCAD$Year"
    $bundleName = "AutoBIMFusion-$Year.bundle"
    $releaseDir = if ($BuildType -eq 'Debug') { Join-Path $repoRoot 'out\installer\Debug' } else { Join-Path $repoRoot 'out\installer' }
}
else {
    if ($BuildType -eq 'Debug') {
        throw 'Combined installer supports only -BuildType Release. Specify -Year for DebugAxx builds.'
    }
    $configuration = 'Release'
    $msiPrefix = 'AutoBIMFusion'
    $bundleName = 'AutoBIMFusion.bundle'
    $releaseDir = Join-Path $repoRoot 'out\installer'
}

$payload = Join-Path $repoRoot "out\installer\payload\$configuration\AutoBIMFusion.bundle"
$releaseMsi = Join-Path $releaseDir "$msiPrefix-$Version.msi"
$installHint = "$env:ProgramFiles\Autodesk\ApplicationPlugins\$bundleName"

$explicitThumb = $PSBoundParameters.ContainsKey('SignThumbprint') -and -not [string]::IsNullOrWhiteSpace($SignThumbprint)
$explicitPfx = $PSBoundParameters.ContainsKey('SignPfx') -and -not [string]::IsNullOrWhiteSpace($SignPfx)
if ($explicitThumb -and $explicitPfx) {
    throw 'Specify only one of -SignThumbprint or -SignPfx, not both.'
}

if (-not (Test-Path -LiteralPath $payload -PathType Container) -or
    -not (Test-Path -LiteralPath $releaseMsi -PathType Leaf)) {
    throw "Build the installer first: dotnet build AutoBIMFusion.slnx -c $configuration"
}
if ($explicitThumb) {
    $SignPfx = ''
}
elseif ($explicitPfx) {
    $SignThumbprint = ''
}
else {
    $SignThumbprint = $env:AUTOBIMFUSION_SIGN_THUMBPRINT
    $SignPfx = $env:AUTOBIMFUSION_SIGN_PFX
    if (-not [string]::IsNullOrWhiteSpace($SignThumbprint) -and -not [string]::IsNullOrWhiteSpace($SignPfx)) {
        throw 'Both AUTOBIMFUSION_SIGN_THUMBPRINT and AUTOBIMFUSION_SIGN_PFX are set; configure only one.'
    }
}

$hasCert = -not [string]::IsNullOrWhiteSpace($SignThumbprint) -or -not [string]::IsNullOrWhiteSpace($SignPfx)
if (-not $SkipSign -and $hasCert) {
    $saved = @{
        AUTOBIMFUSION_SIGN_THUMBPRINT    = $env:AUTOBIMFUSION_SIGN_THUMBPRINT
        AUTOBIMFUSION_SIGN_PFX           = $env:AUTOBIMFUSION_SIGN_PFX
        AUTOBIMFUSION_SIGN_PFX_PASSWORD  = $env:AUTOBIMFUSION_SIGN_PFX_PASSWORD
        AUTOBIMFUSION_SIGN_TIMESTAMP_URL = $env:AUTOBIMFUSION_SIGN_TIMESTAMP_URL
    }
    try {
        $env:AUTOBIMFUSION_SIGN_THUMBPRINT = $SignThumbprint
        $env:AUTOBIMFUSION_SIGN_PFX = $SignPfx
        $env:AUTOBIMFUSION_SIGN_PFX_PASSWORD = $SignPfxPassword
        $env:AUTOBIMFUSION_SIGN_TIMESTAMP_URL = $TimestampUrl
        & dotnet build $wixProject -c $configuration -p:Platform=x64 "-p:Version=$Version" `
            '-p:SkipInstallerDependencyBuild=true' '-p:RequireSigning=true' '-p:SkipSigning=false'
        if ($LASTEXITCODE -ne 0) { throw 'Installer signing failed.' }
    }
    finally {
        foreach ($key in $saved.Keys) { Set-Item -Path "Env:$key" -Value $saved[$key] }
    }
}
elseif (-not $SkipSign) {
    Write-Warning 'Nothing signed. Pass -SignThumbprint / AUTOBIMFUSION_SIGN_THUMBPRINT or -SignPfx / AUTOBIMFUSION_SIGN_PFX.'
}

Write-Host "MSI ready: $releaseMsi"
Write-Host "Installs to: $installHint"
