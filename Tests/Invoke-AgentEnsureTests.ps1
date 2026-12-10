#requires -Version 5.1
[CmdletBinding()]param()
# The dashboard must get the monitor Agent running on any computer: fresh heartbeat = nothing to do, otherwise the existing task,
# otherwise a direct hidden start. Registration and the direct start are replaced by recorders; nothing real is started.
$ErrorActionPreference = 'Stop'
$projectDir = Split-Path -Parent $PSScriptRoot
$modulePath = Join-Path $projectDir 'ADLockoutMonitor\Modules\ADLockoutMonitor.Console.psm1'
Import-Module $modulePath -Force
$module = Get-Module ADLockoutMonitor.Console
$script:count = 0
function Assert-Test([bool]$Condition, [string]$Message) { $script:count++; if (-not $Condition) { throw "FAIL: $Message" } }

$runtime = Join-Path $env:TEMP ('agent-ensure-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $runtime -Force | Out-Null
try {
    & $module {
        $script:Calls = @()
        function script:Start-ScheduledTask { param($TaskName, $TaskPath, $ErrorAction) $script:Calls += 'task'; if ($script:TaskThrows) { throw 'The system cannot find the file specified.' } }
        function script:Start-ADLockoutMonitorAgentProcess { $script:Calls += 'direct' }
        function script:Write-ADLockoutSupportLog { param($Level, $Message) }
    }
    function Set-Heartbeat([datetime]$Utc) { [IO.File]::WriteAllText((Join-Path $runtime 'agent-health.json'), (@{ Status = 'Healthy'; LastHeartbeatUtc = $Utc.ToString('o') } | ConvertTo-Json)) }
    function Get-Calls { @(& $module { $script:Calls }) -join ',' }
    function Reset-Mocks([bool]$TaskThrows) { & $module { param($t) $script:Calls = @(); $script:TaskThrows = $t } $TaskThrows }

    Reset-Mocks $false; Set-Heartbeat ([datetime]::UtcNow.AddSeconds(-20))
    $result = Start-ADLockoutMonitorAgentIfNeeded -RuntimeRoot $runtime
    Assert-Test ($result -eq 'Running' -and (Get-Calls) -eq '') 'A fresh heartbeat must not start anything.'

    Reset-Mocks $false; Set-Heartbeat ([datetime]::UtcNow.AddMinutes(-30))
    $result = Start-ADLockoutMonitorAgentIfNeeded -RuntimeRoot $runtime
    Assert-Test ($result -eq 'StartedTask' -and (Get-Calls) -eq 'task') 'A stale heartbeat must start the existing task.'

    Reset-Mocks $true; Set-Heartbeat ([datetime]::UtcNow.AddMinutes(-30))
    $result = Start-ADLockoutMonitorAgentIfNeeded -RuntimeRoot $runtime
    Assert-Test ($result -eq 'StartedDirect' -and (Get-Calls) -eq 'task,direct') 'A missing task must fall back to a direct Agent start.'

    Remove-Item (Join-Path $runtime 'agent-health.json') -Force
    Reset-Mocks $true
    $result = Start-ADLockoutMonitorAgentIfNeeded -RuntimeRoot $runtime
    Assert-Test ($result -eq 'StartedDirect') 'A computer where the Agent never ran (no health file) must start it.'

    [IO.File]::WriteAllText((Join-Path $runtime 'agent-health.json'), '{ not json')
    Reset-Mocks $true
    $result = Start-ADLockoutMonitorAgentIfNeeded -RuntimeRoot $runtime
    Assert-Test ($result -eq 'StartedDirect') 'A corrupt health file must not block the start.'

    # The dashboard calls it after the window is up and silently.
    $dashboard = [IO.File]::ReadAllText((Join-Path $projectDir 'Start-dashboard.ps1'))
    Assert-Test ($dashboard -match 'Initialize-DashboardWin32; Start-DashboardAgentEnsure') 'The dashboard must ensure the Agent after it is shown.'
    Assert-Test ($dashboard -match 'Start-ADLockoutMonitorAgentIfNeeded') 'The dashboard worker must call the ensure function.'
    "PASS: $script:count agent ensure assertions; fresh heartbeat, existing task, direct fallback, first run and corrupt state."
}
finally { Remove-Item -LiteralPath $runtime -Recurse -Force -ErrorAction SilentlyContinue }
