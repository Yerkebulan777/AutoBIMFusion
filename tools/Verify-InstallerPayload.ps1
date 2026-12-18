param(
    [Parameter(Mandatory = $true)][string]$PayloadDir,
    [Parameter(Mandatory = $true)][string]$Version,
    [Nullable[int]]$Year = $null
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'New-InstallerPayload.ps1')

if ($null -ne $Year) {
    if ($Year -lt 2019 -or $Year -gt 2027) { throw "Year must be between 2019 and 2027 (got $Year)." }
    Assert-InstallerPayload -Destination $PayloadDir -Version $Version -Year $Year
}
else {
    Assert-InstallerPayload -Destination $PayloadDir -Version $Version -AllYears
}

$label = if ($null -ne $Year) { "AutoCAD $Year" } else { 'AutoCAD 2019-2027' }
Write-Host "Verified installer payload: managed DLLs and autoload registration for $label."
