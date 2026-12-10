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
    # Skip the AD: drive: the module would otherwise contact a domain controller while loading, and no tool uses that drive.
    $previousLoadDefaultDrive = $env:ADPS_LoadDefaultDrive
    try { $env:ADPS_LoadDefaultDrive = '0'; Import-Module ActiveDirectory -ErrorAction Stop }
    finally { $env:ADPS_LoadDefaultDrive = $previousLoadDefaultDrive }
}

function Add-SessionRun {
        param(
            [string]$Label,
            [string]$Value,
            [System.Windows.Media.Brush]$Brush
        )

        $labelRun = New-Object System.Windows.Documents.Run("${Label}: ")
        $labelRun.Foreground = $Brush
        $labelRun.FontWeight = "Bold"
        $SessionStatusBlock.Inlines.Add($labelRun)

        $valueRun = New-Object System.Windows.Documents.Run($Value)
        $valueRun.Foreground = $Brush
        $SessionStatusBlock.Inlines.Add($valueRun)
        $SessionStatusBlock.Inlines.Add((New-Object System.Windows.Documents.LineBreak))
    }

function Get-TrustedHostsFixCommand {
    if (-not $global:CurrentDevice) { throw "Search for a target computer first." }
    $target = Escape-SingleQuotedString -Value $global:CurrentDevice.Name
    $scriptText = @'
$Target = '__TARGET__'
Set-Service -Name WinRM -StartupType Automatic -ErrorAction SilentlyContinue
Start-Service WinRM -ErrorAction SilentlyContinue
$Path = 'WSMan:\localhost\Client\TrustedHosts'
$Current = (Get-Item $Path).Value
if ([string]::IsNullOrWhiteSpace($Current)) {
    Set-Item $Path -Value $Target -Force
} elseif (($Current -split ',') -notcontains $Target) {
    Set-Item $Path -Value $Target -Concatenate -Force
}
Get-Item $Path
'@
    return ConvertTo-OneLinePowerShellCommand -ScriptText ($scriptText.Replace("__TARGET__", $target))
}

function Set-Status {
    param(
        [string]$Text,
        [string]$Color = "Black"
    )

    $StatusBlock.Text = $Text
    $StatusBlock.Foreground = [System.Windows.Media.Brushes]::$Color
}

function New-TemporaryAdminDrive {
    param(
        [string]$ComputerName,
        [pscredential]$Credential
    )

    $driveName = "RIV" + ([guid]::NewGuid().ToString("N").Substring(0,8))
    $root = "\\$ComputerName\C$"

    New-PSDrive -Name $driveName -PSProvider FileSystem -Root $root -Credential $Credential -Scope Script -ErrorAction Stop | Out-Null
    return [pscustomobject]@{
        Name = $driveName
        Root = "${driveName}:"
    }
}

function Clear-Output {
    if ($OutputBox -and $OutputBox.Document) {
        $OutputBox.Document.Blocks.Clear()
    }
}

function Get-ManualLocalAdminCredential {
    param([object]$Device)
    $accountName = Get-LocalAdminAccountName -Device $Device
    $username = "{0}\{1}" -f $Device.Name.ToUpper(), $accountName
    return Show-ManualLocalAdminCredentialDialog -Device $Device -Username $username
}

function Write-ModuleError {
    param([Parameter(Mandatory)][System.Management.Automation.ErrorRecord]$ErrorRecord,[Parameter(Mandatory)][string]$Operation)
    $message = Get-SupportToolsErrorMessage -ErrorRecord $ErrorRecord
    Write-SupportToolsLog -Level Error -Message "$global:SupportToolsModuleName operation '$Operation' failed: $message"
    return $message
}

function Ensure-GraphScopes {
    param([string[]]$Scopes)
    Invoke-SupportToolsGraphSignIn -Owner $window -GraphModulePath (Join-Path $supportToolsRoot 'Core\SupportTools.Graph.psm1') -Scopes $Scopes | Out-Null
}

function Remove-TemporaryAdminDrive {
    param([string]$Name)

    if ([string]::IsNullOrWhiteSpace($Name)) { return }
    try { Remove-PSDrive -Name $Name -Force -ErrorAction SilentlyContinue } catch { }
}

