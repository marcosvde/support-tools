# =====================================================================
# LAPSLookup_GUI.ps1
# EssilorLuxottica - LAPS Lookup Tool for Hybrid AD and Full Entra devices
# =====================================================================

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName System.Windows.Forms

$supportToolsRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.Logging.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.Errors.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.ActiveDirectory.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.Laps.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.Graph.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.GraphAuthentication.psm1') -ErrorAction Stop
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.Credentials.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.AdSession.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.Session.psm1') -Force -ErrorAction Stop

function Write-LapsError {
    param(
        [Parameter(Mandatory)][System.Management.Automation.ErrorRecord]$ErrorRecord,
        [Parameter(Mandatory)][string]$Operation
    )

    $message = Get-SupportToolsErrorMessage -ErrorRecord $ErrorRecord
    Write-SupportToolsLog -Level Error -Message "LAPS Lookup operation '$Operation' failed: $message"
    return $message
}

# Target AD domain for Hybrid / Domain Joined devices.
# Do not use LOGONSERVER here, because technicians may be logged on to another domain.
$ADServer = Get-SupportToolsDirectoryServer -Default "ELCORP.GROUP"

# Cached credentials and Graph session are reused while this GUI stays open.
# AD2 / AD3 signed in from the dashboard are taken over directly (no prompt).
$global:CredsAD2 = Get-SupportToolsAdminCredential -Type AD2
$global:CredsAD3 = Get-SupportToolsAdminCredential -Type AD3
$global:CredsAD2LastUsed = if ($global:CredsAD2) { Get-Date } else { $null }
$global:CredsAD3LastUsed = if ($global:CredsAD3) { Get-Date } else { $null }
$global:GraphConnected = $false
$global:GraphUser = $null
$global:GraphLoginInProgress = $false
$global:LastPassword = $null
$global:LastEntraLapsUrl = $null

[xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
    Title="LAPS Lookup - EssilorLuxottica Support Tools" Height="760" Width="1040"
        ResizeMode="CanResize" WindowStartupLocation="CenterScreen"
        Background="#F3F5F7">
    <Window.Resources>
        <Style TargetType="Button" x:Key="PrimaryButton">
            <Setter Property="Height" Value="34"/>
            <Setter Property="MinWidth" Value="104"/>
            <Setter Property="Padding" Value="14,4"/>
            <Setter Property="Background" Value="#1F6FB2"/>
            <Setter Property="Foreground" Value="White"/>
            <Setter Property="BorderBrush" Value="#18588E"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Cursor" Value="Hand"/>
        </Style>
        <Style TargetType="Button" x:Key="ActionButton">
            <Setter Property="Height" Value="32"/>
            <Setter Property="MinWidth" Value="104"/>
            <Setter Property="Padding" Value="12,4"/>
            <Setter Property="Margin" Value="0,0,8,0"/>
        </Style>
        <Style TargetType="TextBlock" x:Key="FieldLabel">
            <Setter Property="Foreground" Value="#5A6673"/>
            <Setter Property="FontSize" Value="12"/>
            <Setter Property="Margin" Value="0,0,0,3"/>
        </Style>
        <Style TargetType="TextBlock" x:Key="SectionTitle">
            <Setter Property="Foreground" Value="#243447"/>
            <Setter Property="FontSize" Value="14"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Margin" Value="0,0,0,10"/>
        </Style>
        <Style TargetType="Border" x:Key="Panel">
            <Setter Property="Background" Value="#FFFFFF"/>
            <Setter Property="BorderBrush" Value="#D9E0E7"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="CornerRadius" Value="6"/>
            <Setter Property="Padding" Value="14"/>
        </Style>
    </Window.Resources>

    <Grid Margin="18">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <Grid Grid.Row="0" Margin="0,0,0,14">
            <StackPanel>
                <TextBlock Text="LAPS Lookup" FontSize="26" FontWeight="SemiBold" Foreground="#152238"/>
                <TextBlock Text="Hybrid AD first, then Intune / Entra fallback" FontSize="12" Foreground="#5A6673" Margin="0,4,0,0"/>
            </StackPanel>
        </Grid>

        <Border Grid.Row="1" Style="{StaticResource Panel}" Margin="0,0,0,14">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="112"/>
                </Grid.ColumnDefinitions>
                <StackPanel Grid.Column="0" Margin="0,0,12,0">
                    <TextBlock Text="Computer name" Style="{StaticResource FieldLabel}"/>
                    <TextBox Name="ComputerNameBox" Height="34" FontSize="14" Padding="8,6"/>
                </StackPanel>
                <Button Grid.Column="1" Name="SearchButton" Content="SEARCH" Style="{StaticResource PrimaryButton}" VerticalAlignment="Bottom"/>
            </Grid>
        </Border>

        <Grid Grid.Row="2">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="360"/>
                <ColumnDefinition Width="16"/>
                <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>
            <Grid.RowDefinitions>
                <RowDefinition Height="Auto" MinHeight="250"/>
                <RowDefinition Height="16"/>
                <RowDefinition Height="*"/>
            </Grid.RowDefinitions>

            <Border Grid.Row="0" Grid.Column="0" Style="{StaticResource Panel}">
                <StackPanel>
                    <TextBlock Text="Sessions" Style="{StaticResource SectionTitle}"/>
                    <TextBlock Text="Signed in:" Style="{StaticResource FieldLabel}"/>
                    <TextBlock Name="SessionStatusBlock" FontWeight="SemiBold" TextWrapping="Wrap" Margin="0,0,0,12"/>
                    <!-- Sign-ins are made once in the dashboard bar; this tool only reuses them. -->
                    <TextBlock TextWrapping="Wrap" Foreground="#5A6673" FontSize="12"
                               Text="Environment, AD2/AD3 and Microsoft sign-ins are managed in the dashboard bar and reused here. Anything missing is asked only when a search needs it."/>

                </StackPanel>
            </Border>

            <Border Grid.Row="2" Grid.Column="0" Style="{StaticResource Panel}">
                <StackPanel>
                    <TextBlock Text="Lookup Order" Style="{StaticResource SectionTitle}"/>
                    <TextBlock Text="1. Active Directory ELCORP" Foreground="#243447" Margin="0,0,0,6"/>
                    <TextBlock Text="2. Intune / Entra via Graph" Foreground="#243447" Margin="0,0,0,12"/>
                    <TextBlock Text="AD devices return the local admin password. Intune / Entra fallback currently shows device information only until Graph LAPS approval is granted." TextWrapping="Wrap" Foreground="#5A6673" FontSize="12"/>
                </StackPanel>
            </Border>

            <Border Grid.Row="0" Grid.Column="2" Grid.RowSpan="3" Style="{StaticResource Panel}">
                <Grid>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>

                    <TextBlock Grid.Row="0" Text="Result" Style="{StaticResource SectionTitle}"/>

                    <Grid Grid.Row="1" Margin="0,0,0,12">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="150"/>
                            <ColumnDefinition Width="*"/>
                        </Grid.ColumnDefinitions>
                        <Grid.RowDefinitions>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="Auto"/>
                        </Grid.RowDefinitions>

                        <TextBlock Grid.Row="0" Grid.Column="0" Text="Name" Style="{StaticResource FieldLabel}"/>
                        <TextBlock Grid.Row="0" Grid.Column="1" Name="NameBlock" FontWeight="SemiBold" Margin="0,0,0,8"/>

                        <TextBlock Grid.Row="1" Grid.Column="0" Text="Source" Style="{StaticResource FieldLabel}"/>
                        <TextBlock Grid.Row="1" Grid.Column="1" Name="SourceBlock" FontWeight="SemiBold" Margin="0,0,0,8"/>

                        <TextBlock Grid.Row="2" Grid.Column="0" Text="Status" Style="{StaticResource FieldLabel}"/>
                        <TextBlock Grid.Row="2" Grid.Column="1" Name="StatusBlock" FontWeight="SemiBold" TextWrapping="Wrap" Margin="0,0,0,8"/>

                        <TextBlock Grid.Row="3" Grid.Column="0" Text="OU / Device ID" Style="{StaticResource FieldLabel}"/>
                        <TextBox Grid.Row="3" Grid.Column="1" Name="LocationBlock" Height="54" IsReadOnly="True"
                                 BorderBrush="#D9E0E7" Background="#F8FAFC"
                                 TextWrapping="Wrap" VerticalScrollBarVisibility="Auto"
                                 HorizontalScrollBarVisibility="Disabled" Margin="0,0,0,8"/>

                        <TextBlock Grid.Row="4" Grid.Column="0" Text="Local admin account" Style="{StaticResource FieldLabel}"/>
                        <TextBox Grid.Row="4" Grid.Column="1" Name="LocalAdminAccountBox" IsReadOnly="True"
                                 Height="28" BorderBrush="#D9E0E7" Background="#F8FAFC" Margin="0,0,0,8"/>

                        <TextBlock Grid.Row="5" Grid.Column="0" Text="Password" Style="{StaticResource FieldLabel}"/>
                        <TextBox Grid.Row="5" Grid.Column="1" Name="PasswordBox" IsReadOnly="True"
                                 FontFamily="Consolas" Height="28" BorderBrush="#D9E0E7" Background="#F8FAFC" Margin="0,0,0,8"/>

                        <StackPanel Grid.Row="6" Grid.Column="1" Orientation="Horizontal" HorizontalAlignment="Right">
                            <ComboBox Name="PortalBrowserDropdown" Width="122" Height="30" Margin="0,0,8,0"
                                      ToolTip="Browser used to open the Entra LAPS portal page">
                                <ComboBoxItem Content="Default browser" IsSelected="True"/>
                                <ComboBoxItem Content="Edge"/>
                                <ComboBoxItem Content="Chrome"/>
                            </ComboBox>
                            <Button Name="OpenEntraLapsButton" Content="OPEN ENTRA LAPS PAGE" Width="166" Height="30" IsEnabled="False" Margin="0,0,8,0"/>
                            <Button Name="CopyButton" Content="COPY PASSWORD" Width="126" Height="30" IsEnabled="False"/>
                        </StackPanel>
                    </Grid>

                    <Grid Grid.Row="2">
                        <Grid.RowDefinitions>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="*"/>
                        </Grid.RowDefinitions>
                        <TextBlock Text="Activity Log" Style="{StaticResource SectionTitle}" Margin="0,0,0,8"/>
                        <RichTextBox Name="OutputBox" Grid.Row="1" VerticalScrollBarVisibility="Auto"
                                     IsReadOnly="True" BorderBrush="#D9E0E7" Background="#FFFFFF">
                            <FlowDocument>
                                <Paragraph/>
                            </FlowDocument>
                        </RichTextBox>
                    </Grid>
                </Grid>
            </Border>
        </Grid>

        <Grid Grid.Row="3" Margin="0,12,0,0">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <TextBlock Text="Ready." Name="FooterStatusBlock" Foreground="#5A6673" VerticalAlignment="Center"/>
            <Button Grid.Column="1" Name="ExitButton" Content="EXIT" Width="96" Height="32"/>
        </Grid>
    </Grid>
</Window>
"@

$reader = New-Object System.Xml.XmlNodeReader $xaml
$window = [Windows.Markup.XamlReader]::Load($reader)

$ComputerNameBox = $window.FindName("ComputerNameBox")
$SearchButton = $window.FindName("SearchButton")
$CopyButton = $window.FindName("CopyButton")
$OpenEntraLapsButton = $window.FindName("OpenEntraLapsButton")
$PortalBrowserDropdown = $window.FindName("PortalBrowserDropdown")
$SessionStatusBlock = $window.FindName("SessionStatusBlock")
$NameBlock = $window.FindName("NameBlock")
$SourceBlock = $window.FindName("SourceBlock")
$StatusBlock = $window.FindName("StatusBlock")
$LocationBlock = $window.FindName("LocationBlock")
$LocalAdminAccountBox = $window.FindName("LocalAdminAccountBox")
$PasswordBox = $window.FindName("PasswordBox")
$OutputBox = $window.FindName("OutputBox")
$ExitButton = $window.FindName("ExitButton")

function Clear-Output {
    if ($OutputBox -and $OutputBox.Document) {
        $OutputBox.Document.Blocks.Clear()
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

function Set-Status {
    param(
        [string]$Text,
        [string]$Color = "Black"
    )

    $StatusBlock.Text = $Text
    $StatusBlock.Foreground = [System.Windows.Media.Brushes]::$Color
}

function Reset-ResultFields {
    $NameBlock.Text = ""
    $SourceBlock.Text = ""
    $LocationBlock.Text = ""
    $LocalAdminAccountBox.Text = ""
    $PasswordBox.Text = ""
    $global:LastPassword = $null
    $global:LastEntraLapsUrl = $null
    $CopyButton.IsEnabled = $false
    $OpenEntraLapsButton.IsEnabled = $false
    Set-Status "" "Black"
}

function Update-SessionStatusText {
    $SessionStatusBlock.Inlines.Clear()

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

    $environment = Get-SupportToolsSession
    $environmentValue = if ($environment) { "{0} ({1})" -f $environment.Profile.Name, $environment.Credential.UserName } else { "N/A - $ADServer" }
    $ad2Value = if ($global:CredsAD2) { $global:CredsAD2.UserName } else { "N/A - asked on first AD2 search" }
    $ad3Value = if ($global:CredsAD3) { $global:CredsAD3.UserName } else { "N/A - asked on first AD3 search" }
    $azureValue = if ($global:GraphConnected) { $global:GraphUser } else { "connects on first Entra search" }
    $environmentBrush = if ($environment) { [System.Windows.Media.Brushes]::SteelBlue } else { [System.Windows.Media.Brushes]::Gray }

    $ad2Brush = if ($global:CredsAD2) { [System.Windows.Media.Brushes]::DarkGreen } else { [System.Windows.Media.Brushes]::Gray }
    $ad3Brush = if ($global:CredsAD3) { [System.Windows.Media.Brushes]::DarkBlue } else { [System.Windows.Media.Brushes]::Gray }
    $azureBrush = if ($global:GraphConnected) { [System.Windows.Media.Brushes]::DarkViolet } else { [System.Windows.Media.Brushes]::Gray }

    Add-SessionRun "Environment" $environmentValue $environmentBrush
    Add-SessionRun "AD2" $ad2Value $ad2Brush
    Add-SessionRun "AD3" $ad3Value $ad3Brush
    Add-SessionRun "Microsoft" $azureValue $azureBrush
}

function Get-AdminCredential {
    param(
        [Parameter(Mandatory=$true)]
        [ValidateSet("AD2","AD3")]
        [string]$Type
    )

    $timeoutMinutes = 30
    $now = Get-Date

    if ($Type -eq "AD2") {
        if ($global:CredsAD2 -and $global:CredsAD2LastUsed -and (($now - $global:CredsAD2LastUsed).TotalMinutes -ge $timeoutMinutes)) {
            $global:CredsAD2 = $null
            $global:CredsAD2LastUsed = $null
        }
        if (-not $global:CredsAD2) {
            $global:CredsAD2 = Read-SupportToolsCredential -Message "Enter AD2 credentials"
        }
        $global:CredsAD2LastUsed = Get-Date
        Update-SessionStatusText
        return $global:CredsAD2
    }

    if ($global:CredsAD3 -and $global:CredsAD3LastUsed -and (($now - $global:CredsAD3LastUsed).TotalMinutes -ge $timeoutMinutes)) {
        $global:CredsAD3 = $null
        $global:CredsAD3LastUsed = $null
    }
    if (-not $global:CredsAD3) {
        $global:CredsAD3 = Read-SupportToolsCredential -Message "Enter AD3 credentials"
    }
    $global:CredsAD3LastUsed = Get-Date
    Update-SessionStatusText
    return $global:CredsAD3
}

function Copy-PasswordToClipboard {
    param([string]$Password)

    if ([string]::IsNullOrEmpty($Password)) { return }
    [System.Windows.Forms.Clipboard]::SetText($Password)
    $global:LastPassword = $Password
    $CopyButton.IsEnabled = $true
}

function New-EntraLapsPortalUrl {
    param([string]$ObjectId)

    if ([string]::IsNullOrWhiteSpace($ObjectId)) { return $null }
    return "https://entra.microsoft.com/#view/Microsoft_AAD_Devices/DeviceDetailsMenuBlade/~/LocalAdminPassword/objectId/$ObjectId"
}

function Get-SelectedPortalBrowser {
    if (-not $PortalBrowserDropdown -or -not $PortalBrowserDropdown.SelectedItem) {
        return "Default browser"
    }

    return [string]$PortalBrowserDropdown.SelectedItem.Content
}

function Get-PortalBrowserSettingsPath {
    $settingsFolder = Join-Path $env:LOCALAPPDATA "EssilorLuxotticaSupportTools"
    return (Join-Path $settingsFolder "LAPSLookup.settings.json")
}

function Set-PortalBrowserSelection {
    param([string]$BrowserName)

    if ([string]::IsNullOrWhiteSpace($BrowserName) -or -not $PortalBrowserDropdown) { return }

    foreach ($item in $PortalBrowserDropdown.Items) {
        if ([string]$item.Content -eq $BrowserName) {
            $PortalBrowserDropdown.SelectedItem = $item
            return
        }
    }
}

function Load-PortalBrowserPreference {
    try {
        $settingsPath = Get-PortalBrowserSettingsPath
        if (-not (Test-Path -LiteralPath $settingsPath)) { return }

        $settings = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
        if ($settings.PortalBrowser) {
            Set-PortalBrowserSelection -BrowserName ([string]$settings.PortalBrowser)
        }
    }
    catch {
        # Preference loading should never block the tool.
    }
}

function Save-PortalBrowserPreference {
    try {
        $browserName = Get-SelectedPortalBrowser
        $settingsPath = Get-PortalBrowserSettingsPath
        $settingsFolder = Split-Path -Path $settingsPath -Parent

        if (-not (Test-Path -LiteralPath $settingsFolder)) {
            New-Item -Path $settingsFolder -ItemType Directory -Force | Out-Null
        }

        [pscustomobject]@{
            PortalBrowser = $browserName
        } | ConvertTo-Json | Set-Content -LiteralPath $settingsPath -Encoding UTF8
    }
    catch {
        # Preference saving should never block the lookup workflow.
    }
}

function Get-BrowserPath {
    param([string]$BrowserName)

    $candidatePaths = @()

    if ($BrowserName -eq "Chrome") {
        $candidatePaths = @(
            "$env:ProgramFiles\Google\Chrome\Application\chrome.exe",
            "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe",
            "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe"
        )
    }
    elseif ($BrowserName -eq "Edge") {
        $candidatePaths = @(
            "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe",
            "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
            "$env:LOCALAPPDATA\Microsoft\Edge\Application\msedge.exe"
        )
    }

    foreach ($path in $candidatePaths) {
        if (-not [string]::IsNullOrWhiteSpace($path) -and (Test-Path -LiteralPath $path)) {
            return $path
        }
    }

    return $null
}

function Open-EntraLapsPortal {
    param([string]$Url)

    if ([string]::IsNullOrWhiteSpace($Url)) {
        [System.Windows.MessageBox]::Show("No Entra LAPS page is available for the current result.", "Open Entra LAPS", "OK", "Information")
        return
    }

    $browserName = Get-SelectedPortalBrowser
    if ($browserName -eq "Default browser") {
        Start-Process $Url
        return
    }

    $browserPath = Get-BrowserPath -BrowserName $browserName
    if ($browserPath) {
        Start-Process -FilePath $browserPath -ArgumentList @($Url)
        return
    }

    [System.Windows.MessageBox]::Show("$browserName was not found on this computer. Opening with the default browser instead.", "Open Entra LAPS", "OK", "Information")
    Start-Process $Url
}

function Get-FriendlyADCredentialError {
    param(
        [string]$Message,
        [string]$CredType
    )

    if ($Message -match "locked|lockout|currently locked") {
        return "$CredType account appears to be locked. The device was found in Active Directory, but the LAPS password could not be read with the provided credentials."
    }

    if ($Message -match "rejected|credentials|user name or password|logon failure|authentication") {
        return "$CredType credentials were rejected. The device was found in Active Directory, but the LAPS password could not be read. Please verify the account, password, or account lock status."
    }

    if ($Message -match "access is denied|insufficient access|permission") {
        return "$CredType does not have permission to read the LAPS password for this AD object."
    }

    return "The device was found in Active Directory, but the LAPS password could not be read with $CredType. Details: $Message"
}

function Search-ActiveDirectoryLaps {
    param([string]$ComputerName)

    Import-SupportToolsActiveDirectoryModule

    $adComputer = $null
    try {
        $adComputer = Invoke-RiversideADRead -Command Get-ADComputer -Parameters @{Server=$ADServer;Identity=$ComputerName;Properties=@('DistinguishedName','Enabled')}
    }
    catch {
        if ($_.FullyQualifiedErrorId -match 'ADIdentityNotFoundException') { return $null }
        throw
    }

    $credType = Get-SupportToolsCredentialTypeFromDistinguishedName -DistinguishedName $adComputer.DistinguishedName
    $creds = Get-AdminCredential -Type $credType

    try {
        $lapsComputer = Get-ADComputer -Server $ADServer -Identity $adComputer.DistinguishedName `
            -Properties DistinguishedName,Enabled,msLAPS-Password `
            -Credential $creds -ErrorAction Stop
    }
    catch {
        # A rejected password must not stay cached: the next search asks for it again.
        if ($_.Exception.Message -match "rejected|credentials|user name or password|logon failure|authentication") {
            if ($credType -eq "AD2") { $global:CredsAD2 = $null; $global:CredsAD2LastUsed = $null }
            else { $global:CredsAD3 = $null; $global:CredsAD3LastUsed = $null }
            Update-SessionStatusText
        }
        $friendlyMessage = Get-FriendlyADCredentialError -Message $_.Exception.Message -CredType $credType
        throw "AD_OBJECT_FOUND_LAPS_FAILED|$friendlyMessage|$($adComputer.Name)|$($adComputer.DistinguishedName)"
    }

    $password = ConvertFrom-SupportToolsLapsPassword -RawValue $lapsComputer.'msLAPS-Password'
    $localAdminAccount = Get-SupportToolsLocalAdminAccountName -DistinguishedName $lapsComputer.DistinguishedName

    $enabledText = if ($lapsComputer.Enabled) { "Enabled" } else { "Disabled" }

    return [pscustomobject]@{
        Name = $lapsComputer.Name
        Source = "Active Directory ELCORP"
        Status = if ($password) { "Found in AD ($enabledText). Password copied to clipboard." } else { "Found in AD ($enabledText), but msLAPS-Password is empty or unreadable." }
        Location = $lapsComputer.DistinguishedName
        LocalAdminAccount = "$($lapsComputer.Name)\$localAdminAccount"
        Password = $password
        Found = $true
        Color = if ($password) { "Green" } else { "Orange" }
    }
}

function Import-RequiredGraphModules {
    # Direct Graph REST reads need only the authentication module (fast to load).
    Import-SupportToolsGraphModules -AuthenticationOnly
}

function Connect-GraphSession {
    Import-RequiredGraphModules

    $context = Invoke-SupportToolsGraphSignIn -Owner $window -GraphModulePath (Join-Path $supportToolsRoot 'Core\SupportTools.Graph.psm1') -Scopes @("Device.Read.All")

    $global:GraphConnected = $true
    $global:GraphUser = if ($context.Account) { $context.Account } else { "Connected" }
    Update-SessionStatusText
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
        "approximateLastSignInDateTime",
        "registrationDateTime",
        "isCompliant",
        "isManaged",
        "managementType"
    )

    $devices = @(Get-SupportToolsGraphDevice -Filter "displayName eq '$safeName'" -Property $properties -ConsistencyLevel eventual -ErrorAction Stop)

    if ($devices.Count -eq 0) {
        $devices = @(Get-SupportToolsGraphDevice -Search "`"displayName:$ComputerName`"" -Property $properties -ConsistencyLevel eventual -ErrorAction SilentlyContinue)
    }

    if ($devices.Count -eq 0) { return $null }
    return ($devices | Sort-Object DisplayName | Select-Object -First 1)
}

function Format-EntraDeviceDetails {
    param([object]$Device)

    $enabledText = if ($null -ne $Device.AccountEnabled) {
        if ($Device.AccountEnabled) { "Enabled" } else { "Disabled" }
    }
    else {
        "Status unknown"
    }

    $details = [ordered]@{
        "Device ID" = $Device.DeviceId
        "Object ID" = $Device.Id
        "Status" = $enabledText
        "Operating System" = $Device.OperatingSystem
        "OS Version" = $Device.OperatingSystemVersion
        "Trust Type" = $Device.TrustType
        "Managed" = $Device.IsManaged
        "Compliant" = $Device.IsCompliant
        "Management Type" = $Device.ManagementType
        "Registered" = $Device.RegistrationDateTime
        "Last Sign-In" = $Device.ApproximateLastSignInDateTime
    }

    ($details.GetEnumerator() | ForEach-Object {
        if ($null -ne $_.Value -and "$($_.Value)".Trim().Length -gt 0) {
            "{0}: {1}" -f $_.Key, $_.Value
        }
    }) -join [Environment]::NewLine
}

function Search-EntraLaps {
    param([string]$ComputerName)

    Connect-GraphSession
    if(-not $window.IsVisible -or $ComputerNameBox.Text.Trim() -ine $ComputerName){
        throw [OperationCanceledException]::new('The search input changed or the window closed during Microsoft sign-in. Search again.')
    }

    $device = Get-GraphDeviceByName -ComputerName $ComputerName
    if (-not $device) { return $null }

    $enabledText = if ($null -ne $device.AccountEnabled) {
        if ($device.AccountEnabled) { "Enabled" } else { "Disabled" }
    }
    else {
        "Status unknown"
    }

    return [pscustomobject]@{
        Name = $device.DisplayName
        Source = "Intune / Entra"
        Status = "Device found in Intune / Entra ($enabledText). Open the official Entra LAPS page to view the password."
        Location = Format-EntraDeviceDetails -Device $device
        LocalAdminAccount = "$($device.DisplayName)\LocalAdmin"
        Password = $null
        Found = $true
        Color = "Green"
        PasswordLookupSkipped = $true
        EntraLapsUrl = New-EntraLapsPortalUrl -ObjectId $device.Id
    }
}

function Show-Result {
    param([object]$Result)

    $NameBlock.Text = $Result.Name
    $SourceBlock.Text = $Result.Source
    $LocationBlock.Text = $Result.Location
    $LocalAdminAccountBox.Text = if ($Result.LocalAdminAccount) { $Result.LocalAdminAccount } else { "" }
    $PasswordBox.Text = if ($Result.Password) { $Result.Password } else { "" }
    Set-Status $Result.Status $Result.Color

    $global:LastEntraLapsUrl = $Result.EntraLapsUrl
    $OpenEntraLapsButton.IsEnabled = -not [string]::IsNullOrWhiteSpace($global:LastEntraLapsUrl)

    Write-OutputLine ("Name: {0}" -f $Result.Name) "Black"
    Write-OutputLine ("Source: {0}" -f $Result.Source) "DarkBlue"
    if ($Result.LocalAdminAccount) {
        Write-OutputLine ("Local admin account: {0}" -f $Result.LocalAdminAccount) "DarkBlue"
    }
    Write-OutputLine ("Location: {0}" -f $Result.Location) "Black"
    if ($Result.EntraLapsUrl) {
        Write-OutputLine ("Entra LAPS page: {0}" -f $Result.EntraLapsUrl) "DarkBlue"
    }

    if ($Result.Password) {
        Copy-PasswordToClipboard -Password $Result.Password
        Write-OutputLine "[OK] Password copied to clipboard." "Green"
    }
    elseif ($Result.PasswordLookupSkipped) {
        Write-OutputLine "[INFO] Intune / Entra device lookup succeeded. Use OPEN ENTRA LAPS PAGE to view the password in the official portal." "DarkBlue"
    }
    else {
        Write-OutputLine "[WARN] Device was found, but no password was available." "Orange"
    }
}

function Start-LapsLookup {
    if(Test-SupportToolsGraphSignInActive -Owner $window){return}
    $computer = $ComputerNameBox.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($computer)) {
        [System.Windows.MessageBox]::Show("Please enter a computer name.", "Missing Info", "OK", "Error")
        return
    }

    Reset-ResultFields
    Clear-Output
    Write-OutputLine ("[INFO] Searching Active Directory ELCORP for {0}..." -f $computer) "Black"

    try {
        $adResult = Search-ActiveDirectoryLaps -ComputerName $computer
        if ($adResult) {
            Show-Result -Result $adResult
            return
        }

        Write-OutputLine "[INFO] Device not found in Active Directory. Searching Intune / Entra..." "Orange"
    }
    catch {
        $adErrorMessage = $_.Exception.Message
        Write-SupportToolsLog -Level Warning -Message "Active Directory lookup did not complete for '$computer': $adErrorMessage"

        if ($adErrorMessage -like "AD_OBJECT_FOUND_LAPS_FAILED|*") {
            $parts = $adErrorMessage -split "\|", 4
            $friendlyMessage = $parts[1]
            $adName = if ($parts.Count -ge 3) { $parts[2] } else { $computer }
            $adLocation = if ($parts.Count -ge 4) { $parts[3] } else { "" }

            $NameBlock.Text = $adName
            $SourceBlock.Text = "Active Directory ELCORP"
            $LocationBlock.Text = $adLocation
            $LocalAdminAccountBox.Text = "$adName\$(Get-SupportToolsLocalAdminAccountName -DistinguishedName $adLocation)"
            $PasswordBox.Text = ""
            Set-Status $friendlyMessage "Red"
            Write-OutputLine "[ERROR] Active Directory object was found, but LAPS password retrieval failed." "Red"
            Write-OutputLine $friendlyMessage "Red"
            if ($adLocation) {
                Write-OutputLine ("Location: {0}" -f $adLocation) "Black"
            }
            Write-OutputLine "[INFO] Intune / Entra lookup was skipped because this device exists in Active Directory." "DarkBlue"
            return
        }

        Write-OutputLine ("[WARN] Active Directory lookup failed: {0}" -f $adErrorMessage) "Orange"
        Write-OutputLine "[INFO] Trying Intune / Entra lookup next..." "Black"
    }

    try {
        $entraResult = Search-EntraLaps -ComputerName $computer
        if ($entraResult) {
            Show-Result -Result $entraResult
            return
        }

        $NameBlock.Text = $computer
        $SourceBlock.Text = "Not found"
        Set-Status "Device was not found in Active Directory or Intune / Entra." "Red"
        Write-OutputLine "[ERROR] Device not found in either source." "Red"
    }
    catch {
        if($_.Exception -is [OperationCanceledException]){Set-Status 'Microsoft sign-in or device search cancelled.' 'Gray'; return}
        $message = Write-LapsError -ErrorRecord $_ -Operation "search Intune / Entra"
        $NameBlock.Text = $computer
        $SourceBlock.Text = "Lookup failed"
        Set-Status "Lookup failed. See details below." "Red"
        Write-OutputLine ("[ERROR] Intune / Entra lookup failed: {0}" -f $message) "Red"
    }
}

$SearchButton.Add_Click({
    Start-LapsLookup
})

$ComputerNameBox.Add_KeyDown({
    if ($_.Key -eq "Return") {
        Start-LapsLookup
        $_.Handled = $true
    }
})

$CopyButton.Add_Click({
    if ($global:LastPassword) {
        Copy-PasswordToClipboard -Password $global:LastPassword
        [System.Windows.MessageBox]::Show("Password copied to clipboard.")
    }
})

$OpenEntraLapsButton.Add_Click({
    Open-EntraLapsPortal -Url $global:LastEntraLapsUrl
})

$PortalBrowserDropdown.Add_SelectionChanged({
    Save-PortalBrowserPreference
})

$ExitButton.Add_Click({ $window.Close() })

Load-PortalBrowserPreference
Update-SessionStatusText
# Opened from the dashboard search: the name arrives once and is searched right away.
$script:DashboardQuery = $env:SUPPORTTOOLS_QUERY
Remove-Item Env:SUPPORTTOOLS_QUERY -ErrorAction SilentlyContinue
if ($script:DashboardQuery) {
    $window.Add_ContentRendered({
        $ComputerNameBox.Text = $script:DashboardQuery
        $null = $window.Dispatcher.BeginInvoke([Action]{ $SearchButton.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent))) }, [System.Windows.Threading.DispatcherPriority]::ApplicationIdle)
    })
}
$window.Add_ContentRendered({
    $window.Topmost = $true
    $window.Activate() | Out-Null
    $window.Topmost = $false
    $window.Activate() | Out-Null
})

Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'Core\SupportTools.Version.psm1') -ErrorAction Stop
$versionBar = Add-SupportToolsVersionBar -Window $window -Root (Split-Path -Parent $PSScriptRoot) -Tool 'LAPS'
$window.ShowDialog() | Out-Null
