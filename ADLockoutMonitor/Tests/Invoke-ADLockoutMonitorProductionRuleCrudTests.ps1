[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$consolePath = Join-Path $projectRoot 'ADLockoutMonitor_Console.ps1'
$powershellPath = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
$runtimeRoot = Join-Path ([io.path]::GetTempPath()) ('ADLockoutMonitorProductionRuleCrud-' + [guid]::NewGuid().ToString('N'))
$stdoutPath = Join-Path $runtimeRoot 'stdout.txt'
$stderrPath = Join-Path $runtimeRoot 'stderr.txt'

try {
    [void][io.directory]::CreateDirectory($runtimeRoot)
    [io.file]::WriteAllText((Join-Path $runtimeRoot 'occurrences.json'), '{"SchemaVersion":1,"Items":[{"OccurrenceId":"historical|1","MatchedRuleIds":["deleted-rule-fixture"]}]}', (New-Object text.UTF8Encoding($false)))
    [io.file]::WriteAllText((Join-Path $runtimeRoot 'notifications.json'), '{"SchemaVersion":1,"Items":[{"NotificationId":"historical","RuleId":"deleted-rule-fixture"}]}', (New-Object text.UTF8Encoding($false)))
    $process = Start-Process -FilePath $powershellPath -ArgumentList @('-STA','-NoProfile','-File',('"{0}"' -f $consolePath),'-RuntimeRoot',('"{0}"' -f $runtimeRoot),'-RunRuleCrudInteractionTest') -Wait -PassThru -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
    $stdout = if (Test-Path -LiteralPath $stdoutPath) { Get-Content -LiteralPath $stdoutPath -Raw } else { '' }
    $stderr = if (Test-Path -LiteralPath $stderrPath) { Get-Content -LiteralPath $stderrPath -Raw } else { '' }
    if ($process.ExitCode -ne 0) { throw "Production Rule CRUD interaction test failed with exit code $($process.ExitCode). $stdout $stderr" }
    if ($stdout -notmatch 'Production Rule CRUD interaction test: PASS') { throw "Production Rule CRUD interaction test did not report PASS. $stdout $stderr" }
    Write-Host 'Passed: 1; Failed: 0'
}
finally {
    if (Test-Path -LiteralPath $runtimeRoot) { Remove-Item -LiteralPath $runtimeRoot -Recurse -Force }
}