function Connect-GraphSession {
    Import-RequiredGraphModules
    $context = Invoke-SupportToolsGraphSignIn -Owner $window -GraphModulePath (Join-Path $supportToolsRoot 'Core\SupportTools.Graph.psm1') -Scopes @("Device.Read.All", "DeviceManagementManagedDevices.Read.All")
    $global:GraphConnected = $true
    $global:GraphUser = if ($context.Account) { $context.Account } else { "Connected" }
    Update-SessionStatusText
}

function Convert-PasswordToCredential {
    param(
        [Parameter(Mandatory=$true)]
        [string]$ComputerName,
        [Parameter(Mandatory=$true)]
        [System.Security.SecureString]$Password,
        [string]$AccountName = "LocalAdmin"
    )

    $localAdminUser = "{0}\{1}" -f $ComputerName.ToUpper(), $AccountName
    return [pscredential]::new($localAdminUser, $Password)
}

function ConvertTo-OneLinePowerShellCommand {
    param([Parameter(Mandatory=$true)][string]$ScriptText)

    $flatStatements = New-Object System.Collections.Generic.List[string]
    foreach ($line in ($ScriptText -split "(`r`n|`n|`r)")) {
        $trimmed = $line.Trim()
        if (-not [string]::IsNullOrWhiteSpace($trimmed)) {
            [void]$flatStatements.Add($trimmed.TrimEnd(';'))
        }
    }

    $body = ($flatStatements.ToArray() -join '; ')
    if ([string]::IsNullOrWhiteSpace($body)) {
        throw "ConvertTo-OneLinePowerShellCommand received an empty script body."
    }

    $command = "& { $body }"
    return "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -Command `"$command`""
}

function Get-AdLapsLocalAdminCredential {
    param([object]$Device)

    Import-RequiredADModule

    $credType = if ($Device.Tier -eq "T3") { "AD3" } else { "AD2" }
    $adCred = Get-AdminCredential -Type $credType

    $lapsComputer = Get-ADComputer -Server $ADServer -Identity $Device.Location `
        -Properties msLAPS-Password `
        -Credential $adCred `
        -ErrorAction Stop

    $password = Get-PasswordFromMsLapsAttribute -RawValue $lapsComputer.'msLAPS-Password'
    if ([string]::IsNullOrWhiteSpace($password)) {
        throw "AD LAPS password is empty or unreadable for $($Device.Name)."
    }

    $securePassword = ConvertTo-SecureString $password -AsPlainText -Force
    $accountName = Get-LocalAdminAccountName -Device $Device
    return Convert-PasswordToCredential -ComputerName $Device.Name -Password $securePassword -AccountName $accountName
}

function Get-GraphDeviceByName {
    param([string]$ComputerName)

    $safeName = $ComputerName.Replace("'", "''")
    $properties = @(
        "id",
        "deviceId",
        "displayName",
        "accountEnabled",
        "operatingSystem",
        "operatingSystemVersion",
        "trustType",
        "isCompliant",
        "isManaged",
        "managementType",
        "approximateLastSignInDateTime"
    )

    $devices = @(Get-SupportToolsGraphDevice -Filter "displayName eq '$safeName'" -Property $properties -ConsistencyLevel eventual -ErrorAction Stop)
    if ($devices.Count -eq 0) {
        $devices = @(Get-SupportToolsGraphDevice -Search "`"displayName:$ComputerName`"" -Property $properties -ConsistencyLevel eventual -ErrorAction SilentlyContinue)
    }

    if ($devices.Count -eq 0) { return $null }
    return ($devices | Sort-Object DisplayName | Select-Object -First 1)
}

function Get-GraphDeviceGroupNames {
    param([string]$ObjectId)

    $names = @()
    try {
        $groups = @(Get-SupportToolsGraphDeviceMemberOf -DeviceId $ObjectId -All -ErrorAction Stop)
        foreach ($group in $groups) {
            if ($group.AdditionalProperties -and $group.AdditionalProperties.ContainsKey("displayName")) {
                $names += [string]$group.AdditionalProperties["displayName"]
            }
            elseif ($group.DisplayName) {
                $names += [string]$group.DisplayName
            }
        }
    }
    catch {
        Write-OutputLine ("[WARN] Could not read Entra group membership: {0}" -f $_.Exception.Message) "Orange"
    }

    return $names
}

function Get-IntuneManagedDevice {
    param(
        [string]$ComputerName,
        [string]$AzureAdDeviceId
    )

    try {
        Ensure-GraphScopes -Scopes @("DeviceManagementManagedDevices.Read.All")
    }
    catch {
        Write-OutputLine ("[WARN] Could not access Intune managed device details: {0}" -f $_.Exception.Message) "Orange"
        return $null
    }

    $filters = @()
    if (-not [string]::IsNullOrWhiteSpace($AzureAdDeviceId)) {
        $filters += "azureADDeviceId eq '$($AzureAdDeviceId.Replace("'", "''"))'"
    }
    if (-not [string]::IsNullOrWhiteSpace($ComputerName)) {
        $safeName = $ComputerName.Replace("'", "''")
        $filters += "deviceName eq '$safeName'"
    }

    foreach ($filter in $filters) {
        try {
            $encodedFilter = [System.Uri]::EscapeDataString($filter)
            $response = Invoke-MgGraphRequest -Method GET -Uri "https://graph.microsoft.com/v1.0/deviceManagement/managedDevices?`$filter=$encodedFilter" -ErrorAction Stop
            $devices = @($response.value)
            if ($devices.Count -gt 0) {
                return ($devices | Sort-Object deviceName | Select-Object -First 1)
            }
        }
        catch {
            Write-OutputLine ("[WARN] Could not read Intune managed device details: {0}" -f $_.Exception.Message) "Orange"
            return $null
        }
    }

    return $null
}

