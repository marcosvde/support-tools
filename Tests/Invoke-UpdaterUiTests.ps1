#requires -Version 5.1
[CmdletBinding()]param()
$ErrorActionPreference='Stop'
$installation=Split-Path -Parent $PSScriptRoot
Add-Type -AssemblyName PresentationFramework
$source=[IO.File]::ReadAllText((Join-Path $installation 'Update-SupportTools.ps1'))
$source=$source.Replace('$root = $PSScriptRoot',('$root = ' + "'" + $installation.Replace("'","''") + "'"))
$source=$source.Replace('$null=$window.ShowDialog()','# Modal presentation omitted by the fixture.')
. ([scriptblock]::Create($source))
$sourceBox.Text=Join-Path $installation 'output\release-2026-12-03\feed'
Start-UpdateOperation 'Check'
$watch=[Diagnostics.Stopwatch]::StartNew()
try {
 while($state.Operation){
  if($watch.Elapsed.TotalSeconds -gt 30){throw 'Updater check did not finish in its fixture bound.'}
  $frame=New-Object Windows.Threading.DispatcherFrame
  $timer=New-Object Windows.Threading.DispatcherTimer;$timer.Interval=[timespan]::FromMilliseconds(20)
  $timer.Add_Tick({$frame.Continue=$false});$timer.Start();[Windows.Threading.Dispatcher]::PushFrame($frame);$timer.Stop()
 }
 if($status.Text -notlike '*Available: 1.0.0*current*' -or $install.IsEnabled){throw ('Updater must identify the current release and disable reinstall: '+$status.Text)}
 if(-not $sourceBox.IsEnabled -or -not $check.IsEnabled -or $progress.Visibility -ne 'Collapsed'){throw 'Updater must restore controls after a completed check.'}
 $window.Content.Background=$window.Background
 $size=New-Object Windows.Size($window.Width,$window.Height);$window.Content.Measure($size);$window.Content.Arrange((New-Object Windows.Rect($size)));$window.Content.UpdateLayout()
 $bitmap=New-Object Windows.Media.Imaging.RenderTargetBitmap([int]$window.Width,[int]$window.Height,96,96,[Windows.Media.PixelFormats]::Pbgra32);$bitmap.Render($window.Content)
 $encoder=New-Object Windows.Media.Imaging.PngBitmapEncoder;$encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
 $stream=[IO.File]::Create((Join-Path $installation 'output\release-2026-12-03\updater-version.png'));try{$encoder.Save($stream)}finally{$stream.Dispose()}
 'PASS: actual updater UI checks local feed asynchronously, restores controls and identifies current release. No install or external write occurred.'
}finally{Stop-SupportToolsBackgroundRead -State $state;$window.Close()}
