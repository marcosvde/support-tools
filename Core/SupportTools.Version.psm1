#requires -Version 5.1
Import-Module (Join-Path $PSScriptRoot 'SupportTools.Distribution.psm1') -ErrorAction Stop
# Dark theme for every window of every tool (one process-wide handler; set SUPPORTTOOLS_THEME=light to opt out).
try { Import-Module (Join-Path $PSScriptRoot 'SupportTools.Theme.psm1') -ErrorAction Stop; Enable-SupportToolsDarkTheme } catch { }
function Get-SupportToolsVersionInfo {
    param([string]$Root, [string]$Tool)
    $metadataPath = Join-Path $Root 'release.json'
    if (-not (Test-Path -LiteralPath $metadataPath)) {
        return [pscustomobject]@{ Suite = 'Legacy'; Tool = $Tool; Version = 'Unversioned'; Build = 'Unknown'; Modified = $true; Report = 'Support Tools: Legacy / unversioned installation' }
    }
    $metadata = Read-SupportToolsJson $metadataPath
    $entry = $metadata.Modules.PSObject.Properties[$Tool]
    if (-not $entry) { throw "Missing tool version metadata: $Tool" }
    $modified = $false
    $manifestPath = Join-Path $Root 'release-files.json'
    if (-not (Test-Path -LiteralPath $manifestPath)) { $modified = $true }
    else {
        $manifest = Read-SupportToolsJson $manifestPath
        if ($manifest.Build -cne $metadata.Build) { $modified = $true }
        foreach ($file in $manifest.Files | Where-Object {
            $_.Path -in @('release.json','payload-manifest.json') -or
            ([IO.Path]::GetExtension($_.Path) -in @('.ps1','.psm1','.cs','.json','.csv') -and
            ($Tool -in @('Dashboard','Updater') -or $_.Path -like 'Core\*' -or $_.Path -like ($entry.Value.Folder + '\*') -or $_.Path -ceq $entry.Value.Entry))
        }) {
            $path = Resolve-SupportToolsContainedPath $Root $file.Path
            if (-not (Test-Path -LiteralPath $path) -or (Get-SupportToolsSha256 $path) -ine $file.Hash) { $modified = $true; break }
        }
    }
    $state = if ($modified) { 'Modified / incomplete release' } else { 'Release files verified' }
    $report = "Support Tools: $($metadata.Version)`r`nTool: $Tool $($entry.Value.Version)`r`nBuild: $($metadata.Build)`r`nReleased: $($metadata.Released)`r`nSource: $state"
    [pscustomobject]@{ Suite = $metadata.Version; Tool = $Tool; Version = $entry.Value.Version; Build = $metadata.Build; Modified = $modified; Report = $report }
}

function Get-SupportToolsWindowWorkArea {
    # Usable desktop area (taskbar excluded) of the monitor the window is on, in WPF units.
    param($Window)
    $source = $null
    try { $source = [Windows.PresentationSource]::FromVisual($Window) } catch { }
    if (-not $source) { return [Windows.SystemParameters]::WorkArea }
    $handle = (New-Object Windows.Interop.WindowInteropHelper $Window).Handle
    $screen = [Windows.Forms.Screen]::FromHandle($handle)
    $scale = $source.CompositionTarget.TransformToDevice
    $area = $screen.WorkingArea
    return (New-Object Windows.Rect ($area.Left / $scale.M11), ($area.Top / $scale.M22), ($area.Width / $scale.M11), ($area.Height / $scale.M22))
}

