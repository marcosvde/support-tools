Set-StrictMode -Version 2.0

function Import-SupportToolsActiveDirectoryModule {
    [CmdletBinding()]
    param()

    if (-not (Get-Module -ListAvailable -Name ActiveDirectory)) {
        throw "ActiveDirectory PowerShell module is not installed on this computer."
    }

    # Skip the AD: drive (it contacts a domain controller while loading and no tool uses it).
    $previousLoadDefaultDrive = $env:ADPS_LoadDefaultDrive
    try { $env:ADPS_LoadDefaultDrive = '0'; Import-Module ActiveDirectory -ErrorAction Stop }
    finally { $env:ADPS_LoadDefaultDrive = $previousLoadDefaultDrive }
}

function Get-SupportToolsCredentialTypeFromDistinguishedName {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$DistinguishedName
    )

    if ($DistinguishedName -like "*OU=T3,*") {
        return 'AD3'
    }

    return 'AD2'
}

function Get-SupportToolsLocalAdminAccountName {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$DistinguishedName
    )

    if ($DistinguishedName -like "*OU=T3,*") {
        return 'LocalAdminIndus'
    }

    return 'LocalAdmin'
}

Export-ModuleMember -Function Import-SupportToolsActiveDirectoryModule, Get-SupportToolsCredentialTypeFromDistinguishedName, Get-SupportToolsLocalAdminAccountName
