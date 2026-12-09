# PrinterManagement_Remote_GUI.ps1
# EssilorLuxottica Support Tools - Printer Management read-only inventory
# Phase 1: catalog validation and remote printer inventory only.
# =====================================================================

[CmdletBinding()]
param()

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Windows.Forms

$ScriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$ToolRoot = Split-Path -Parent $ScriptRoot
Import-Module (Join-Path $ToolRoot 'Core\SupportTools.Logging.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $ToolRoot 'Core\SupportTools.Errors.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $ToolRoot 'Core\SupportTools.Graph.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $ToolRoot 'Core\SupportTools.Credentials.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $ToolRoot 'Core\SupportTools.PrinterCatalog.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $ToolRoot 'Core\SupportTools.PrinterData.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $ToolRoot 'Core\SupportTools.PrinterRemoteInventory.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $ToolRoot 'Core\SupportTools.AdSession.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $ToolRoot 'Core\SupportTools.Background.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $ScriptRoot 'SupportTools.PrinterAuthentication.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $ScriptRoot 'SupportTools.PrinterReports.psm1') -Force -ErrorAction Stop
$script:PrinterReadState = @{ Operation = $null }
$script:PrinterWriteState = @{ Operation = $null }
$script:PrinterWritePending = $false
$script:PrinterWindowClosed = $false
$script:PrinterGraphSignInActive = $false
$global:SupportToolsModuleName = 'Printer Management'
function Write-ModuleError {
    param([Parameter(Mandatory)][System.Management.Automation.ErrorRecord]$ErrorRecord,[Parameter(Mandatory)][string]$Operation)
    $message = Get-SupportToolsErrorMessage -ErrorRecord $ErrorRecord
    Write-SupportToolsLog -Level Error -Message "$global:SupportToolsModuleName operation '$Operation' failed: $message"
    return $message
}
$DataDir = Join-Path $ScriptRoot "Data"
$PrinterCatalogPath = Join-Path $DataDir "PrinterCatalog.csv"
$DriverCatalogDraftPath = Join-Path $DataDir "DriverCatalog.draft.json"
$DriverCatalogReviewPath = Join-Path $DataDir "DriverCatalog.review.csv"
$DriverRoot = Join-Path $ToolRoot "CorePackages\Printer Drivers"
$DriverZipRoot = Join-Path $ToolRoot "CorePackages\Printer Driver Zips"
$ADServer = Get-SupportToolsDirectoryServer -Default "ELCORP.GROUP"

$global:EntraLapsBrowserChoicePath = Join-Path $DataDir "EntraLapsBrowserChoice.txt"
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

$global:CredsAD2 = $null
$global:CredsAD3 = $null
$global:GraphConnected = $false
$global:GraphUser = $null
$global:CurrentDevice = $null
$global:CurrentLocalCredential = $null
$global:PrinterCatalog = @()
$global:DriverDraftEntries = @()
$global:DriverReviewEntries = @()
$global:RemoteInventory = @()
$global:IsRunningAsAdmin = Test-RunningAsAdministrator
$global:IsBusy = $false
$global:RemoteWriteActionsAvailable = $false
$global:DirectRemoteWriteStatus = "Not tested"
$global:ScheduledTaskWriteStatus = "Not tested"
$global:LastInventoryMethod = ""
$global:LastConnectWiseRemoveCommand = ""
$global:LastConnectWiseUpdateIpCommand = ""
$global:CwSelectedCatalogRow  = $null
$global:CwSelectedDriverEntry = $null

[xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
    Title="Printer Management - EssilorLuxottica Support Tools" Height="850" Width="1320"
        MinHeight="780" MinWidth="1180"
        ResizeMode="CanResizeWithGrip" WindowStartupLocation="CenterScreen"
        Background="#F3F5F7">
    <Window.Resources>
        <Style TargetType="Button" x:Key="PrimaryButton">
            <Setter Property="Height" Value="34"/>
            <Setter Property="MinWidth" Value="120"/>
            <Setter Property="Padding" Value="14,4"/>
            <Setter Property="Background" Value="#1F6FB2"/>
            <Setter Property="Foreground" Value="White"/>
            <Setter Property="BorderBrush" Value="#18588E"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Cursor" Value="Hand"/>
        </Style>
        <Style TargetType="Button" x:Key="NeutralButton">
            <Setter Property="Height" Value="34"/>
            <Setter Property="MinWidth" Value="120"/>
            <Setter Property="Padding" Value="14,4"/>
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

        <StackPanel Grid.Row="0" Margin="0,0,0,12">
            <TextBlock Name="ToolTitleText" Text="Printer Management" FontSize="26" FontWeight="SemiBold" Foreground="#152238"/>
            <TextBlock Name="ToolDescriptionText" Text="Remote printer inventory, management, and ConnectWise fallback" FontSize="12" Foreground="#5A6673" Margin="0,4,0,0"/>
            <WrapPanel Margin="0,8,0,0">
                <Button Name="ConnectGraphButton" Content="ADM AZURE LOGIN" Style="{StaticResource NeutralButton}" Margin="0,0,8,0"/>
                <Button Name="ClearSessionsButton" Content="CLEAR AD CREDS" Style="{StaticResource NeutralButton}" Margin="0,0,8,0" ToolTip="Clear AD credentials only; keep the Azure session."/>
                <Button Name="DisconnectGraphButton" Content="AZURE LOGOUT" Style="{StaticResource NeutralButton}" ToolTip="Sign out of the shared Graph cache for this Windows user. Other tools may need to sign in again."/>
            </WrapPanel>
        </StackPanel>

        <Border Name="PrinterSummaryPanel" Grid.Row="1" Style="{StaticResource Panel}" Margin="0,0,0,12">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="*"/>
                </Grid.ColumnDefinitions>
                <StackPanel Grid.Column="0">
                    <TextBlock Text="Printers" Style="{StaticResource FieldLabel}"/>
                    <TextBlock Name="SummaryPrintersText" Text="-" FontSize="18" FontWeight="SemiBold"/>
                </StackPanel>
                <StackPanel Grid.Column="1">
                    <TextBlock Text="Driver models" Style="{StaticResource FieldLabel}"/>
                    <TextBlock Name="SummaryModelsText" Text="-" FontSize="18" FontWeight="SemiBold"/>
                </StackPanel>
                <StackPanel Grid.Column="2">
                    <TextBlock Text="Approved" Style="{StaticResource FieldLabel}"/>
                    <TextBlock Name="SummaryApprovedText" Text="-" FontSize="18" FontWeight="SemiBold" Foreground="DarkGreen"/>
                </StackPanel>
                <StackPanel Grid.Column="3">
                    <TextBlock Text="TestRequired" Style="{StaticResource FieldLabel}"/>
                    <TextBlock Name="SummaryTestRequiredText" Text="-" FontSize="18" FontWeight="SemiBold" Foreground="DarkOrange"/>
                </StackPanel>
                <StackPanel Grid.Column="4">
                    <TextBlock Text="Missing" Style="{StaticResource FieldLabel}"/>
                    <TextBlock Name="SummaryMissingText" Text="-" FontSize="18" FontWeight="SemiBold" Foreground="DarkRed"/>
                </StackPanel>
                <StackPanel Grid.Column="5">
                    <TextBlock Text="InstallReady Yes" Style="{StaticResource FieldLabel}"/>
                    <TextBlock Name="SummaryReadyYesText" Text="-" FontSize="18" FontWeight="SemiBold" Foreground="DarkGreen"/>
                </StackPanel>
                <StackPanel Grid.Column="6">
                    <TextBlock Text="InstallReady No" Style="{StaticResource FieldLabel}"/>
                    <TextBlock Name="SummaryReadyNoText" Text="-" FontSize="18" FontWeight="SemiBold" Foreground="DarkRed"/>
                </StackPanel>
            </Grid>
        </Border>

        <TabControl Grid.Row="2" Name="MainTabs">
            <TabItem Header="Catalog">
                <Grid Margin="8">
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>

                    <Border Grid.Row="0" Style="{StaticResource Panel}" Margin="0,0,0,10">
                        <Grid>
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="10"/>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="10"/>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="10"/>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="10"/>
                                <ColumnDefinition Width="160"/>
                                <ColumnDefinition Width="10"/>
                                <ColumnDefinition Width="120"/>
                            </Grid.ColumnDefinitions>
                            <StackPanel Grid.Column="0">
                                <TextBlock Text="Printer" Style="{StaticResource FieldLabel}"/>
                                <TextBox Name="FilterPrinterBox" Height="30" Padding="6,4"/>
                            </StackPanel>
                            <StackPanel Grid.Column="2">
                                <TextBlock Text="Location" Style="{StaticResource FieldLabel}"/>
                                <TextBox Name="FilterLocationBox" Height="30" Padding="6,4"/>
                            </StackPanel>
                            <StackPanel Grid.Column="4">
                                <TextBlock Text="Brand" Style="{StaticResource FieldLabel}"/>
                                <TextBox Name="FilterBrandBox" Height="30" Padding="6,4"/>
                            </StackPanel>
                            <StackPanel Grid.Column="6">
                                <TextBlock Text="Model" Style="{StaticResource FieldLabel}"/>
                                <TextBox Name="FilterModelBox" Height="30" Padding="6,4"/>
                            </StackPanel>
                            <StackPanel Grid.Column="8">
                                <TextBlock Text="Status" Style="{StaticResource FieldLabel}"/>
                                <ComboBox Name="FilterStatusCombo" Height="30"/>
                            </StackPanel>
                            <Button Grid.Column="10" Name="ClearCatalogFiltersButton" Content="CLEAR" Style="{StaticResource NeutralButton}" VerticalAlignment="Bottom"/>
                        </Grid>
                    </Border>

                    <Border Grid.Row="1" Style="{StaticResource Panel}">
                        <Grid>
                            <Grid.RowDefinitions>
                                <RowDefinition Height="Auto"/>
                                <RowDefinition Height="*"/>
                            </Grid.RowDefinitions>
                            <Grid Grid.Row="0" Margin="0,0,0,8">
                                <Grid.ColumnDefinitions>
                                    <ColumnDefinition Width="*"/>
                                    <ColumnDefinition Width="Auto"/>
                                </Grid.ColumnDefinitions>
                                <TextBlock Text="Printer Catalog" Style="{StaticResource SectionTitle}" Margin="0"/>
                                <TextBlock Grid.Column="1" Name="CatalogCountText" Text="" Foreground="#5A6673" FontSize="12" VerticalAlignment="Center"/>
                            </Grid>
                            <DataGrid Grid.Row="1" Name="CatalogGrid" AutoGenerateColumns="False" IsReadOnly="True"
                                      CanUserAddRows="False" AlternatingRowBackground="#F8FAFC"
                                      GridLinesVisibility="Horizontal" BorderBrush="#D9E0E7">
                                <DataGrid.Columns>
                                    <DataGridTextColumn Header="PRINTER" Binding="{Binding PRINTER}" Width="105"/>
                                    <DataGridTextColumn Header="LOCATION" Binding="{Binding LOCATION}" Width="125"/>
                                    <DataGridTextColumn Header="IP" Binding="{Binding IP}" Width="135"/>
                                    <DataGridTextColumn Header="BRAND" Binding="{Binding BRAND}" Width="130"/>
                                    <DataGridTextColumn Header="MODEL" Binding="{Binding MODEL}" Width="2*"/>
                                    <DataGridTextColumn Header="STATUS" Binding="{Binding STATUS}" Width="110"/>
                                </DataGrid.Columns>
                            </DataGrid>
                        </Grid>
                    </Border>
                </Grid>
            </TabItem>

            <TabItem Header="Remote Inventory">
                <Grid Margin="8">
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>

                    <Border Grid.Row="0" Style="{StaticResource Panel}" Margin="0,0,0,10">
                        <Grid>
                            <Grid.RowDefinitions>
                                <RowDefinition Height="Auto"/>
                                <RowDefinition Height="Auto"/>
                            </Grid.RowDefinitions>
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="10"/>
                                <ColumnDefinition Width="130"/>
                                <ColumnDefinition Width="10"/>
                                <ColumnDefinition Width="175"/>
                                <ColumnDefinition Width="10"/>
                                <ColumnDefinition Width="160"/>
                            </Grid.ColumnDefinitions>
                            <StackPanel Grid.Column="0">
                                <TextBlock Text="Target computer" Style="{StaticResource FieldLabel}"/>
                                <TextBox Name="ComputerNameBox" Height="34" FontSize="14" Padding="8,6"/>
                            </StackPanel>
                            <Button Grid.Column="2" Name="SearchDeviceButton" Content="FIND DEVICE" Style="{StaticResource PrimaryButton}" VerticalAlignment="Bottom"/>
                            <Button Grid.Column="4" Name="TestAccessButton" Content="TEST REMOTE ACCESS" Style="{StaticResource NeutralButton}" MinWidth="160" IsEnabled="False" VerticalAlignment="Bottom"/>
                            <Button Grid.Column="6" Name="LoadInventoryButton" Content="LOAD INVENTORY" Style="{StaticResource PrimaryButton}" IsEnabled="False" VerticalAlignment="Bottom"/>
                            <StackPanel Name="PrinterRemoteActionsPanel" Grid.Row="1" Grid.ColumnSpan="7" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,8,0,0">
                                <Button Name="RestartSpoolerButton" Content="RESTART SPOOLER" ToolTip="Restarts Print Spooler on the target and closes Windows Settings. This may interrupt active print jobs." Style="{StaticResource NeutralButton}" Width="150" Margin="0,0,10,0" IsEnabled="False"/>
                                <Button Name="CopyTrustedHostsButton" Content="COPY TRUSTEDHOSTS FIX" ToolTip="For remote targets: run this command on the admin computer where Printer Management is running. Local Mode reads printers directly and does not use TrustedHosts." ToolTipService.ShowOnDisabled="True" Style="{StaticResource NeutralButton}" Width="175" Margin="0,0,10,0" IsEnabled="False"/>
                                <Button Name="CopyConnectWiseRepairButton" Content="COPY CW REPAIR" ToolTip="For remote targets: run this remote-access repair command on the target endpoint through ConnectWise. It is not needed for local printer inventory in Local Mode." ToolTipService.ShowOnDisabled="True" Style="{StaticResource NeutralButton}" Width="160" IsEnabled="False"/>
                            </StackPanel>
                        </Grid>
                    </Border>

                    <Border Grid.Row="1" Style="{StaticResource Panel}" Margin="0,0,0,10">
                        <Grid>
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="2*"/>
                            </Grid.ColumnDefinitions>
                            <StackPanel Grid.Column="0">
                                <TextBlock Text="Name" Style="{StaticResource FieldLabel}"/>
                                <TextBlock Name="DeviceNameText" Text="-" FontWeight="SemiBold"/>
                            </StackPanel>
                            <StackPanel Grid.Column="1">
                                <TextBlock Text="Source" Style="{StaticResource FieldLabel}"/>
                                <TextBlock Name="DeviceSourceText" Text="-" FontWeight="SemiBold"/>
                            </StackPanel>
                            <StackPanel Grid.Column="2">
                                <TextBlock Text="Device type" Style="{StaticResource FieldLabel}"/>
                                <TextBlock Name="DeviceTypeText" Text="-" FontWeight="SemiBold"/>
                            </StackPanel>
                            <StackPanel Grid.Column="3">
                                <TextBlock Text="Local admin" Style="{StaticResource FieldLabel}"/>
                                <TextBlock Name="DeviceAdminText" Text="-" FontWeight="SemiBold"/>
                            </StackPanel>
                            <StackPanel Grid.Column="4">
                                <TextBlock Text="Reachability" Style="{StaticResource FieldLabel}"/>
                                <TextBlock Name="DeviceReachabilityText" Text="-" FontWeight="SemiBold" TextWrapping="Wrap"/>
                            </StackPanel>
                            <StackPanel Grid.Column="5">
                                <TextBlock Text="Remote access" Style="{StaticResource FieldLabel}"/>
                                <TextBlock Name="RemoteAccessText" Text="Not tested" FontWeight="SemiBold" TextWrapping="Wrap"/>
                            </StackPanel>
                        </Grid>
                    </Border>

                    <Border Name="PrinterInventoryPanel" Grid.Row="2" Style="{StaticResource Panel}">
                        <Grid>
                            <Grid.RowDefinitions>
                                <RowDefinition Height="Auto"/>
                                <RowDefinition Height="*"/>
                                <RowDefinition Height="Auto"/>
                                <RowDefinition Height="Auto"/>
                            </Grid.RowDefinitions>
                            <Grid Grid.Row="0" Margin="0,0,0,8">
                                <Grid.ColumnDefinitions>
                                    <ColumnDefinition Width="*"/>
                                    <ColumnDefinition Width="Auto"/>
                                </Grid.ColumnDefinitions>
                                <StackPanel>
                                    <TextBlock Text="Installed Printers" Style="{StaticResource SectionTitle}" Margin="0"/>
                                    <TextBlock Name="InventoryMethodText" Text="No inventory loaded yet." Foreground="#5A6673" FontSize="12" Margin="0,4,0,0"/>
                                </StackPanel>
                                <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
                                    <TextBlock Name="InventoryCountText" Text="" Foreground="#5A6673" FontSize="12" VerticalAlignment="Center" Margin="0,0,12,0"/>
                                    <Button Name="ExportInventoryButton" Content="EXPORT INVENTORY" Style="{StaticResource NeutralButton}" IsEnabled="False"/>
                                </StackPanel>
                            </Grid>
                            <DataGrid Grid.Row="1" Name="InventoryGrid" AutoGenerateColumns="False" IsReadOnly="True"
                                      CanUserAddRows="False" AlternatingRowBackground="#F8FAFC"
                                      GridLinesVisibility="Horizontal" BorderBrush="#D9E0E7">
                                <DataGrid.Columns>
                                    <DataGridTextColumn Header="Printer Name" Binding="{Binding PrinterName}" Width="2*"/>
                                    <DataGridTextColumn Header="Port Name" Binding="{Binding PortName}" Width="1.3*"/>
                                    <DataGridTextColumn Header="Port IP" Binding="{Binding PortIPAddress}" Width="110"/>
                                    <DataGridTextColumn Header="Driver Name" Binding="{Binding DriverName}" Width="2*"/>
                                    <DataGridTextColumn Header="PrinterStatus" Binding="{Binding PrinterStatus}" Width="110"/>
                                </DataGrid.Columns>
                            </DataGrid>
                            <Border Grid.Row="2" BorderBrush="#D9E0E7" BorderThickness="1" Background="#F8FAFC" Margin="0,8,0,8" Padding="10,6" MinHeight="34">
                                <TextBlock Name="SelectedPrinterDetailsText"
                                           Text="Select a printer to enable actions. Double-click or right-click > Details for full details."
                                           TextWrapping="NoWrap"
                                           TextTrimming="CharacterEllipsis"
                                           Foreground="#344154"
                                           VerticalAlignment="Center"/>
                            </Border>
                            <WrapPanel Grid.Row="3" HorizontalAlignment="Right">
                                <Button Name="UserPrintingButton" Content="USER PRINTING" ToolTip="Print a test page with a signed-in user's preferences or change that user's output bin." Style="{StaticResource NeutralButton}" Width="140" Margin="0,0,10,0" IsEnabled="False"/>
                                <Button Name="OpenPrinterQueueButton" Content="OPEN QUEUE" Style="{StaticResource NeutralButton}" Width="130" Margin="0,0,10,0" IsEnabled="False"/>
                                <Button Name="TestSelectedPrinterButton" Content="TEST PRINTER" ToolTip="Reads the selected TCP/IP printer and tests its configured TCP port from the target computer. No print data is sent." Style="{StaticResource NeutralButton}" Width="130" Margin="0,0,10,0" IsEnabled="False"/>
                                <Button Name="AddPrinterFromCatalogButton" Content="ADD PRINTER FROM CATALOG" Style="{StaticResource NeutralButton}" MinWidth="220" Margin="0,0,10,0" IsEnabled="False"/>
                                <Button Name="UpdateIpPortButton" Content="UPDATE IP / PORT" Style="{StaticResource NeutralButton}" Width="150" Margin="0,0,10,0" IsEnabled="False"/>
                                <Button Name="RemoveSelectedPrinterButton" Content="REMOVE SELECTED PRINTER" Style="{StaticResource NeutralButton}" Width="190" Margin="0,0,10,0" IsEnabled="False"/>
                                <Button Name="RefreshInventoryButton" Content="REFRESH INVENTORY" Style="{StaticResource PrimaryButton}" Width="160" IsEnabled="False"/>
                            </WrapPanel>
                        </Grid>
                    </Border>
                </Grid>
            </TabItem>

            <TabItem Header="ConnectWise Fallback">
                <ScrollViewer VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
                <Grid Margin="8">
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                    </Grid.RowDefinitions>

                    <Border Grid.Row="0" Style="{StaticResource Panel}" Margin="0,0,0,10">
                        <Grid>
                            <Grid.RowDefinitions>
                                <RowDefinition Height="Auto"/>
                                <RowDefinition Height="10"/>
                                <RowDefinition Height="Auto"/>
                                <RowDefinition Height="Auto"/>
                            </Grid.RowDefinitions>
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="10"/>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="10"/>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="10"/>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="10"/>
                                <ColumnDefinition Width="110"/>
                            </Grid.ColumnDefinitions>
                            <StackPanel Grid.Column="0">
                                <TextBlock Text="Current printer IP / Old IP" Style="{StaticResource FieldLabel}"/>
                                <TextBox Name="CwOldIPBox" Height="30" Padding="6,4"/>
                            </StackPanel>
                            <StackPanel Grid.Column="2">
                                <TextBlock Text="New IP (Update)" Style="{StaticResource FieldLabel}"/>
                                <TextBox Name="CwNewIPBox" Height="30" Padding="6,4"/>
                            </StackPanel>
                            <StackPanel Grid.Column="4">
                                <TextBlock Text="Printer name filter (optional)" Style="{StaticResource FieldLabel}"/>
                                <TextBox Name="CwPrinterFilterBox" Height="30" Padding="6,4"/>
                            </StackPanel>
                            <StackPanel Grid.Column="6">
                                <TextBlock Text="Exact printer name to remove" Style="{StaticResource FieldLabel}"/>
                                <TextBox Name="CwPrinterNameExactBox" Height="30" Padding="6,4"/>
                            </StackPanel>
                            <Button Grid.Column="8" Name="CwInventoryButton" Content="INVENTORY" Style="{StaticResource PrimaryButton}" VerticalAlignment="Bottom"/>
                            <StackPanel Grid.Row="2" Grid.ColumnSpan="9" Orientation="Horizontal">
                                <Button Name="CwUpdateByOldIPButton" Content="UPDATE BY OLD IP" Style="{StaticResource NeutralButton}" Width="165" Margin="0,0,8,0"/>
                                <Button Name="CwRemovePrinterButton" Content="REMOVE PRINTER" Style="{StaticResource NeutralButton}" Width="150" Margin="0,0,8,0"/>
                                <Button Name="CopyConnectWiseDiagButton" Content="COPY CW DIAGNOSTIC" ToolTip="Run this diagnostic command on the target endpoint through ConnectWise." Style="{StaticResource NeutralButton}" Width="180" Margin="0,0,8,0"/>
                                <Button Name="CopyCwRestartSpoolerButton" Content="COPY CW SPOOLER RESTART" ToolTip="Copies a ConnectWise command to restart Print Spooler and close Windows Settings. This may interrupt active print jobs." Style="{StaticResource NeutralButton}" Width="215"/>
                            </StackPanel>
                            <TextBlock Grid.Row="3" Grid.ColumnSpan="9" Margin="0,8,0,0" TextWrapping="Wrap" Foreground="#5A6673" FontSize="11"
                                       Text="No target validation is required. Inventory does not need any field. Update by Old IP uses Current printer IP + New IP with optional name filter. Remove requires the exact printer name. Run the generated command in ConnectWise on the target endpoint."/>
                        </Grid>
                    </Border>

                    <Border Grid.Row="1" Style="{StaticResource Panel}" Margin="0,0,0,10">
                        <StackPanel>
                            <TextBlock Text="Add Printer via ConnectWise" Style="{StaticResource SectionTitle}" Margin="0,0,0,6"/>
                            <TextBlock TextWrapping="Wrap" Foreground="#5A6673" FontSize="11" Margin="0,0,0,8"
                                       Text="Select a printer from the catalog, send the prebuilt driver ZIP to the endpoint via ScreenConnect Files, then copy and run the install command in ConnectWise Run Command."/>
                            <StackPanel Orientation="Horizontal" Margin="0,0,0,6">
                                <Button Name="CwSelectPrinterButton" Content="SELECT PRINTER FROM CATALOG" Style="{StaticResource NeutralButton}" MinWidth="222" Margin="0,0,8,0"/>
                                <Button Name="CwCreateZipButton" Content="DOWNLOAD / COPY ZIP" Style="{StaticResource NeutralButton}" MinWidth="178" Margin="0,0,8,0" IsEnabled="False"/>
                                <Button Name="CwCopyAddPrinterCommandButton" Content="COPY CW ADD PRINTER COMMAND" Style="{StaticResource PrimaryButton}" MinWidth="235" IsEnabled="False"/>
                            </StackPanel>
                            <Border Name="CwAddPrinterPreviewBorder" Visibility="Collapsed" Background="#F8FAFC" BorderBrush="#D9E0E7" BorderThickness="1" CornerRadius="4" Padding="10,8,10,8" Margin="0,2,0,0">
                                <TextBlock Name="CwAddPrinterPreviewText" FontFamily="Consolas" FontSize="11" TextWrapping="Wrap" Foreground="#243447"/>
                            </Border>
                        </StackPanel>
                    </Border>

                    <Border Grid.Row="2" Style="{StaticResource Panel}" Margin="0,0,0,10">
                        <Grid>
                            <Grid.RowDefinitions>
                                <RowDefinition Height="Auto"/>
                                <RowDefinition Height="*"/>
                            </Grid.RowDefinitions>
                            <TextBlock Text="ConnectWise Command" Style="{StaticResource SectionTitle}" Margin="0,0,0,8"/>
                            <TextBox Grid.Row="1" Name="CwCommandBox" IsReadOnly="True" TextWrapping="Wrap"
                                     VerticalScrollBarVisibility="Auto" FontFamily="Consolas" FontSize="10.5"
                                     BorderBrush="#D9E0E7" BorderThickness="1" Background="#F1F3F5"
                                     Padding="8,6" MinHeight="120"/>
                        </Grid>
                    </Border>

                    <Border Grid.Row="3" Style="{StaticResource Panel}" Margin="0,0,0,10">
                        <TextBlock TextWrapping="Wrap" Foreground="#5A6673" FontSize="12"
                                   Text="No target validation is required. Run the generated command in ConnectWise Run Command on the target endpoint. ConnectWise runs commands as SYSTEM — this avoids WinRM, SMB admin share, LAPS, and remote firewall blockers. Inventory first, then update. Old printer ports are not removed automatically."/>
                    </Border>

                    <StackPanel Grid.Row="4" Orientation="Horizontal" HorizontalAlignment="Right">
                        <Button Name="CwCopyCommandButton" Content="COPY COMMAND" Style="{StaticResource PrimaryButton}" Width="150" Margin="0,0,8,0"/>
                        <Button Name="CwClearButton" Content="CLEAR" Style="{StaticResource NeutralButton}" Width="90"/>
                    </StackPanel>
                </Grid>
                </ScrollViewer>
            </TabItem>

            <TabItem Header="Logs">
                <Grid Margin="8">
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>
                    <Grid Grid.Row="0" Margin="0,0,0,8">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <TextBlock Text="Activity Logs" Style="{StaticResource SectionTitle}" Margin="0" VerticalAlignment="Center"/>
                        <StackPanel Grid.Column="1" Orientation="Horizontal">
                            <Button Name="ExportLogsButton" Content="EXPORT LOGS" Style="{StaticResource NeutralButton}" Margin="0,0,8,0"/>
                            <Button Name="ClearLogButton" Content="CLEAR LOG" ToolTip="Clears the current activity log; operation history is retained." Style="{StaticResource NeutralButton}"/>
                        </StackPanel>
                    </Grid>
                    <RichTextBox Grid.Row="1" Name="LogBox" IsReadOnly="True" VerticalScrollBarVisibility="Auto"
                                 BorderBrush="#D9E0E7" Background="#FFFFFF">
                        <FlowDocument><Paragraph/></FlowDocument>
                    </RichTextBox>
                    <WrapPanel Grid.Row="2" Margin="0,12,0,8">
                        <TextBlock Text="Operation History" Style="{StaticResource SectionTitle}" Margin="0,0,12,0" VerticalAlignment="Center"/>
                        <TextBox Name="HistoryFilterBox" Width="180" Margin="0,0,8,0" ToolTip="Filter by operation, target, printer or outcome."/>
                        <ComboBox Name="HistoryOutcomeCombo" Width="110" Margin="0,0,8,0"/>
                        <Button Name="RefreshHistoryButton" Content="REFRESH HISTORY" Style="{StaticResource NeutralButton}" Margin="0,0,8,0"/>
                        <Button Name="ExportHistoryButton" Content="EXPORT HISTORY" Style="{StaticResource NeutralButton}" Margin="0,0,8,0"/>
                        <TextBlock Name="HistoryCountText" VerticalAlignment="Center"/>
                    </WrapPanel>
                    <DataGrid Grid.Row="3" Name="HistoryGrid" AutoGenerateColumns="False" IsReadOnly="True" CanUserAddRows="False" MinHeight="100" AlternatingRowBackground="#F8FAFC">
                        <DataGrid.Columns>
                            <DataGridTextColumn Header="Time (UTC)" Binding="{Binding Timestamp}" Width="220"/>
                            <DataGridTextColumn Header="Operation" Binding="{Binding Operation}" Width="150"/>
                            <DataGridTextColumn Header="Target" Binding="{Binding Target}" Width="150"/>
                            <DataGridTextColumn Header="Printer" Binding="{Binding Printer}" Width="*"/>
                            <DataGridTextColumn Header="Outcome" Binding="{Binding Outcome}" Width="110"/>
                        </DataGrid.Columns>
                    </DataGrid>
                </Grid>
            </TabItem>
        </TabControl>

        <Grid Grid.Row="3" Margin="0,12,0,0">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="110"/>
            </Grid.ColumnDefinitions>
            <StackPanel Grid.Column="0" Orientation="Horizontal" VerticalAlignment="Center">
                <ProgressBar Name="InventoryProgress" Width="90" Height="6" Margin="0,0,10,0" IsIndeterminate="True" Visibility="Collapsed"/>
                <TextBlock Name="FooterStatusText" Text="Ready." Foreground="#5A6673" VerticalAlignment="Center"/>
            </StackPanel>
            <Button Grid.Column="1" Name="ExitButton" Content="EXIT" Height="32"/>
        </Grid>
    </Grid>
</Window>
"@

$reader = New-Object System.Xml.XmlNodeReader $xaml
$window = [Windows.Markup.XamlReader]::Load($reader)

$MainTabs = $window.FindName("MainTabs")
$SummaryPrintersText = $window.FindName("SummaryPrintersText")
$SummaryModelsText = $window.FindName("SummaryModelsText")
$SummaryApprovedText = $window.FindName("SummaryApprovedText")
$SummaryTestRequiredText = $window.FindName("SummaryTestRequiredText")
$SummaryMissingText = $window.FindName("SummaryMissingText")
$SummaryReadyYesText = $window.FindName("SummaryReadyYesText")
$SummaryReadyNoText = $window.FindName("SummaryReadyNoText")
$FilterPrinterBox = $window.FindName("FilterPrinterBox")
$FilterLocationBox = $window.FindName("FilterLocationBox")
$FilterBrandBox = $window.FindName("FilterBrandBox")
$FilterModelBox = $window.FindName("FilterModelBox")
$FilterStatusCombo = $window.FindName("FilterStatusCombo")
$ClearCatalogFiltersButton = $window.FindName("ClearCatalogFiltersButton")
$CatalogCountText = $window.FindName("CatalogCountText")
$CatalogGrid = $window.FindName("CatalogGrid")
$ComputerNameBox = $window.FindName("ComputerNameBox")
$SearchDeviceButton = $window.FindName("SearchDeviceButton")
$TestAccessButton = $window.FindName("TestAccessButton")
$LoadInventoryButton = $window.FindName("LoadInventoryButton")
$RestartSpoolerButton = $window.FindName("RestartSpoolerButton")
$CopyTrustedHostsButton = $window.FindName("CopyTrustedHostsButton")
$CopyConnectWiseDiagButton         = $window.FindName("CopyConnectWiseDiagButton")
$CopyCwRestartSpoolerButton       = $window.FindName("CopyCwRestartSpoolerButton")
$CwSelectPrinterButton             = $window.FindName("CwSelectPrinterButton")
$CwCreateZipButton                 = $window.FindName("CwCreateZipButton")
$CwCopyAddPrinterCommandButton     = $window.FindName("CwCopyAddPrinterCommandButton")
$CwAddPrinterPreviewBorder         = $window.FindName("CwAddPrinterPreviewBorder")
$CwAddPrinterPreviewText           = $window.FindName("CwAddPrinterPreviewText")
$CwOldIPBox = $window.FindName("CwOldIPBox")
$CwNewIPBox = $window.FindName("CwNewIPBox")
$CwPrinterFilterBox = $window.FindName("CwPrinterFilterBox")
$CwPrinterNameExactBox = $window.FindName("CwPrinterNameExactBox")
$CwCommandBox = $window.FindName("CwCommandBox")
$CwInventoryButton = $window.FindName("CwInventoryButton")
$CwUpdateByOldIPButton = $window.FindName("CwUpdateByOldIPButton")
$CwRemovePrinterButton = $window.FindName("CwRemovePrinterButton")
$CwCopyCommandButton = $window.FindName("CwCopyCommandButton")
$CwClearButton = $window.FindName("CwClearButton")
$CopyConnectWiseRepairButton = $window.FindName("CopyConnectWiseRepairButton")
$DeviceNameText = $window.FindName("DeviceNameText")
$DeviceSourceText = $window.FindName("DeviceSourceText")
$DeviceTypeText = $window.FindName("DeviceTypeText")
$DeviceAdminText = $window.FindName("DeviceAdminText")
$DeviceReachabilityText = $window.FindName("DeviceReachabilityText")
$RemoteAccessText = $window.FindName("RemoteAccessText")
$InventoryMethodText = $window.FindName("InventoryMethodText")
$InventoryCountText = $window.FindName("InventoryCountText")
$InventoryGrid = $window.FindName("InventoryGrid")
$SelectedPrinterDetailsText = $window.FindName("SelectedPrinterDetailsText")
$TestSelectedPrinterButton = $window.FindName("TestSelectedPrinterButton")
$OpenPrinterQueueButton = $window.FindName("OpenPrinterQueueButton")
$ExportInventoryButton = $window.FindName("ExportInventoryButton")
$ExportLogsButton = $window.FindName("ExportLogsButton")
$ExportHistoryButton = $window.FindName("ExportHistoryButton")
$RefreshHistoryButton = $window.FindName("RefreshHistoryButton")
$HistoryGrid = $window.FindName("HistoryGrid")
$HistoryFilterBox = $window.FindName("HistoryFilterBox")
$HistoryOutcomeCombo = $window.FindName("HistoryOutcomeCombo")
$HistoryCountText = $window.FindName("HistoryCountText")
$AddPrinterFromCatalogButton = $window.FindName("AddPrinterFromCatalogButton")
$UpdateIpPortButton = $window.FindName("UpdateIpPortButton")
$RemoveSelectedPrinterButton = $window.FindName("RemoveSelectedPrinterButton")
$CopyCwRemovePrinterButton = $window.FindName("CopyCwRemovePrinterButton")
$CopyCwUpdateIpButton = $window.FindName("CopyCwUpdateIpButton")
$RefreshInventoryButton = $window.FindName("RefreshInventoryButton")
$LogBox = $window.FindName("LogBox")
$ClearLogButton = $window.FindName("ClearLogButton")
$ConnectGraphButton = $window.FindName("ConnectGraphButton")
$ClearSessionsButton = $window.FindName("ClearSessionsButton")
$DisconnectGraphButton = $window.FindName("DisconnectGraphButton")
$FooterStatusText = $window.FindName("FooterStatusText")
$InventoryProgress = $window.FindName("InventoryProgress")
$ExitButton = $window.FindName("ExitButton")

if ($MainTabs) {
    $catalogTab = $null
    $remoteTab = $null
    $cwFallbackTab = $null
    $logsTab = $null
    foreach ($tab in @($MainTabs.Items)) {
        switch ([string]$tab.Header) {
            "Catalog" { $catalogTab = $tab }
            "Remote Inventory" { $remoteTab = $tab }
            "ConnectWise Fallback" { $cwFallbackTab = $tab }
            "Logs" { $logsTab = $tab }
        }
    }
    if ($remoteTab -and $catalogTab -and $logsTab) {
        $MainTabs.Items.Clear()
        $remoteTab.Header = "Remote Inventory / Printer Management"
        [void]$MainTabs.Items.Add($remoteTab)
        if ($cwFallbackTab) { [void]$MainTabs.Items.Add($cwFallbackTab) }
        [void]$MainTabs.Items.Add($catalogTab)
        [void]$MainTabs.Items.Add($logsTab)
        $MainTabs.SelectedIndex = 0
    }
}

function Write-Log {
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet("INFO", "WARNING", "ERROR", "OK")][string]$Level = "INFO"
    )

    if (-not ($LogBox -and $LogBox.Document)) { return }
    $timestamp = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    $line = "[{0}] [{1}] {2}" -f $timestamp, $Level, $Message
    $run = New-Object System.Windows.Documents.Run($line)
    switch ($Level) {
        "OK" { $run.Foreground = [System.Windows.Media.Brushes]::DarkGreen }
        "WARNING" { $run.Foreground = [System.Windows.Media.Brushes]::DarkOrange }
        "ERROR" { $run.Foreground = [System.Windows.Media.Brushes]::Red }
        default { $run.Foreground = [System.Windows.Media.Brushes]::Black }
    }
    $paragraph = New-Object System.Windows.Documents.Paragraph($run)
    $paragraph.Margin = [System.Windows.Thickness]::new(0, 0, 0, 2)
    $LogBox.Document.Blocks.Add($paragraph)
    $LogBox.ScrollToEnd()
}

