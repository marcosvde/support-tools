Set-StrictMode -Version 2.0

function Import-SupportToolsActiveDirectoryModule {
    [CmdletBinding()]
    param()

    if (-not (Get-Module -ListAvailable -Name ActiveDirectory)) {
        throw "ActiveDirectory PowerShell module is not installed on this computer."
    }

    Import-Module ActiveDirectory -ErrorAction Stop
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
