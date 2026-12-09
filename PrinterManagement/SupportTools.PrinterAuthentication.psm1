# Compatibility entry points; all dashboard tools use the shared sign-in owner.
Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'Core\SupportTools.GraphAuthentication.psm1') -ErrorAction Stop

function Invoke-PrinterGraphSignIn {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Owner,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string[]]$Scopes,
        [Parameter(Mandatory)][string]$GraphModulePath)
    # Printer Management already guards its actions and keeps EXIT for cancellation.
    Invoke-SupportToolsGraphSignIn -Owner $Owner -Scopes $Scopes -GraphModulePath $GraphModulePath -PreserveOwnerContent
}

function Request-PrinterGraphSignInClose {
    [CmdletBinding()]param([Parameter(Mandatory)][object]$Owner)
    Request-SupportToolsGraphSignInClose -Owner $Owner
}

Export-ModuleMember -Function Invoke-PrinterGraphSignIn,Request-PrinterGraphSignInClose
