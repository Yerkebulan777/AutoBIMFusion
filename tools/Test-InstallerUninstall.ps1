Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path $PSScriptRoot -Parent
. (Join-Path $PSScriptRoot 'New-InstallerPayload.ps1')
. (Join-Path $PSScriptRoot 'TestFixtures\InstallerBundle.ps1')

$root = Join-Path ([IO.Path]::GetTempPath()) ('AutoBIMFusion-msi-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root | Out-Null

function Get-MsiColumn {
    param($Database, [string]$Sql)
    $view = $Database.OpenView($Sql)
    $view.Execute() | Out-Null
    $values = @()
    while ($record = $view.Fetch()) {
        $values += $record.StringData(1)
    }
    $view.Close() | Out-Null
    $values
}

function Get-MsiRemoveFolderModes {
    param($Database)
    $view = $Database.OpenView('SELECT Property, InstallMode FROM Wix4RemoveFolderEx')
    $view.Execute() | Out-Null
    $modes = @{}
    while ($record = $view.Fetch()) {
        $modes[$record.StringData(1)] = $record.IntegerData(2)
    }
    $view.Close() | Out-Null
    $modes
}

function Assert-MsiUninstallContract {
    param(
        [Parameter(Mandatory = $true)][string]$MsiPath,
        [Parameter(Mandatory = $true)][string]$ExpectedRegistryKey,
        [Parameter(Mandatory = $true)][string]$ExpectedBundleFolder,
        [string]$ExpectedUpgradeCode,
        [switch]$ExpectPerUserInstallCleanup
    )

    $installer = $null
    $db = $null
    try {
        $installer = New-Object -ComObject WindowsInstaller.Installer
        $db = $installer.OpenDatabase($MsiPath, 0)

        $upgradeCodes = @(Get-MsiColumn $db 'SELECT UpgradeCode FROM Upgrade')
        if ($ExpectedUpgradeCode -and ($upgradeCodes -notcontains $ExpectedUpgradeCode)) {
            throw "MSI has unexpected UpgradeCode: $($upgradeCodes -join ', ')"
        }
        $upgradeAttributes = [int](Get-MsiColumn $db 'SELECT Attributes FROM Upgrade' | Select-Object -First 1)
        if (($upgradeAttributes -band 512) -eq 0) {
            throw "Upgrade table is missing VersionMaxInclusive (AllowSameVersionUpgrades). Attributes=$upgradeAttributes"
        }
        $reboot = Get-MsiColumn $db "SELECT Value FROM Property WHERE Property='REBOOT'"
        $restartManager = Get-MsiColumn $db "SELECT Value FROM Property WHERE Property='MSIRESTARTMANAGERCONTROL'"
        if ($reboot -notcontains 'ReallySuppress' -or $restartManager -notcontains 'Disable') {
            throw "Uninstall reboot suppression is missing. REBOOT=$reboot MSIRESTARTMANAGERCONTROL=$restartManager"
        }
        $installFolder = @(Get-MsiColumn $db "SELECT Name FROM Registry WHERE Name='InstallFolder'")
        if ($installFolder.Count -eq 0) { throw 'InstallFolder is not remembered in the Registry table.' }

        $removeModes = Get-MsiRemoveFolderModes $db
        if (-not $removeModes.ContainsKey('INSTALLFOLDER_PROP') -or
            -not $removeModes.ContainsKey('PROGRAMDATAPLUGINFOLDER')) {
            throw "RemoveFolderEx properties missing: $($removeModes.Keys -join ', ')"
        }
        if ($ExpectPerUserInstallCleanup) {
            if (-not $removeModes.ContainsKey('PERUSERPLUGINFOLDER') -or $removeModes['PERUSERPLUGINFOLDER'] -ne 1) {
                throw "Combined MSI must clean up PERUSERPLUGINFOLDER on install only (InstallMode=1), got: $($removeModes['PERUSERPLUGINFOLDER'])"
            }
        }
        elseif ($removeModes.ContainsKey('PERUSERPLUGINFOLDER')) {
            throw 'Yearly MSI must not remove PERUSERPLUGINFOLDER.'
        }

        $closeApps = Get-MsiColumn $db 'SELECT Target FROM Wix4CloseApplication'
        if ($closeApps -notcontains 'acad.exe' -or $closeApps -notcontains 'accoreconsole.exe') {
            throw "CloseApplication targets missing: $($closeApps -join ', ')"
        }
        $copyAction = @(Get-MsiColumn $db "SELECT Action FROM CustomAction WHERE Action='CopyBundleToProgramData'")
        if ($copyAction.Count -eq 0) {
            throw 'MSI is missing CopyBundleToProgramData (ProgramData Autoloader mirror).'
        }
        $registryKeys = @(Get-MsiColumn $db 'SELECT `Key` FROM Registry')
        if ($registryKeys.Count -eq 0 -or @($registryKeys | Where-Object { $_ -ne $ExpectedRegistryKey }).Count -gt 0) {
            throw "Registry writes are not scoped to ${ExpectedRegistryKey}: $($registryKeys -join ', ')"
        }
        foreach ($directory in @('INSTALLFOLDER', 'PROGRAMDATAINSTALLFOLDER')) {
            $names = @(Get-MsiColumn $db "SELECT DefaultDir FROM Directory WHERE Directory='$directory'")
            if ($names.Count -ne 1 -or ($names[0] -split '\|')[-1] -ne $ExpectedBundleFolder) {
                throw "Directory $directory is not $ExpectedBundleFolder."
            }
        }
        $programData = @(Get-MsiColumn $db "SELECT Value FROM Property WHERE Property='PROGRAMDATAPLUGINFOLDER'")
        if ($programData.Count -ne 1 -or $programData[0] -notlike "*\$ExpectedBundleFolder") {
            throw "Cleanup path is not scoped to $ExpectedBundleFolder."
        }

        return @{
            UpgradeCodes = $upgradeCodes
            ComponentIds = @(Get-MsiColumn $db 'SELECT ComponentId FROM Component')
            ProductCode = @(Get-MsiColumn $db "SELECT Value FROM Property WHERE Property='ProductCode'")[0]
        }
    }
    finally {
        if ($null -ne $db) { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($db) }
        if ($null -ne $installer) { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($installer) }
    }
}

try {
    $wixProject = Join-Path $repoRoot 'installer\AutoBIMFusion.Installer.wixproj'
    $snapshots = @{}
    foreach ($year in @(2020, 2026)) {
        $source = New-InstallerTestBundle -Root $root -Year $year
        $payload = Join-Path $root "$year\AutoBIMFusion.bundle"
        [void](New-InstallerPayload -SourceBundle $source -Destination $payload -Version '1.0.0' -Year $year)

        & dotnet build $wixProject -c "ReleaseA$($year - 2000)" -p:Platform=x64 '-p:Version=1.0.0' `
            "-p:PayloadDir=$payload" "-p:OutputPath=$root\msi\$year\" "-p:IntermediateOutputPath=$root\obj\$year\" `
            '-p:SkipInstallerDependencyBuild=true' '-p:PublishMsi=false' '-p:SkipSigning=true' -v:q
        if ($LASTEXITCODE -ne 0) { throw 'WiX MSI build failed.' }
        $msi = Get-ChildItem -LiteralPath (Join-Path $root "msi\$year") -Recurse -Filter "AutoBIMFusion-AutoCAD$year.msi" -File |
            Select-Object -First 1 -ExpandProperty FullName
        if (-not $msi) { throw 'Fixture MSI was not produced.' }

        $snapshots[$year] = Assert-MsiUninstallContract -MsiPath $msi `
            -ExpectedRegistryKey "Software\AutoBIMFusion\$year" `
            -ExpectedBundleFolder "AutoBIMFusion-$year.bundle"
        Write-Host "PASS: AutoCAD $year upgrade, cleanup and paths. MSI: $msi"
    }
    if ($snapshots[2020].ProductCode -eq $snapshots[2026].ProductCode) { throw 'Years share a ProductCode.' }
    foreach ($id in $snapshots[2020].UpgradeCodes) {
        if ($snapshots[2026].UpgradeCodes -contains $id) { throw 'Installing one year would replace another year.' }
    }
    foreach ($id in $snapshots[2020].ComponentIds) {
        if ($snapshots[2026].ComponentIds -contains $id) { throw 'Different years share component ownership.' }
    }
    Write-Host 'PASS: AutoCAD 2020 and 2026 MSI identities and component ownership are independent.'

    # Combined Release MSI checks: 9-year payload, combined UpgradeCode/paths, and install-only per-user cleanup.
    $yearBundles = @{}
    foreach ($year in 2019..2027) {
        $yearBundles[$year] = New-InstallerTestBundle -Root $root -Year $year
    }
    $combinedPayload = Join-Path $root 'combined\AutoBIMFusion.bundle'
    [void](New-CombinedInstallerPayload -YearBundles $yearBundles -Destination $combinedPayload -Version '1.0.0')

    & dotnet build $wixProject -c Release -p:Platform=x64 '-p:Version=1.0.0' `
        "-p:PayloadDir=$combinedPayload" "-p:OutputPath=$root\msi\Release\" "-p:IntermediateOutputPath=$root\obj\Release\" `
        '-p:SkipInstallerDependencyBuild=true' '-p:PublishMsi=false' '-p:SkipSigning=true' -v:q
    if ($LASTEXITCODE -ne 0) { throw 'Combined WiX MSI build failed.' }
    $combinedMsi = Get-ChildItem -LiteralPath (Join-Path $root 'msi\Release') -Recurse -Filter 'AutoBIMFusion.msi' -File |
        Select-Object -First 1 -ExpandProperty FullName
    if (-not $combinedMsi) { throw 'Combined fixture MSI was not produced.' }

    $combinedSnapshot = Assert-MsiUninstallContract -MsiPath $combinedMsi `
        -ExpectedRegistryKey 'Software\AutoBIMFusion' `
        -ExpectedBundleFolder 'AutoBIMFusion.bundle' `
        -ExpectedUpgradeCode '{1553A50F-8C1B-4672-944A-435FA8B68E52}' `
        -ExpectPerUserInstallCleanup

    foreach ($year in @(2020, 2026)) {
        if ($snapshots[$year].ProductCode -eq $combinedSnapshot.ProductCode) {
            throw "Combined MSI shares ProductCode with AutoCAD $year."
        }
        foreach ($id in $snapshots[$year].UpgradeCodes) {
            if ($combinedSnapshot.UpgradeCodes -contains $id) { throw "Combined MSI shares UpgradeCode with AutoCAD $year." }
        }
        foreach ($id in $snapshots[$year].ComponentIds) {
            if ($combinedSnapshot.ComponentIds -contains $id) { throw "Combined MSI shares ComponentId with AutoCAD $year." }
        }
    }
    Write-Host "PASS: Combined Release MSI upgrade, cleanup, paths and independent identity. MSI: $combinedMsi"
}
finally {
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue }
}