function Get-PasswordFromMsLapsAttribute {
    param([object]$RawValue)

    if ($null -eq $RawValue) { return $null }

    $rawText = [string]$RawValue
    if ([string]::IsNullOrWhiteSpace($rawText)) { return $null }

    try {
        $json = $rawText | ConvertFrom-Json -ErrorAction Stop
        if ($json.p) { return [string]$json.p }
        if ($json.password) { return [string]$json.password }
        if ($json.Password) { return [string]$json.Password }
    }
    catch {
        # Some environments may expose the value as plain text.
    }

    return $rawText
}

function Get-RemoteAccessErrorCategory {
    param([string]$Message)
    if ([string]::IsNullOrWhiteSpace($Message)) { return "Unknown" }
    if ($Message -match "0x8009030e|0x80090311|TrustedHosts|server identity could not be verified|specified logon session does not exist") { return "TrustedHosts" }
    if ($Message -match "Access is denied|System error 5") { return "RemoteUacOrAccessDenied" }
    return "Other"
}

function Get-RemoteAccessPreparationCommand {
    $scriptText = @'
$ErrorActionPreference = 'Stop'
$Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
New-ItemProperty -Path $Path -Name 'LocalAccountTokenFilterPolicy' -PropertyType DWord -Value 1 -Force | Out-Null
Set-Service -Name LanmanServer -StartupType Automatic
if ((Get-Service LanmanServer).Status -ne 'Running') { Start-Service LanmanServer }
Set-Service -Name WinRM -StartupType Automatic
if ((Get-Service WinRM).Status -ne 'Running') { Start-Service WinRM }
Enable-PSRemoting -Force -SkipNetworkProfileCheck | Out-Null
Enable-NetFirewallRule -DisplayGroup 'File and Printer Sharing','Windows Remote Management','Windows Management Instrumentation' -ErrorAction SilentlyContinue
Write-Output '=== ESSILORLUXOTTICA REMOTE ACCESS PREPARATION ==='
Write-Output ('LocalAccountTokenFilterPolicy = ' + (Get-ItemPropertyValue -Path $Path -Name 'LocalAccountTokenFilterPolicy'))
Write-Output ('LanmanServer = ' + (Get-Service LanmanServer).Status)
Write-Output ('WinRM = ' + (Get-Service WinRM).Status)
Write-Output ('C$ share = ' + [bool](Get-SmbShare -Name 'C$' -ErrorAction SilentlyContinue))
try { Test-WSMan localhost -ErrorAction Stop | Out-Null; 'WSMan = OK' } catch { 'WSMan = FAILED - ' + $_.Exception.Message }
Write-Output 'COMPLETED'
'@
    return ConvertTo-OneLinePowerShellCommand -ScriptText $scriptText
}

