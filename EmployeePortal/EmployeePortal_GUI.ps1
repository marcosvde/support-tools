# EmployeePortal_GUI.ps1
# EssilorLuxottica - Remote Employee Portal deployment tool for AD and Intune / Entra devices.

Add-Type -AssemblyName PresentationFramework

$ScriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$supportToolsRoot = Split-Path -Parent $ScriptRoot
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.Logging.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.Errors.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.Graph.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.GraphAuthentication.psm1') -ErrorAction Stop
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.Credentials.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.AdSession.psm1') -Force -ErrorAction Stop
$global:SupportToolsModuleName = 'Employee Portal'
$ADServer = Get-SupportToolsDirectoryServer -Default "ELCORP.GROUP"
$global:EntraLapsBrowserChoicePath = Join-Path $ScriptRoot "EntraLapsBrowserChoice.txt"
$global:EntraLapsBrowserChoice = "Default browser"
if (Test-Path $global:EntraLapsBrowserChoicePath) {
    $saved = ((Get-Content $global:EntraLapsBrowserChoicePath -Raw -ErrorAction SilentlyContinue) + "").Trim()
    if ($saved -in @("Default browser", "Edge", "Chrome")) { $global:EntraLapsBrowserChoice = $saved }
}

. (Join-Path $supportToolsRoot 'Core\SupportTools.Common.ps1')

