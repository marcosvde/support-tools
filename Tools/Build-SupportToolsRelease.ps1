#requires -Version 5.1
[CmdletBinding()]
param(
    [ValidatePattern('^\d+\.\d+\.\d+$')][string]$Version = '1.0.0',
    [string]$Root,
    [Parameter(Mandatory)][string]$Output,
    [string]$BaselineManifest,
    # Feed folder of an earlier release: its driver/vendor payloads are verified and reused when the
    # source packages (CorePackages, vendor installers) are not present on the build machine.
    [string]$ReusePayloadsFrom,
    # Application files only (used by the GitHub release workflow): no driver/vendor payloads are built and
    # payload-manifest.json is left as committed. Payloads keep coming from the company feed.
    [switch]$ApplicationOnly
)
$ErrorActionPreference = 'Stop'
if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
$Root = [IO.Path]::GetFullPath($Root).TrimEnd('\')
$Output = [IO.Path]::GetFullPath($Output).TrimEnd('\')
if ($Output.StartsWith($Root + '\', [StringComparison]::OrdinalIgnoreCase) -and -not $Output.StartsWith((Join-Path $Root 'output') + '\', [StringComparison]::OrdinalIgnoreCase)) { throw 'Build output inside the installation must be under output/.' }
Import-Module (Join-Path $Root 'Core\SupportTools.Distribution.psm1') -Force
$build = $Version + '-' + [DateTime]::UtcNow.ToString('yyyyMMddHHmmss')
$releaseDir = Join-Path $Output ('releases\' + $build)
if (Test-Path -LiteralPath $releaseDir) { throw 'Release output already exists.' }
$null = New-Item -ItemType Directory -Path $releaseDir -Force
$payloadDir = Join-Path $Output 'payloads'; $null = New-Item -ItemType Directory -Path $payloadDir -Force
function Write-Json($Path,$Value) { [IO.File]::WriteAllText($Path,($Value | ConvertTo-Json -Depth 12),[Text.Encoding]::UTF8) }
function Get-Files($Base,$Selection) {
    @($Selection | Sort-Object FullName | ForEach-Object {
        [pscustomobject]@{ Path=$_.FullName.Substring($Base.Length+1); Hash=(Get-SupportToolsSha256 $_.FullName); Length=$_.Length }
    })
}
function New-Archive($Base,$Files,$Path) {
    $zip=[IO.Compression.ZipFile]::Open($Path,[IO.Compression.ZipArchiveMode]::Create)
    try { foreach($file in $Files) { $null=[IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip,(Resolve-SupportToolsContainedPath $Base $file.Path),$file.Path.Replace('\','/'),[IO.Compression.CompressionLevel]::Optimal) } } finally { $zip.Dispose() }
}
$packages=@()
if($ApplicationOnly) { }
elseif($ReusePayloadsFrom) {
    $ReusePayloadsFrom=[IO.Path]::GetFullPath($ReusePayloadsFrom).TrimEnd('\')
    $previous=Read-SupportToolsJson (Join-Path $Root 'payload-manifest.json')
    foreach($package in @($previous.Packages)) {
        $source=Join-Path $ReusePayloadsFrom $package.Archive
        if(-not (Test-Path -LiteralPath $source)) { throw "Payload to reuse is missing: $($package.Archive)" }
        if((Get-SupportToolsSha256 $source) -ine $package.Hash) { throw "Payload to reuse does not match its recorded hash: $($package.Archive)" }
        $target=Join-Path $Output $package.Archive
        if(-not (Test-Path -LiteralPath $target)) { Copy-Item -LiteralPath $source -Destination $target }
        $packages += $package
    }
}
else {
$draft=Read-SupportToolsJson (Join-Path $Root 'PrinterManagement\Data\DriverCatalog.draft.json')
foreach($name in @($draft.PSObject.Properties.Value.PackageFolder | Sort-Object -Unique)) {
    $base=Resolve-SupportToolsContainedPath $Root ('CorePackages\Printer Drivers\'+$name)
    $files=Get-Files $base (Get-ChildItem -LiteralPath $base -Recurse -File -Force)
    $identityInput=($files | ForEach-Object { "$($_.Path)|$($_.Hash)|$($_.Length)" }) -join "`n"
    $sha=[Security.Cryptography.SHA256]::Create()
    try { $identity=([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($identityInput)))).Replace('-','') } finally { $sha.Dispose() }
    $archiveName='driver-'+$identity+'.zip';$archive=Join-Path $payloadDir $archiveName
    if(-not (Test-Path -LiteralPath $archive)){
        $archiveFiles=@($files | ForEach-Object {[pscustomobject]@{Path=($name+'\'+$_.Path);Hash=$_.Hash;Length=$_.Length}})
        New-Archive (Split-Path -Parent $base) $archiveFiles $archive
    }
    # Preserve the package folder wrapper expected by ConnectWise extraction.
    $packages += [pscustomobject]@{ Name=$name;Kind='Driver';Version=$identity;Destination=('CorePackages\Printer Drivers\'+$name);LocalArchive=('CorePackages\Printer Driver Zips\'+$name+'.zip');Archive=('payloads\'+$archiveName);Hash=(Get-SupportToolsSha256 $archive);Length=(Get-Item $archive).Length;Files=$files }
}
foreach($vendor in @('ScreenConnect','Labzilla')) {
    $base=Join-Path $Root $vendor
    $selection=if($vendor -eq 'ScreenConnect'){Get-ChildItem -LiteralPath $base -File -Filter '*.exe'}else{@(Get-ChildItem -LiteralPath (Join-Path $base 'teraterm') -Recurse -File -Force)+@(Get-ChildItem -LiteralPath (Join-Path $base 'APPS') -Recurse -File -Force)}
    $files=Get-Files $base $selection
    $temp=Join-Path $releaseDir ($vendor+'.zip');New-Archive $base $files $temp
    $hash=Get-SupportToolsSha256 $temp;$archiveName=$vendor+'-'+$hash+'.zip';$archive=Join-Path $payloadDir $archiveName
    if(Test-Path -LiteralPath $archive){Remove-Item -LiteralPath $temp}else{Move-Item -LiteralPath $temp -Destination $archive}
    $packages += [pscustomobject]@{Name=$vendor;Kind='Vendor';Version=$hash;Destination=$vendor;LocalArchive=('CorePackages\Vendor Cache\'+$archiveName);Archive=('payloads\'+$archiveName);Hash=$hash;Length=(Get-Item $archive).Length;Files=$files}
}
}
if(-not $ApplicationOnly) { Write-Json (Join-Path $Root 'payload-manifest.json') ([ordered]@{Schema=1;Packages=$packages}) }
$entries=[ordered]@{Dashboard='Start-dashboard.ps1';ADTools='ADTools\ADTools_GUI.ps1';LAPS='LAPSLookup\LAPSLookup_GUI.ps1';ADLockoutMonitor='ADLockoutMonitor\ADLockoutMonitor_Console.ps1';RemoveApps='RemoveApps\RemoveApps_GUI.ps1';ScreenConnect='ScreenConnect\InstallScreenConnect_GUI.ps1';GlobalProtect='GlobalProtect\UpdateGlobalProtectPortal_GUI.ps1';PrinterManagement='PrinterManagement\PrinterManagement_Remote_GUI.ps1';NetworkDrives='NetworkDrives\NetworkDrives_GUI.ps1';Labzilla='Labzilla\InstallLabzilla_GUI.ps1';EmployeePortal='EmployeePortal\EmployeePortal_GUI.ps1';Updater='Update-SupportTools.ps1'}
$modules=[ordered]@{}
foreach($key in $entries.Keys){$folder=Split-Path -Parent $entries[$key];$modules[$key]=[ordered]@{Version=$Version;Entry=$entries[$key];Folder=$folder}}
Write-Json (Join-Path $Root 'release.json') ([ordered]@{Schema=1;Version=$Version;Build=$build;Released=[DateTime]::UtcNow.ToString('o');Modules=$modules})
$selection=Get-ChildItem -LiteralPath $Root -Recurse -File -Force | Where-Object {Test-SupportToolsManagedPath ($_.FullName.Substring($Root.Length+1))}
$files=Get-Files $Root $selection
$manifest=[pscustomobject]@{Schema=1;Version=$Version;Build=$build;Files=$files}
Test-SupportToolsFileManifest $manifest -Application
$manifestPath=Join-Path $releaseDir 'files.json';Write-Json $manifestPath $manifest
$archive=Join-Path $releaseDir 'application.zip';New-Archive $Root $files $archive
$descriptor=[ordered]@{Schema=1;Version=$Version;Build=$build;Manifest=('releases\'+$build+'\files.json');ManifestHash=(Get-SupportToolsSha256 $manifestPath);Package=('releases\'+$build+'\application.zip');PackageHash=(Get-SupportToolsSha256 $archive);Delta=$null}
if($BaselineManifest) {
    $baseline=Read-SupportToolsJson $BaselineManifest;Test-SupportToolsFileManifest $baseline -Application
    if([version]$Version -le [version]$baseline.Version){throw 'A new release must have a higher version.'}
    $old=@{};foreach($file in $baseline.Files){$old[$file.Path]=$file.Hash}
    $changed=@($files | Where-Object {-not $old.ContainsKey($_.Path) -or $old[$_.Path] -ine $_.Hash})
    $deltaPath=Join-Path $releaseDir 'delta.zip';New-Archive $Root $changed $deltaPath
    $descriptor.Delta=[ordered]@{BaseManifestHash=(Get-SupportToolsSha256 $BaselineManifest);Package=('releases\'+$build+'\delta.zip');PackageHash=(Get-SupportToolsSha256 $deltaPath);Paths=@($changed.Path)}
}
# Only publish the feed pointer after every archive and manifest is complete.
Write-Json (Join-Path $Output 'latest.json') $descriptor
Copy-Item -LiteralPath $manifestPath -Destination (Join-Path $Root 'release-files.json') -Force
$initialFiles=@($files)+@([pscustomobject]@{Path='release-files.json';Hash=(Get-SupportToolsSha256 (Join-Path $Root 'release-files.json'));Length=(Get-Item (Join-Path $Root 'release-files.json')).Length})
New-Archive $Root $initialFiles (Join-Path $releaseDir ('SupportTools-'+$Version+'.zip'))
[pscustomobject]@{Version=$Version;Build=$build;ApplicationMiB=[math]::Round((Get-Item $archive).Length/1MB,2);PayloadMiB=[math]::Round(($packages | Measure-Object Length -Sum).Sum/1MB,2);Packages=$packages.Count;Feed=$Output}
