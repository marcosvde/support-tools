[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$consolePath = Join-Path $projectRoot 'ADLockoutMonitor_Console.ps1'
$powershellPath = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
$runtimeRoot = Join-Path ([io.path]::GetTempPath()) ('ADLockoutMonitorProductionUnlockDialog-' + [guid]::NewGuid().ToString('N'))
$stdoutPath = Join-Path $runtimeRoot 'stdout.txt'
$stderrPath = Join-Path $runtimeRoot 'stderr.txt'

try {
    [void][io.directory]::CreateDirectory($runtimeRoot)
    $process = Start-Process -FilePath $powershellPath -ArgumentList @('-STA','-NoProfile','-File',('"{0}"' -f $consolePath),'-RuntimeRoot',('"{0}"' -f $runtimeRoot),'-RunUnlockDialogInteractionTest') -Wait -PassThru -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
    $stdout = if (Test-Path -LiteralPath $stdoutPath) { Get-Content -LiteralPath $stdoutPath -Raw } else { '' }
    $stderr = if (Test-Path -LiteralPath $stderrPath) { Get-Content -LiteralPath $stderrPath -Raw } else { '' }
    if ($process.ExitCode -ne 0) { throw "Production unlock dialog interaction test failed with exit code $($process.ExitCode). $stdout $stderr" }
    if ($stdout -notmatch 'Production unlock dialog interaction test: PASS') { throw "Production unlock dialog interaction test did not report PASS. $stdout $stderr" }
    if ($stdout -match 'not-a-real-password') { throw 'The synthetic test password leaked into process output.' }
    Write-Host 'Passed: 1; Failed: 0'
}
finally {
    if (Test-Path -LiteralPath $runtimeRoot) { Remove-Item -LiteralPath $runtimeRoot -Recurse -Force }
}
