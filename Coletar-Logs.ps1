# Collects the Support Tools logs and basic environment facts into one ZIP on the Desktop.
# No secrets are read: credential files, tokens and the Windows credential store are never included.
[CmdletBinding()]param()
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$data = Join-Path $env:LOCALAPPDATA 'EssilorLuxotticaSupportTools'
$stage = Join-Path $env:TEMP ('SupportToolsLogs-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $stage -Force
try {
    $info = New-Object System.Collections.Generic.List[string]
    $info.Add("Collected: $(Get-Date -Format o)")
    $info.Add("Computer: $env:COMPUTERNAME  User: $env:USERNAME")
    $info.Add("OS: $([Environment]::OSVersion.VersionString)  PowerShell: $($PSVersionTable.PSVersion)  64-bit: $([Environment]::Is64BitProcess)")
    $info.Add("Language mode: $($ExecutionContext.SessionState.LanguageMode)  Execution policy: $(Get-ExecutionPolicy)")
    $info.Add("Install folder: $root")
    try { $info.Add('release.json: ' + ((Get-Content -LiteralPath (Join-Path $root 'release.json') -Raw -ErrorAction Stop) -replace '\s+', ' ')) } catch { $info.Add('release.json: not readable') }
    foreach ($m in 'ActiveDirectory', 'Microsoft.Graph.Authentication', 'Microsoft.Graph.Identity.DirectoryManagement') {
        $found = Get-Module -ListAvailable -Name $m -ErrorAction SilentlyContinue | Select-Object -First 1
        $info.Add("Module $m : $(if ($found) { $found.Version } else { 'NOT INSTALLED' })")
    }
    $events = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Level = 1, 2; StartTime = (Get-Date).AddDays(-2) } -MaxEvents 40 -ErrorAction SilentlyContinue | Where-Object { $_.ProviderName -match 'NET Runtime|Application Error|PowerShell' } | Select-Object -First 15)
    $info.Add("Recent application errors (2 days): $($events.Count)")
    foreach ($e in $events) { $info.Add(('  {0} {1}: {2}' -f $e.TimeCreated.ToString('s'), $e.ProviderName, (($e.Message -split "`r?`n" | Select-Object -First 3) -join ' | '))) }
    [IO.File]::WriteAllLines((Join-Path $stage 'environment.txt'), $info)
    foreach ($folder in 'Logs', 'logs') {
        $from = Join-Path $data $folder
        if (Test-Path -LiteralPath $from) { Copy-Item -LiteralPath $from -Destination (Join-Path $stage $folder) -Recurse -Force -ErrorAction SilentlyContinue }
    }
    $monitor = Join-Path $data 'ADLockoutMonitor'
    foreach ($file in 'agent-health.json', 'config.json') {
        $path = Join-Path $monitor $file
        if (Test-Path -LiteralPath $path) { $null = New-Item -ItemType Directory -Path (Join-Path $stage 'ADLockoutMonitor') -Force; Copy-Item -LiteralPath $path -Destination (Join-Path $stage 'ADLockoutMonitor') -Force }
    }
    $audit = Join-Path $monitor 'logs'
    if (Test-Path -LiteralPath $audit) { Copy-Item -LiteralPath $audit -Destination (Join-Path $stage 'ADLockoutMonitor\logs') -Recurse -Force -ErrorAction SilentlyContinue }
    try {
        Import-Module (Join-Path $root 'Core\SupportTools.KnownIssues.psm1') -ErrorAction Stop
        [IO.File]::WriteAllText((Join-Path $stage 'analysis.txt'), (Format-SupportToolsLogAnalysis -Analysis @(Get-SupportToolsLogAnalysis -Days 7)))
    } catch { [IO.File]::WriteAllText((Join-Path $stage 'analysis.txt'), "Analysis unavailable: $($_.Exception.Message)") }
    $desktop = [Environment]::GetFolderPath('Desktop')
    $zip = Join-Path $desktop ('SupportTools-logs-{0}-{1}.zip' -f $env:COMPUTERNAME, (Get-Date -Format 'yyyyMMdd-HHmmss'))
    Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $zip -Force
    Write-Host "Done. Send this file to support: $zip"
}
finally { Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue }
