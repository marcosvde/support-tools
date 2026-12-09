#requires -Version 5.1
[CmdletBinding()]param([string]$Root)
$ErrorActionPreference = 'Stop'
try {
    if ([string]::IsNullOrWhiteSpace($Root)) {
        if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'Start-dashboard.ps1')) {
            $Root = $PSScriptRoot
        } else {
            $Root = Read-Host 'Enter the extracted Support Tools folder (without quotes)'
        }
    }
    Write-Host '=== Support Tools startup diagnostic ==='
    Write-Host ('PowerShell: ' + $PSVersionTable.PSVersion)
    Write-Host ('64-bit process: ' + [Environment]::Is64BitProcess)
    Write-Host ('Language mode: ' + $ExecutionContext.SessionState.LanguageMode)
    Write-Host ('Culture: ' + [Globalization.CultureInfo]::CurrentCulture.Name)
    Write-Host ('Effective execution policy: ' + (Get-ExecutionPolicy))
    Get-ExecutionPolicy -List | Format-Table -AutoSize | Out-Host
    $dashboard = Join-Path $Root 'Start-dashboard.ps1'
    if (-not (Test-Path -LiteralPath $dashboard -PathType Leaf)) {
        throw 'Start-dashboard.ps1 was not found in the selected folder. Extract the complete application ZIP first.'
    }
    Write-Host ('Dashboard signature: ' + (Get-AuthenticodeSignature -LiteralPath $dashboard).Status)
    $zone = @(Get-Content -LiteralPath $dashboard -Stream Zone.Identifier -ErrorAction SilentlyContinue | Where-Object { $_ -match '^ZoneId=\d+$' })
    Write-Host ('Dashboard download zone: ' + $(if ($zone.Count) { $zone -join ', ' } else { 'No ZoneId stream found' }))
    Write-Host 'Opening the dashboard with existing policy and permissions...'
    & $dashboard
    Write-Host 'Dashboard returned without a terminating startup error.'
} catch {
    Write-Host ''
    Write-Host 'STARTUP FAILED' -ForegroundColor Red
    Write-Host $_.Exception.Message -ForegroundColor Red
    Write-Host ('Error ID: ' + $_.FullyQualifiedErrorId)
    Write-Host $_.InvocationInfo.PositionMessage
} finally {
    # The dashboard hides its PowerShell console before initialization. Restore it
    # after failure or normal closure so the diagnostic remains readable.
    if ('Win32' -as [type]) {
        try { [Win32]::ShowWindow([Win32]::GetConsoleWindow(), 5) | Out-Null } catch { }
    }
}
