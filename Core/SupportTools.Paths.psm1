Set-StrictMode -Version 2.0

function Get-SupportToolsRoot {
    [CmdletBinding()]
    param(
        [string]$Root = $PSScriptRoot
    )

    return (Split-Path -Parent $Root)
}

function Get-SupportToolPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$RelativePath,

        [string]$Root
    )

    if ([string]::IsNullOrWhiteSpace($Root)) {
        $Root = Get-SupportToolsRoot
    }

    return [System.IO.Path]::GetFullPath((Join-Path -Path $Root -ChildPath $RelativePath))
}

function Get-SupportToolsEnvironment {
    [CmdletBinding()]
    param(
        [string]$Root
    )

    if ([string]::IsNullOrWhiteSpace($Root)) {
        $Root = Get-SupportToolsRoot
    }

    [pscustomobject]@{
        ProductName = 'EssilorLuxottica Support Tools'
        SourceRoot = [System.IO.Path]::GetFullPath($Root)
        IsProductionRoot = [System.IO.Path]::GetFullPath($Root) -eq 'C:\APPS\EssilorLuxottica Support Tools'
        PowerShellVersion = $PSVersionTable.PSVersion.ToString()
        ComputerName = $env:COMPUTERNAME
        UserName = $env:USERNAME
    }
}

Export-ModuleMember -Function Get-SupportToolsRoot, Get-SupportToolPath, Get-SupportToolsEnvironment
