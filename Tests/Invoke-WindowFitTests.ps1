[CmdletBinding()]param()
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase,System.Windows.Forms
Import-Module (Join-Path $root 'Core\SupportTools.Version.psm1') -Force
$script:Count=0
function Assert-Test($Condition,$Message){ if(-not $Condition){ throw "Assertion failed: $Message" }; $script:Count++ }
$null=New-Object Windows.Application
$area=[Windows.SystemParameters]::WorkArea

# Oversized window placed far off screen.
$window=New-Object Windows.Window
$window.Width=$area.Width+1500; $window.Height=$area.Height+1500; $window.MinHeight=$area.Height+800
$window.WindowStartupLocation='Manual'; $window.Left=-4000; $window.Top=-3000; $window.ShowInTaskbar=$false
$null=Set-SupportToolsWindowFit $window
$timer=New-Object Windows.Threading.DispatcherTimer; $timer.Interval=[TimeSpan]::FromMilliseconds(900)
$timer.Add_Tick({ $timer.Stop(); $window.Close() })
$timer.Start(); $null=$window.ShowDialog()
Assert-Test ($window.ActualWidth -le $area.Width+1) 'Window width must not exceed the work area.'
Assert-Test ($window.ActualHeight -le $area.Height+1) 'Window height must not exceed the work area.'
Assert-Test ($window.Left -ge $area.Left-1 -and ($window.Left+$window.ActualWidth) -le $area.Right+1) 'Window must be horizontally inside the work area.'
Assert-Test ($window.Top -ge $area.Top-1 -and ($window.Top+$window.ActualHeight) -le $area.Bottom+1) 'Window must be vertically inside the work area, with its title bar reachable.'

# A normal window keeps its size and position.
$small=New-Object Windows.Window
$small.Width=500; $small.Height=300; $small.WindowStartupLocation='Manual'; $small.Left=$area.Left+60; $small.Top=$area.Top+60; $small.ShowInTaskbar=$false
$null=Set-SupportToolsWindowFit $small
$timer2=New-Object Windows.Threading.DispatcherTimer; $timer2.Interval=[TimeSpan]::FromMilliseconds(900)
$timer2.Add_Tick({ $timer2.Stop(); $small.Close() })
$timer2.Start(); $null=$small.ShowDialog()
Assert-Test ([Math]::Abs($small.Width-500) -lt 1 -and [Math]::Abs($small.Height-300) -lt 1) 'A window that fits must keep its size.'
Assert-Test ([Math]::Abs($small.Left-($area.Left+60)) -lt 1 -and [Math]::Abs($small.Top-($area.Top+60)) -lt 1) 'A window that fits must keep its position.'
"PASS: $script:Count window-fit assertions; oversized and off-screen windows are clamped, normal windows untouched."
