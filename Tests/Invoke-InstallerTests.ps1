#requires -Version 5.1
[CmdletBinding()]param()
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'Core\SupportTools.Distribution.psm1') -Force
$script:count = 0
function Assert-Test($Value, $Message) { if (-not $Value) { throw $Message }; $script:count++ }
function Invoke-Script([string]$Path, [string[]]$Arguments) {
    $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $Path @Arguments 2>&1 | Out-String
    [pscustomobject]@{ Exit = $LASTEXITCODE; Output = $output }
}
$fixture = Join-Path $root ('tmp\installer-' + [guid]::NewGuid().ToString('N'))
try {
    # A minimal release package built from the real installer, uninstaller and distribution module.
    $package = Join-Path $fixture 'package'
    foreach ($relative in 'Core\SupportTools.Distribution.psm1', 'Instalar.ps1', 'Desinstalar.ps1', 'Instalar.cmd') {
        $to = Join-Path $package $relative; $null = New-Item -ItemType Directory -Path (Split-Path $to) -Force
        Copy-Item -LiteralPath (Join-Path $root $relative) -Destination $to
    }
    [IO.File]::WriteAllText((Join-Path $package 'Start-dashboard.ps1'), '# dashboard', [Text.Encoding]::UTF8)
    [IO.File]::WriteAllText((Join-Path $package 'Launch-Dashboard.vbs'), "' launcher", [Text.Encoding]::UTF8)
    [IO.File]::WriteAllText((Join-Path $package 'release.json'), '{"Schema":1,"Version":"9.9.9","Build":"9.9.9-test","Modules":{}}', [Text.Encoding]::UTF8)
    $paths = @('Core\SupportTools.Distribution.psm1', 'Instalar.ps1', 'Desinstalar.ps1', 'Instalar.cmd', 'Start-dashboard.ps1', 'Launch-Dashboard.vbs', 'release.json')
    $files = @($paths | ForEach-Object { $full = Join-Path $package $_; [pscustomobject]@{ Path = $_; Hash = (Get-SupportToolsSha256 $full); Length = (Get-Item $full).Length } })
    [IO.File]::WriteAllText((Join-Path $package 'release-files.json'), ([pscustomobject]@{ Schema = 1; Version = '9.9.9'; Build = '9.9.9-test'; Files = $files } | ConvertTo-Json -Depth 6), [Text.Encoding]::UTF8)
    Assert-Test (Test-SupportToolsManagedPath 'ADLockoutMonitor\Config\config.default.json') 'The monitor default configuration must ship with the release (the Console cannot start without it).'
    $defaults = Get-Content -LiteralPath (Join-Path $root 'ADLockoutMonitor\Config\config.default.json') -Raw | ConvertFrom-Json
    Assert-Test ([bool]$defaults.UnlockEnabled) 'Unlock must be enabled by default on every computer.'
    Assert-Test (Test-SupportToolsManagedPath 'Instalar.ps1' -and (Test-SupportToolsManagedPath 'Instalar.cmd') -and (Test-SupportToolsManagedPath 'Desinstalar.ps1')) 'The installer files must be part of the release.'

    $target = Join-Path $fixture 'installed'
    $flags = @('-NoShortcuts', '-NoUninstallEntry', '-NoLaunch', '-SkipPrerequisites')
    $result = Invoke-Script (Join-Path $package 'Instalar.ps1') (@('-Target', $target) + $flags)
    Assert-Test ($result.Exit -eq 0) ("Installation must succeed: " + $result.Output)
    foreach ($path in $paths + 'release-files.json') { Assert-Test (Test-Path -LiteralPath (Join-Path $target $path)) "Installed file missing: $path" }
    Assert-Test ($result.Output -match '9\.9\.9') 'The installer must report the installed version.'

    # Reinstall keeps the user's settings.
    [IO.File]::WriteAllText((Join-Path $target 'update-source.settings.json'), '{"Source":"https://example.test/x"}')
    $result = Invoke-Script (Join-Path $package 'Instalar.ps1') (@('-Target', $target) + $flags)
    Assert-Test ($result.Exit -eq 0 -and (Test-Path -LiteralPath (Join-Path $target 'update-source.settings.json'))) 'A reinstall must keep the update source settings.'

    # A damaged package must be refused before anything is copied.
    $damaged = Join-Path $fixture 'damaged-target'
    [IO.File]::AppendAllText((Join-Path $package 'Start-dashboard.ps1'), ' tampered')
    $result = Invoke-Script (Join-Path $package 'Instalar.ps1') (@('-Target', $damaged) + $flags)
    Assert-Test ($result.Exit -ne 0 -and $result.Output -match 'does not match' -and -not (Test-Path -LiteralPath $damaged)) 'A modified package must be refused without copying.'
    [IO.File]::WriteAllText((Join-Path $package 'Start-dashboard.ps1'), '# dashboard', [Text.Encoding]::UTF8)

    # A Support Tools window open from the install folder blocks the install; -CloseRunning closes it.
    $sleeper = Join-Path $target 'Keep-Open.ps1'
    [IO.File]::WriteAllText($sleeper, 'Start-Sleep -Seconds 120')
    $open = Start-Process (Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe') -ArgumentList @('-NoProfile', '-File', ('"' + $sleeper + '"')) -WindowStyle Hidden -PassThru
    Start-Sleep -Seconds 2
    $result = Invoke-Script (Join-Path $package 'Instalar.ps1') (@('-Target', $target) + $flags + '-CloseRunning')
    $open.Refresh()
    Assert-Test ($result.Exit -eq 0 -and $open.HasExited -and $result.Output -match 'PID') 'A running tool from the install folder must be listed and closed with -CloseRunning.'
    Remove-Item -LiteralPath $sleeper -Force -ErrorAction SilentlyContinue
    # Dangerous targets are refused.
    $result = Invoke-Script (Join-Path $package 'Instalar.ps1') (@('-Target', $env:USERPROFILE) + $flags)
    Assert-Test ($result.Exit -ne 0 -and $result.Output -match 'dedicated install folder') 'The profile folder must not be accepted as the install folder.'

    # Uninstaller: refuses a folder that is not an installation, removes the application files of one.
    $notInstall = Join-Path $fixture 'plain'; $null = New-Item -ItemType Directory -Path $notInstall
    Copy-Item -LiteralPath (Join-Path $root 'Desinstalar.ps1') -Destination $notInstall
    [IO.File]::WriteAllText((Join-Path $notInstall 'keep.txt'), 'x')
    $result = Invoke-Script (Join-Path $notInstall 'Desinstalar.ps1') @('-Yes', '-NoShortcuts', '-NoUninstallEntry')
    Assert-Test ($result.Exit -ne 0 -and (Test-Path -LiteralPath (Join-Path $notInstall 'keep.txt'))) 'The uninstaller must not delete a folder that is not an installation.'
    $result = Invoke-Script (Join-Path $target 'Desinstalar.ps1') @('-Yes', '-NoShortcuts', '-NoUninstallEntry')
    Assert-Test ($result.Exit -eq 0 -and -not (Test-Path -LiteralPath (Join-Path $target 'Start-dashboard.ps1')) -and -not (Test-Path -LiteralPath (Join-Path $target 'Core'))) 'The uninstaller must remove the application files.'

    # Payload source: drivers/vendor installers never come from the GitHub release.
    $install = Join-Path $fixture 'payload-root'; $null = New-Item -ItemType Directory -Path $install
    Assert-Test ((Get-SupportToolsSource $install) -like 'https://github.com/*') 'A fresh installation must follow the GitHub release channel.'
    Assert-Test ((Get-SupportToolsPayloadSource $install) -like '\\*') 'With the GitHub channel, payloads must come from the company share.'
    [IO.File]::WriteAllText((Join-Path $install 'update-source.settings.json'), '{"Source":"https://github.com/x/y/releases/latest/download","PayloadSource":"D:\\payloads"}')
    Assert-Test ((Get-SupportToolsPayloadSource $install) -eq 'D:\payloads') 'PayloadSource must override the default.'
    [IO.File]::WriteAllText((Join-Path $install 'update-source.settings.json'), '{"Source":"D:\\feed"}')
    Assert-Test ((Get-SupportToolsPayloadSource $install) -eq 'D:\feed') 'A folder update source also serves the payloads.'
    # Graph prerequisite: installs only what is missing, for the current user, and fails loudly when it stays missing.
    Import-Module (Join-Path $root 'Core\SupportTools.Prerequisites.psm1') -Force
    $prerequisites = Get-Module SupportTools.Prerequisites
    & $prerequisites {
        $script:Present = @()
        $script:Calls = @()
        function script:Get-Module { param([switch]$ListAvailable, $Name, $ErrorAction) if ($script:Present -contains $Name) { [pscustomobject]@{ Name = $Name } } }
        function script:Get-PackageProvider { [pscustomobject]@{ Version = [version]'2.8.5.201' } }
        function script:Install-Module { param($Name, $Scope, $Repository, [switch]$Force, [switch]$AllowClobber, $Confirm, $ErrorAction) $script:Calls += "$Name|$Scope"; $script:Present += $Name }
    }
    $installed = & $prerequisites { Install-SupportToolsGraphModules }
    $calls = & $prerequisites { $script:Calls }
    Assert-Test (@($installed).Count -eq 2 -and @($calls).Count -eq 2 -and (@($calls) -match '\|CurrentUser$').Count -eq 2) 'Missing Graph modules must be installed for the current user.'
    $again = & $prerequisites { Install-SupportToolsGraphModules }
    Assert-Test (@($again).Count -eq 0 -and @(& $prerequisites { $script:Calls }).Count -eq 2) 'Nothing may be installed when the modules are present.'
    & $prerequisites { $script:Present = @(); function script:Install-Module { param($Name, $Scope, $Repository, [switch]$Force, [switch]$AllowClobber, $Confirm, $ErrorAction) } }
    $failed = $false; try { & $prerequisites { Install-SupportToolsGraphModules } | Out-Null } catch { $failed = $_.Exception.Message -match 'Still missing' }
    Assert-Test $failed 'A module that stays missing must be reported.'
    "PASS: $script:count installer assertions; verification, settings kept on reinstall, damaged package refused, safe targets, uninstall and payload source."
}
finally {
    if (Test-Path -LiteralPath $fixture) {
        Start-Sleep -Seconds 4   # the uninstaller removes its own folder shortly after exiting
        $safe = Resolve-SupportToolsContainedPath $root ('tmp\' + [IO.Path]::GetFileName($fixture)); Remove-Item -LiteralPath $safe -Recurse -Force -ErrorAction SilentlyContinue
    }
}
