Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName System.Windows.Forms

$supportToolsRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.Logging.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.Errors.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.Credentials.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.AdSession.psm1') -Force -ErrorAction Stop

function Write-ADToolsError {
    param(
        [Parameter(Mandatory)][System.Management.Automation.ErrorRecord]$ErrorRecord,
        [Parameter(Mandatory)][string]$Operation
    )

    $message = Get-SupportToolsErrorMessage -ErrorRecord $ErrorRecord
    Write-SupportToolsLog -Level Error -Message "AD Tools operation '$Operation' failed: $message"
    return $message
}

. (Join-Path $supportToolsRoot 'Core\SupportTools.Common.ps1')

function Start-ElevatedSelf {
    $scriptPath = if ($PSCommandPath) { $PSCommandPath } else { $MyInvocation.MyCommand.Path }
    if ([string]::IsNullOrWhiteSpace($scriptPath)) {
        [System.Windows.MessageBox]::Show("Unable to locate this script path for elevation.", "AD Tools", "OK", "Error") | Out-Null
        exit
    }

    $argumentList = @(
        "-NoProfile",
        "-File",
        "`"$scriptPath`""
    )

    try {
        Start-Process -FilePath (Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe') -ArgumentList $argumentList -Verb RunAs -WindowStyle Hidden -ErrorAction Stop | Out-Null
    }
    catch {
        [System.Windows.MessageBox]::Show("AD Tools should be run as Administrator. Elevation was canceled or failed: $($_.Exception.Message)", "Administrator Required", "OK", "Warning") | Out-Null
    }
    exit
}

Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.JumpServer.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.Graph.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.GraphAuthentication.psm1') -ErrorAction Stop
Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.EntraLookup.psm1') -Force -ErrorAction Stop

Import-Module (Join-Path $supportToolsRoot 'Core\SupportTools.Session.psm1') -ErrorAction Stop

# Environment: reuse the one chosen in the dashboard; otherwise (or if it no longer
# connects) ask with the selector before the main window. Cancelling closes the tool.
$global:ADContext = $null
$inheritedSession = Get-SupportToolsSession
if ($inheritedSession -and -not $inheritedSession.Profile.JumpServer) {
    # Direct route already validated by the dashboard: open at once (the AD session module
    # warms the connection up in the background). A failure shows on the first search.
    $global:ADContext = [pscustomobject]@{ Profile = $inheritedSession.Profile; Credential = $inheritedSession.Credential; Session = $null; Server = $inheritedSession.Profile.DomainController; Domain = '' }
}
elseif ($inheritedSession) {
    # A jump server route needs its own PowerShell session in this process.
    try { $global:ADContext = Connect-SupportToolsAdEnvironment -Profile $inheritedSession.Profile -Credential $inheritedSession.Credential }
    catch { Write-SupportToolsLog -Level Warning -Message "AD Tools could not reuse the dashboard environment: $($_.Exception.Message)" }
}
if (-not $global:ADContext) { $global:ADContext = Show-SupportToolsJumpServerDialog -ToolName 'AD Tools' }
if (-not $global:ADContext) { return }

# Domain controller used for reads, staging writes and write confirmation.
$ADServer = $global:ADContext.Server

function Invoke-ADToolsCommand {
    param(
        [Parameter(Mandatory)][string]$Command,
        [hashtable]$Parameters = @{},
        [pscredential]$Credential
    )
    Invoke-SupportToolsAdCommand -Context $global:ADContext -Command $Command -Parameters $Parameters -Credential $Credential
}

function Invoke-ADToolsRead {
    param(
        [Parameter(Mandatory)][string]$Command,
        [hashtable]$Parameters = @{}
    )
    # Reads use the account entered in the environment selector.
    Invoke-ADToolsCommand -Command $Command -Parameters $Parameters
}

# Cached credentials for admin accounts
# AD2 / AD3 signed in from the dashboard are taken over directly (no prompt).
$global:CredsAD2 = Get-SupportToolsAdminCredential -Type AD2
$global:CredsAD3 = Get-SupportToolsAdminCredential -Type AD3
$global:CredsAD2LastUsed = if ($global:CredsAD2) { Get-Date } else { $null }
$global:CredsAD3LastUsed = if ($global:CredsAD3) { Get-Date } else { $null }

[xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
    Title="AD Tools - EssilorLuxottica Support Tools" Height="760" Width="1040"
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
            <Setter Property="Margin" Value="0,0,0,1"/>
        </Style>
        <Style TargetType="TextBlock" x:Key="SectionTitle">
            <Setter Property="Foreground" Value="#243447"/>
            <Setter Property="FontSize" Value="14"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Margin" Value="0,0,0,8"/>
        </Style>
        <Style TargetType="Border" x:Key="Panel">
            <Setter Property="Background" Value="#FFFFFF"/>
            <Setter Property="BorderBrush" Value="#D9E0E7"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="CornerRadius" Value="6"/>
            <Setter Property="Padding" Value="10"/>
        </Style>
        <Style TargetType="ComboBox" x:Key="ToolCombo">
            <Setter Property="Height" Value="24"/>
            <Setter Property="Margin" Value="0,0,0,2"/>
        </Style>
    </Window.Resources>

    <Grid Margin="12">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <StackPanel Grid.Row="0" Margin="0,0,0,8">
            <TextBlock Text="AD Tools" FontSize="24" FontWeight="SemiBold" Foreground="#152238"/>
            <TextBlock Text="Stage Active Directory MOVE and DELETE requests" FontSize="12" Foreground="#5A6673" Margin="0,4,0,0"/>
        </StackPanel>

        <Grid Grid.Row="1">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="330"/>
                <ColumnDefinition Width="16"/>
                <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>
            <Grid.RowDefinitions>
                <RowDefinition Height="142"/>
                <RowDefinition Height="10"/>
                <RowDefinition Height="172"/>
                <RowDefinition Height="10"/>
                <RowDefinition Height="*"/>
            </Grid.RowDefinitions>

            <Border Grid.Row="0" Grid.Column="0" Style="{StaticResource Panel}">
                <Grid>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                    </Grid.RowDefinitions>
                    <TextBlock Text="Lookup" Style="{StaticResource SectionTitle}"/>
                    <StackPanel Grid.Row="1" Margin="0,0,0,10">
                        <TextBlock Text="Computer name or ELCORP username" Style="{StaticResource FieldLabel}"/>
                        <TextBox Name="ComputerNameBox" Height="30" FontSize="14" Padding="8,4"/>
                    </StackPanel>
                    <Button Grid.Row="2" Name="SearchButton" Content="SEARCH" Style="{StaticResource PrimaryButton}" Height="34" HorizontalAlignment="Stretch"/>
                </Grid>
            </Border>

            <Border Grid.Row="2" Grid.Column="0" Style="{StaticResource Panel}">
                <StackPanel>
                    <TextBlock Text="Credentials" Style="{StaticResource SectionTitle}"/>
                    <TextBlock Text="Signed in:" Style="{StaticResource FieldLabel}"/>
                    <TextBlock Name="CredStatusBlock" FontWeight="SemiBold" TextWrapping="Wrap" Margin="0,0,0,8"/>
                    <!-- Sign-ins are made once in the dashboard bar; this tool only reuses them. -->
                    <TextBlock TextWrapping="Wrap" Foreground="#5A6673" FontSize="12"
                               Text="AD2/AD3 accounts are managed in the dashboard bar and reused here. A missing one is asked only when an action needs it."/>
                </StackPanel>
            </Border>

            <Border Grid.Row="4" Grid.Column="0" Style="{StaticResource Panel}">
                <Grid>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>
                    <TextBlock Text="Tool Scope" Style="{StaticResource SectionTitle}"/>
                    <TextBlock Grid.Row="1" Text="Active Directory ELCORP only. Supports T2 hybrid objects and T3 industrial objects." TextWrapping="Wrap" Foreground="#243447" Margin="0,0,0,8"/>
                    <TextBlock Grid.Row="2" Text="This tool writes staging requests only. It does not directly move or delete objects." TextWrapping="Wrap" Foreground="#5A6673" FontSize="12"/>

                    <StackPanel Grid.Row="3" VerticalAlignment="Bottom">
                        <TextBlock Text="Staging attribute" Style="{StaticResource FieldLabel}"/>
                        <TextBox Text="msExchMailboxMoveBatchName" IsReadOnly="True" Height="28" BorderBrush="#D9E0E7" Background="#F8FAFC"/>
                    </StackPanel>
                </Grid>
            </Border>

            <Border Grid.Row="0" Grid.Column="2" Grid.RowSpan="5" Style="{StaticResource Panel}">
                <Grid>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                    </Grid.RowDefinitions>

                    <TextBlock Grid.Row="0" Text="Object Details" Style="{StaticResource SectionTitle}"/>

                    <Grid Grid.Row="1" Margin="0,0,0,6">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="130"/>
                            <ColumnDefinition Width="*"/>
                        </Grid.ColumnDefinitions>
                        <Grid.RowDefinitions>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="Auto"/>
                        </Grid.RowDefinitions>

                        <TextBlock Grid.Row="0" Grid.Column="0" Text="Name" Style="{StaticResource FieldLabel}"/>
                        <TextBlock Grid.Row="0" Grid.Column="1" Name="NameBlock" FontWeight="SemiBold" Margin="0,0,0,5"/>

                        <TextBlock Grid.Row="1" Grid.Column="0" Text="Status" Style="{StaticResource FieldLabel}"/>
                        <TextBlock Grid.Row="1" Grid.Column="1" Name="StatusBlock" FontWeight="SemiBold" TextWrapping="Wrap" Foreground="Green" Margin="0,0,0,5"/>

                        <TextBlock Grid.Row="2" Grid.Column="0" Text="Account status" Style="{StaticResource FieldLabel}"/>
                        <TextBlock Grid.Row="2" Grid.Column="1" Name="EnabledBlock" FontWeight="SemiBold" TextWrapping="Wrap" Margin="0,0,0,5"/>

                        <TextBlock Grid.Row="3" Grid.Column="0" Text="Distinguished Name" Style="{StaticResource FieldLabel}"/>
                        <TextBox Grid.Row="3" Grid.Column="1" Name="DNBlock" Height="34" IsReadOnly="True"
                                 BorderBrush="#D9E0E7" Background="#F8FAFC"
                                 TextWrapping="NoWrap" VerticalScrollBarVisibility="Disabled"
                                 HorizontalScrollBarVisibility="Auto"/>
                    </Grid>

                    <Border Grid.Row="2" BorderBrush="#E4E9EF" BorderThickness="1" CornerRadius="4" Padding="6" Background="#FBFCFE" Margin="0,0,0,6">
                        <Grid>
                            <Grid.RowDefinitions>
                                <RowDefinition Height="Auto"/>
                                <RowDefinition Height="Auto"/>
                                <RowDefinition Height="Auto"/>
                                <RowDefinition Height="Auto"/>
                                <RowDefinition Height="Auto"/>
                            </Grid.RowDefinitions>
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="12"/>
                                <ColumnDefinition Width="*"/>
                            </Grid.ColumnDefinitions>

                            <TextBlock Grid.Row="0" Grid.Column="0" Grid.ColumnSpan="3" Text="Request Builder" Style="{StaticResource SectionTitle}"/>

                            <StackPanel Grid.Row="1" Grid.Column="0">
                                <TextBlock Text="Action" Style="{StaticResource FieldLabel}"/>
                                <ComboBox Name="ActionDropdown" Style="{StaticResource ToolCombo}"/>
                            </StackPanel>

                            <StackPanel Grid.Row="1" Grid.Column="2">
                                <TextBlock Text="OU" Style="{StaticResource FieldLabel}"/>
                                <ComboBox Name="OUDropdown" Style="{StaticResource ToolCombo}"/>
                            </StackPanel>

                            <StackPanel Grid.Row="2" Grid.Column="0">
                                <TextBlock Text="Region" Style="{StaticResource FieldLabel}"/>
                                <ComboBox Name="RegionDropdown" Style="{StaticResource ToolCombo}"/>
                            </StackPanel>

                            <StackPanel Grid.Row="2" Grid.Column="2">
                                <TextBlock Text="Country" Style="{StaticResource FieldLabel}"/>
                                <ComboBox Name="CountryDropdown" Style="{StaticResource ToolCombo}"/>
                            </StackPanel>

                            <StackPanel Grid.Row="3" Grid.Column="0">
                                <TextBlock Text="Entity" Style="{StaticResource FieldLabel}"/>
                                <ComboBox Name="EntityDropdown" Style="{StaticResource ToolCombo}"/>
                            </StackPanel>

                            <StackPanel Grid.Row="3" Grid.Column="2">
                                <TextBlock Text="Site" Style="{StaticResource FieldLabel}"/>
                                <ComboBox Name="SiteDropdown" Style="{StaticResource ToolCombo}"/>
                            </StackPanel>

                            <StackPanel Grid.Row="4" Grid.Column="0" Grid.ColumnSpan="3">
                                <TextBlock Text="Workstation / People folder" Style="{StaticResource FieldLabel}"/>
                                <ComboBox Name="WorkstationDropdown" Height="24"/>
                            </StackPanel>
                        </Grid>
                    </Border>

                    <Grid Grid.Row="3" Margin="0,0,0,0">
                        <Grid.RowDefinitions>
                            <RowDefinition Height="Auto"/>
                            <RowDefinition Height="*"/>
                        </Grid.RowDefinitions>
                        <TextBlock Text="Request Summary" Style="{StaticResource SectionTitle}" Margin="0,0,0,6"/>
                        <RichTextBox Name="SummaryBox" Grid.Row="1" VerticalScrollBarVisibility="Auto"
                                     IsReadOnly="True" BorderBrush="#D9E0E7" Background="#FFFFFF">
                            <FlowDocument>
                                <Paragraph/>
                            </FlowDocument>
                        </RichTextBox>
                    </Grid>
                </Grid>
            </Border>
        </Grid>

        <Grid Grid.Row="2" Margin="0,8,0,0">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>

            <TextBlock Name="FooterStatusBlock" Text="Ready." Foreground="#5A6673" VerticalAlignment="Center"/>

            <StackPanel Grid.Column="1" Orientation="Horizontal" HorizontalAlignment="Right">
                <Button Name="ApplyButton" Content="APPLY" Width="112" Height="30" Margin="0,0,10,0"/>
                <Button Name="ExitButton" Content="EXIT" Width="96" Height="30"/>
            </StackPanel>
        </Grid>
    </Grid>
</Window>
"@

$reader = (New-Object System.Xml.XmlNodeReader $xaml)
$window = [Windows.Markup.XamlReader]::Load($reader)

# Controls
$ComputerNameBox      = $window.FindName("ComputerNameBox")
$SearchButton         = $window.FindName("SearchButton")
$NameBlock            = $window.FindName("NameBlock")
$StatusBlock          = $window.FindName("StatusBlock")
$EnabledBlock         = $window.FindName("EnabledBlock")
$DNBlock              = $window.FindName("DNBlock")
$ActionDropdown       = $window.FindName("ActionDropdown")
$OUDropdown           = $window.FindName("OUDropdown")
$RegionDropdown       = $window.FindName("RegionDropdown")
$CountryDropdown      = $window.FindName("CountryDropdown")
$EntityDropdown       = $window.FindName("EntityDropdown")
$SiteDropdown         = $window.FindName("SiteDropdown")
$WorkstationDropdown  = $window.FindName("WorkstationDropdown")
$SummaryBox           = $window.FindName("SummaryBox")
$ApplyButton          = $window.FindName("ApplyButton")
$ExitButton           = $window.FindName("ExitButton")
$FooterStatusBlock    = $window.FindName("FooterStatusBlock")

$CredStatusBlock      = $window.FindName("CredStatusBlock")

# Global state
$global:OUContext         = $null      # "T2" or "T3" for computers, "T2"/"T3" for users
$global:CurrentObjectType = $null      # "Computer" or "User"
$global:CurrentIdentity   = $null      # DistinguishedName of the last object found by SEARCH
$global:CurrentName       = $null      # Name of the last object found by SEARCH
$global:CurrentObjectGuid = $null      # Stable identity of the validated object
$global:CurrentSearchText = $null      # Search input that produced the validated object
$global:ADModuleLoaded    = $false

function Set-AppStatus {
    param(
        [string]$Text,
        [string]$Color = "#5A6673"
    )

    if ($FooterStatusBlock) {
        $FooterStatusBlock.Text = $Text
        $FooterStatusBlock.Foreground = $Color
    }
}

function Ensure-ActiveDirectoryModule {
    if ($global:ADModuleLoaded) { return $true }
    # Through a jump server the ActiveDirectory module is loaded remotely.
    if ($global:ADContext -and $global:ADContext.Session) { $global:ADModuleLoaded = $true; return $true }

    try {
        Set-AppStatus "Loading Active Directory module..."
        [System.Windows.Forms.Application]::DoEvents()
        # Skip the AD: drive (it contacts a domain controller while loading and this tool never uses it).
        $previousLoadDefaultDrive = $env:ADPS_LoadDefaultDrive
        try { $env:ADPS_LoadDefaultDrive = '0'; Import-Module ActiveDirectory -ErrorAction Stop }
        finally { $env:ADPS_LoadDefaultDrive = $previousLoadDefaultDrive }
        $global:ADModuleLoaded = $true
        Set-AppStatus "Ready."
        return $true
    }
    catch {
        $message = Write-ADToolsError -ErrorRecord $_ -Operation "load Active Directory module"
        Set-AppStatus "Active Directory module failed to load." "Red"
        [System.Windows.MessageBox]::Show("Unable to load the ActiveDirectory PowerShell module: " + $message, "AD Tools", "OK", "Error") | Out-Null
        return $false
    }
}

# Helper functions for the RichTextBox
function Clear-Summary {
    if ($SummaryBox -ne $null -and $SummaryBox.Document -ne $null) {
        $SummaryBox.Document.Blocks.Clear()
    }
}

function Add-SummaryLine {
    param(
        [string]$Text,
        [string]$Color = "Black"
    )
    if ($SummaryBox -eq $null -or $SummaryBox.Document -eq $null) { return }
    $run = New-Object System.Windows.Documents.Run($Text)
    $run.Foreground = [System.Windows.Media.Brushes]::$Color
    $para = New-Object System.Windows.Documents.Paragraph($run)
    $SummaryBox.Document.Blocks.Add($para)
}

function Test-ADToolsValidatedTarget {
    $parsedGuid = [guid]::Empty
    return ($global:CurrentObjectType -in @('Computer', 'User') -and
        -not [string]::IsNullOrWhiteSpace($global:CurrentIdentity) -and
        [guid]::TryParse([string]$global:CurrentObjectGuid, [ref]$parsedGuid) -and
        -not [string]::IsNullOrWhiteSpace($global:CurrentSearchText) -and
        $ComputerNameBox.Text.Trim() -ieq $global:CurrentSearchText)
}

function Reset-ADToolsValidatedTarget {
    param([string]$Reason = '')

    $global:OUContext = $null
    $global:CurrentObjectType = $null
    $global:CurrentIdentity = $null
    $global:CurrentName = $null
    $global:CurrentObjectGuid = $null
    $global:CurrentSearchText = $null
    $ApplyButton.IsEnabled = $false
    foreach ($control in $dropdowns) {
        $control.IsEnabled = $false
        $control.Items.Clear()
        $control.SelectedIndex = -1
    }
    Clear-Summary
    $NameBlock.Text = ''
    $DNBlock.Text = ''
    $EnabledBlock.Text = ''
    $StatusBlock.Text = $Reason
    if ($Reason) {
        $StatusBlock.Foreground = 'Orange'
        Set-AppStatus -Text $Reason -Color 'Orange'
    }
}

function Connect-GraphSession {
    # Reuse the shared Microsoft sign-in (cached per user by the Graph SDK).
    # AD Tools only uses Invoke-MgGraphRequest: the fast authentication module is enough.
    Import-SupportToolsGraphModules -AuthenticationOnly
    $null = Invoke-SupportToolsGraphSignIn -Owner $window -GraphModulePath (Join-Path $supportToolsRoot 'Core\SupportTools.Graph.psm1') -Scopes @('Device.Read.All', 'User.Read.All', 'DeviceManagementManagedDevices.Read.All')
}

function Find-ADToolsEntraObject {
    param([Parameter(Mandatory)][string]$Name)
    Connect-GraphSession
    $result = Find-SupportToolsEntraObject -Name $Name
    if ($result -and $result.Kind -eq 'Device') {
        # Intune data completes the Entra record; a failure here never hides the Entra result.
        $intune = $null; $intuneError = $null
        try { $intune = Get-SupportToolsIntuneDevice -AzureAdDeviceId $result.DeviceId -Name $result.Name }
        catch {
            $intuneError = $_.Exception.Message
            if ($intuneError -match '(?i)403|forbidden|authorization|permission') { $intuneError = 'no permission to read Intune devices (DeviceManagementManagedDevices.Read.All).' }
            Write-SupportToolsLog -Level Warning -Message "AD Tools Intune lookup failed for '$Name': $intuneError"
        }
        $result | Add-Member -NotePropertyName Intune -NotePropertyValue $intune -Force
        $result | Add-Member -NotePropertyName IntuneError -NotePropertyValue $intuneError -Force
    }
    elseif ($result -and $result.Kind -eq 'User') {
        # The user's Intune devices (compliance, last check-in, last logged-on user).
        $devices = @(); $intuneError = $null
        try { $devices = @(Get-SupportToolsIntuneUserDevices -UserId $result.Id) }
        catch {
            $intuneError = $_.Exception.Message
            if ($intuneError -match '(?i)403|forbidden|authorization|permission') { $intuneError = 'no permission to read Intune devices (DeviceManagementManagedDevices.Read.All).' }
            Write-SupportToolsLog -Level Warning -Message "AD Tools Intune user device lookup failed for '$Name': $intuneError"
        }
        $result | Add-Member -NotePropertyName IntuneDevices -NotePropertyValue $devices -Force
        $result | Add-Member -NotePropertyName IntuneError -NotePropertyValue $intuneError -Force
    }
    return $result
}

function Show-ADToolsEntraResult {
    param([Parameter(Mandatory)]$Result)
    # Entra-only objects are displayed for reference; no AD target is validated, so APPLY stays disabled.
    $NameBlock.Text = $Result.Name
    $DNBlock.Text = "Entra ID object ID: $($Result.Id)"
    if ($null -eq $Result.Enabled) { $EnabledBlock.Text = 'Unknown'; $EnabledBlock.Foreground = 'Gray' }
    elseif ($Result.Enabled) { $EnabledBlock.Text = 'Enabled'; $EnabledBlock.Foreground = 'Green' }
    else { $EnabledBlock.Text = 'Disabled'; $EnabledBlock.Foreground = 'Red' }
    $kindText = if ($Result.Kind -eq 'Device') { 'Device' } else { 'User' }
    $StatusBlock.Text = "$kindText found in Entra ID only (not in Active Directory ELCORP)"
    $StatusBlock.Foreground = 'DarkBlue'
    Clear-Summary
    Add-SummaryLine ("Source: Entra ID ({0})" -f $kindText) 'DarkBlue'
    foreach ($entry in $Result.Details.GetEnumerator()) {
        if ($null -ne $entry.Value -and "$($entry.Value)".Trim()) { Add-SummaryLine ("{0}: {1}" -f $entry.Key, $entry.Value) 'Black' }
    }
    if ($Result.Count -gt 1) { Add-SummaryLine ("{0} Entra ID objects share this name; showing the most recently active." -f $Result.Count) 'Orange' }
    if ($Result.Kind -eq 'Device') {
        $intune = if ($Result.PSObject.Properties['Intune']) { $Result.Intune } else { $null }
        $intuneError = if ($Result.PSObject.Properties['IntuneError']) { $Result.IntuneError } else { $null }
        Add-SummaryLine '' 'Black'
        if ($intune) {
            Add-SummaryLine 'Source: Intune (managed device)' 'DarkBlue'
            foreach ($entry in $intune.Details.GetEnumerator()) {
                if ($null -eq $entry.Value -or -not "$($entry.Value)".Trim()) { continue }
                $color = if ($entry.Key -eq 'Compliance') { if ("$($entry.Value)" -eq 'compliant') { 'Green' } else { 'DarkRed' } } else { 'Black' }
                Add-SummaryLine ("{0}: {1}" -f $entry.Key, $entry.Value) $color
            }
            if ($intune.Count -gt 1) { Add-SummaryLine ("{0} Intune enrollments match; showing the most recent check-in." -f $intune.Count) 'Orange' }
        }
        elseif ($intuneError) { Add-SummaryLine ("Intune: data unavailable - {0}" -f $intuneError) 'Orange' }
        else { Add-SummaryLine 'Intune: device is not enrolled in Intune.' 'Orange' }
        Add-SummaryLine '' 'Black'
    }
    elseif ($Result.Kind -eq 'User' -and $Result.PSObject.Properties['IntuneDevices']) {
        $devices = @($Result.IntuneDevices)
        $intuneError = if ($Result.PSObject.Properties['IntuneError']) { $Result.IntuneError } else { $null }
        Add-SummaryLine '' 'Black'
        if ($intuneError) { Add-SummaryLine ("Intune: devices unavailable - {0}" -f $intuneError) 'Orange' }
        elseif (-not $devices.Count) { Add-SummaryLine 'Intune: no managed devices for this user.' 'Orange' }
        else {
            $total = $devices[0].Total
            $header = if ($total -gt $devices.Count) { "Source: Intune - {0} devices (showing the {1} most recent)" -f $total, $devices.Count } else { "Source: Intune - {0} device(s)" -f $devices.Count }
            Add-SummaryLine $header 'DarkBlue'
            foreach ($device in $devices) {
                $compliance = if ($device.Compliance) { $device.Compliance } else { 'unknown' }
                $color = if ($compliance -eq 'compliant') { 'Green' } else { 'DarkRed' }
                $checkIn = if ($device.LastCheckIn) { $device.LastCheckIn } else { 'never' }
                Add-SummaryLine ("{0} - {1} - last check-in {2}" -f $device.DeviceName, $compliance, $checkIn) $color
                $extra = @($device.OperatingSystem, $device.Model, $(if ($device.SerialNumber) { "SN $($device.SerialNumber)" })) | Where-Object { $_ }
                if ($extra) { Add-SummaryLine ("    {0}" -f ($extra -join ' | ')) 'Black' }
                $lastUser = if ($device.LastLoggedOnUser) { $device.LastLoggedOnUser } else { 'unknown' }
                Add-SummaryLine ("    Last logged-on user: {0}" -f $lastUser) 'Black'
            }
        }
        Add-SummaryLine '' 'Black'
    }
    if ($Result.SyncedFromAd) { Add-SummaryLine 'Entra ID reports this object as synchronized from on-premises AD. Check the domain controller selected for this environment.' 'Orange' }
    Add-SummaryLine 'AD Tools stages MOVE and DELETE only for Active Directory objects. Manage this object in the Entra ID / Intune portal.' 'DarkRed'
    Set-AppStatus -Text "Found in Entra ID only. AD actions are disabled for this object." -Color '#1F6FB2'
}

# ===== New visual status for credentials (colors + tooltip) =====
function Update-CredStatusText {
    if (-not $CredStatusBlock) { return }

    $CredStatusBlock.Inlines.Clear()
    $now = Get-Date
    $timeoutMinutes = 30

    # Environment chosen in the dashboard (or in this tool's selector).
    $envLabel = New-Object System.Windows.Documents.Run("Environment: ")
    $envLabel.Foreground = [System.Windows.Media.Brushes]::Black
    $CredStatusBlock.Inlines.Add($envLabel)
    $envText = if ($global:ADContext) { "{0} ({1})" -f $global:ADContext.Profile.Name, $global:ADContext.Credential.UserName } else { 'N/A' }
    $envRun = New-Object System.Windows.Documents.Run($envText)
    $envRun.Foreground = [System.Windows.Media.Brushes]::SteelBlue
    $CredStatusBlock.Inlines.Add($envRun)
    $CredStatusBlock.Inlines.Add((New-Object System.Windows.Documents.LineBreak))

    # AD2 label
    $runLabelAD2 = New-Object System.Windows.Documents.Run("AD2: ")
    $runLabelAD2.Foreground = [System.Windows.Media.Brushes]::Black
    $CredStatusBlock.Inlines.Add($runLabelAD2)

    if ($global:CredsAD2) {
        $ad2Text = "OK " + $global:CredsAD2.UserName
        $runAD2 = New-Object System.Windows.Documents.Run($ad2Text)
        $runAD2.Foreground = [System.Windows.Media.Brushes]::Green
        $CredStatusBlock.Inlines.Add($runAD2)
    } else {
        $runAD2 = New-Object System.Windows.Documents.Run("N/A")
        $runAD2.Foreground = [System.Windows.Media.Brushes]::Gray
        $CredStatusBlock.Inlines.Add($runAD2)
    }

    # Separator
    $sep = New-Object System.Windows.Documents.Run("   ")
    $CredStatusBlock.Inlines.Add($sep)

    # AD3 label
    $runLabelAD3 = New-Object System.Windows.Documents.Run("AD3: ")
    $runLabelAD3.Foreground = [System.Windows.Media.Brushes]::Black
    $CredStatusBlock.Inlines.Add($runLabelAD3)

    if ($global:CredsAD3) {
        $ad3Text = "OK " + $global:CredsAD3.UserName
        $runAD3 = New-Object System.Windows.Documents.Run($ad3Text)
        $runAD3.Foreground = [System.Windows.Media.Brushes]::Green
        $CredStatusBlock.Inlines.Add($runAD3)
    } else {
        $runAD3 = New-Object System.Windows.Documents.Run("N/A")
        $runAD3.Foreground = [System.Windows.Media.Brushes]::Gray
        $CredStatusBlock.Inlines.Add($runAD3)
    }

    # Tooltip text
    if ($global:CredsAD2 -and $global:CredsAD2LastUsed) {
        $elapsedAD2   = ($now - $global:CredsAD2LastUsed).TotalMinutes
        $remainingAD2 = [math]::Max(0, [math]::Round($timeoutMinutes - $elapsedAD2,0))
        $ad2Info = "AD2: $($global:CredsAD2.UserName)`n  Last used: $($global:CredsAD2LastUsed.ToString('HH:mm:ss'))`n  Expires in: $remainingAD2 min"
    } else {
        $ad2Info = "AD2: not logged in"
    }

    if ($global:CredsAD3 -and $global:CredsAD3LastUsed) {
        $elapsedAD3   = ($now - $global:CredsAD3LastUsed).TotalMinutes
        $remainingAD3 = [math]::Max(0, [math]::Round($timeoutMinutes - $elapsedAD3,0))
        $ad3Info = "AD3: $($global:CredsAD3.UserName)`n  Last used: $($global:CredsAD3LastUsed.ToString('HH:mm:ss'))`n  Expires in: $remainingAD3 min"
    } else {
        $ad3Info = "AD3: not logged in"
    }

    $CredStatusBlock.ToolTip = "$ad2Info`n`n$ad3Info`n`nSession timeout: $timeoutMinutes minutes of inactivity."
}

Update-CredStatusText

# Disable dropdowns by default
$dropdowns = @(
    $ActionDropdown,
    $OUDropdown,
    $RegionDropdown,
    $CountryDropdown,
    $EntityDropdown,
    $SiteDropdown,
    $WorkstationDropdown
)
$dropdowns | ForEach-Object {
    $_.IsEnabled = $false
    $_.Items.Clear()
}
$ApplyButton.IsEnabled = $false

$ComputerNameBox.Add_TextChanged({
    if ($global:CurrentSearchText -and $ComputerNameBox.Text.Trim() -ine $global:CurrentSearchText) {
        Reset-ADToolsValidatedTarget -Reason 'Search changed. Search again before applying an action.'
    }
})

# Exit
$ExitButton.Add_Click({ $window.Close() })

# SEARCH: try Computer first, then User (sAMAccountName)
$SearchButton.Add_Click({
    $inputName = $ComputerNameBox.Text.Trim()
    if (-not $inputName) { return }
    if (-not (Ensure-ActiveDirectoryModule)) { return }

    # Discard the previous target before starting a new lookup.
    Reset-ADToolsValidatedTarget
    $NameBlock.Text   = ""
    $StatusBlock.Text = ""
    $EnabledBlock.Text = ""
    $DNBlock.Text     = ""
    $StatusBlock.Foreground = "Green"
    $EnabledBlock.Foreground = "Gray"
    $ApplyButton.IsEnabled  = $false

    $global:OUContext         = $null
    $global:CurrentObjectType = $null
    $global:CurrentIdentity   = $null
    $global:CurrentName       = $null

    foreach ($d in $dropdowns) {
        $d.IsEnabled     = $false
        $d.Items.Clear()
        $d.SelectedIndex = -1
    }

    # 1) Try as Computer
    $adComputer = $null
    $prefetchedUser = $null; $userPrefetched = $false
    try {
        if ($global:ADContext.Session) {
            # Through a jump server every read is a network round trip: ask for the computer and the user in one trip
            # (an unknown name is an empty answer). Same properties and rules as the separate reads below.
            $answers = Invoke-SupportToolsAdCommandBatch -Context $global:ADContext -Requests @(
                [pscustomobject]@{ Command = 'Get-ADComputer'; TolerateNotFound = $true; Parameters = @{Identity=$inputName;Properties=@('DistinguishedName','Enabled','ObjectGUID')} },
                [pscustomobject]@{ Command = 'Get-ADUser'; TolerateNotFound = $true; Parameters = @{Identity=$inputName;Properties=@('DistinguishedName','Enabled','ObjectGUID')} })
            $adComputer = @($answers[0]) | Select-Object -First 1
            $prefetchedUser = @($answers[1]) | Select-Object -First 1
            $userPrefetched = $true
        }
        else {
            $adComputer = Invoke-ADToolsRead -Command Get-ADComputer -Parameters @{Server=$ADServer;Identity=$inputName;Properties=@('DistinguishedName','Enabled','ObjectGUID')}
        }
    } catch {
        if ($_.FullyQualifiedErrorId -notmatch 'ADIdentityNotFoundException') {
            $message = Write-ADToolsError -ErrorRecord $_ -Operation "search computer in Active Directory"
            Set-AppStatus -Text $message -Color 'Red'
            return
        }
    }

    if ($adComputer -ne $null) {
        $global:CurrentObjectType = "Computer"
        $global:CurrentIdentity   = $adComputer.DistinguishedName
        $global:CurrentName       = $adComputer.Name
        $NameBlock.Text = $adComputer.Name
        $DNBlock.Text   = $adComputer.DistinguishedName
        if ($adComputer.Enabled) {
            $EnabledBlock.Text = "Enabled"
            $EnabledBlock.Foreground = "Green"
        }
        else {
            $EnabledBlock.Text = "Disabled"
            $EnabledBlock.Foreground = "Red"
        }

        if ($DNBlock.Text -like "*OU=T2,*") {
            $StatusBlock.Text = "Computer found in AD under T2 OU"
            $StatusBlock.Foreground = "Green"
            $global:OUContext = "T2"
        }
        elseif ($DNBlock.Text -like "*OU=T3,*") {
            $StatusBlock.Text = "Computer found in AD under T3 OU"
            $StatusBlock.Foreground = "Green"
            $global:OUContext = "T3"
        }
        else {
            $StatusBlock.Text = "Computer found in AD (OU unknown)"
            $StatusBlock.Foreground = "Orange"
            $global:OUContext = $null
            Add-SummaryLine "This object is outside the supported T2/T3 scope. MOVE and DELETE are disabled." "Orange"
            return
        }

        $global:CurrentObjectGuid = [string]$adComputer.ObjectGUID
        $global:CurrentSearchText = $inputName

        # Enable Action selection
        $ActionDropdown.IsEnabled = $true
        $ActionDropdown.Items.Clear()
        $ActionDropdown.Items.Add("MOVE")   | Out-Null
        $ActionDropdown.Items.Add("DELETE") | Out-Null
        $ActionDropdown.SelectedIndex = -1

        return
    }

# 2) Try as User (sAMAccountName)
    $adUser = $null
    try {
        if ($userPrefetched) { $adUser = $prefetchedUser }
        else { $adUser = Invoke-ADToolsRead -Command Get-ADUser -Parameters @{Server=$ADServer;Identity=$inputName;Properties=@('DistinguishedName','Enabled','ObjectGUID')} }
    } catch {
        if ($_.FullyQualifiedErrorId -notmatch 'ADIdentityNotFoundException') {
            $message = Write-ADToolsError -ErrorRecord $_ -Operation "search user in Active Directory"
            Set-AppStatus -Text $message -Color 'Red'
            return
        }
    }

    if ($adUser -ne $null) {
        $dn = $adUser.DistinguishedName

        # Support users under People in either T2 or T3
        $isPeople = $dn -like "*OU=People,*"
        $isT2     = $dn -like "*OU=T2,*"
        $isT3     = $dn -like "*OU=T3,*"

        if (-not ($isPeople -and ($isT2 -or $isT3))) {
            $NameBlock.Text   = $adUser.Name
            $DNBlock.Text     = $dn
            if ($adUser.Enabled) {
                $EnabledBlock.Text = "Enabled"
                $EnabledBlock.Foreground = "Green"
            }
            else {
                $EnabledBlock.Text = "Disabled"
                $EnabledBlock.Foreground = "Red"
            }
            $StatusBlock.Text = "User found but not in supported OU path (must be under People in T2 or T3)."
            $StatusBlock.Foreground = "Red"
            Add-SummaryLine "This user is outside the supported People/T2/T3 scope. MOVE and DELETE are disabled." "Red"
            return
        }

        $global:CurrentObjectType = "User"
        $global:CurrentIdentity   = $dn
        $global:CurrentName       = $adUser.Name

        if ($isT2) { $global:OUContext = "T2" }
        elseif ($isT3) { $global:OUContext = "T3" }
        else { $global:OUContext = $null }

        $NameBlock.Text = $adUser.Name
        $DNBlock.Text   = $dn
        if ($adUser.Enabled) {
            $EnabledBlock.Text = "Enabled"
            $EnabledBlock.Foreground = "Green"
        }
        else {
            $EnabledBlock.Text = "Disabled"
            $EnabledBlock.Foreground = "Red"
        }

        # Try to show the immediate People subfolder (one level below People) if present
        $peopleFolder = $null
        try {
            $parts = $dn -split ","
            for ($i = 0; $i -lt $parts.Count; $i++) {
                if ($parts[$i] -eq "OU=People") {
                    if ($i -gt 0 -and $parts[$i-1] -like "OU=*") {
                        $peopleFolder = ($parts[$i-1] -replace "^OU=")
                    }
                    break
                }
            }
        } catch { }

        if ($global:OUContext -eq "T2") {
            if ($peopleFolder) {
                $StatusBlock.Text = "User found in AD under T2 (People\$peopleFolder)"
            } else {
                $StatusBlock.Text = "User found in AD under T2"
            }
        }
        elseif ($global:OUContext -eq "T3") {
            if ($peopleFolder) {
                $StatusBlock.Text = "User found in AD under T3 (People\$peopleFolder)"
            } else {
                $StatusBlock.Text = "User found in AD under T3"
            }
        }
        else {
            $StatusBlock.Text = "User found in AD (OU unknown)"
            $StatusBlock.Foreground = "Orange"
        }

        if ($global:OUContext -eq "T2" -or $global:OUContext -eq "T3") {
            $StatusBlock.Foreground = "Green"
        }

        $global:CurrentObjectGuid = [string]$adUser.ObjectGUID
        $global:CurrentSearchText = $inputName

        # Enable Action selection
        $ActionDropdown.IsEnabled = $true
        $ActionDropdown.Items.Clear()
        $ActionDropdown.Items.Add("MOVE")   | Out-Null
        $ActionDropdown.Items.Add("DELETE") | Out-Null
        $ActionDropdown.SelectedIndex = -1

        return
    }

    # 3) Not in on-premises AD: look in Entra ID (cloud-only devices and users). Read-only.
    $StatusBlock.Text = "Not found in AD. Searching Entra ID..."
    $StatusBlock.Foreground = "Orange"
    Set-AppStatus "Not found in AD. Searching Entra ID (Microsoft sign-in may be requested)..."
    $window.Dispatcher.Invoke([Action] {}, [System.Windows.Threading.DispatcherPriority]::Background)
    $entraObject = $null
    try {
        $entraObject = Find-ADToolsEntraObject -Name $inputName
    } catch {
        $message = Write-ADToolsError -ErrorRecord $_ -Operation "search Entra ID"
        $StatusBlock.Text = "Not found in AD. Entra ID search failed."
        $StatusBlock.Foreground = "Red"
        Add-SummaryLine ("Entra ID search failed: {0}" -f $message) "Red"
        Set-AppStatus -Text $message -Color 'Red'
        return
    }
    if ($entraObject) {
        Show-ADToolsEntraResult -Result $entraObject
        return
    }

    # Nothing found
    $StatusBlock.Text = "Object not found in AD or Entra ID"
    $StatusBlock.Foreground = "Red"
    Set-AppStatus "Ready."
})

$ComputerNameBox.Add_KeyDown({
    if ($_.Key -eq "Return") {
        $SearchButton.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Button]::ClickEvent)))
        $_.Handled = $true
    }
})

function Update-ApplyButtonAndSummary {
    $ApplyButton.IsEnabled = $false

    if (-not (Test-ADToolsValidatedTarget)) {
        Clear-Summary
        return
    }

    if (-not $ActionDropdown.SelectedItem) {
        Clear-Summary
        return
    }

    $action = $ActionDropdown.SelectedItem

    # DELETE: always allowed once an object is found
    if ($action -eq "DELETE") {
        Clear-Summary
        if ($DNBlock.Text) {
            Add-SummaryLine ("Requesting deletion of: {0}" -f $NameBlock.Text) "Red"
            Add-SummaryLine ("From: {0}" -f $DNBlock.Text) "Black"
            $ApplyButton.IsEnabled = $true
        }
        return
    }

    if ($action -ne "MOVE") {
        Clear-Summary
        return
    }

    # MOVE
    if ($global:CurrentObjectType -eq "Computer") {
        $ou      = $OUDropdown.SelectedItem
        $region  = $RegionDropdown.SelectedItem
        $country = $CountryDropdown.SelectedItem
        $entity  = $EntityDropdown.SelectedItem
        $site    = $SiteDropdown.SelectedItem
        $ws      = $WorkstationDropdown.SelectedItem

        # Special case: _AUTOPILOT
        if ($region -eq "_AUTOPILOT") {
            Clear-Summary
            if ($DNBlock.Text) {
                Add-SummaryLine ("Requesting move to _AUTOPILOT") "DarkBlue"
                Add-SummaryLine ("From: {0}" -f $DNBlock.Text) "Black"
                Add-SummaryLine ("To:   OU=_AUTOPILOT,OU=EL,DC=ELCORP,DC=GROUP") "DarkGreen"
                $ApplyButton.IsEnabled = $true
            }
            return
        }

        if ($ou -and $region -and $country -and $entity -and $site -and $ws) {
            $targetDN = "OU={0},OU=Workstations,OU={1},OU={2},OU={3},OU={4},OU={5},OU=EL,DC=ELCORP,DC=GROUP" -f `
                $ws, $site, $entity, $country, $region, $ou

            Clear-Summary
            Add-SummaryLine ("Requesting move of computer '{0}'" -f $NameBlock.Text) "DarkBlue"
            Add-SummaryLine ("From: {0}" -f $DNBlock.Text) "Black"
            Add-SummaryLine ("To:   {0}" -f $targetDN) "DarkGreen"
            $ApplyButton.IsEnabled = $true
        }
        else {
            Clear-Summary
        }
    }
    elseif ($global:CurrentObjectType -eq "User") {
        $ou      = $OUDropdown.SelectedItem
        $region  = $RegionDropdown.SelectedItem
        $country = $CountryDropdown.SelectedItem
        $entity  = $EntityDropdown.SelectedItem
        $site    = $SiteDropdown.SelectedItem
        $folder  = $WorkstationDropdown.SelectedItem   # People subfolder (dynamic)

        if ($ou -and $region -and $country -and $entity -and $site -and $folder) {
            $targetDN = "OU={0},OU=People,OU={1},OU={2},OU={3},OU={4},OU={5},OU=EL,DC=ELCORP,DC=GROUP" -f `
                $folder, $site, $entity, $country, $region, $ou

            Clear-Summary
            Add-SummaryLine ("Requesting move of user '{0}'" -f $NameBlock.Text) "DarkBlue"
            Add-SummaryLine ("From: {0}" -f $DNBlock.Text) "Black"
            Add-SummaryLine ("To:   {0}" -f $targetDN) "DarkGreen"
            $ApplyButton.IsEnabled = $true
        }
        else {
            Clear-Summary
        }
    }
    else {
        Clear-Summary
    }
}

# Action selection
$ActionDropdown.Add_SelectionChanged({
    $selectedAction = $ActionDropdown.SelectedItem

    # Reset dependent dropdowns (except Action)
    foreach ($d in @($OUDropdown, $RegionDropdown, $CountryDropdown, $EntityDropdown, $SiteDropdown, $WorkstationDropdown)) {
        $d.IsEnabled     = $false
        $d.Items.Clear()
        $d.SelectedIndex = -1
    }

    if ($selectedAction -eq "MOVE") {
        # Prepare OU dropdown
        $OUDropdown.IsEnabled = $true
        $OUDropdown.Items.Clear()

        if ($global:CurrentObjectType -eq "User") {
            $OUDropdown.Items.Add("T2") | Out-Null
            $OUDropdown.Items.Add("T3") | Out-Null
        }
        else {
            $OUDropdown.Items.Add("T2") | Out-Null
            $OUDropdown.Items.Add("T3") | Out-Null
        }
        $OUDropdown.SelectedIndex = -1
    }

    Update-ApplyButtonAndSummary
})

# OU selection
$OUDropdown.Add_SelectionChanged({
    $selectedOU = $OUDropdown.SelectedItem
    if (-not $selectedOU) { return }
    if (-not (Ensure-ActiveDirectoryModule)) { return }

    $RegionDropdown.Items.Clear()
    $CountryDropdown.Items.Clear()
    $EntityDropdown.Items.Clear()
    $SiteDropdown.Items.Clear()
    $WorkstationDropdown.Items.Clear()

    $RegionDropdown.IsEnabled      = $true
    $CountryDropdown.IsEnabled     = $false
    $EntityDropdown.IsEnabled      = $false
    $SiteDropdown.IsEnabled        = $false
    $WorkstationDropdown.IsEnabled = $false

    $baseOU = "OU={0},OU=EL,DC=ELCORP,DC=GROUP" -f $selectedOU

    try {
        $regions = Invoke-ADToolsRead -Command Get-ADOrganizationalUnit -Parameters @{Server=$ADServer;Filter='*';SearchBase=$baseOU;SearchScope='OneLevel'} |
                   Sort-Object Name

        foreach ($r in $regions) {
            $ouName = ($r.DistinguishedName -split ",")[0] -replace "^OU="
            if ($ouName -in @("_GLOBAL","_GLOBAL_SECURE")) { continue }
            if ($global:CurrentObjectType -eq "User" -and $ouName -eq "_AUTOPILOT") { continue }
            $RegionDropdown.Items.Add($ouName) | Out-Null
        }
        $RegionDropdown.SelectedIndex = -1
    } catch {
        $message = Write-ADToolsError -ErrorRecord $_ -Operation "load Regions"
        [System.Windows.MessageBox]::Show("Error loading Regions: " + $message)
    }

    Update-ApplyButtonAndSummary
})

# Region selection
$RegionDropdown.Add_SelectionChanged({
    $selectedRegion = $RegionDropdown.SelectedItem
    if (-not $selectedRegion) { return }
    if (-not (Ensure-ActiveDirectoryModule)) { return }

    $CountryDropdown.Items.Clear()
    $EntityDropdown.Items.Clear()
    $SiteDropdown.Items.Clear()
    $WorkstationDropdown.Items.Clear()

    $CountryDropdown.IsEnabled     = $false
    $EntityDropdown.IsEnabled      = $false
    $SiteDropdown.IsEnabled        = $false
    $WorkstationDropdown.IsEnabled = $false

    if ($global:CurrentObjectType -eq "Computer" -and $selectedRegion -eq "_AUTOPILOT") {
        Update-ApplyButtonAndSummary
        return
    }

    $ou = $OUDropdown.SelectedItem
    if (-not $ou) { return }

    $CountryDropdown.IsEnabled = $true

    $baseOU = "OU={0},OU={1},OU=EL,DC=ELCORP,DC=GROUP" -f $selectedRegion, $ou

    try {
        $countries = Invoke-ADToolsRead -Command Get-ADOrganizationalUnit -Parameters @{Server=$ADServer;Filter='*';SearchBase=$baseOU;SearchScope='OneLevel'} |
                     Sort-Object Name

        foreach ($c in $countries) {
            $ouName = ($c.DistinguishedName -split ",")[0] -replace "^OU="
            $CountryDropdown.Items.Add($ouName) | Out-Null
        }
        $CountryDropdown.SelectedIndex = -1
    } catch {
        $message = Write-ADToolsError -ErrorRecord $_ -Operation "load Countries"
        [System.Windows.MessageBox]::Show("Error loading Countries: " + $message)
    }

    Update-ApplyButtonAndSummary
})

# Country selection
$CountryDropdown.Add_SelectionChanged({
    $selectedCountry = $CountryDropdown.SelectedItem
    $selectedRegion  = $RegionDropdown.SelectedItem
    $selectedOU      = $OUDropdown.SelectedItem

    if (-not ($selectedCountry -and $selectedRegion -and $selectedOU)) { return }
    if (-not (Ensure-ActiveDirectoryModule)) { return }

    $EntityDropdown.Items.Clear()
    $SiteDropdown.Items.Clear()
    $WorkstationDropdown.Items.Clear()

    $EntityDropdown.IsEnabled      = $true
    $SiteDropdown.IsEnabled        = $false
    $WorkstationDropdown.IsEnabled = $false

    $baseOU = "OU={0},OU={1},OU={2},OU=EL,DC=ELCORP,DC=GROUP" -f `
        $selectedCountry, $selectedRegion, $selectedOU

    try {
        $entities = Invoke-ADToolsRead -Command Get-ADOrganizationalUnit -Parameters @{Server=$ADServer;Filter='*';SearchBase=$baseOU;SearchScope='OneLevel'} |
                    Sort-Object Name

        foreach ($e in $entities) {
            $ouName = ($e.DistinguishedName -split ",")[0] -replace "^OU="
            $EntityDropdown.Items.Add($ouName) | Out-Null
        }
        $EntityDropdown.SelectedIndex = -1
    } catch {
        $message = Write-ADToolsError -ErrorRecord $_ -Operation "load Entities"
        [System.Windows.MessageBox]::Show("Error loading Entities: " + $message)
    }

    Update-ApplyButtonAndSummary
})

