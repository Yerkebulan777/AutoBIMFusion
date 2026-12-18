Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'New-InstallerPayload.ps1')
. (Join-Path $PSScriptRoot 'TestFixtures\InstallerBundle.ps1')

$root = Join-Path (Split-Path $PSScriptRoot -Parent) ('out\installer-payload-test-' + [Guid]::NewGuid().ToString('N'))
$payload = Join-Path $root 'AutoBIMFusion.bundle'
$manifestPath = Join-Path $payload 'PackageContents.xml'
foreach ($year in 2019..2027) {
    $source = New-InstallerTestBundle -Root $root -Year $year
    [void](New-InstallerPayload -SourceBundle $source -Destination $payload -Version '1.2.3' -Year $year)
    [xml]$manifest = Get-Content -LiteralPath $manifestPath -Raw
    if ($manifest.ApplicationPackage.Name -ne "AutoBIMFusion $year" -or
        $manifest.ApplicationPackage.ProductCode -ne "{4F3E42D4-4D2F-4A2E-8A2A-BB771A0D$year}" -or
        $manifest.ApplicationPackage.Components.ComponentEntry.ModuleName -ne "./Contents/$year/AutoBIMFusion.dll") {
        throw "Payload did not receive final AutoCAD $year identity."
    }
    $directories = @(Get-ChildItem -LiteralPath (Join-Path $payload 'Contents') -Directory)
    if ($directories.Count -ne 1 -or $directories[0].Name -ne [string]$year) { throw 'Replacement retained old year files.' }
}

# Bad source must preserve the complete previously published package, including its identity.
$hashes = @{}
foreach ($file in Get-ChildItem -LiteralPath $payload -File -Recurse) {
    $hashes[$file.FullName] = (Get-FileHash -LiteralPath $file.FullName).Hash
}
$source = New-InstallerTestBundle -Root $root -Year 2020
$sourceManifestPath = Join-Path $source 'PackageContents.xml'
$originalXml = Get-Content -LiteralPath $sourceManifestPath -Raw
$cases = @(
    @{ XPath = '/ApplicationPackage/Components/RuntimeRequirements'; Attribute = 'SeriesMin'; Value = 'R25.1' },
    @{ XPath = '/ApplicationPackage/Components/ComponentEntry/RuntimeRequirements'; Attribute = 'SeriesMax'; Value = 'R25.1' },
    @{ XPath = '/ApplicationPackage/Components/ComponentEntry/RuntimeRequirements'; Attribute = 'OS'; Value = 'Win32' },
    @{ XPath = '/ApplicationPackage/Components/ComponentEntry'; Attribute = 'LoadOnAutoCADStartup'; Value = 'false' },
    @{ XPath = '/ApplicationPackage/Components/ComponentEntry'; Attribute = 'AppName'; Value = 'OtherPlugin' },
    @{ XPath = '/ApplicationPackage/Components/ComponentEntry'; Attribute = 'AppType'; Value = '' }
)
foreach ($case in $cases) {
    [xml]$broken = $originalXml
    $broken.SelectSingleNode($case.XPath).SetAttribute($case.Attribute, $case.Value)
    $broken.Save($sourceManifestPath)
    $failed = $false
    try { [void](New-InstallerPayload -SourceBundle $source -Destination $payload -Version '1.2.4' -Year 2020) }
    catch { $failed = $true }
    if (-not $failed) { throw "Accepted invalid source: $($case.Attribute)=$($case.Value)" }
}
$originalXml | Set-Content -LiteralPath $sourceManifestPath -Encoding UTF8
foreach ($badName in @('acmgd.dll', 'ExtraDependency.dll', 'AutoBIMFusion.dll')) {
    $badPath = Join-Path $source "Contents\$badName"
    'MZ-not-a-managed-assembly' | Set-Content -LiteralPath $badPath -Encoding UTF8
    $failed = $false
    try { [void](New-InstallerPayload -SourceBundle $source -Destination $payload -Version '1.2.4' -Year 2020) }
    catch { $failed = $true }
    if (-not $failed) { throw "Accepted invalid DLL: $badName" }
    Remove-Item -LiteralPath $badPath
}
$files = @(Get-ChildItem -LiteralPath $payload -File -Recurse)
if ($files.Count -ne $hashes.Count) { throw 'Rejected source changed published file count.' }
foreach ($file in $files) {
    if ((Get-FileHash -LiteralPath $file.FullName).Hash -ne $hashes[$file.FullName]) { throw "Rejected source changed $($file.FullName)." }
}
if (@(Get-ChildItem -LiteralPath $root -Directory -Filter '.AutoBIMFusion-*').Count -ne 0) {
    throw 'Payload preparation left temporary directories.'
}