function Start-ElevatedSelf {
    $scriptPath = if ($PSCommandPath) { $PSCommandPath } else { $MyInvocation.MyCommand.Path }
    if ([string]::IsNullOrWhiteSpace($scriptPath)) {
        [System.Windows.MessageBox]::Show("This tool must run as Administrator, but the script path could not be detected.", "Install Employee Portal", "OK", "Error")
        exit
    }

    $argumentList = @(
        "-NoProfile",
        "-File", "`"$scriptPath`""
    )

    try {
        Start-Process -FilePath (Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe') -ArgumentList $argumentList -Verb RunAs -WindowStyle Hidden -ErrorAction Stop | Out-Null
    }
    catch {
        [System.Windows.MessageBox]::Show("Install Employee Portal must run as Administrator to use LocalAdmin for remote deployment.", "Administrator Required", "OK", "Warning")
    }

    exit
}

$global:CredsAD2 = $null
$global:CredsAD3 = $null
$global:GraphConnected = $false
$global:GraphUser = $null
$global:GraphLoginInProgress = $false
$global:CurrentDevice = $null

[xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
    Title="Install Employee Portal - EssilorLuxottica Support Tools" Height="740" Width="1040"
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

        <StackPanel Grid.Row="0" Margin="0,0,0,14">
            <TextBlock Text="Install Employee Portal" FontSize="26" FontWeight="SemiBold" Foreground="#152238"/>
            <TextBlock Text="Remote deployment using LocalAdmin credentials" FontSize="12" Foreground="#5A6673" Margin="0,4,0,0"/>
        </StackPanel>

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
                <RowDefinition Height="Auto" MinHeight="252"/>
                <RowDefinition Height="16"/>
                <RowDefinition Height="*"/>
            </Grid.RowDefinitions>

            <Border Grid.Row="0" Grid.Column="0" Style="{StaticResource Panel}">
                <StackPanel>
                    <TextBlock Text="Sessions" Style="{StaticResource SectionTitle}"/>
                    <TextBlock Text="Cached sessions:" Style="{StaticResource FieldLabel}"/>
                    <TextBlock Name="SessionStatusBlock" FontWeight="SemiBold" TextWrapping="Wrap" Margin="0,0,0,12"/>

                    <Grid>
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="8"/>
                            <ColumnDefinition Width="*"/>
                        </Grid.ColumnDefinitions>
                        <Grid.RowDefinitions>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="8"/>
                            <RowDefinition Height="Auto"/>
                        </Grid.RowDefinitions>
                        <Button Grid.Row="0" Grid.Column="0" Name="LoginAD2Button" Content="AD2 LOGIN" Height="32"/>
                        <Button Grid.Row="0" Grid.Column="2" Name="LoginAD3Button" Content="AD3 LOGIN" Height="32"/>
                        <Button Grid.Row="2" Grid.Column="0" Name="ConnectGraphButton" Content="ADM AZURE LOGIN" Height="32"/>
                        <Button Grid.Row="2" Grid.Column="2" Name="ClearSessionsButton" Content="CLEAR AD CREDS" Height="32" ToolTip="Clear AD credentials only; keep the Azure session."/>
                    </Grid>
                    <Button Name="DisconnectGraphButton" Content="AZURE LOGOUT" Height="32" Margin="0,8,0,0" ToolTip="Sign out of the shared Graph cache for this Windows user. Other tools may need to sign in again."/>
                </StackPanel>
            </Border>

            <Border Grid.Row="2" Grid.Column="0" Style="{StaticResource Panel}">
                <ScrollViewer VerticalScrollBarVisibility="Auto">
                    <StackPanel>
                        <TextBlock Text="Install Model" Style="{StaticResource SectionTitle}"/>
                        <TextBlock Text="1. Search Active Directory ELCORP first" TextWrapping="Wrap" Foreground="#243447" Margin="0,0,0,6"/>
                        <TextBlock Text="2. If not found, search Intune / Entra via Graph" TextWrapping="Wrap" Foreground="#243447" Margin="0,0,0,6"/>
                        <TextBlock Text="3. Create the portal HTML in C:\APPS and the Public Desktop shortcut" TextWrapping="Wrap" Foreground="#243447" Margin="0,0,0,12"/>
                        <TextBlock Text="AD LAPS passwords are retrieved automatically with AD2/AD3. Intune / Entra LAPS passwords must be pasted manually by the technician." TextWrapping="Wrap" Foreground="#5A6673" FontSize="12"/>
                    </StackPanel>
                </ScrollViewer>
            </Border>

            <Border Grid.Row="0" Grid.Column="2" Grid.RowSpan="3" Style="{StaticResource Panel}">
                <Grid>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                        <RowDefinition Height="Auto"/>
                    </Grid.RowDefinitions>

                    <TextBlock Grid.Row="0" Text="Device Details" Style="{StaticResource SectionTitle}"/>

                    <Grid Grid.Row="1" Margin="0,0,0,12">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="132"/>
                            <ColumnDefinition Width="*"/>
                        </Grid.ColumnDefinitions>
                        <Grid.RowDefinitions>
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

                        <TextBlock Grid.Row="2" Grid.Column="0" Text="Device type" Style="{StaticResource FieldLabel}"/>
                        <TextBlock Grid.Row="2" Grid.Column="1" Name="DeviceTypeBlock" FontWeight="SemiBold" Margin="0,0,0,8"/>

                        <TextBlock Grid.Row="3" Grid.Column="0" Text="Status" Style="{StaticResource FieldLabel}"/>
                        <TextBlock Grid.Row="3" Grid.Column="1" Name="StatusBlock" FontWeight="SemiBold" TextWrapping="Wrap" Margin="0,0,0,8"/>

                        <TextBlock Grid.Row="4" Grid.Column="0" Text="Location / IDs" Style="{StaticResource FieldLabel}"/>
                        <TextBox Grid.Row="4" Grid.Column="1" Name="LocationBlock" Height="58" IsReadOnly="True"
                                 BorderBrush="#D9E0E7" Background="#F8FAFC"
                                 TextWrapping="Wrap" VerticalScrollBarVisibility="Auto"
                                 HorizontalScrollBarVisibility="Disabled" Margin="0,0,0,8"/>

                        <TextBlock Grid.Row="5" Grid.Column="0" Text="Local admin" Style="{StaticResource FieldLabel}"/>
                        <TextBox Grid.Row="5" Grid.Column="1" Name="LocalAdminBox" Height="28" IsReadOnly="True"
                                 BorderBrush="#D9E0E7" Background="#F8FAFC" Margin="0,0,0,8"/>
                    </Grid>

                    <StackPanel Grid.Row="2" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,0,0,12">
                        <Button Name="CopyTrustedHostsButton" Content="COPY TRUSTEDHOSTS FIX" ToolTip="Run this command as Administrator on this admin computer." Width="176" Height="32" IsEnabled="False" Margin="0,0,8,0"/>
                        <Button Name="CopyConnectWiseRepairButton" Content="COPY CW REPAIR" ToolTip="Run this command on the target endpoint through ConnectWise." Width="132" Height="32" IsEnabled="False"/>
                    </StackPanel>

                    <Grid Grid.Row="3">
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

                    <StackPanel Grid.Row="4" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,12,0,0">
                        <Button Name="CopyConnectWisePortalButton" Content="COPY CW INSTALL PORTAL" ToolTip="Copies a self-contained ConnectWise Run Command that creates the portal HTML and shortcuts directly on the endpoint." Width="180" Height="32" Background="#1F6FB2" Foreground="White" BorderBrush="#18588E" Margin="0,0,8,0"/>
                        <Button Name="InstallButton" Content="INSTALL REMOTELY" ToolTip="Installs through the C$ administrative share or PowerShell remoting." Width="154" Height="32" IsEnabled="False" Margin="0,0,8,0"/>
                        <Button Name="ExitButton" Content="EXIT" Width="96" Height="32"/>
                    </StackPanel>
                </Grid>
            </Border>
        </Grid>

        <TextBlock Grid.Row="3" Name="FooterStatusBlock" Text="Ready." Foreground="#5A6673" Margin="0,12,0,0"/>
    </Grid>
</Window>
"@

$reader = New-Object System.Xml.XmlNodeReader $xaml
$window = [Windows.Markup.XamlReader]::Load($reader)

$ComputerNameBox = $window.FindName("ComputerNameBox")
$SearchButton = $window.FindName("SearchButton")
$SessionStatusBlock = $window.FindName("SessionStatusBlock")
$LoginAD2Button = $window.FindName("LoginAD2Button")
$LoginAD3Button = $window.FindName("LoginAD3Button")
$ConnectGraphButton = $window.FindName("ConnectGraphButton")
$ClearSessionsButton = $window.FindName("ClearSessionsButton")
$DisconnectGraphButton = $window.FindName("DisconnectGraphButton")
$NameBlock = $window.FindName("NameBlock")
$SourceBlock = $window.FindName("SourceBlock")
$DeviceTypeBlock = $window.FindName("DeviceTypeBlock")
$StatusBlock = $window.FindName("StatusBlock")
$LocationBlock = $window.FindName("LocationBlock")
$LocalAdminBox = $window.FindName("LocalAdminBox")
$OutputBox = $window.FindName("OutputBox")
$CopyTrustedHostsButton = $window.FindName("CopyTrustedHostsButton")
$CopyConnectWiseRepairButton = $window.FindName("CopyConnectWiseRepairButton")
$CopyConnectWisePortalButton = $window.FindName("CopyConnectWisePortalButton")
$InstallButton = $window.FindName("InstallButton")
$ExitButton = $window.FindName("ExitButton")
$FooterStatusBlock = $window.FindName("FooterStatusBlock")

function ConvertTo-OneLinePowerShellCommand {
    param([Parameter(Mandatory=$true)][string]$ScriptText)
    $flatStatements = New-Object System.Collections.Generic.List[string]
    foreach ($line in ($ScriptText -split "(`r`n|`n|`r)")) {
        $trimmed = $line.Trim()
        if (-not [string]::IsNullOrWhiteSpace($trimmed)) {
            $statement = $trimmed.TrimEnd(';')
            if ($flatStatements.Count -gt 0 -and $flatStatements[$flatStatements.Count - 1].TrimEnd().EndsWith('|')) {
                $flatStatements[$flatStatements.Count - 1] = "{0} {1}" -f $flatStatements[$flatStatements.Count - 1], $statement
            }
            else {
                [void]$flatStatements.Add($statement)
            }
        }
    }
    $body = ($flatStatements.ToArray() -join '; ')
    if ([string]::IsNullOrWhiteSpace($body)) {
        throw "ConvertTo-OneLinePowerShellCommand received an empty script body."
    }
    $command = "& { $body }"
    return "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -Command `"$command`""
}

function Get-ConnectWisePortalInstallCommand {
    $sourceHtml = Join-Path -Path $ScriptRoot -ChildPath "Employee Portal.html"
    if (-not (Test-Path -LiteralPath $sourceHtml -PathType Leaf)) {
        throw "Source portal file not found: $sourceHtml"
    }

    $htmlBytes = [System.IO.File]::ReadAllBytes($sourceHtml)
    $compressedStream = New-Object System.IO.MemoryStream
    $gzip = New-Object System.IO.Compression.GZipStream($compressedStream, [System.IO.Compression.CompressionMode]::Compress, $true)
    try {
        $gzip.Write($htmlBytes, 0, $htmlBytes.Length)
    }
    finally {
        $gzip.Dispose()
    }
    $payload = [Convert]::ToBase64String($compressedStream.ToArray())
    $compressedStream.Dispose()

    $scriptText = @'
$ErrorActionPreference = 'Stop'
$payload = '__PAYLOAD__'
$compressed = [Convert]::FromBase64String($payload)
$input = New-Object System.IO.MemoryStream(,$compressed)
$gzip = New-Object System.IO.Compression.GZipStream($input, [System.IO.Compression.CompressionMode]::Decompress)
$output = New-Object System.IO.MemoryStream
$gzip.CopyTo($output)
$gzip.Dispose()
$input.Dispose()
$htmlBytes = $output.ToArray()
$output.Dispose()
$apps = 'C:\APPS'
New-Item -ItemType Directory -Path $apps -Force | Out-Null
$htmlPath = Join-Path $apps 'Employee Portal.html'
[System.IO.File]::WriteAllBytes($htmlPath, $htmlBytes)
$publicDesktop = [Environment]::GetFolderPath('CommonDesktopDirectory')
New-Item -ItemType Directory -Path $publicDesktop -Force | Out-Null
$shell = New-Object -ComObject WScript.Shell
$legacyAppShortcut = Join-Path $apps 'Employee Portal.lnk'
if (Test-Path -LiteralPath $legacyAppShortcut) { Remove-Item -LiteralPath $legacyAppShortcut -Force }
Get-ChildItem 'C:\Users' -Directory -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -notin @('Public', 'Default', 'Default User', 'All Users') } |
    ForEach-Object {
        $legacyShortcut = Join-Path $_.FullName 'Desktop\Employee Portal.lnk'
        if (Test-Path -LiteralPath $legacyShortcut) {
            try {
                $existing = $shell.CreateShortcut($legacyShortcut)
                if ($existing.TargetPath -ieq $htmlPath) { Remove-Item -LiteralPath $legacyShortcut -Force }
            } catch { }
        }
    }
$shortcutPath = Join-Path $publicDesktop 'Employee Portal.lnk'
$shortcut = $shell.CreateShortcut($shortcutPath)
$shortcut.TargetPath = $htmlPath
$shortcut.WorkingDirectory = $apps
$shortcut.IconLocation = '%SystemRoot%\System32\SHELL32.dll,161'
$shortcut.Description = 'EssilorLuxottica Employee Services'
$shortcut.Save()
Write-Output '=== EMPLOYEE PORTAL ==='
Write-Output ('HTML: ' + $htmlPath)
Write-Output ('Desktop shortcut: ' + (Join-Path $publicDesktop 'Employee Portal.lnk'))
Write-Output 'COMPLETED'
'@

    return ConvertTo-OneLinePowerShellCommand -ScriptText ($scriptText.Replace('__PAYLOAD__', $payload))
}

