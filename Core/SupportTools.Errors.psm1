Set-StrictMode -Version 2.0

function Get-SupportToolsErrorMessage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Management.Automation.ErrorRecord]$ErrorRecord
    )

    if ($ErrorRecord.Exception -and -not [string]::IsNullOrWhiteSpace($ErrorRecord.Exception.Message)) {
        return $ErrorRecord.Exception.Message
    }

    return $ErrorRecord.ToString()
}

Export-ModuleMember -Function Get-SupportToolsErrorMessage
