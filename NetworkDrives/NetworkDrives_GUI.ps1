#requires -Version 5.1
<##
Network Drives - ScreenConnect Command Generator
Fresh, standalone version based on the previously supplied WPF layout and
owner-provided ScreenConnect mapping workflow.
No AD/Entra lookup, LAPS, WinRM, registry writes or mappings run by this GUI.
Run: %SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -STA -File .\NetworkDrives_GUI.ps1
##>
[CmdletBinding()]
param([switch]$PassThru)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework

function ConvertTo-DriveDefinition {
    param([Parameter(Mandatory)][string]$Letter, [Parameter(Mandatory)][string]$Path)
    $drive = $Letter.Trim().TrimEnd(':').ToUpperInvariant()
    $unc = $Path.Trim().TrimEnd('\')
    if ($drive -cnotmatch '^[D-Z]$') {
        throw 'Drive letter must be between D: and Z:.'
    }
    if ($unc -notmatch '^\\\\[^\\/]+\\[^\\/]+(?:\\[^\r\n]*)?$') {
        throw 'Network path must be a UNC path such as \\server\share.'
    }
    if ($unc -match '[\x00-\x1F]' -or $unc.Contains('"')) {
        throw 'Network path contains unsupported characters.'
    }
    [pscustomobject]@{Letter = "${drive}:"; Path = $unc}
}

function New-ScreenConnectUserSessionCommand {
    param([Parameter(Mandatory)][string]$WorkerScript)
    $start = @'
#!ps
#timeout=120000
$ErrorActionPreference = 'Stop'
$inner = @'
'@
    $finish = @'
$user = (Get-CimInstance Win32_ComputerSystem).UserName
if (-not $user) { Write-Output 'ERROR: No console user logged on.'; return }
$runId = [Guid]::NewGuid().ToString('N')
$name = 'NetworkDrives_' + $runId
$log = Join-Path $env:ProgramData ($name + '.log')
$vbs = Join-Path $env:ProgramData ($name + '.vbs')
$registered = $false
$completed = $false
try {
    $logForScript = $log.Replace("'", "''")
    $wrapped = "& {`n$inner`n} *>&1 | Out-File -FilePath '$logForScript' -Encoding UTF8"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($wrapped))
    $vbsCode = 'CreateObject("WScript.Shell").Run "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden -EncodedCommand ' + $encoded + '", 0, True'
    [IO.File]::WriteAllText($vbs, $vbsCode, [Text.Encoding]::ASCII)
    $action = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument ('//B //Nologo "' + $vbs + '"')
    $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive
    Register-ScheduledTask -TaskName $name -Action $action -Principal $principal -Force | Out-Null
    $registered = $true
    Start-ScheduledTask -TaskName $name
    $watch = [Diagnostics.Stopwatch]::StartNew()
    do {
        Start-Sleep -Seconds 2
        $state = (Get-ScheduledTask -TaskName $name -ErrorAction Stop).State
        if ((Test-Path -LiteralPath $log) -and $state -ne 'Running') {
            $completed = $true
            break
        }
    } while ($watch.Elapsed.TotalSeconds -lt 90)
    Write-Output '========== NETWORK DRIVES =========='
    Write-Output ('Computer: ' + $env:COMPUTERNAME)
    Write-Output ("User: $user")
    Write-Output ''
    if ($completed -and (Test-Path -LiteralPath $log)) { Get-Content -LiteralPath $log }
    elseif (-not $completed) { Write-Output 'ERROR: Timed out or task produced no result log.' }
} catch {
    Write-Output ('ERROR: ' + $_.Exception.Message)
} finally {
    if ($registered -and -not $completed) {
        try { Stop-ScheduledTask -TaskName $name -ErrorAction Stop } catch {
            Write-Output ('WARNING: Unable to stop task: ' + $_.Exception.Message)
        }
    }
    if ($registered) {
        try { Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction Stop } catch {
            Write-Output ('WARNING: Unable to remove task ' + $name + ': ' + $_.Exception.Message)
        }
    }
    Remove-Item -LiteralPath $vbs -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $log -Force -ErrorAction SilentlyContinue
}
'@
    # Close the generated single-quoted here-string, then append the outer script.
    return ($start + "`r`n" + $WorkerScript + "`r`n" + "'@" + "`r`n" + $finish)
}