function Open-EntraLapsPortal {
    param(
        [string]$Url,
        [string]$BrowserName = "Default browser"
    )

    if ([string]::IsNullOrWhiteSpace($Url)) {
        [System.Windows.MessageBox]::Show(
            "No Entra LAPS page is available for the current device.",
            "Open Entra LAPS",
            "OK",
            "Information"
        ) | Out-Null
        return
    }

    if ([string]::IsNullOrWhiteSpace($BrowserName) -or $BrowserName -eq "Default browser") {
        Start-Process $Url
        return
    }

    $browserPath = Get-BrowserExecutablePath -BrowserName $BrowserName
    if ($browserPath) {
        Start-Process -FilePath $browserPath -ArgumentList @($Url)
        return
    }

    [System.Windows.MessageBox]::Show(
        "$BrowserName was not found on this computer. Opening with the default browser instead.",
        "Open Entra LAPS",
        "OK",
        "Information"
    ) | Out-Null

    Start-Process $Url
}

function Reset-DeviceFields {
    $global:CurrentDevice = $null
    $NameBlock.Text = ""
    $SourceBlock.Text = ""
    $DeviceTypeBlock.Text = ""
    $LocationBlock.Text = ""
    $LocalAdminBox.Text = ""
    $InstallButton.IsEnabled = $false
    if ($CopyTrustedHostsButton) { $CopyTrustedHostsButton.IsEnabled = $false }
    if ($CopyConnectWiseRepairButton) { $CopyConnectWiseRepairButton.IsEnabled = $false }
    Set-Status "" "Black"
}

function Search-ActiveDirectoryDevice {
    param([string]$ComputerName)

    Import-RequiredADModule

    try {
        $adObj = Invoke-RiversideADRead -Command Get-ADComputer -Parameters @{ Server=$ADServer; Identity=$ComputerName; Properties=@('ExtensionAttribute14','DistinguishedName','Enabled') }
    }
    catch {
        if ($_.FullyQualifiedErrorId -match 'ADIdentityNotFoundException') { return $null }
        throw
    }

    $tier = if ($adObj.DistinguishedName -like "*OU=T3,*") { "T3" } else { "T2" }
    $deviceType = Get-DeviceTypeFromAdComputer -AdComputer $adObj
    $reachability = Test-NetworkReachability -ComputerName $ComputerName

    return [pscustomobject]@{
        Name = $adObj.Name
        Source = "Active Directory ELCORP"
        Tier = $tier
        DeviceType = $deviceType
        Location = $adObj.DistinguishedName
        IsIntuneOnly = $false
        Reachability = $reachability
        GraphDeviceId = $null
        GraphObjectId = $null
        GroupNames = @()
    }
}

function Search-EntraDevice {
    param([string]$ComputerName)

    Connect-GraphSession
    if(-not $window.IsVisible -or $ComputerNameBox.Text.Trim() -ine $ComputerName){
        throw [OperationCanceledException]::new('The search input changed or the window closed during Microsoft sign-in. Search again.')
    }

    $device = Get-GraphDeviceByName -ComputerName $ComputerName
    if (-not $device) { return $null }

    $groupNames = Get-GraphDeviceGroupNames -ObjectId $device.Id
    $deviceType = Get-DeviceTypeFromGroupNames -GroupNames $groupNames
    $managedDevice = Get-IntuneManagedDevice -ComputerName $ComputerName -AzureAdDeviceId $device.DeviceId
    $intuneDeviceType = Get-DeviceTypeFromIntuneManagedDevice -ManagedDevice $managedDevice
    if ($deviceType -eq "Unknown" -and $intuneDeviceType -ne "Unknown") {
        $deviceType = $intuneDeviceType
    }
    $reachability = Test-NetworkReachability -ComputerName $ComputerName

    $locationLines = @(
        "Device ID: $($device.DeviceId)",
        "Object ID: $($device.Id)",
        "Trust Type: $($device.TrustType)",
        "Managed: $($device.IsManaged)",
        "Compliant: $($device.IsCompliant)",
        "Management Type: $($device.ManagementType)",
        "Last Sign-In: $($device.ApproximateLastSignInDateTime)"
    )

    if ($managedDevice) {
        $locationLines += "Intune Managed Device ID: $($managedDevice.id)"
        $locationLines += "Intune Device Name: $($managedDevice.deviceName)"
        $locationLines += "Intune Category: $($managedDevice.deviceCategoryDisplayName)"
        $locationLines += "Manufacturer: $($managedDevice.manufacturer)"
        $locationLines += "Model: $($managedDevice.model)"
        $locationLines += "Serial Number: $($managedDevice.serialNumber)"
    }

    if ($groupNames.Count -gt 0) {
        $locationLines += "Groups: $($groupNames -join ', ')"
    }

    return [pscustomobject]@{
        Name = $device.DisplayName
        Source = "Intune / Entra"
        Tier = "Intune"
        DeviceType = $deviceType
        Location = ($locationLines -join [Environment]::NewLine)
        IsIntuneOnly = $true
        Reachability = $reachability
        GraphDeviceId = $device.DeviceId
        GraphObjectId = $device.Id
        EntraLapsUrl = New-EntraLapsPortalUrl -ObjectId $device.Id
        GroupNames = $groupNames
        IntuneManagedDevice = $managedDevice
    }
}

