#requires -Version 5.1
<#
Removes EssilorLuxotticaSupportTools installed by Instalar.ps1: application files, shortcuts and the
Apps & features entry. Settings, logs and saved sign-ins under %LOCALAPPDATA%\EssilorLuxotticaSupportTools
are kept unless -RemoveData is given.
#>
[CmdletBinding()]
param([switch]$Yes, [switch]$RemoveData, [switch]$NoShortcuts, [switch]$NoUninstallEntry)
$ErrorActionPreference = 'Stop'
$target = [IO.Path]::GetFullPath($PSScriptRoot).TrimEnd('\')
$profileRoot = [IO.Path]::GetFullPath($env:USERPROFILE).TrimEnd('\')
# Only ever delete a folder that is clearly a Support Tools installation.
if (-not ((Test-Path -LiteralPath (Join-Path $target 'Start-dashboard.ps1')) -and (Test-Path -LiteralPath (Join-Path $target 'release.json'))) -or $target.Length -le 3 -or $target -ieq $profileRoot) {
    Write-Host 'This folder is not a Support Tools installation; nothing was removed.' -ForegroundColor Red
    exit 1
}
if (-not $Yes) {
    Add-Type -AssemblyName PresentationFramework
    $answer = [Windows.MessageBox]::Show("Remove EssilorLuxottica Support Tools from`n$target ?`n`nYour settings and logs are kept.", 'Uninstall', 'YesNo', 'Question')
    if ($answer -ne 'Yes') { exit 0 }
}
if (-not $NoShortcuts) {
    foreach ($folder in @([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('Programs'))) {
        $link = Join-Path $folder 'EssilorLuxottica Support Tools.lnk'
        if (Test-Path -LiteralPath $link) { Remove-Item -LiteralPath $link -Force }
    }
}
if (-not $NoUninstallEntry) { Remove-Item -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\EssilorLuxotticaSupportTools' -Recurse -Force -ErrorAction SilentlyContinue }
if ($RemoveData) {
    $data = Join-Path $env:LOCALAPPDATA 'EssilorLuxotticaSupportTools'
    if (Test-Path -LiteralPath $data) { Remove-Item -LiteralPath $data -Recurse -Force }
}
# Everything but this script goes now; the script and the folder are removed right after it exits.
Get-ChildItem -LiteralPath $target -Force | Where-Object { $_.FullName -ne $PSCommandPath } | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\cmd.exe') -ArgumentList ('/c ping 127.0.0.1 -n 3 >nul & rmdir /s /q "' + $target + '"') -WindowStyle Hidden
Write-Host 'EssilorLuxotticaSupportTools was removed.'
