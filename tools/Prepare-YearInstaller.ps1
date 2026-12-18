param(
    [Nullable[int]]$Year = $null,
    [ValidateSet('Debug', 'Release')][string]$BuildType = 'Release',
    [Parameter(Mandatory = $true)][string]$PayloadDir,
    [Parameter(Mandatory = $true)][string]$Version
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'New-InstallerPayload.ps1')

if ($null -ne $Year -and ($Year -lt 2019 -or $Year -gt 2027)) {
    throw "Year must be between 2019 and 2027 (got $Year)."
}
if ($null -eq $Year -and $BuildType -ne 'Release') {
    throw 'Combined installer supports only -BuildType Release.'
}

$repoRoot = Split-Path $PSScriptRoot -Parent
$pluginProject = Join-Path $repoRoot 'src\AutoBIMFusion.Plugin\AutoBIMFusion.Plugin.csproj'
$getSettings = Join-Path $PSScriptRoot 'Get-AutoCADBuildSettings.ps1'
$years = if ($null -ne $Year) { @([int]$Year) } else { @(2019..2027) }
$yearBundles = @{}

foreach ($y in $years) {
    $configuration = "$BuildType`A$($y - 2000)"
    & dotnet build $pluginProject `
        --configuration $configuration --nologo '-p:Platform=x64' '-p:CoreConsoleDiagnostics=false' `
        '-p:DisableAutoCADDeployment=true' '-p:RunAnalyzersDuringBuild=false' '-p:EnforceCodeStyleInBuild=false' `
        "-p:Version=$Version"
    if ($LASTEXITCODE -ne 0) { throw "Plugin build failed for AutoCAD $y." }

    $settings = & $getSettings -Configuration $configuration
    $yearBundles[$y] = Join-Path $settings.TargetDir 'AutoBIMFusion.bundle'
}

if ($null -ne $Year) {
    [void](New-InstallerPayload -SourceBundle $yearBundles[$Year] -Destination $PayloadDir -Version $Version -Year $Year)
}
else {
    [void](New-CombinedInstallerPayload -YearBundles $yearBundles -Destination $PayloadDir -Version $Version)
}