function Set-ClipboardText {
    param(
        [Parameter(Mandatory=$true)][string]$Text,
        [string]$Label = "Command"
    )

    Set-Clipboard -Value $Text
    Write-OutputLine ("[OK] {0} copied to clipboard." -f $Label) "Green"
    if ($FooterStatusBlock) { $FooterStatusBlock.Text = "$Label copied to clipboard." }
}

function Show-ManualLocalAdminCredentialDialog {
    param(
        [Parameter(Mandatory=$true)][object]$Device,
        [Parameter(Mandatory=$true)][string]$Username
    )

    $dialog = New-Object System.Windows.Window
    $dialog.Title = "Intune / Entra LocalAdmin LAPS"
    $dialog.Width = 500
    $dialog.Height = 330
    $dialog.MinWidth = 500
    $dialog.MinHeight = 330
    $dialog.ResizeMode = "NoResize"
    $dialog.WindowStartupLocation = "CenterOwner"
    $dialog.ShowInTaskbar = $false
    $dialog.Background = "#F3F5F7"
    if ($window) { $dialog.Owner = $window }

    $outer = New-Object System.Windows.Controls.Grid
    $outer.Margin = New-Object System.Windows.Thickness(16)
    $dialog.Content = $outer

    foreach ($h in @("Auto","Auto","Auto","Auto","Auto","*","Auto")) {
        $outer.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = $h }))
    }

    $title = New-Object System.Windows.Controls.TextBlock
    $title.Text = "Intune / Entra LAPS password required"
    $title.FontSize = 16
    $title.FontWeight = "SemiBold"
    $title.Foreground = "#243447"
    $title.Margin = New-Object System.Windows.Thickness(0,0,0,8)
    [System.Windows.Controls.Grid]::SetRow($title, 0)
    [void]$outer.Children.Add($title)

    $message = New-Object System.Windows.Controls.TextBlock
    $message.Text = "Open the Entra LAPS page if needed, then paste the LocalAdmin password below."
    $message.TextWrapping = "Wrap"
    $message.Foreground = "#34495E"
    $message.Margin = New-Object System.Windows.Thickness(0,0,0,12)
    [System.Windows.Controls.Grid]::SetRow($message, 1)
    [void]$outer.Children.Add($message)

    $usernameLabel = New-Object System.Windows.Controls.TextBlock
    $usernameLabel.Text = "User name:"
    $usernameLabel.Foreground = "#5A6673"
    $usernameLabel.Margin = New-Object System.Windows.Thickness(0,0,0,4)
    [System.Windows.Controls.Grid]::SetRow($usernameLabel, 2)
    [void]$outer.Children.Add($usernameLabel)

    $usernameBox = New-Object System.Windows.Controls.TextBox
    $usernameBox.Text = $Username
    $usernameBox.IsReadOnly = $true
    $usernameBox.Height = 30
    $usernameBox.Padding = New-Object System.Windows.Thickness(6,4,6,4)
    $usernameBox.Margin = New-Object System.Windows.Thickness(0,0,0,10)
    [System.Windows.Controls.Grid]::SetRow($usernameBox, 3)
    [void]$outer.Children.Add($usernameBox)

    $passwordGrid = New-Object System.Windows.Controls.Grid
    $passwordGrid.Margin = New-Object System.Windows.Thickness(0,0,0,12)
    $passwordGrid.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition -Property @{ Width = "*" }))
    $passwordGrid.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition -Property @{ Width = "10" }))
    $passwordGrid.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition -Property @{ Width = "170" }))
    [System.Windows.Controls.Grid]::SetRow($passwordGrid, 4)
    [void]$outer.Children.Add($passwordGrid)

    $passwordStack = New-Object System.Windows.Controls.StackPanel
    [System.Windows.Controls.Grid]::SetColumn($passwordStack, 0)
    [void]$passwordGrid.Children.Add($passwordStack)

    $passwordLabel = New-Object System.Windows.Controls.TextBlock
    $passwordLabel.Text = "Password:"
    $passwordLabel.Foreground = "#5A6673"
    $passwordLabel.Margin = New-Object System.Windows.Thickness(0,0,0,4)
    [void]$passwordStack.Children.Add($passwordLabel)

    $passwordBox = New-Object System.Windows.Controls.PasswordBox
    $passwordBox.Height = 30
    $passwordBox.Padding = New-Object System.Windows.Thickness(6,4,6,4)
    [void]$passwordStack.Children.Add($passwordBox)

    $lapsStack = New-Object System.Windows.Controls.StackPanel
    [System.Windows.Controls.Grid]::SetColumn($lapsStack, 2)
    [void]$passwordGrid.Children.Add($lapsStack)

    $browserDropdown = New-Object System.Windows.Controls.ComboBox
    $browserDropdown.Height = 30
    $browserDropdown.Margin = New-Object System.Windows.Thickness(0,0,0,6)
    [void]$browserDropdown.Items.Add("Default browser")
    [void]$browserDropdown.Items.Add("Edge")
    [void]$browserDropdown.Items.Add("Chrome")
    $savedBrowserIdx = [math]::Max(0, $browserDropdown.Items.IndexOf($global:EntraLapsBrowserChoice))
    $browserDropdown.SelectedIndex = $savedBrowserIdx
    [void]$lapsStack.Children.Add($browserDropdown)

    $lapsButton = New-Object System.Windows.Controls.Button
    $lapsButton.Content = "OPEN ENTRA LAPS PAGE"
    $lapsButton.Height = 32
    $lapsButton.ToolTip = "Open the Entra Local Administrator Password Recovery page for this device."
    $lapsButton.IsEnabled = -not [string]::IsNullOrWhiteSpace([string]$Device.EntraLapsUrl)
    [void]$lapsStack.Children.Add($lapsButton)

    $hint = New-Object System.Windows.Controls.TextBlock
    if ($lapsButton.IsEnabled) {
        $hint.Text = "The password is not read by this tool. Use the portal to reveal/copy it."
        $hint.Foreground = "#5A6673"
    }
    else {
        $hint.Text = "No Entra LAPS URL is available for this device."
        $hint.Foreground = "#B00020"
    }
    $hint.TextWrapping = "Wrap"
    $hint.FontSize = 11
    [System.Windows.Controls.Grid]::SetRow($hint, 5)
    [void]$outer.Children.Add($hint)

    $buttonPanel = New-Object System.Windows.Controls.StackPanel
    $buttonPanel.Orientation = "Horizontal"
    $buttonPanel.HorizontalAlignment = "Right"
    $buttonPanel.Margin = New-Object System.Windows.Thickness(0,16,0,0)
    [System.Windows.Controls.Grid]::SetRow($buttonPanel, 6)
    [void]$outer.Children.Add($buttonPanel)

    $okButton = New-Object System.Windows.Controls.Button
    $okButton.Content = "OK"
    $okButton.Width = 82
    $okButton.Height = 32
    $okButton.Margin = New-Object System.Windows.Thickness(0,0,8,0)
    $okButton.IsDefault = $true
    [void]$buttonPanel.Children.Add($okButton)

    $cancelButton = New-Object System.Windows.Controls.Button
    $cancelButton.Content = "Cancel"
    $cancelButton.Width = 82
    $cancelButton.Height = 32
    $cancelButton.IsCancel = $true
    [void]$buttonPanel.Children.Add($cancelButton)

    $state = @{ Credential = $null }

    $lapsButton.Add_Click({
        try {
            $selectedBrowser = [string]$browserDropdown.SelectedItem
            $global:EntraLapsBrowserChoice = $selectedBrowser
            Set-Content -Path $global:EntraLapsBrowserChoicePath -Value $selectedBrowser -Encoding UTF8 -ErrorAction SilentlyContinue
            Open-EntraLapsPortal -Url $Device.EntraLapsUrl -BrowserName $selectedBrowser
            Write-OutputLine ("[OK] Opened Entra LAPS page for {0}." -f $Device.Name) "Green"
        }
        catch {
            Write-OutputLine ("[ERROR] Could not open Entra LAPS page: {0}" -f $_.Exception.Message) "Red"
            [System.Windows.MessageBox]::Show($_.Exception.Message, "Open Entra LAPS", "OK", "Error") | Out-Null
        }
    })

    $okAction = {
        if ($passwordBox.SecurePassword.Length -eq 0) {
            [System.Windows.MessageBox]::Show("Enter the LocalAdmin LAPS password before continuing.", "Password required", "OK", "Warning") | Out-Null
            return
        }

        $state.Credential = New-Object System.Management.Automation.PSCredential($Username, $passwordBox.SecurePassword)
        $dialog.DialogResult = $true
        $dialog.Close()
    }

    $okButton.Add_Click($okAction)
    $passwordBox.Add_KeyDown({
        if ($_.Key -eq "Enter" -or $_.Key -eq "Return") { & $okAction }
    })
    $cancelButton.Add_Click({
        $dialog.DialogResult = $false
        $dialog.Close()
    })
    $dialog.Add_ContentRendered({ $passwordBox.Focus() | Out-Null })

    $result = $dialog.ShowDialog()
    if ($result -eq $true -and $state.Credential) {
        return $state.Credential
    }

    throw "Local admin credential was not provided."
}

