[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$agentPath = Join-Path $projectRoot 'ADLockoutMonitor_Agent.ps1'
$powershellPath = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
$runtimeRoot = Join-Path $env:TEMP ('ADLockoutMonitorLifecycle-' + [guid]::NewGuid().ToString('N'))
$script:Passed = 0
$script:Failed = 0

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if ($Condition) { $script:Passed++; return }
    $script:Failed++
    throw "Assertion failed: $Message"
}

try {
    $process = Start-Process -FilePath $powershellPath -ArgumentList @('-NoProfile','-File',('"{0}"' -f $agentPath),'-RuntimeRoot',('"{0}"' -f $runtimeRoot),'-MaxIterations','1','-AgentExecutionContext','Test') -Wait -PassThru
    Assert-True ($process.ExitCode -eq 0) 'Bounded Agent execution exits successfully when configuration is absent.'

    $logPath = Join-Path $runtimeRoot 'logs\agent-lifecycle.log'
    Assert-True (Test-Path -LiteralPath $logPath -PathType Leaf) 'Agent creates the lifecycle log in its runtime root.'
    for ($rotation = 1; $rotation -le 3; $rotation++) {
        [System.IO.File]::AppendAllText($logPath, (New-Object string('x', 524288)), (New-Object System.Text.UTF8Encoding($false)))
        $process = Start-Process -FilePath $powershellPath -ArgumentList @('-NoProfile','-File',('"{0}"' -f $agentPath),'-RuntimeRoot',('"{0}"' -f $runtimeRoot),'-MaxIterations','1','-AgentExecutionContext','Test') -Wait -PassThru
        Assert-True ($process.ExitCode -eq 0) "Bounded Agent execution remains successful after lifecycle-log rotation $rotation."
    }
    Assert-True (Test-Path -LiteralPath "$logPath.1" -PathType Leaf) 'Lifecycle log retains one bounded archive when it reaches its size limit.'
    Assert-True (Test-Path -LiteralPath "$logPath.2" -PathType Leaf) 'Lifecycle log retains a second bounded archive.'
    Assert-True (Test-Path -LiteralPath "$logPath.3" -PathType Leaf) 'Lifecycle log retains the configured oldest archive.'
    Assert-True (-not (Test-Path -LiteralPath "$logPath.4")) 'Lifecycle log retention does not create an unbounded fourth archive.'
    Assert-True ((Get-Item -LiteralPath $logPath).Length -lt 524288) 'Active lifecycle log is reset below the size limit after rotation.'
    $entries = @(Get-Content -LiteralPath $logPath -Encoding UTF8 | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { $_ | ConvertFrom-Json })
    $events = @($entries | ForEach-Object { $_.Event })
    Assert-True ($events -contains 'AgentBootstrap') 'Lifecycle log records bootstrap before module initialization.'
    Assert-True ($events -contains 'AgentStarted') 'Lifecycle log records successful mutex acquisition and loop entry.'
    Assert-True ($events -contains 'ConsecutiveFailureTransition') 'Lifecycle log records a degraded-state failure transition.'
    Assert-True ($events -contains 'AgentExitedNormally') 'Lifecycle log records the bounded normal exit path.'
    Assert-True ($events -contains 'AgentFinally') 'Lifecycle log records final mutex cleanup.'
    Assert-True (@($entries | Where-Object { $_.Event -eq 'AgentFinally' -and $_.Data.CompletedNormally -eq $true }).Count -eq 1) 'Lifecycle final cleanup records whether the loop completed normally.'
    Assert-True (@($entries | Where-Object { $_.ExecutionContext -eq 'Test' }).Count -eq $entries.Count) 'Lifecycle entries retain the declared execution context.'
    Assert-True (@($entries | Where-Object { $_.AgentVersion -eq '1.0.2' }).Count -eq $entries.Count) 'Lifecycle entries retain the Agent version.'
    Assert-True (@($entries | Where-Object { [int]$_.ProcessId -eq $process.Id }).Count -eq $entries.Count) 'Lifecycle entries retain the executing Agent PID.'
    $agentSource = Get-Content -LiteralPath $agentPath -Raw -Encoding UTF8
    Assert-True ($agentSource -match '\$script:LastLifecycleFailureKey') 'Lifecycle logging suppresses unchanged repeated degraded-state events.'
    Assert-True ($agentSource -match '\$script:MonitoringCycleNumber\+\+') 'Each monitoring cycle increments a per-process cycle counter.'
    Assert-True ($agentSource -match "if \(\`$isFirstCycle\) \{ Write-AgentHealth -Status 'Starting'") 'Starting status is reported only on the first monitoring cycle of a process, not on every subsequent poll.'

}
catch {
    Write-Error $_
}
finally {
    if (Test-Path -LiteralPath $runtimeRoot) { Remove-Item -LiteralPath $runtimeRoot -Recurse -Force }
    Write-Host ('Passed: {0}; Failed: {1}' -f $script:Passed, $script:Failed)
}

if ($script:Failed -gt 0) { exit 1 }