function Update-SessionStatusText {
    $SessionStatusBlock.Inlines.Clear()

        $ad2Value = if ($global:CredsAD2) { $global:CredsAD2.UserName } else { "N/A" }
    $ad3Value = if ($global:CredsAD3) { $global:CredsAD3.UserName } else { "N/A" }
    $azureValue = if ($global:GraphConnected) { $global:GraphUser } else { "N/A" }

    Add-SessionRun "AD2" $ad2Value $(if ($global:CredsAD2) { [System.Windows.Media.Brushes]::DarkGreen } else { [System.Windows.Media.Brushes]::Gray })
    Add-SessionRun "AD3" $ad3Value $(if ($global:CredsAD3) { [System.Windows.Media.Brushes]::DarkBlue } else { [System.Windows.Media.Brushes]::Gray })
    Add-SessionRun "ADM Azure" $azureValue $(if ($global:GraphConnected) { [System.Windows.Media.Brushes]::DarkViolet } else { [System.Windows.Media.Brushes]::Gray })
}

function Get-AdminCredential {
    param(
        [Parameter(Mandatory=$true)]
        [ValidateSet("AD2","AD3")]
        [string]$Type
    )

    if ($Type -eq "AD2") {
        if (-not $global:CredsAD2) {
            $global:CredsAD2 = Read-SupportToolsCredential -Message "Enter AD2 credentials to read AD LAPS"
        }
        Update-SessionStatusText
        return $global:CredsAD2
    }

    if (-not $global:CredsAD3) {
        $global:CredsAD3 = Read-SupportToolsCredential -Message "Enter AD3 credentials to read AD LAPS"
    }
    Update-SessionStatusText
    return $global:CredsAD3
}

