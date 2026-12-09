Set-StrictMode -Version 2.0

function Sort-SupportToolsPrinterCatalog {
    [CmdletBinding()]
    param(
        [object[]]$Rows
    )

    return @($Rows | Sort-Object `
        @{ Expression = { if ($_.PRINTER -match '^CARP(\d+)$') { 0 } else { 1 } }; Ascending = $true },
        @{ Expression = { if ($_.PRINTER -match '^CARP(\d+)$') { [int]$matches[1] } else { [int]::MaxValue } }; Ascending = $true },
        @{ Expression = { [string]$_.PRINTER }; Ascending = $true })
}

function Get-SupportToolsDriverCatalogEntry {
    [CmdletBinding()]
    param(
        [object[]]$Entries,
        [string]$Brand,
        [string]$Model
    )

    $key = '{0}|{1}' -f $Brand, $Model
    return $Entries | Where-Object { $_.Key -eq $key } | Select-Object -First 1
}

function Get-SupportToolsReviewCatalogEntry {
    [CmdletBinding()]
    param(
        [object[]]$Entries,
        [string]$Brand,
        [string]$Model
    )

    return $Entries | Where-Object {
        $_.BRAND -eq $Brand -and $_.MODEL -eq $Model
    } | Select-Object -First 1
}

Export-ModuleMember -Function Sort-SupportToolsPrinterCatalog, Get-SupportToolsDriverCatalogEntry, Get-SupportToolsReviewCatalogEntry
