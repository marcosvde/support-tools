#requires -Version 5.1
[CmdletBinding()]param()
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework
$root=Split-Path -Parent $PSScriptRoot
$output=Join-Path $root 'output\dashboard-layout-2026-12-04'
$null=New-Item -ItemType Directory -Path $output -Force
Import-Module (Join-Path $root 'Core\SupportTools.Version.psm1') -Force
$tokens=$null;$errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'Start-dashboard.ps1'),[ref]$tokens,[ref]$errors)
if($errors.Count){throw ($errors.Message -join '; ')}
$assignment=@($ast.EndBlock.Statements|Where-Object{$_ -is [Management.Automation.Language.AssignmentStatementAst] -and $_.Left.Extent.Text -match '\$xaml$'})[0]
. ([scriptblock]::Create($assignment.Extent.Text))
$function=@($ast.EndBlock.Statements|Where-Object{$_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -eq 'Set-DashboardInitialBounds'})[0]
. ([scriptblock]::Create($function.Extent.Text))
$source=$ast.Extent.Text;$start=$source.IndexOf('$versionBar.Margin =');$end=$source.IndexOf('$updateButton.Add_Click',$start)
$toolbarSource=$source.Substring($start,$end-$start)
$script:count=0
function Assert-Test($Value,$Message){if(-not $Value){throw $Message};$script:count++}
function Get-Bounds($Element,$Ancestor){$Element.TransformToAncestor($Ancestor).TransformBounds([Windows.Rect]::new(0,0,$Element.ActualWidth,$Element.ActualHeight))}
function Update-Layout($Content){$Content.UpdateLayout();$Content.Dispatcher.Invoke([Windows.Threading.DispatcherPriority]::Background,[Action]{})|Out-Null;$Content.UpdateLayout()}
$results=@()
foreach($case in @(
 @{Name='initial';Width=944;Height=742;Scrollable=$false},
 @{Name='maximized';Width=1912;Height=1028;Scrollable=$false},
 @{Name='small';Width=824;Height=602;Scrollable=$true}
)){
 $window=[Windows.Markup.XamlReader]::Parse($xaml.OuterXml)
 try{
  $versionBar=Add-SupportToolsVersionBar $window $root 'Dashboard' -NoLease
  . ([scriptblock]::Create($toolbarSource))
  $window.Content.Background=$window.Background
  $size=[Windows.Size]::new($case.Width,$case.Height)
  $window.Content.Measure($size);$window.Content.Arrange([Windows.Rect]::new($size));Update-Layout $window.Content
  $content=$window.FindName('DashboardContent');$scroll=$window.FindName('ToolsScroll');$network=$window.FindName('NetworkDrivesButton');$exit=$window.FindName('ExitButton')
  $contentBounds=Get-Bounds $content $window.Content;$barBounds=Get-Bounds $versionBar $window.Content;$updateBounds=Get-Bounds $updateButton $window.Content
  Assert-Test ([Math]::Abs($contentBounds.Left-$barBounds.Left) -lt 1) ($case.Name+': version row must align with dashboard content.')
  Assert-Test ([Math]::Abs($contentBounds.Right-$barBounds.Right) -lt 1) ($case.Name+': action row must align with dashboard right margin.')
  Assert-Test ($updateBounds.Right -le $case.Width-20) ($case.Name+': UPDATES must retain a right inset.')
  Assert-Test ($content.ActualWidth -le 1320.1) ($case.Name+': maximized content must remain bounded.')
  Assert-Test ((Get-Bounds $exit $window.Content).Bottom -le $case.Height) ($case.Name+': footer must remain visible.')
  Assert-Test ($case.Scrollable -or ($scroll.ScrollableHeight -le 1)) ($case.Name+': scrolling should only appear when needed.')
  if($scroll.ScrollableHeight -gt 1){$scroll.ScrollToEnd();Update-Layout $window.Content;Assert-Test ($scroll.VerticalOffset -gt 0) 'Small windows must scroll to the last tool.'}
  $networkBounds=Get-Bounds $network $scroll
  Assert-Test ($networkBounds.Top -ge -1 -and $networkBounds.Bottom -le $scroll.ActualHeight+1) ($case.Name+': Network Drives must be fully visible at the appropriate scroll position.')
  $tools=@($xaml.SelectNodes('//*[local-name()="Button" and @Style="{StaticResource ToolIconButton}"]'))
  Assert-Test ($tools.Count -eq 8) 'The eight compact tool icons must remain (AD Tools and LAPS are reached through the single search).'
  $bitmap=[Windows.Media.Imaging.RenderTargetBitmap]::new($case.Width,$case.Height,96,96,[Windows.Media.PixelFormats]::Pbgra32);$bitmap.Render($window.Content)
  $encoder=[Windows.Media.Imaging.PngBitmapEncoder]::new();$encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
  $stream=[IO.File]::Create((Join-Path $output ('dashboard-'+$case.Name+'.png')));try{$encoder.Save($stream)}finally{$stream.Dispose()}
  $results+=[pscustomobject]@{Case=$case.Name;ClientWidth=$case.Width;ClientHeight=$case.Height;ContentWidth=$content.ActualWidth;ToolViewport=$scroll.ViewportHeight;ToolExtent=$scroll.ExtentHeight;ScrollOffset=$scroll.VerticalOffset;NetworkBottom=$networkBounds.Bottom;UpdateRightInset=$case.Width-$updateBounds.Right}
 }finally{$window.Close()}
}
$boundsWindow=[Windows.Markup.XamlReader]::Parse($xaml.OuterXml)
try{
 Set-DashboardInitialBounds $boundsWindow ([Windows.Rect]::new(0,0,800,600))
 Assert-Test ($boundsWindow.Width -le 800 -and $boundsWindow.Height -le 600 -and $boundsWindow.MinWidth -le 800 -and $boundsWindow.MinHeight -le 600) 'Initial bounds must fit a smaller work area.'
}finally{$boundsWindow.Close()}
$results|ConvertTo-Json -Depth 5|Set-Content -LiteralPath (Join-Path $output 'layout-results.json') -Encoding UTF8
"PASS: $script:count actual WPF layout assertions; initial/maximized/small clients, complete Network Drives, inset actions and work-area fit."
