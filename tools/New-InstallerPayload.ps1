Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'AutoCADPluginBundle.ps1')

$script:AutoCADSeries = @('R23.0', 'R23.1', 'R24.0', 'R24.1', 'R24.2', 'R24.3', 'R25.0', 'R25.1', 'R26.0')
$script:AllAutoCADYears = @(2019..2027)
$script:CombinedProductCode = '{4F3E42D4-4D2F-4A2E-8A2A-BB771A0D06AF}'

function Save-InstallerManifest {
    param(
        [Parameter(Mandatory = $true)][xml]$Manifest,
        [Parameter(Mandatory = $true)][string]$Path
    )
    $settings = New-Object System.Xml.XmlWriterSettings
    $settings.Encoding = [Text.UTF8Encoding]::new($false)
    $settings.Indent = $true
    $writer = [Xml.XmlWriter]::Create($Path, $settings)
    try { $Manifest.Save($writer) }
    finally { $writer.Dispose() }
}

function Assert-YearComponentNode {
    param(
        [Parameter(Mandatory = $true)][string]$Destination,
        [Parameter(Mandatory = $true)][System.Xml.XmlElement]$ComponentNode,
        [Parameter(Mandatory = $true)][ValidateRange(2019, 2027)][int]$Year
    )

    $entries = @($ComponentNode.SelectNodes('ComponentEntry'))
    if ($entries.Count -ne 1 -or
        $entries[0].GetAttribute('ModuleName') -ne "./Contents/$Year/AutoBIMFusion.dll") {
        throw "Expected only AutoCAD $Year autoload registration in installer payload."
    }
    $entry = $entries[0]
    if ($entry.GetAttribute('AppName') -ne 'AutoBIMFusion' -or
        $entry.GetAttribute('AppType') -ne '.Net' -or
        $entry.GetAttribute('LoadOnAutoCADStartup') -ne 'true') {
        throw "AutoCAD $Year entry must set AppName=AutoBIMFusion, AppType=.Net and LoadOnAutoCADStartup=true."
    }
    $series = $script:AutoCADSeries[$Year - 2019]
    foreach ($node in @($ComponentNode, $entry)) {
        $requirements = @($node.SelectNodes('RuntimeRequirements'))
        if ($requirements.Count -ne 1) { throw 'Expected exactly one RuntimeRequirements element per registration level.' }
        $req = $requirements[0]
        if ($req.GetAttribute('OS') -ne 'Win64' -or
            $req.GetAttribute('Platform') -ne 'AutoCAD*' -or
            $req.GetAttribute('SeriesMin') -ne $series -or
            $req.GetAttribute('SeriesMax') -ne $series -or
            $req.GetAttribute('SupportPath') -ne "./Contents/$Year") {
            throw "AutoCAD $Year RuntimeRequirements must target Win64, AutoCAD*, $series and ./Contents/$Year."
        }
    }
    Assert-AutoCADPluginContents -ContentsDir (Join-Path $Destination "Contents\$Year") `
        -Context "AutoCAD $Year installer payload" -RequireAssemblies
}

function Assert-InstallerPayload {
    [CmdletBinding(DefaultParameterSetName = 'SingleYear')]
    param(
        [Parameter(Mandatory = $true)][string]$Destination,
        [Parameter(Mandatory = $true)][string]$Version,
        [Parameter(Mandatory = $true, ParameterSetName = 'SingleYear')][ValidateRange(2019, 2027)][int]$Year,
        [Parameter(Mandatory = $true, ParameterSetName = 'Combined')][switch]$AllYears
    )
    if ($Version -notmatch '^\d+\.\d+\.\d+$') {
        throw "MSI ProductVersion must be major.minor.build (got '$Version')."
    }
    [xml]$manifest = Get-Content -LiteralPath (Join-Path $Destination 'PackageContents.xml') -Raw -Encoding UTF8
    $package = $manifest.SelectSingleNode('/ApplicationPackage')
    if ($null -eq $package) {
        throw 'PackageContents.xml is missing ApplicationPackage root element.'
    }

    if ($PSCmdlet.ParameterSetName -eq 'SingleYear') {
        if ($package.GetAttribute('AppVersion') -ne $Version -or
            $package.GetAttribute('Name') -ne "AutoBIMFusion $Year" -or
            $package.GetAttribute('ProductCode') -ne "{4F3E42D4-4D2F-4A2E-8A2A-BB771A0D$Year}") {
            throw "Unexpected package identity for AutoCAD $Year version $Version."
        }
        $components = @($package.SelectNodes('Components'))
        if ($components.Count -ne 1) {
            throw "Expected only AutoCAD $Year autoload registration in installer payload."
        }
        Assert-YearComponentNode -Destination $Destination -ComponentNode $components[0] -Year $Year
        $yearDirs = @(Get-ChildItem -LiteralPath (Join-Path $Destination 'Contents') -Directory)
        if ($yearDirs.Count -ne 1 -or $yearDirs[0].Name -ne "$Year") {
            throw "Expected only Contents\$Year in AutoCAD $Year installer payload."
        }
        return
    }

    if ($package.GetAttribute('AppVersion') -ne $Version -or
        $package.GetAttribute('Name') -ne 'AutoBIMFusion' -or
        $package.GetAttribute('ProductCode') -ne $script:CombinedProductCode) {
        throw "Unexpected combined package identity for AutoCAD 2019-2027 version $Version."
    }
    $components = @($package.SelectNodes('Components'))
    if ($components.Count -ne $script:AllAutoCADYears.Count) {
        throw "Expected $($script:AllAutoCADYears.Count) Components elements in combined payload, got $($components.Count)."
    }

    $seenYears = @{}
    foreach ($componentNode in $components) {
        $entries = @($componentNode.SelectNodes('ComponentEntry'))
        if ($entries.Count -ne 1) {
            throw 'Each Components element in combined payload must contain exactly one ComponentEntry.'
        }
        $moduleName = $entries[0].GetAttribute('ModuleName')
        if ($moduleName -notmatch '^\./Contents/(20(?:19|2[0-7]))/AutoBIMFusion\.dll$') {
            throw "Invalid combined ComponentEntry ModuleName: $moduleName"
        }
        $entryYear = [int]$Matches[1]
        if ($seenYears.ContainsKey($entryYear)) {
            throw "Duplicate Components registration for AutoCAD $entryYear in combined payload."
        }
        $seenYears[$entryYear] = $true
        Assert-YearComponentNode -Destination $Destination -ComponentNode $componentNode -Year $entryYear
    }
    $actualDirs = @(Get-ChildItem -LiteralPath (Join-Path $Destination 'Contents') -Directory |
        Select-Object -ExpandProperty Name | Sort-Object)
    $expectedDirs = @($script:AllAutoCADYears | ForEach-Object { "$_" })
    if (($actualDirs -join ',') -ne ($expectedDirs -join ',')) {
        throw "Combined payload Contents directories mismatch. Expected: $($expectedDirs -join ', '); actual: $($actualDirs -join ', ')."
    }
}

function ConvertTo-InstallerYearComponent {
    param(
        [Parameter(Mandatory = $true)][xml]$SourceManifest,
        [Parameter(Mandatory = $true)][ValidateRange(2019, 2027)][int]$Year
    )
    $components = @($SourceManifest.SelectNodes('/ApplicationPackage/Components'))
    $entries = @($SourceManifest.SelectNodes('/ApplicationPackage/Components/ComponentEntry'))
    if ($components.Count -ne 1 -or $entries.Count -ne 1 -or $entries[0].GetAttribute('ModuleName') -ne './Contents/AutoBIMFusion.dll') {
        throw "AutoCAD $Year source bundle must contain one flat plugin entry point."
    }
    $entries[0].SetAttribute('ModuleName', "./Contents/$Year/AutoBIMFusion.dll")
    foreach ($req in $SourceManifest.SelectNodes('/ApplicationPackage/Components/RuntimeRequirements | /ApplicationPackage/Components/ComponentEntry/RuntimeRequirements')) {
        $req.SetAttribute('Platform', 'AutoCAD*')
        $req.SetAttribute('SupportPath', "./Contents/$Year")
    }
    return $components[0]
}

function Publish-StagedInstallerPayload {
    param(
        [Parameter(Mandatory = $true)][hashtable]$YearBundles,
        [Parameter(Mandatory = $true)][string]$Destination,
        [Parameter(Mandatory = $true)][string]$Version,
        [Nullable[int]]$SingleYear = $null
    )
    $destination = [IO.Path]::GetFullPath($Destination).TrimEnd('\')
    if ([IO.Path]::GetFileName($destination) -ne 'AutoBIMFusion.bundle') {
        throw 'Payload destination must be named AutoBIMFusion.bundle.'
    }
    $normalized = @{}
    foreach ($key in $YearBundles.Keys) {
        $intYear = [int]$key
        if ($normalized.ContainsKey($intYear)) {
            throw "Duplicate YearBundles entry for AutoCAD $intYear."
        }
        $normalized[$intYear] = $YearBundles[$key]
    }
    $expectedYears = if ($null -ne $SingleYear) { @([int]$SingleYear) } else { $script:AllAutoCADYears }
    $providedYears = @($normalized.Keys | Sort-Object)
    if (($providedYears -join ',') -ne ($expectedYears -join ',')) {
        throw "Installer payload requires exact AutoCAD years $($expectedYears -join ', '); got $($providedYears -join ', ')."
    }

    [xml]$manifest = '<ApplicationPackage SchemaVersion="1.0"><CompanyDetails Name="AutoBIMFusion" /></ApplicationPackage>'
    $pkg = $manifest.DocumentElement
    $pkg.SetAttribute('AppVersion', $Version)
    $pkg.SetAttribute('ProductCode', $(if ($null -ne $SingleYear) { "{4F3E42D4-4D2F-4A2E-8A2A-BB771A0D$SingleYear}" } else { $script:CombinedProductCode }))
    $pkg.SetAttribute('Name', $(if ($null -ne $SingleYear) { "AutoBIMFusion $SingleYear" } else { 'AutoBIMFusion' }))

    $parent = [IO.Path]::GetDirectoryName($destination)
    $prepared = [IO.Path]::GetFullPath((Join-Path $parent ('.AutoBIMFusion-payload-' + [Guid]::NewGuid().ToString('N'))))
    # Cleanup is restricted to this generated sibling; the publisher owns replacement and rollback.
    if ([IO.Path]::GetDirectoryName($prepared) -ne $parent) { throw 'Payload staging path escapes its parent.' }
    try {
        $icon = $null
        foreach ($year in $expectedYears) {
            $source = (Resolve-Path -LiteralPath ([string]$normalized[$year])).ProviderPath.TrimEnd('\')
            if ($source -eq $destination -or
                $destination.StartsWith($source + '\', [StringComparison]::OrdinalIgnoreCase) -or
                $source.StartsWith($destination + '\', [StringComparison]::OrdinalIgnoreCase)) {
                throw "Source bundle for $year and payload destination must not overlap."
            }
            [xml]$sourceManifest = Get-Content -LiteralPath (Join-Path $source 'PackageContents.xml') -Raw -Encoding UTF8
            $componentNode = ConvertTo-InstallerYearComponent -SourceManifest $sourceManifest -Year $year
            [void]$pkg.AppendChild($manifest.ImportNode($componentNode, $true))

            $yearDir = Join-Path $prepared "Contents\$year"
            New-Item -ItemType Directory -Path $yearDir -Force | Out-Null
            Copy-Item -Path (Join-Path $source 'Contents\*') -Destination $yearDir -Recurse -Force
            Get-ChildItem -LiteralPath $yearDir -Filter '*.pdb' -File -Recurse | Remove-Item -Force
            if (-not $icon -and (Test-Path -LiteralPath (Join-Path $yearDir 'Resources\icon-merge-dwg-32.png') -PathType Leaf)) {
                $icon = "./Contents/$year/Resources/icon-merge-dwg-32.png"
            }
        }
        if ($icon) { $pkg.SetAttribute('Icon', $icon) }
        Save-InstallerManifest -Manifest $manifest -Path (Join-Path $prepared 'PackageContents.xml')
        if ($null -ne $SingleYear) { Assert-InstallerPayload -Destination $prepared -Version $Version -Year $SingleYear }
        else { Assert-InstallerPayload -Destination $prepared -Version $Version -AllYears }
        & (Join-Path $PSScriptRoot 'Publish-AutoCADBundle.ps1') -SourceBundle $prepared -TargetBundle $destination
    }
    finally {
        if (Test-Path -LiteralPath $prepared) { Remove-Item -LiteralPath $prepared -Recurse -Force }
    }
    $destination
}

function New-InstallerPayload {
    param(
        [Parameter(Mandatory = $true)][string]$SourceBundle,
        [Parameter(Mandatory = $true)][string]$Destination,
        [Parameter(Mandatory = $true)][string]$Version,
        [Parameter(Mandatory = $true)][ValidateRange(2019, 2027)][int]$Year
    )
    Publish-StagedInstallerPayload -YearBundles @{ $Year = $SourceBundle } -Destination $Destination -Version $Version -SingleYear $Year
}

function New-CombinedInstallerPayload {
    param(
        [Parameter(Mandatory = $true)][hashtable]$YearBundles,
        [Parameter(Mandatory = $true)][string]$Destination,
        [Parameter(Mandatory = $true)][string]$Version
    )
    Publish-StagedInstallerPayload -YearBundles $YearBundles -Destination $Destination -Version $Version
}