# Combined 2019-2027 payload: string-keyed map normalization, all 9 year folders, combined identity, and atomic rollback.
$combinedPayload = Join-Path $root 'combined\AutoBIMFusion.bundle'
$yearBundles = @{}
$stringKeyBundles = @{}
foreach ($year in 2019..2027) {
    $yearBundles[$year] = New-InstallerTestBundle -Root $root -Year $year
    $stringKeyBundles[[string]$year] = $yearBundles[$year]
    'pdb' | Set-Content -LiteralPath (Join-Path $yearBundles[$year] 'Contents\AutoBIMFusion.pdb') -Encoding UTF8
}
[void](New-CombinedInstallerPayload -YearBundles $stringKeyBundles -Destination $combinedPayload -Version '1.2.3')
[xml]$combinedXml = Get-Content -LiteralPath (Join-Path $combinedPayload 'PackageContents.xml') -Raw
if ($combinedXml.ApplicationPackage.Name -ne 'AutoBIMFusion' -or
    $combinedXml.ApplicationPackage.ProductCode -ne '{4F3E42D4-4D2F-4A2E-8A2A-BB771A0D06AF}' -or
    $combinedXml.ApplicationPackage.AppVersion -ne '1.2.3') {
    throw 'Combined payload did not receive combined identity.'
}
$combinedComponents = @($combinedXml.SelectNodes('/ApplicationPackage/Components'))
if ($combinedComponents.Count -ne 9) { throw "Expected 9 Components in combined payload, got $($combinedComponents.Count)." }
$combinedDirs = @(Get-ChildItem -LiteralPath (Join-Path $combinedPayload 'Contents') -Directory)
if ($combinedDirs.Count -ne 9) { throw "Expected 9 year folders in combined payload, got $($combinedDirs.Count)." }
if (@(Get-ChildItem -LiteralPath $combinedPayload -Filter '*.pdb' -File -Recurse).Count -ne 0) {
    throw 'Combined payload retained PDB files.'
}

$combinedHashes = @{}
foreach ($file in Get-ChildItem -LiteralPath $combinedPayload -File -Recurse) {
    $combinedHashes[$file.FullName] = (Get-FileHash -LiteralPath $file.FullName).Hash
}

# Missing year must fail before modifying existing combined payload.
$incompleteBundles = @{}
foreach ($year in 2019..2026) { $incompleteBundles[$year] = $yearBundles[$year] }
$failed = $false
try { [void](New-CombinedInstallerPayload -YearBundles $incompleteBundles -Destination $combinedPayload -Version '1.2.4') }
catch { $failed = $true }
if (-not $failed) { throw 'Combined payload accepted incomplete year map.' }

# Wrong series on one year must fail and preserve previous combined payload.
$m2020Path = Join-Path $yearBundles[2020] 'PackageContents.xml'
$orig2020Xml = Get-Content -LiteralPath $m2020Path -Raw
[xml]$bad2020 = $orig2020Xml
$bad2020.SelectSingleNode('/ApplicationPackage/Components/RuntimeRequirements').SetAttribute('SeriesMin', 'R25.1')
$bad2020.Save($m2020Path)
$failed = $false
try { [void](New-CombinedInstallerPayload -YearBundles $yearBundles -Destination $combinedPayload -Version '1.2.4') }
catch { $failed = $true }
if (-not $failed) { throw 'Combined payload accepted mismatched SeriesMin.' }
$orig2020Xml | Set-Content -LiteralPath $m2020Path -Encoding UTF8

# Host or malformed DLL in one year must fail and preserve previous combined payload.
foreach ($badDll in @('acmgd.dll', 'AutoBIMFusion.dll')) {
    $badPath = Join-Path $yearBundles[2026] "Contents\$badDll"
    $backup = $null
    if (Test-Path -LiteralPath $badPath) { $backup = [IO.File]::ReadAllBytes($badPath) }
    'MZ-not-a-managed-assembly' | Set-Content -LiteralPath $badPath -Encoding UTF8
    $failed = $false
    try { [void](New-CombinedInstallerPayload -YearBundles $yearBundles -Destination $combinedPayload -Version '1.2.4') }
    catch { $failed = $true }
    if (-not $failed) { throw "Combined payload accepted invalid DLL: $badDll" }
    if ($null -ne $backup) { [IO.File]::WriteAllBytes($badPath, $backup) }
    else { Remove-Item -LiteralPath $badPath }
}

$combinedFiles = @(Get-ChildItem -LiteralPath $combinedPayload -File -Recurse)
if ($combinedFiles.Count -ne $combinedHashes.Count) { throw 'Rejected combined build changed published file count.' }
foreach ($file in $combinedFiles) {
    if ((Get-FileHash -LiteralPath $file.FullName).Hash -ne $combinedHashes[$file.FullName]) {
        throw "Rejected combined build modified $($file.FullName)."
    }
}
if (@(Get-ChildItem -LiteralPath (Split-Path $combinedPayload -Parent) -Directory -Filter '.AutoBIMFusion-*').Count -ne 0) {
    throw 'Combined payload preparation left temporary directories.'
}

Write-Host "PASS: yearly and combined 2019-2027 identities, replacement without stale files, invalid registration/DLL rejection preserves previous payload. Artifacts: $root"
