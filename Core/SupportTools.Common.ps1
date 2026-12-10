# Shared helper functions used by several GUI tools. Dot-source this file; functions stay in the caller's script scope.
# Only pure helpers live here (no credentials, no UI controls, no script-scope state).
function Test-RunningAsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Escape-SingleQuotedString {
    param([string]$Value)
    if ($null -eq $Value) { return "" }
    return $Value.Replace("'", "''")
}

function Get-DeviceTypeFromAdComputer {
    param([object]$AdComputer)
    if ($AdComputer.ExtensionAttribute14 -match "Laptop") { return "Laptop" }
    if ($AdComputer.ExtensionAttribute14 -match "Desktop") { return "Desktop" }
    if ($AdComputer.DistinguishedName -match "OU=(Office|Industrial)-Laptops") { return "Laptop" }
    if ($AdComputer.DistinguishedName -match "OU=(Office|Industrial)-Desktops") { return "Desktop" }
    return "Unknown"
}

function Get-DeviceTypeFromGroupNames {
    param([string[]]$GroupNames)
    $joined = ($GroupNames -join " ")
    if ($joined -match "(?i)laptop") { return "Laptop" }
    if ($joined -match "(?i)desktop") { return "Desktop" }
    return "Unknown"
}

function Get-DeviceTypeFromIntuneManagedDevice {
    param([object]$ManagedDevice)

    if (-not $ManagedDevice) { return "Unknown" }

    $category = [string]$ManagedDevice.deviceCategoryDisplayName
    if ($category -match "(?i)laptop|notebook|portable") { return "Laptop" }
    if ($category -match "(?i)desktop|workstation|thin client") { return "Desktop" }

    $model = [string]$ManagedDevice.model
    $manufacturer = [string]$ManagedDevice.manufacturer
    $combined = "$manufacturer $model"

    if ($combined -match "(?i)\b(latitude|thinkpad|elitebook|probook|zbook|surface laptop|surface pro|notebook|laptop|mobile workstation)\b") {
        return "Laptop"
    }

    if ($combined -match "(?i)\b(optiplex|thinkcentre|elitedesk|prodesk|desktop|thin client|wyse|sff|small form factor|micro form factor|tower)\b") {
        return "Desktop"
    }

    return "Unknown"
}

function Get-LocalAdminAccountName {
    param([object]$Device)
    if ($Device -and -not $Device.IsIntuneOnly -and $Device.Tier -eq "T3") { return "LocalAdminIndus" }
    return "LocalAdmin"
}

function New-EntraLapsPortalUrl {
    param([string]$ObjectId)
    if ([string]::IsNullOrWhiteSpace($ObjectId)) { return $null }
    return "https://entra.microsoft.com/#view/Microsoft_AAD_Devices/DeviceDetailsMenuBlade/~/LocalAdminPassword/objectId/$ObjectId"
}

function Get-BrowserExecutablePath {
    param([string]$BrowserName)
    $candidatePaths = @()
    $programFiles = [Environment]::GetEnvironmentVariable("ProgramFiles")
    $programFilesX86 = [Environment]::GetEnvironmentVariable("ProgramFiles(x86)")
    $localAppData = [Environment]::GetEnvironmentVariable("LOCALAPPDATA")
    $basePaths = @($programFiles, $programFilesX86, $localAppData) | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) }
    if ($BrowserName -eq "Edge") {
        foreach ($basePath in $basePaths) { $candidatePaths += (Join-Path $basePath "Microsoft\Edge\Application\msedge.exe") }
    }
    elseif ($BrowserName -eq "Chrome") {
        foreach ($basePath in $basePaths) { $candidatePaths += (Join-Path $basePath "Google\Chrome\Application\chrome.exe") }
    }
    foreach ($path in $candidatePaths) {
        if (-not [string]::IsNullOrWhiteSpace($path) -and (Test-Path -LiteralPath $path)) { return $path }
    }
    return $null
}

function Import-RequiredGraphModules {
    # Direct Graph REST reads need only the authentication module (fast to load).
    Import-SupportToolsGraphModules -AuthenticationOnly
}

function Import-RequiredADModule {
    if (-not (Get-Module -ListAvailable -Name ActiveDirectory)) {
        throw "ActiveDirectory PowerShell module is not installed on this computer."
    }
    Import-Module ActiveDirectory -ErrorAction Stop
}
