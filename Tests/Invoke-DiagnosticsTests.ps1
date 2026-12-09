[CmdletBinding()]param()
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'Core\SupportTools.KnownIssues.psm1') -Force
$script:count = 0
function Assert-Test($Value, $Message) { if (-not $Value) { throw $Message }; $script:count++ }
$powershell = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'

# 1. The real code base has no diagnostics errors.
$output = & $powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'Tools\Invoke-SupportToolsCodeDiagnostics.ps1') 2>&1 | Out-String
Assert-Test ($LASTEXITCODE -eq 0 -and $output -match '0 error\(s\)') ('The code base must pass the code diagnostics: ' + $output)

# 2. Known runtime errors are recognised, unknown ones are flagged.
$catalog = Get-SupportToolsKnownIssueCatalog
Assert-Test ((Find-SupportToolsKnownIssue -Text 'Microsoft sign-in failed: Missing Microsoft Graph PowerShell module(s): Microsoft.Graph.Authentication.' -Catalog $catalog).Id -eq 'graph-module-missing') 'The missing Graph module must be recognised.'
Assert-Test ((Find-SupportToolsKnownIssue -Text 'Unlock-ADAccount failed: Insufficient access rights to perform the operation' -Catalog $catalog).Id -eq 'ad-insufficient-access') 'Insufficient access must be recognised.'
Assert-Test ($null -eq (Find-SupportToolsKnownIssue -Text 'something nobody has seen before' -Catalog $catalog)) 'An unknown error must not match.'
foreach ($issue in $catalog.RuntimeIssues) { Assert-Test ($issue.Id -and $issue.Pattern -and $issue.Title -and $issue.Fix) "Catalog entry incomplete: $($issue.Id)"; [void][regex]::new($issue.Pattern) }

# 3. Log analysis groups errors, explains known ones and flags unknown ones.
$data = Join-Path $env:TEMP ('diag-' + [guid]::NewGuid().ToString('N'))
try {
    $logs = Join-Path $data 'Logs'; $null = New-Item -ItemType Directory -Path $logs -Force
    $now = [DateTime]::Now
    $lines = @(
        ('{0} [ERROR] Dashboard Microsoft sign-in failed: Missing Microsoft Graph PowerShell module(s): Microsoft.Graph.Authentication.' -f $now.AddMinutes(-5).ToString('o')),
        ('{0} [ERROR] Dashboard Microsoft sign-in failed: Missing Microsoft Graph PowerShell module(s): Microsoft.Graph.Authentication.' -f $now.AddMinutes(-2).ToString('o')),
        ('{0} [WARNING] Brand new failure 42 happened' -f $now.AddMinutes(-1).ToString('o')),
        ('{0} [INFORMATION] Everything fine' -f $now.ToString('o')),
        ('{0} [ERROR] Very old error' -f $now.AddDays(-30).ToString('o'))
    )
    [IO.File]::WriteAllLines((Join-Path $logs 'SupportTools.log'), $lines)
    [IO.File]::WriteAllText((Join-Path $logs 'startup-last.err.txt'), 'simulated startup failure: running scripts is disabled on this system')
    Copy-Item (Join-Path $logs 'startup-last.err.txt') (Join-Path $logs 'startup-x.err.txt')
    $analysis = @(Get-SupportToolsLogAnalysis -DataRoot $data -Days 7)
    $graph = $analysis | Where-Object Id -eq 'graph-module-missing'
    Assert-Test ($graph -and $graph.Count -eq 2 -and $graph.Known) 'Repeated known errors must be grouped with their count.'
    Assert-Test (@($analysis | Where-Object { -not $_.Known -and $_.Sample -match 'Brand new failure' }).Count -eq 1) 'An unknown warning must be flagged as unknown.'
    Assert-Test (@($analysis | Where-Object Id -eq 'script-execution-blocked').Count -eq 1) 'Startup error files must be analysed too.'
    Assert-Test (-not ($analysis | Where-Object { $_.Sample -match 'Very old|Everything fine' })) 'Old entries and information lines must be ignored.'
    Assert-Test ((Format-SupportToolsLogAnalysis -Analysis $analysis) -match '\[UNKNOWN\]' -and (Format-SupportToolsLogAnalysis -Analysis @()) -match 'No errors') 'The report must show unknown and empty states.'

    # 4. The static diagnostics catch the bugs that already hurt in the field.
    $bad = Join-Path $data 'bad'
    foreach ($relative in 'Core\SupportTools.Distribution.psm1', 'Core\SupportTools.KnownIssues.psm1', 'Core\KnownIssues.txt', 'Tools\Invoke-SupportToolsCodeDiagnostics.ps1') {
        $to = Join-Path $bad $relative; $null = New-Item -ItemType Directory -Path (Split-Path $to) -Force; Copy-Item (Join-Path $root $relative) $to
    }
    $null = New-Item -ItemType Directory -Path (Join-Path $bad 'ADLockoutMonitor\Config') -Force
    [IO.File]::WriteAllText((Join-Path $bad 'ADLockoutMonitor\Config\config.json'), '{}')
    [IO.File]::WriteAllText((Join-Path $bad 'Start-dashboard.ps1'), @'
Import-Module (Join-Path $PSScriptRoot 'Core\DoesNotExist.psm1')
$x = Join-Path $PSScriptRoot 'ADLockoutMonitor\Config\config.json'
Get-SupportToolsNothingAtAll
function Broken {
'@)
    $output = & $powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $bad 'Tools\Invoke-SupportToolsCodeDiagnostics.ps1') 2>&1 | Out-String
    Assert-Test ($LASTEXITCODE -eq 1) 'A broken project must fail the diagnostics.'
    Assert-Test ($output -match 'syntax' -and $output -match 'missing-file' -and $output -match 'undefined-function') 'Syntax errors, missing files and undefined functions must be reported.'
    [IO.File]::WriteAllText((Join-Path $bad 'Start-dashboard.ps1'), "`$x = Join-Path `$PSScriptRoot 'ADLockoutMonitor\Config\config.json'`r`n")
    $output = & $powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $bad 'Tools\Invoke-SupportToolsCodeDiagnostics.ps1') 2>&1 | Out-String
    Assert-Test ($output -match 'not-shipped') 'A referenced file that the release does not ship must be reported (the missing config.default.json bug).'
    "PASS: $script:count diagnostics assertions; clean code base, catalog matching, log analysis, and detection of syntax/missing/unshipped/undefined problems."
}
finally {
    if (Test-Path -LiteralPath $data) { $safe = [IO.Path]::GetFullPath($data); if ($safe.StartsWith($env:TEMP, [StringComparison]::OrdinalIgnoreCase)) { Remove-Item -LiteralPath $safe -Recurse -Force -ErrorAction SilentlyContinue } }
}
