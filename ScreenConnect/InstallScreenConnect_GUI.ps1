# InstallScreenConnect_GUI.ps1
# EssilorLuxottica - Remote ScreenConnect deployment tool for AD and Intune / Entra devices.

Add-Type -AssemblyName PresentationFramework

$ScriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$supportToolsRoot = Split-Path -Parent $ScriptRoot
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.Logging.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.Errors.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.Graph.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.GraphAuthentication.psm1') -ErrorAction Stop
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.Credentials.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.AdSession.psm1') -Force -ErrorAction Stop
$global:SupportToolsModuleName = 'ScreenConnect'
$ADServer = "ELCORP.GROUP"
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
        [System.Windows.MessageBox]::Show("This tool must run as Administrator, but the script path could not be detected.", "Install ScreenConnect", "OK", "Error")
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
        [System.Windows.MessageBox]::Show("Install ScreenConnect must run as Administrator to use LocalAdmin for remote deployment.", "Administrator Required", "OK", "Warning")
    }

    exit
}

$global:CredsAD2 = $null
$global:CredsAD3 = $null
$global:GraphConnected = $false
$global:GraphUser = $null
$global:GraphLoginInProgress = $false
$global:CurrentDevice = $null
$global:InstallerMap = [ordered]@{
    APP = "ScreenConnect.ClientSetup.APP.exe"
    WEB = "ScreenConnect.ClientSetup.WEB.exe"
}

[xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
    Title="Install ScreenConnect - EssilorLuxottica Support Tools" Height="740" Width="1040"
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
            <TextBlock Text="Install ScreenConnect" FontSize="26" FontWeight="SemiBold" Foreground="#152238"/>
            <TextBlock Text="Remote deployment using LocalAdmin credentials" FontSize="12" Foreground="#5A6673" Margin="0,4,0,0"/>
        </StackPanel>

        <Border Grid.Row="1" Style="{StaticResource Panel}" Margin="0,0,0,14">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="16"/>
                    <ColumnDefinition Width="160"/>
                    <ColumnDefinition Width="12"/>
                    <ColumnDefinition Width="112"/>
                </Grid.ColumnDefinitions>
                <StackPanel Grid.Column="0">
                    <TextBlock Text="Computer name" Style="{StaticResource FieldLabel}"/>
                    <TextBox Name="ComputerNameBox" Height="34" FontSize="14" Padding="8,6"/>
                </StackPanel>
                <StackPanel Grid.Column="2">
                    <TextBlock Text="Install mode" Style="{StaticResource FieldLabel}"/>
                    <ComboBox Name="InstallModeCombo" Height="34" FontSize="13" Padding="8,5"/>
                </StackPanel>
                <Button Grid.Column="4" Name="SearchButton" Content="SEARCH" Style="{StaticResource PrimaryButton}" VerticalAlignment="Bottom"/>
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
                        <TextBlock Text="3. Use C$ admin share first, then WinRM fallback" TextWrapping="Wrap" Foreground="#243447" Margin="0,0,0,6"/>
                        <TextBlock Text="4. Copy and silently install APP, WEB, or both clients" TextWrapping="Wrap" Foreground="#243447" Margin="0,0,0,12"/>
                        <TextBlock Text="AD LAPS passwords are retrieved automatically with AD2/AD3. Intune / Entra LAPS passwords must be pasted manually by the technician." TextWrapping="Wrap" Foreground="#5A6673" FontSize="12"/>
                    </StackPanel>
                </ScrollViewer>
            </Border>

            <Border Grid.Row="0" Grid.Column="2" Grid.RowSpan="3" Style="{StaticResource Panel}">
                <Grid>
                    <Grid.RowDefinitions>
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

                    <StackPanel Grid.Row="3" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,12,0,0">
                        <Button Name="CopyTrustedHostsButton" Content="COPY TRUSTEDHOSTS FIX" ToolTip="Run this command as Administrator on this admin computer." Width="176" Height="32" IsEnabled="False" Margin="0,0,8,0"/>
                        <Button Name="CopyConnectWiseRepairButton" Content="COPY CW REPAIR" ToolTip="Run this command on the target endpoint through ConnectWise." Width="132" Height="32" IsEnabled="False" Margin="0,0,8,0"/>
                        <Button Name="InstallButton" Content="INSTALL SCREENCONNECT" Width="154" Height="32" IsEnabled="False" Margin="0,0,8,0"/>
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
$InstallModeCombo = $window.FindName("InstallModeCombo")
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
$InstallButton = $window.FindName("InstallButton")
$ExitButton = $window.FindName("ExitButton")
$FooterStatusBlock = $window.FindName("FooterStatusBlock")

@("APP", "WEB", "BOTH") | ForEach-Object { [void]$InstallModeCombo.Items.Add($_) }
$InstallModeCombo.SelectedIndex = 2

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

    if ($Device.DeviceType -eq "Unknown") {
        Set-Status "Device found, but Laptop/Desktop could not be detected. Install is disabled." "Orange"
        Write-OutputLine "[WARN] Device type could not be detected from AD or Entra groups." "Orange"
        $InstallButton.IsEnabled = $false
        if ($CopyTrustedHostsButton) { $CopyTrustedHostsButton.IsEnabled = $true }
        if ($CopyConnectWiseRepairButton) { $CopyConnectWiseRepairButton.IsEnabled = $true }
        return
    }

    if (-not $Device.Reachability.Dns) {
        Set-Status "Device found, but DNS could not resolve the computer name. Install is disabled." "Red"
        $InstallButton.IsEnabled = $false
        if ($CopyTrustedHostsButton) { $CopyTrustedHostsButton.IsEnabled = $true }
        if ($CopyConnectWiseRepairButton) { $CopyConnectWiseRepairButton.IsEnabled = $true }
        return
    }

    Set-Status "Device found and ready for credential validation during install." "Green"
    $InstallButton.IsEnabled = $true
    if ($CopyTrustedHostsButton) { $CopyTrustedHostsButton.IsEnabled = $true }
    if ($CopyConnectWiseRepairButton) { $CopyConnectWiseRepairButton.IsEnabled = $true }
}