function New-ScreenConnectCommand {
    param([Parameter(Mandatory)][object[]]$Drives)
    if ($Drives.Count -eq 0) { throw 'Select at least one drive.' }
    $seen = @{}
    $entries = foreach ($drive in $Drives) {
        $item = ConvertTo-DriveDefinition -Letter ([string]$drive.Letter) -Path ([string]$drive.Path)
        if ($seen.ContainsKey($item.Letter)) { throw "Duplicate drive letter: $($item.Letter)" }
        $seen[$item.Letter] = $true
        $safePath = $item.Path.Replace("'", "''")
        "    [pscustomobject]@{ Letter = '$($item.Letter)'; Path = '$safePath' }"
    }
    # This is the user-session worker executed by the owner-provided ScreenConnect
    # flow. Map/re-map *only* entries in the list. No unselected drive is touched.
    $worker = @'
$ErrorActionPreference = 'Continue'
$drives = @(
__DRIVE_ENTRIES__
)
Write-Output 'Operation: MAP / REMAP'
Write-Output ''
$ok = 0; $failed = 0; $skipped = 0
foreach ($item in $drives) {
    $d = [string]$item.Letter
    $letter = $d.TrimEnd(':')
    $path = [string]$item.Path
    try {
        $local = @([IO.DriveInfo]::GetDrives() | Where-Object {
            $_.Name -eq "$d\" -and $_.DriveType -ne [IO.DriveType]::Network
        })
        if ($local.Count -gt 0) {
            Write-Output ("{0}: SKIPPED - LOCAL DRIVE" -f $d)
            Write-Output '   Reason: This letter is occupied by a local drive.'
            Write-Output ''
            $skipped++
            continue
        }
        $smb = Get-SmbMapping -LocalPath $d -ErrorAction SilentlyContinue
        $reg = Get-ItemProperty -LiteralPath "HKCU:\Network\$letter" -ErrorAction SilentlyContinue
        $hadMapping = ($null -ne $smb -or $null -ne $reg)
        if ($hadMapping) {
            $old = if ($null -ne $smb) { $smb.RemotePath } else { $reg.RemotePath }
            $removed = & net.exe use $d /delete /y 2>&1
            $removeExit = $LASTEXITCODE
            if ($removeExit -ne 0 -and $null -ne $smb) {
                Write-Output ("{0}: FAILED - COULD NOT REMOVE" -f $d)
                Write-Output ("   Previous: {0}" -f $old)
                Write-Output ("   Reason: {0}" -f ($removed -join ' '))
                Write-Output ''
                $failed++
                continue
            }
            # Remove a stale remembered entry only for a selected drive.
            if ($null -ne $reg) {
                Remove-Item -LiteralPath "HKCU:\Network\$letter" -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
        $result = & net.exe use $d $path /persistent:yes 2>&1
        if ($LASTEXITCODE -eq 0) {
            if ($hadMapping) {
                Write-Output ("{0}: SUCCESS - REMAPPED" -f $d)
                Write-Output ("   Previous: {0}" -f $old)
            } else {
                Write-Output ("{0}: SUCCESS - CREATED" -f $d)
            }
            Write-Output ("   Path: {0}" -f $path)
            Write-Output ''
            $ok++
        } else {
            Write-Output ("{0}: FAILED - COULD NOT MAP" -f $d)
            Write-Output ("   Path: {0}" -f $path)
            if ($hadMapping) { Write-Output ("   Previous: {0} (removal attempted)" -f $old) }
            Write-Output ("   Reason: {0}" -f ($result -join ' '))
            Write-Output ''
            $failed++
        }
    } catch {
        Write-Output ("{0}: FAILED - ERROR" -f $d)
        Write-Output ("   Path: {0}" -f $path)
        Write-Output ("   Reason: {0}" -f $_.Exception.Message)
        Write-Output ''
        $failed++
    }
}
Write-Output '---------- RESULT SUMMARY ----------'
Write-Output ("Successful: {0}" -f $ok)
Write-Output ("Failed:     {0}" -f $failed)
Write-Output ("Skipped:    {0}" -f $skipped)
Write-Output 'net use success does not independently verify share access.'
Write-Output 'Unselected drives were not modified by this command.'
'@
    $worker = $worker.Replace('__DRIVE_ENTRIES__', ($entries -join "`r`n"))

    # Preserve the command format already validated in ScreenConnect.
    return (New-ScreenConnectUserSessionCommand -WorkerScript $worker)
}

function New-ScreenConnectNetworkDriveListCommand {
    # This read-only report is executed in the same interactive user context as
    # the already-tested ScreenConnect mapping command. Merge by drive letter.
    # No network reachability probe is performed, and saved != connected.
    $worker = @'
$ErrorActionPreference = 'Continue'
Write-Output 'Operation: LIST (READ ONLY)'
Write-Output ''
$items = @{}
$warnings = New-Object System.Collections.Generic.List[string]

# SMB mappings visible to the current logon session; status is only what
# Windows reports, not an independent access test.
try {
    $smbMappings = @(Get-SmbMapping -ErrorAction Stop)
    foreach ($mapping in $smbMappings) {
        $letter = ([string]$mapping.LocalPath).ToUpperInvariant()
        if ($letter -notmatch '^[A-Z]:$') { continue }
        if (-not $items.ContainsKey($letter)) {
            $items[$letter] = [pscustomobject]@{
                Letter = $letter; LivePath = ''; SavedPath = ''
                Connection = 'NOT VERIFIED'
            }
        }
        $items[$letter].LivePath = [string]$mapping.RemotePath
        $smbStatus = [string]$mapping.Status
        if (-not [string]::IsNullOrWhiteSpace($smbStatus)) {
            $items[$letter].Connection = 'REPORTED ' + $smbStatus.ToUpperInvariant()
        }
    }
} catch {
    $warnings.Add('SMB inventory unavailable: ' + $_.Exception.Message)
}

# Additional mappings surfaced by PowerShell's FileSystem provider.
# DisplayRoot is a UNC path for mapped network drives; local disks are ignored.
try {
    foreach ($drive in @(Get-PSDrive -PSProvider FileSystem -ErrorAction Stop)) {
        $letter = ([string]$drive.Name).ToUpperInvariant() + ':'
        $unc = [string]$drive.DisplayRoot
        if ($letter -notmatch '^[A-Z]:$' -or $unc -notmatch '^\\\\') { continue }
        if (-not $items.ContainsKey($letter)) {
            $items[$letter] = [pscustomobject]@{
                Letter = $letter; LivePath = ''; SavedPath = ''
                Connection = 'NOT VERIFIED'
            }
        }
        if ([string]::IsNullOrWhiteSpace($items[$letter].LivePath)) {
            $items[$letter].LivePath = $unc
        }
    }
} catch {
    $warnings.Add('FileSystem inventory unavailable: ' + $_.Exception.Message)
}

# Remembered connections stored in the console user's HKCU profile.
try {
    $savedKeys = @(Get-ChildItem -LiteralPath 'HKCU:\Network' -ErrorAction SilentlyContinue)
    foreach ($key in $savedKeys) {
        $letter = ([string]$key.PSChildName).ToUpperInvariant() + ':'
        if ($letter -notmatch '^[A-Z]:$') { continue }
        try {
            $properties = Get-ItemProperty -LiteralPath $key.PSPath -ErrorAction Stop
            if (-not $items.ContainsKey($letter)) {
                $items[$letter] = [pscustomobject]@{
                    Letter = $letter; LivePath = ''; SavedPath = ''
                    Connection = 'NOT VERIFIED'
                }
            }
            $items[$letter].SavedPath = [string]$properties.RemotePath
        } catch {
            $warnings.Add(('Could not read saved mapping {0}: {1}' -f $letter, $_.Exception.Message))
        }
    }
} catch {
    $warnings.Add('Saved mappings unavailable: ' + $_.Exception.Message)
}

Write-Output '---------- DRIVES FOUND ----------'
$savedCount = 0
if ($items.Count -eq 0) { Write-Output 'No mapped or remembered network drive letters were found.' }
foreach ($entry in @($items.Values | Sort-Object Letter)) {
    $saved = (-not [string]::IsNullOrWhiteSpace($entry.SavedPath))
    if ($saved) { $savedCount++ }
    $path = if (-not [string]::IsNullOrWhiteSpace($entry.LivePath)) {
        $entry.LivePath
    } elseif ($saved) {
        $entry.SavedPath
    } else {
        '(path not available)'
    }
    $label = ''
    if ($entry.Letter -eq 'P:' -and $path -ieq '\\caes1233.ca.essilor.pvt\PUBLIC') {
        $label = ' PUBLIC'
    } elseif ($entry.Letter -eq 'T:' -and $path -ieq '\\ca.essilor.pvt\dep') {
        $label = ' DEP'
    }
    Write-Output ("{0}{1}" -f $entry.Letter, $label)
    Write-Output ("   Path: {0}" -f $path)
    Write-Output ("   Saved: {0} | Connection: {1}" -f $(if ($saved) { 'YES' } else { 'NOT FOUND' }), $entry.Connection)
    if ($saved -and -not [string]::IsNullOrWhiteSpace($entry.LivePath) -and $entry.LivePath -ine $entry.SavedPath) {
        Write-Output ("   Note: saved path differs: {0}" -f $entry.SavedPath)
    }
    Write-Output ''
}
Write-Output '---------- SUMMARY ----------'
Write-Output ("Total drive letters found: {0}" -f $items.Count)
Write-Output ("Saved profile mappings:   {0}" -f $savedCount)
if ($warnings.Count -gt 0) {
    foreach ($warning in $warnings) { Write-Output ('WARNING: ' + $warning) }
}
Write-Output 'READ ONLY - No drives were changed.'
Write-Output 'Connection status is reported/not verified, not a live share access test.'
'@
    return (New-ScreenConnectUserSessionCommand -WorkerScript $worker)
}

[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Network Drives - ScreenConnect Command Generator"
        Height="690" Width="900" MinHeight="620" MinWidth="780"
        WindowStartupLocation="CenterScreen" Background="#F4F6F8">
    <Window.Resources>
        <Style TargetType="Button">
            <Setter Property="MinHeight" Value="32"/>
            <Setter Property="Padding" Value="12,4"/>
            <Setter Property="Background" Value="#FFFFFF"/>
            <Setter Property="BorderBrush" Value="#AEBAC6"/>
            <Setter Property="Cursor" Value="Hand"/>
        </Style>
        <Style x:Key="Panel" TargetType="Border">
            <Setter Property="Background" Value="#FFFFFF"/>
            <Setter Property="BorderBrush" Value="#D4DEE7"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="CornerRadius" Value="6"/>
            <Setter Property="Padding" Value="16"/>
        </Style>
    </Window.Resources>
    <Grid Margin="20">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <StackPanel Margin="0,0,0,14">
            <TextBlock Text="Network Drives" FontSize="26" FontWeight="SemiBold" Foreground="#152238"/>
            <TextBlock Text="ScreenConnect Command Generator" FontSize="13" Foreground="#5A6673" Margin="0,4,0,0"/>
        </StackPanel>
        <Border Grid.Row="1" Style="{StaticResource Panel}" Margin="0,0,0,10">
            <StackPanel>
                <TextBlock Text="Standard drives" FontWeight="SemiBold" Foreground="#172B4D" Margin="0,0,0,8"/>
                <CheckBox Name="PublicCheck" Content="P Drive - PUBLIC  &gt;  \\caes1233.ca.essilor.pvt\public" Margin="0,0,0,8"/>
                <CheckBox Name="DepartmentCheck" Content="T Drive - DEP  &gt;  \\ca.essilor.pvt\dep"/>
            </StackPanel>
        </Border>
        <Border Grid.Row="2" Style="{StaticResource Panel}" Margin="0,0,0,10">
            <StackPanel>
                <TextBlock Text="Custom Network Drive" FontWeight="SemiBold" Foreground="#172B4D" Margin="0,0,0,8"/>
                <Grid>
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="110"/>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                    </Grid.ColumnDefinitions>
                    <StackPanel Margin="0,0,10,0">
                        <TextBlock Text="Drive Letter"/>
                        <TextBox Name="LetterBox" Height="29" MaxLength="2" ToolTip="D: to Z:"/>
                    </StackPanel>
                    <StackPanel Grid.Column="1" Margin="0,0,10,0">
                        <TextBlock Text="Network Path"/>
                        <TextBox Name="PathBox" Height="29" ToolTip="UNC path, for example \\server\share"/>
                    </StackPanel>
                    <Button Grid.Column="2" Name="AddButton" Content="ADD DRIVE" VerticalAlignment="Bottom"/>
                </Grid>
            </StackPanel>
        </Border>
        <Border Grid.Row="3" Style="{StaticResource Panel}" Margin="0,0,0,10">
            <Grid>
                <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
                <TextBlock Text="Selected drives" FontWeight="SemiBold" Foreground="#172B4D" Margin="0,0,0,8"/>
                <DataGrid Grid.Row="1" Name="SelectionGrid" AutoGenerateColumns="False" IsReadOnly="True"
                          CanUserAddRows="False" GridLinesVisibility="Horizontal" AlternatingRowBackground="#F8FAFC">
                    <DataGrid.Columns>
                        <DataGridTextColumn Header="Drive Letter" Binding="{Binding Letter}" Width="110"/>
                        <DataGridTextColumn Header="Network Path" Binding="{Binding Path}" Width="*"/>
                        <DataGridTemplateColumn Header="Remove" Width="100">
                            <DataGridTemplateColumn.CellTemplate>
                                <DataTemplate>
                                    <Button Content="REMOVE" Tag="RemoveDrive" Padding="6,2" MinHeight="24"/>
                                </DataTemplate>
                            </DataGridTemplateColumn.CellTemplate>
                        </DataGridTemplateColumn>
                    </DataGrid.Columns>
                </DataGrid>
            </Grid>
        </Border>
        <StackPanel Grid.Row="4">
            <TextBlock Name="StatusText" Text="Generate mapping commands for selected drives, or a read-only list command for the logged-on user."
                       Foreground="#37516B" TextWrapping="Wrap" Margin="0,0,0,10"/>
            <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
                <Button Name="ListButton" Content="LIST DRIVES COMMAND" Margin="0,0,8,0"/>
                <Button Name="ClearButton" Content="CLEAR SELECTION" Margin="0,0,8,0"/>
                <Button Name="GenerateButton" Content="GENERATE COMMAND" Margin="0,0,8,0"/>
                <Button Name="CopyButton" Content="COPY COMMAND" IsEnabled="False"/>
            </StackPanel>
        </StackPanel>
    </Grid>
</Window>
'@
$reader = New-Object System.Xml.XmlNodeReader $xaml
try { $window = [Windows.Markup.XamlReader]::Load($reader) }
finally { $reader.Close() }

$selection = [Collections.ObjectModel.ObservableCollection[object]]::new()
$grid = $window.FindName('SelectionGrid')
$grid.ItemsSource = $selection
$publicCheck = $window.FindName('PublicCheck')
$departmentCheck = $window.FindName('DepartmentCheck')
$status = $window.FindName('StatusText')
$copyButton = $window.FindName('CopyButton')
$script:GeneratedCommand = $null

function Clear-GeneratedNetworkDriveCommand {
    $script:GeneratedCommand = $null
    $copyButton.IsEnabled = $false
}
function Set-StandardNetworkDrive {
    param($CheckBox, [string]$Letter, [string]$Path)
    Clear-GeneratedNetworkDriveCommand
    if ($CheckBox.IsChecked) {
        if (@($selection | Where-Object { $_.Letter -eq $Letter }).Count -gt 0) {
            $CheckBox.IsChecked = $false
            $status.Text = "Drive $Letter is already selected. Remove it first."
            return
        }
        $selection.Add([pscustomobject]@{Letter=$Letter; Path=$Path; Source='Standard'})
    } else {
        foreach ($item in @($selection | Where-Object { $_.Letter -eq $Letter -and $_.Source -eq 'Standard' })) {
            $null = $selection.Remove($item)
        }
    }
}
function Remove-SelectedNetworkDrive {
    param($Item)
    if (-not $Item) { return }
    Clear-GeneratedNetworkDriveCommand
    if ($Item.Source -eq 'Standard') {
        if ($Item.Letter -eq 'P:') { $publicCheck.IsChecked = $false }
        elseif ($Item.Letter -eq 'T:') { $departmentCheck.IsChecked = $false }
    } else { $null = $selection.Remove($Item) }
}
function Show-NetworkDriveCommandPreview {
    param([string]$CommandText)
    $preview = New-Object System.Windows.Window
    $preview.Title = 'ScreenConnect - Command Preview'
    $preview.Width = 930
    $preview.Height = 700
    $preview.MinWidth = 700
    $preview.MinHeight = 450
    $preview.Owner = $window
    $preview.WindowStartupLocation = 'CenterOwner'
    $preview.Background = [Windows.Media.Brushes]::White
    $dock = New-Object Windows.Controls.DockPanel
    $dock.Margin = [Windows.Thickness]::new(12)
    $buttonPanel = New-Object Windows.Controls.StackPanel
    $buttonPanel.Orientation = 'Horizontal'
    $buttonPanel.HorizontalAlignment = 'Right'
    $buttonPanel.Margin = [Windows.Thickness]::new(0,8,0,0)
    [Windows.Controls.DockPanel]::SetDock($buttonPanel, [Windows.Controls.Dock]::Bottom)
    $copy = New-Object Windows.Controls.Button
    $copy.Content = 'COPY COMMAND'
    $copy.Padding = [Windows.Thickness]::new(12,6,12,6)
    $copy.Margin = [Windows.Thickness]::new(0,0,8,0)
    $copy.Add_Click({
        try { [Windows.Clipboard]::SetText($script:GeneratedCommand); $status.Text = 'Command copied. Paste it in ScreenConnect > Commands > Run Command.' }
        catch { [Windows.MessageBox]::Show($_.Exception.Message,'Clipboard Error') | Out-Null }
    })
    $close = New-Object Windows.Controls.Button
    $close.Content = 'CLOSE'
    $close.Padding = [Windows.Thickness]::new(12,6,12,6)
    $close.Add_Click({ $preview.Close() })
    $buttonPanel.Children.Add($copy) | Out-Null
    $buttonPanel.Children.Add($close) | Out-Null
    $dock.Children.Add($buttonPanel) | Out-Null
    $text = New-Object Windows.Controls.TextBox
    $text.Text = $CommandText
    $text.IsReadOnly = $true
    $text.AcceptsReturn = $true
    $text.AcceptsTab = $true
    $text.TextWrapping = 'NoWrap'
    $text.HorizontalScrollBarVisibility = 'Auto'
    $text.VerticalScrollBarVisibility = 'Auto'
    $text.FontFamily = [Windows.Media.FontFamily]::new('Consolas')
    $text.FontSize = 12
    $dock.Children.Add($text) | Out-Null
    $preview.Content = $dock
    $null = $preview.ShowDialog()
}

$publicCheck.Add_Checked({Set-StandardNetworkDrive $publicCheck 'P:' '\\caes1233.ca.essilor.pvt\PUBLIC'})
$publicCheck.Add_Unchecked({Set-StandardNetworkDrive $publicCheck 'P:' '\\caes1233.ca.essilor.pvt\PUBLIC'})
$departmentCheck.Add_Checked({Set-StandardNetworkDrive $departmentCheck 'T:' '\\ca.essilor.pvt\dep'})
$departmentCheck.Add_Unchecked({Set-StandardNetworkDrive $departmentCheck 'T:' '\\ca.essilor.pvt\dep'})
$window.FindName('AddButton').Add_Click({
    try {
        $item = ConvertTo-DriveDefinition -Letter $window.FindName('LetterBox').Text -Path $window.FindName('PathBox').Text
        if (@($selection | Where-Object { $_.Letter -eq $item.Letter }).Count -gt 0) { throw "Drive $($item.Letter) already selected." }
        $selection.Add([pscustomobject]@{Letter=$item.Letter; Path=$item.Path; Source='Custom'})
        $window.FindName('LetterBox').Text = ''
        $window.FindName('PathBox').Text = ''
        Clear-GeneratedNetworkDriveCommand
        $status.Text = 'Custom drive added.'
    } catch { $status.Text = 'Cannot add drive: ' + $_.Exception.Message }
})
$grid.AddHandler([Windows.Controls.Button]::ClickEvent, [Windows.RoutedEventHandler]{
    param($sender, $eventArgs)
    $button = $eventArgs.OriginalSource
    if ($button -is [Windows.Controls.Button] -and $button.Tag -eq 'RemoveDrive') {
        Remove-SelectedNetworkDrive -Item $button.DataContext
    }
})
$window.FindName('ClearButton').Add_Click({
    $publicCheck.IsChecked = $false
    $departmentCheck.IsChecked = $false
    $selection.Clear()
    $window.FindName('LetterBox').Text = ''
    $window.FindName('PathBox').Text = ''
    Clear-GeneratedNetworkDriveCommand
    $status.Text = 'Selection cleared.'
})
$window.FindName('ListButton').Add_Click({
    try {
        $script:GeneratedCommand = New-ScreenConnectNetworkDriveListCommand
        $copyButton.IsEnabled = $true
        $status.Text = 'Read-only list command generated. Paste it in ScreenConnect to list the logged-on user drives.'
        Show-NetworkDriveCommandPreview -CommandText $script:GeneratedCommand
    } catch {
        Clear-GeneratedNetworkDriveCommand
        $status.Text = 'Cannot generate list command: ' + $_.Exception.Message
    }
})
$window.FindName('GenerateButton').Add_Click({
    try {
        $script:GeneratedCommand = New-ScreenConnectCommand -Drives @($selection)
        $copyButton.IsEnabled = $true
        $status.Text = "Command generated for $($selection.Count) drive(s). Nothing has been executed."
        Show-NetworkDriveCommandPreview -CommandText $script:GeneratedCommand
    } catch { Clear-GeneratedNetworkDriveCommand; $status.Text = 'Cannot generate command: ' + $_.Exception.Message }
})
$copyButton.Add_Click({
    try {
        if (-not $script:GeneratedCommand) { throw 'Generate a command first.' }
        [Windows.Clipboard]::SetText($script:GeneratedCommand)
        $status.Text = 'Command copied. Paste it in ScreenConnect > Commands > Run Command.'
    } catch { $status.Text = 'Copy failed: ' + $_.Exception.Message }
})

if ($PassThru) { return $window }

Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'Core\SupportTools.Version.psm1') -ErrorAction Stop
$versionBar = Add-SupportToolsVersionBar -Window $window -Root (Split-Path -Parent $PSScriptRoot) -Tool 'NetworkDrives'
$null = $window.ShowDialog()