function Set-FooterStatus {
    param([string]$Text)
    $FooterStatusText.Text = $Text
}

function Set-ClipboardText {
    param(
        [string]$Text,
        [string]$Label
    )
    [System.Windows.Forms.Clipboard]::SetText($Text)
    Write-Log ("{0} copied to clipboard." -f $Label) "OK"
    Set-FooterStatus ("{0} copied to clipboard." -f $Label)
}

function ConvertTo-OneLinePowerShellCommand {
    param(
        [AllowNull()]
        [string]$ScriptText,

        [AllowEmptyCollection()]
        [object[]]$Statements
    )

    if ($PSBoundParameters.ContainsKey('ScriptText')) {
        $Statements = @($ScriptText)
    }

    if (-not $PSBoundParameters.ContainsKey('ScriptText') -and -not $PSBoundParameters.ContainsKey('Statements')) {
        throw "ConvertTo-OneLinePowerShellCommand requires -ScriptText or -Statements."
    }

    $flatStatements = New-Object System.Collections.Generic.List[string]

    foreach ($statement in @($Statements)) {
        if ($null -eq $statement) { continue }

        $text = [string]$statement
        foreach ($line in ($text -split "(`r`n|`n|`r)")) {
            $trimmed = $line.Trim()
            if (-not [string]::IsNullOrWhiteSpace($trimmed)) {
                [void]$flatStatements.Add($trimmed)
            }
        }
    }

    $parts = New-Object System.Collections.Generic.List[string]
    for ($i = 0; $i -lt $flatStatements.Count; $i++) {
        $part = [string]$flatStatements[$i]
        if ($part.EndsWith('|') -or $part.EndsWith(',') -or $part.EndsWith('@(')) {
            [void]$parts.Add($part)
        } else {
            [void]$parts.Add($part.TrimEnd(';') + ';')
        }
    }
    $body = ($parts.ToArray() -join ' ').Trim()
    $body = $body.TrimEnd(';')

    if ([string]::IsNullOrWhiteSpace($body)) {
        throw "ConvertTo-OneLinePowerShellCommand received an empty script body."
    }

    $command = "& { $body }"

    return "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -Command `"$command`""
}

function Escape-SingleQuotedString {
    param([string]$Value)
    return ($Value -replace "'", "''")
}

function Get-PrinterNameFromInventoryItem {
    param([object]$Printer)
    if (-not $Printer) { return "" }

    foreach ($propertyName in @("PrinterName", "Name")) {
        $property = $Printer.PSObject.Properties[$propertyName]
        if ($property -and -not [string]::IsNullOrWhiteSpace([string]$property.Value)) {
            return [string]$property.Value
        }
    }
    return ""
}

function Get-RemoteWriteStatusText {
    if (-not $global:CurrentDevice) { return "Not tested" }
    if ($global:CurrentDevice.IsLocal) { return "Local Mode" }
    return "Direct WinRM: {0}; Scheduled Task: {1}; ConnectWise: Available as manual command" -f $global:DirectRemoteWriteStatus, $global:ScheduledTaskWriteStatus
}

function Set-RemoteAccessSummary {
    param(
        [string]$BaseText,
        [string]$InventoryStatus = ""
    )

    if (-not $RemoteAccessText) { return }
    $cleanBase = [string]$BaseText
    $cleanBase = $cleanBase -replace "\s\|\sInventory:.*$", ""
    $cleanBase = $cleanBase -replace "\s\|\sWrite actions:.*$", ""

    if ([string]::IsNullOrWhiteSpace($InventoryStatus)) {
        $RemoteAccessText.Text = "{0} | Write actions: {1}" -f $cleanBase, (Get-RemoteWriteStatusText)
    }
    else {
        $RemoteAccessText.Text = "{0} | Inventory: {1} | Write actions: {2}" -f $cleanBase, $InventoryStatus, (Get-RemoteWriteStatusText)
    }
}

function Get-TrustedHostsFixCommand {
    if (-not $global:CurrentDevice) { throw "Validate a target computer first." }
    $target = Escape-SingleQuotedString -Value $global:CurrentDevice.Name
    $scriptText = @'
$Target = '__TARGET__'
Start-Service WinRM -ErrorAction SilentlyContinue
$Path = 'WSMan:\localhost\Client\TrustedHosts'
$Current = (Get-Item $Path).Value
if ([string]::IsNullOrWhiteSpace($Current)) { Set-Item $Path -Value $Target -Force } elseif (($Current -split ',') -notcontains $Target) { Set-Item $Path -Value $Target -Concatenate -Force }
Get-Item $Path
'@
    return ConvertTo-OneLinePowerShellCommand -ScriptText ($scriptText.Replace("__TARGET__", $target))
}

function Get-CwInventoryCommand {
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('$ErrorActionPreference = ''Stop''')
    $lines.Add('Write-Host (''Computer: '' + $env:COMPUTERNAME)')
    $lines.Add('Write-Host ''''')
    $lines.Add('Write-Host ''Installed printers and ports:''')
    $lines.Add('$ports = @{}')
    $lines.Add('Get-PrinterPort | ForEach-Object { $ports[$_.Name] = $_ }')
    $lines.Add('Get-Printer | ForEach-Object { $port = $ports[$_.PortName]; [PSCustomObject]@{ PrinterName = $_.Name; PortName = $_.PortName; IPAddress = if ($port -and $port.PrinterHostAddress) { $port.PrinterHostAddress } else { '''' }; PortNumber = if ($port -and $port.PortNumber) { $port.PortNumber } else { '''' }; PortType = if ($_.PortName -like ''WSD-*'') { ''WSD'' } elseif ($port -and $port.PrinterHostAddress) { ''TCP/IP'' } else { ''Other'' }; DriverName = $_.DriverName } } | Format-Table -AutoSize')
    return '%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -Command "' + ($lines -join '; ') + '"'
}

function Get-CwUpdateByOldIPCommand {
    $oldIp = $CwOldIPBox.Text.Trim()
    $newIp = $CwNewIPBox.Text.Trim()
    $printerFilter = $CwPrinterFilterBox.Text.Trim()

    if ([string]::IsNullOrWhiteSpace($oldIp)) {
        [System.Windows.MessageBox]::Show("Old IP is required.", "ConnectWise Fallback", "OK", "Warning") | Out-Null
        return $null
    }
    if ([string]::IsNullOrWhiteSpace($newIp)) {
        [System.Windows.MessageBox]::Show("New IP is required.", "ConnectWise Fallback", "OK", "Warning") | Out-Null
        return $null
    }

    $escapedOldIp = $oldIp.Replace("'", "''")
    $escapedNewIp = $newIp.Replace("'", "''")
    $escapedFilter = $printerFilter.Replace("'", "''")

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('$ErrorActionPreference = ''Stop''')
    $lines.Add('$OldIP = ''' + $escapedOldIp + '''')
    $lines.Add('$NewIP = ''' + $escapedNewIp + '''')
    $lines.Add('$PrinterFilter = ''' + $escapedFilter + '''')
    $lines.Add('$NewPort = $NewIP')
    $lines.Add('Write-Host (''Computer: '' + $env:COMPUTERNAME)')
    $lines.Add('Write-Host (''Creating printer port if missing: '' + $NewPort + '' -> '' + $NewIP)')
    $lines.Add('if (-not (Get-PrinterPort -Name $NewPort -ErrorAction SilentlyContinue)) { Add-PrinterPort -Name $NewPort -PrinterHostAddress $NewIP }')
    $lines.Add('$oldPortNames = @(Get-PrinterPort | Where-Object { $_.PrinterHostAddress -eq $OldIP -or $_.Name -eq $OldIP -or $_.Name -like (''*'' + $OldIP + ''*'') -or $_.Name -eq (''X_'' + ($OldIP -replace ''\.'',''_'')) } | Select-Object -ExpandProperty Name)')
    $lines.Add('if (-not $oldPortNames -or $oldPortNames.Count -eq 0) { Write-Host ''No matching old printer port found.''; exit 0 }')
    $lines.Add('$printers = @(Get-Printer | Where-Object { $oldPortNames -contains $_.PortName })')
    $lines.Add('if ($PrinterFilter) { $printers = @($printers | Where-Object { $_.Name -like (''*'' + $PrinterFilter + ''*'') }) }')
    $lines.Add('if (-not $printers -or $printers.Count -eq 0) { Write-Host ''No printer found using the matching old port.''; exit 0 }')
    $lines.Add('Write-Host ''Printers before update:''')
    $lines.Add('$printers | Select-Object Name,PortName | Format-Table -AutoSize')
    $lines.Add('foreach ($printer in $printers) { Set-Printer -Name $printer.Name -PortName $NewPort; Write-Host (''Updated: '' + $printer.Name + '' from port '' + $printer.PortName + '' to '' + $NewPort) }')
    $lines.Add('Write-Host ''''')
    $lines.Add('Write-Host ''Printers after update:''')
    $lines.Add('Get-Printer | Where-Object { $_.Name -in $printers.Name } | Select-Object Name,PortName | Format-Table -AutoSize')
    $lines.Add('Write-Host ''''')
    $lines.Add('Write-Host ''Old ports were not removed.''')
    return '%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -Command "' + ($lines -join '; ') + '"'
}

function Get-CwRemovePrinterCommand {
    $printerName = $CwPrinterNameExactBox.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($printerName)) {
        [System.Windows.MessageBox]::Show("Printer name exact is required.", "ConnectWise Fallback", "OK", "Warning") | Out-Null
        return $null
    }
    $escaped = $printerName.Replace("'", "''")
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('$ErrorActionPreference = ''Stop''')
    $lines.Add('$PrinterName = ''' + $escaped + '''')
    $lines.Add('$printer = Get-Printer -Name $PrinterName -ErrorAction SilentlyContinue')
    $lines.Add('if (-not $printer) { Write-Host (''Printer not found: '' + $PrinterName); exit 1 }')
    $lines.Add('Write-Host (''Removing printer: '' + $PrinterName)')
    $lines.Add('Remove-Printer -Name $PrinterName')
    $lines.Add('if (Get-Printer -Name $PrinterName -ErrorAction SilentlyContinue) { Write-Host ''ERROR: Printer still exists.''; exit 1 }')
    $lines.Add('Write-Host (''Removed: '' + $PrinterName)')
    $lines.Add('Write-Host ''''')
    $lines.Add('Write-Host ''Remaining printers:''')
    $lines.Add('Get-Printer | Select-Object Name,DriverName,PortName | Format-Table -AutoSize')
    return '%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -Command "' + ($lines -join '; ') + '"'
}

function Get-ConnectWiseListPrintersCommand {
    return (@'
%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -Command "$ErrorActionPreference = 'Stop'; Write-Host ('Computer: ' + $env:COMPUTERNAME); Write-Host ''; Write-Host 'Installed printers and ports:'; $ports = @{}; Get-PrinterPort | ForEach-Object { $ports[$_.Name] = $_ }; Get-Printer | ForEach-Object { $port = $ports[$_.PortName]; [PSCustomObject]@{ PrinterName = $_.Name; PortName = $_.PortName; IPAddress = if ($port -and $port.PrinterHostAddress) { $port.PrinterHostAddress } else { '' }; PortNumber = if ($port -and $port.PortNumber) { $port.PortNumber } else { '' }; PortType = if ($_.PortName -like 'WSD-*') { 'WSD' } elseif ($port -and $port.PrinterHostAddress) { 'TCP/IP' } else { 'Other' }; DriverName = $_.DriverName } } | Format-Table -AutoSize"
'@).Trim()
}

function Get-ConnectWiseDiagnosticCommand {
    $scriptText = @'
$ErrorActionPreference = 'Continue'
Write-Output '=== ESSILORLUXOTTICA REMOTE ACCESS DIAGNOSTIC ==='
hostname
Get-NetConnectionProfile
reg query 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' /v LocalAccountTokenFilterPolicy
Get-LocalUser LocalAdmin,LocalAdminIndus -ErrorAction SilentlyContinue | Select-Object Name,Enabled,Description
Get-LocalGroupMember Administrators | Select-Object Name,ObjectClass
Get-Service LanmanServer,WinRM,Spooler,Winmgmt,RpcSs | Select-Object Name,Status,StartType
Get-SmbShare -Name 'C$','ADMIN$' -ErrorAction SilentlyContinue | Select-Object Name,Path,Description
try { Test-WSMan localhost -ErrorAction Stop | Out-Null; 'WSMan local test: OK' } catch { 'WSMan local test: FAILED - ' + $_.Exception.Message }
Get-NetFirewallRule -DisplayGroup 'File and Printer Sharing','Windows Remote Management','Windows Management Instrumentation' -ErrorAction SilentlyContinue | Select-Object DisplayName,Enabled,Profile,Direction,Action
'@
    return ConvertTo-OneLinePowerShellCommand -ScriptText $scriptText
}

function Get-ConnectWiseRestartSpoolerCommand {
    $scriptText = @'
Write-Output '=== RIVERSIDE PRINT SPOOLER RESTART ==='
Write-Output 'Restarting Print Spooler. Active print jobs may be interrupted.'
Restart-Service -Name Spooler -Force
Stop-Process -Name SystemSettings -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 3
Get-Service -Name Spooler | Select-Object Name,Status
'@
    return ConvertTo-OneLinePowerShellCommand -ScriptText $scriptText
}

function Get-ConnectWiseRepairCommand {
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

function Get-ConnectWiseRemovePrinterCommand {
    param([object]$Printer)

    $printerName = Get-PrinterNameFromInventoryItem -Printer $Printer
    if ([string]::IsNullOrWhiteSpace($printerName)) {
        throw "Select a printer before copying the ConnectWise remove command."
    }

    $escapedPrinterName = Escape-SingleQuotedString -Value $printerName
    $scriptText = @'
$ErrorActionPreference = 'Stop'
Remove-Printer -Name '__PRINTER_NAME__'
Get-Printer | Select-Object Name,DriverName,PortName
'@
    return ConvertTo-OneLinePowerShellCommand -ScriptText ($scriptText.Replace("__PRINTER_NAME__", $escapedPrinterName))
}

function Get-ConnectWiseUpdateIpCommand {
    param(
        [string]$PrinterName,
        [string]$ExpectedPort,
        [string]$NewIp
    )

    if ([string]::IsNullOrWhiteSpace($PrinterName)) { throw "Printer name is required." }
    if ([string]::IsNullOrWhiteSpace($ExpectedPort)) { throw "Expected port name is required." }
    if ([string]::IsNullOrWhiteSpace($NewIp)) { throw "New IP address is required." }

    $escapedPrinterName = Escape-SingleQuotedString -Value $PrinterName
    $escapedPort = Escape-SingleQuotedString -Value $ExpectedPort
    $escapedIp = Escape-SingleQuotedString -Value $NewIp

    $scriptText = @'
$ErrorActionPreference = 'Stop'
Import-Module PrintManagement -ErrorAction Stop
$newIp = '__NEW_IP__'
$printerName = '__PRINTER_NAME__'
$expectedPort = '__EXPECTED_PORT__'
if ($newIp -notmatch '^(25[0-5]|2[0-4]\d|1?\d?\d)(\.(25[0-5]|2[0-4]\d|1?\d?\d)){3}$') { throw "Invalid IPv4 address: $newIp" }
$spooler = Get-Service -Name Spooler -ErrorAction Stop
if ($spooler.Status -ne 'Running') { Start-Service -Name Spooler -ErrorAction Stop }
$printer = Get-Printer -Name $printerName -ErrorAction Stop
if ($printer.PortName -ne $expectedPort) { throw "Printer '$printerName' is no longer using expected port '$expectedPort'. Current port is '$($printer.PortName)'. Refresh inventory and verify before retrying." }
$newPortName = $newIp
$existingPort = Get-PrinterPort -Name $newPortName -ErrorAction SilentlyContinue
if ($existingPort) { if ([string]$existingPort.PrinterHostAddress -ne $newIp) { throw "A printer port named '$newPortName' already exists but points to '$($existingPort.PrinterHostAddress)'." } } else { Add-PrinterPort -Name $newPortName -PrinterHostAddress $newIp -ErrorAction Stop }
Set-Printer -Name $printerName -PortName $newPortName -ErrorAction Stop
$updated = Get-Printer -Name $printerName -ErrorAction Stop
if ($updated.PortName -ne $newPortName) { throw "Verification failed. '$printerName' is still using '$($updated.PortName)'." }
Write-Output "UPDATED"
Write-Output "Printer: $printerName"
Write-Output "Old port: $expectedPort"
Write-Output "New port: $newPortName"
Write-Output "New IP: $newIp"
Get-Printer -Name $printerName | Select-Object Name,DriverName,PortName
'@
    $script = $scriptText.Replace("__NEW_IP__", $escapedIp).Replace("__PRINTER_NAME__", $escapedPrinterName).Replace("__EXPECTED_PORT__", $escapedPort)
    return ConvertTo-OneLinePowerShellCommand -ScriptText $script
}

function Get-ConnectWiseAddPrinterCommand {
    param(
        [string]$PrinterName,
        [string]$PrinterIp,
        [string]$DriverName,
        [string]$PackageFolder,
        [string]$InfPath
    )

    $ePrinterName   = Escape-SingleQuotedString -Value $PrinterName
    $ePrinterIp     = Escape-SingleQuotedString -Value $PrinterIp
    $eDriverName    = Escape-SingleQuotedString -Value $DriverName
    $ePackageFolder = Escape-SingleQuotedString -Value $PackageFolder
    $eInfPath       = Escape-SingleQuotedString -Value $InfPath
    $eZipFileName   = Escape-SingleQuotedString -Value "$PackageFolder.zip"

    $scriptText = @'
$ErrorActionPreference = 'Stop'
$packageFolder = '__PACKAGE_FOLDER__'
$infRelPath = '__INF_PATH__'
$driverName = '__DRIVER_NAME__'
$printerName = '__PRINTER_NAME__'
$printerIp = '__PRINTER_IP__'
$zipFileName = '__ZIP_FILENAME__'
$stagingBase = 'C:\ProgramData\EssilorLuxotticaSupportTools\PrinterManagement\Drivers'
$infFull = Join-Path $stagingBase $infRelPath
if (-not (Test-Path -LiteralPath $infFull)) {
    $zipPath = $null
    $searchedPaths = New-Object System.Collections.Generic.List[string]
    $profileSubfolders = @('Documents\ScreenConnect\Files','Downloads','Desktop','Documents')
    $profiles = @(Get-ChildItem 'C:\Users' -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -notin @('Public','Default','Default User','All Users') })
    foreach ($profile in $profiles) {
        foreach ($sub in $profileSubfolders) {
            $candidate = Join-Path (Join-Path $profile.FullName $sub) $zipFileName
            [void]$searchedPaths.Add($candidate)
            if ((-not $zipPath) -and (Test-Path -LiteralPath $candidate)) { $zipPath = $candidate }
        }
    }
    if (-not $zipPath) {
        throw ('Driver ZIP not found. File required: ' + $zipFileName + '. Send the ZIP to the endpoint via ScreenConnect Files. Expected path is usually C:\Users\<user>\Documents\ScreenConnect\Files\' + $zipFileName + '. Searched: ' + (($searchedPaths | Select-Object -First 20) -join ' | '))
    }
    Write-Output ('ZIP found: ' + $zipPath)
    $stagingPath = Join-Path $stagingBase $packageFolder
    if (Test-Path -LiteralPath $stagingPath) { Remove-Item -LiteralPath $stagingPath -Recurse -Force -ErrorAction SilentlyContinue }
    Expand-Archive -LiteralPath $zipPath -DestinationPath $stagingBase -Force
    Write-Output 'Extraction complete.'
}
if (-not (Test-Path -LiteralPath $infFull)) { throw ('INF not found after extraction: ' + $infFull) }
Write-Output ('INF verified: ' + $infFull)
$svc = Get-Service Spooler -ErrorAction Stop
if ($svc.Status -ne 'Running') { Start-Service Spooler -ErrorAction Stop; Write-Output 'Spooler started.' }
$pnpExe = Join-Path $env:windir 'System32\pnputil.exe'
Write-Output 'Running pnputil...'
$pnpOut = & $pnpExe /add-driver $infFull /install
$pnpOut | ForEach-Object { Write-Output ([string]$_) }
if (-not (Get-PrinterDriver -Name $driverName -ErrorAction SilentlyContinue)) { Add-PrinterDriver -Name $driverName -ErrorAction Stop; Write-Output ('Driver installed: ' + $driverName) }
if (-not (Get-PrinterPort -Name $printerIp -ErrorAction SilentlyContinue)) { Add-PrinterPort -Name $printerIp -PrinterHostAddress $printerIp -ErrorAction Stop; Write-Output ('Port created: ' + $printerIp) }
if (-not (Get-Printer -Name $printerName -ErrorAction SilentlyContinue)) { Add-Printer -Name $printerName -DriverName $driverName -PortName $printerIp -ErrorAction Stop; Write-Output ('Printer added: ' + $printerName) }
$r = Get-Printer -Name $printerName -ErrorAction SilentlyContinue
Write-Output '=== RESULT ==='
Write-Output ('Printer : ' + $r.Name)
Write-Output ('Driver  : ' + $r.DriverName)
Write-Output ('Port    : ' + $r.PortName)
Write-Output 'COMPLETED'
'@

    $script = $scriptText
    $script = $script.Replace('__PACKAGE_FOLDER__', $ePackageFolder)
    $script = $script.Replace('__INF_PATH__',       $eInfPath)
    $script = $script.Replace('__DRIVER_NAME__',    $eDriverName)
    $script = $script.Replace('__PRINTER_NAME__',   $ePrinterName)
    $script = $script.Replace('__PRINTER_IP__',     $ePrinterIp)
    $script = $script.Replace('__ZIP_FILENAME__',   $eZipFileName)

    return ConvertTo-OneLinePowerShellCommand -ScriptText $script
}

function Get-CwDriverZipPath {
    param([string]$PackageFolder)
    if ([string]::IsNullOrWhiteSpace($PackageFolder)) { return $null }
    return (Join-Path $DriverZipRoot ("{0}.zip" -f $PackageFolder))
}

function Get-CwDriverZipInfo {
    param([string]$PackageFolder)
    $zipPath = Get-CwDriverZipPath -PackageFolder $PackageFolder
    if ([string]::IsNullOrWhiteSpace($zipPath) -or -not (Test-Path -LiteralPath $zipPath)) {
        return [pscustomobject]@{
            Exists = $false
            ZipPath = $zipPath
            SizeMB = $null
        }
    }
    $item = Get-Item -LiteralPath $zipPath -ErrorAction Stop
    return [pscustomobject]@{
        Exists = $true
        ZipPath = $zipPath
        SizeMB = [math]::Round($item.Length / 1MB, 1)
    }
}

function Get-DriverPackageSignature {
    param([Parameter(Mandatory)][string]$PackagePath)

    $entries = Get-ChildItem -LiteralPath $PackagePath -File -Recurse -ErrorAction Stop |
        Sort-Object FullName |
        ForEach-Object {
            $relativePath = $_.FullName.Substring($PackagePath.Length).TrimStart('\\')
            "{0}|{1}|{2}" -f $relativePath, $_.Length, $_.LastWriteTimeUtc.Ticks
        }
    $inputBytes = [System.Text.Encoding]::UTF8.GetBytes(($entries -join "`n"))
    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([System.BitConverter]::ToString($sha256.ComputeHash($inputBytes))).Replace('-', '')
    }
    finally {
        $sha256.Dispose()
    }
}

function Get-InfPackageMissingSourceFiles {
    param(
        [Parameter(Mandatory)][string]$InfFile,
        [Parameter(Mandatory)][string]$PackagePath
    )

    $lines = Get-Content -LiteralPath $InfFile -ErrorAction Stop

    $availableFiles = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    Get-ChildItem -LiteralPath $PackagePath -File -Recurse -ErrorAction SilentlyContinue | ForEach-Object {
        [void]$availableFiles.Add($_.Name)
    }

    Get-ChildItem -LiteralPath $PackagePath -File -Filter '*.cab' -Recurse -ErrorAction SilentlyContinue | ForEach-Object {
        $cabPath = $_.FullName
        try {
            $cabListing = & expand.exe -D $cabPath 2>$null
            foreach ($cabLine in $cabListing) {
                if ($cabLine -match ':\s*([^\\/:]+)$') {
                    [void]$availableFiles.Add($matches[1].Trim())
                }
            }
        }
        catch {
            Write-Log ("Unable to inspect CAB contents during driver validation: {0}. Error: {1}" -f $cabPath, $_.Exception.Message) "WARNING"
        }
    }

    $requiredFiles = New-Object System.Collections.Generic.List[string]
    $supportedSourceSections = @('SourceDisksFiles', 'SourceDisksFiles.amd64', 'SourceDisksFiles.ntamd64')
    $inSourceDisksFilesSection = $false
    foreach ($lineText in $lines) {
        $line = $lineText.Trim()
        if ($line -match '^\s*\[(.+)\]\s*$') {
            $inSourceDisksFilesSection = ($matches[1] -in $supportedSourceSections)
            continue
        }
        if ($inSourceDisksFilesSection) {
            if (-not $line -or $line.StartsWith(';') -or $line -notmatch '^([^=;]+)=') { continue }
            [void]$requiredFiles.Add($matches[1].Trim())
        }
        elseif ($line -match '^CopyINF\s*=\s*(.+)$') {
            $copyInfText = ($matches[1] -replace ';.*$', '').Trim()
            foreach ($copyInf in ($copyInfText -split '[,\s]+')) {
                if (-not [string]::IsNullOrWhiteSpace($copyInf)) {
                    [void]$requiredFiles.Add($copyInf.Trim())
                }
            }
        }
    }

    $missing = New-Object System.Collections.Generic.List[string]
    foreach ($fileName in ($requiredFiles | Sort-Object -Unique)) {
        if ([string]::IsNullOrWhiteSpace($fileName)) { continue }
        $leafFileName = [System.IO.Path]::GetFileName($fileName)
        if ([string]::IsNullOrWhiteSpace($leafFileName)) { $leafFileName = $fileName }

        # Vendor packages may use Microsoft's compressed setup-file naming:
        # .dll -> .dl_, .gpd -> .gp_, .ini -> .in_, .xml -> .xm_, etc.
        $compressedFileName = $null
        $extension = [System.IO.Path]::GetExtension($leafFileName)
        if (-not [string]::IsNullOrEmpty($extension) -and $extension.Length -gt 1) {
            $compressedExtension = $extension.Substring(0, $extension.Length - 1) + '_'
            $compressedFileName = [System.IO.Path]::GetFileNameWithoutExtension($leafFileName) + $compressedExtension
        }

        if (-not $availableFiles.Contains($fileName) -and
            ([string]::IsNullOrWhiteSpace($leafFileName) -or -not $availableFiles.Contains($leafFileName)) -and
            ([string]::IsNullOrWhiteSpace($compressedFileName) -or -not $availableFiles.Contains($compressedFileName))) {
            [void]$missing.Add($fileName)
        }
    }
    return @($missing | Sort-Object -Unique)
}

function Test-PnPUtilDriverPackageSuccess {
    param(
        [int]$ExitCode,
        [string]$StdOut,
        [string]$StdErr
    )

    if ($ExitCode -eq 0) { return $true }

    $combined = (@($StdOut, $StdErr) -join "`n")
    return ($combined -match 'Driver package added successfully' -or
            $combined -match 'Published Name:' -or
            $combined -match 'Driver package is up-to-date')
}

function Update-CwAddPrinterPreview {
    if (-not $CwAddPrinterPreviewBorder -or -not $CwAddPrinterPreviewText) { return }
    if (-not $global:CwSelectedCatalogRow -or -not $global:CwSelectedDriverEntry) {
        $CwAddPrinterPreviewBorder.Visibility = "Collapsed"
        if ($CwCreateZipButton)             { $CwCreateZipButton.IsEnabled = $false }
        if ($CwCopyAddPrinterCommandButton) { $CwCopyAddPrinterCommandButton.IsEnabled = $false }
        return
    }

    $row = $global:CwSelectedCatalogRow
    $drv = $global:CwSelectedDriverEntry
    $packageFolder = [string]$drv.PackageFolder
    $infPath       = [string]$drv.InfPath

    $zipInfo = Get-CwDriverZipInfo -PackageFolder $packageFolder
    $zipStatus = if ($zipInfo.Exists) { "{0} ({1} MB)" -f $zipInfo.ZipPath, $zipInfo.SizeMB } else { 'Not cached yet. Click DOWNLOAD / COPY ZIP.' }

    $reviewEntry = Get-SupportToolsReviewCatalogEntry -Entries $global:DriverReviewEntries -Brand ([string]$row.BRAND) -Model ([string]$row.MODEL)
    $approval    = if ($reviewEntry) { [string]$reviewEntry.Approval } else { "Not found" }

    $lines = @(
        ("Printer   : {0}" -f [string]$row.PRINTER),
        ("Location  : {0}" -f [string]$row.LOCATION),
        ("IP        : {0}" -f [string]$row.IP),
        ("Brand     : {0}" -f [string]$row.BRAND),
        ("Model     : {0}" -f [string]$row.MODEL),
        ("Driver    : {0}" -f [string]$drv.DriverName),
        ("Package   : {0}" -f $packageFolder),
        ("INF       : {0}" -f $infPath),
        ("Approval  : {0}" -f $approval),
        ("ZIP file  : {0}" -f "$packageFolder.zip"),
        ("ZIP path  : {0}" -f $zipStatus)
    )
    $CwAddPrinterPreviewText.Text = $lines -join "`n"
    $CwAddPrinterPreviewBorder.Visibility = "Visible"

    if ($CwCreateZipButton)             { $CwCreateZipButton.IsEnabled = $true }
    if ($CwCopyAddPrinterCommandButton) { $CwCopyAddPrinterCommandButton.IsEnabled = $true }
}

function ConvertTo-ObjectCollection {
    param(
        [AllowNull()]
        $Items
    )

    $collection = New-Object 'System.Collections.ObjectModel.ObservableCollection[object]'
    foreach ($item in @($Items)) {
        if ($null -ne $item) {
            [void]$collection.Add($item)
        }
    }

    # PowerShell enumerates collections returned from functions.
    # The unary comma preserves the ObservableCollection as one object,
    # which prevents WPF DataGrid ItemsSource errors when there is exactly one item.
    return ,$collection
}

function Set-DataGridItemsSource {
    param(
        [Parameter(Mandatory = $true)]
        $Grid,

        [AllowNull()]
        $Items
    )

    $Grid.ItemsSource = $null
    $collection = ConvertTo-ObjectCollection -Items @($Items)
    $Grid.ItemsSource = $collection
}