# Entity selection
$EntityDropdown.Add_SelectionChanged({
    $selectedEntity  = $EntityDropdown.SelectedItem
    $selectedCountry = $CountryDropdown.SelectedItem
    $selectedRegion  = $RegionDropdown.SelectedItem
    $selectedOU      = $OUDropdown.SelectedItem

    if (-not ($selectedEntity -and $selectedCountry -and $selectedRegion -and $selectedOU)) { return }
    if (-not (Ensure-ActiveDirectoryModule)) { return }

    $SiteDropdown.Items.Clear()
    $WorkstationDropdown.Items.Clear()

    $SiteDropdown.IsEnabled        = $true
    $WorkstationDropdown.IsEnabled = $false

    $baseOU = "OU={0},OU={1},OU={2},OU={3},OU=EL,DC=ELCORP,DC=GROUP" -f `
        $selectedEntity, $selectedCountry, $selectedRegion, $selectedOU

    try {
        $sites = Invoke-ADToolsRead -Command Get-ADOrganizationalUnit -Parameters @{Server=$ADServer;Filter='*';SearchBase=$baseOU;SearchScope='OneLevel'} |
                 Sort-Object Name

        foreach ($s in $sites) {
            $ouName = ($s.DistinguishedName -split ",")[0] -replace "^OU="
            $SiteDropdown.Items.Add($ouName) | Out-Null
        }
        $SiteDropdown.SelectedIndex = -1
    } catch {
        $message = Write-ADToolsError -ErrorRecord $_ -Operation "load Sites"
        [System.Windows.MessageBox]::Show("Error loading Sites: " + $message)
    }

    Update-ApplyButtonAndSummary
})

# Site selection
$SiteDropdown.Add_SelectionChanged({
    $selectedSite    = $SiteDropdown.SelectedItem
    $selectedEntity  = $EntityDropdown.SelectedItem
    $selectedCountry = $CountryDropdown.SelectedItem
    $selectedRegion  = $RegionDropdown.SelectedItem
    $selectedOU      = $OUDropdown.SelectedItem

    if (-not ($selectedSite -and $selectedEntity -and $selectedCountry -and $selectedRegion -and $selectedOU)) { return }
    if (-not (Ensure-ActiveDirectoryModule)) { return }

    $WorkstationDropdown.Items.Clear()

    if ($global:CurrentObjectType -eq "Computer") {
        $WorkstationDropdown.IsEnabled = $true

        $baseOU = "OU=Workstations,OU={0},OU={1},OU={2},OU={3},OU={4},OU=EL,DC=ELCORP,DC=GROUP" -f `
            $selectedSite, $selectedEntity, $selectedCountry, $selectedRegion, $selectedOU

        try {
            $wsOUs = Invoke-ADToolsRead -Command Get-ADOrganizationalUnit -Parameters @{Server=$ADServer;Filter='*';SearchBase=$baseOU;SearchScope='OneLevel'} |
                     Sort-Object Name

            foreach ($w in $wsOUs) {
                $ouName = ($w.DistinguishedName -split ",")[0] -replace "^OU="
                $WorkstationDropdown.Items.Add($ouName) | Out-Null
            }
            $WorkstationDropdown.SelectedIndex = -1
        } catch {
            $message = Write-ADToolsError -ErrorRecord $_ -Operation "load Workstations"
            [System.Windows.MessageBox]::Show("Error loading Workstations: " + $message)
        }
    }
    elseif ($global:CurrentObjectType -eq "User") {
        $WorkstationDropdown.IsEnabled = $true

        $baseOU = "OU=People,OU={0},OU={1},OU={2},OU={3},OU={4},OU=EL,DC=ELCORP,DC=GROUP" -f `
            $selectedSite, $selectedEntity, $selectedCountry, $selectedRegion, $selectedOU

        try {
            $userOUs = Invoke-ADToolsRead -Command Get-ADOrganizationalUnit -Parameters @{Server=$ADServer;Filter='*';SearchBase=$baseOU;SearchScope='OneLevel'} |
                       Sort-Object Name

            foreach ($u in $userOUs) {
                $ouName = ($u.DistinguishedName -split ",")[0] -replace "^OU="
                $WorkstationDropdown.Items.Add($ouName) | Out-Null
            }
            $WorkstationDropdown.SelectedIndex = -1
        } catch {
            $message = Write-ADToolsError -ErrorRecord $_ -Operation "load People subfolders"
            [System.Windows.MessageBox]::Show("Error loading People subfolders: " + $message)
        }
    }

    Update-ApplyButtonAndSummary
})

# Workstation/User folder selection
$WorkstationDropdown.Add_SelectionChanged({
    Update-ApplyButtonAndSummary
})

# Helper to obtain cached credentials (with 30min timeout)
function Get-AdminCredential {
    param(
        [Parameter(Mandatory=$true)]
        [ValidateSet("AD2","AD3")]
        [string]$Type
    )

    $now = Get-Date
    $timeoutMinutes = 30

    if ($Type -eq "AD2") {
        if ($global:CredsAD2 -and $global:CredsAD2LastUsed) {
            if (($now - $global:CredsAD2LastUsed).TotalMinutes -ge $timeoutMinutes) {
                $global:CredsAD2 = $null
                $global:CredsAD2LastUsed = $null
            }
        }
        if (-not $global:CredsAD2) {
            $global:CredsAD2 = Read-SupportToolsCredential -Message "Enter AD2 credentials"
        }
        $global:CredsAD2LastUsed = $now
        Update-CredStatusText
        return $global:CredsAD2
    }
    else {
        if ($global:CredsAD3 -and $global:CredsAD3LastUsed) {
            if (($now - $global:CredsAD3LastUsed).TotalMinutes -ge $timeoutMinutes) {
                $global:CredsAD3 = $null
                $global:CredsAD3LastUsed = $null
            }
        }
        if (-not $global:CredsAD3) {
            $global:CredsAD3 = Read-SupportToolsCredential -Message "Enter AD3 credentials"
        }
        $global:CredsAD3LastUsed = $now
        Update-CredStatusText
        return $global:CredsAD3
    }
}

# APPLY
$ApplyButton.Add_Click({
    $selectedAction = $ActionDropdown.SelectedItem

    if (-not (Test-ADToolsValidatedTarget) -or $selectedAction -notin @('MOVE', 'DELETE')) {
        [System.Windows.MessageBox]::Show("Please search for an object and select an action.")
        return
    }
    if (-not (Ensure-ActiveDirectoryModule)) { return }
    if (-not (Test-ADToolsValidatedTarget)) { return }
    $targetGuid = $global:CurrentObjectGuid
    $targetIdentity = $global:CurrentIdentity
    $targetType = $global:CurrentObjectType

    # Track which credential type we used in this operation
    $credType = $null

    try {
        $adObj      = $null
        $originalDN = $null
        $creds      = $null

        $readCommand = if ($targetType -eq 'User') { 'Get-ADUser' } else { 'Get-ADComputer' }
        $adObj = Invoke-ADToolsRead -Command $readCommand -Parameters @{Server=$ADServer;Identity=$targetGuid;Properties=@('DistinguishedName')}
        $originalDN = $adObj.DistinguishedName

        if ($originalDN -ine $targetIdentity) {
            Reset-ADToolsValidatedTarget -Reason 'The selected object location changed. Search again before applying an action.'
            return
        }
        if ($targetType -eq 'User' -and $originalDN -notlike '*OU=People,*') {
            Reset-ADToolsValidatedTarget -Reason 'The selected user is outside the supported People OU scope.'
            return
        }
        if ($originalDN -like '*OU=T2,*') {
            $credType = 'AD2'
        }
        elseif ($originalDN -like '*OU=T3,*') {
            $credType = 'AD3'
        }
        else {
            Reset-ADToolsValidatedTarget -Reason 'Cannot determine OU (T2 or T3). Search again before applying an action.'
            return
        }
        $creds = Get-AdminCredential -Type $credType
        if (-not $creds) {
            Set-AppStatus -Text 'Action canceled. No credential was supplied.' -Color 'Orange'
            return
        }

        # Store the AD2/AD3 account that is authorized to stage the request.
        $requester = $creds.UserName
        $newValue = ""

        if ($selectedAction -eq "DELETE") {
            $newValue = "$requester;DELETE"
        }
        elseif ($selectedAction -eq "MOVE") {
            if ($global:CurrentObjectType -eq "User") {
                $region  = $RegionDropdown.SelectedItem
                $country = $CountryDropdown.SelectedItem
                $entity  = $EntityDropdown.SelectedItem
                $site    = $SiteDropdown.SelectedItem
                $folder  = $WorkstationDropdown.SelectedItem

                if (-not ($OUDropdown.SelectedItem -and $region -and $country -and $entity -and $site -and $folder)) {
                    [System.Windows.MessageBox]::Show("Please complete all selections before applying the action.")
                    return
                }

                $newOU = "OU={0},OU=People,OU={1},OU={2},OU={3},OU={4},OU={5},OU=EL,DC=ELCORP,DC=GROUP" -f `
                    $folder, $site, $entity, $country, $region, $OUDropdown.SelectedItem
                $newValue = "$requester;MOVE;$newOU"
            }
            else {
                $ou      = $OUDropdown.SelectedItem
                $region  = $RegionDropdown.SelectedItem
                $country = $CountryDropdown.SelectedItem
                $entity  = $EntityDropdown.SelectedItem
                $site    = $SiteDropdown.SelectedItem
                $ws      = $WorkstationDropdown.SelectedItem

                if ($region -eq "_AUTOPILOT") {
                    $newOU = "OU=_AUTOPILOT,OU=EL,DC=ELCORP,DC=GROUP"
                }
                else {
                    if (-not ($ou -and $region -and $country -and $entity -and $site -and $ws)) {
                        [System.Windows.MessageBox]::Show("Please complete all selections before applying the action.")
                        return
                    }

                    $newOU = "OU={0},OU=Workstations,OU={1},OU={2},OU={3},OU={4},OU={5},OU=EL,DC=ELCORP,DC=GROUP" -f `
                        $ws, $site, $entity, $country, $region, $ou
                }

                $newValue = "$requester;MOVE;$newOU"
            }
        }

        if (-not (Test-ADToolsValidatedTarget) -or $global:CurrentObjectGuid -ine $targetGuid) {
            return
        }

        # Resolve writes and verification by GUID, never by editable search text.
        Invoke-ADToolsCommand -Command Set-ADObject -Credential $creds -Parameters @{
            Server   = $ADServer
            Identity = $targetGuid
            Replace  = @{ msExchMailboxMoveBatchName = $newValue }
        }

        $verifyObject = Invoke-ADToolsCommand -Command Get-ADObject -Credential $creds -Parameters @{
            Server     = $ADServer
            Identity   = $targetGuid
            Properties = 'msExchMailboxMoveBatchName'
        }

        $savedValue = [string]$verifyObject.msExchMailboxMoveBatchName

        if ($savedValue -ne $newValue) {
            throw "The write command completed, but msExchMailboxMoveBatchName was not confirmed on $ADServer."
        }

        # Summary
        if ($SummaryBox -eq $null -or $SummaryBox.Document -eq $null) {
            [System.Windows.MessageBox]::Show("Error: SummaryBox is not available.")
            return
        }

        Clear-Summary

        if ($selectedAction -eq "DELETE") {
            Add-SummaryLine ("Action: DELETE") "Red"
        }
        else {
            Add-SummaryLine ("Action: MOVE") "Green"
        }

        Add-SummaryLine ("Object type: {0}" -f $global:CurrentObjectType) "Blue"
        Add-SummaryLine ("Name: {0}" -f $global:CurrentName) "Blue"
        Add-SummaryLine ("Requested by: {0}" -f $requester) "Purple"
        Add-SummaryLine ("Confirmed on: {0}" -f $ADServer) "Purple"
        Add-SummaryLine ("From: {0}" -f $originalDN) "DarkBlue"

        if ($selectedAction -eq "MOVE") {
            Add-SummaryLine ("To:   {0}" -f $newOU) "DarkGreen"
        }

        Add-SummaryLine "Saved to: msExchMailboxMoveBatchName" "DarkRed"
        Add-SummaryLine ("Confirmed value: {0}" -f $savedValue) "DarkRed"

    } catch {
        $msg = $_.Exception.Message
        Write-SupportToolsLog -Level Error -Message ("AD Tools APPLY failed for object type '{0}' and action '{1}': {2}" -f $global:CurrentObjectType, $selectedAction, $msg)

        if ($msg -like "*The server has rejected the client credentials*") {
            # Clear cached credential for safety
            if ($credType -eq "AD2") {
                $global:CredsAD2 = $null
                $global:CredsAD2LastUsed = $null
            }
            if ($credType -eq "AD3") {
                $global:CredsAD3 = $null
                $global:CredsAD3LastUsed = $null
            }
            Update-CredStatusText

            [System.Windows.MessageBox]::Show(
                "The server rejected the $credType credentials. " +
                "Password may be wrong or the account may be locked out. " +
                "Cached credentials for $credType were cleared; please try again."
            )
        }
        else {
            [System.Windows.MessageBox]::Show("Error applying action: " + $msg)
        }
    }
})

# Show the selected environment and release the jump server session on close.
$environmentText = "Environment: {0} | {1} | DC: {2} | User: {3}" -f $global:ADContext.Profile.Name,
    $(if ($global:ADContext.Profile.JumpServer) { "Jump server: $($global:ADContext.Profile.JumpServer)" } else { 'Direct connection' }),
    $ADServer, $global:ADContext.Credential.UserName
Set-AppStatus -Text $environmentText -Color '#1F6FB2'
$window.Title = "AD Tools - $($global:ADContext.Profile.Name) - EssilorLuxottica Support Tools"
$window.Add_Closed({ Disconnect-SupportToolsAdEnvironment $global:ADContext })

# Show the interface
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
$versionBar = Add-SupportToolsVersionBar -Window $window -Root (Split-Path -Parent $PSScriptRoot) -Tool 'ADTools'
$window.ShowDialog()
