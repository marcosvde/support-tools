Set-StrictMode -Version 2.0
# Prerequisites that are not part of the release: the Microsoft Graph PowerShell modules used by the
# Microsoft (Entra ID / Intune) sign-in and device lookups. They are installed for the current user only
# (no administrator rights) from the PowerShell Gallery, after the technician agrees.

$script:GraphModules = @('Microsoft.Graph.Authentication', 'Microsoft.Graph.Identity.DirectoryManagement')

function Get-SupportToolsMissingGraphModules {
    @($script:GraphModules | Where-Object { -not (Get-Module -ListAvailable -Name $_ -ErrorAction SilentlyContinue) })
}

function Install-SupportToolsGraphModules {
    # Returns the names installed; throws when something is still missing afterwards.
    [CmdletBinding()]
    param()
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
    $missing = @(Get-SupportToolsMissingGraphModules)
    if ($missing.Count -eq 0) { return @() }
    $previous = $ProgressPreference; $ProgressPreference = 'SilentlyContinue'
    try {
        $provider = Get-PackageProvider -Name NuGet -ListAvailable -ErrorAction SilentlyContinue | Where-Object { $_.Version -ge [version]'2.8.5.201' }
        if (-not $provider) { $null = Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Scope CurrentUser -Force -ForceBootstrap -ErrorAction Stop }
        foreach ($name in $missing) {
            Install-Module -Name $name -Scope CurrentUser -Repository PSGallery -Force -AllowClobber -Confirm:$false -ErrorAction Stop
        }
    }
    finally { $ProgressPreference = $previous }
    $still = @(Get-SupportToolsMissingGraphModules)
    if ($still.Count -gt 0) { throw "Still missing after installation: $($still -join ', ')." }
    return $missing
}

Export-ModuleMember -Function Get-SupportToolsMissingGraphModules, Install-SupportToolsGraphModules