function Set-Busy {
    param([bool]$Busy, [switch]$AllowClose)
    $global:IsBusy = $Busy
    foreach ($control in @($ExportLogsButton,$ExportHistoryButton,$RefreshHistoryButton)) { if($control){$control.IsEnabled=-not $Busy} }
    $ComputerNameBox.IsEnabled = -not $Busy
    $ConnectGraphButton.IsEnabled = -not $Busy
    $ClearSessionsButton.IsEnabled = -not $Busy
    $DisconnectGraphButton.IsEnabled = -not $Busy
    $SearchDeviceButton.IsEnabled = -not $Busy
    $TestAccessButton.IsEnabled = (-not $Busy -and [bool]$global:CurrentDevice)
    $LoadInventoryButton.IsEnabled = (-not $Busy -and [bool]$global:CurrentDevice)
    if ($RestartSpoolerButton) { $RestartSpoolerButton.IsEnabled = (-not $Busy -and [bool]$global:CurrentDevice -and -not $global:CurrentDevice.IsLocal -and -not [string]::IsNullOrWhiteSpace([string]$global:LastInventoryMethod)) }
    if ($CopyTrustedHostsButton) { $CopyTrustedHostsButton.IsEnabled = (-not $Busy -and [bool]$global:CurrentDevice -and -not $global:CurrentDevice.IsLocal) }
    if ($CopyConnectWiseDiagButton) { $CopyConnectWiseDiagButton.IsEnabled = -not $Busy }
    if ($CopyConnectWiseRepairButton) { $CopyConnectWiseRepairButton.IsEnabled = (-not $Busy -and [bool]$global:CurrentDevice -and -not $global:CurrentDevice.IsLocal) }
    if ($CopyCwListPrintersButton) { $CopyCwListPrintersButton.IsEnabled = (-not $Busy -and [bool]$global:CurrentDevice -and -not $global:CurrentDevice.IsLocal) }
    if ($CopyCwRemovePrinterButton) { $CopyCwRemovePrinterButton.IsEnabled = (-not $Busy -and [bool]$global:CurrentDevice -and -not $global:CurrentDevice.IsLocal -and [bool]$InventoryGrid.SelectedItem) }
    if ($CopyCwUpdateIpButton) { $CopyCwUpdateIpButton.IsEnabled = (-not $Busy -and [bool]$global:CurrentDevice -and -not $global:CurrentDevice.IsLocal -and (Test-PrinterRowIsTcpIp -Row $InventoryGrid.SelectedItem)) }
    if ($RefreshInventoryButton) {
        $RefreshInventoryButton.IsEnabled = (-not $Busy -and [bool]$global:CurrentDevice)
    }
    Update-ActionButtons
    $ExitButton.IsEnabled = (-not $Busy -or $AllowClose)
    $window.Cursor = if ($Busy) { [System.Windows.Input.Cursors]::Wait } else { [System.Windows.Input.Cursors]::Arrow }
    [System.Windows.Forms.Application]::DoEvents()
}

function Import-DataFiles {
    Write-Log "Using ScriptRoot: $ScriptRoot"
    Write-Log "Using DataDir: $DataDir"
    Write-Log "Using DriverRoot: $DriverRoot"

    $data = Import-SupportToolsPrinterData `
        -DataDirectory $DataDir `
        -PrinterCatalogPath $PrinterCatalogPath `
        -DriverCatalogDraftPath $DriverCatalogDraftPath `
        -DriverCatalogReviewPath $DriverCatalogReviewPath
    $global:PrinterCatalog = Sort-SupportToolsPrinterCatalog -Rows $data.PrinterRows
    $global:DriverDraftEntries = @($data.DriverDraftEntries)
    $global:DriverReviewEntries = @($data.DriverReviewEntries)

    $approved = @($global:DriverReviewEntries | Where-Object { $_.Approval -eq "Approved" }).Count
    $testRequired = @($global:DriverReviewEntries | Where-Object { $_.Approval -eq "TestRequired" }).Count
    $missing = @($global:DriverReviewEntries | Where-Object { $_.Approval -eq "Missing" }).Count
    $readyYes = @($global:DriverReviewEntries | Where-Object { $_.InstallReady -eq "Yes" }).Count
    $readyNo = @($global:DriverReviewEntries | Where-Object { $_.InstallReady -ne "Yes" }).Count

    $activePrinterCount = @($global:PrinterCatalog | Where-Object { $_.STATUS -in @("Working", "Off") }).Count
    $SummaryPrintersText.Text = [string]$activePrinterCount
    $SummaryModelsText.Text = [string]$global:DriverDraftEntries.Count
    $SummaryApprovedText.Text = [string]$approved
    $SummaryTestRequiredText.Text = [string]$testRequired
    $SummaryMissingText.Text = [string]$missing
    $SummaryReadyYesText.Text = [string]$readyYes
    $SummaryReadyNoText.Text = [string]$readyNo

    $FilterStatusCombo.Items.Clear()
    @("All", "Working", "Off", "Recycled") | ForEach-Object { [void]$FilterStatusCombo.Items.Add($_) }
    $FilterStatusCombo.SelectedIndex = 1

    Update-CatalogGrid
    Write-Log ("Catalog loaded. Printers: {0}; driver models: {1}." -f $global:PrinterCatalog.Count, $global:DriverDraftEntries.Count) "OK"
}

function Test-TextFilter {
    param([string]$Value, [string]$Filter)
    if ([string]::IsNullOrWhiteSpace($Filter)) { return $true }
    return ([string]$Value).IndexOf($Filter, [StringComparison]::OrdinalIgnoreCase) -ge 0
}

function Update-CatalogGrid {
    $printerFilter = $FilterPrinterBox.Text.Trim()
    $locationFilter = $FilterLocationBox.Text.Trim()
    $brandFilter = $FilterBrandBox.Text.Trim()
    $modelFilter = $FilterModelBox.Text.Trim()
    $statusFilter = [string]$FilterStatusCombo.SelectedItem

    $rows = @($global:PrinterCatalog | Where-Object {
        (Test-TextFilter $_.PRINTER $printerFilter) -and
        (Test-TextFilter $_.LOCATION $locationFilter) -and
        (Test-TextFilter $_.BRAND $brandFilter) -and
        (Test-TextFilter $_.MODEL $modelFilter) -and
        (($statusFilter -eq "All") -or ([string]$_.STATUS -eq $statusFilter))
    })

    $CatalogGrid.ItemsSource = $null
    Set-DataGridItemsSource -Grid $CatalogGrid -Items $rows
    $CatalogCountText.Text = "{0} displayed" -f $rows.Count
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
    Write-Log 'Microsoft Graph session: starting sign-in or cached-session check.' 'INFO'
    Import-RequiredGraphModules
    $script:PrinterGraphSignInActive = $true
    try { $context = Invoke-PrinterGraphSignIn -Owner $window -Scopes @("Device.Read.All", "DeviceManagementManagedDevices.Read.All") -GraphModulePath (Join-Path $ToolRoot 'Core\SupportTools.Graph.psm1') }
    finally { $script:PrinterGraphSignInActive = $false }
    $global:GraphConnected = $true
    $global:GraphUser = if ($context.Account) { $context.Account } else { "Connected" }
    Write-Log 'Microsoft Graph session: sign-in/cache check completed.' 'OK'
    Update-SessionLabels
}

function Ensure-GraphScopes {
    param([string[]]$Scopes)
    $script:PrinterGraphSignInActive = $true
    try { Invoke-PrinterGraphSignIn -Owner $window -Scopes $Scopes -GraphModulePath (Join-Path $ToolRoot 'Core\SupportTools.Graph.psm1') | Out-Null }
    finally { $script:PrinterGraphSignInActive = $false }
}

function Disconnect-PrinterGraphSession {
    Import-RequiredGraphModules
    if (-not (Get-SupportToolsGraphContext)) {
        return [pscustomobject]@{ State = 'NoActiveSession' }
    }
    try { Disconnect-SupportToolsGraphSession }
    catch {
        # A concurrent disconnect can remove the context after the preflight check.
        # Do not suppress cache/file failures just because they also clear the context.
        if ($_.Exception -is [System.ArgumentException] -and
            $_.Exception.Message -eq 'No application to sign out from.' -and
            $_.FullyQualifiedErrorId -match '^Microsoft\.Graph\.PowerShell\.Authentication\.Cmdlets\.DisconnectMgGraph(,|$)' -and
            -not (Get-SupportToolsGraphContext)) {
            return [pscustomobject]@{ State = 'NoActiveSession' }
        }
        throw
    }
    if (Get-SupportToolsGraphContext) {
        throw 'Microsoft Graph still has an active session after logout. Sign-out was not confirmed.'
    }
    return [pscustomobject]@{ State = 'SignedOut' }
}

function Get-AdminCredential {
    param([Parameter(Mandatory)][ValidateSet("AD2", "AD3")][string]$Type)
    if ($Type -eq "AD2") {
        if (-not $global:CredsAD2) { $global:CredsAD2 = Read-SupportToolsCredential -Message "Enter AD2 credentials" }
        Update-SessionLabels
        return $global:CredsAD2
    }
    if (-not $global:CredsAD3) { $global:CredsAD3 = Read-SupportToolsCredential -Message "Enter AD3 credentials" }
    Update-SessionLabels
    return $global:CredsAD3
}

function Update-SessionLabels {
    # This first version keeps session information in logs and device details.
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
    catch { }
    return $rawText
}

function Get-LocalAdminAccountName {
    param([object]$Device)
    if ($Device -and -not $Device.IsIntuneOnly -and $Device.Tier -eq "T3") { return "LocalAdminIndus" }
    return "LocalAdmin"
}

function Convert-PasswordToCredential {
    param(
        [string]$ComputerName,
        [System.Security.SecureString]$Password,
        [string]$AccountName
    )
    return [pscredential]::new(("{0}\{1}" -f $ComputerName.ToUpper(), $AccountName), $Password)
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
    try { [System.Net.Dns]::GetHostEntry($ComputerName) | Out-Null; $dnsOk = $true } catch { }
    try { $pingOk = Test-Connection -ComputerName $ComputerName -Count 1 -Quiet -ErrorAction SilentlyContinue } catch { }
    try { Test-WSMan -ComputerName $ComputerName -ErrorAction Stop | Out-Null; $winRmOk = $true } catch { }
    return [pscustomobject]@{ Dns = $dnsOk; Ping = $pingOk; WinRM = $winRmOk }
}

function Test-IsLocalTarget {
    param([string]$ComputerName)
    if ([string]::IsNullOrWhiteSpace($ComputerName)) { return $false }
    $target = $ComputerName.Trim()
    $localNames = @(
        $env:COMPUTERNAME,
        "$env:COMPUTERNAME.$env:USERDNSDOMAIN",
        "localhost",
        "."
    ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }

    foreach ($name in $localNames) {
        if ($target.Equals($name, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }

    try {
        $targetEntry = [System.Net.Dns]::GetHostEntry($target)
        $localEntry = [System.Net.Dns]::GetHostEntry($env:COMPUTERNAME)
        if ($targetEntry.HostName.Equals($localEntry.HostName, [StringComparison]::OrdinalIgnoreCase)) { return $true }
        foreach ($alias in $targetEntry.Aliases) {
            if ($alias.Equals($localEntry.HostName, [StringComparison]::OrdinalIgnoreCase)) { return $true }
        }
    }
    catch { }

    return $false
}

function Search-ActiveDirectoryDevice {
    param([string]$ComputerName, [pscredential]$ReadCredential, [bool]$AllowPrompt = $true)
    Import-RequiredADModule
    try {
        $query = @{ Server=$ADServer; Identity=$ComputerName; Properties=@('ExtensionAttribute14','DistinguishedName','Enabled') }
        if ($ReadCredential) { $query.Credential = $ReadCredential }
        $adObj = Invoke-RiversideADRead -Command Get-ADComputer -Parameters $query -AllowPrompt $AllowPrompt
    }
    catch {
        if ($_.FullyQualifiedErrorId -match 'ADIdentityNotFoundException') { return $null }
        throw
    }

    $tier = if ($adObj.DistinguishedName -like "*OU=T3,*") { "T3" } else { "T2" }
    return [pscustomobject]@{
        Name = $adObj.Name
        Source = "Active Directory ELCORP"
        Tier = $tier
        DeviceType = (Get-DeviceTypeFromAdComputer -AdComputer $adObj)
        Location = $adObj.DistinguishedName
        Enabled = $adObj.Enabled
        IsIntuneOnly = $false
        IsLocal = (Test-IsLocalTarget -ComputerName $ComputerName)
        Reachability = (Test-NetworkReachability -ComputerName $ComputerName)
        GraphDeviceId = $null
        GraphObjectId = $null
        GroupNames = @()
    }
}

function Get-GraphDeviceByName {
    param([string]$ComputerName)
    $safeName = $ComputerName.Replace("'", "''")
    $properties = @("id", "deviceId", "displayName", "accountEnabled", "operatingSystem", "operatingSystemVersion", "trustType", "isCompliant", "isManaged", "managementType", "approximateLastSignInDateTime")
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
        Write-Log ("Could not access Intune managed device details: {0}" -f $_.Exception.Message) "WARNING"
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
            Write-Log ("Could not read Intune managed device details: {0}" -f $_.Exception.Message) "WARNING"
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
            elseif ($group.DisplayName) { $names += [string]$group.DisplayName }
        }
    }
    catch { Write-Log ("Could not read Entra group membership: {0}" -f $_.Exception.Message) "WARNING" }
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


function Search-EntraDevice {
    param([string]$ComputerName, [switch]$UseExistingSession)
    if (-not $UseExistingSession) { Connect-GraphSession }
    Write-Log 'Entra lookup: reading the device with the existing Graph session.' 'INFO'
    $device = Get-GraphDeviceByName -ComputerName $ComputerName
    Write-Log 'Entra lookup: device query completed.' 'INFO'
    if (-not $device) { return $null }
    Write-Log 'Entra lookup: reading device group membership.' 'INFO'
    $groupNames = Get-GraphDeviceGroupNames -ObjectId $device.Id
    Write-Log 'Entra lookup: group membership query completed.' 'INFO'
    $deviceType = Get-DeviceTypeFromGroupNames -GroupNames $groupNames
    Write-Log 'Intune lookup: reading managed-device details with the existing Graph session.' 'INFO'
    $managedDevice = Get-IntuneManagedDevice -ComputerName $ComputerName -AzureAdDeviceId $device.DeviceId
    Write-Log 'Intune lookup: managed-device query completed.' 'INFO'
    $intuneDeviceType = Get-DeviceTypeFromIntuneManagedDevice -ManagedDevice $managedDevice
    if ($deviceType -eq "Unknown" -and $intuneDeviceType -ne "Unknown") {
        $deviceType = $intuneDeviceType
    }

    $locationParts = @("Device ID: $($device.DeviceId)", "Object ID: $($device.Id)")
    if ($managedDevice) {
        $locationParts += "Intune Managed Device ID: $($managedDevice.id)"
        $locationParts += "Intune Device Name: $($managedDevice.deviceName)"
        $locationParts += "Intune Category: $($managedDevice.deviceCategoryDisplayName)"
        $locationParts += "Manufacturer: $($managedDevice.manufacturer)"
        $locationParts += "Model: $($managedDevice.model)"
        $locationParts += "Serial Number: $($managedDevice.serialNumber)"
    }

    return [pscustomobject]@{
        Name = $device.DisplayName
        Source = "Intune / Entra"
        Tier = "Intune"
        DeviceType = $deviceType
        Location = ($locationParts -join "; ")
        Enabled = $device.AccountEnabled
        IsIntuneOnly = $true
        IsLocal = (Test-IsLocalTarget -ComputerName $ComputerName)
        Reachability = (Test-NetworkReachability -ComputerName $ComputerName)
        GraphDeviceId = $device.DeviceId
        GraphObjectId = $device.Id
        EntraLapsUrl = New-EntraLapsPortalUrl -ObjectId $device.Id
        GroupNames = $groupNames
        IntuneManagedDevice = $managedDevice
    }
}

function Show-Device {
    param([object]$Device)
    $global:CurrentDevice = $Device
    $global:CurrentLocalCredential = $null
    $global:RemoteInventory = @()
    $global:RemoteWriteActionsAvailable = ($Device.IsLocal -and $global:IsRunningAsAdmin)
    $global:LastInventoryMethod = ""
    $InventoryGrid.ItemsSource = $null

    $accountName = Get-LocalAdminAccountName -Device $Device
    $DeviceNameText.Text = $Device.Name
    $DeviceSourceText.Text = if ($Device.Tier -and $Device.Tier -ne "Intune") { "$($Device.Source) ($($Device.Tier))" } else { $Device.Source }
    $DeviceTypeText.Text = $Device.DeviceType
    $DeviceAdminText.Text = "{0}\{1}" -f $Device.Name.ToUpper(), $accountName
    $dnsStatus = if ($Device.Reachability.Dns) { "OK" } else { "Fail" }
    $pingStatus = if ($Device.Reachability.Ping) { "OK" } else { "Blocked/Fail" }
    $winRmStatus = if ($Device.Reachability.WinRM) { "OK" } else { "Blocked/Fail" }
    $DeviceReachabilityText.Text = "DNS: {0}`nPing: {1}`nWinRM: {2}" -f $dnsStatus, $pingStatus, $winRmStatus
    $localMode = if ($Device.IsLocal) { "Yes" } else { "No" }
    $adminMode = if ($global:IsRunningAsAdmin) { "Yes" } else { "No" }
    $RemoteAccessText.Text = "Running as admin: {0} | Local Mode: {1} | Target: {2} | WinRM service: {3}" -f $adminMode, $localMode, $Device.Name, $winRmStatus
    $InventoryMethodText.Text = "No inventory loaded yet."
    $InventoryCountText.Text = ""
    $TestAccessButton.IsEnabled = $true
    $LoadInventoryButton.IsEnabled = $true
    if ($RestartSpoolerButton) { $RestartSpoolerButton.IsEnabled = $false }
    if ($CopyTrustedHostsButton) { $CopyTrustedHostsButton.IsEnabled = -not $Device.IsLocal }
    if ($CopyConnectWiseRepairButton) { $CopyConnectWiseRepairButton.IsEnabled = -not $Device.IsLocal }
    Update-ActionButtons
    Write-Log ("Device found: {0}; Source: {1}; Local admin: {2}; Running as admin: {3}; Local Mode: {4}; WinRM service: {5}" -f $Device.Name, $DeviceSourceText.Text, $DeviceAdminText.Text, $adminMode, $localMode, $winRmStatus) "OK"
}

function Get-AdLapsLocalAdminCredential {
    param([object]$Device)
    Import-RequiredADModule
    $credType = if ($Device.Tier -eq "T3") { "AD3" } else { "AD2" }
    $adCred = Get-AdminCredential -Type $credType
    if (-not $adCred) { throw "AD credential was not provided." }
    Write-Log ("Retrieving AD LAPS password using {0}." -f $credType)

    $lapsComputer = Get-ADComputer -Server $ADServer -Identity $Device.Location -Properties msLAPS-Password -Credential $adCred -ErrorAction Stop
    $password = Get-PasswordFromMsLapsAttribute -RawValue $lapsComputer.'msLAPS-Password'
    if ([string]::IsNullOrWhiteSpace($password)) { throw "AD LAPS password is empty or unreadable for $($Device.Name)." }

    $securePassword = ConvertTo-SecureString $password -AsPlainText -Force
    return Convert-PasswordToCredential -ComputerName $Device.Name -Password $securePassword -AccountName (Get-LocalAdminAccountName -Device $Device)
}

function Show-ManualLocalAdminCredentialDialog {
    param(
        [Parameter(Mandatory = $true)]
        [object]$Device,

        [Parameter(Mandatory = $true)]
        [string]$Username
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

    if ($window) {
        $dialog.Owner = $window
    }

    $outer = New-Object System.Windows.Controls.Grid
    $outer.Margin = New-Object System.Windows.Thickness(16)
    $dialog.Content = $outer

    $outer.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "Auto" }))
    $outer.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "Auto" }))
    $outer.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "Auto" }))
    $outer.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "Auto" }))
    $outer.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "Auto" }))
    $outer.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "*" }))
    $outer.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = "Auto" }))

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
    }
    else {
        $hint.Text = "No Entra LAPS URL is available for this device."
        $hint.Foreground = "#B00020"
    }
    $hint.TextWrapping = "Wrap"
    $hint.FontSize = 11
    $hint.Foreground = if ($lapsButton.IsEnabled) { "#5A6673" } else { "#B00020" }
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

    $state = @{
        Credential = $null
    }

    $lapsButton.Add_Click({
        try {
            $selectedBrowser = [string]$browserDropdown.SelectedItem
            $global:EntraLapsBrowserChoice = $selectedBrowser
            Set-Content -Path $global:EntraLapsBrowserChoicePath -Value $selectedBrowser -Encoding UTF8 -ErrorAction SilentlyContinue
            Open-EntraLapsPortal -Url $Device.EntraLapsUrl -BrowserName $selectedBrowser
            Write-Log ("Opened Entra LAPS page for {0}." -f $Device.Name) "OK"
        }
        catch {
            Write-Log ("Could not open Entra LAPS page: {0}" -f $_.Exception.Message) "ERROR"
            [System.Windows.MessageBox]::Show(
                $_.Exception.Message,
                "Open Entra LAPS",
                "OK",
                "Error"
            ) | Out-Null
        }
    })

    $okAction = {
        if ($passwordBox.SecurePassword.Length -eq 0) {
            [System.Windows.MessageBox]::Show(
                "Enter the LocalAdmin LAPS password before continuing.",
                "Password required",
                "OK",
                "Warning"
            ) | Out-Null
            return
        }

        $state.Credential = New-Object System.Management.Automation.PSCredential($Username, $passwordBox.SecurePassword)
        $dialog.DialogResult = $true
        $dialog.Close()
    }

    $okButton.Add_Click($okAction)

    $passwordBox.Add_KeyDown({
        if ($_.Key -eq "Enter" -or $_.Key -eq "Return") {
            & $okAction
        }
    })

    $cancelButton.Add_Click({
        $dialog.DialogResult = $false
        $dialog.Close()
    })

    $dialog.Add_ContentRendered({
        $passwordBox.Focus() | Out-Null
    })

    $result = $dialog.ShowDialog()

    if ($result -eq $true -and $state.Credential) {
        return $state.Credential
    }

    throw "Local admin credential was not provided."
}

function Get-ManualLocalAdminCredential {
    param([object]$Device)

    $accountName = Get-LocalAdminAccountName -Device $Device
    $username = "{0}\{1}" -f $Device.Name.ToUpper(), $accountName

    return Show-ManualLocalAdminCredentialDialog -Device $Device -Username $username
}

function Get-CurrentDeviceCredential {
    if (-not $global:CurrentDevice) { throw "Search for a device first." }
    if ($global:CurrentDevice.IsLocal) { return $null }
    if ($global:CurrentLocalCredential) { return $global:CurrentLocalCredential }
    if ($global:CurrentDevice.IsIntuneOnly) {
        Write-Log "Intune / Entra device: requesting LocalAdmin LAPS password manually."
        $global:CurrentLocalCredential = Get-ManualLocalAdminCredential -Device $global:CurrentDevice
    }
    else {
        $global:CurrentLocalCredential = Get-AdLapsLocalAdminCredential -Device $global:CurrentDevice
    }
    return $global:CurrentLocalCredential
}

function Show-PrinterDiagnosticMessage {
    param([string]$Message, [string]$Title, [string]$Buttons = 'OK', [string]$Icon = 'Information')
    $owner=if($script:PrinterOutputConfigurationContext -and $script:PrinterOutputConfigurationContext.Dialog){$script:PrinterOutputConfigurationContext.Dialog}elseif($script:PrinterUserView -and -not $script:PrinterUserView.Closed){$script:PrinterUserView.Window}elseif($script:PrinterQueueView -and -not $script:PrinterQueueView.Closed){$script:PrinterQueueView.Window}else{$window}
    return [System.Windows.MessageBox]::Show($owner, $Message, $Title, $Buttons, $Icon)
}

function Test-PrinterDiagnosticInput {
    param($Context)
    if (-not (Test-PrinterInventoryTarget -Context $Context)) { return $false }
    if ($Context.Action -eq 'RestartSpooler') { return $true }
    if (-not [object]::ReferenceEquals($InventoryGrid.SelectedItem, $Context.OriginalRow)) { return $false }
    foreach ($name in @('PrinterName', 'PortName', 'PortIPAddress')) {
        if ((Get-ObjectValue $Context.OriginalRow $name) -cne (Get-ObjectValue $Context.Row $name)) { return $false }
    }
    return $true
}

function Invoke-PrinterDiagnosticWorker {
    param($Request, $Progress)
    $ErrorActionPreference = 'Stop'
    try {
        Import-Module $Request.InventoryModule -Force -ErrorAction Stop
        Import-Module $Request.DiagnosticModule -Force -ErrorAction Stop
        $message = if ($Request.Action -eq 'RestartSpooler') { 'Restarting the remote Print Spooler and verifying its final state.' } else { 'Reading printer metadata and testing its configured TCP port from the target computer.' }
        $Progress.Enqueue([pscustomobject]@{ Message = $message; Level = 'INFO' })
        if ($Request.Action -eq 'RestartSpooler') {
            return Invoke-PrinterSpoolerRestart -Device $Request.Device -Credential $Request.Credential
        }
        return Invoke-PrinterConnectionDiagnostic -Device $Request.Device -Credential $Request.Credential -Row $Request.Row
    }
    finally { $Request.Credential = $null }
}

function Set-PrinterDiagnosticFailure {
    param($Context, [string]$Message)
    $InventoryProgress.Visibility = [System.Windows.Visibility]::Collapsed
    if (-not (Test-PrinterDiagnosticInput -Context $Context)) {
        if (-not $script:PrinterWindowClosed) { Set-FooterStatus ("Operation result belongs to the captured target/printer on {0}. Reload inventory before retrying." -f $Context.Device.Name) }
        return
    }
    $label = if ($Context.Action -eq 'RestartSpooler') { 'Spooler restart' } else { 'Printer connection test' }
    $detail = $Message
    if ($Context.Action -eq 'RestartSpooler' -and $Context.Submitted) {
        $detail += "`r`nThe restart may already have occurred. Check the service on the target before retrying."
    }
    Write-Log ("{0} could not be confirmed on {1}: {2}" -f $label, $Context.Device.Name, $Message) 'ERROR'
    if($script:PrinterHistoryEnabled){Add-PrinterHistory -Operation $Context.Action -Target $Context.Device.Name -Printer $(if($Context.Row){$Context.Row.PrinterName}else{''}) -Outcome $(if($Context.Submitted){'Unconfirmed'}else{'Failed'})}
    Set-FooterStatus ("{0} could not be confirmed." -f $label)
    Show-PrinterDiagnosticMessage -Message $detail -Title $label -Icon Warning | Out-Null
}

function Complete-PrinterDiagnosticOperation {
    param($Results, $Context)
    $InventoryProgress.Visibility = [System.Windows.Visibility]::Collapsed
    if (-not (Test-PrinterDiagnosticInput -Context $Context)) {
        if (-not $script:PrinterWindowClosed) { Set-FooterStatus ("Operation result belongs to the captured target/printer on {0}. Reload inventory to verify that target." -f $Context.Device.Name) }
        return
    }
    if ($Results.Count -ne 1 -or $Results[0].TargetName -ne $Context.Device.Name) { throw 'The printer operation returned an invalid target response.' }
    $response = $Results[0]
    if ($Context.Action -eq 'RestartSpooler') {
        if ($response.Status -ne 'Running') { throw 'The final Running state of the remote Spooler was not confirmed.' }
        Write-Log ("Print Spooler final status on {0}: Running." -f $Context.Device.Name) 'OK'
        if($script:PrinterHistoryEnabled){Add-PrinterHistory -Operation RestartSpooler -Target $Context.Device.Name -Outcome Running}
        Set-FooterStatus 'Print Spooler status: Running.'
        Show-PrinterDiagnosticMessage -Message ("Print Spooler is Running on {0}." -f $Context.Device.Name) -Title 'Restart Spooler' | Out-Null
        return
    }
    $result = $response.Diagnostic
    if (-not $result -or $response.IsLocal -ne $Context.Device.IsLocal -or $result.PrinterName -ne $Context.Row.PrinterName -or
        $result.PortName -ne $Context.Row.PortName -or $result.IPAddress -ne $Context.Row.PortIPAddress -or
        -not $result.Tcp -or $result.Tcp.Status -notin @('Connected', 'Refused', 'Timeout', 'Unreachable', 'Error', 'Unsupported')) {
        throw 'The printer connection test returned an invalid printer response.'
    }
    $jobs = if ($null -ne $result.JobCount) { [string]$result.JobCount } else { 'Unknown' }
    $port = if ($result.TcpPort -gt 0) { [string]$result.TcpPort } else { 'Unknown' }
    $method = if ($Context.Device.IsLocal) { 'Local Mode' } else { 'WinRM' }
    $message = @(
        ('Printer: {0}' -f $result.PrinterName),
        ('Probe origin: {0} (target: {1}, {2})' -f $result.OriginComputer, $Context.Device.Name, $method),
        ('Configured port: {0} | {1}:{2} | {3}' -f $result.PortName, $result.IPAddress, $port, $result.Protocol),
        ('TCP connection: {0}. {1}' -f $result.Tcp.Status, $result.Tcp.Detail),
        ('Spooler: {0}. {1}' -f $result.SpoolerStatus, $result.SpoolerDetail),
        ('Printer status: {0} | Print jobs: {1}. {2}' -f $result.PrinterStatus, $jobs, $result.JobDetail),
        '', 'A TCP connection does not verify physical printing. No print data was sent and no settings or jobs were changed.'
    ) -join "`r`n"
    $level = if ($result.Tcp.Status -eq 'Connected') { 'OK' } else { 'WARNING' }
    Write-Log ($message -replace "`r`n", ' | ') $level
    if($script:PrinterHistoryEnabled){Add-PrinterHistory -Operation 'Connection Test' -Target $Context.Device.Name -Printer $Context.Row.PrinterName -Outcome $result.Tcp.Status}
    Set-FooterStatus ('Printer TCP connection: {0}.' -f $result.Tcp.Status)
    $icon = if ($result.Tcp.Status -eq 'Connected') { 'Information' } else { 'Warning' }
    Show-PrinterDiagnosticMessage -Message $message -Title 'Printer Connection Test' -Icon $icon | Out-Null
}

function Start-PrinterDiagnosticOperation {
    param($Context)
    $credential = $null
    $started = $false
    try {
        if (-not (Test-PrinterDiagnosticInput -Context $Context)) { throw 'The captured computer or printer changed. Reload inventory before retrying.' }
        if (-not $Context.Device.IsLocal) {
            $credential = Get-CurrentDeviceCredential
            if (-not $credential) { throw 'Local admin credential was not provided.' }
        }
        if (-not (Test-PrinterDiagnosticInput -Context $Context)) { throw 'The captured computer or printer changed during sign-in. Reload inventory before retrying.' }
        $request = @{
            Action = $Context.Action; Device = $Context.Device; Row = $Context.Row; Credential = $credential
            InventoryModule = (Join-Path $ToolRoot 'Core\SupportTools.PrinterRemoteInventory.psm1')
            DiagnosticModule = (Join-Path $ToolRoot 'PrinterManagement\SupportTools.PrinterDiagnostics.psm1')
        }
        $InventoryProgress.Visibility = [System.Windows.Visibility]::Visible
        Set-FooterStatus $(if ($Context.Action -eq 'RestartSpooler') { "Restarting Print Spooler on $($Context.Device.Name)..." } else { "Testing printer connection from $($Context.Device.Name)..." })
        $state = if ($Context.Action -eq 'RestartSpooler') { $script:PrinterWriteState } else { $script:PrinterReadState }
        # A submitted service mutation remains protected even if dispatcher setup fails.
        $Context.Submitted = ($Context.Action -eq 'RestartSpooler')
        $null = Start-SupportToolsBackgroundRead -Dispatcher $window.Dispatcher -State $state -Worker ${function:Invoke-PrinterDiagnosticWorker} -Arguments @($request) -Context $Context `
            -OnSuccess { param($Results, $Context) Complete-PrinterDiagnosticOperation -Results $Results -Context $Context } `
            -OnError { param($Failure, $Context) Set-PrinterDiagnosticFailure -Context $Context -Message $Failure.Exception.Message } `
            -OnProgress { param($Entry, $Context) if (Test-PrinterDiagnosticInput -Context $Context) { Write-Log $Entry.Message $Entry.Level } } `
            -OnFinished {
                param($Context)
                if ($Context.Action -eq 'RestartSpooler') { $script:PrinterWritePending = $false }
                if (-not $script:PrinterWindowClosed) { $InventoryProgress.Visibility = [System.Windows.Visibility]::Collapsed; Set-Busy $false }
            }
        $started = $true
        if ($Context.Action -ne 'RestartSpooler') { Set-Busy $true -AllowClose }
    }
    catch { if (-not $script:PrinterWindowClosed) { Set-PrinterDiagnosticFailure -Context $Context -Message $_.Exception.Message } }
    finally {
        $credential = $null
        if (-not $started) {
            if ($Context.Action -eq 'RestartSpooler') { $script:PrinterWritePending = $false }
            if (-not $script:PrinterWindowClosed) { $InventoryProgress.Visibility = [System.Windows.Visibility]::Collapsed; Set-Busy $false }
        }
    }
}

function Restart-RemotePrintSpooler {
    if ($global:IsBusy -or $script:PrinterWritePending -or $script:PrinterWriteState.Operation -or $script:PrinterReadState.Operation -or $script:PrinterWindowClosed) { return }
    if (-not $global:CurrentDevice -or $global:CurrentDevice.IsLocal -or [string]::IsNullOrWhiteSpace([string]$global:LastInventoryMethod)) {
        Show-PrinterDiagnosticMessage -Message 'Find a remote target and load its printer inventory before restarting Spooler.' -Title 'Restart Spooler' -Icon Warning | Out-Null
        return
    }
    $context = @{ Target = $global:CurrentDevice; Device = [pscustomobject]@{ Name = [string]$global:CurrentDevice.Name; IsLocal = $false }; Action = 'RestartSpooler'; Row = $null; Submitted = $false }
    $script:PrinterWritePending = $true
    $handedOff = $false
    Set-Busy $true
    try {
        $message = "Restart Print Spooler on $($context.Device.Name)?`r`nThis may interrupt active print jobs and will close Windows Settings on that computer."
        if ((Show-PrinterDiagnosticMessage -Message $message -Title 'Restart Spooler' -Buttons YesNo -Icon Warning) -ne [Windows.MessageBoxResult]::Yes) { return }
        Write-Log ("Spooler restart confirmed for {0}; active jobs may be interrupted and Windows Settings will be closed." -f $context.Device.Name) 'WARNING'
        Start-PrinterDiagnosticOperation -Context $context
        $handedOff = $true
    }
    catch { Set-PrinterDiagnosticFailure -Context $context -Message $_.Exception.Message }
    finally { if (-not $handedOff) { $script:PrinterWritePending = $false; Set-Busy $false } }
}