function Get-SelectedScreenConnectInstallers {
    param([ValidateSet("APP","WEB","BOTH")][string]$Mode)

    Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.Distribution.psm1') -ErrorAction Stop
    $null = Get-SupportToolsPayload -Root $supportToolsRoot -Name 'ScreenConnect'
    $selectedModes = if ($Mode -eq "BOTH") { @("APP", "WEB") } else { @($Mode) }
    $installers = foreach ($selectedMode in $selectedModes) {
        $fileName = [string]$global:InstallerMap[$selectedMode]
        $fullPath = Join-Path $ScriptRoot $fileName
        if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
            throw "Installer not found: $fullPath"
        }

        $signature = Get-AuthenticodeSignature -LiteralPath $fullPath
        if ($signature.Status -ne [System.Management.Automation.SignatureStatus]::Valid) {
            $approved = Read-SupportToolsJson (Join-Path $ScriptRoot 'InstallerProvenance.json')
            if ($selectedMode -ne 'APP' -or $signature.Status -ne [System.Management.Automation.SignatureStatus]::UnknownError -or -not $signature.SignerCertificate -or $signature.SignerCertificate.Thumbprint -ine $approved.SignerThumbprint -or $fileName -cne $approved.FileName -or (Get-SupportToolsSha256 $fullPath) -ine $approved.SHA256) {
                throw "Installer signature is not valid and exact-artifact provenance does not match: $fileName ($($signature.Status)). Obtain and review a new official copy."
            }
            Write-OutputLine '[WARNING] APP installer matches the owner-attested company portal artifact. Windows certificate-chain trust is not established.' 'Orange'
        }

        [pscustomobject]@{
            Mode = $selectedMode
            FileName = $fileName
            FullPath = $fullPath
            SizeMB = [math]::Round((Get-Item -LiteralPath $fullPath).Length / 1MB, 2)
        }
    }

    return @($installers)
}

function Get-ScreenConnectRemoteInstallScript {
    return {
        param(
            [string]$StagingPath,
            [string[]]$FileNames
        )

        $ErrorActionPreference = "Stop"
        $results = New-Object System.Collections.Generic.List[object]

        foreach ($fileName in $FileNames) {
            $installerPath = Join-Path $StagingPath $fileName
            if (-not (Test-Path -LiteralPath $installerPath -PathType Leaf)) {
                throw "Remote installer not found: $installerPath"
            }

            $process = Start-Process -FilePath $installerPath -ArgumentList "/quiet" -Wait -PassThru -WindowStyle Hidden
            if ($process.ExitCode -notin @(0, 3010)) {
                throw "Installer '$fileName' returned exit code $($process.ExitCode)."
            }

            $results.Add([pscustomobject]@{
                Installer = $fileName
                ExitCode = $process.ExitCode
            })
        }

        Start-Sleep -Seconds 8

        $services = @(Get-Service -ErrorAction SilentlyContinue | Where-Object {
            $_.Name -like "ScreenConnect Client*" -or
            $_.DisplayName -like "ScreenConnect Client*" -or
            $_.DisplayName -like "ConnectWise Control Client*"
        } | Select-Object Name, DisplayName, Status)

        $folders = @(
            Get-ChildItem -Path "${env:ProgramFiles(x86)}\ScreenConnect Client*" -Directory -ErrorAction SilentlyContinue
            Get-ChildItem -Path "$env:ProgramFiles\ScreenConnect Client*" -Directory -ErrorAction SilentlyContinue
        ) | Select-Object -ExpandProperty FullName -Unique

        if ($services.Count -eq 0 -and $folders.Count -eq 0) {
            throw "Installers completed, but no ScreenConnect service or installation folder was detected."
        }

        [pscustomobject]@{
            Results = @($results)
            Services = @($services)
            Folders = @($folders)
        }
    }
}