function Set-SupportToolsWindowFit {
    # Keeps a window inside the screen: never larger than the work area and always reachable
    # (title bar visible), also after the user switches to a smaller monitor or resolution.
    param([Parameter(Mandatory)]$Window)
    Add-Type -AssemblyName PresentationFramework, WindowsBase, System.Windows.Forms
    $state = @{ Busy = $false }
    # Event handlers do not see module functions; capture the helper itself.
    $getArea = ${function:Get-SupportToolsWindowWorkArea}
    $originalMin = @{ Width = $Window.MinWidth; Height = $Window.MinHeight }
    $originalMax = @{ Width = $Window.MaxWidth; Height = $Window.MaxHeight }
    $fit = {
        param([bool]$Hard)
        if ($state.Busy -or $Window.WindowState -ne [Windows.WindowState]::Normal) { return }
        $state.Busy = $true
        try {
            $area = & $getArea $Window
            if ($area.Width -le 0 -or $area.Height -le 0) { return }
            $Window.MaxWidth = [Math]::Min($originalMax.Width, $area.Width)
            $Window.MaxHeight = [Math]::Min($originalMax.Height, $area.Height)
            $Window.MinWidth = [Math]::Min($originalMin.Width, $area.Width)
            $Window.MinHeight = [Math]::Min($originalMin.Height, $area.Height)
            if (-not [double]::IsNaN($Window.Width) -and $Window.Width -gt $area.Width) { $Window.Width = $area.Width }
            if (-not [double]::IsNaN($Window.Height) -and $Window.Height -gt $area.Height) { $Window.Height = $area.Height }
            $width = if ($Window.ActualWidth -gt 0) { [Math]::Min($Window.ActualWidth, $area.Width) } else { $Window.Width }
            $height = if ($Window.ActualHeight -gt 0) { [Math]::Min($Window.ActualHeight, $area.Height) } else { $Window.Height }
            if ([double]::IsNaN($Window.Left) -or [double]::IsNaN($Window.Top) -or [double]::IsNaN($width) -or [double]::IsNaN($height)) { return }
            if ($Hard) {
                $left = [Math]::Max($area.Left, [Math]::Min($Window.Left, $area.Right - $width))
                $top = [Math]::Max($area.Top, [Math]::Min($Window.Top, $area.Bottom - $height))
            }
            else {
                # While the user drags, only rescue a window whose title bar is out of reach.
                $left = [Math]::Max($area.Left + 80 - $width, [Math]::Min($Window.Left, $area.Right - 80))
                $top = [Math]::Max($area.Top, [Math]::Min($Window.Top, $area.Bottom - 40))
            }
            if ([Math]::Abs($left - $Window.Left) -gt 0.5) { $Window.Left = $left }
            if ([Math]::Abs($top - $Window.Top) -gt 0.5) { $Window.Top = $top }
        }
        catch { }
        finally { $state.Busy = $false }
    }.GetNewClosure()
    # Before the first show: cap the size by the primary work area so the window opens inside it.
    $primary = [Windows.SystemParameters]::WorkArea
    $Window.MaxWidth = [Math]::Min($originalMax.Width, $primary.Width)
    $Window.MaxHeight = [Math]::Min($originalMax.Height, $primary.Height)
    $Window.MinWidth = [Math]::Min($originalMin.Width, $primary.Width)
    $Window.MinHeight = [Math]::Min($originalMin.Height, $primary.Height)
    $Window.Add_SourceInitialized({ & $fit $true }.GetNewClosure())
    $Window.Add_Loaded({ & $fit $true }.GetNewClosure())
    $Window.Add_ContentRendered({ & $fit $true }.GetNewClosure())
    $Window.Add_SizeChanged({ & $fit $true }.GetNewClosure())
    # Display or resolution switches and docking: re-check regularly on the UI thread.
    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromSeconds(1.5)
    $timer.Add_Tick({ & $fit $false }.GetNewClosure())
    $timer.Start()
    $Window.Add_Closed({ $timer.Stop() }.GetNewClosure())
    return $fit
}

function Add-SupportToolsVersionBar {
    param($Window, [string]$Root, [string]$Tool, [switch]$NoLease)
    Add-Type -AssemblyName PresentationFramework
    if (-not $NoLease) {
        $lease = Open-SupportToolsInstallationLease $Root
        # Keep the lease for the process lifetime, including pending background cleanup.
        if (-not (Get-Variable SupportToolsInstallationLeases -Scope Global -ErrorAction SilentlyContinue)) { $global:SupportToolsInstallationLeases = New-Object Collections.ArrayList }
        $null = $global:SupportToolsInstallationLeases.Add($lease)
    }
    $version = Get-SupportToolsVersionInfo $Root $Tool
    $label = '{0} v{1} | Suite {2} | {3}' -f $Tool,$version.Version,$version.Suite,$version.Build
    if ($version.Modified) { $label += ' | MODIFIED' }
    $Window.Title += ' - v' + $version.Version
    $dock = New-Object Windows.Controls.DockPanel
    $bar = New-Object Windows.Controls.DockPanel
    $bar.Background = [Windows.Media.Brushes]::AliceBlue
    $bar.LastChildFill = $true
    $copy = New-Object Windows.Controls.Button
    $copy.Content = 'COPY VERSION'; $copy.Margin = '6,4,8,4'; $copy.Padding = '8,2'
    $copy.ToolTip = $version.Report
    $copy.Add_Click({ try { [Windows.Clipboard]::SetText($version.Report) } catch { [Windows.MessageBox]::Show($Window, $_.Exception.Message, 'Copy Version') | Out-Null } }.GetNewClosure())
    [Windows.Controls.DockPanel]::SetDock($copy, 'Right'); $null = $bar.Children.Add($copy)
    $text = New-Object Windows.Controls.TextBlock
    $text.Text = $label; $text.Margin = '12,7,4,7'; $text.VerticalAlignment = 'Center'; $text.TextWrapping = 'Wrap'
    $null = $bar.Children.Add($text)
    [Windows.Controls.DockPanel]::SetDock($bar, 'Top'); $null = $dock.Children.Add($bar)
    $content = $Window.Content; $Window.Content = $null; $null = $dock.Children.Add($content); $Window.Content = $dock
    $null = Set-SupportToolsWindowFit $Window
    return $bar
}
Export-ModuleMember -Function Get-SupportToolsVersionInfo,Add-SupportToolsVersionBar,Set-SupportToolsWindowFit
