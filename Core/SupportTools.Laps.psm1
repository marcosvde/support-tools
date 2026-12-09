Set-StrictMode -Version 2.0

function ConvertFrom-SupportToolsLapsPassword {
    [CmdletBinding()]
    param(
        [object]$RawValue
    )

    if ($null -eq $RawValue) {
        return $null
    }

    $rawText = [string]$RawValue
    if ([string]::IsNullOrWhiteSpace($rawText)) {
        return $null
    }

    try {
        $json = $rawText | ConvertFrom-Json -ErrorAction Stop
        foreach ($propertyName in @('p', 'password', 'Password')) {
            $property = $json.PSObject.Properties[$propertyName]
            if ($null -ne $property -and -not [string]::IsNullOrWhiteSpace([string]$property.Value)) {
                return [string]$property.Value
            }
        }
        return $null
    }
    catch {
        # Some environments expose the LAPS value as opaque plain text.
    }

    return $rawText
}

Export-ModuleMember -Function ConvertFrom-SupportToolsLapsPassword