function Start-SelectedPrinterDiagnostic {
    if ($global:IsBusy -or $script:PrinterWritePending -or $script:PrinterWriteState.Operation -or $script:PrinterReadState.Operation -or $script:PrinterWindowClosed) { return }
    $row = $InventoryGrid.SelectedItem
    if (-not $global:CurrentDevice -or -not (Test-PrinterRowIsTcpIp -Row $row) -or [string]::IsNullOrWhiteSpace((Get-ObjectValue $row 'PrinterName'))) {
        Show-PrinterDiagnosticMessage -Message 'Select a TCP/IP printer from the target inventory first.' -Title 'Printer Connection Test' -Icon Warning | Out-Null
        return
    }
    $context = @{
        Target = $global:CurrentDevice; Device = [pscustomobject]@{ Name = [string]$global:CurrentDevice.Name; IsLocal = [bool]$global:CurrentDevice.IsLocal }
        OriginalRow = $row; Row = [pscustomobject]@{ PrinterName = Get-ObjectValue $row 'PrinterName'; PortName = Get-ObjectValue $row 'PortName'; PortIPAddress = Get-ObjectValue $row 'PortIPAddress' }
        Action = 'Diagnostic'; Submitted = $false
    }
    Set-Busy $true
    Start-PrinterDiagnosticOperation -Context $context
}

function Test-IPv4Address {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $false }
    $parsed = [System.Net.IPAddress]::None
    if (-not [System.Net.IPAddress]::TryParse($Value.Trim(), [ref]$parsed)) { return $false }
    return ($parsed.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork)
}

function Test-PrinterRowIsTcpIp {
    param([object]$Row)
    if (-not $Row) { return $false }
    $portName = (Get-ObjectValue $Row "PortName").Trim()
    $portIp = (Get-ObjectValue $Row "PortIPAddress").Trim()
    if (-not (Test-IPv4Address -Value $portIp)) { return $false }
    if ($portName -match '(?i)^(nul:|PORTPROMPT:|FILE:)$') { return $false }
    if ($portName -match '(?i)^(USB|WSD-)') { return $false }
    return $true
}

function Show-UpdateIpPortDialog {
    param([object]$Row)
    $printerName = Get-ObjectValue $Row "PrinterName"
    $currentPort = Get-ObjectValue $Row "PortName"
    $currentIp = Get-ObjectValue $Row "PortIPAddress"
    $catalogPrinter = Get-ObjectValue $Row "CatalogPrinter"
    $catalogIp = Get-ObjectValue $Row "CatalogIP"
    $defaultIp = ""
    if ((Test-IPv4Address -Value $catalogIp) -and $catalogIp -ne $currentIp) { $defaultIp = $catalogIp }

    Add-Type -AssemblyName Microsoft.VisualBasic -ErrorAction SilentlyContinue
    $prompt = @(
        "Printer: $printerName",
        "Current port: $currentPort",
        "Current IP: $currentIp",
        "Catalog printer: $catalogPrinter",
        "Catalog IP: $catalogIp",
        "",
        "Enter the new TCP/IP address:"
    ) -join "`r`n"

    $newIp = [Microsoft.VisualBasic.Interaction]::InputBox($prompt, "Update IP / Port", $defaultIp)
    if ([string]::IsNullOrWhiteSpace($newIp)) { return $null }
    $newIp = $newIp.Trim()
    if (-not (Test-IPv4Address -Value $newIp)) {
        [System.Windows.MessageBox]::Show("Please enter a valid IPv4 address.", "Invalid IP", "OK", "Warning") | Out-Null
        return $null
    }
    return $newIp
}

function Invoke-PrinterActionViaPSSession {
    param(
        [object]$Device,
        [pscredential]$Credential,
        [ValidateSet("UpdateIp", "RemovePrinter")][string]$Action,
        [object[]]$Arguments
    )

    $session = $null
    try {
        $session = New-PrinterPSSession -Device $Device -Credential $Credential
        $result = Invoke-Command -Session $session -ArgumentList @($Action, $Arguments) -ScriptBlock {
            param($Action, $Arguments)
            $ErrorActionPreference = "Stop"
            Import-Module PrintManagement -ErrorAction Stop
            $spooler = Get-Service -Name Spooler -ErrorAction Stop
            if ($spooler.Status -ne "Running") { Start-Service -Name Spooler -ErrorAction Stop }

            if ($Action -eq "UpdateIp") {
                $printerName = [string]$Arguments[0]
                $expectedPort = [string]$Arguments[1]
                $newIp = [string]$Arguments[2]
                $printer = Get-Printer -Name $printerName -ErrorAction Stop
                if ($printer.PortName -ne $expectedPort) {
                    throw "Printer '$printerName' is no longer using port '$expectedPort'. Current port is '$($printer.PortName)'. Refresh inventory and try again."
                }
                $newPortName = $newIp
                $existingPort = Get-PrinterPort -Name $newPortName -ErrorAction SilentlyContinue
                if ($existingPort) {
                    if ([string]$existingPort.PrinterHostAddress -ne $newIp) {
                        throw "A printer port named '$newPortName' already exists but points to '$($existingPort.PrinterHostAddress)'."
                    }
                }
                else {
                    Add-PrinterPort -Name $newPortName -PrinterHostAddress $newIp -ErrorAction Stop
                }
                Set-Printer -Name $printerName -PortName $newPortName -ErrorAction Stop
                $updated = Get-Printer -Name $printerName -ErrorAction Stop
                if ($updated.PortName -ne $newPortName) {
                    throw "Verification failed. '$printerName' is still using '$($updated.PortName)'."
                }
                return [pscustomobject]@{ PrinterName = $printerName; OldPort = $expectedPort; NewPort = $newPortName; NewIP = $newIp; Status = "Updated" }
            }

            if ($Action -eq "RemovePrinter") {
                $printerName = [string]$Arguments[0]
                $printer = Get-Printer -Name $printerName -ErrorAction Stop
                $printerType = if ($printer.PSObject.Properties["Type"]) { [string]$printer.Type } else { "" }
                $printerShared = if ($printer.PSObject.Properties["Shared"]) { [string]$printer.Shared } else { "" }
                $printerPublished = if ($printer.PSObject.Properties["Published"]) { [string]$printer.Published } else { "" }
                $debug = [pscustomobject]@{
                    ComputerName = $env:COMPUTERNAME
                    User = (whoami)
                    Groups = @((whoami /groups 2>$null) | Select-Object -First 120)
                    PrinterBefore = [pscustomobject]@{
                        Name = $printer.Name
                        DriverName = $printer.DriverName
                        PortName = $printer.PortName
                        Type = $printerType
                        Shared = $printerShared
                        Published = $printerPublished
                    }
                }
                $oldPort = $printer.PortName
                $driver = $printer.DriverName
                Remove-Printer -Name $printerName -ErrorAction Stop
                if (Get-Printer -Name $printerName -ErrorAction SilentlyContinue) {
                    throw "Verification failed. Printer '$printerName' still exists."
                }
                return [pscustomobject]@{ PrinterName = $printerName; OldPort = $oldPort; DriverName = $driver; Status = "Removed"; Debug = $debug }
            }
        } -ErrorAction Stop
        return [pscustomobject]@{ Method = "WinRM / PowerShell Remoting"; Result = $result }
    }
    finally {
        if ($session) { Remove-PSSession -Session $session }
    }
}

function Write-RemoteActionDebugLog {
    param([object]$Debug)
    if (-not $Debug) { return }

    $remoteComputer = [string]$Debug.ComputerName
    $remoteUser = [string]$Debug.User
    if (-not [string]::IsNullOrWhiteSpace($remoteComputer) -or -not [string]::IsNullOrWhiteSpace($remoteUser)) {
        Write-Log ("Remote write context: Computer={0}; User={1}" -f $remoteComputer, $remoteUser)
    }

    if ($Debug.PrinterBefore) {
        $p = $Debug.PrinterBefore
        Write-Log ("Remote printer before action: Name={0}; Driver={1}; Port={2}; Type={3}; Shared={4}; Published={5}" -f $p.Name, $p.DriverName, $p.PortName, $p.Type, $p.Shared, $p.Published)
    }

    $groups = @($Debug.Groups | Where-Object { $_ -match "(?i)Administrators|SYSTEM|LocalAdmin|Mandatory|Privilege|Group Name" } | Select-Object -First 20)
    if ($groups.Count -gt 0) {
        Write-Log ("Remote token/group sample: {0}" -f (($groups -join " | ") -replace "\s+", " "))
    }
}

function Invoke-PrinterRemoveViaScheduledTask {
    param(
        [object]$Device,
        [pscredential]$Credential,
        [string]$PrinterName
    )

    $session = $null
    try {
        $session = New-PrinterPSSession -Device $Device -Credential $Credential
        $result = Invoke-Command -Session $session -ArgumentList $PrinterName -ScriptBlock {
            param([string]$PrinterName)
            $ErrorActionPreference = "Stop"

            $taskId = [guid]::NewGuid().ToString("N")
            $taskName = "EssilorLuxottica_PrinterRemove_$taskId"
            $workDir = Join-Path $env:ProgramData "EssilorLuxotticaSupportTools\PrinterManagement\Actions"
            New-Item -ItemType Directory -Path $workDir -Force | Out-Null

            $scriptPath = Join-Path $workDir "$taskName.ps1"
            $resultPath = Join-Path $workDir "$taskName.result.json"
            $errorPath = Join-Path $workDir "$taskName.error.txt"
            $printerLiteral = $PrinterName.Replace("'", "''")
            $resultLiteral = $resultPath.Replace("'", "''")
            $errorLiteral = $errorPath.Replace("'", "''")

            $taskScript = @"
`$ErrorActionPreference = "Stop"
try {
    Import-Module PrintManagement -ErrorAction SilentlyContinue
    `$printerName = '$printerLiteral'
    `$before = Get-Printer -Name `$printerName -ErrorAction Stop
    `$printerType = if (`$before.PSObject.Properties["Type"]) { [string]`$before.Type } else { "" }
    `$printerShared = if (`$before.PSObject.Properties["Shared"]) { [string]`$before.Shared } else { "" }
    `$printerPublished = if (`$before.PSObject.Properties["Published"]) { [string]`$before.Published } else { "" }
    `$debug = [pscustomobject]@{
        ComputerName = `$env:COMPUTERNAME
        User = (whoami)
        Groups = @((whoami /groups 2>`$null) | Select-Object -First 120)
        PrinterBefore = [pscustomobject]@{
            Name = `$before.Name
            DriverName = `$before.DriverName
            PortName = `$before.PortName
            Type = `$printerType
            Shared = `$printerShared
            Published = `$printerPublished
        }
    }
    Remove-Printer -Name `$printerName -ErrorAction Stop
    if (Get-Printer -Name `$printerName -ErrorAction SilentlyContinue) {
        throw "Verification failed. Printer '`$printerName' still exists."
    }
    [pscustomobject]@{
        PrinterName = `$printerName
        OldPort = `$before.PortName
        DriverName = `$before.DriverName
        Status = "Removed"
        Debug = `$debug
    } | ConvertTo-Json -Depth 8 | Set-Content -Path '$resultLiteral' -Encoding UTF8
}
catch {
    `$_.Exception.Message | Set-Content -Path '$errorLiteral' -Encoding UTF8
    exit 1
}
"@

            Set-Content -Path $scriptPath -Value $taskScript -Encoding UTF8
            $action = New-ScheduledTaskAction -Execute (Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe') -Argument "-NoProfile -File `"$scriptPath`""
            $principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
            $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 2)

            try {
                Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Settings $settings -Force | Out-Null
                Start-ScheduledTask -TaskName $taskName

                $deadline = (Get-Date).AddSeconds(60)
                while ((Get-Date) -lt $deadline -and -not (Test-Path $resultPath) -and -not (Test-Path $errorPath)) {
                    Start-Sleep -Milliseconds 500
                }

                if (Test-Path $errorPath) {
                    throw (Get-Content -Path $errorPath -Raw)
                }
                if (-not (Test-Path $resultPath)) {
                    throw "Scheduled task timed out before writing a result."
                }

                return (Get-Content -Path $resultPath -Raw -Encoding UTF8 | ConvertFrom-Json)
            }
            finally {
                Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue | Out-Null
                Remove-Item -Path $scriptPath, $resultPath, $errorPath -Force -ErrorAction SilentlyContinue
            }
        } -ErrorAction Stop

        return [pscustomobject]@{ Method = "Scheduled Task / SYSTEM via WinRM"; Result = $result }
    }
    finally {
        if ($session) { Remove-PSSession -Session $session }
    }
}

function Invoke-PrinterActionViaCim {
    param(
        [object]$Device,
        [pscredential]$Credential,
        [ValidateSet("UpdateIp", "RemovePrinter")][string]$Action,
        [object[]]$Arguments
    )

    $cim = $null
    try {
        $cim = New-PrinterCimSession -Device $Device -Credential $Credential
        if ($Action -eq "UpdateIp") {
            $printerName = [string]$Arguments[0]
            $expectedPort = [string]$Arguments[1]
            $newIp = [string]$Arguments[2]
            $printer = Get-Printer -Name $printerName -CimSession $cim -ErrorAction Stop
            if ($printer.PortName -ne $expectedPort) {
                throw "Printer '$printerName' is no longer using port '$expectedPort'. Current port is '$($printer.PortName)'. Refresh inventory and try again."
            }
            $newPortName = $newIp
            $existingPort = Get-PrinterPort -Name $newPortName -CimSession $cim -ErrorAction SilentlyContinue
            if ($existingPort) {
                if ([string]$existingPort.PrinterHostAddress -ne $newIp) {
                    throw "A printer port named '$newPortName' already exists but points to '$($existingPort.PrinterHostAddress)'."
                }
            }
            else {
                Add-PrinterPort -Name $newPortName -PrinterHostAddress $newIp -CimSession $cim -ErrorAction Stop
            }
            Set-Printer -Name $printerName -PortName $newPortName -CimSession $cim -ErrorAction Stop
            $updated = Get-Printer -Name $printerName -CimSession $cim -ErrorAction Stop
            if ($updated.PortName -ne $newPortName) {
                throw "Verification failed. '$printerName' is still using '$($updated.PortName)'."
            }
            return [pscustomobject]@{ Method = "CIM / DCOM"; Result = [pscustomobject]@{ PrinterName = $printerName; OldPort = $expectedPort; NewPort = $newPortName; NewIP = $newIp; Status = "Updated" } }
        }

        if ($Action -eq "RemovePrinter") {
            $printerName = [string]$Arguments[0]
            $printer = Get-Printer -Name $printerName -CimSession $cim -ErrorAction Stop
            $oldPort = $printer.PortName
            $driver = $printer.DriverName
            Remove-Printer -Name $printerName -CimSession $cim -ErrorAction Stop
            if (Get-Printer -Name $printerName -CimSession $cim -ErrorAction SilentlyContinue) {
                throw "Verification failed. Printer '$printerName' still exists."
            }
            return [pscustomobject]@{ Method = "CIM / DCOM"; Result = [pscustomobject]@{ PrinterName = $printerName; OldPort = $oldPort; DriverName = $driver; Status = "Removed" } }
        }
    }
    finally {
        if ($cim) { Remove-CimSession -CimSession $cim -ErrorAction SilentlyContinue }
    }
}

function Invoke-LocalPrinterAction {
    param(
        [ValidateSet("UpdateIp", "RemovePrinter")][string]$Action,
        [object[]]$Arguments
    )
    Import-Module PrintManagement -ErrorAction Stop
    $spooler = Get-Service -Name Spooler -ErrorAction Stop
    if ($spooler.Status -ne "Running") { Start-Service -Name Spooler -ErrorAction Stop }

    if ($Action -eq "UpdateIp") {
        $printerName = [string]$Arguments[0]
        $expectedPort = [string]$Arguments[1]
        $newIp = [string]$Arguments[2]
        $printer = Get-Printer -Name $printerName -ErrorAction Stop
        if ($printer.PortName -ne $expectedPort) {
            throw "Printer '$printerName' is no longer using port '$expectedPort'. Current port is '$($printer.PortName)'. Refresh inventory and try again."
        }
        $newPortName = $newIp
        $existingPort = Get-PrinterPort -Name $newPortName -ErrorAction SilentlyContinue
        if ($existingPort) {
            if ([string]$existingPort.PrinterHostAddress -ne $newIp) {
                throw "A printer port named '$newPortName' already exists but points to '$($existingPort.PrinterHostAddress)'."
            }
        }
        else {
            Add-PrinterPort -Name $newPortName -PrinterHostAddress $newIp -ErrorAction Stop
        }
        Set-Printer -Name $printerName -PortName $newPortName -ErrorAction Stop
        $updated = Get-Printer -Name $printerName -ErrorAction Stop
        if ($updated.PortName -ne $newPortName) {
            throw "Verification failed. '$printerName' is still using '$($updated.PortName)'."
        }
        return [pscustomobject]@{
            Method = "Local Mode / PrintManagement"
            Result = [pscustomobject]@{ PrinterName = $printerName; OldPort = $expectedPort; NewPort = $newPortName; NewIP = $newIp; Status = "Updated" }
        }
    }

    if ($Action -eq "RemovePrinter") {
        $printerName = [string]$Arguments[0]
        $printer = Get-Printer -Name $printerName -ErrorAction Stop
        $oldPort = $printer.PortName
        $driver = $printer.DriverName
        Remove-Printer -Name $printerName -ErrorAction Stop
        if (Get-Printer -Name $printerName -ErrorAction SilentlyContinue) {
            throw "Verification failed. Printer '$printerName' still exists."
        }
        return [pscustomobject]@{
            Method = "Local Mode / PrintManagement"
            Result = [pscustomobject]@{ PrinterName = $printerName; OldPort = $oldPort; DriverName = $driver; Status = "Removed" }
        }
    }
}

function Invoke-PrinterAction {
    param(
        [ValidateSet("UpdateIp", "RemovePrinter")][string]$Action,
        [object[]]$Arguments
    )
    if (-not $global:CurrentDevice) { throw "Validate a target computer first." }
    if ($global:CurrentDevice.IsLocal) {
        if (-not (Test-RunningAsAdministrator)) { throw 'Changing local printers requires administrator approval on this computer. Remote target credentials do not elevate local actions. Use an authorized elevated Printer Management session for this local operation.' }
        return Invoke-LocalPrinterAction -Action $Action -Arguments $Arguments
    }
    $credential = Get-CurrentDeviceCredential
    $status = @{
        DirectRemoteWriteStatus = $global:DirectRemoteWriteStatus
        ScheduledTaskWriteStatus = $global:ScheduledTaskWriteStatus
        RemoteWriteActionsAvailable = $global:RemoteWriteActionsAvailable
    }
    try {
        $result = Invoke-PrinterActionTransport -Device $global:CurrentDevice -Credential $credential -Action $Action -Arguments $Arguments -Status $status -LogAction { param($Message, $Level) Write-Log $Message $Level } -OnStatus { param($Status) Set-PrinterActionStatus -Status $Status }
        if ($result.Result -and $result.Result.Debug) { Write-RemoteActionDebugLog -Debug $result.Result.Debug }
        return $result
    }
    finally { Set-PrinterActionStatus -Status $status; $credential = $null }
}
function Invoke-PrinterActionTransport {
    param(
        [ValidateSet("UpdateIp", "RemovePrinter")][string]$Action,
        [object[]]$Arguments,
        [Parameter(Mandatory)][object]$Device,
        [pscredential]$Credential,
        [Parameter(Mandatory)][hashtable]$Status,
        [scriptblock]$LogAction,
        [scriptblock]$OnStatus
    )

    function Write-TransportLog {
        param($Message, $Level = 'INFO')
        if ($LogAction) { & $LogAction $Message $Level | Out-Null }
    }
    function Publish-TransportStatus {
        if ($OnStatus) { & $OnStatus $Status | Out-Null }
    }
    if (-not $Device) { throw "Validate a target computer first." }
    if ($Device.IsLocal) {
        if (-not (Test-RunningAsAdministrator)) { throw 'Changing local printers requires administrator approval on this computer. Remote target credentials do not elevate local actions. Use an authorized elevated Printer Management session for this local operation.' }
        return Invoke-LocalPrinterAction -Action $Action -Arguments $Arguments
    }
    if (-not $Status.RemoteWriteActionsAvailable) {
        Write-TransportLog "Remote write was not confirmed by inventory yet. Trying direct remote action anyway." "WARNING"
    }

    if (-not $Credential) { throw 'Local admin credential was not provided.' }
    $winRmError = $null
    $scheduledTaskError = $null
    $cimError = $null
    try {
        Write-TransportLog ("Running printer action through WinRM / PowerShell Remoting: {0}." -f $Action)
        $Status.DirectRemoteWriteStatus = "Testing"
        Publish-TransportStatus
        $result = Invoke-PrinterActionViaPSSession -Device $Device -Credential $credential -Action $Action -Arguments $Arguments
        $Status.DirectRemoteWriteStatus = "Available"
        $Status.RemoteWriteActionsAvailable = $true

        Publish-TransportStatus
        return $result
    }
    catch {
        $winRmError = $_.Exception.Message
        $Status.DirectRemoteWriteStatus = "Failed"
        Write-TransportLog ("WinRM action failed: {0}" -f $winRmError) "WARNING"
        Publish-TransportStatus
    }

    if ($Action -eq "RemovePrinter") {
        try {
            Write-TransportLog "Trying Scheduled Task write fallback as SYSTEM on the target endpoint."
            $Status.ScheduledTaskWriteStatus = "Testing"
            Publish-TransportStatus
            $result = Invoke-PrinterRemoveViaScheduledTask -Device $Device -Credential $credential -PrinterName ([string]$Arguments[0])
            $Status.ScheduledTaskWriteStatus = "Available"
            $Status.RemoteWriteActionsAvailable = $true

            Publish-TransportStatus
            return $result
        }
        catch {
            $scheduledTaskError = $_.Exception.Message
            $Status.ScheduledTaskWriteStatus = "Failed"
            Write-TransportLog ("Scheduled Task write fallback failed: {0}" -f $scheduledTaskError) "WARNING"
            Publish-TransportStatus
        }
    }
    else {
        $Status.ScheduledTaskWriteStatus = "Not applicable"
        Publish-TransportStatus
    }

    try {
        Write-TransportLog ("Trying CIM/DCOM fallback for printer action: {0}." -f $Action)
        $result = Invoke-PrinterActionViaCim -Device $Device -Credential $credential -Action $Action -Arguments $Arguments
        $Status.RemoteWriteActionsAvailable = $true
        Publish-TransportStatus
        return $result
    }
    catch {
        $cimError = $_.Exception.Message
        Write-TransportLog ("CIM/DCOM action failed: {0}" -f $cimError) "WARNING"
    }

    $shareTest = Test-AdminShareAccess -Device $Device -Credential $credential
    if (-not $shareTest.Success -and $shareTest.Category -eq "AccessDenied") {
        throw "Inventory may succeed while remote write fails. C$ returned Access is denied, which usually means Remote UAC filtering for the local admin account. Prepare endpoint via ConnectWise by setting HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System\LocalAccountTokenFilterPolicy = 1, then retry. Direct WinRM: $(Get-FriendlyRemoteError -Message $winRmError) | Scheduled Task: $(Get-FriendlyRemoteError -Message $scheduledTaskError) | CIM/DCOM: $(Get-FriendlyRemoteError -Message $cimError)"
    }
    throw "Remote write action failed. Inventory may succeed, but remote write failed. Use ConnectWise fallback or endpoint-side execution. Direct WinRM: $(Get-FriendlyRemoteError -Message $winRmError) | Scheduled Task: $(Get-FriendlyRemoteError -Message $scheduledTaskError) | CIM/DCOM: $(Get-FriendlyRemoteError -Message $cimError) | C$ diagnostic: $($shareTest.FriendlyError)"
}

function Get-RemoteAccessDiagnostics {
    param([object]$Device, [pscredential]$Credential)
    $shareTest = Test-AdminShareAccess -Device $Device -Credential $Credential
    $cShare = if ($shareTest.Success) { "OK" } else { "$($shareTest.Category): $($shareTest.FriendlyError)" }
    if (-not $shareTest.Success -and $shareTest.PSObject.Properties['FailureStage']) {
        $nativeCode = if ($null -eq $shareTest.NativeErrorCode) { 'Unavailable' } else { [string]$shareTest.NativeErrorCode }
        Write-Log ("C$ read diagnostic failed: category={0}; stage={1}; native code={2}; error ID={3}; detail={4}" -f $shareTest.Category, $shareTest.FailureStage, $nativeCode, $shareTest.ErrorId, $shareTest.Error) 'WARNING'
    }
    $lanman = "Unknown"
    $winrmAuth = "Unknown"
    $winrmError = $null

    $session = $null
    try {
        $session = New-PrinterPSSession -Device $Device -Credential $Credential
        $svc = Invoke-Command -Session $session -ScriptBlock {
            [pscustomobject]@{
                LanmanServer = (Get-Service LanmanServer -ErrorAction SilentlyContinue).Status
                WinRM = (Get-Service WinRM -ErrorAction SilentlyContinue).Status
            }
        } -ErrorAction Stop
        $lanman = [string]$svc.LanmanServer
        $winrmAuth = "OK"
    }
    catch {
        $winrmError = $_.Exception.Message
        $winrmAuth = Get-RemoteErrorCategory -Message $winrmError
        Write-Log ("WinRM authentication/service check failed: {0}" -f (Get-FriendlyRemoteError -Message $winrmError)) "WARNING"
    }
    finally {
        if ($session) { Remove-PSSession -Session $session }
    }

    $winRmService = if ($Device.Reachability.WinRM) { "OK" } else { "Blocked/Failed" }
    return [pscustomobject]@{
        CShare = $cShare
        CShareCategory = $shareTest.Category
        LanmanServer = $lanman
        WinRMService = $winRmService
        WinRMAuthentication = $winrmAuth
        WinRMError = $winRmError
        TrustedHostsHint = ($winRmError -and ((Get-RemoteErrorCategory -Message $winRmError) -eq "TrustedHostsOrLocalAccountAuth"))
    }
}

