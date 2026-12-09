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
function Write-ModuleError {
    param([Parameter(Mandatory)][System.Management.Automation.ErrorRecord]$ErrorRecord,[Parameter(Mandatory)][string]$Operation)
    $message = Get-SupportToolsErrorMessage -ErrorRecord $ErrorRecord
    Write-SupportToolsLog -Level Error -Message "$global:SupportToolsModuleName operation '$Operation' failed: $message"
    return $message
}
$ADServer = Get-SupportToolsDirectoryServer -Default "ELCORP.GROUP"
$global:EntraLapsBrowserChoicePath = Join-Path $ScriptRoot "EntraLapsBrowserChoice.txt"
$global:EntraLapsBrowserChoice = "Default browser"
if (Test-Path $global:EntraLapsBrowserChoicePath) {
    $saved = ((Get-Content $global:EntraLapsBrowserChoicePath -Raw -ErrorAction SilentlyContinue) + "").Trim()
    if ($saved -in @("Default browser", "Edge", "Chrome")) { $global:EntraLapsBrowserChoice = $saved }
}

function Test-RunningAsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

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

function Set-ClipboardText {
    param(
        [Parameter(Mandatory=$true)][string]$Text,
        [string]$Label = "Command"
    )

    Set-Clipboard -Value $Text
    Write-OutputLine ("[OK] {0} copied to clipboard." -f $Label) "Green"
    if ($FooterStatusBlock) { $FooterStatusBlock.Text = "$Label copied to clipboard." }
}

function Escape-SingleQuotedString {
    param([string]$Value)
    if ($null -eq $Value) { return "" }
    return $Value.Replace("'", "''")
}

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

function Get-RemoteAccessErrorCategory {
    param([string]$Message)
    if ([string]::IsNullOrWhiteSpace($Message)) { return "Unknown" }
    if ($Message -match "0x8009030e|0x80090311|TrustedHosts|server identity could not be verified|specified logon session does not exist") { return "TrustedHosts" }
    if ($Message -match "Access is denied|System error 5") { return "RemoteUacOrAccessDenied" }
    return "Other"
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

    $ad2Value = if ($global:CredsAD2) { $global:CredsAD2.UserName } else { "N/A" }
    $ad3Value = if ($global:CredsAD3) { $global:CredsAD3.UserName } else { "N/A" }
    $azureValue = if ($global:GraphConnected) { $global:GraphUser } else { "N/A" }

    Add-SessionRun "AD2" $ad2Value $(if ($global:CredsAD2) { [System.Windows.Media.Brushes]::DarkGreen } else { [System.Windows.Media.Brushes]::Gray })
    Add-SessionRun "AD3" $ad3Value $(if ($global:CredsAD3) { [System.Windows.Media.Brushes]::DarkBlue } else { [System.Windows.Media.Brushes]::Gray })
    Add-SessionRun "ADM Azure" $azureValue $(if ($global:GraphConnected) { [System.Windows.Media.Brushes]::DarkViolet } else { [System.Windows.Media.Brushes]::Gray })
}

function Import-RequiredADModule {
    if (-not (Get-Module -ListAvailable -Name ActiveDirectory)) {
        throw "ActiveDirectory PowerShell module is not installed on this computer."
    }
    Import-Module ActiveDirectory -ErrorAction Stop
}

function Import-RequiredGraphModules {
    # Direct Graph REST reads need only the authentication module (fast to load).
    Import-SupportToolsGraphModules -AuthenticationOnly
}

function Connect-GraphSession {
    Import-RequiredGraphModules

    $context = Invoke-SupportToolsGraphSignIn -Owner $window -GraphModulePath (Join-Path $supportToolsRoot 'Core\SupportTools.Graph.psm1') -Scopes @("Device.Read.All", "DeviceManagementManagedDevices.Read.All")

    $global:GraphConnected = $true
    $global:GraphUser = if ($context.Account) { $context.Account } else { "Connected" }
    Update-SessionStatusText
}

function Ensure-GraphScopes {
    param([string[]]$Scopes)
    Invoke-SupportToolsGraphSignIn -Owner $window -GraphModulePath (Join-Path $supportToolsRoot 'Core\SupportTools.Graph.psm1') -Scopes $Scopes | Out-Null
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

function Get-LocalAdminAccountName {
    param([object]$Device)

    if ($Device -and -not $Device.IsIntuneOnly -and $Device.Tier -eq "T3") {
        return "LocalAdminIndus"
    }

    return "LocalAdmin"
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

function New-EntraLapsPortalUrl {
    param([string]$ObjectId)

    if ([string]::IsNullOrWhiteSpace($ObjectId)) {
        return $null
    }

    return "https://entra.microsoft.com/#view/Microsoft_AAD_Devices/DeviceDetailsMenuBlade/~/LocalAdminPassword/objectId/$ObjectId"
}

function Get-BrowserExecutablePath {
    param([string]$BrowserName)

    $candidatePaths = @()
    $programFiles = [Environment]::GetEnvironmentVariable("ProgramFiles")
    $programFilesX86 = [Environment]::GetEnvironmentVariable("ProgramFiles(x86)")
    $localAppData = [Environment]::GetEnvironmentVariable("LOCALAPPDATA")
    $basePaths = @($programFiles, $programFilesX86, $localAppData) | Where-Object {
        -not [string]::IsNullOrWhiteSpace([string]$_)
    }

    if ($BrowserName -eq "Edge") {
        foreach ($basePath in $basePaths) {
            $candidatePaths += (Join-Path $basePath "Microsoft\Edge\Application\msedge.exe")
        }
    }
    elseif ($BrowserName -eq "Chrome") {
        foreach ($basePath in $basePaths) {
            $candidatePaths += (Join-Path $basePath "Google\Chrome\Application\chrome.exe")
        }
    }

    foreach ($path in $candidatePaths) {
        if (-not [string]::IsNullOrWhiteSpace($path) -and (Test-Path -LiteralPath $path)) {
            return $path
        }
    }

    return $null
}

function Open-EntraLapsPortal {
    param(
        [string]$Url,
        [string]$BrowserName = "Default browser"
    )

    if ([string]::IsNullOrWhiteSpace($Url)) {
        [System.Windows.MessageBox]::Show("No Entra LAPS page is available for the current device.", "Open Entra LAPS", "OK", "Information") | Out-Null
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

    [System.Windows.MessageBox]::Show("$BrowserName was not found on this computer. Opening with the default browser instead.", "Open Entra LAPS", "OK", "Information") | Out-Null
    Start-Process $Url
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

function Get-ManualLocalAdminCredential {
    param([object]$Device)

    $accountName = Get-LocalAdminAccountName -Device $Device
    $username = "{0}\{1}" -f $Device.Name.ToUpper(), $accountName

    return Show-ManualLocalAdminCredentialDialog -Device $Device -Username $username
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

function Remove-TemporaryAdminDrive {
    param([string]$Name)

    if ([string]::IsNullOrWhiteSpace($Name)) { return }
    try { Remove-PSDrive -Name $Name -Force -ErrorAction SilentlyContinue } catch { }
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
