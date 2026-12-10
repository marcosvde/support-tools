#requires -Version 5.1
[CmdletBinding()]param()
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$module=Import-Module (Join-Path $root 'Core\SupportTools.Distribution.psm1') -Force -PassThru
$fixture=Join-Path $root ('tmp\distribution-'+[guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory -Path $fixture
$script:Count=0
function Assert-Test($Value,$Message){if(-not $Value){throw $Message};$script:Count++}
function Assert-Throws([scriptblock]$Action,$Message){$threw=$false;try{& $Action|Out-Null}catch{$threw=$true;$script:LastFailure=$_};Assert-Test $threw $Message}
function Write-Json($Path,$Value){$null=New-Item -ItemType Directory -Path (Split-Path $Path) -Force;[IO.File]::WriteAllText($Path,($Value|ConvertTo-Json -Depth 12),[Text.Encoding]::UTF8)}
function Write-File($Base,$Path,$Value){$target=Resolve-SupportToolsContainedPath $Base $Path;$null=New-Item -ItemType Directory -Path (Split-Path $target) -Force;[IO.File]::WriteAllText($target,$Value,[Text.Encoding]::UTF8)}
function New-Files($Base,$Paths){@($Paths|ForEach-Object{$path=Resolve-SupportToolsContainedPath $Base $_;[pscustomobject]@{Path=$_;Hash=(Get-SupportToolsSha256 $path);Length=(Get-Item $path).Length}})}
function New-Zip($Base,$Files,$Path){$zip=[IO.Compression.ZipFile]::Open($Path,[IO.Compression.ZipArchiveMode]::Create);try{foreach($file in $Files){$null=[IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip,(Resolve-SupportToolsContainedPath $Base $file.Path),$file.Path.Replace('\','/'))}}finally{$zip.Dispose()}}
function New-Release($Source,$Version,$Build,$Content,$Paths){
 $base=Join-Path $Source $Build;$null=New-Item -ItemType Directory -Path $base -Force
 foreach($path in $Paths){Write-File $base $path $Content}
 $files=New-Files $base $Paths;$manifest=[pscustomobject]@{Schema=1;Version=$Version;Build=$Build;Files=$files}
 Write-Json (Join-Path $base 'files.json') $manifest
 New-Zip $base $files (Join-Path $base 'app.zip')
 $latest=[pscustomobject]@{Schema=1;Version=$Version;Build=$Build;Manifest=($Build+'\files.json');ManifestHash=(Get-SupportToolsSha256 (Join-Path $base 'files.json'));Package=($Build+'\app.zip');PackageHash=(Get-SupportToolsSha256 (Join-Path $base 'app.zip'));Delta=$null}
 Write-Json (Join-Path $Source 'latest.json') $latest
 [pscustomobject]@{Manifest=$manifest;Latest=$latest;Base=$base}
}
try {
 foreach($unsafe in @('..\x','x\..\y','C:\x','\\server\x','x:y','x.\y','x \y','x\\y','CON.txt','NUL','x/../y')){Assert-Throws {Resolve-SupportToolsContainedPath $fixture $unsafe} "Unsafe path accepted: $unsafe"}
 Assert-Test ((Resolve-SupportToolsContainedPath $fixture 'safe\x.txt').StartsWith($fixture)) 'Safe paths must resolve within the root.'
 Assert-Test (-not (Test-SupportToolsManagedPath 'ADLockoutMonitor\config.json')) 'Runtime configuration must remain unmanaged.'
 Assert-Test (-not (Test-SupportToolsManagedPath 'PrinterManagement\Data\EntraLapsBrowserChoice.txt')) 'User preferences must remain unmanaged.'
 Assert-Test (Test-SupportToolsManagedPath 'PrinterManagement\Data\DriverCatalog.review.csv') 'Reviewed catalog belongs to the release.'
 $install=Join-Path $fixture 'install';$source=Join-Path $fixture 'feed';$null=New-Item -ItemType Directory -Path $install,$source
 $one=New-Release $source '1.0.0' 'one' 'old' @('Start-dashboard.ps1','Core\Old.psm1')
 foreach($file in $one.Manifest.Files){Write-File $install $file.Path 'old'}
 Write-Json (Join-Path $install 'release-files.json') $one.Manifest
 Write-File $install 'update-source.settings.json' '{"Source":"local"}'
 Write-File $install 'PrinterManagement\Data\EntraLapsBrowserChoice.txt' 'Chrome'
 # Process discovery is read-only and mocked only inside this isolated fixture.
 & $module {function script:Get-CimInstance {param($ClassName,$Filter,$ErrorAction)}}
 $two=New-Release $source '1.0.1' 'two' 'new' @('Start-dashboard.ps1','Core\New.psm1')
 $lease=Open-SupportToolsInstallationLease $install
 try{Assert-Throws {Invoke-SupportToolsApplicationUpdate $install $source 'two'} 'An open tool must block update.'}finally{$lease.Dispose()}
 Assert-Test ((Get-Content (Join-Path $install 'Start-dashboard.ps1') -Raw) -eq 'old') 'Lease refusal must preserve installed files.'
 Assert-Throws {Invoke-SupportToolsApplicationUpdate $install $source 'stale'} 'A changed feed must require a new check.'
 Assert-Throws {Invoke-SupportToolsApplicationUpdate $install (Join-Path $fixture 'offline') 'two'} 'Unavailable source must fail without mutation.'
 # The monitor Agent of THIS installation must not block an update; other processes must never be stopped.
 $stoppedIds=New-Object System.Collections.ArrayList
 $idlePipeId=[guid]::NewGuid().ToString('N'); $busyPipeId=[guid]::NewGuid().ToString('N')
 $agentRows=@(
  [pscustomobject]@{ProcessId=111;CommandLine=('"powershell.exe" -NoProfile -WindowStyle Hidden -File "'+$install+'\ADLockoutMonitor\ADLockoutMonitor_Agent.ps1"')},
  [pscustomobject]@{ProcessId=222;CommandLine=('"powershell.exe" -NoProfile -STA -File "'+$install+'\LAPSLookup\LAPSLookup_GUI.ps1"')},
  [pscustomobject]@{ProcessId=333;CommandLine='"powershell.exe" -NoProfile -WindowStyle Hidden -File "C:\Other\Install\ADLockoutMonitor\ADLockoutMonitor_Agent.ps1"'},
  [pscustomobject]@{ProcessId=444;CommandLine=$null},
  [pscustomobject]@{ProcessId=555;CommandLine=('"powershell.exe" -NoProfile -STA -File "'+$install+'\Core\Standby-Host.ps1" -Pipe SupportTools.Standby.'+$idlePipeId+' -Root "'+$install+'" -ParentPid 1')},
  [pscustomobject]@{ProcessId=666;CommandLine=('"powershell.exe" -NoProfile -STA -File "'+$install+'\Core\Standby-Host.ps1" -Pipe SupportTools.Standby.'+$busyPipeId+' -Root "'+$install+'" -ParentPid 1')})
 # 555 is an idle standby (its pipe exists); 666 already took a tool (no pipe), so it is a running tool window.
 $idlePipe=New-Object IO.Pipes.NamedPipeServerStream(('SupportTools.Standby.'+$idlePipeId),[IO.Pipes.PipeDirection]::InOut)
 & $module {param($rows,$sink) $script:FixtureProcesses=$rows; $script:FixtureStopped=$sink; function script:Get-CimInstance {param($ClassName,$Filter,$ErrorAction) $script:FixtureProcesses}; function script:Stop-Process {param($Id,[switch]$Force,$ErrorAction) [void]$script:FixtureStopped.Add($Id)}; function script:Wait-Process {param($Id,$Timeout,$ErrorAction)}} $agentRows $stoppedIds
 $agentCount=& $module {param($root) Stop-SupportToolsInstalledAgent $root} $install
 & $module {Remove-Item Function:\Stop-Process,Function:\Wait-Process -ErrorAction SilentlyContinue; function script:Get-CimInstance {param($ClassName,$Filter,$ErrorAction)}}
 $idlePipe.Dispose()
 Assert-Test ($agentCount -eq 2 -and @($stoppedIds).Count -eq 2 -and $stoppedIds -contains 111 -and $stoppedIds -contains 555) 'Only the monitor Agent and an idle standby of this installation are stopped before an update.'
 Assert-Test ($stoppedIds -notcontains 666 -and $stoppedIds -notcontains 222 -and $stoppedIds -notcontains 333) 'A standby already running a tool, tool windows and other installations are never stopped.'
 $result=Invoke-SupportToolsApplicationUpdate $install $source 'two'
 Assert-Test ($result -like 'Updated to 1.0.1*') 'Full update must report its verified target.'
 Assert-SupportToolsFiles $install $two.Manifest.Files
 Assert-Test (-not (Test-Path (Join-Path $install 'Core\Old.psm1'))) 'Obsolete managed files must be removed.'
 Assert-Test ((Get-Content (Join-Path $install 'PrinterManagement\Data\EntraLapsBrowserChoice.txt') -Raw) -eq 'Chrome') 'Update must preserve preferences.'
 Assert-Test ((Get-Content (Join-Path $install 'update-source.settings.json') -Raw) -like '*local*') 'Update must preserve source settings.'
 $three=New-Release $source '1.0.2' 'three' 'newer' @('Start-dashboard.ps1','Core\New.psm1')
 Write-File $three.Base 'Core\New.psm1' 'new'
 $three.Manifest.Files=New-Files $three.Base @('Start-dashboard.ps1','Core\New.psm1')
 Write-Json (Join-Path $three.Base 'files.json') $three.Manifest
 $deltaFiles=@($three.Manifest.Files|Where-Object Path -eq 'Start-dashboard.ps1');New-Zip $three.Base $deltaFiles (Join-Path $three.Base 'delta.zip')
 $three.Latest.ManifestHash=Get-SupportToolsSha256 (Join-Path $three.Base 'files.json')
 $three.Latest.Delta=[pscustomobject]@{BaseManifestHash=(Get-SupportToolsSha256 (Join-Path $install 'release-files.json'));Package='three\delta.zip';PackageHash=(Get-SupportToolsSha256 (Join-Path $three.Base 'delta.zip'));Paths=@('Start-dashboard.ps1')}
 Write-Json (Join-Path $source 'latest.json') $three.Latest
 # A deliberately broken full archive proves that the correct baseline selects the delta.
 Write-File $three.Base 'app.zip' 'corrupt'
 $result=Invoke-SupportToolsApplicationUpdate $install $source 'three'
 Assert-Test ($result -like 'Updated to 1.0.2*') 'Matching baseline must use the delta.'
 Assert-SupportToolsFiles $install $three.Manifest.Files
 Write-File $install 'Core\New.psm1' 'local edit'
 $four=New-Release $source '1.0.3' 'four' 'four' @('Start-dashboard.ps1','Core\New.psm1')
 Assert-Throws {Invoke-SupportToolsApplicationUpdate $install $source 'four'} 'Local managed edits must be preserved and block update.'
 Write-File $install 'Core\New.psm1' 'new'
 Write-File $four.Base 'app.zip' 'corrupt'
 Assert-Throws {Invoke-SupportToolsApplicationUpdate $install $source 'four'} 'Corrupted archive must be rejected.'
 Assert-SupportToolsFiles $install $three.Manifest.Files
 Remove-Item -LiteralPath (Join-Path $four.Base 'app.zip');New-Zip $four.Base $four.Manifest.Files (Join-Path $four.Base 'app.zip')
 $four.Latest.PackageHash=Get-SupportToolsSha256 (Join-Path $four.Base 'app.zip');Write-Json (Join-Path $source 'latest.json') $four.Latest
 & $module {
  $script:FailCopy=$true
  function script:Copy-Item {
   [CmdletBinding()]param([string]$LiteralPath,[string]$Destination,[switch]$Force)
   if($script:FailCopy -and $LiteralPath -like '*\stage\Start-dashboard.ps1'){$script:FailCopy=$false;throw 'Synthetic failure during commit.'}
   Microsoft.PowerShell.Management\Copy-Item @PSBoundParameters
  }
 }
 Assert-Throws {Invoke-SupportToolsApplicationUpdate $install $source 'four'} 'A commit failure must be reported.'
 Assert-SupportToolsFiles $install $three.Manifest.Files
 Assert-Test ((Read-SupportToolsJson (Join-Path $install 'release-files.json')).Build -eq 'three') 'Rollback must restore the installed manifest.'
 & $module {Remove-Item Function:\Copy-Item -ErrorAction SilentlyContinue}
 $result=Invoke-SupportToolsApplicationUpdate $install $source 'four'
 Assert-Test ($result -like 'Updated to 1.0.3*') 'Update must remain usable after verified rollback.'
 $transaction=([regex]::Match($result,'Backup: (.+)$').Groups[1].Value | Split-Path -Parent)
 Remove-Item -LiteralPath (Join-Path $transaction 'complete.txt')
 Assert-Throws {Open-SupportToolsInstallationLease $install} 'Interrupted commits must block tool startup.'
 $recoveryId=Split-Path $transaction -Leaf
 $saved=Join-Path $transaction 'backup\Start-dashboard.ps1';$savedContent=Get-Content -LiteralPath $saved -Raw
 [IO.File]::WriteAllText($saved,'tamper',[Text.Encoding]::UTF8)
 Assert-Throws {Restore-SupportToolsUpdate $install $recoveryId} 'Corrupt backups must be rejected before recovery changes files.'
 Assert-SupportToolsFiles $install $four.Manifest.Files
 [IO.File]::WriteAllText($saved,$savedContent,[Text.Encoding]::UTF8)
 $null=Restore-SupportToolsUpdate $install $recoveryId
 Assert-SupportToolsFiles $install $three.Manifest.Files
 Assert-Test (Test-Path (Join-Path $transaction 'complete.txt')) 'Interrupted-update recovery must be verified and recorded.'
 $pending=Join-Path $install '.supporttools-updates\interrupted';Write-Json (Join-Path $pending 'pending.json') @([pscustomobject]@{Path='Start-dashboard.ps1';Existed=$true})
 Assert-Throws {Invoke-SupportToolsApplicationUpdate $install $source 'four'} 'Interrupted updates must block further changes.'
 Write-File $pending 'complete.txt' 'recovered'
 $payloadRoot=Join-Path $fixture 'payload-install';$payloadBase=Join-Path $source 'payload-build';$null=New-Item -ItemType Directory -Path $payloadRoot,$payloadBase
 Write-File $payloadBase 'Test Driver\driver.inf' 'driver'
 $archiveFiles=New-Files $payloadBase @('Test Driver\driver.inf');$zipPath=Join-Path $source 'driver.zip';New-Zip $payloadBase $archiveFiles $zipPath
 $files=@([pscustomobject]@{Path='driver.inf';Hash=$archiveFiles[0].Hash;Length=$archiveFiles[0].Length})
 $payload=[pscustomobject]@{Name='Test Driver';Kind='Driver';Version=('A'*64);Destination='CorePackages\Printer Drivers\Test Driver';LocalArchive='CorePackages\Printer Driver Zips\Test Driver.zip';Archive='driver.zip';Hash=(Get-SupportToolsSha256 $zipPath);Length=(Get-Item $zipPath).Length;Files=$files}
 Write-Json (Join-Path $payloadRoot 'payload-manifest.json') ([pscustomobject]@{Schema=1;Packages=@($payload)})
 Write-Json (Join-Path $payloadRoot 'update-source.settings.json') @{Source=$source}
 Assert-Throws {Get-SupportToolsPayload $payloadRoot 'Unknown'} 'Unknown packages must never download.'
 Assert-Throws {Get-SupportToolsPayload $payloadRoot 'Test Driver' -VerifyOnly} 'Elevated verification must reject an absent cache without downloading.'
 $zip=Get-SupportToolsPayload $payloadRoot 'Test Driver' -ZipOnly
 Assert-Test (Test-Path -LiteralPath $zip) 'Selected ZIP must be downloaded and verified.'
 Assert-Test (-not (Test-Path (Join-Path $payloadRoot $payload.Destination))) 'ZIP-only action must not expand a driver.'
 $folder=Get-SupportToolsPayload $payloadRoot 'Test Driver'
 Assert-SupportToolsFiles $folder $files -Exact
 Remove-Item -LiteralPath $zipPath
 Assert-Test ((Get-SupportToolsPayload $payloadRoot 'Test Driver') -eq $folder) 'Verified cache must work offline.'
 Write-File $payloadBase 'Test Driver\driver.inf' 'driver update'
 $updatedFiles=New-Files $payloadBase @('Test Driver\driver.inf');New-Zip $payloadBase $updatedFiles $zipPath
 $payload.Version='B'*64;$payload.Hash=Get-SupportToolsSha256 $zipPath;$payload.Length=(Get-Item $zipPath).Length
 $payload.Files=@([pscustomobject]@{Path='driver.inf';Hash=$updatedFiles[0].Hash;Length=$updatedFiles[0].Length})
 Write-Json (Join-Path $payloadRoot 'payload-manifest.json') ([pscustomobject]@{Schema=1;Packages=@($payload)})
 $null=Get-SupportToolsPayload $payloadRoot 'Test Driver'
 Assert-SupportToolsFiles $folder $payload.Files -Exact
 $history=@(Get-ChildItem (Join-Path $payloadRoot 'CorePackages\Driver Cache History\Test Driver') -Directory)
 Assert-Test ($history.Count -eq 1 -and (Get-Content (Join-Path $history[0].FullName 'driver.inf') -Raw) -eq 'driver') 'Driver update must download its new version and preserve the recorded old cache.'
 Write-File $folder 'driver.inf' 'tampered'
 Assert-Throws {Get-SupportToolsPayload $payloadRoot 'Test Driver' -VerifyOnly} 'Tampered cache must fail independent validation.'
 Assert-Throws {Get-SupportToolsPayload $payloadRoot 'Test Driver'} 'Existing modified cache must not be silently replaced.'
 $unsafeZip=Join-Path $fixture 'unsafe.zip';$zip=[IO.Compression.ZipFile]::Open($unsafeZip,[IO.Compression.ZipArchiveMode]::Create)
 try{$entry=$zip.CreateEntry('../escape.txt');$writer=New-Object IO.StreamWriter($entry.Open());$writer.Write('escape');$writer.Dispose()}finally{$zip.Dispose()}
 Assert-Throws {Expand-SupportToolsVerifiedArchive $unsafeZip (Join-Path $fixture 'extract') @([pscustomobject]@{Path='safe.txt';Hash=('A'*64);Length=6})} 'ZIP traversal must be rejected.'
 Assert-Test (-not (Test-Path (Join-Path $fixture 'escape.txt'))) 'ZIP extraction must not escape staging.'
 # https feed (GitHub Releases): assets are flat, mirrored into a local cache and then fully verified.
 $remoteRoot=Join-Path $fixture 'remote';$null=New-Item -ItemType Directory -Path $remoteRoot
 $net=New-Release $remoteRoot '9.0.0' 'remote9' 'net' @('Start-dashboard.ps1','Core\Net.psm1')
 $mock='function script:Invoke-SupportToolsHttpDownload {param($Url,$Destination,$MaxBytes)'+"`n"+'$leaf=[IO.Path]::GetFileName($Url); $file=if($leaf -eq ''latest.json''){Join-Path '''+$remoteRoot+''' ''latest.json''}else{Get-ChildItem -LiteralPath '''+$remoteRoot+''' -Recurse -File -Filter $leaf | Select-Object -First 1 -ExpandProperty FullName}'+"`n"+'if(-not $file){throw "404 $Url"}; Copy-Item -LiteralPath $file -Destination $Destination -Force}'
 & $module ([scriptblock]::Create($mock))
 $url='https://example.test/releases/latest/download'
 $available=Get-SupportToolsAvailableVersion -Source $url
 Assert-Test ($available.Version -eq '9.0.0' -and $available.Build -eq 'remote9') 'The light check must read the published version from an https source.'
 Assert-Throws {Get-SupportToolsAvailableVersion -Source 'http://example.test/x'} 'Plain http must be refused.'
 $cache=Sync-SupportToolsRemoteFeed -Url ($url+'/latest.json') -CacheRoot (Join-Path $fixture 'cache')
 Assert-Test ((Test-Path (Join-Path $cache 'latest.json')) -and (Test-Path (Join-Path $cache 'remote9\files.json')) -and (Test-Path (Join-Path $cache 'remote9\app.zip'))) 'The release must be mirrored at its feed paths.'
 $mirrored=Get-SupportToolsLatestRelease $cache
 Assert-Test ($mirrored.Descriptor.Version -eq '9.0.0') 'The mirrored release must pass the normal release checks.'
 [IO.File]::AppendAllText((Join-Path $net.Base 'files.json'),' ')
 $tampered=Sync-SupportToolsRemoteFeed -Url $url -CacheRoot (Join-Path $fixture 'cache2')
 Assert-Throws {Get-SupportToolsLatestRelease $tampered} 'A manifest changed after publishing must fail its checksum.'
 & $module {Remove-Item Function:\Invoke-SupportToolsHttpDownload -ErrorAction SilentlyContinue}
 "PASS: $script:Count distribution assertions; full/delta updates, lifecycle lease, rollback, corruption, offline cache, traversal and https feed mirroring."
}catch{ throw ("Distribution assertion $script:Count failed: $($_.Exception.Message)`r`n$($_.ScriptStackTrace)`r`nLast expected failure: $($script:LastFailure.Exception.Message)") }finally{
 & $module {Remove-Item Function:\Get-CimInstance,Function:\Copy-Item -ErrorAction SilentlyContinue}
 # The fixture path was created explicitly beneath tmp/ and is revalidated before cleanup.
 $safe=Resolve-SupportToolsContainedPath $root ('tmp\'+[IO.Path]::GetFileName($fixture));Remove-Item -LiteralPath $safe -Recurse -Force
}
