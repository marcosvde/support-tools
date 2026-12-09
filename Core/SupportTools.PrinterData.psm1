Set-StrictMode -Version 2.0

function Import-SupportToolsPrinterData {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$DataDirectory,

        [Parameter(Mandatory)]
        [string]$PrinterCatalogPath,

        [Parameter(Mandatory)]
        [string]$DriverCatalogDraftPath,

        [Parameter(Mandatory)]
        [string]$DriverCatalogReviewPath
    )

    $paths = @($PrinterCatalogPath, $DriverCatalogDraftPath, $DriverCatalogReviewPath)
    foreach ($path in $paths) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw "Required data file not found: $path"
        }
    }

    $printerRows = @(Import-Csv -LiteralPath $PrinterCatalogPath -ErrorAction Stop)
    $draftJson = Get-Content -LiteralPath $DriverCatalogDraftPath -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    $draftEntries = @($draftJson.PSObject.Properties | ForEach-Object {
        $value = $_.Value
        [pscustomobject]@{
            Key = $_.Name
            PackageFolder = $value.PackageFolder
            InfPath = $value.InfPath
            DriverName = $value.DriverName
            Architecture = $value.Architecture
            DriverVersion = $value.DriverVersion
            Status = $value.Status
            Confidence = $value.Confidence
            InstallReady = $value.InstallReady
            Notes = $value.Notes
        }
    })
    $reviewEntries = @(Import-Csv -LiteralPath $DriverCatalogReviewPath -ErrorAction Stop)

    [pscustomobject]@{
        PrinterRows = $printerRows
        DriverDraftEntries = $draftEntries
        DriverReviewEntries = $reviewEntries
    }
}

Export-ModuleMember -Function Import-SupportToolsPrinterData
