# Build-DriverZips.ps1
# Creates prebuilt driver ZIP files for Printer Management ConnectWise fallback.
#
# Output:
#   C:\APPS\EssilorLuxottica Support Tools\CorePackages\Printer Driver Zips\<PackageFolder>.zip
#
# Each ZIP contains the package folder itself, so the endpoint command can expand
# it under C:\ProgramData\EssilorLuxotticaSupportTools\PrinterManagement\Drivers and use the
# relative INF path from DriverCatalog.draft.json.

param(
    [string]$Filter = "",
    [switch]$Force
)

$Root = Split-Path -Parent $PSScriptRoot
$DraftPath = Join-Path $PSScriptRoot "Data\DriverCatalog.draft.json"
$ZipRoot = Join-Path $Root "CorePackages\Printer Driver Zips"
$Sources = @(
    (Join-Path $Root "CorePackages\Printer Drivers")
)

if (-not (Test-Path -LiteralPath $DraftPath)) {
    Write-Host "ERROR: DriverCatalog.draft.json not found at: $DraftPath" -ForegroundColor Red
    exit 1
}

New-Item -ItemType Directory -Path $ZipRoot -Force | Out-Null

$draft = Get-Content -LiteralPath $DraftPath -Raw -Encoding UTF8 | ConvertFrom-Json
$entries = @($draft.PSObject.Properties)
if ($Filter) {
    $entries = @($entries | Where-Object { $_.Name -like "*$Filter*" })
}

Write-Host ""
Write-Host "Build-DriverZips" -ForegroundColor Cyan
Write-Host ("ZIP output : {0}" -f $ZipRoot)
if ($Filter) { Write-Host ("Filter     : {0}" -f $Filter) -ForegroundColor Yellow }
Write-Host ("Entries    : {0}" -f $entries.Count)
Write-Host ""

$summary = New-Object System.Collections.Generic.List[pscustomobject]

foreach ($prop in $entries) {
    $entry = $prop.Value
    $packageFolder = [string]$entry.PackageFolder
    $infPath = [string]$entry.InfPath
    $driverName = [string]$entry.DriverName

    if ([string]::IsNullOrWhiteSpace($packageFolder) -or [string]::IsNullOrWhiteSpace($infPath)) {
        $summary.Add([pscustomobject]@{
            Package = $packageFolder
            Driver = $driverName
            Status = "Skipped"
            ZIP = ""
            Notes = "Missing PackageFolder or InfPath"
        })
        continue
    }

    $sourcePkg = $null
    $sourceTier = $null
    foreach ($base in $Sources) {
        if (Test-Path -LiteralPath (Join-Path $base $infPath)) {
            $sourcePkg = Join-Path $base $packageFolder
            $sourceTier = Split-Path -Leaf $base
            break
        }
    }

    $zipPath = Join-Path $ZipRoot ("{0}.zip" -f $packageFolder)
    if (-not $sourcePkg -or -not (Test-Path -LiteralPath $sourcePkg)) {
        $summary.Add([pscustomobject]@{
            Package = $packageFolder
            Driver = $driverName
            Status = "Error"
            ZIP = $zipPath
            Notes = "Source package not found"
        })
        continue
    }

    if ((Test-Path -LiteralPath $zipPath) -and -not $Force) {
        $existingItem = Get-Item -LiteralPath $zipPath
        if ($existingItem.Length -gt 0) {
            $sizeMb = [math]::Round($existingItem.Length / 1MB, 1)
            $summary.Add([pscustomobject]@{
                Package = $packageFolder
                Driver = $driverName
                Status = "Exists"
                ZIP = $zipPath
                Notes = "$sizeMb MB; use -Force to rebuild"
            })
            continue
        }
        Write-Host ("Rebuilding empty ZIP: {0}" -f $zipPath) -ForegroundColor Yellow
    }

    try {
        Compress-Archive -LiteralPath $sourcePkg -DestinationPath $zipPath -Force -ErrorAction Stop
        $sizeMb = [math]::Round((Get-Item -LiteralPath $zipPath).Length / 1MB, 1)
        $summary.Add([pscustomobject]@{
            Package = $packageFolder
            Driver = $driverName
            Status = "OK"
            ZIP = $zipPath
            Notes = "$sizeMb MB from $sourceTier"
        })
    }
    catch {
        $summary.Add([pscustomobject]@{
            Package = $packageFolder
            Driver = $driverName
            Status = "Error"
            ZIP = $zipPath
            Notes = $_.Exception.Message
        })
    }
}

$summary | Format-Table Package, Status, Notes -AutoSize

$ok = @($summary | Where-Object Status -eq "OK").Count
$exists = @($summary | Where-Object Status -eq "Exists").Count
$skipped = @($summary | Where-Object Status -eq "Skipped").Count
$errors = @($summary | Where-Object Status -eq "Error").Count
$color = if ($errors -gt 0) { "Red" } else { "Green" }

Write-Host ""
Write-Host ("Done. Created: {0} | Existing: {1} | Skipped: {2} | Errors: {3}" -f $ok, $exists, $skipped, $errors) -ForegroundColor $color
Write-Host ("Driver ZIPs saved to: {0}" -f $ZipRoot) -ForegroundColor Cyan
Write-Host ""

if ($errors -gt 0) { exit 1 }