function Test-LocalAdminCredential {
    param(
        [object]$Device,
        [pscredential]$Credential
    )

    Write-OutputLine "[INFO] Optional WinRM validation for local admin account..." "Black"

    try {
        $result = Invoke-Command -ComputerName $Device.Name -Credential $Credential -Authentication Negotiate -ScriptBlock {
            [pscustomobject]@{
                WhoAmI = whoami
                Hostname = hostname
            }
        } -ErrorAction Stop

        Write-OutputLine ("[OK] Local admin credential validated: {0} on {1}" -f $result.WhoAmI, $result.Hostname) "Green"
        return $true
    }
    catch {
        Write-OutputLine "[INFO] WinRM validation was skipped/blocked for this local account. Continuing with admin share copy." "DarkBlue"
        Write-OutputLine "[INFO] This is expected on some remote devices because local accounts may require TrustedHosts or HTTPS for WinRM." "DarkBlue"
        return $false
    }
}

function Test-NetworkReachability {
    param([string]$ComputerName)

    $dnsOk = $false
    $pingOk = $false
    $winRmOk = $false

    try {
        [System.Net.Dns]::GetHostEntry($ComputerName) | Out-Null
        $dnsOk = $true
    }
    catch { }

    try {
        $pingOk = Test-Connection -ComputerName $ComputerName -Count 1 -Quiet -ErrorAction SilentlyContinue
    }
    catch { }

    try {
        Test-WSMan -ComputerName $ComputerName -ErrorAction Stop | Out-Null
        $winRmOk = $true
    }
    catch { }

    return [pscustomobject]@{
        Dns = $dnsOk
        Ping = $pingOk
        WinRM = $winRmOk
    }
}

function Write-OutputLine {
    param(
        [string]$Text,
        [string]$Color = "Black"
    )

    if (-not ($OutputBox -and $OutputBox.Document)) { return }

    $run = New-Object System.Windows.Documents.Run($Text)
    $run.Foreground = [System.Windows.Media.Brushes]::$Color
    $paragraph = New-Object System.Windows.Documents.Paragraph($run)
    $OutputBox.Document.Blocks.Add($paragraph)
    $OutputBox.ScrollToEnd()
}
