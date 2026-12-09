#requires -Version 5.1
<#
Installs EssilorLuxotticaSupportTools from the extracted release zip (SupportTools-x.y.z.zip).

  - verifies every file against release-files.json (SHA-256) before copying anything;
  - copies the application to the install folder (default: %LOCALAPPDATA%\Programs\EssilorLuxotticaSupportTools);
  - keeps the settings of an existing installation (update source, saved preferences);
  - creates Desktop and Start Menu shortcuts and an "Apps & features" entry (per user, no administrator needed);
  - the installed copy updates itself from the GitHub release channel (UPDATE button in the dashboard).

Run Instalar.cmd (double-click) or: powershell -ExecutionPolicy Bypass -File .\Instalar.ps1
#>
[CmdletBinding()]
param(
    [string]$Target = (Join-Path $env:LOCALAPPDATA 'Programs\EssilorLuxotticaSupportTools'),
    [switch]$NoShortcuts,
    [switch]$NoUninstallEntry,
    [switch]$NoLaunch,
    [switch]$SkipPrerequisites,
    [switch]$CloseRunning
)
$ErrorActionPreference = 'Stop'
$source = $PSScriptRoot
Import-Module (Join-Path $source 'Core\SupportTools.Distribution.psm1') -Force

function Write-Step([string]$Text) { Write-Host ('  ' + $Text) }
try {
    Write-Host ''
    Write-Host 'EssilorLuxotticaSupportTools - installation'
    $manifestPath = Join-Path $source 'release-files.json'
    if (-not (Test-Path -LiteralPath $manifestPath)) { throw 'release-files.json is missing. Extract the whole SupportTools zip and run the installer from the extracted folder.' }
    $manifest = Read-SupportToolsJson $manifestPath
    Test-SupportToolsFileManifest $manifest -Application
    $metadata = Read-SupportToolsJson (Join-Path $source 'release.json')
    $Target = [IO.Path]::GetFullPath($Target).TrimEnd('\')
    $profileRoot = [IO.Path]::GetFullPath($env:USERPROFILE).TrimEnd('\')
    if ($Target.Length -le 3 -or $Target -ieq $profileRoot -or $Target -ieq $source.TrimEnd('\')) { throw "Choose a dedicated install folder (not a drive root, your profile or the extracted folder): $Target" }

    Write-Step "Checking $(@($manifest.Files).Count) files (version $($manifest.Version))..."
    foreach ($file in $manifest.Files) {
        $path = Resolve-SupportToolsContainedPath $source ([string]$file.Path)
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing file in the package: $($file.Path)" }
        if ((Get-SupportToolsSha256 $path) -ine [string]$file.Hash) { throw "File does not match the release (damaged or modified): $($file.Path)" }
    }

    $running = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='wscript.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -and $_.CommandLine.IndexOf($Target, [StringComparison]::OrdinalIgnoreCase) -ge 0 })
    if ($running.Count -gt 0) {
        Write-Host ''
        Write-Host 'Support Tools is open from the install folder (the dashboard, a tool or the updater window):'
        foreach ($process in $running) { Write-Host ('  PID {0}: {1}' -f $process.ProcessId, ($process.CommandLine.Substring(0, [Math]::Min(110, $process.CommandLine.Length)))) }
        $answer = if ($CloseRunning) { 'y' } else { Read-Host 'Close them now so the installation can continue? [Y/n]' }
        if ($answer -match '^(n|no)$') { throw 'Close the dashboard, the updater and all tools, then run the installer again.' }
        foreach ($process in $running) { Stop-Process -Id $process.ProcessId -Force -ErrorAction SilentlyContinue }
        Start-Sleep -Seconds 2
        $still = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='wscript.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -and $_.CommandLine.IndexOf($Target, [StringComparison]::OrdinalIgnoreCase) -ge 0 })
        if ($still.Count -gt 0) { throw 'Some Support Tools windows could not be closed. Close them manually and run the installer again.' }
    }

    $existing = Test-Path -LiteralPath (Join-Path $Target 'Start-dashboard.ps1')
    Write-Step $(if ($existing) { "Updating the existing installation in $Target (your settings are kept)..." } else { "Installing to $Target..." })
    $null = New-Item -ItemType Directory -Path $Target -Force
    $files = @($manifest.Files) + @([pscustomobject]@{ Path = 'release-files.json' })
    foreach ($file in $files) {
        $from = Resolve-SupportToolsContainedPath $source ([string]$file.Path)
        $to = Resolve-SupportToolsContainedPath $Target ([string]$file.Path)
        $null = New-Item -ItemType Directory -Path (Split-Path $to) -Force
        Copy-Item -LiteralPath $from -Destination $to -Force
    }
    # Files extracted from a downloaded zip carry the "from the internet" mark; remove it so the tools start.
    Get-ChildItem -LiteralPath $Target -Recurse -File -Force | ForEach-Object { try { Unblock-File -LiteralPath $_.FullName } catch { } }

    if (-not $NoShortcuts) {
        $shell = New-Object -ComObject WScript.Shell
        $launcher = Join-Path $Target 'Launch-Dashboard.vbs'
        $icon = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $places = @([Environment]::GetFolderPath('Desktop'), (Join-Path ([Environment]::GetFolderPath('Programs')) ''))
        foreach ($folder in $places) {
            if (-not $folder -or -not (Test-Path -LiteralPath $folder)) { continue }
            $shortcut = $shell.CreateShortcut((Join-Path $folder 'EssilorLuxottica Support Tools.lnk'))
            $shortcut.TargetPath = Join-Path $env:SystemRoot 'System32\wscript.exe'
            $shortcut.Arguments = '"' + $launcher + '"'
            $shortcut.WorkingDirectory = $Target
            $shortcut.IconLocation = $icon + ',0'
            $shortcut.Description = 'EssilorLuxottica Support Tools'
            $shortcut.Save()
        }
        Write-Step 'Shortcuts created (Desktop and Start Menu).'
    }
    if (-not $NoUninstallEntry) {
        $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\EssilorLuxotticaSupportTools'
        $null = New-Item -Path $key -Force
        $values = @{
            DisplayName = 'EssilorLuxottica Support Tools'; DisplayVersion = [string]$metadata.Version; Publisher = 'EssilorLuxottica IT Support'
            InstallLocation = $Target; DisplayIcon = (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe')
            UninstallString = ('"{0}" -NoProfile -ExecutionPolicy Bypass -File "{1}"' -f (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'), (Join-Path $Target 'Desinstalar.ps1'))
        }
        foreach ($name in $values.Keys) { Set-ItemProperty -Path $key -Name $name -Value $values[$name] }
        Set-ItemProperty -Path $key -Name NoModify -Value 1 -Type DWord
        Set-ItemProperty -Path $key -Name NoRepair -Value 1 -Type DWord
        Write-Step 'Registered in Apps & features (per user).'
    }
    if (-not $SkipPrerequisites) {
        try {
            Import-Module (Join-Path $Target 'Core\SupportTools.Prerequisites.psm1') -Force
            $missing = @(Get-SupportToolsMissingGraphModules)
            if ($missing.Count -gt 0) {
                Write-Host ''
                Write-Host 'The Microsoft Graph PowerShell module is not installed (needed for the Microsoft / Entra ID / Intune sign-in and lookups).'
                $answer = Read-Host 'Install it now for your user (about 100 MB, no administrator needed)? [Y/n]'
                if ($answer -notmatch '^(n|no)$') {
                    Write-Step 'Installing the Microsoft Graph module (this can take a few minutes)...'
                    $null = Install-SupportToolsGraphModules
                    Write-Step 'Microsoft Graph module installed.'
                }
                else { Write-Step 'Skipped. The dashboard offers to install it when you use the Microsoft SIGN IN.' }
            }
        }
        catch { Write-Host ('  Could not install the Microsoft Graph module: ' + $_.Exception.Message) -ForegroundColor Yellow; Write-Host '  The dashboard offers to try again at the Microsoft SIGN IN.' }
    }
    Write-Host ''
    Write-Host "Done. Version $($metadata.Version) is installed in:"
    Write-Host "  $Target"
    Write-Host 'Updates: the dashboard shows an UPDATE button when a new version is published.'
    if (-not $NoLaunch) { Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\wscript.exe') -ArgumentList ('"' + (Join-Path $Target 'Launch-Dashboard.vbs') + '"') }
}
catch {
    Write-Host ''
    Write-Host ('Installation failed: ' + $_.Exception.Message) -ForegroundColor Red
    exit 1
}