function Show-DeviceResult {
    param([object]$Device)

    $global:CurrentDevice = $Device
    $localAdminAccountName = Get-LocalAdminAccountName -Device $Device
    $localAdmin = "{0}\{1}" -f $Device.Name.ToUpper(), $localAdminAccountName

    $NameBlock.Text = $Device.Name
    $SourceBlock.Text = if ($Device.Tier -and $Device.Tier -ne "Intune") { "$($Device.Source) ($($Device.Tier))" } else { $Device.Source }
    $DeviceTypeBlock.Text = $Device.DeviceType
    $LocationBlock.Text = $Device.Location
    $LocalAdminBox.Text = $localAdmin

    $dns = if ($Device.Reachability.Dns) { "OK" } else { "Failed" }
    $ping = if ($Device.Reachability.Ping) { "OK" } else { "Blocked/Failed" }
    $winrm = if ($Device.Reachability.WinRM) { "OK" } else { "Blocked/Failed" }

    Write-OutputLine ("Name: {0}" -f $Device.Name) "Black"
    Write-OutputLine ("Source: {0}" -f $SourceBlock.Text) "DarkBlue"
    Write-OutputLine ("Device type: {0}" -f $Device.DeviceType) "DarkBlue"
    Write-OutputLine ("DNS: {0} | Ping: {1} | WinRM: {2}" -f $dns, $ping, $winrm) "Black"
    Write-OutputLine ("Local admin account for install: {0}" -f $localAdmin) "DarkBlue"

    if (-not $Device.Reachability.Dns) {
        Set-Status "Device found, but DNS could not resolve the computer name. Install is disabled." "Red"
        $InstallButton.IsEnabled = $false
        if ($CopyTrustedHostsButton) { $CopyTrustedHostsButton.IsEnabled = $false }
        if ($CopyConnectWiseRepairButton) { $CopyConnectWiseRepairButton.IsEnabled = $true }
        return
    }

    Set-Status "Device found and ready for credential validation during install." "Green"
    $InstallButton.IsEnabled = $true
    if ($CopyTrustedHostsButton) { $CopyTrustedHostsButton.IsEnabled = $true }
    if ($CopyConnectWiseRepairButton) { $CopyConnectWiseRepairButton.IsEnabled = $true }
}

