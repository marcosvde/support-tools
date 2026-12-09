#requires -Version 5.1
[CmdletBinding()]param()
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
$root = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'Core\SupportTools.Theme.psm1') -Force
$script:count = 0
function Assert-Test($Value, $Message) { if (-not $Value) { throw $Message }; $script:count++ }
function Get-Color([string]$Hex) { [Windows.Media.ColorConverter]::ConvertFromString($Hex) }

# Color rules: light page colors go dark, dark text goes light, colors that already suit a dark UI stay.
foreach ($light in '#FFFFFF', '#F3F5F7', '#F8FAFC', '#E0E0E0') {
    $mapped = Convert-SupportToolsColor -Color (Get-Color $light) -Role Background
    Assert-Test ($mapped.R -lt 100 -and $mapped.G -lt 100 -and $mapped.B -lt 100) "Light background $light must become dark."
}
foreach ($dark in '#152238', '#243447', '#5A6673', '#000000') {
    $mapped = Convert-SupportToolsColor -Color (Get-Color $dark) -Role Foreground
    Assert-Test ($mapped.R -gt 150 -and $mapped.G -gt 150 -and $mapped.B -gt 150) "Dark text $dark must become light."
}
$errorText = Convert-SupportToolsColor -Color (Get-Color '#B00020') -Role Foreground
Assert-Test ($errorText.R -gt 200 -and $errorText.G -gt 80) 'Dark red text must stay red but become readable.'
foreach ($keep in '#2B2B2B', '#343434', '#3C5A82', '#E5484D', '#1F6FB2', '#7FB8F5') {
    Assert-Test ((Convert-SupportToolsColor -Color (Get-Color $keep) -Role Background) -eq (Get-Color $keep)) "$keep must not change as a background (dark UI palette)."
}
foreach ($keep in '#7FB8F5', '#6ED282', '#F5A524', '#FF7878', '#E6E6E6', '#969696', '#FFFFFF') {
    Assert-Test ((Convert-SupportToolsColor -Color (Get-Color $keep) -Role Foreground) -eq (Get-Color $keep)) "$keep must not change as text (dark UI palette)."
}
Assert-Test ((Convert-SupportToolsColor -Color ([Windows.Media.Colors]::Transparent) -Role Background) -eq [Windows.Media.Colors]::Transparent) 'Transparent must stay transparent.'

# Every tool window: after theming, no element keeps a light background or a dark text color.
$tools = @(
    'ADTools\ADTools_GUI.ps1', 'LAPSLookup\LAPSLookup_GUI.ps1', 'RemoveApps\RemoveApps_GUI.ps1', 'NetworkDrives\NetworkDrives_GUI.ps1',
    'Labzilla\InstallLabzilla_GUI.ps1', 'ScreenConnect\InstallScreenConnect_GUI.ps1', 'GlobalProtect\UpdateGlobalProtectPortal_GUI.ps1',
    'EmployeePortal\EmployeePortal_GUI.ps1', 'PrinterManagement\PrinterManagement_Remote_GUI.ps1', 'ADLockoutMonitor\ADLockoutMonitor_Console.ps1',
    'Update-SupportTools.ps1', 'Start-dashboard.ps1')
function Get-Unthemed($Element, $Found) {
    $check = {
        param($e, $property, $role)
        $brush = $e.GetValue($property) -as [Windows.Media.SolidColorBrush]
        if ($brush -and (Convert-SupportToolsColor -Color $brush.Color -Role $role) -ne $brush.Color) { $Found.Add("$($e.GetType().Name).$property $($brush.Color)") }
    }
    if ($Element -is [Windows.Controls.Control]) { & $check $Element ([Windows.Controls.Control]::BackgroundProperty) 'Background'; & $check $Element ([Windows.Controls.Control]::ForegroundProperty) 'Foreground' }
    elseif ($Element -is [Windows.Controls.Border]) { & $check $Element ([Windows.Controls.Border]::BackgroundProperty) 'Background' }
    elseif ($Element -is [Windows.Controls.TextBlock]) { & $check $Element ([Windows.Controls.TextBlock]::ForegroundProperty) 'Foreground' }
    elseif ($Element -is [Windows.Controls.Panel]) { & $check $Element ([Windows.Controls.Panel]::BackgroundProperty) 'Background' }
    foreach ($child in [Windows.LogicalTreeHelper]::GetChildren($Element)) { if ($child -is [Windows.DependencyObject]) { Get-Unthemed $child $Found } }
}
foreach ($relative in $tools) {
    $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root $relative), [ref]$null, [ref]$null)
    $assignments = @($ast.FindAll({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -match '\$\w*xaml\w*$' }, $true))
    $windows = 0
    foreach ($assignment in $assignments) {
        $value = & ([scriptblock]::Create($assignment.Extent.Text + "`n`$xaml"))
        $text = if ($value -is [xml]) { $value.OuterXml } else { [string]$value }
        if ($text -notmatch '<Window') { continue }
        $window = [Windows.Markup.XamlReader]::Parse($text)
        try {
            Set-SupportToolsDarkTheme -Window $window
            $window.Content.Measure([Windows.Size]::new(900, 700)); $window.Content.Arrange([Windows.Rect]::new(0, 0, 900, 700)); $window.Content.UpdateLayout()
            Update-SupportToolsElementTheme $window
            $left = New-Object 'System.Collections.Generic.List[string]'
            Get-Unthemed $window $left
            Assert-Test ($left.Count -eq 0) ("$relative still has unthemed colors: " + (($left | Select-Object -First 4) -join '; '))
            $windowBrush = $window.Background -as [Windows.Media.SolidColorBrush]
            Assert-Test ($windowBrush -and $windowBrush.Color.R -lt 80) "$relative window background must be dark."
            Assert-Test ($window.Resources.MergedDictionaries.Count -ge 1) "$relative must receive the dark styles."
            $windows++
        }
        finally { $window.Close() }
    }
    Assert-Test ($windows -ge 1) "$relative must define at least one themed window."
}

# Every tool loads the theme through the version module; the opt-out variable is honored.
$versionText = Get-Content -LiteralPath (Join-Path $root 'Core\SupportTools.Version.psm1') -Raw
Assert-Test ($versionText -match 'SupportTools\.Theme\.psm1' -and $versionText -match 'Enable-SupportToolsDarkTheme') 'The version module must enable the dark theme for every tool.'
$themeText = Get-Content -LiteralPath (Join-Path $root 'Core\SupportTools.Theme.psm1') -Raw
Assert-Test ($themeText -match "SUPPORTTOOLS_THEME -eq 'light'") 'SUPPORTTOOLS_THEME=light must opt out of the dark theme.'
# The dashboard registers the theme before its first window (the environment dialog opens before the dashboard).
$dashboardText = [IO.File]::ReadAllText((Join-Path $root 'Start-dashboard.ps1'))
$themeAt = $dashboardText.IndexOf('SupportTools.Theme.psm1'); $environmentAt = $dashboardText.IndexOf('$null = Request-DashboardEnvironment')
Assert-Test ($themeAt -gt 0 -and $environmentAt -gt $themeAt) 'The dark theme must be registered before the environment dialog opens.'
"PASS: $script:count dark theme assertions; color rules, dashboard palette preserved and $($tools.Count) tool windows fully themed."