function Get-CatalogMatchForPrinter {
    param([object]$InventoryItem)
    $matchType = "None"
    $catalog = $null
    $ip = [string]$InventoryItem.PortIPAddress
    $printerName = [string]$InventoryItem.PrinterName
    $driverName = [string]$InventoryItem.DriverName

    if ($printerName -match '(?i)\b(CARP\d{4})\b') {
        $id = $matches[1].ToUpper()
        $catalog = $global:PrinterCatalog | Where-Object { [string]$_.PRINTER -eq $id } | Select-Object -First 1
        if ($catalog) { $matchType = "Printer ID" }
    }

    if (-not $catalog -and -not [string]::IsNullOrWhiteSpace($ip)) {
        $catalog = $global:PrinterCatalog | Where-Object { [string]$_.IP -eq $ip } | Select-Object -First 1
        if ($catalog) { $matchType = "IP" }
    }

    if (-not $catalog -and -not [string]::IsNullOrWhiteSpace($driverName)) {
        foreach ($row in $global:PrinterCatalog) {
            $brand = [string]$row.BRAND
            $model = [string]$row.MODEL
            if (-not [string]::IsNullOrWhiteSpace($model) -and $driverName.IndexOf($model, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
                $catalog = $row
                $matchType = "Driver model"
                break
            }
            if (-not [string]::IsNullOrWhiteSpace($brand) -and -not [string]::IsNullOrWhiteSpace($model)) {
                $tokens = @($model -split '[\s\-_/]+' | Where-Object { $_.Length -ge 3 })
                $hits = 0
                foreach ($token in $tokens) {
                    if ($driverName.IndexOf($token, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $hits++ }
                }
                if ($hits -ge 2 -and $driverName.IndexOf($brand, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
                    $catalog = $row
                    $matchType = "Driver family"
                    break
                }
            }
        }
    }

    $ipMatch = ""
    if ($catalog) {
        if ([string]::IsNullOrWhiteSpace($ip) -or [string]::IsNullOrWhiteSpace([string]$catalog.IP) -or [string]$catalog.IP -eq "-") {
            $ipMatch = "No TCP/IP"
        }
        elseif ([string]$catalog.IP -eq $ip) {
            $ipMatch = "Match"
        }
        else {
            $ipMatch = "Mismatch"
        }

        return [pscustomobject]@{
            CatalogMatch = $matchType
            CatalogPrinter = [string]$catalog.PRINTER
            CatalogIP = [string]$catalog.IP
            CatalogBrand = [string]$catalog.BRAND
            CatalogModel = [string]$catalog.MODEL
            CatalogStatus = [string]$catalog.STATUS
            IPMatch = $ipMatch
        }
    }

    return [pscustomobject]@{
        CatalogMatch = "None"
        CatalogPrinter = ""
        CatalogIP = ""
        CatalogBrand = ""
        CatalogModel = ""
        CatalogStatus = ""
        IPMatch = ""
    }
}

function Add-CatalogMatchToInventory {
    param([object[]]$Items)
    return @($Items | ForEach-Object {
        $match = Get-CatalogMatchForPrinter -InventoryItem $_
        [pscustomobject]@{
            PrinterName = $_.PrinterName
            DriverName = $_.DriverName
            PortName = $_.PortName
            PortIPAddress = $_.PortIPAddress
            Shared = $_.Shared
            Default = $_.Default
            PrinterStatus = $_.PrinterStatus
            ComputerName = $_.ComputerName
            CatalogMatch = $match.CatalogMatch
            CatalogPrinter = $match.CatalogPrinter
            CatalogIP = $match.CatalogIP
            CatalogBrand = $match.CatalogBrand
            CatalogModel = $match.CatalogModel
            CatalogStatus = $match.CatalogStatus
            IPMatch = $match.IPMatch
        }
    })
}

function Test-PrinterDirectoryAuthenticationFailure {
    param($Failure)
    if ($Failure.FullyQualifiedErrorId -match 'ADIdentityNotFoundException') { return $false }
    $exception = $Failure.Exception
    while ($exception) {
        $type = $exception.GetType()
        while ($type) {
            if ($type.FullName -in @('Microsoft.ActiveDirectory.Management.ADException', 'Microsoft.ActiveDirectory.Management.ADServerDownException', 'System.UnauthorizedAccessException', 'System.Security.Authentication.AuthenticationException')) { return $true }
            $type = $type.BaseType
        }
        $exception = $exception.InnerException
    }
    return $false
}

function Get-PrinterReadFunctionSources {
    param([ValidateSet('Search', 'Access')][string]$Kind)
    $names = if ($Kind -eq 'Access') { @('Get-RemoteAccessDiagnostics') } else {
        @('Import-RequiredADModule', 'Get-DeviceTypeFromAdComputer', 'Test-NetworkReachability', 'Test-IsLocalTarget',
          'Search-ActiveDirectoryDevice', 'Get-GraphDeviceByName', 'Get-IntuneManagedDevice', 'Get-GraphDeviceGroupNames',
          'Get-DeviceTypeFromGroupNames', 'Get-DeviceTypeFromIntuneManagedDevice', 'New-EntraLapsPortalUrl',
          'Search-EntraDevice', 'Test-PrinterDirectoryAuthenticationFailure')
    }
    # Transfer only fixed, local read functions; no UI controls or authentication callbacks.
    $sources = @{}
    foreach ($name in $names) { $sources[$name] = (Get-Command -Name $name -CommandType Function -ErrorAction Stop).Definition }
    return $sources
}

function Invoke-PrinterQueryRead {
    param($Request, $Progress)
    $ErrorActionPreference = 'Stop'
    foreach ($name in $Request.Functions.Keys) {
        Set-Item -Path ("Function:\{0}" -f $name) -Value ([scriptblock]::Create($Request.Functions[$name]))
    }
    function Write-Log { param($Message, $Level = 'INFO') $Progress.Enqueue([pscustomobject]@{ Message = $Message; Level = $Level }) }
    function Connect-GraphSession { throw 'Interactive Graph sign-in must occur on the UI thread.' }
    function Assert-PrinterGraphReadContext {
        param([string[]]$Scopes)
        $context = Get-SupportToolsGraphContext
        if (-not $context -or [string]$context.Account -ne $Request.Graph.Account -or [string]$context.TenantId -ne $Request.Graph.TenantId) {
            throw 'Microsoft Graph session changed. Find the device again after signing in.'
        }
        if (@($Scopes | Where-Object { @($context.Scopes) -inotcontains $_ }).Count) { throw 'The existing Microsoft Graph session lacks required read permissions.' }
    }
    function Ensure-GraphScopes { param([string[]]$Scopes) Assert-PrinterGraphReadContext -Scopes $Scopes }

    if ($Request.Kind -eq 'Access') {
        Import-Module $Request.InventoryModule -Force -ErrorAction Stop
        $diag = Get-RemoteAccessDiagnostics -Device $Request.Device -Credential $Request.Credential
        return [pscustomobject]@{ State = 'Access'; Diagnostic = $diag }
    }
    if ($Request.Stage -eq 'AD') {
        $ADServer = $Request.ADServer
        Import-Module $Request.AdSessionModule -Force -ErrorAction Stop
        try { $device = Search-ActiveDirectoryDevice -ComputerName $Request.SearchText -ReadCredential $Request.Credential -AllowPrompt $false }
        catch {
            if ($Request.AllowCredentialRetry -and (Test-PrinterDirectoryAuthenticationFailure -Failure $_)) {
                return [pscustomobject]@{ State = 'CredentialRequired'; Message = $_.Exception.Message }
            }
            throw
        }
    }
    elseif ($Request.Stage -eq 'Entra') {
        Import-Module $Request.GraphModule -Force -ErrorAction Stop
        Import-SupportToolsGraphModules -AuthenticationOnly
        Assert-PrinterGraphReadContext -Scopes @('Device.Read.All', 'DeviceManagementManagedDevices.Read.All')
        $device = Search-EntraDevice -ComputerName $Request.SearchText -UseExistingSession
    }
    else { throw 'Unknown discovery stage.' }
    if ($device) { return [pscustomobject]@{ State = 'Found'; Device = $device } }
    return [pscustomobject]@{ State = 'Missing' }
}

function Test-PrinterSearchTarget {
    param($Context)
    return (-not $script:PrinterWindowClosed -and $ComputerNameBox.Text.Trim().ToUpperInvariant() -eq $Context.SearchText)
}

function Set-PrinterSearchFailure {
    param($Context, [string]$Message)
    if ($script:PrinterWindowClosed) { return }
    if (-not (Test-PrinterSearchTarget -Context $Context)) {
        Set-FooterStatus 'Search result discarded because the input changed. Find the device again.'
        return
    }
    Write-Log ("Device validation failed: {0}" -f $Message) 'ERROR'
    Set-FooterStatus 'Device validation failed.'
    $DeviceNameText.Text = $Context.SearchText
    $DeviceSourceText.Text = 'Not found / failed'
}

function Complete-PrinterSearchRead {
    param($Results, $Context)
    if (-not (Test-PrinterSearchTarget -Context $Context)) {
        Set-FooterStatus 'Search result discarded because the input changed. Find the device again.'
        return
    }
    if ($Results.Count -ne 1 -or -not $Results[0].State) { throw 'The discovery worker returned an invalid response.' }
    $result = $Results[0]
    switch ($result.State) {
        'Found' {
            if (-not $result.Device -or -not $result.Device.Name) { throw 'The discovery worker returned an invalid device.' }
            if ($Context.Stage -eq 'AD' -and $Context.Credential -and $Context.CredentialRetried) { Set-RiversideADReadCredential -Credential $Context.Credential }
            Show-Device -Device $result.Device
            Set-FooterStatus 'Device validated.'
        }
        'CredentialRequired' {
            if ($Context.Stage -ne 'AD' -or $Context.CredentialRetried) { throw 'Unexpected directory credential retry.' }
            Clear-RiversideADCredential
            Write-Log ("Active Directory lookup failed: {0}" -f $result.Message) 'WARNING'
            $Context.NextStage = 'ADCredential'
        }
        'Missing' {
            if ($Context.Stage -eq 'AD') {
                Write-Log 'Device not found in AD. Searching Intune / Entra.' 'WARNING'
                $Context.NextStage = 'Entra'
            }
            else { throw 'Device not found in Active Directory or Intune / Entra.' }
        }
        default { throw 'The discovery worker returned an unknown state.' }
    }
}

function Complete-PrinterSearchStage {
    param($Context)
    $continued = $false
    try {
        if ($script:PrinterWindowClosed) { return }
        if ($Context.NextStage -and (Test-PrinterSearchTarget -Context $Context)) {
            # The preceding worker has been released before any modal sign-in.
            if ($Context.NextStage -eq 'ADCredential') {
                Set-FooterStatus 'Active Directory sign-in required...'
                $Context.CredentialRetried = $true
                $Context.Credential = Read-SupportToolsCredential -Message 'Enter a domain account (DOMAIN\username or AD UPN) for Active Directory lookup. Do not use the computer LocalAdmin account.'
                if (-not $Context.Credential) { throw [System.OperationCanceledException]::new('Active Directory sign-in cancelled. Device absence was not confirmed.') }
                $Context.Stage = 'AD'
            }
            else {
                $Context.Credential = $null
                Set-FooterStatus 'Preparing Intune / Entra search...'
                Connect-GraphSession
                $graph = Get-SupportToolsGraphContext
                if (-not $graph -or -not $graph.Account) { throw 'Microsoft Graph sign-in completed without a usable context.' }
                $Context.Graph = @{ Account = [string]$graph.Account; TenantId = [string]$graph.TenantId }
                $Context.Stage = 'Entra'
            }
            if (Test-PrinterSearchTarget -Context $Context) {
                Start-PrinterSearchStage -Context $Context
                $continued = $true
            }
            elseif (-not $script:PrinterWindowClosed) { Set-FooterStatus 'Search result discarded because the input changed. Find the device again.' }
        }
    }
    catch { Set-PrinterSearchFailure -Context $Context -Message $_.Exception.Message }
    finally {
        if (-not $continued) {
            $Context.Credential = $null
            if (-not $script:PrinterWindowClosed) {
                $InventoryProgress.Visibility = [System.Windows.Visibility]::Collapsed
                Set-Busy $false
            }
        }
    }
}

function Start-PrinterSearchStage {
    param($Context)
    $Context.NextStage = $null
    $request = @{
        Kind = 'Search'; Stage = $Context.Stage; SearchText = $Context.SearchText; ADServer = $ADServer
        Credential = $Context.Credential; AllowCredentialRetry = -not $Context.CredentialRetried; Graph = $Context.Graph
        AdSessionModule = (Join-Path $ToolRoot 'Core\SupportTools.AdSession.psm1')
        GraphModule = (Join-Path $ToolRoot 'Core\SupportTools.Graph.psm1')
        Functions = (Get-PrinterReadFunctionSources -Kind Search)
    }
    $InventoryProgress.Visibility = [System.Windows.Visibility]::Visible
    Set-FooterStatus ("Searching {0} for {1}..." -f $(if ($Context.Stage -eq 'AD') { 'Active Directory' } else { 'Intune / Entra' }), $Context.SearchText)
    $null = Start-SupportToolsBackgroundRead -Dispatcher $window.Dispatcher -State $script:PrinterReadState `
        -Worker ${function:Invoke-PrinterQueryRead} -Arguments @($request) -Context $Context `
        -OnSuccess { param($Results, $Context) Complete-PrinterSearchRead -Results $Results -Context $Context } `
        -OnError { param($Failure, $Context) Set-PrinterSearchFailure -Context $Context -Message $Failure.Exception.Message } `
        -OnProgress {
            param($Entry, $Context)
            if (Test-PrinterSearchTarget -Context $Context) { Write-Log $Entry.Message $Entry.Level }
        } -OnFinished { param($Context) Complete-PrinterSearchStage -Context $Context }
    Set-Busy $true -AllowClose
}

function Start-DeviceSearch {
    if ($global:IsBusy -or $script:PrinterReadState.Operation -or $script:PrinterWindowClosed) { return }
    $computer = $ComputerNameBox.Text.Trim().ToUpper()
    if ([string]::IsNullOrWhiteSpace($computer)) {
        [System.Windows.MessageBox]::Show("Please enter a computer name.", "Missing Info", "OK", "Warning") | Out-Null
        return
    }

    $context = @{ SearchText = $computer; Stage = 'AD'; NextStage = $null; Credential = $null; CredentialRetried = $false; Graph = $null }
    $started = $false
    Set-Busy $true
    $global:CurrentDevice = $null
    $global:CurrentLocalCredential = $null
    $global:RemoteInventory = @()
    $global:RemoteWriteActionsAvailable = $false
    $global:DirectRemoteWriteStatus = "Not tested"
    $global:ScheduledTaskWriteStatus = "Not tested"
    $global:LastInventoryMethod = ""
    $InventoryGrid.ItemsSource = $null
    $RemoteAccessText.Text = "Not tested"
    $DeviceNameText.Text = $computer
    $DeviceSourceText.Text = 'Searching...'
    $DeviceTypeText.Text = ''; $DeviceAdminText.Text = ''; $DeviceReachabilityText.Text = ''
    $InventoryMethodText.Text = 'No inventory loaded yet.'; $InventoryCountText.Text = ''
    try {
        Write-Log ("Searching Active Directory ELCORP for {0}." -f $computer)
        $context.Credential = Get-RiversideADReadCredential
        if (-not (Test-PrinterSearchTarget -Context $context)) { return }
        Start-PrinterSearchStage -Context $context
        $started = $true
    }
    catch { Set-PrinterSearchFailure -Context $context -Message $_.Exception.Message }
    finally {
        if (-not $started) {
            $context.Credential = $null
            if (-not $script:PrinterWindowClosed) { $InventoryProgress.Visibility = [System.Windows.Visibility]::Collapsed; Set-Busy $false }
        }
    }
}

function Complete-PrinterAccessRead {
    param($Results, $Context)
    if (-not (Test-PrinterInventoryTarget -Context $Context)) {
        Set-FooterStatus 'Access result discarded because the target changed. Test access again.'
        return
    }
    if ($Results.Count -ne 1 -or $Results[0].State -ne 'Access' -or -not $Results[0].Diagnostic) { throw 'The access worker returned an invalid response.' }
    $diag = $Results[0].Diagnostic
    $adminMode = if ($global:IsRunningAsAdmin) { 'Yes' } else { 'No' }
    $RemoteAccessText.Text = 'Running as admin: {0} | Local Mode: No | Target: {1} | WinRM service: {2} | WinRM auth: {3} | C$: {4} | LanmanServer: {5}' -f $adminMode, $Context.Device.Name, $diag.WinRMService, $diag.WinRMAuthentication, $diag.CShare, $diag.LanmanServer
    if ($diag.CShareCategory -eq 'AccessDenied') {
        Write-Log 'C$ read access was denied. Check the target account and applicable share/filesystem permissions; the responsible policy has not been identified.' 'WARNING'
    }
    if ($diag.TrustedHostsHint) {
        Write-Log 'WinRM service is reachable, but local-account authentication failed. Copy the TrustedHosts fix command and run it on the admin computer.' 'WARNING'
    }
    Set-RemoteAccessSummary -BaseText $RemoteAccessText.Text
    Write-Log ("Remote access diagnostic: {0}" -f $RemoteAccessText.Text) 'OK'
    if($script:PrinterHistoryEnabled){Add-PrinterHistory -Operation 'Access Diagnostic' -Target $Context.Device.Name -Outcome Completed}
    Set-FooterStatus 'Remote access test completed.'
}

function Set-PrinterAccessFailure {
    param($Context, [string]$Message)
    if ($script:PrinterWindowClosed) { return }
    if (-not (Test-PrinterInventoryTarget -Context $Context)) { Set-FooterStatus 'Access result discarded because the target changed. Test access again.'; return }
    Write-Log ("Remote access test failed: {0}" -f $Message) 'ERROR'
    if($script:PrinterHistoryEnabled){Add-PrinterHistory -Operation 'Access Diagnostic' -Target $Context.Device.Name -Outcome Failed}
    $RemoteAccessText.Text = 'Failed. See logs.'
    Set-FooterStatus 'Remote access test failed.'
}

function Start-RemoteAccessTest {
    if ($global:IsBusy -or $script:PrinterReadState.Operation -or $script:PrinterWindowClosed) { return }
    if (-not $global:CurrentDevice) {
        [System.Windows.MessageBox]::Show("Validate a target computer first.", "Missing Device", "OK", "Warning") | Out-Null
        return
    }

    $context = @{ Target = $global:CurrentDevice; Device = [pscustomobject]@{
        Name = [string]$global:CurrentDevice.Name; IsLocal = [bool]$global:CurrentDevice.IsLocal
        Reachability = [pscustomobject]@{ WinRM = [bool]$global:CurrentDevice.Reachability.WinRM }
    } }
    $started = $false
    Set-Busy $true
    Set-FooterStatus 'Preparing remote access test...'
    try {
        if ($context.Device.IsLocal) {
            $adminMode = if ($global:IsRunningAsAdmin) { "Yes" } else { "No" }
            $localAccess = if ($global:IsRunningAsAdmin) { "Current session is elevated" } else { "Read-only; local changes require an elevated session" }
            $RemoteAccessText.Text = "Running as admin: {0} | Local Mode: Yes | Target: {1} | {2}" -f $adminMode, $global:CurrentDevice.Name, $localAccess
            Write-Log ("Local Mode access confirmed. Target computer: {0}; Running as admin: {1}; WinRM/CIM remote checks skipped." -f $global:CurrentDevice.Name, $adminMode) "OK"
            Set-FooterStatus "Local Mode access confirmed."
            return
        }

        $credential = Get-CurrentDeviceCredential
        if (-not $credential) { throw 'Local admin credential was not provided.' }
        if (-not (Test-PrinterInventoryTarget -Context $context)) {
            if (-not $script:PrinterWindowClosed) { Set-FooterStatus 'Access result discarded because the target changed. Test access again.' }
            return
        }
        $request = @{ Kind = 'Access'; Device = $context.Device; Credential = $credential
            InventoryModule = (Join-Path $ToolRoot 'Core\SupportTools.PrinterRemoteInventory.psm1')
            Functions = (Get-PrinterReadFunctionSources -Kind Access)
        }
        $InventoryProgress.Visibility = [System.Windows.Visibility]::Visible
        Set-FooterStatus ("Testing remote access for {0}..." -f $context.Device.Name)
        $null = Start-SupportToolsBackgroundRead -Dispatcher $window.Dispatcher -State $script:PrinterReadState `
            -Worker ${function:Invoke-PrinterQueryRead} -Arguments @($request) -Context $context `
            -OnSuccess { param($Results, $Context) Complete-PrinterAccessRead -Results $Results -Context $Context } `
            -OnError { param($Failure, $Context) Set-PrinterAccessFailure -Context $Context -Message $Failure.Exception.Message } `
            -OnProgress {
                param($Entry, $Context)
                if (Test-PrinterInventoryTarget -Context $Context) { Write-Log $Entry.Message $Entry.Level }
            } -OnFinished {
                param($Context)
                $InventoryProgress.Visibility = [System.Windows.Visibility]::Collapsed
                Set-Busy $false
            }
        $started = $true
        Set-Busy $true -AllowClose
    }
    catch { Set-PrinterAccessFailure -Context $context -Message $_.Exception.Message }
    finally {
        $credential = $null
        if (-not $started -and -not $script:PrinterWindowClosed) { $InventoryProgress.Visibility = [System.Windows.Visibility]::Collapsed; Set-Busy $false }
    }
}

function Invoke-PrinterInventoryRead {
    param($ModulePath, $Device, $Credential, $Progress)
    $ErrorActionPreference = 'Stop'
    Import-Module -Name $ModulePath -Force -ErrorAction Stop
    $logAction = { param($Message, $Level) $Progress.Enqueue([pscustomobject]@{ Message = $Message; Level = $Level }) }.GetNewClosure()
    if ($Device.IsLocal) {
        Get-LocalPrinterInventory -Device $Device -LogAction $logAction
    }
    else {
        Get-RemotePrinterInventory -Device $Device -Credential $Credential -LogAction $logAction
    }
}

function Test-PrinterInventoryTarget {
    param($Context)
    return (-not $script:PrinterWindowClosed -and
        [object]::ReferenceEquals($global:CurrentDevice, $Context.Target) -and
        $global:CurrentDevice.Name -eq $Context.Device.Name -and
        $global:CurrentDevice.IsLocal -eq $Context.Device.IsLocal)
}

function Set-PrinterInventoryFailure {
    param([string]$Message)
    $global:RemoteWriteActionsAvailable = $false
    $global:LastInventoryMethod = ''
    $global:DirectRemoteWriteStatus = 'Not tested'
    $global:ScheduledTaskWriteStatus = 'Not tested'
    Set-RemoteAccessSummary -BaseText $RemoteAccessText.Text -InventoryStatus 'Unavailable'
    Write-Log ("Remote inventory failed: {0}" -f $Message) 'ERROR'
    if($script:PrinterHistoryEnabled){Add-PrinterHistory -Operation Inventory -Target $(if($global:CurrentDevice){$global:CurrentDevice.Name}else{''}) -Outcome Failed}
    Set-FooterStatus 'Remote inventory failed.'
}

function Complete-PrinterInventoryRead {
    param($Results, $Context)
    if (-not (Test-PrinterInventoryTarget -Context $Context)) {
        Set-FooterStatus 'Inventory result discarded because the target changed. Load inventory again.'
        return
    }
    if ($Results.Count -ne 1 -or -not $Results[0].Method -or -not $Results[0].PSObject.Properties['Items']) {
        throw 'The inventory worker returned an invalid response.'
    }
    $result = $Results[0]
    if ($Context.Device.IsLocal) {
        $global:RemoteWriteActionsAvailable = $global:IsRunningAsAdmin
        $global:DirectRemoteWriteStatus = if ($global:IsRunningAsAdmin) { 'Local Mode' } else { 'Requires elevation' }
        $global:ScheduledTaskWriteStatus = 'Not needed'
        if (-not $global:IsRunningAsAdmin) {
            Write-Log 'Local inventory is available, but local printer changes require an authorized elevated session.' 'WARNING'
        }
    }
    else {
        $global:RemoteWriteActionsAvailable = ($result.Method -like 'WinRM*')
        $global:DirectRemoteWriteStatus = 'Not tested'
        $global:ScheduledTaskWriteStatus = 'Not tested'
        if (-not $global:RemoteWriteActionsAvailable) {
            Write-Log 'Inventory loaded, but remote write actions are disabled because the working method was not WinRM/authenticated write path.' 'WARNING'
        }
    }
    $global:LastInventoryMethod = $result.Method
    $items = @(Add-CatalogMatchToInventory -Items @($result.Items))
    $global:RemoteInventory = @($items)
    $InventoryGrid.ItemsSource = $null
    Set-DataGridItemsSource -Grid $InventoryGrid -Items @($global:RemoteInventory)
    Update-SelectedPrinterDetails
    $InventoryMethodText.Text = 'Connection method: {0}' -f $result.Method
    $InventoryCountText.Text = '{0} printer(s)' -f $global:RemoteInventory.Count
    Set-RemoteAccessSummary -BaseText $RemoteAccessText.Text -InventoryStatus 'Available'
    Write-Log ("Inventory loaded through {0}. Printers found: {1}." -f $result.Method, $global:RemoteInventory.Count) 'OK'
    if($script:PrinterHistoryEnabled){Add-PrinterHistory -Operation Inventory -Target $Context.Device.Name -Outcome Read}
    Set-FooterStatus 'Printer inventory loaded.'
}

function Start-InventoryLoad {
    if ($global:IsBusy -or $script:PrinterReadState.Operation -or $script:PrinterWindowClosed) { return }
    if (-not $global:CurrentDevice) {
        [System.Windows.MessageBox]::Show("Validate a target computer first.", "Missing Device", "OK", "Warning") | Out-Null
        return
    }

    # Capture the target before a modal credential dialog can dispatch more events.
    $context = @{ Target = $global:CurrentDevice; Device = [pscustomobject]@{ Name = [string]$global:CurrentDevice.Name; IsLocal = [bool]$global:CurrentDevice.IsLocal } }
    $started = $false
    Set-Busy $true
    Set-FooterStatus 'Preparing printer inventory...'
    try {
        $credential = $null
        if ($context.Device.IsLocal) {
            Write-Log ("Local Mode enabled for {0}. LAPS, WinRM remote, and CIM remote are skipped." -f $context.Device.Name)
        }
        else {
            $credential = Get-CurrentDeviceCredential
            if (-not $credential) { throw 'Local admin credential was not provided.' }
        }
        if (-not (Test-PrinterInventoryTarget -Context $context)) { return }
        $InventoryProgress.Visibility = [System.Windows.Visibility]::Visible
        Set-FooterStatus ("Loading printer inventory for {0}..." -f $context.Device.Name)
        $null = Start-SupportToolsBackgroundRead -Dispatcher $window.Dispatcher -State $script:PrinterReadState `
            -Worker ${function:Invoke-PrinterInventoryRead} `
            -Arguments @((Join-Path $ToolRoot 'Core\SupportTools.PrinterRemoteInventory.psm1'), $context.Device, $credential) -Context $context `
            -OnSuccess { param($Results, $Context) Complete-PrinterInventoryRead -Results $Results -Context $Context } `
            -OnProgress {
                param($Entry, $Context)
                if (Test-PrinterInventoryTarget -Context $Context) { Write-Log $Entry.Message $Entry.Level }
            } -OnError {
                param($Failure, $Context)
                if (Test-PrinterInventoryTarget -Context $Context) { Set-PrinterInventoryFailure -Message $Failure.Exception.Message }
            } -OnFinished {
                param($Context)
                $InventoryProgress.Visibility = [System.Windows.Visibility]::Collapsed
                Set-Busy $false
            }
        $started = $true
        Set-Busy $true -AllowClose
    }
    catch {
        if (-not $script:PrinterWindowClosed) { Set-PrinterInventoryFailure -Message $_.Exception.Message }
    }
    finally {
        $credential = $null
        if (-not $started -and -not $script:PrinterWindowClosed) {
            $InventoryProgress.Visibility = [System.Windows.Visibility]::Collapsed
            Set-Busy $false
        }
    }
}

function Get-ObjectValue {
    param(
        [object]$Object,
        [string]$Name
    )
    if (-not $Object) { return "" }
    $property = $Object.PSObject.Properties[$Name]
    if ($property) { return [string]$property.Value }
    return ""
}

function Get-SelectedPrinterDetailsText {
    $row = $InventoryGrid.SelectedItem
    if (-not $row) {
        return "Select a printer to view catalog match, sharing, default, and IP status details."
    }

    $lines = @(
        "Printer: $(Get-ObjectValue $row 'PrinterName')",
        "Driver: $(Get-ObjectValue $row 'DriverName')",
        "Port: $(Get-ObjectValue $row 'PortName')",
        "Port IP: $(Get-ObjectValue $row 'PortIPAddress')",
        "Status: $(Get-ObjectValue $row 'PrinterStatus')",
        "Shared: $(Get-ObjectValue $row 'Shared') | Default: $(Get-ObjectValue $row 'Default')",
        "Catalog match: $(Get-ObjectValue $row 'CatalogMatch')",
        "Catalog printer: $(Get-ObjectValue $row 'CatalogPrinter')",
        "Catalog IP: $(Get-ObjectValue $row 'CatalogIP')",
        "Catalog model: $(Get-ObjectValue $row 'CatalogBrand') $(Get-ObjectValue $row 'CatalogModel')",
        "Catalog status: $(Get-ObjectValue $row 'CatalogStatus')",
        "IP match: $(Get-ObjectValue $row 'IPMatch')"
    )
    return ($lines -join "`r`n")
}

function Get-SelectedPrinterSummaryText {
    $row = $InventoryGrid.SelectedItem
    if (-not $row) {
        return "Select a printer to enable actions. Double-click or right-click > Details for full details."
    }

    $printerName = Get-ObjectValue $row 'PrinterName'
    $portIp = Get-ObjectValue $row 'PortIPAddress'
    $portName = Get-ObjectValue $row 'PortName'
    $ipMatch = Get-ObjectValue $row 'IPMatch'

    $connectionText = $portIp
    if ([string]::IsNullOrWhiteSpace($connectionText)) {
        $connectionText = $portName
    }
    if ([string]::IsNullOrWhiteSpace($connectionText)) {
        $connectionText = "No TCP/IP port"
    }

    if ([string]::IsNullOrWhiteSpace($ipMatch)) {
        return "Selected: $printerName | $connectionText"
    }

    return "Selected: $printerName | $connectionText | $ipMatch"
}

function Update-SelectedPrinterDetails {
    if ($SelectedPrinterDetailsText) {
        $SelectedPrinterDetailsText.Text = Get-SelectedPrinterSummaryText
    }
    Update-ActionButtons
}

function Show-SelectedPrinterDetails {
    if (-not $InventoryGrid.SelectedItem) {
        [System.Windows.MessageBox]::Show("Select a printer first.", "Printer Details", "OK", "Information") | Out-Null
        return
    }
    [System.Windows.MessageBox]::Show((Get-SelectedPrinterDetailsText), "Selected Printer Details", "OK", "Information") | Out-Null
}

function Update-ActionButtons {
    $hasDevice = [bool]$global:CurrentDevice
    $selected = if ($InventoryGrid) { $InventoryGrid.SelectedItem } else { $null }
    $hasSelected = [bool]$selected
    $isTcpIp = Test-PrinterRowIsTcpIp -Row $selected
    $canUseActions = (-not $global:IsBusy -and $hasDevice)
    $canWriteActions = ($canUseActions -and [bool]$global:RemoteWriteActionsAvailable)

    if ($AddPrinterFromCatalogButton) { $AddPrinterFromCatalogButton.IsEnabled = $canUseActions }
    if ($UpdateIpPortButton) { $UpdateIpPortButton.IsEnabled = ($canWriteActions -and $isTcpIp) }
    if ($RemoveSelectedPrinterButton) { $RemoveSelectedPrinterButton.IsEnabled = ($canWriteActions -and $hasSelected) }
    if ($TestSelectedPrinterButton) { $TestSelectedPrinterButton.IsEnabled = ($canUseActions -and $isTcpIp) }
    if ($OpenPrinterQueueButton) { $OpenPrinterQueueButton.IsEnabled = ($canUseActions -and $hasSelected) }
    if ($ExportInventoryButton) { $ExportInventoryButton.IsEnabled = ($canUseActions -and -not [string]::IsNullOrWhiteSpace([string]$global:LastInventoryMethod)) }
    if ($CopyCwListPrintersButton) { $CopyCwListPrintersButton.IsEnabled = ($canUseActions -and -not $global:CurrentDevice.IsLocal) }
    if ($CopyCwRemovePrinterButton) { $CopyCwRemovePrinterButton.IsEnabled = ($canUseActions -and $hasSelected -and -not $global:CurrentDevice.IsLocal) }
    if ($CopyCwUpdateIpButton) { $CopyCwUpdateIpButton.IsEnabled = ($canUseActions -and $isTcpIp -and -not $global:CurrentDevice.IsLocal) }
    if ($RefreshInventoryButton) { $RefreshInventoryButton.IsEnabled = $canUseActions }

    if ($script:MenuUpdate) { $script:MenuUpdate.IsEnabled = ($canWriteActions -and $isTcpIp) }
    if ($script:MenuRemove) { $script:MenuRemove.IsEnabled = ($canWriteActions -and $hasSelected) }
    if ($script:MenuTestPrinter) { $script:MenuTestPrinter.IsEnabled = ($canUseActions -and $isTcpIp) }
    if ($script:MenuQueue) { $script:MenuQueue.IsEnabled = ($canUseActions -and $hasSelected) }
    if ($script:MenuTestPage) { $script:MenuTestPage.IsEnabled = ($canUseActions -and $hasSelected) }
    $userPrintingButton = $window.FindName('UserPrintingButton')
    if ($userPrintingButton) { $userPrintingButton.IsEnabled = ($canUseActions -and $hasSelected) }
    if ($script:MenuUserPrinting) { $script:MenuUserPrinting.IsEnabled = ($canUseActions -and $hasSelected) }
    if ($script:MenuDetails) { $script:MenuDetails.IsEnabled = $hasSelected }
}

function Select-PrinterContextRow {
    param([object]$Source)
    if ($global:IsBusy -or $script:PrinterWritePending -or $script:PrinterReadState.Operation -or $script:PrinterWriteState.Operation -or $script:PrinterWindowClosed) { return $false }
    $node = $Source
    while ($node -is [System.Windows.DependencyObject] -and $node -ne $InventoryGrid) {
        if ($node -is [System.Windows.Controls.DataGridRow]) {
            $owner = [System.Windows.Controls.ItemsControl]::ItemsControlFromItemContainer($node)
            if (-not [object]::ReferenceEquals($owner, $InventoryGrid) -or -not $node.Item -or
                [object]::ReferenceEquals($node.Item, [System.Windows.Data.CollectionView]::NewItemPlaceholder)) { break }
            $InventoryGrid.UnselectAll()
            $InventoryGrid.SelectedItem = $node.Item
            $InventoryGrid.CurrentItem = $node.Item
            Update-ActionButtons
            return $true
        }
        if ($node -is [System.Windows.ContentElement]) {
            $parent = [System.Windows.ContentOperations]::GetParent($node)
            if (-not $parent -and $node -is [System.Windows.FrameworkContentElement]) { $parent = $node.Parent }
            $node = $parent
        }
        elseif ($node -is [System.Windows.Media.Visual] -or $node -is [System.Windows.Media.Media3D.Visual3D]) {
            $node = [System.Windows.Media.VisualTreeHelper]::GetParent($node)
        }
        else { $node = [System.Windows.LogicalTreeHelper]::GetParent($node) }
    }
    # Empty grid/header space must not target the previously selected printer.
    $InventoryGrid.UnselectAll()
    Update-ActionButtons
    return $false
}

function Set-PrinterActionStatus {
    param([hashtable]$Status)
    $global:DirectRemoteWriteStatus = $Status.DirectRemoteWriteStatus
    $global:ScheduledTaskWriteStatus = $Status.ScheduledTaskWriteStatus
    $global:RemoteWriteActionsAvailable = $Status.RemoteWriteActionsAvailable
    Set-RemoteAccessSummary -BaseText $RemoteAccessText.Text -InventoryStatus 'Available'
}

function New-PrinterActionContext {
    param([object]$Row, [ValidateSet('UpdateIp', 'RemovePrinter')][string]$Action)
    if (-not $global:CurrentDevice) { throw 'Validate a target computer first.' }
    $snapshot = [pscustomobject]@{
        PrinterName = Get-ObjectValue $Row 'PrinterName'
        PortName = Get-ObjectValue $Row 'PortName'
        PortIPAddress = Get-ObjectValue $Row 'PortIPAddress'
        DriverName = Get-ObjectValue $Row 'DriverName'
        Default = Get-ObjectValue $Row 'Default'
        CatalogPrinter = Get-ObjectValue $Row 'CatalogPrinter'
        CatalogIP = Get-ObjectValue $Row 'CatalogIP'
    }
    if ([string]::IsNullOrWhiteSpace($snapshot.PrinterName)) { throw 'Select a named printer first.' }
    return @{
        Target = $global:CurrentDevice
        Device = [pscustomobject]@{ Name = [string]$global:CurrentDevice.Name; IsLocal = [bool]$global:CurrentDevice.IsLocal }
        OriginalRow = $Row; Row = $snapshot; Action = $Action; Refresh = $false; Submitted = $false
    }
}

function Test-PrinterActionInput {
    param($Context)
    if (-not (Test-PrinterInventoryTarget -Context $Context)) { return $false }
    foreach ($name in @('PrinterName', 'PortName', 'PortIPAddress', 'DriverName', 'Default', 'CatalogPrinter', 'CatalogIP')) {
        if ((Get-ObjectValue $Context.OriginalRow $name) -cne (Get-ObjectValue $Context.Row $name)) { return $false }
    }
    return $true
}

function Get-PrinterWriteFunctionSources {
    $sources = @{}
    foreach ($name in @('Invoke-PrinterActionTransport', 'Invoke-PrinterActionViaPSSession', 'Invoke-PrinterRemoveViaScheduledTask', 'Invoke-PrinterActionViaCim', 'Invoke-LocalPrinterAction', 'Test-RunningAsAdministrator')) {
        $sources[$name] = (Get-Command -Name $name -CommandType Function -ErrorAction Stop).Definition
    }
    return $sources
}

function Invoke-PrinterWriteWorker {
    param($Request, $Progress)
    $ErrorActionPreference = 'Stop'
    $status = @{
        DirectRemoteWriteStatus = $Request.Status.DirectRemoteWriteStatus
        ScheduledTaskWriteStatus = $Request.Status.ScheduledTaskWriteStatus
        RemoteWriteActionsAvailable = $Request.Status.RemoteWriteActionsAvailable
    }
    $log = { param($Message, $Level) $Progress.Enqueue([pscustomobject]@{ Kind = 'Log'; Message = $Message; Level = $Level }) }.GetNewClosure()
    $publish = {
        param($Status)
        $Progress.Enqueue([pscustomobject]@{ Kind = 'Status'; Status = @{
            DirectRemoteWriteStatus = $Status.DirectRemoteWriteStatus
            ScheduledTaskWriteStatus = $Status.ScheduledTaskWriteStatus
            RemoteWriteActionsAvailable = $Status.RemoteWriteActionsAvailable
        } })
    }.GetNewClosure()
    try {
        Import-Module $Request.InventoryModule -Force -ErrorAction Stop
        foreach ($name in $Request.Functions.Keys) {
            Set-Item -Path ("Function:\{0}" -f $name) -Value ([scriptblock]::Create($Request.Functions[$name]))
        }
        $result = Invoke-PrinterActionTransport -Device $Request.Device -Credential $Request.Credential -Action $Request.Action -Arguments $Request.Arguments -Status $status -LogAction $log -OnStatus $publish
        return [pscustomobject]@{ Succeeded = $true; Result = $result; Status = $status; Message = '' }
    }
    catch { return [pscustomobject]@{ Succeeded = $false; Result = $null; Status = $status; Message = $_.Exception.Message } }
    finally { $Request.Credential = $null }
}

function Set-PrinterWriteFailure {
    param($Context, [string]$Message)
    $InventoryProgress.Visibility = [System.Windows.Visibility]::Collapsed
    if (-not (Test-PrinterInventoryTarget -Context $Context)) {
        if (-not $script:PrinterWindowClosed) {
            $state = if ($Context.Submitted) { 'could not be confirmed' } else { 'was not submitted because the target changed' }
            Set-FooterStatus ("Printer change for {0} {1}. Reload that computer's inventory before retrying." -f $Context.Device.Name, $state)
        }
        return
    }
    $label = if ($Context.Action -eq 'RemovePrinter') { 'Printer removal' } else { 'Printer update' }
    Write-Log ("{0} failed on {1}: {2}" -f $label, $Context.Device.Name, $Message) 'ERROR'
    if($script:PrinterHistoryEnabled){Add-PrinterHistory -Operation $Context.Action -Target $Context.Device.Name -Printer $Context.Row.PrinterName -Outcome $(if($Context.Submitted){'Unconfirmed'}else{'Failed'})}
    if ($Context.Submitted -and -not $Context.Device.IsLocal) {
        if ($Context.Action -eq 'RemovePrinter') {
            $global:RemoteWriteActionsAvailable = $false
            try { $global:LastConnectWiseRemoveCommand = Get-ConnectWiseRemovePrinterCommand -Printer $Context.Row }
            catch { $global:LastConnectWiseRemoveCommand = '' }
        }
        else {
            try { $global:LastConnectWiseUpdateIpCommand = Get-ConnectWiseUpdateIpCommand -PrinterName $Context.Row.PrinterName -ExpectedPort $Context.Row.PortName -NewIp $Context.NewIp }
            catch { $global:LastConnectWiseUpdateIpCommand = '' }
        }
        Set-RemoteAccessSummary -BaseText $RemoteAccessText.Text -InventoryStatus 'Available'
        Write-Log 'ConnectWise fallback is available. Reload inventory before retrying: a failed response does not undo a change already sent.' 'WARNING'
    }
    $state = if ($Context.Submitted) { 'could not be confirmed' } else { 'was not submitted' }
    $nextStep = if ($Context.Submitted) { 'Reload inventory before retrying. A change may already have been applied.' } else { 'No printer change was submitted. Check the input or sign-in and confirm the action again.' }
    Set-FooterStatus ("{0} {1}." -f $label, $state)
    [System.Windows.MessageBox]::Show(("{0} {1} on {2}.`r`n{3}`r`n`r`n{4}" -f $label, $state, $Context.Device.Name, $Message, $nextStep), 'Printer Change Failed', 'OK', 'Warning') | Out-Null
}

function Complete-PrinterWrite {
    param($Results, $Context)
    $InventoryProgress.Visibility = [System.Windows.Visibility]::Collapsed
    if (-not (Test-PrinterInventoryTarget -Context $Context)) {
        if (-not $script:PrinterWindowClosed) { Set-FooterStatus ("Printer change result belongs to {0}. Reload that computer's inventory to verify it." -f $Context.Device.Name) }
        return
    }
    if ($Results.Count -ne 1 -or -not $Results[0].PSObject.Properties['Succeeded']) { throw 'The printer-change worker returned an invalid response.' }
    $response = $Results[0]
    Set-PrinterActionStatus -Status $response.Status
    if (-not $response.Succeeded) { Set-PrinterWriteFailure -Context $Context -Message $response.Message; return }
    $result = $response.Result
    $expectedStatus = if ($Context.Action -eq 'RemovePrinter') { 'Removed' } else { 'Updated' }
    if (-not $result.Method -or -not $result.Result -or $result.Result.Status -ne $expectedStatus -or $result.Result.PrinterName -cne $Context.Row.PrinterName) { throw 'The printer-change worker did not confirm the requested printer change.' }
    if ($Context.Action -eq 'UpdateIp' -and $result.Result.NewPort -ne $Context.NewIp) { throw 'The printer-change worker did not confirm the requested port.' }
    if ($result.Result.PSObject.Properties['Debug']) { Write-RemoteActionDebugLog -Debug $result.Result.Debug }
    $label = if ($Context.Action -eq 'RemovePrinter') { 'Printer removal' } else { 'Printer update' }
    Write-Log ("{0} completed through {1} on {2}: {3}." -f $label, $result.Method, $Context.Device.Name, $Context.Row.PrinterName) 'OK'
    if ($Context.Action -eq 'UpdateIp') {
        Write-Log ("{0}: {1} -> {2}." -f $result.Result.PrinterName, $result.Result.OldPort, $result.Result.NewPort) 'OK'
    }
    else {
        Write-Log ("Removed printer '{0}' from port '{1}'. Driver and port were not removed." -f $result.Result.PrinterName, $result.Result.OldPort) 'OK'
    }
    Set-FooterStatus ("{0} completed." -f $label)
    if($script:PrinterHistoryEnabled){Add-PrinterHistory -Operation $Context.Action -Target $Context.Device.Name -Printer $Context.Row.PrinterName -Outcome Completed}
    $Context.Refresh = $true
    [System.Windows.MessageBox]::Show(("{0} completed successfully through {1}." -f $label, $result.Method), 'Printer Management', 'OK', 'Information') | Out-Null
}

function Start-PrinterWrite {
    param($Context)
    if ($script:PrinterWriteState.Operation) { return }
    $started = $false
    $credential = $null
    try {
        if (-not (Test-PrinterActionInput -Context $Context)) { throw 'The confirmed computer or printer changed. Reload inventory and confirm the action again.' }
        if ($Context.Device.IsLocal) {
            if (-not (Test-RunningAsAdministrator)) { throw 'Changing local printers requires an authorized elevated Printer Management session.' }
        }
        else {
            $credential = Get-CurrentDeviceCredential
            if (-not $credential) { throw 'Local admin credential was not provided.' }
        }
        if (-not (Test-PrinterActionInput -Context $Context)) { throw 'The confirmed computer or printer changed during sign-in. Reload inventory and confirm the action again.' }
        $request = @{
            Device = $Context.Device; Action = $Context.Action; Credential = $credential
            Arguments = if ($Context.Action -eq 'RemovePrinter') { @($Context.Row.PrinterName) } else { @($Context.Row.PrinterName, $Context.Row.PortName, $Context.NewIp) }
            InventoryModule = (Join-Path $ToolRoot 'Core\SupportTools.PrinterRemoteInventory.psm1')
            Functions = (Get-PrinterWriteFunctionSources)
            Status = @{ DirectRemoteWriteStatus = $global:DirectRemoteWriteStatus; ScheduledTaskWriteStatus = $global:ScheduledTaskWriteStatus; RemoteWriteActionsAvailable = $global:RemoteWriteActionsAvailable }
        }
        $InventoryProgress.Visibility = [System.Windows.Visibility]::Visible
        Set-FooterStatus ("Applying printer change on {0}..." -f $Context.Device.Name)
        # BeginInvoke can submit a change even if dispatcher setup subsequently fails.
        $Context.Submitted = $true
        $null = Start-SupportToolsBackgroundRead -Dispatcher $window.Dispatcher -State $script:PrinterWriteState -Worker ${function:Invoke-PrinterWriteWorker} -Arguments @($request) -Context $Context `
            -OnSuccess { param($Results, $Context) Complete-PrinterWrite -Results $Results -Context $Context } `
            -OnError { param($Failure, $Context) Set-PrinterWriteFailure -Context $Context -Message $Failure.Exception.Message } `
            -OnProgress {
                param($Entry, $Context)
                if (Test-PrinterInventoryTarget -Context $Context) {
                    if ($Entry.Kind -eq 'Status') { Set-PrinterActionStatus -Status $Entry.Status }
                    else { Write-Log $Entry.Message $Entry.Level }
                }
            } -OnFinished {
                param($Context)
                $script:PrinterWritePending = $false
                $InventoryProgress.Visibility = [System.Windows.Visibility]::Collapsed
                Set-Busy $false
                if ($Context.Refresh -and (Test-PrinterInventoryTarget -Context $Context)) { Start-InventoryLoad }
            }
        $started = $true
    }
    catch { Set-PrinterWriteFailure -Context $Context -Message $_.Exception.Message }
    finally {
        $credential = $null
        if (-not $started) {
            $script:PrinterWritePending = $false
            $InventoryProgress.Visibility = [System.Windows.Visibility]::Collapsed
            Set-Busy $false
        }
    }
}

function Start-UpdateIpPort {
    if ($global:IsBusy -or $script:PrinterWritePending -or $script:PrinterReadState.Operation -or $script:PrinterWindowClosed) { return }
    $row = $InventoryGrid.SelectedItem
    if (-not $row) {
        [System.Windows.MessageBox]::Show("Select a printer first.", "Update IP / Port", "OK", "Warning") | Out-Null
        return
    }
    if (-not (Test-PrinterRowIsTcpIp -Row $row)) {
        [System.Windows.MessageBox]::Show("Only local TCP/IP printers can be updated. Virtual, USB, WSD, shared, and non-TCP ports are blocked.", "Update IP / Port", "OK", "Warning") | Out-Null
        return
    }
    try { $context = New-PrinterActionContext -Row $row -Action UpdateIp }
    catch { [System.Windows.MessageBox]::Show($_.Exception.Message, 'Printer Update', 'OK', 'Warning') | Out-Null; return }
    $handedOff = $false
    $script:PrinterWritePending = $true
    try {
        Set-Busy $true
        $newIp = Show-UpdateIpPortDialog -Row $context.Row
        if ([string]::IsNullOrWhiteSpace($newIp)) { return }
        if ($newIp -eq $context.Row.PortIPAddress) {
            [System.Windows.MessageBox]::Show("The new IP is the same as the current IP. No change is needed.", "Update IP / Port", "OK", "Information") | Out-Null
            return
        }
        $context.NewIp = $newIp
        $message = @(
            "Update printer on $($context.Device.Name)?", "",
            "Printer: $($context.Row.PrinterName)",
            "Current port: $($context.Row.PortName)",
            "Current IP: $($context.Row.PortIPAddress)",
            "New IP / port: $newIp", "", "The old port will not be removed."
        ) -join "`r`n"
        $confirm = [System.Windows.MessageBox]::Show($message, "Confirm Printer Update", "YesNo", "Question")
        if ($confirm -ne [System.Windows.MessageBoxResult]::Yes) { return }
        Write-Log ("Updating printer '{0}' from '{1}' / '{2}' to '{3}'." -f $context.Row.PrinterName, $context.Row.PortName, $context.Row.PortIPAddress, $newIp)
        Start-PrinterWrite -Context $context
        $handedOff = $true
    }
    catch { Set-PrinterWriteFailure -Context $context -Message $_.Exception.Message }
    finally {
        if (-not $handedOff) { $script:PrinterWritePending = $false; Set-Busy $false }
    }
}

function Start-RemoveSelectedPrinter {
    if ($global:IsBusy -or $script:PrinterWritePending -or $script:PrinterReadState.Operation -or $script:PrinterWindowClosed) { return }
    $row = $InventoryGrid.SelectedItem
    if (-not $row) {
        [System.Windows.MessageBox]::Show("Select a printer first.", "Remove Printer", "OK", "Warning") | Out-Null
        return
    }
    try { $context = New-PrinterActionContext -Row $row -Action RemovePrinter }
    catch { [System.Windows.MessageBox]::Show($_.Exception.Message, 'Printer Removal', 'OK', 'Warning') | Out-Null; return }
    $handedOff = $false
    $script:PrinterWritePending = $true
    try {
        Set-Busy $true
        $messageLines = @(
            "Remove this printer from $($context.Device.Name)?", "",
            "Printer: $($context.Row.PrinterName)",
            "Driver: $($context.Row.DriverName)",
            "Port: $($context.Row.PortName)"
        )
        if ($context.Row.Default -eq "True") { $messageLines += ""; $messageLines += "Warning: this is the default printer." }
        $messageLines += ""; $messageLines += "The driver and printer port will not be removed."
        $confirm = [System.Windows.MessageBox]::Show(($messageLines -join "`r`n"), "Confirm Printer Removal", "YesNo", "Warning")
        if ($confirm -ne [System.Windows.MessageBoxResult]::Yes) { return }
        Write-Log ("Removing printer '{0}' on {1}. Driver and port will not be removed." -f $context.Row.PrinterName, $context.Device.Name) 'WARNING'
        Start-PrinterWrite -Context $context
        $handedOff = $true
    }
    catch { Set-PrinterWriteFailure -Context $context -Message $_.Exception.Message }
    finally {
        if (-not $handedOff) { $script:PrinterWritePending = $false; Set-Busy $false }
    }
}

function Get-AddPrinterValidationResult {
    param([object]$CatalogRow, [object]$DriverEntry, [object]$ReviewEntry)
    $blocked = $false
    $blockReason = ""
    $warnings = New-Object System.Collections.Generic.List[string]
    $ip = [string]$CatalogRow.IP
    if ([string]::IsNullOrWhiteSpace($ip) -or $ip -eq "-") {
        $blocked = $true
        $blockReason = "Printer has no IP address in the catalog. Cannot add as a TCP/IP printer."
    } elseif (-not (Test-IPv4Address -Value $ip)) {
        $blocked = $true
        $blockReason = "IP '$ip' is not a valid IPv4 address."
    }
    if (-not $blocked -and -not $DriverEntry) {
        $blocked = $true
        $blockReason = "No driver catalog entry found for $($CatalogRow.BRAND)|$($CatalogRow.MODEL). Review the driver catalog."
    }
    if (-not $blocked -and $DriverEntry) {
        if ($DriverEntry.InstallReady -ne "Yes") {
            $blocked = $true
            $blockReason = "Driver is not InstallReady (InstallReady = '$($DriverEntry.InstallReady)'). Review the driver catalog before proceeding."
        }
        if (-not $blocked -and $DriverEntry.Status -in @("ReviewRequired", "ProbableFamily")) {
            [void]$warnings.Add("Driver status is '$($DriverEntry.Status)'. This driver requires testing/review before production install.")
        }
        if (-not $blocked -and $DriverEntry.Confidence -eq "Low") {
            [void]$warnings.Add("Driver confidence is Low. Verify the package matches this printer model.")
        }
    }
    # Approval from DriverCatalog.review.csv
    $approvalStatus = "Not found"
    $isInstallAllowed = $false
    $isTestInstallAllowed = $false
    if ($ReviewEntry) {
        $approvalStatus = [string]$ReviewEntry.Approval
        if (-not $blocked -and $approvalStatus -eq "Approved") {
            $isInstallAllowed = $true
        } elseif (-not $blocked -and $approvalStatus -eq "TestRequired") {
            $isTestInstallAllowed = $true
            [void]$warnings.Add("Driver is not yet approved. TEST INSTALL only — install on a test machine and mark as Approved in DriverCatalog.review.csv after successful validation.")
        } elseif (-not $blocked) {
            [void]$warnings.Add("Driver approval status is '$approvalStatus'. Installation blocked until status is Approved.")
        }
    } else {
        if (-not $blocked) {
            $isTestInstallAllowed = $true
            [void]$warnings.Add("No entry found in DriverCatalog.review.csv. TEST INSTALL only — install on a test machine and manually add an Approved entry after successful validation.")
        }
    }
    return [pscustomobject]@{
        IsBlocked            = $blocked
        BlockReason          = $blockReason
        Warnings             = @($warnings)
        IsInstallAllowed     = $isInstallAllowed
        IsTestInstallAllowed = $isTestInstallAllowed
        ApprovalStatus       = $approvalStatus
    }
}

function Show-AddPrinterCatalogDialog {
    $dialog = New-Object System.Windows.Window
    $dialog.Title = "Add Printer - Select from Catalog"
    $dialog.Width = 860; $dialog.Height = 520
    $dialog.MinWidth = 700; $dialog.MinHeight = 400
    $dialog.ResizeMode = "CanResizeWithGrip"
    $dialog.WindowStartupLocation = "CenterOwner"
    $dialog.ShowInTaskbar = $false; $dialog.Background = "#F3F5F7"
    if ($window) { $dialog.Owner = $window }

    $outer = New-Object System.Windows.Controls.Grid
    $outer.Margin = New-Object System.Windows.Thickness(14)
    $dialog.Content = $outer
    foreach ($h in @("Auto","Auto","*","Auto")) {
        $outer.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition -Property @{ Height = $h }))
    }

    $titleBlock = New-Object System.Windows.Controls.TextBlock
    $titleBlock.Text = "Select a printer from the catalog"
    $titleBlock.FontSize = 16; $titleBlock.FontWeight = "SemiBold"; $titleBlock.Foreground = "#243447"
    $titleBlock.Margin = New-Object System.Windows.Thickness(0,0,0,10)
    [System.Windows.Controls.Grid]::SetRow($titleBlock, 0); [void]$outer.Children.Add($titleBlock)

    $filterPanel = New-Object System.Windows.Controls.WrapPanel
    $filterPanel.Margin = New-Object System.Windows.Thickness(0,0,0,8)
    [System.Windows.Controls.Grid]::SetRow($filterPanel, 1); [void]$outer.Children.Add($filterPanel)

    $filterLabel = New-Object System.Windows.Controls.TextBlock
    $filterLabel.Text = "Filter: "; $filterLabel.VerticalAlignment = "Center"
    $filterLabel.Foreground = "#5A6673"; $filterLabel.Margin = New-Object System.Windows.Thickness(0,0,6,0)
    [void]$filterPanel.Children.Add($filterLabel)

    $filterBox = New-Object System.Windows.Controls.TextBox
    $filterBox.Width = 280; $filterBox.Height = 28
    $filterBox.Padding = New-Object System.Windows.Thickness(6,3,6,3)
    $filterBox.Margin = New-Object System.Windows.Thickness(0,0,16,0)
    [void]$filterPanel.Children.Add($filterBox)

    $onlyWorkingCheck = New-Object System.Windows.Controls.CheckBox
    $onlyWorkingCheck.Content = "Working only"; $onlyWorkingCheck.IsChecked = $true
    $onlyWorkingCheck.VerticalAlignment = "Center"; $onlyWorkingCheck.Margin = New-Object System.Windows.Thickness(0,0,16,0)
    [void]$filterPanel.Children.Add($onlyWorkingCheck)

    $countLabel = New-Object System.Windows.Controls.TextBlock
    $countLabel.VerticalAlignment = "Center"; $countLabel.Foreground = "#5A6673"; $countLabel.FontSize = 12
    [void]$filterPanel.Children.Add($countLabel)

    $dataGrid = New-Object System.Windows.Controls.DataGrid
    $dataGrid.AutoGenerateColumns = $false; $dataGrid.IsReadOnly = $true; $dataGrid.CanUserAddRows = $false
    $dataGrid.SelectionMode = "Single"; $dataGrid.AlternatingRowBackground = "#F8FAFC"
    $dataGrid.GridLinesVisibility = "Horizontal"; $dataGrid.BorderBrush = "#D9E0E7"
    [System.Windows.Controls.Grid]::SetRow($dataGrid, 2); [void]$outer.Children.Add($dataGrid)

    foreach ($colDef in @(
        @{ H="PRINTER"; B="PRINTER"; W=80 },
        @{ H="LOCATION"; B="LOCATION"; W=120 },
        @{ H="IP"; B="IP"; W=115 },
        @{ H="BRAND"; B="BRAND"; W=100 },
        @{ H="MODEL"; B="MODEL"; Star=$true },
        @{ H="STATUS"; B="STATUS"; W=80 }
    )) {
        $col = New-Object System.Windows.Controls.DataGridTextColumn
        $col.Header = $colDef.H
        $col.Binding = New-Object System.Windows.Data.Binding($colDef.B)
        if ($colDef.Star) {
            $col.Width = New-Object System.Windows.Controls.DataGridLength(1, [System.Windows.Controls.DataGridLengthUnitType]::Star)
        } else {
            $col.Width = [double]$colDef.W
        }
        [void]$dataGrid.Columns.Add($col)
    }

    $btnPanel = New-Object System.Windows.Controls.StackPanel
    $btnPanel.Orientation = "Horizontal"; $btnPanel.HorizontalAlignment = "Right"
    $btnPanel.Margin = New-Object System.Windows.Thickness(0,10,0,0)
    [System.Windows.Controls.Grid]::SetRow($btnPanel, 3); [void]$outer.Children.Add($btnPanel)

    $okButton = New-Object System.Windows.Controls.Button
    $okButton.Content = "SELECT"; $okButton.Width = 100; $okButton.Height = 32
    $okButton.Margin = New-Object System.Windows.Thickness(0,0,8,0); $okButton.IsEnabled = $false
    [void]$btnPanel.Children.Add($okButton)

    $cancelButton = New-Object System.Windows.Controls.Button
    $cancelButton.Content = "Cancel"; $cancelButton.Width = 82; $cancelButton.Height = 32; $cancelButton.IsCancel = $true
    [void]$btnPanel.Children.Add($cancelButton)

    $state = @{ SelectedRow = $null }

    $applyFilter = {
        $filterText = $filterBox.Text.Trim()
        $workingOnly = $onlyWorkingCheck.IsChecked -eq $true
        $filtered = @($global:PrinterCatalog | Where-Object {
            $r = $_
            (([string]::IsNullOrWhiteSpace($filterText)) -or
                ([string]$r.PRINTER).IndexOf($filterText, [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                ([string]$r.LOCATION).IndexOf($filterText, [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                ([string]$r.BRAND).IndexOf($filterText, [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                ([string]$r.MODEL).IndexOf($filterText, [StringComparison]::OrdinalIgnoreCase) -ge 0) -and
            ((-not $workingOnly) -or ([string]$r.STATUS -eq "Working"))
        })
        Set-DataGridItemsSource -Grid $dataGrid -Items $filtered
        $countLabel.Text = "{0} printer(s)" -f $filtered.Count
        $okButton.IsEnabled = $false
        $state.SelectedRow = $null
    }

    $filterBox.Add_TextChanged($applyFilter)
    $onlyWorkingCheck.Add_Checked($applyFilter)
    $onlyWorkingCheck.Add_Unchecked($applyFilter)

    $dataGrid.Add_SelectionChanged({
        $state.SelectedRow = $dataGrid.SelectedItem
        $okButton.IsEnabled = [bool]$state.SelectedRow
    })
    $dataGrid.Add_MouseDoubleClick({
        if ($state.SelectedRow) { $dialog.DialogResult = $true; $dialog.Close() }
    })
    $okButton.Add_Click({
        if ($state.SelectedRow) { $dialog.DialogResult = $true; $dialog.Close() }
    })
    $cancelButton.Add_Click({ $dialog.DialogResult = $false; $dialog.Close() })
    $dialog.Add_ContentRendered({
        $dialog.Topmost = $true
        $dialog.Activate() | Out-Null
        $dialog.Topmost = $false
        $dialog.Activate() | Out-Null
        & $applyFilter
    })

    $result = $dialog.ShowDialog()
    if ($result -eq $true -and $state.SelectedRow) { return $state.SelectedRow }
    return $null
}

function Show-AddPrinterPreviewDialog {
    param([object]$CatalogRow, [object]$DriverEntry, [object]$ReviewEntry, [object]$Validation)

    $dialog = New-Object System.Windows.Window
    $dialog.Title = "Add Printer - Preview"
    $dialog.Width = 680; $dialog.Height = 640
    $dialog.MinWidth = 560; $dialog.MinHeight = 500
    $dialog.ResizeMode = "CanResizeWithGrip"
    $dialog.WindowStartupLocation = "CenterOwner"
    $dialog.ShowInTaskbar = $false; $dialog.Background = "#F3F5F7"
    if ($window) { $dialog.Owner = $window }

    $scroll = New-Object System.Windows.Controls.ScrollViewer
    $scroll.VerticalScrollBarVisibility = "Auto"
    $dialog.Content = $scroll

    $stack = New-Object System.Windows.Controls.StackPanel
    $stack.Margin = New-Object System.Windows.Thickness(18)
    $scroll.Content = $stack

    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.Text = "Add Printer - Preview"; $tb.FontSize = 18; $tb.FontWeight = "SemiBold"; $tb.Foreground = "#243447"
    $tb.Margin = New-Object System.Windows.Thickness(0,0,0,12)
    [void]$stack.Children.Add($tb)

    $banner = New-Object System.Windows.Controls.Border
    $banner.CornerRadius = New-Object System.Windows.CornerRadius(4)
    $banner.Padding = New-Object System.Windows.Thickness(10,8,10,8)
    $banner.Margin = New-Object System.Windows.Thickness(0,0,0,10)
    $bannerText = New-Object System.Windows.Controls.TextBlock
    $bannerText.TextWrapping = "Wrap"; $bannerText.FontWeight = "SemiBold"
    $banner.Child = $bannerText
    if ($Validation.IsBlocked) {
        $banner.Background = "#FDECEA"; $banner.BorderBrush = "#C62828"
        $banner.BorderThickness = New-Object System.Windows.Thickness(1)
        $bannerText.Foreground = "#B71C1C"
        $bannerText.Text = "BLOCKED: " + $Validation.BlockReason
    } elseif ($Validation.IsInstallAllowed) {
        $banner.Background = "#E8F5E9"; $banner.BorderBrush = "#388E3C"
        $banner.BorderThickness = New-Object System.Windows.Thickness(1)
        $bannerText.Foreground = "#1B5E20"
        $bannerText.Text = "Driver approved. Ready to install remotely."
    } elseif ($Validation.IsTestInstallAllowed) {
        $banner.Background = "#FFF3E0"; $banner.BorderBrush = "#E65100"
        $banner.BorderThickness = New-Object System.Windows.Thickness(1)
        $bannerText.Foreground = "#BF360C"
        $bannerText.Text = "TEST INSTALL ONLY: This driver is not yet approved for production. Install on a test machine to validate, then mark as Approved in DriverCatalog.review.csv."
    } elseif ($Validation.Warnings.Count -gt 0) {
        $banner.Background = "#FFF8E1"; $banner.BorderBrush = "#F9A825"
        $banner.BorderThickness = New-Object System.Windows.Thickness(1)
        $bannerText.Foreground = "#E65100"
        $bannerText.Text = "WARNING: " + ($Validation.Warnings -join " | ")
    } else {
        $banner.Background = "#FFF8E1"; $banner.BorderBrush = "#F9A825"
        $banner.BorderThickness = New-Object System.Windows.Thickness(1)
        $bannerText.Foreground = "#E65100"
        $bannerText.Text = "Installation not available for this printer/driver combination."
    }
    [void]$stack.Children.Add($banner)

    # Printer info section
    $printerBorder = New-Object System.Windows.Controls.Border
    $printerBorder.Background = "#FFFFFF"; $printerBorder.BorderBrush = "#D9E0E7"
    $printerBorder.BorderThickness = New-Object System.Windows.Thickness(1)
    $printerBorder.CornerRadius = New-Object System.Windows.CornerRadius(4)
    $printerBorder.Padding = New-Object System.Windows.Thickness(12); $printerBorder.Margin = New-Object System.Windows.Thickness(0,0,0,10)
    $printerStack = New-Object System.Windows.Controls.StackPanel; $printerBorder.Child = $printerStack
    $ph = New-Object System.Windows.Controls.TextBlock; $ph.Text = "Catalog Printer"
    $ph.FontWeight = "SemiBold"; $ph.Foreground = "#243447"; $ph.Margin = New-Object System.Windows.Thickness(0,0,0,8)
    [void]$printerStack.Children.Add($ph)
    foreach ($f in @(
        @{ L="Printer ID"; V=[string]$CatalogRow.PRINTER },
        @{ L="Location"; V=[string]$CatalogRow.LOCATION },
        @{ L="IP"; V=[string]$CatalogRow.IP },
        @{ L="Brand"; V=[string]$CatalogRow.BRAND },
        @{ L="Model"; V=[string]$CatalogRow.MODEL },
        @{ L="Status"; V=[string]$CatalogRow.STATUS }
    )) {
        $row = New-Object System.Windows.Controls.DockPanel; $row.Margin = New-Object System.Windows.Thickness(0,2,0,2)
        $lbl = New-Object System.Windows.Controls.TextBlock
        $lbl.Text = "$($f.L):"; $lbl.Foreground = "#5A6673"; $lbl.FontSize = 12; $lbl.Width = 90; $lbl.VerticalAlignment = "Top"
        [System.Windows.Controls.DockPanel]::SetDock($lbl, "Left"); [void]$row.Children.Add($lbl)
        $val = New-Object System.Windows.Controls.TextBlock
        $val.Text = $f.V; $val.FontWeight = "SemiBold"; $val.Foreground = "#243447"; $val.FontSize = 12; $val.TextWrapping = "Wrap"
        [void]$row.Children.Add($val); [void]$printerStack.Children.Add($row)
    }
    [void]$stack.Children.Add($printerBorder)

    # Driver info section
    $driverBorder = New-Object System.Windows.Controls.Border
    $driverBorder.Background = "#FFFFFF"; $driverBorder.BorderBrush = "#D9E0E7"
    $driverBorder.BorderThickness = New-Object System.Windows.Thickness(1)
    $driverBorder.CornerRadius = New-Object System.Windows.CornerRadius(4)
    $driverBorder.Padding = New-Object System.Windows.Thickness(12); $driverBorder.Margin = New-Object System.Windows.Thickness(0,0,0,10)
    $driverStack = New-Object System.Windows.Controls.StackPanel; $driverBorder.Child = $driverStack
    $dh = New-Object System.Windows.Controls.TextBlock; $dh.Text = "Driver Catalog Entry"
    $dh.FontWeight = "SemiBold"; $dh.Foreground = "#243447"; $dh.Margin = New-Object System.Windows.Thickness(0,0,0,8)
    [void]$driverStack.Children.Add($dh)
    if ($DriverEntry) {
        foreach ($f in @(
            @{ L="Package folder"; V=[string]$DriverEntry.PackageFolder },
            @{ L="INF path"; V=[string]$DriverEntry.InfPath },
            @{ L="Driver name"; V=[string]$DriverEntry.DriverName },
            @{ L="Status"; V=[string]$DriverEntry.Status },
            @{ L="Confidence"; V=[string]$DriverEntry.Confidence },
            @{ L="InstallReady"; V=[string]$DriverEntry.InstallReady },
            @{ L="Approval"; V=$Validation.ApprovalStatus },
            @{ L="Notes"; V=[string]$DriverEntry.Notes }
        )) {
            $row = New-Object System.Windows.Controls.DockPanel; $row.Margin = New-Object System.Windows.Thickness(0,2,0,2)
            $lbl = New-Object System.Windows.Controls.TextBlock
            $lbl.Text = "$($f.L):"; $lbl.Foreground = "#5A6673"; $lbl.FontSize = 12; $lbl.Width = 120; $lbl.VerticalAlignment = "Top"
            [System.Windows.Controls.DockPanel]::SetDock($lbl, "Left"); [void]$row.Children.Add($lbl)
            $val = New-Object System.Windows.Controls.TextBlock
            $val.Text = $f.V; $val.FontWeight = "SemiBold"; $val.FontSize = 12; $val.TextWrapping = "Wrap"
            $val.Foreground = if ($f.L -eq "Approval" -and $f.V -eq "Approved") { "#1B5E20" } elseif ($f.L -eq "Approval") { "#C62828" } else { "#243447" }
            [void]$row.Children.Add($val); [void]$driverStack.Children.Add($row)
        }
    } else {
        $noEntry = New-Object System.Windows.Controls.TextBlock
        $noEntry.Text = "No driver catalog entry found for $($CatalogRow.BRAND)|$($CatalogRow.MODEL)."
        $noEntry.Foreground = "#C62828"; $noEntry.FontWeight = "SemiBold"
        [void]$driverStack.Children.Add($noEntry)
    }
    [void]$stack.Children.Add($driverBorder)

    $noteText = New-Object System.Windows.Controls.TextBlock
    $noteText.Foreground = "#5A6673"; $noteText.FontSize = 12; $noteText.TextWrapping = "Wrap"
    $noteText.Margin = New-Object System.Windows.Thickness(0,0,0,12)
    $noteText.Text = if ($Validation.IsInstallAllowed) {
        "Driver approved. Click INSTALL REMOTELY to install on $($global:CurrentDevice.Name)."
    } elseif ($Validation.IsTestInstallAllowed) {
        "Driver not yet approved. Click TEST INSTALL to install on a test machine only. Do not use for production until the driver is marked Approved in DriverCatalog.review.csv."
    } else {
        "Preview only. Installation is not available for this driver/approval combination."
    }
    [void]$stack.Children.Add($noteText)

    $state = @{ Action = "Close" }

    $btnRow = New-Object System.Windows.Controls.StackPanel
    $btnRow.Orientation = "Horizontal"; $btnRow.HorizontalAlignment = "Right"

    if ($Validation.IsInstallAllowed) {
        $installBtn = New-Object System.Windows.Controls.Button
        $installBtn.Content = "INSTALL REMOTELY"; $installBtn.Height = 34
        $installBtn.Padding = New-Object System.Windows.Thickness(16,0,16,0)
        $installBtn.Margin = New-Object System.Windows.Thickness(0,0,10,0)
        $installBtn.Background = "#1565C0"; $installBtn.Foreground = "#FFFFFF"; $installBtn.FontWeight = "SemiBold"
        $installBtn.Add_Click({ $state.Action = "Install"; $dialog.DialogResult = $true; $dialog.Close() })
        [void]$btnRow.Children.Add($installBtn)
    } elseif ($Validation.IsTestInstallAllowed) {
        $testBtn = New-Object System.Windows.Controls.Button
        $testBtn.Content = "TEST INSTALL"; $testBtn.Height = 34
        $testBtn.Padding = New-Object System.Windows.Thickness(16,0,16,0)
        $testBtn.Margin = New-Object System.Windows.Thickness(0,0,10,0)
        $testBtn.Background = "#BF360C"; $testBtn.Foreground = "#FFFFFF"; $testBtn.FontWeight = "SemiBold"
        $testBtn.Add_Click({ $state.Action = "TestInstall"; $dialog.DialogResult = $true; $dialog.Close() })
        [void]$btnRow.Children.Add($testBtn)
    }

    $closeBtn = New-Object System.Windows.Controls.Button
    $closeBtn.Content = "Close"; $closeBtn.Width = 82; $closeBtn.Height = 34; $closeBtn.IsCancel = $true
    $closeBtn.Add_Click({ $state.Action = "Close"; $dialog.DialogResult = $false; $dialog.Close() })
    [void]$btnRow.Children.Add($closeBtn)
    [void]$stack.Children.Add($btnRow)

    $dialog.Add_ContentRendered({
        $dialog.Topmost = $true
        $dialog.Activate() | Out-Null
        $dialog.Topmost = $false
        $dialog.Activate() | Out-Null
    })
    $dialog.ShowDialog() | Out-Null
    return $state.Action
}



function Show-AddPrinterInstallConfirmDialog {
    param(
        [object]$Device,
        [string]$PrinterName,
        [string]$IP,
        [string]$DriverName,
        [string]$InfPath,
        [string]$PackageFolder,
        [string]$Approval,
        [bool]$IsTestInstall = $false
    )

    $dialog = New-Object System.Windows.Window
    $dialog.Title = if ($IsTestInstall) { "Confirm Test Installation" } else { "Confirm Printer Installation" }
    $dialog.Width = 600; $dialog.Height = 500
    $dialog.MinWidth = 520; $dialog.MinHeight = 440
    $dialog.ResizeMode = "CanResizeWithGrip"
    $dialog.WindowStartupLocation = "CenterOwner"
    $dialog.ShowInTaskbar = $false; $dialog.Background = "#F3F5F7"
    if ($window) { $dialog.Owner = $window }

    $scroll = New-Object System.Windows.Controls.ScrollViewer
    $scroll.VerticalScrollBarVisibility = "Auto"
    $dialog.Content = $scroll

    $stack = New-Object System.Windows.Controls.StackPanel
    $stack.Margin = New-Object System.Windows.Thickness(18)
    $scroll.Content = $stack

    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.Text = "Confirm Installation"; $tb.FontSize = 18; $tb.FontWeight = "SemiBold"; $tb.Foreground = "#243447"
    $tb.Margin = New-Object System.Windows.Thickness(0,0,0,14)
    [void]$stack.Children.Add($tb)

    $warnBanner = New-Object System.Windows.Controls.Border
    $warnBanner.BorderThickness = New-Object System.Windows.Thickness(1)
    $warnBanner.CornerRadius = New-Object System.Windows.CornerRadius(4)
    $warnBanner.Padding = New-Object System.Windows.Thickness(10,8,10,8); $warnBanner.Margin = New-Object System.Windows.Thickness(0,0,0,12)
    $warnText = New-Object System.Windows.Controls.TextBlock
    $warnText.TextWrapping = "Wrap"; $warnText.FontSize = 12
    if ($IsTestInstall) {
        $warnBanner.Background = "#FDECEA"; $warnBanner.BorderBrush = "#C62828"
        $warnText.Foreground = "#B71C1C"; $warnText.FontWeight = "SemiBold"
        $warnText.Text = "WARNING: This driver is NOT approved for production use. This is a TEST INSTALLATION ONLY. Install on a test machine only. Do not deploy to production until this driver is marked Approved in DriverCatalog.review.csv."
    } else {
        $warnBanner.Background = "#FFF8E1"; $warnBanner.BorderBrush = "#F9A825"
        $warnText.Foreground = "#E65100"
        $warnText.Text = "This will install the printer driver and create a new printer on the target computer. Review the details below before confirming."
    }
    $warnBanner.Child = $warnText
    [void]$stack.Children.Add($warnBanner)

    if ($Device.IsLocal -and -not (Test-RunningAsAdministrator)) {
        $approvalText = New-Object System.Windows.Controls.TextBlock
        $approvalText.Text = 'Windows will request administrator approval for this installation. Printer Management will stay open with your current Windows identity.'
        $approvalText.TextWrapping = 'Wrap'; $approvalText.Margin = New-Object System.Windows.Thickness(0,0,0,12)
        [void]$stack.Children.Add($approvalText)
    }

    $detailBorder = New-Object System.Windows.Controls.Border
    $detailBorder.Background = "#FFFFFF"; $detailBorder.BorderBrush = "#D9E0E7"
    $detailBorder.BorderThickness = New-Object System.Windows.Thickness(1)
    $detailBorder.CornerRadius = New-Object System.Windows.CornerRadius(4)
    $detailBorder.Padding = New-Object System.Windows.Thickness(12); $detailBorder.Margin = New-Object System.Windows.Thickness(0,0,0,14)
    $detailStack = New-Object System.Windows.Controls.StackPanel; $detailBorder.Child = $detailStack
    foreach ($f in @(
        @{ L="Target computer"; V=$Device.Name },
        @{ L="Printer name"; V=$PrinterName },
        @{ L="IP address"; V=$IP },
        @{ L="Port"; V="$IP (TCP 9100)" },
        @{ L="Driver name"; V=$DriverName },
        @{ L="Package folder"; V=$PackageFolder },
        @{ L="INF path"; V=$InfPath },
        @{ L="Approval"; V=$Approval }
    )) {
        $row = New-Object System.Windows.Controls.DockPanel; $row.Margin = New-Object System.Windows.Thickness(0,3,0,3)
        $lbl = New-Object System.Windows.Controls.TextBlock
        $lbl.Text = "$($f.L):"; $lbl.Foreground = "#5A6673"; $lbl.FontSize = 12; $lbl.Width = 130; $lbl.VerticalAlignment = "Top"
        [System.Windows.Controls.DockPanel]::SetDock($lbl, "Left"); [void]$row.Children.Add($lbl)
        $val = New-Object System.Windows.Controls.TextBlock
        $val.Text = [string]$f.V; $val.FontWeight = "SemiBold"; $val.Foreground = "#243447"; $val.FontSize = 12; $val.TextWrapping = "Wrap"
        [void]$row.Children.Add($val); [void]$detailStack.Children.Add($row)
    }
    [void]$stack.Children.Add($detailBorder)

    $btnRow = New-Object System.Windows.Controls.StackPanel
    $btnRow.Orientation = "Horizontal"; $btnRow.HorizontalAlignment = "Right"
    $installBtn = New-Object System.Windows.Controls.Button
    $installBtn.Content = if ($IsTestInstall) { "TEST INSTALL" } else { "INSTALL" }
    $installBtn.Height = 34
    $installBtn.Padding = New-Object System.Windows.Thickness(20,0,20,0)
    $installBtn.Margin = New-Object System.Windows.Thickness(0,0,10,0)
    $installBtn.Background = if ($IsTestInstall) { "#BF360C" } else { "#1565C0" }
    $installBtn.Foreground = "#FFFFFF"; $installBtn.FontWeight = "SemiBold"
    $installBtn.Add_Click({ $dialog.DialogResult = $true; $dialog.Close() })
    $cancelBtn = New-Object System.Windows.Controls.Button
    $cancelBtn.Content = "Cancel"; $cancelBtn.Width = 82; $cancelBtn.Height = 34; $cancelBtn.IsCancel = $true
    $cancelBtn.Add_Click({ $dialog.DialogResult = $false; $dialog.Close() })
    [void]$btnRow.Children.Add($installBtn); [void]$btnRow.Children.Add($cancelBtn)
    [void]$stack.Children.Add($btnRow)

    $dialog.Add_ContentRendered({
        $dialog.Topmost = $true
        $dialog.Activate() | Out-Null
        $dialog.Topmost = $false
        $dialog.Activate() | Out-Null
    })
    $result = $dialog.ShowDialog()
    return ($result -eq $true)
}

function Invoke-PrinterDriverPackageTool {
    param([string]$InfFile)
    $pnpExe = Join-Path $env:SystemRoot 'System32\pnputil.exe'
    # Capture native stderr with the exit code; it is not a PowerShell failure by itself.
    $ErrorActionPreference = 'Continue'
    $output = & $pnpExe /add-driver $InfFile /install 2>&1
    $code = $LASTEXITCODE
    return [pscustomobject]@{ ExitCode = [int]$code; StdOut = ($output | ForEach-Object { [string]$_ }) -join "`n"; StdErr = '' }
}

function Invoke-PrinterInstallTransport {
    param([object]$Device, [pscredential]$Credential, [object]$Info, [scriptblock]$LogAction, [scriptblock]$ProgressAction)
    $ErrorActionPreference = 'Stop'
    $printerName = $Info.PrinterName; $driverName = $Info.DriverName; $ip = $Info.IP; $portName = $Info.IP; $portNumber = 9100
    $packageFolder = $Info.PackageFolder; $infPath = $Info.InfPath; $localSourceFolder = $Info.LocalSourceFolder; $localInfFull = $Info.LocalInfFull
    $sourceType = 'Package'; $packageSignature = $Info.PackageSignature
    function Write-InstallLog { param($Message, $Level = 'INFO') if ($LogAction) { & $LogAction $Message $Level | Out-Null } }
    function Write-InstallProgress { param($Message) if ($ProgressAction) { & $ProgressAction $Message | Out-Null } }
    Write-InstallProgress 'Installing printer and driver...'

        if ($Device.IsLocal) {
            if (-not (Test-RunningAsAdministrator)) { throw 'Installing a local printer driver requires administrator approval on this computer. Use an authorized elevated Printer Management session for this local operation.' }
            Write-InstallLog "Local Mode: installing printer directly." "INFO"
            Write-InstallLog "Checking if printer driver already exists." "INFO"
            $drvPreCheck = Get-PrinterDriver -Name $driverName -ErrorAction SilentlyContinue
            Write-InstallLog ("Driver already installed: {0}." -f $(if ($drvPreCheck) { "Yes" } else { "No" })) "INFO"
            if (-not $drvPreCheck) {
                Write-InstallLog ("Running pnputil: {0}" -f $localInfFull) "INFO"
                $pnpResult = Invoke-PrinterDriverPackageTool -InfFile $localInfFull
                $pnpCode = [int]$pnpResult.ExitCode
                $pnpStdOut = [string]$pnpResult.StdOut
                $pnpStdErr = [string]$pnpResult.StdErr
                Write-InstallLog ("pnputil exit code: {0}" -f $pnpCode) "INFO"
                if (-not [string]::IsNullOrWhiteSpace($pnpStdOut)) { Write-InstallLog ("pnputil stdout: {0}" -f $pnpStdOut.Trim()) "INFO" }
                if (-not [string]::IsNullOrWhiteSpace($pnpStdErr)) { Write-InstallLog ("pnputil stderr: {0}" -f $pnpStdErr.Trim()) "WARNING" }
                $drvAfterPnp = Get-PrinterDriver -Name $driverName -ErrorAction SilentlyContinue
                Write-InstallLog ("Driver available after pnputil: {0}." -f $(if ($drvAfterPnp) { "Yes" } else { "No" })) "INFO"
                if ($pnpCode -ne 0) {
                    if ($drvAfterPnp -or (Test-PnPUtilDriverPackageSuccess -ExitCode $pnpCode -StdOut $pnpStdOut -StdErr $pnpStdErr)) {
                        Write-InstallLog ("pnputil returned exit code {0}, but the driver package was staged successfully. Continuing to Add-PrinterDriver." -f $pnpCode) "WARNING"
                    } else {
                        throw ("pnputil failed.`nDriverName: {0}`nINF: {1}`nExitCode: {2}`nStdOut: {3}`nStdErr: {4}`nCheck target log: C:\Windows\INF\setupapi.dev.log" -f $driverName, $localInfFull, $pnpCode, $pnpStdOut, $pnpStdErr)
                    }
                }
            }
            Write-InstallLog "Adding printer driver." "INFO"
            try {
                Add-PrinterDriver -Name $driverName -ErrorAction Stop
            } catch {
                $drvAddCheck = Get-PrinterDriver -Name $driverName -ErrorAction SilentlyContinue
                Write-InstallLog ("Driver available after Add-PrinterDriver: {0}." -f $(if ($drvAddCheck) { "Yes" } else { "No" })) "INFO"
                if ($drvAddCheck) {
                    Write-InstallLog ("Add-PrinterDriver error ignored - driver is available. Error: {0}" -f $_.Exception.Message) "WARNING"
                } else {
                    throw
                }
            }

            Write-InstallLog "Creating/reusing TCP/IP port." "INFO"
            $existingPort = Get-PrinterPort -Name $portName -ErrorAction SilentlyContinue
            if ($existingPort) {
                Write-InstallLog ("Reusing existing port: {0}" -f $portName) "INFO"
                if ($existingPort.PrinterHostAddress -and $existingPort.PrinterHostAddress -ne $ip) {
                    throw "Port '$portName' already exists but points to a different IP: $($existingPort.PrinterHostAddress). Cannot reuse."
                }
            } else {
                Add-PrinterPort -Name $portName -PrinterHostAddress $ip -PortNumber $portNumber -ErrorAction Stop
                Write-InstallLog ("TCP/IP port created: {0}" -f $portName) "INFO"
            }

            $existing = Get-Printer -Name $printerName -ErrorAction SilentlyContinue
            if ($existing) { throw "PRINTER_EXISTS:Printer already exists on target: $printerName" }

            Write-InstallLog "Adding printer." "INFO"
            Add-Printer -Name $printerName -DriverName $driverName -PortName $portName -ErrorAction Stop

            Write-InstallLog "Verifying installation." "INFO"
            $installed = Get-Printer -Name $printerName -ErrorAction SilentlyContinue
            if (-not $installed) { throw "Verification failed: printer not found after installation." }
            if ($installed.PortName -ne $portName) { throw "Verification failed: PortName mismatch (expected: $portName, got: $($installed.PortName))." }
            if ($installed.DriverName -ne $driverName) { throw 'Verification failed: driver name mismatch.' }
            Write-InstallLog "Add Printer verification OK." "INFO"
            return [pscustomobject]@{ Method = 'Local Mode / PrintManagement'; PrinterName = $installed.Name; DriverName = $installed.DriverName; PortName = $installed.PortName; Status = 'Installed' }
        }
        else {
            # Remote WinRM installation
            $remoteDriverBase  = "C:\ProgramData\EssilorLuxotticaSupportTools\PrinterManagement\Drivers"
            $remoteStagingPath = Join-Path $remoteDriverBase $packageFolder
            $remoteInfFull     = Join-Path $remoteDriverBase $infPath
            $remoteMarkerPath  = Join-Path $remoteDriverBase "$packageFolder.essilorluxottica-driver-source.txt"

            Write-InstallLog ("Remote staging folder: {0}" -f $remoteStagingPath) "INFO"
            Write-InstallLog ("Remote INF path      : {0}" -f $remoteInfFull) "INFO"

            if (-not $Credential) { throw 'Local admin credential was not provided.' }
            try {
                $session = New-PSSession -ComputerName $Device.Name -Credential $Credential -ErrorAction Stop
            }
            catch {
                if ($Device.IsIntuneOnly -and $_.Exception.Message -match 'Access is denied|logon failure|username.*password|authentication failed|password is invalid|System error 5|System error 1326') {
                    $_.Exception.Data['PrinterInstallCredentialRejected'] = $true
                }
                throw
            }
            try {
                # Check if driver already installed - skip copy and pnputil if so
                $drvPreCheck = Invoke-Command -Session $session -ArgumentList $driverName -ScriptBlock {
                    param($dName); return [bool](Get-PrinterDriver -Name $dName -ErrorAction SilentlyContinue)
                }
                Write-InstallLog ("Driver already installed before pnputil: {0}" -f $(if ($drvPreCheck) { "Yes" } else { "No" })) "INFO"

                if ($drvPreCheck) {
                    Write-InstallLog "Driver already installed. Skipping driver package copy and pnputil." "INFO"
                } else {
                    # Marker-based staging validation: only skip copy when source AND INF match
                    $markerInfo = Invoke-Command -Session $session -ArgumentList $remoteMarkerPath, $remoteInfFull -ScriptBlock {
                        param($markerPath, $infPath)
                        $markerExists = Test-Path $markerPath
                        $infExists    = Test-Path $infPath
                        $content      = if ($markerExists) { [string](Get-Content $markerPath -Raw -ErrorAction SilentlyContinue) } else { "" }
                        return [pscustomobject]@{ MarkerFound = $markerExists; InfExists = $infExists; Content = $content }
                    }

                    $expectedMarker = "SourceType=$sourceType`nInfPath=$infPath`nPackageSignature=$packageSignature"
                    $markerContent  = if ($null -ne $markerInfo -and $null -ne $markerInfo.Content) { [string]$markerInfo.Content } else { "" }
                    $markerValid    = $markerInfo.MarkerFound -and ($markerContent.Trim() -eq $expectedMarker.Trim())
                    $needsCopy      = -not ($markerInfo.InfExists -and $markerValid)

                    $markerSourceType = if ($markerInfo.MarkerFound) {
                        (($markerContent -split '\r?\n')[0] -replace 'SourceType=', '').Trim()
                    } else { "N/A" }

                    Write-InstallLog ("Remote marker found      : {0}" -f $(if ($markerInfo.MarkerFound) { "Yes" } else { "No" })) "INFO"
                    Write-InstallLog ("Remote marker source type: {0}" -f $markerSourceType) "INFO"
                    Write-InstallLog ("Recopy required          : {0}" -f $(if ($needsCopy) { "Yes" } else { "No" })) "INFO"

                    if ($needsCopy) {
                        # Never merge a new package into old staging files.
                        if (Invoke-Command -Session $session -ArgumentList $remoteStagingPath -ScriptBlock { param($p); Test-Path $p }) {
                            Write-InstallLog ("Removing stale staged package: {0}" -f $remoteStagingPath) "INFO"
                            Invoke-Command -Session $session -ArgumentList $remoteStagingPath -ScriptBlock {
                                param($p)
                                $base = 'C:\ProgramData\EssilorLuxotticaSupportTools\PrinterManagement\Drivers'
                                $absolute = [IO.Path]::GetFullPath($p)
                                if (-not $absolute.StartsWith($base + '\', [StringComparison]::OrdinalIgnoreCase) -or [IO.Path]::GetDirectoryName($absolute) -ne $base) { throw 'Unsafe printer staging cleanup path.' }
                                if (Test-Path -LiteralPath $absolute) {
                                    $item = Get-Item -LiteralPath $absolute -Force -ErrorAction Stop
                                    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Printer staging cleanup cannot remove a reparse point.' }
                                    $ancestor = [IO.Path]::GetDirectoryName($absolute)
                                    while ($ancestor) {
                                        $parent = Get-Item -LiteralPath $ancestor -Force -ErrorAction Stop
                                        if ($parent.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Printer staging cleanup cannot traverse a reparse point.' }
                                        $ancestor = [IO.Path]::GetDirectoryName($ancestor)
                                    }
                                    Remove-Item -LiteralPath $absolute -Recurse -Force -ErrorAction Stop
                                }
                            }
                        }

                        Invoke-Command -Session $session -ArgumentList $remoteDriverBase -ScriptBlock {
                            param($p); if (-not (Test-Path $p)) { New-Item -ItemType Directory -Path $p -Force | Out-Null }
                        }
                        Write-InstallLog "Copying lean driver package to target." "INFO"
                        Write-InstallProgress "Copying driver package to target..."
                        Copy-Item -LiteralPath $localSourceFolder -Destination $remoteDriverBase -ToSession $session -Recurse -Force

                        $infVerified = Invoke-Command -Session $session -ArgumentList $remoteInfFull -ScriptBlock {
                            param($p); return [bool](Test-Path $p)
                        }
                        if (-not $infVerified) { throw "INF file not found on remote after copy: $remoteInfFull" }
                        Write-InstallLog "Driver files copied and INF verified on target." "INFO"

                        # Write source marker so next install can validate without recopy
                        Invoke-Command -Session $session -ArgumentList $remoteMarkerPath, $expectedMarker -ScriptBlock {
                            param($mPath, $content)
                            $dir = Split-Path -Parent $mPath
                            if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
                            Set-Content -Path $mPath -Value $content -Encoding UTF8
                        }
                        Write-InstallLog "Driver source marker written." "INFO"
                    }

                    # Run pnputil using & operator - handles quoted paths with spaces correctly
                    Write-InstallProgress "Installing driver on target..."
                    Write-InstallLog "pnputil executable    : %SystemRoot%\System32\pnputil.exe" "INFO"
                    Write-InstallLog "pnputil arguments:" "INFO"
                    Write-InstallLog ("  /add-driver") "INFO"
                    Write-InstallLog ("  {0}" -f $remoteInfFull) "INFO"
                    Write-InstallLog ("  /install") "INFO"

                    $pnpResult = Invoke-Command -Session $session -ArgumentList $remoteInfFull -ScriptBlock {
                        param($inf)
                        $pnpExe = Join-Path $env:SystemRoot "System32\pnputil.exe"
                        $output = & $pnpExe /add-driver $inf /install 2>&1
                        $code   = $LASTEXITCODE
                        return [pscustomobject]@{
                            ExitCode   = [int]$code
                            StdOut     = ($output | ForEach-Object { [string]$_ }) -join "`n"
                            StdErr     = ""
                            PnpExePath = $pnpExe
                        }
                    }
                    $pnpCode   = [int]$pnpResult.ExitCode
                    $pnpStdOut = [string]$pnpResult.StdOut
                    $pnpStdErr = [string]$pnpResult.StdErr
                    Write-InstallLog ("pnputil exit code: {0}" -f $pnpCode) "INFO"
                    if (-not [string]::IsNullOrWhiteSpace($pnpStdOut)) { Write-InstallLog ("pnputil stdout: {0}" -f $pnpStdOut.Trim()) "INFO" }
                    if (-not [string]::IsNullOrWhiteSpace($pnpStdErr)) { Write-InstallLog ("pnputil stderr: {0}" -f $pnpStdErr.Trim()) "WARNING" }

                    $drvAfterPnp = Invoke-Command -Session $session -ArgumentList $driverName -ScriptBlock {
                        param($dName); return [bool](Get-PrinterDriver -Name $dName -ErrorAction SilentlyContinue)
                    }
                    Write-InstallLog ("Driver available after pnputil: {0}." -f $(if ($drvAfterPnp) { "Yes" } else { "No" })) "INFO"

                    if ($pnpCode -ne 0) {
                        if ($drvAfterPnp -or (Test-PnPUtilDriverPackageSuccess -ExitCode $pnpCode -StdOut $pnpStdOut -StdErr $pnpStdErr)) {
                            Write-InstallLog ("pnputil returned exit code {0}, but the driver package was staged successfully. Continuing to Add-PrinterDriver." -f $pnpCode) "WARNING"
                        } else {
                            throw ("pnputil failed.`nDriverName: {0}`nINF: {1}`nExitCode: {2}`nStdOut: {3}`nStdErr: {4}`nCheck target log: C:\Windows\INF\setupapi.dev.log" -f $driverName, $remoteInfFull, $pnpCode, $pnpStdOut, $pnpStdErr)
                        }
                    }
                }

                # Add-PrinterDriver, port, printer, verify
                $remoteResult = Invoke-Command -Session $session -ArgumentList $portName, $ip, $portNumber, $driverName, $printerName -ScriptBlock {
                    param($pName, $ipAddr, $pPort, $drvName, $prnName)
                    $ErrorActionPreference = 'Stop'

                    try {
                        Add-PrinterDriver -Name $drvName -ErrorAction Stop
                    } catch {
                        $drvCheck = Get-PrinterDriver -Name $drvName -ErrorAction SilentlyContinue
                        if ($drvCheck) {
                            Write-Host "Add-PrinterDriver error ignored - driver is available: $drvName"
                        } else {
                            throw
                        }
                    }

                    Write-Host "Creating/reusing TCP/IP port: $pName"
                    $existingPort = Get-PrinterPort -Name $pName -ErrorAction SilentlyContinue
                    if ($existingPort) {
                        if ($existingPort.PrinterHostAddress -and $existingPort.PrinterHostAddress -ne $ipAddr) {
                            throw "Port '$pName' already exists but points to a different IP: $($existingPort.PrinterHostAddress)"
                        }
                        Write-Host "Reusing existing port: $pName"
                    } else {
                        Add-PrinterPort -Name $pName -PrinterHostAddress $ipAddr -PortNumber $pPort -ErrorAction Stop
                        Write-Host "TCP/IP port created: $pName"
                    }

                    $existing = Get-Printer -Name $prnName -ErrorAction SilentlyContinue
                    if ($existing) { throw "PRINTER_EXISTS:Printer already exists on target: $prnName" }

                    Write-Host "Adding printer: $prnName"
                    Add-Printer -Name $prnName -DriverName $drvName -PortName $pName -ErrorAction Stop

                    Write-Host "Verifying installation."
                    $installed = Get-Printer -Name $prnName -ErrorAction SilentlyContinue
                    if (-not $installed) { throw "Verification failed: printer not found after installation." }
                    if ($installed.PortName -ne $pName) { throw "Verification failed: PortName mismatch (expected: $pName, got: $($installed.PortName))." }
                    if ($installed.DriverName -ne $drvName) { throw 'Verification failed: driver name mismatch.' }
                    Write-Host "Verification OK."
                    [pscustomobject]@{ PrinterName = $installed.Name; DriverName = $installed.DriverName; PortName = $installed.PortName; Status = 'Installed' }
                }

                Write-InstallLog ("Add Printer remote install steps completed on {0}." -f $Device.Name) "INFO"
                if (-not $remoteResult -or $remoteResult.Status -ne 'Installed') { throw 'Remote installation did not return a verified result.' }
                return [pscustomobject]@{ Method = 'WinRM / PowerShell Remoting'; PrinterName = $remoteResult.PrinterName; DriverName = $remoteResult.DriverName; PortName = $remoteResult.PortName; Status = $remoteResult.Status }
            }
            finally {
                Remove-PSSession -Session $session -ErrorAction SilentlyContinue
            }
        }


}

function Copy-PrinterInstallRecord {
    param([object]$Record)
    if (-not $Record) { return $null }
    $copy = [ordered]@{}
    foreach ($property in $Record.PSObject.Properties) { $copy[$property.Name] = [string]$property.Value }
    return [pscustomobject]$copy
}

function New-PrinterInstallContext {
    param($CatalogRow, $DriverEntry, $ReviewEntry, [bool]$IsTestInstall = $false)
    if (-not $global:CurrentDevice) { throw 'Validate a target computer first.' }
    $catalog = Copy-PrinterInstallRecord $CatalogRow
    $driver = Copy-PrinterInstallRecord $DriverEntry
    $review = Copy-PrinterInstallRecord $ReviewEntry
    $validation = Get-AddPrinterValidationResult -CatalogRow $catalog -DriverEntry $driver -ReviewEntry $review
    if ($validation.IsBlocked) { throw $validation.BlockReason }
    if (($IsTestInstall -and -not $validation.IsTestInstallAllowed) -or (-not $IsTestInstall -and -not $validation.IsInstallAllowed)) { throw 'The selected installation mode is not permitted by the current driver review.' }
    return @{
        Target = $global:CurrentDevice
        Device = [pscustomobject]@{ Name = [string]$global:CurrentDevice.Name; IsLocal = [bool]$global:CurrentDevice.IsLocal; IsIntuneOnly = [bool]$global:CurrentDevice.IsIntuneOnly }
        CatalogRow = $catalog; DriverEntry = $driver; ReviewEntry = $review
        OriginalCatalog = $CatalogRow; OriginalDriver = $DriverEntry; OriginalReview = $ReviewEntry
        DriverRoot = [IO.Path]::GetFullPath($DriverRoot); IsTestInstall = $IsTestInstall
        Ready = $false; Refresh = $false; Submitted = $false; Info = $null; CredentialReference = $null
    }
}

function Test-PrinterInstallInput {
    param($Context)
    if (-not (Test-PrinterInventoryTarget -Context $Context) -or $global:CurrentDevice.IsIntuneOnly -ne $Context.Device.IsIntuneOnly) { return $false }
    if ([IO.Path]::GetFullPath($DriverRoot) -cne $Context.DriverRoot) { return $false }
    foreach ($pair in @(@($Context.OriginalCatalog, $Context.CatalogRow), @($Context.OriginalDriver, $Context.DriverEntry), @($Context.OriginalReview, $Context.ReviewEntry))) {
        if ([bool]$pair[0] -ne [bool]$pair[1]) { return $false }
        if ($pair[1]) {
            foreach ($property in $pair[1].PSObject.Properties) {
                if ((Get-ObjectValue $pair[0] $property.Name) -cne [string]$property.Value) { return $false }
            }
        }
    }
    $driver = Get-SupportToolsDriverCatalogEntry -Entries $global:DriverDraftEntries -Brand $Context.CatalogRow.BRAND -Model $Context.CatalogRow.MODEL
    $review = Get-SupportToolsReviewCatalogEntry -Entries $global:DriverReviewEntries -Brand $Context.CatalogRow.BRAND -Model $Context.CatalogRow.MODEL
    if (-not [object]::ReferenceEquals($driver, $Context.OriginalDriver) -or -not [object]::ReferenceEquals($review, $Context.OriginalReview)) { return $false }
    $validation = Get-AddPrinterValidationResult -CatalogRow $Context.CatalogRow -DriverEntry $Context.DriverEntry -ReviewEntry $Context.ReviewEntry
    return (-not $validation.IsBlocked -and $(if ($Context.IsTestInstall) { $validation.IsTestInstallAllowed } else { $validation.IsInstallAllowed }))
}

function Get-PrinterInstallFunctionSources {
    $sources = @{}
    foreach ($name in @('Get-PrinterInstallPreparation', 'Get-InfPackageMissingSourceFiles', 'Get-DriverPackageSignature', 'Invoke-PrinterInstallTransport', 'Invoke-PrinterDriverPackageTool', 'Test-PnPUtilDriverPackageSuccess', 'Test-RunningAsAdministrator', 'Invoke-PrinterInstallWithLocalApproval')) {
        $sources[$name] = (Get-Command -Name $name -CommandType Function -ErrorAction Stop).Definition
    }
    return $sources
}

function Get-PrinterInstallPreparation {
    param($Request)
    $folder = [string]$Request.DriverEntry.PackageFolder
    $inf = [string]$Request.DriverEntry.InfPath
    $name = [string]$Request.DriverEntry.DriverName
    $rootPath = [IO.Path]::GetFullPath($Request.DriverRoot).TrimEnd('\')
    if ([string]::IsNullOrWhiteSpace($folder) -or $folder.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or $folder -in @('.', '..') -or $folder.TrimEnd(' ', '.') -cne $folder) { throw 'Invalid driver package folder.' }
    if ([string]::IsNullOrWhiteSpace($inf) -or [IO.Path]::IsPathRooted($inf) -or $inf.Contains(':') -or [IO.Path]::GetExtension($inf) -ine '.inf') { throw 'Invalid catalog INF path.' }
    foreach ($segment in ($inf -split '[\\/]')) {
        if ([string]::IsNullOrWhiteSpace($segment) -or $segment.TrimEnd(' ', '.') -cne $segment) { throw 'Invalid catalog INF path segment.' }
    }
    if ([string]::IsNullOrWhiteSpace($name)) { throw 'Driver name is required.' }
    $sourceFolder = [IO.Path]::GetFullPath((Join-Path $rootPath $folder))
    $infFull = [IO.Path]::GetFullPath((Join-Path $rootPath $inf))
    if ([IO.Path]::GetDirectoryName($sourceFolder) -ine $rootPath -or -not $infFull.StartsWith($sourceFolder + '\', [StringComparison]::OrdinalIgnoreCase)) { throw 'Catalog driver paths must remain inside the selected package.' }
    # Derive the fixed installation cache; never accept an arbitrary client source.
    $distributionRoot = Split-Path -Parent (Split-Path -Parent $rootPath)
    if (Test-Path -LiteralPath (Join-Path $distributionRoot 'payload-manifest.json')) {
        Import-Module (Join-Path $distributionRoot 'Core\SupportTools.Distribution.psm1') -ErrorAction Stop
        if ($Request -is [Collections.IDictionary] -and $Request.Contains('Kind') -and $Request.Kind -eq 'Prepare') { $null = Get-SupportToolsPayload -Root $distributionRoot -Name $folder }
        else { $null = Get-SupportToolsPayload -Root $distributionRoot -Name $folder -VerifyOnly }
    }
    if (-not (Test-Path -LiteralPath $sourceFolder -PathType Container)) { throw "Driver package folder not found: $sourceFolder" }
    if (-not (Test-Path -LiteralPath $infFull -PathType Leaf)) { throw "INF file not found: $infFull" }
    $missing = @(Get-InfPackageMissingSourceFiles -InfFile $infFull -PackagePath $sourceFolder)
    if ($missing.Count) { throw ("Driver package is incomplete. Required files missing: {0}" -f ($missing -join ', ')) }
    return [pscustomobject]@{
        PrinterName = ('{0} - {1} {2}' -f $Request.CatalogRow.PRINTER, $Request.CatalogRow.BRAND, $Request.CatalogRow.MODEL)
        IP = [string]$Request.CatalogRow.IP; DriverName = $name; PackageFolder = $folder; InfPath = $inf
        LocalSourceFolder = $sourceFolder; LocalInfFull = $infFull; PackageSignature = (Get-DriverPackageSignature -PackagePath $sourceFolder)
    }
}

function Invoke-PrinterInstallWithLocalApproval {
    param($Request, [scriptblock]$LogAction, [scriptblock]$ProgressAction)
    Import-Module -Name $Request.LocalInstallModule -Force -ErrorAction Stop
    return SupportTools.PrinterLocalInstall\Invoke-PrinterLocalInstallElevation -Request $Request -LogAction $LogAction -ProgressAction $ProgressAction
}

function Invoke-PrinterInstallWorker {
    param($Request, $Progress)
    $ErrorActionPreference = 'Stop'
    $stage = 'Package validation'; $mayHaveChanged = $false
    function Write-Log { param($Message, $Level = 'INFO') $Progress.Enqueue([pscustomobject]@{ Kind = 'Log'; Message = $Message; Level = $Level }) }
    $log = { param($Message, $Level) $Progress.Enqueue([pscustomobject]@{ Kind = 'Log'; Message = $Message; Level = $Level }) }.GetNewClosure()
    $report = { param($Message) $Progress.Enqueue([pscustomobject]@{ Kind = 'Progress'; Message = $Message }) }.GetNewClosure()
    try {
        foreach ($name in $Request.Functions.Keys) { Set-Item -Path ("Function:\{0}" -f $name) -Value ([scriptblock]::Create($Request.Functions[$name])) }
        $Progress.Enqueue([pscustomobject]@{ Kind = 'Progress'; Message = 'Validating printer driver package...' })
        $info = Get-PrinterInstallPreparation -Request $Request
        if ($Request.Kind -eq 'Prepare') { return [pscustomobject]@{ Succeeded = $true; Info = $info; Result = $null; Message = ''; Stage = $stage; CredentialRejected = $false; MayHaveChanged = $false } }
        if ($Request.Kind -ne 'Install') { throw 'Unknown printer installation stage.' }
        foreach ($field in @('PrinterName', 'IP', 'DriverName', 'PackageFolder', 'InfPath', 'LocalSourceFolder', 'LocalInfFull', 'PackageSignature')) {
            if ([string]$info.$field -cne [string]$Request.Info.$field) { throw 'The driver package or installation input changed after confirmation. Select and confirm the package again.' }
        }
        $stage = 'Installation'
        if ($Request.Device.IsLocal -and -not (Test-RunningAsAdministrator)) {
            $result = Invoke-PrinterInstallWithLocalApproval -Request $Request -LogAction $log -ProgressAction $report
        } else {
            $mayHaveChanged = $true
            $result = Invoke-PrinterInstallTransport -Device $Request.Device -Credential $Request.Credential -Info $info -LogAction $log -ProgressAction $report
        }
        return [pscustomobject]@{ Succeeded = $true; Info = $info; Result = $result; Message = ''; Stage = $stage; CredentialRejected = $false; MayHaveChanged = $true }
    }
    catch {
        $rejected = [bool]$_.Exception.Data['PrinterInstallCredentialRejected']
        if ($_.Exception.Data.Contains('PrinterLocalInstallMayHaveChanged')) { $mayHaveChanged = [bool]$_.Exception.Data['PrinterLocalInstallMayHaveChanged'] }
        return [pscustomobject]@{ Succeeded = $false; Info = $null; Result = $null; Message = $_.Exception.Message; Stage = $stage; CredentialRejected = $rejected; MayHaveChanged = ($mayHaveChanged -and -not $rejected) }
    }
    finally { $Request.Credential = $null }
}

function Set-PrinterInstallFailure {
    param($Context, [string]$Message, [bool]$MayHaveChanged = $false)
    $InventoryProgress.Visibility = [System.Windows.Visibility]::Collapsed
    if (-not (Test-PrinterInventoryTarget -Context $Context)) {
        if (-not $script:PrinterWindowClosed) { Set-FooterStatus ("Installation result belongs to {0}. Find that computer again to verify its inventory." -f $Context.Device.Name) }
        return
    }
    $note = if ($MayHaveChanged) { 'Driver files, a driver or a port may already have been created. Reload inventory before retrying; the failure does not undo completed steps.' } else { 'No printer installation was submitted. Review the package, catalog input or sign-in and confirm again.' }
    $title = if ($Message -like 'PRINTER_EXISTS:*') { 'Printer Already Exists' } else { 'Printer Installation Failed' }
    $display = if ($Message -like 'PRINTER_EXISTS:*') { $Message.Substring('PRINTER_EXISTS:'.Length) } else { $Message }
    Write-Log ("Add Printer failed on {0}: {1}" -f $Context.Device.Name, $display) 'ERROR'
    if($script:PrinterHistoryEnabled){Add-PrinterHistory -Operation InstallPrinter -Target $Context.Device.Name -Printer $(if($Context.Info){$Context.Info.PrinterName}else{''}) -Outcome Unconfirmed}
    Write-Log $note 'WARNING'
    Set-FooterStatus 'Printer installation could not be confirmed.'
    [System.Windows.MessageBox]::Show($window, ("{0}`r`n`r`n{1}" -f $display, $note), $title, 'OK', 'Warning') | Out-Null
}

function Complete-PrinterInstallStage {
    param($Results, $Context)
    $InventoryProgress.Visibility = [System.Windows.Visibility]::Collapsed
    if (-not (Test-PrinterInstallInput -Context $Context)) {
        Set-PrinterInstallFailure -Context $Context -Message 'The confirmed computer or catalog entry changed. Find the original computer and reload inventory before retrying.' -MayHaveChanged $Context.Submitted
        return
    }
    if ($Results.Count -ne 1 -or -not $Results[0].PSObject.Properties['Succeeded']) { throw 'The installation worker returned an invalid response.' }
    $response = $Results[0]
    if (-not $response.Succeeded) {
        if ($response.CredentialRejected -and [object]::ReferenceEquals($global:CurrentLocalCredential, $Context.CredentialReference)) {
            $global:CurrentLocalCredential = $null
            Write-Log 'Entra LocalAdmin sign-in failed. Cached credential cleared. Retrieve the current LAPS password and retry.' 'WARNING'
        }
        Set-PrinterInstallFailure -Context $Context -Message $response.Message -MayHaveChanged $response.MayHaveChanged
        return
    }
    if ($Context.Stage -eq 'Prepare') {
        if (-not $response.Info -or -not $response.Info.PackageSignature) { throw 'Package preparation did not return valid installation details.' }
        $Context.Info = $response.Info; $Context.Ready = $true
        return
    }
    $result = $response.Result
    if (-not $result -or $result.Status -ne 'Installed' -or $result.PrinterName -cne $Context.Info.PrinterName -or $result.PortName -ne $Context.Info.IP -or $result.DriverName -ne $Context.Info.DriverName -or -not $result.Method) { throw 'The installation worker did not verify the requested printer, driver and port.' }
    Write-Log ("Add Printer completed successfully: {0}" -f $Context.Info.PrinterName) 'OK'
    if($script:PrinterHistoryEnabled){Add-PrinterHistory -Operation InstallPrinter -Target $Context.Device.Name -Printer $Context.Info.PrinterName -Outcome Completed}
    Set-FooterStatus 'Printer installed successfully.'
    $approvalMode = if ($Context.IsTestInstall) { 'Test install (not approved for production)' } else { 'Approved install' }
    [System.Windows.MessageBox]::Show($window, ("Printer installed successfully.`r`n`r`nTarget computer: {0}`r`nPrinter name: {1}`r`nIP: {2}`r`nDriver name: {3}`r`nPort: {2}`r`nApproval mode: {4}" -f $Context.Device.Name, $Context.Info.PrinterName, $Context.Info.IP, $Context.Info.DriverName, $approvalMode), 'Printer Installed', 'OK', 'Information') | Out-Null
    $Context.Refresh = $true
}

function Start-PrinterInstallWorkerStage {
    param($Context, [ValidateSet('Prepare', 'Install')][string]$Stage, [pscredential]$Credential)
    $Context.Stage = $Stage
    $request = @{ Kind = $Stage; Device = $Context.Device; CatalogRow = $Context.CatalogRow; DriverEntry = $Context.DriverEntry; DriverRoot = $Context.DriverRoot; Info = $Context.Info; Credential = $Credential; Functions = (Get-PrinterInstallFunctionSources); IsTestInstall = $Context.IsTestInstall; LocalInstallModule = (Join-Path $ScriptRoot 'SupportTools.PrinterLocalInstall.psm1') }
    $InventoryProgress.Visibility = [System.Windows.Visibility]::Visible
    if ($Stage -eq 'Install') { $Context.Submitted = $true }
    $null = Start-SupportToolsBackgroundRead -Dispatcher $window.Dispatcher -State $script:PrinterWriteState -Worker ${function:Invoke-PrinterInstallWorker} -Arguments @($request) -Context $Context `
        -OnSuccess { param($Results, $Context) Complete-PrinterInstallStage -Results $Results -Context $Context } `
        -OnError { param($Failure, $Context) Set-PrinterInstallFailure -Context $Context -Message $Failure.Exception.Message -MayHaveChanged $Context.Submitted } `
        -OnProgress {
            param($Entry, $Context)
            if (Test-PrinterInventoryTarget -Context $Context) {
                if ($Entry.Kind -eq 'Log') { Write-Log $Entry.Message $Entry.Level }
                else { Set-FooterStatus $Entry.Message }
            }
        } -OnFinished { param($Context) Finish-PrinterInstallStage -Context $Context }
}

function Finish-PrinterInstallStage {
    param($Context)
    $continued = $false; $credential = $null
    $InventoryProgress.Visibility = [System.Windows.Visibility]::Collapsed
    try {
        if ($Context.Stage -eq 'Prepare' -and $Context.Ready) {
            if (-not (Test-PrinterInstallInput -Context $Context)) { throw 'The computer or catalog input changed during preparation. Select and confirm again.' }
            $info = $Context.Info
            $confirmed = Show-AddPrinterInstallConfirmDialog -Device $Context.Device -PrinterName $info.PrinterName -IP $info.IP -DriverName $info.DriverName -InfPath $info.InfPath -PackageFolder $info.PackageFolder -Approval ([string]$Context.ReviewEntry.Approval) -IsTestInstall $Context.IsTestInstall
            if (-not $confirmed) { Write-Log 'Add Printer install cancelled by user.' 'INFO'; Set-FooterStatus 'Printer installation cancelled before submission.'; return }
            if (-not (Test-PrinterInstallInput -Context $Context)) { throw 'The computer or catalog input changed during confirmation. Select and confirm again.' }
            if (-not $Context.Device.IsLocal) { $credential = Get-CurrentDeviceCredential; if (-not $credential) { throw 'Local admin credential was not provided.' } }
            if (-not (Test-PrinterInstallInput -Context $Context)) { throw 'The computer or catalog input changed during sign-in. Select and confirm again.' }
            $Context.CredentialReference = $credential
            $approvalMode = if ($Context.IsTestInstall) { 'Test install (not approved for production)' } else { 'Approved install' }
            $deviceSource = if ($Context.Device.IsIntuneOnly) { 'Intune / Entra' } else { 'Hybrid / AD' }
            $credentialMode = if ($Context.Device.IsLocal) { if (Test-RunningAsAdministrator) { 'Local process identity' } else { 'Windows UAC approval for local installation' } } elseif ($Context.Device.IsIntuneOnly) { 'Entra LocalAdmin LAPS' } else { 'AD LAPS' }
            Write-Log 'Add Printer install started.' 'INFO'
            Write-Log ("Target computer      : {0}" -f $Context.Device.Name) 'INFO'
            Write-Log ("Device source        : {0}" -f $deviceSource) 'INFO'
            Write-Log ("Credential mode      : {0}" -f $credentialMode) 'INFO'
            Write-Log ("Selected catalog     : {0}" -f $Context.CatalogRow.PRINTER) 'INFO'
            Write-Log ("Driver approval      : {0} | Mode: {1}" -f $Context.ReviewEntry.Approval, $approvalMode) 'INFO'
            Write-Log 'Selected source type : Package' 'INFO'
            Write-Log ("Local source root    : {0}" -f $Context.DriverRoot) 'INFO'
            Write-Log ("Local INF path       : {0}" -f $info.LocalInfFull) 'INFO'
            Write-Log ("Package signature    : {0}" -f $info.PackageSignature) 'INFO'
            Start-PrinterInstallWorkerStage -Context $Context -Stage Install -Credential $credential
            $continued = $true
        }
    }
    catch { Set-PrinterInstallFailure -Context $Context -Message $_.Exception.Message -MayHaveChanged $Context.Submitted }
    finally {
        $credential = $null
        if (-not $continued) {
            $Context.CredentialReference = $null
            $script:PrinterWritePending = $false
            Set-Busy $false
            if ($Context.Refresh -and (Test-PrinterInventoryTarget -Context $Context)) {
                try { Start-InventoryLoad }
                catch {
                    Write-Log ("Printer installation was verified, but inventory refresh failed: {0}" -f $_.Exception.Message) 'WARNING'
                    Set-FooterStatus 'Printer installed. Reload inventory to view the result.'
                }
            }
        }
    }
}

function Start-RemoteAddPrinter {
    param($CatalogRow, $DriverEntry, $ReviewEntry, [bool]$IsTestInstall = $false, $Context)
    if ($script:PrinterWriteState.Operation -or $script:PrinterReadState.Operation -or $script:PrinterWindowClosed) { return }
    if (-not $Context -and ($global:IsBusy -or $script:PrinterWritePending)) { return }
    $started = $false
    try {
        if (-not $Context) { $Context = New-PrinterInstallContext -CatalogRow $CatalogRow -DriverEntry $DriverEntry -ReviewEntry $ReviewEntry -IsTestInstall $IsTestInstall }
        $script:PrinterWritePending = $true
        Set-Busy $true
        if (-not (Test-PrinterInstallInput -Context $Context)) { throw 'The computer or catalog input changed. Select and confirm again.' }
        Start-PrinterInstallWorkerStage -Context $Context -Stage Prepare
        $started = $true
    }
    catch {
        if ($Context) { Set-PrinterInstallFailure -Context $Context -Message $_.Exception.Message }
        else { [System.Windows.MessageBox]::Show($_.Exception.Message, 'Add Printer', 'OK', 'Warning') | Out-Null }
    }
    finally {
        if (-not $started) { $InventoryProgress.Visibility = [System.Windows.Visibility]::Collapsed; $script:PrinterWritePending = $false; Set-Busy $false }
    }
}

function Start-AddPrinterFromCatalog {
    if ($global:IsBusy -or $script:PrinterWritePending -or $script:PrinterReadState.Operation -or $script:PrinterWindowClosed) { return }
    if (-not $global:CurrentDevice) { [System.Windows.MessageBox]::Show('Validate a target computer first.', 'Add Printer', 'OK', 'Warning') | Out-Null; return }
    $target = $global:CurrentDevice
    $name = [string]$target.Name; $local = [bool]$target.IsLocal; $intune = [bool]$target.IsIntuneOnly
    $handedOff = $false
    $script:PrinterWritePending = $true
    try {
        Set-Busy $true
        Write-Log 'Add Printer preview opened.' 'INFO'
        $selectedRow = Show-AddPrinterCatalogDialog
        if (-not $selectedRow) { Write-Log 'Add Printer: catalog selection cancelled.' 'INFO'; return }
        if (-not [object]::ReferenceEquals($global:CurrentDevice, $target) -or $target.Name -ne $name -or $target.IsLocal -ne $local -or $target.IsIntuneOnly -ne $intune) { throw 'The selected computer changed during catalog selection. Find it again before installing.' }
        $driverEntry = Get-SupportToolsDriverCatalogEntry -Entries $global:DriverDraftEntries -Brand $selectedRow.BRAND -Model $selectedRow.MODEL
        $reviewEntry = Get-SupportToolsReviewCatalogEntry -Entries $global:DriverReviewEntries -Brand $selectedRow.BRAND -Model $selectedRow.MODEL
        $validation = Get-AddPrinterValidationResult -CatalogRow $selectedRow -DriverEntry $driverEntry -ReviewEntry $reviewEntry
        Write-Log ('Catalog printer selected: {0} - {1} {2} - IP: {3}.' -f $selectedRow.PRINTER, $selectedRow.BRAND, $selectedRow.MODEL, $selectedRow.IP) 'INFO'
        if ($driverEntry) { Write-Log ("Driver catalog match found: {0} | InstallReady: {1} | Status: {2}." -f $driverEntry.DriverName, $driverEntry.InstallReady, $driverEntry.Status) 'INFO' }
        else { Write-Log ("Driver catalog match NOT found for {0}|{1}." -f $selectedRow.BRAND, $selectedRow.MODEL) 'WARNING' }
        if ($reviewEntry) { Write-Log ("Driver review entry: Approval = {0} | InstallReady = {1}." -f $reviewEntry.Approval, $reviewEntry.InstallReady) 'INFO' }
        else { Write-Log 'Driver review entry not found. Production installation is blocked; existing test-only rules apply.' 'WARNING' }
        foreach ($warning in $validation.Warnings) { Write-Log ("Add Printer warning: {0}" -f $warning) 'WARNING' }
        if ($validation.IsBlocked) { Write-Log ("Add Printer blocked: {0}" -f $validation.BlockReason) 'WARNING' }
        # Capture both modes before the preview can dispatch more events.
        $context = $null
        if ($validation.IsInstallAllowed -or $validation.IsTestInstallAllowed) {
            $context = New-PrinterInstallContext -CatalogRow $selectedRow -DriverEntry $driverEntry -ReviewEntry $reviewEntry -IsTestInstall ([bool]$validation.IsTestInstallAllowed)
        }
        $action = Show-AddPrinterPreviewDialog -CatalogRow $selectedRow -DriverEntry $driverEntry -ReviewEntry $reviewEntry -Validation $validation
        if ($action -notin @('Install', 'TestInstall')) { return }
        if (-not $context -or ($action -eq 'Install' -and -not $validation.IsInstallAllowed) -or ($action -eq 'TestInstall' -and -not $validation.IsTestInstallAllowed)) { throw 'The current driver review does not permit the selected installation mode.' }
        Start-RemoteAddPrinter -Context $context
        $handedOff = $true
    }
    catch { [System.Windows.MessageBox]::Show($_.Exception.Message, 'Add Printer', 'OK', 'Warning') | Out-Null }
    finally { if (-not $handedOff) { $script:PrinterWritePending = $false; Set-Busy $false } }
}


foreach ($box in @($FilterPrinterBox, $FilterLocationBox, $FilterBrandBox, $FilterModelBox)) {
    $box.Add_TextChanged({ Update-CatalogGrid })
}
$FilterStatusCombo.Add_SelectionChanged({ Update-CatalogGrid })
. (Join-Path $ScriptRoot 'PrinterManagement.Features.ps1')
. (Join-Path $ScriptRoot 'PrinterManagement.UserPrinting.ps1')

$ClearCatalogFiltersButton.Add_Click({
    $FilterPrinterBox.Text = ""
    $FilterLocationBox.Text = ""
    $FilterBrandBox.Text = ""
    $FilterModelBox.Text = ""
    $FilterStatusCombo.SelectedIndex = 1
})
$SearchDeviceButton.Add_Click({ Start-DeviceSearch })
$TestAccessButton.Add_Click({ Start-RemoteAccessTest })
$LoadInventoryButton.Add_Click({ Start-InventoryLoad })
if ($RestartSpoolerButton) {
    $RestartSpoolerButton.Add_Click({ Restart-RemotePrintSpooler })
}
if ($TestSelectedPrinterButton) {
    $TestSelectedPrinterButton.Add_Click({ Start-SelectedPrinterDiagnostic })
}
$OpenPrinterQueueButton.Add_Click({ Open-PrinterQueue })
$ExportInventoryButton.Add_Click({ Start-PrinterReportExport Inventory })
$ExportLogsButton.Add_Click({ Start-PrinterReportExport Logs })
$ExportHistoryButton.Add_Click({ Start-PrinterReportExport History })
$RefreshHistoryButton.Add_Click({ Initialize-PrinterHistory })
@('All','Success','Attention') | ForEach-Object { [void]$HistoryOutcomeCombo.Items.Add($_) }
$HistoryOutcomeCombo.SelectedIndex=0
$HistoryFilterBox.Add_TextChanged({ Update-PrinterHistoryGrid })
$HistoryOutcomeCombo.Add_SelectionChanged({ Update-PrinterHistoryGrid })
if ($CopyTrustedHostsButton) {
    $CopyTrustedHostsButton.Add_Click({
        try { Set-ClipboardText -Text (Get-TrustedHostsFixCommand) -Label "TrustedHosts fix command" }
        catch { Write-Log ("Could not copy TrustedHosts fix command: {0}" -f $_.Exception.Message) "ERROR" }
    })
}
if ($CwInventoryButton) {
    $CwInventoryButton.Add_Click({
        try {
            $cmd = Get-CwInventoryCommand
            if ($CwCommandBox) { $CwCommandBox.Text = $cmd }
            Write-Log "CW Inventory command generated." "OK"
            Set-FooterStatus "Inventory command generated."
        }
        catch { Write-Log ("Could not generate inventory command: {0}" -f $_.Exception.Message) "ERROR" }
    })
}
if ($CwUpdateByOldIPButton) {
    $CwUpdateByOldIPButton.Add_Click({
        try {
            $cmd = Get-CwUpdateByOldIPCommand
            if ($cmd -and $CwCommandBox) {
                $CwCommandBox.Text = $cmd
                Write-Log "CW Update by Old IP command generated." "OK"
                Set-FooterStatus "Update by Old IP command generated."
            }
        }
        catch { Write-Log ("Could not generate Update by Old IP command: {0}" -f $_.Exception.Message) "ERROR" }
    })
}
if ($CwRemovePrinterButton) {
    $CwRemovePrinterButton.Add_Click({
        try {
            $cmd = Get-CwRemovePrinterCommand
            if ($cmd -and $CwCommandBox) {
                $CwCommandBox.Text = $cmd
                Write-Log "CW Remove Printer command generated." "OK"
                Set-FooterStatus "Remove printer command generated."
            }
        }
        catch { Write-Log ("Could not generate Remove Printer command: {0}" -f $_.Exception.Message) "ERROR" }
    })
}
if ($CwCopyCommandButton) {
    $CwCopyCommandButton.Add_Click({
        if ($CwCommandBox -and -not [string]::IsNullOrWhiteSpace($CwCommandBox.Text)) {
            [System.Windows.Forms.Clipboard]::SetText($CwCommandBox.Text)
            Write-Log "ConnectWise command copied to clipboard." "OK"
            Set-FooterStatus "ConnectWise command copied to clipboard."
        }
        else {
            [System.Windows.MessageBox]::Show("Generate a command first.", "ConnectWise Fallback", "OK", "Information") | Out-Null
        }
    })
}
if ($CwClearButton) {
    $CwClearButton.Add_Click({
        if ($CwOldIPBox) { $CwOldIPBox.Clear() }
        if ($CwNewIPBox) { $CwNewIPBox.Clear() }
        if ($CwPrinterFilterBox) { $CwPrinterFilterBox.Clear() }
        if ($CwPrinterNameExactBox) { $CwPrinterNameExactBox.Clear() }
        if ($CwCommandBox) { $CwCommandBox.Clear() }
        Set-FooterStatus "Ready."
    })
}
if ($CopyConnectWiseDiagButton) {
    $CopyConnectWiseDiagButton.Add_Click({
        try { Set-ClipboardText -Text (Get-ConnectWiseDiagnosticCommand) -Label "ConnectWise diagnostic command" }
        catch { Write-Log ("Could not copy ConnectWise diagnostic command: {0}" -f $_.Exception.Message) "ERROR" }
    })
}
if ($CopyCwRestartSpoolerButton) {
    $CopyCwRestartSpoolerButton.Add_Click({
        try {
            $cmd = Get-ConnectWiseRestartSpoolerCommand
            if ($CwCommandBox) { $CwCommandBox.Text = $cmd }
            Set-ClipboardText -Text $cmd -Label "CW Spooler Restart command"
            Write-Log "CW Spooler Restart command generated." "OK"
        }
        catch { Write-Log ("Could not copy CW Spooler Restart command: {0}" -f $_.Exception.Message) "ERROR" }
    })
}
if ($CopyConnectWiseRepairButton) {
    $CopyConnectWiseRepairButton.Add_Click({
        try { Set-ClipboardText -Text (Get-ConnectWiseRepairCommand) -Label "ConnectWise repair command" }
        catch { Write-Log ("Could not copy ConnectWise repair command: {0}" -f $_.Exception.Message) "ERROR" }
    })
}
if ($RefreshInventoryButton) {
    $RefreshInventoryButton.Add_Click({ Start-InventoryLoad })
}
if ($UpdateIpPortButton) {
    $UpdateIpPortButton.Add_Click({ Start-UpdateIpPort })
}
if ($CopyCwUpdateIpButton) {
    $CopyCwUpdateIpButton.Add_Click({
        try {
            $row = $InventoryGrid.SelectedItem
            if (-not $row) { throw "Select a printer first." }
            if (-not (Test-PrinterRowIsTcpIp -Row $row)) { throw "Only TCP/IP printers are supported for ConnectWise Update IP." }
            $printerName = Get-ObjectValue $row "PrinterName"
            $oldPort = Get-ObjectValue $row "PortName"
            if ([string]::IsNullOrWhiteSpace($printerName)) { throw "Could not read printer name from selection." }
            if ([string]::IsNullOrWhiteSpace($oldPort)) { throw "Could not read port name from selection." }
            Add-Type -AssemblyName Microsoft.VisualBasic -ErrorAction SilentlyContinue
            $newIp = [Microsoft.VisualBasic.Interaction]::InputBox("Enter the new IP address for printer:`r`n$printerName`r`n`r`nCurrent port: $oldPort", "ConnectWise Update IP", "")
            if ([string]::IsNullOrWhiteSpace($newIp)) { return }
            $newIp = $newIp.Trim()
            if ($newIp -notmatch '^(25[0-5]|2[0-4]\d|1?\d?\d)(\.(25[0-5]|2[0-4]\d|1?\d?\d)){3}$') {
                [System.Windows.MessageBox]::Show("Invalid IPv4 address: $newIp", "Invalid IP", "OK", "Warning") | Out-Null
                return
            }
            $cmd = Get-ConnectWiseUpdateIpCommand -PrinterName $printerName -ExpectedPort $oldPort -NewIp $newIp
            $global:LastConnectWiseUpdateIpCommand = $cmd
            Set-ClipboardText -Text $cmd -Label "ConnectWise Update IP command"
        }
        catch { Write-Log ("Could not generate ConnectWise Update IP command: {0}" -f $_.Exception.Message) "ERROR" }
    })
}
if ($AddPrinterFromCatalogButton) {
    $AddPrinterFromCatalogButton.Add_Click({ Start-AddPrinterFromCatalog })
}
if ($CwSelectPrinterButton) {
    $CwSelectPrinterButton.Add_Click({
        try {
            $selectedRow = Show-AddPrinterCatalogDialog
            if (-not $selectedRow) {
                Write-Log "CW Add Printer: catalog selection cancelled." "INFO"
                return
            }
            $brand = [string]$selectedRow.BRAND
            $model = [string]$selectedRow.MODEL
            $driverEntry = Get-SupportToolsDriverCatalogEntry -Entries $global:DriverDraftEntries -Brand $brand -Model $model
            if (-not $driverEntry) {
                Write-Log ("CW Add Printer: no driver catalog entry for {0} {1}." -f $brand, $model) "WARNING"
                [System.Windows.MessageBox]::Show(
                    "No driver catalog entry found for $brand $model.`nThis printer cannot be installed via ConnectWise fallback.",
                    "Driver Not Found", "OK", "Warning") | Out-Null
                $global:CwSelectedCatalogRow  = $null
                $global:CwSelectedDriverEntry = $null
            } else {
                $global:CwSelectedCatalogRow  = $selectedRow
                $global:CwSelectedDriverEntry = $driverEntry
                Write-Log ("CW Add Printer: selected {0} {1} - driver: {2}." -f $brand, $model, $driverEntry.DriverName) "INFO"
            }
            Update-CwAddPrinterPreview
        }
        catch { Write-Log ("CW Add Printer selection error: {0}" -f $_.Exception.Message) "ERROR" }
    })
}
$script:CwPackageState = @{ Operation = $null }
function Invoke-CwPackageDownload {
    param($Request,$Progress)
    Import-Module (Join-Path $Request.Root 'Core\SupportTools.Distribution.psm1') -ErrorAction Stop
    $path=Get-SupportToolsPayload -Root $Request.Root -Name $Request.Name -ZipOnly
    [pscustomobject]@{Path=$path;SizeMB=[math]::Round((Get-Item -LiteralPath $path).Length/1MB,1)}
}
if ($CwCreateZipButton) {
    $CwCreateZipButton.Add_Click({
        if (-not $global:CwSelectedDriverEntry -or $script:CwPackageState.Operation) { return }
        $CwCreateZipButton.IsEnabled=$false
        Write-Log 'Checking the selected driver ZIP; downloading it if needed...' 'INFO'
        try {
            $null=Start-SupportToolsBackgroundRead -Dispatcher $window.Dispatcher -State $script:CwPackageState -Worker ${function:Invoke-CwPackageDownload} -Arguments @(@{Root=$ToolRoot;Name=[string]$global:CwSelectedDriverEntry.PackageFolder}) -OnSuccess {
                param($Result,$Context)
                Set-ClipboardText -Text $Result.Path -Label 'Driver ZIP path'
                [Windows.MessageBox]::Show($window,("Driver ZIP path copied.`r`n`r`n{0}`r`n{1} MB`r`n`r`nSend this ZIP through ScreenConnect Files before running the Add Printer command." -f $Result.Path,$Result.SizeMB),'Driver ZIP Ready','OK','Information')|Out-Null
            } -OnError {
                param($Failure,$Context)
                Write-Log $Failure.Exception.Message 'ERROR'
                [Windows.MessageBox]::Show($window,$Failure.Exception.Message,'Driver ZIP Unavailable','OK','Error')|Out-Null
            } -OnFinished {param($Context)$CwCreateZipButton.IsEnabled=$true}
        } catch {$CwCreateZipButton.IsEnabled=$true;Write-Log $_.Exception.Message 'ERROR'}
    })
}
$window.Add_Closed({Stop-SupportToolsBackgroundRead -State $script:CwPackageState})
if ($CwCopyAddPrinterCommandButton) {
    $CwCopyAddPrinterCommandButton.Add_Click({
        try {
            if (-not $global:CwSelectedCatalogRow -or -not $global:CwSelectedDriverEntry) { return }
            $row = $global:CwSelectedCatalogRow
            $drv = $global:CwSelectedDriverEntry
            $printerName = "{0} - {1} {2}" -f [string]$row.PRINTER, [string]$row.BRAND, [string]$row.MODEL
            $cmd = Get-ConnectWiseAddPrinterCommand `
                -PrinterName   $printerName `
                -PrinterIp     ([string]$row.IP) `
                -DriverName    ([string]$drv.DriverName) `
                -PackageFolder ([string]$drv.PackageFolder) `
                -InfPath       ([string]$drv.InfPath)
            if ($CwCommandBox) { $CwCommandBox.Text = $cmd }
            Set-ClipboardText -Text $cmd -Label "CW Add Printer command"
            Write-Log ("CW Add Printer command copied for: {0}." -f $printerName) "OK"
        }
        catch { Write-Log ("CW Add Printer command error: {0}" -f $_.Exception.Message) "ERROR" }
    })
}
if ($RemoveSelectedPrinterButton) {
    $RemoveSelectedPrinterButton.Add_Click({ Start-RemoveSelectedPrinter })
}
if ($InventoryGrid) {
    $InventoryGrid.Add_SelectionChanged({
        Update-SelectedPrinterDetails
        Update-ActionButtons
    })
    $InventoryGrid.Add_MouseDoubleClick({ Show-SelectedPrinterDetails })
    $InventoryGrid.Add_PreviewMouseRightButtonDown({
        if (-not (Select-PrinterContextRow -Source $_.OriginalSource)) { $_.Handled = $true }
    })
    $InventoryGrid.Add_ContextMenuOpening({
        if ($global:IsBusy -or $script:PrinterWritePending -or $script:PrinterReadState.Operation -or $script:PrinterWriteState.Operation -or
            $script:PrinterWindowClosed -or -not $InventoryGrid.SelectedItem) { $_.Handled = $true; return }
        Update-ActionButtons
    })

    $inventoryMenu = New-Object System.Windows.Controls.ContextMenu
    $script:MenuQueue = New-Object System.Windows.Controls.MenuItem
    $script:MenuQueue.Header = "Open Queue"
    $script:MenuQueue.Add_Click({ Open-PrinterQueue })
    $script:MenuTestPage = New-Object System.Windows.Controls.MenuItem
    $script:MenuTestPage.Header = "Print Test Page"
    $script:MenuTestPage.Add_Click({ Open-PrinterQueue -TestPage })
    $script:MenuUserPrinting = New-Object System.Windows.Controls.MenuItem
    $script:MenuUserPrinting.Header = "User Printing / Output Bin"
    $script:MenuUserPrinting.Add_Click({ Open-PrinterUserPrinting })
    $window.FindName('UserPrintingButton').Add_Click({ Open-PrinterUserPrinting })
    $script:MenuTestPrinter = New-Object System.Windows.Controls.MenuItem
    $script:MenuTestPrinter.Header = "Test Printer"
    $script:MenuTestPrinter.ToolTip = "Tests the selected printer's configured TCP port from the target computer without sending print data."
    $script:MenuTestPrinter.IsEnabled = $false
    $script:MenuTestPrinter.Add_Click({ Start-SelectedPrinterDiagnostic })
    $script:MenuUpdate = New-Object System.Windows.Controls.MenuItem
    $script:MenuUpdate.Header = "Update IP / Port"
    $script:MenuUpdate.IsEnabled = $false
    $script:MenuUpdate.Add_Click({ Start-UpdateIpPort })
    $script:MenuRemove = New-Object System.Windows.Controls.MenuItem
    $script:MenuRemove.Header = "Remove Printer"
    $script:MenuRemove.IsEnabled = $false
    $script:MenuRemove.Add_Click({ Start-RemoveSelectedPrinter })
    $script:MenuDetails = New-Object System.Windows.Controls.MenuItem
    $script:MenuDetails.Header = "Details"
    $script:MenuDetails.IsEnabled = $false
    $script:MenuDetails.Add_Click({ Show-SelectedPrinterDetails })
    $inventoryMenu.Add_Opened({ Update-ActionButtons })
    [void]$inventoryMenu.Items.Add($script:MenuQueue)
    [void]$inventoryMenu.Items.Add($script:MenuTestPage)
    [void]$inventoryMenu.Items.Add($script:MenuUserPrinting)
    [void]$inventoryMenu.Items.Add($script:MenuTestPrinter)
    [void]$inventoryMenu.Items.Add($script:MenuUpdate)
    [void]$inventoryMenu.Items.Add($script:MenuRemove)
    [void]$inventoryMenu.Items.Add((New-Object System.Windows.Controls.Separator))
    [void]$inventoryMenu.Items.Add($script:MenuDetails)
    $InventoryGrid.ContextMenu = $inventoryMenu
}
$ConnectGraphButton.Add_Click({
    if ($global:IsBusy -or $script:PrinterWindowClosed) { return }
    try {
        Set-Busy $true -AllowClose
        if ($script:PrinterWindowClosed) { return }
        Connect-GraphSession
        Set-FooterStatus "Microsoft Graph session connected."
    }
    catch [System.OperationCanceledException] { Set-FooterStatus 'Microsoft sign-in cancelled.' }
    catch {
        $message = Write-ModuleError -ErrorRecord $_ -Operation "connect to Microsoft Graph"
        [System.Windows.MessageBox]::Show($window, "Graph login failed: $message", "Graph Login", "OK", "Error") | Out-Null
    }
    finally { if (-not $script:PrinterWindowClosed) { Set-Busy $false } }
})
$ClearSessionsButton.Add_Click({
    Clear-RiversideADCredential
    $global:CredsAD2 = $null
    $global:CredsAD3 = $null
    Update-SessionLabels
    Set-FooterStatus "AD credentials cleared. Azure session retained."
})
$DisconnectGraphButton.Add_Click({
    if ($global:IsBusy -or $script:PrinterWindowClosed -or $script:PrinterGraphSignInActive) { return }
    try {
        Set-Busy $true
        if ($script:PrinterWindowClosed) { return }
        $result = Disconnect-PrinterGraphSession
        $global:GraphConnected = $false
        $global:GraphUser = $null
        Update-SessionLabels
        if ($result.State -eq 'SignedOut') {
            Write-Log 'Microsoft Graph logout completed.' 'OK'
            Set-FooterStatus 'Azure signed out. Other tools may need to sign in again.'
        }
        else {
            Write-Log 'No active Microsoft Graph session in this window. Saved sign-in removal was not confirmed.' 'INFO'
            Set-FooterStatus 'No active Azure session in this window. Saved Microsoft sign-in may still be reused.'
        }
    }
    catch {
        $failure = $_
        try {
            $context = Get-SupportToolsGraphContext
            $global:GraphConnected = [bool]$context
            $global:GraphUser = if ($context) { if ($context.Account) { $context.Account } else { 'Connected' } } else { $null }
            Update-SessionLabels
        }
        catch { Write-Log 'Could not refresh Microsoft Graph session state after the logout failure.' 'WARNING' }
        Set-FooterStatus 'Azure logout failed. Saved sign-in removal was not confirmed.'
        $message = Write-ModuleError -ErrorRecord $failure -Operation 'sign out of Microsoft Graph'
        [System.Windows.MessageBox]::Show($window, "Azure logout failed: $message", 'Azure Logout', 'OK', 'Error') | Out-Null
    }
    finally { if (-not $script:PrinterWindowClosed) { Set-Busy $false } }
})
$ClearLogButton.Add_Click({ $LogBox.Document.Blocks.Clear() })
$ExitButton.Add_Click({ $window.Close() })
$window.Add_Closing({
    if ($script:PrinterGraphSignInActive -and (Request-PrinterGraphSignInClose -Owner $window)) {
        $_.Cancel = $true
        Set-FooterStatus 'Cancelling Microsoft sign-in before closing...'
        return
    }
    if ($script:PrinterWritePending -or $script:PrinterWriteState.Operation) {
        $_.Cancel = $true
        Set-FooterStatus 'A printer change is in progress. Wait for the result before closing; closing does not undo a submitted change.'
        return
    }
    $script:PrinterWindowClosed = $true
    Stop-SupportToolsBackgroundRead -State $script:PrinterReadState
})
$ComputerNameBox.Add_KeyDown({
    if ($_.Key -eq [System.Windows.Input.Key]::Enter) { Start-DeviceSearch }
})

try {
    Import-DataFiles
    Initialize-PrinterHistory
    Set-FooterStatus "Ready."
}
catch {
    Write-Log ("Startup validation failed: {0}" -f $_.Exception.Message) "ERROR"
    Set-FooterStatus "Startup validation failed."
    [System.Windows.MessageBox]::Show($window, $_.Exception.Message, "Printer Management Startup Error", "OK", "Error") | Out-Null
}

$window.Add_ContentRendered({
    $window.Topmost = $true
    $window.Activate() | Out-Null
    $window.Topmost = $false
    $window.Activate() | Out-Null
})

Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'Core\SupportTools.Version.psm1') -ErrorAction Stop
$versionBar = Add-SupportToolsVersionBar -Window $window -Root (Split-Path -Parent $PSScriptRoot) -Tool 'PrinterManagement'
$null = $window.ShowDialog()