function New-PortalShortcutFile {
    param(
        [Parameter(Mandatory=$true)]
        [string]$ShortcutPath
    )

    $shell = New-Object -ComObject WScript.Shell
    $shortcut = $shell.CreateShortcut($ShortcutPath)
    $shortcut.TargetPath = "C:\APPS\Employee Portal.html"
    $shortcut.WorkingDirectory = "C:\APPS"
    $shortcut.IconLocation = "%SystemRoot%\System32\SHELL32.dll,161"
    $shortcut.Description = "EssilorLuxottica Employee Services"
    $shortcut.Save()
}

function Remove-LegacyPortalShortcutsFromAdminShare {
    param([Parameter(Mandatory=$true)][string]$DriveRoot)

    $legacyAppShortcut = Join-Path $DriveRoot "APPS\Employee Portal.lnk"
    Remove-Item -LiteralPath $legacyAppShortcut -Force -ErrorAction SilentlyContinue

    $shell = New-Object -ComObject WScript.Shell
    Get-ChildItem -LiteralPath (Join-Path $DriveRoot 'Users') -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notin @('Public', 'Default', 'Default User', 'All Users') } |
        ForEach-Object {
            $legacyShortcut = Join-Path $_.FullName 'Desktop\Employee Portal.lnk'
            if (-not (Test-Path -LiteralPath $legacyShortcut)) { return }
            try {
                $existing = $shell.CreateShortcut($legacyShortcut)
                if ($existing.TargetPath -ieq 'C:\APPS\Employee Portal.html') {
                    Remove-Item -LiteralPath $legacyShortcut -Force -ErrorAction SilentlyContinue
                }
            } catch { }
        }
}

function Install-EmployeePortalRemote {
    param(
        [object]$Device,
        [pscredential]$Credential
    )

    $drive = $null
    $tempShortcut = $null
    try {
        Write-OutputLine "[INFO] Connecting to remote admin share..." "Black"
        $drive = New-TemporaryAdminDrive -ComputerName $Device.Name -Credential $Credential

        $remoteApps = Join-Path $drive.Root "APPS"
        $remotePublicDesktop = Join-Path $drive.Root "Users\Public\Desktop"
        $remoteHtml = Join-Path $remoteApps "Employee Portal.html"
        $remoteDesktopShortcut = Join-Path $remotePublicDesktop "Employee Portal.lnk"

        $sourceHtml = Join-Path -Path $ScriptRoot -ChildPath "Employee Portal.html"

        if (-not (Test-Path -LiteralPath $sourceHtml)) {
            throw "Source portal file not found: $sourceHtml"
        }

        Write-OutputLine "[INFO] Preparing C:\APPS on remote computer..." "Black"
        if (-not (Test-Path -LiteralPath $remoteApps)) {
            New-Item -ItemType Directory -Path $remoteApps -Force | Out-Null
        }

        if (-not (Test-Path -LiteralPath $remotePublicDesktop)) {
            New-Item -ItemType Directory -Path $remotePublicDesktop -Force | Out-Null
        }

        Copy-Item -LiteralPath $sourceHtml -Destination $remoteHtml -Force
        Write-OutputLine "Employee Portal HTML copied to C:\APPS." "Green"

        Remove-LegacyPortalShortcutsFromAdminShare -DriveRoot $drive.Root
        $tempShortcut = Join-Path $env:TEMP ("Employee Portal {0}.lnk" -f ([guid]::NewGuid().ToString("N")))
        New-PortalShortcutFile -ShortcutPath $tempShortcut
        Copy-Item -LiteralPath $tempShortcut -Destination $remoteDesktopShortcut -Force
        Write-OutputLine "Employee Portal shortcut copied to Public Desktop." "Green"

        Write-OutputLine "[OK] Employee Portal installation completed." "Green"
    }
    finally {
        if ($tempShortcut -and (Test-Path -LiteralPath $tempShortcut)) {
            Remove-Item -LiteralPath $tempShortcut -Force -ErrorAction SilentlyContinue
        }
        if ($drive) {
            Remove-TemporaryAdminDrive -Name $drive.Name
        }
    }
}

