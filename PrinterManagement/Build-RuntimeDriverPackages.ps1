# Build-RuntimeDriverPackages.ps1
# Runtime package generation was retired after the driver source was unified.

$ToolRoot = Split-Path -Parent $PSScriptRoot
$DriverRoot = Join-Path $ToolRoot "CorePackages\Printer Drivers"
$CatalogPath = Join-Path $PSScriptRoot "Data\DriverCatalog.draft.json"

Write-Host ""
Write-Host "Printer driver package validation" -ForegroundColor Cyan
Write-Host "The separate Runtime and Runtime Filtered folders are retired." -ForegroundColor Yellow
Write-Host ("Authoritative source: {0}" -f $DriverRoot)
Write-Host ""

if (-not (Test-Path -LiteralPath $DriverRoot -PathType Container)) {
    Write-Host ("ERROR: Driver source not found: {0}" -f $DriverRoot) -ForegroundColor Red
    exit 1
}

if (-not (Test-Path -LiteralPath $CatalogPath -PathType Leaf)) {
    Write-Host ("ERROR: Driver catalog not found: {0}" -f $CatalogPath) -ForegroundColor Red
    exit 1
}

$catalog = Get-Content -LiteralPath $CatalogPath -Raw -Encoding UTF8 | ConvertFrom-Json
$missing = @(
    $catalog.PSObject.Properties | ForEach-Object {
        $entry = $_.Value
        $packagePath = Join-Path $DriverRoot ([string]$entry.PackageFolder)
        $infPath = Join-Path $DriverRoot ([string]$entry.InfPath)

        if (-not (Test-Path -LiteralPath $packagePath -PathType Container) -or
            -not (Test-Path -LiteralPath $infPath -PathType Leaf)) {
            [pscustomobject]@{
                CatalogKey = $_.Name
                Package = $packagePath
                INF = $infPath
            }
        }
    }
)

if ($missing.Count -gt 0) {
    $missing | Format-Table -AutoSize
    Write-Host ("ERROR: {0} catalog entries have missing package or INF paths." -f $missing.Count) -ForegroundColor Red
    exit 1
}

$packageCount = @(Get-ChildItem -LiteralPath $DriverRoot -Directory).Count
Write-Host ("OK: {0} package folders validated against {1} catalog entries." -f $packageCount, @($catalog.PSObject.Properties).Count) -ForegroundColor Green
Write-Host "Use Build-DriverZips.ps1 when the prebuilt ConnectWise ZIP files need to be refreshed."
