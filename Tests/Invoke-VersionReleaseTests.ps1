#requires -Version 5.1
[CmdletBinding()]param([string]$Feed)
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
if(-not $Feed){$Feed=Join-Path $root 'output\release-2026-12-09\feed'}
Import-Module (Join-Path $root 'Core\SupportTools.Version.psm1') -Force
Import-Module (Join-Path $root 'Core\SupportTools.Distribution.psm1') -Force
Add-Type -AssemblyName PresentationFramework
$metadata=Read-SupportToolsJson (Join-Path $root 'release.json')
$count=0
function Assert-Test($Value,$Message){if(-not $Value){throw $Message};$script:count++}
$fixture=Join-Path $root ('tmp\version-'+[guid]::NewGuid().ToString('N'));$null=New-Item -ItemType Directory -Path $fixture
try {
 foreach($entry in $metadata.Modules.PSObject.Properties){
  $info=Get-SupportToolsVersionInfo $root $entry.Name
  Assert-Test (-not $info.Modified) ('Version integrity failed for '+$entry.Name)
  Assert-Test ($info.Report.Contains($metadata.Build) -and $info.Report.Contains($entry.Value.Version)) 'Version report must identify build and tool version.'
 }
 $latest=Get-SupportToolsLatestRelease $Feed
 Assert-Test ($latest.Descriptor.Build -ceq $metadata.Build) 'Feed and local source must have the same build.'
 $archive=Resolve-SupportToolsContainedPath $Feed $latest.Descriptor.Package
 Assert-Test ((Get-SupportToolsSha256 $archive) -ieq $latest.Descriptor.PackageHash) 'Full application archive hash must match the feed.'
 $initial=Join-Path (Split-Path $archive) ('SupportTools-'+$metadata.Version+'.zip')
 $initialFiles=@($latest.Manifest.Files)+@([pscustomobject]@{Path='release-files.json';Hash=(Get-SupportToolsSha256 (Join-Path $root 'release-files.json'));Length=(Get-Item (Join-Path $root 'release-files.json')).Length})
 $fresh=Join-Path $fixture 'fresh';$null=New-Item -ItemType Directory -Path $fresh
 Expand-SupportToolsVerifiedArchive $initial $fresh $initialFiles
 Assert-Test (-not (Get-SupportToolsVersionInfo $fresh 'Dashboard').Modified) 'Initial ZIP must be a complete verifiable installation.'
 Assert-Test (-not (Test-Path (Join-Path $fresh 'CorePackages\Printer Drivers'))) 'Initial application ZIP must exclude driver binaries.'
 $dashboard=Join-Path $fresh 'Start-dashboard.ps1';[IO.File]::AppendAllText($dashboard,"`r`n# Local edit")
 Assert-Test (Get-SupportToolsVersionInfo $fresh 'Dashboard').Modified 'Source edits must be visible in version reports.'
 $payload=Read-SupportToolsJson (Join-Path $root 'payload-manifest.json')
 Assert-Test (@($payload.Packages | Where-Object Kind -eq 'Driver').Count -eq 10) 'Feed must contain only the ten referenced driver packages.'
 foreach($package in $payload.Packages){
  $path=Resolve-SupportToolsContainedPath $Feed $package.Archive
  Assert-Test ((Get-SupportToolsSha256 $path) -ieq $package.Hash) ('Payload hash failed: '+$package.Name)
  if($package.Kind -eq 'Driver'){$null=Get-SupportToolsPayload $root $package.Name -VerifyOnly}
 }
 # Exercise the real preparation functions against the pinned existing cache.
 # No transport, elevation or printer installation is invoked.
 $tokens=$null;$errors=$null;$printerAst=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'PrinterManagement\PrinterManagement_Remote_GUI.ps1'),[ref]$tokens,[ref]$errors)
 foreach($name in @('Get-PrinterInstallPreparation','Get-InfPackageMissingSourceFiles','Get-DriverPackageSignature')){
  $node=@($printerAst.EndBlock.Statements|Where-Object{$_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -eq $name})[0]
  . ([scriptblock]::Create($node.Extent.Text))
 }
 $draft=Read-SupportToolsJson (Join-Path $root 'PrinterManagement\Data\DriverCatalog.draft.json')
 $driver=@($draft.PSObject.Properties)[0].Value
 $request=@{CatalogRow=[pscustomobject]@{PRINTER='TEST';BRAND='Fixture';MODEL='Fixture';IP='192.0.2.1'};DriverEntry=$driver;DriverRoot=(Join-Path $root 'CorePackages\Printer Drivers');Kind='Prepare'}
 $prepared=Get-PrinterInstallPreparation $request
 $request.Remove('Kind')
 $strictPrepared=& {Set-StrictMode -Version 2.0;Get-PrinterInstallPreparation $request}
 Assert-Test ($prepared.PackageSignature -ceq $strictPrepared.PackageSignature) 'Independent strict-mode revalidation must preserve the eight-field package identity.'
 Assert-Test (@($prepared.PSObject.Properties).Count -eq 8) 'Pinned cache preparation must preserve the elevated helper metadata contract.'
 # Render the actual dashboard XAML without opening a window or invoking service reads.
 $tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'Start-dashboard.ps1'),[ref]$tokens,[ref]$errors)
 $assignment=@($ast.EndBlock.Statements|Where-Object{$_ -is [Management.Automation.Language.AssignmentStatementAst] -and $_.Left.Extent.Text -match '\$xaml$'})[0]
 . ([scriptblock]::Create($assignment.Extent.Text))
 $window=[Windows.Markup.XamlReader]::Parse($xaml.OuterXml)
 $bar=Add-SupportToolsVersionBar $window $root 'Dashboard' -NoLease
 Assert-Test ($window.Title -like '*v1.0.0*') 'Window title must include the tool version.'
 Assert-Test (@($bar.Children|Where-Object Content -eq 'COPY VERSION').Count -eq 1) 'Version strip must offer the version report.'
 $size=New-Object Windows.Size($window.Width,$window.Height)
 $window.Content.Background=$window.Background
 $window.Content.Measure($size);$window.Content.Arrange((New-Object Windows.Rect($size)));$window.Content.UpdateLayout()
 $bitmap=New-Object Windows.Media.Imaging.RenderTargetBitmap([int]$window.Width,[int]$window.Height,96,96,[Windows.Media.PixelFormats]::Pbgra32)
 $bitmap.Render($window.Content)
 $pixels=New-Object byte[] ([int]$window.Width*[int]$window.Height*4);$bitmap.CopyPixels($pixels,[int]$window.Width*4,0)
 Assert-Test ($pixels[3] -gt 0) 'Rendered dashboard must contain visible pixels.'
 $encoder=New-Object Windows.Media.Imaging.PngBitmapEncoder;$encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
 $stream=[IO.File]::Create((Join-Path $root 'output\release-2026-12-03\dashboard-version.png'));try{$encoder.Save($stream)}finally{$stream.Dispose()}
 $window.Close()
 "PASS: $count version/release assertions; visible versions, drift detection, initial ZIP, feed hashes and driver source integrity."
}finally{$safe=Resolve-SupportToolsContainedPath $root ('tmp\'+[IO.Path]::GetFileName($fixture));Remove-Item -LiteralPath $safe -Recurse -Force}