function Install-EmployeePortalRemoteViaSession {
    param(
        [object]$Device,
        [pscredential]$Credential
    )

    $session = $null
    $tempShortcut = $null
    try {
        Write-OutputLine "[INFO] Connecting through PowerShell remoting..." "Black"
        $session = New-PSSession -ComputerName $Device.Name -Credential $Credential -Authentication Negotiate -ErrorAction Stop

        $sourceHtml = Join-Path -Path $ScriptRoot -ChildPath "Employee Portal.html"

        if (-not (Test-Path -LiteralPath $sourceHtml)) {
            throw "Source portal file not found: $sourceHtml"
        }

        Invoke-Command -Session $session -ScriptBlock {
            if (-not (Test-Path -LiteralPath "C:\APPS")) {
                New-Item -ItemType Directory -Path "C:\APPS" -Force | Out-Null
            }
            if (-not (Test-Path -LiteralPath "C:\Users\Public\Desktop")) {
                New-Item -ItemType Directory -Path "C:\Users\Public\Desktop" -Force | Out-Null
            }
            $legacyAppShortcut = "C:\APPS\Employee Portal.lnk"
            Remove-Item -LiteralPath $legacyAppShortcut -Force -ErrorAction SilentlyContinue
            $shell = New-Object -ComObject WScript.Shell
            Get-ChildItem "C:\Users" -Directory -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -notin @('Public', 'Default', 'Default User', 'All Users') } |
                ForEach-Object {
                    $legacyShortcut = Join-Path $_.FullName "Desktop\Employee Portal.lnk"
                    if (Test-Path -LiteralPath $legacyShortcut) {
                        try {
                            $existing = $shell.CreateShortcut($legacyShortcut)
                            if ($existing.TargetPath -ieq "C:\APPS\Employee Portal.html") {
                                Remove-Item -LiteralPath $legacyShortcut -Force -ErrorAction SilentlyContinue
                            }
                        } catch { }
                    }
                }
        } -ErrorAction Stop

        Copy-Item -LiteralPath $sourceHtml -Destination "C:\APPS\Employee Portal.html" -ToSession $session -Force -ErrorAction Stop
        Write-OutputLine "Employee Portal HTML copied to C:\APPS." "Green"

        $tempShortcut = Join-Path $env:TEMP ("Employee Portal {0}.lnk" -f ([guid]::NewGuid().ToString("N")))
        New-PortalShortcutFile -ShortcutPath $tempShortcut
        Copy-Item -LiteralPath $tempShortcut -Destination "C:\Users\Public\Desktop\Employee Portal.lnk" -ToSession $session -Force -ErrorAction Stop
        Write-OutputLine "Employee Portal shortcut copied to Public Desktop." "Green"

        Write-OutputLine "[OK] Employee Portal installation completed." "Green"
    }
    finally {
        if ($tempShortcut -and (Test-Path -LiteralPath $tempShortcut)) {
            Remove-Item -LiteralPath $tempShortcut -Force -ErrorAction SilentlyContinue
        }
        if ($session) {
            Remove-PSSession -Session $session
        }
    }
}

function Install-EmployeePortalWithFallback {
    param(
        [object]$Device,
        [pscredential]$Credential
    )

    try {
        Install-EmployeePortalRemote -Device $Device -Credential $Credential
        return
    }
    catch {
        $shareError = $_.Exception.Message
        Write-OutputLine ("[WARN] Admin share copy failed: {0}" -f $shareError) "Orange"
        Write-OutputLine "[INFO] Trying PowerShell remoting fallback..." "Black"
    }

    Install-EmployeePortalRemoteViaSession -Device $Device -Credential $Credential
}