function Write-ScreenConnectInstallResult {
    param([object]$Result)

    foreach ($item in @($Result.Results)) {
        $restartNote = if ([int]$item.ExitCode -eq 3010) { " (restart required)" } else { "" }
        Write-OutputLine ("[OK] Installer completed: {0} | Exit code: {1}{2}" -f $item.Installer, $item.ExitCode, $restartNote) "Green"
    }

    foreach ($service in @($Result.Services)) {
        $color = if ([string]$service.Status -eq "Running") { "Green" } else { "Orange" }
        Write-OutputLine ("[INFO] Service: {0} | Status: {1}" -f $service.DisplayName, $service.Status) $color
    }

    foreach ($folder in @($Result.Folders)) {
        Write-OutputLine ("[INFO] Install folder: {0}" -f $folder) "DarkBlue"
    }
}

function Install-ScreenConnectRemote {
    param(
        [object]$Device,
        [pscredential]$Credential,
        [ValidateSet("APP","WEB","BOTH")][string]$Mode
    )

    $installers = Get-SelectedScreenConnectInstallers -Mode $Mode
    $drive = $null
    try {
        Write-OutputLine "[INFO] Connecting to remote admin share..." "Black"
        $drive = New-TemporaryAdminDrive -ComputerName $Device.Name -Credential $Credential

        $remoteStagingShare = Join-Path $drive.Root "ProgramData\EssilorLuxotticaSupportTools\ScreenConnect"
        if (-not (Test-Path -LiteralPath $remoteStagingShare)) {
            New-Item -ItemType Directory -Path $remoteStagingShare -Force | Out-Null
        }

        foreach ($installer in $installers) {
            Write-OutputLine ("[INFO] Copying {0} ({1} MB)..." -f $installer.FileName, $installer.SizeMB) "Black"
            Copy-Item -LiteralPath $installer.FullPath -Destination (Join-Path $remoteStagingShare $installer.FileName) -Force -ErrorAction Stop
        }

        Write-OutputLine "[OK] Installer payload copied through the admin share." "Green"
        Write-OutputLine "[INFO] Executing installer through PowerShell remoting..." "Black"
        $result = Invoke-Command -ComputerName $Device.Name -Credential $Credential -Authentication Negotiate `
            -ScriptBlock (Get-ScreenConnectRemoteInstallScript) `
            -ArgumentList "C:\ProgramData\EssilorLuxotticaSupportTools\ScreenConnect", (,@($installers.FileName)) `
            -ErrorAction Stop

        Write-ScreenConnectInstallResult -Result $result
        Write-OutputLine "[OK] ScreenConnect installation completed." "Green"
    }
    finally {
        if ($drive) {
            Remove-TemporaryAdminDrive -Name $drive.Name
        }
    }
}

function Install-ScreenConnectRemoteViaSession {
    param(
        [object]$Device,
        [pscredential]$Credential,
        [ValidateSet("APP","WEB","BOTH")][string]$Mode
    )

    $installers = Get-SelectedScreenConnectInstallers -Mode $Mode
    $session = $null
    try {
        Write-OutputLine "[INFO] Connecting through PowerShell remoting..." "Black"
        $session = New-PSSession -ComputerName $Device.Name -Credential $Credential -Authentication Negotiate -ErrorAction Stop
        $remoteStaging = "C:\ProgramData\EssilorLuxotticaSupportTools\ScreenConnect"

        Invoke-Command -Session $session -ScriptBlock {
            param($Path)
            if (-not (Test-Path -LiteralPath $Path)) {
                New-Item -ItemType Directory -Path $Path -Force | Out-Null
            }
        } -ArgumentList $remoteStaging -ErrorAction Stop

        foreach ($installer in $installers) {
            Write-OutputLine ("[INFO] Copying {0} ({1} MB) through PowerShell remoting..." -f $installer.FileName, $installer.SizeMB) "Black"
            Copy-Item -LiteralPath $installer.FullPath -Destination (Join-Path $remoteStaging $installer.FileName) `
                -ToSession $session -Force -ErrorAction Stop
        }

        $result = Invoke-Command -Session $session -ScriptBlock (Get-ScreenConnectRemoteInstallScript) `
            -ArgumentList $remoteStaging, (,@($installers.FileName)) -ErrorAction Stop

        Write-ScreenConnectInstallResult -Result $result
        Write-OutputLine "[OK] ScreenConnect installation completed." "Green"
    }
    finally {
        if ($session) {
            Remove-PSSession -Session $session
        }
    }
}

function Install-ScreenConnectWithFallback {
    param(
        [object]$Device,
        [pscredential]$Credential,
        [ValidateSet("APP","WEB","BOTH")][string]$Mode
    )

    try {
        Install-ScreenConnectRemote -Device $Device -Credential $Credential -Mode $Mode
        return
    }
    catch {
        $shareError = $_.Exception.Message
        Write-OutputLine ("[WARN] Admin share deployment failed: {0}" -f $shareError) "Orange"
        Write-OutputLine "[INFO] Trying full PowerShell remoting fallback..." "Black"
    }

    Install-ScreenConnectRemoteViaSession -Device $Device -Credential $Credential -Mode $Mode
}

function Start-ScreenConnectSearch {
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

function Start-ScreenConnectInstall {
    if (-not $global:CurrentDevice) {
        [System.Windows.MessageBox]::Show("Please search for a device first.", "Missing Device", "OK", "Error")
        return
    }

    $device = $global:CurrentDevice
    $mode = [string]$InstallModeCombo.SelectedItem
    if ($mode -notin @("APP", "WEB", "BOTH")) {
        [System.Windows.MessageBox]::Show("Please select APP, WEB, or BOTH.", "Missing Install Mode", "OK", "Error")
        return
    }

    $confirmation = [System.Windows.MessageBox]::Show(("Install ScreenConnect ({0}) on {1}?" -f $mode, $device.Name), "Confirm ScreenConnect Install", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning)
    if ($confirmation -ne [System.Windows.MessageBoxResult]::Yes) { Write-OutputLine "[INFO] ScreenConnect installation canceled by operator."; return }

    $InstallButton.IsEnabled = $false
    Set-Status ("Installing ScreenConnect ({0})..." -f $mode) "Black"

    try {
        $selectedInstallers = Get-SelectedScreenConnectInstallers -Mode $mode
        Write-OutputLine ("[INFO] Installation mode: {0}" -f $mode) "DarkBlue"
        Write-OutputLine ("[INFO] Payload: {0}" -f (($selectedInstallers.FileName) -join ", ")) "DarkBlue"

        if ($device.IsIntuneOnly) {
            Write-OutputLine "[INFO] Intune / Entra device: requesting local admin LAPS password manually." "DarkBlue"
            $credential = Get-ManualLocalAdminCredential -Device $device
        }
        else {
            Write-OutputLine ("[INFO] AD device {0}: retrieving AD LAPS password using {1}." -f $device.Tier, $(if ($device.Tier -eq "T3") { "AD3" } else { "AD2" })) "DarkBlue"
            $credential = Get-AdLapsLocalAdminCredential -Device $device
        }

        Test-LocalAdminCredential -Device $device -Credential $credential | Out-Null

        Install-ScreenConnectWithFallback -Device $device -Credential $credential -Mode $mode
        Set-Status "Installation completed." "Green"
    }
    catch {
        $errorMessage = $_.Exception.Message
        Write-OutputLine ("[ERROR] Installation failed: {0}" -f $errorMessage) "Red"
        $remoteErrorCategory = Get-RemoteAccessErrorCategory -Message $errorMessage
        if ($remoteErrorCategory -eq "RemoteUacOrAccessDenied") {
            Write-OutputLine "[INFO] Remote administration is blocked on the target computer." "Orange"
            Write-OutputLine "[INFO] The LocalAdmin password may be correct, but Windows Remote UAC filtering can prevent access to the administrative share." "Orange"
            Write-OutputLine "[INFO] Click COPY CW REPAIR and run that command on the endpoint through ConnectWise, then retry." "Orange"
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

$SearchButton.Add_Click({ Start-ScreenConnectSearch })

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

$ComputerNameBox.Add_KeyDown({
    if ($_.Key -eq "Return") {
        Start-ScreenConnectSearch
        $_.Handled = $true
    }
})

$InstallButton.Add_Click({ Start-ScreenConnectInstall })
$ExitButton.Add_Click({ $window.Close() })

Update-SessionStatusText
$window.Add_ContentRendered({
    $window.Topmost = $true
    $window.Activate() | Out-Null
    $window.Topmost = $false
    $window.Activate() | Out-Null
})

Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'Core\SupportTools.Version.psm1') -ErrorAction Stop
$versionBar = Add-SupportToolsVersionBar -Window $window -Root (Split-Path -Parent $PSScriptRoot) -Tool 'ScreenConnect'
$window.ShowDialog() | Out-Null