function Start-EmployeePortalSearch {
    if(Test-SupportToolsGraphSignInActive -Owner $window){return}
    $computer = $ComputerNameBox.Text.Trim().ToUpper()
    if ([string]::IsNullOrWhiteSpace($computer)) {
        [System.Windows.MessageBox]::Show("Please enter a computer name.", "Missing Info", "OK", "Error")
        return
    }

    Reset-DeviceFields
    Clear-Output
    Write-OutputLine ("[INFO] Searching Active Directory ELCORP for {0}..." -f $computer) "Black"

    try {
        $adDevice = Search-ActiveDirectoryDevice -ComputerName $computer
        if ($adDevice) {
            Show-DeviceResult -Device $adDevice
            return
        }

        Write-OutputLine "[INFO] Device not found in Active Directory. Searching Intune / Entra..." "Orange"
    }
    catch {
        Write-OutputLine ("[WARN] Active Directory lookup failed: {0}" -f $_.Exception.Message) "Orange"
        Write-OutputLine "[INFO] Trying Intune / Entra lookup next..." "Black"
    }

    try {
        $entraDevice = Search-EntraDevice -ComputerName $computer
        if ($entraDevice) {
            Show-DeviceResult -Device $entraDevice
            return
        }

        $NameBlock.Text = $computer
        $SourceBlock.Text = "Not found"
        Set-Status "Device was not found in Active Directory or Intune / Entra." "Red"
        Write-OutputLine "[ERROR] Device not found in either source." "Red"
    }
    catch {
        if($_.Exception -is [OperationCanceledException]){Set-Status 'Microsoft sign-in or device search cancelled.' 'Gray'; return}
        $NameBlock.Text = $computer
        $SourceBlock.Text = "Lookup failed"
        Set-Status "Lookup failed. See details below." "Red"
        Write-OutputLine ("[ERROR] Intune / Entra lookup failed: {0}" -f $_.Exception.Message) "Red"
    }
}

function Start-EmployeePortalInstall {
    if (-not $global:CurrentDevice) {
        [System.Windows.MessageBox]::Show("Please search for a device first.", "Missing Device", "OK", "Error")
        return
    }

    $device = $global:CurrentDevice
    $confirmation = [System.Windows.MessageBox]::Show(("Install Employee Portal on {0}?" -f $device.Name), "Confirm Employee Portal Install", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning)
    if ($confirmation -ne [System.Windows.MessageBoxResult]::Yes) { Write-OutputLine "[INFO] Employee Portal installation canceled by operator."; return }
    $InstallButton.IsEnabled = $false
    Set-Status "Installing Employee Portal..." "Black"

    try {
        if ($device.IsIntuneOnly) {
            Write-OutputLine "[INFO] Intune / Entra device: requesting local admin LAPS password manually." "DarkBlue"
            $credential = Get-ManualLocalAdminCredential -Device $device
        }
        else {
            Write-OutputLine ("[INFO] AD device {0}: retrieving AD LAPS password using {1}." -f $device.Tier, $(if ($device.Tier -eq "T3") { "AD3" } else { "AD2" })) "DarkBlue"
            $credential = Get-AdLapsLocalAdminCredential -Device $device
        }

        Test-LocalAdminCredential -Device $device -Credential $credential | Out-Null

        Install-EmployeePortalWithFallback -Device $device -Credential $credential
        Set-Status "Installation completed." "Green"
    }
    catch {
        $errorMessage = $_.Exception.Message
        Write-OutputLine ("[ERROR] Installation failed: {0}" -f $errorMessage) "Red"
        $remoteErrorCategory = Get-RemoteAccessErrorCategory -Message $errorMessage
        if ($remoteErrorCategory -eq "RemoteUacOrAccessDenied") {
            Write-OutputLine "[INFO] Remote administration is blocked on the target computer." "Orange"
            Write-OutputLine "[INFO] The LocalAdmin password may be correct, but Windows Remote UAC filtering can prevent access to the administrative share." "Orange"
            Write-OutputLine "[INFO] Click COPY CW REPAIR and run that command on the endpoint through ConnectWise, then run the installation again." "Orange"
        }
        elseif ($remoteErrorCategory -eq "TrustedHosts") {
            Write-OutputLine "[INFO] WinRM reached the endpoint, but local-account authentication requires TrustedHosts on this admin computer." "Orange"
            Write-OutputLine "[INFO] Click COPY TRUSTEDHOSTS FIX, run it locally as Administrator, then run the installation again." "Orange"
            Write-OutputLine "[INFO] If the admin share still returns Access is denied after that, use COPY CW REPAIR on the endpoint through ConnectWise." "Orange"
        }
        Set-Status "Installation failed. See Activity Log." "Red"
    }
    finally {
        $InstallButton.IsEnabled = $true
    }
}

$LoginAD2Button.Add_Click({
    $global:CredsAD2 = Read-SupportToolsCredential -Message "Enter AD2 credentials to read AD LAPS"
    Update-SessionStatusText
})

$LoginAD3Button.Add_Click({
    $global:CredsAD3 = Read-SupportToolsCredential -Message "Enter AD3 credentials to read AD LAPS"
    Update-SessionStatusText
})

$ConnectGraphButton.Add_Click({
    if(Test-SupportToolsGraphSignInActive -Owner $window){return}
    if ($global:GraphLoginInProgress) { return }

    try {
        $global:GraphLoginInProgress = $true
        $ConnectGraphButton.IsEnabled = $false
        Set-Status "Opening ADM Azure login..." "DarkBlue"
        Connect-GraphSession
        [System.Windows.MessageBox]::Show("Microsoft Graph session connected.")
    }
    catch {
        if($_.Exception -is [OperationCanceledException]){Set-Status 'Microsoft sign-in cancelled.' 'Gray'; return}
        [System.Windows.MessageBox]::Show("Graph login failed: $($_.Exception.Message)", "Graph Login", "OK", "Error")
    }
    finally {
        $global:GraphLoginInProgress = $false
        $ConnectGraphButton.IsEnabled = $true
    }
})

$ClearSessionsButton.Add_Click({
    Clear-RiversideADCredential
    $global:CredsAD2 = $null
    $global:CredsAD3 = $null
    Update-SessionStatusText
    [System.Windows.MessageBox]::Show("AD credentials cleared. Azure session retained.")
})

$DisconnectGraphButton.Add_Click({
    try {
        Import-RequiredGraphModules
        Disconnect-SupportToolsGraphSession
        $global:GraphConnected = $false
        $global:GraphUser = $null
        Update-SessionStatusText
        Set-Status "Azure signed out. Other tools may need to sign in again." "Gray"
    }
    catch {
        $message = Write-ModuleError -ErrorRecord $_ -Operation "sign out of Microsoft Graph"
        [System.Windows.MessageBox]::Show("Azure logout failed: $message", "Azure Logout", "OK", "Error") | Out-Null
    }
})

$SearchButton.Add_Click({ Start-EmployeePortalSearch })

if ($CopyTrustedHostsButton) {
    $CopyTrustedHostsButton.Add_Click({
        try {
            Set-ClipboardText -Text (Get-TrustedHostsFixCommand) -Label "TrustedHosts fix command"
        }
        catch {
            Write-OutputLine ("[ERROR] Could not copy TrustedHosts fix command: {0}" -f $_.Exception.Message) "Red"
            [System.Windows.MessageBox]::Show($_.Exception.Message, "TrustedHosts Fix", "OK", "Error") | Out-Null
        }
    })
}

if ($CopyConnectWiseRepairButton) {
    $CopyConnectWiseRepairButton.Add_Click({
        try {
            Set-ClipboardText -Text (Get-RemoteAccessPreparationCommand) -Label "ConnectWise repair command"
        }
        catch {
            Write-OutputLine ("[ERROR] Could not copy ConnectWise repair command: {0}" -f $_.Exception.Message) "Red"
            [System.Windows.MessageBox]::Show($_.Exception.Message, "ConnectWise Repair", "OK", "Error") | Out-Null
        }
    })
}

if ($CopyConnectWisePortalButton) {
    $CopyConnectWisePortalButton.Add_Click({
        try {
            $command = Get-ConnectWisePortalInstallCommand
            Set-ClipboardText -Text $command -Label "ConnectWise portal install command"
            Write-OutputLine "[INFO] Run the copied command through ConnectWise Run Command on the target endpoint. No file transfer or remote share is required." "DarkBlue"
        }
        catch {
            Write-OutputLine ("[ERROR] Could not copy ConnectWise portal command: {0}" -f $_.Exception.Message) "Red"
            [System.Windows.MessageBox]::Show($_.Exception.Message, "ConnectWise Portal Install", "OK", "Error") | Out-Null
        }
    })
}

$ComputerNameBox.Add_KeyDown({
    if ($_.Key -eq "Return") {
        Start-EmployeePortalSearch
        $_.Handled = $true
    }
})

$InstallButton.Add_Click({ Start-EmployeePortalInstall })
$ExitButton.Add_Click({ $window.Close() })

Update-SessionStatusText
$window.Add_ContentRendered({
    $window.Topmost = $true
    $window.Activate() | Out-Null
    $window.Topmost = $false
    $window.Activate() | Out-Null
})

Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'Core\SupportTools.Version.psm1') -ErrorAction Stop
$versionBar = Add-SupportToolsVersionBar -Window $window -Root (Split-Path -Parent $PSScriptRoot) -Tool 'EmployeePortal'
$window.ShowDialog() | Out-Null
