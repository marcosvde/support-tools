[CmdletBinding(SupportsShouldProcess = $true)]
param([string]$AgentPath, [string]$TaskUser, [string]$TaskPath = '\EssilorLuxotticaTools\')

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($AgentPath)) { $AgentPath = Join-Path $PSScriptRoot 'ADLockoutMonitor_Agent.ps1' }
if (-not (Test-Path -LiteralPath $AgentPath -PathType Leaf)) { throw "Agent script not found: $AgentPath" }
$TaskName = 'ADLockoutMonitor-Agent'
$taskUser = if ([string]::IsNullOrWhiteSpace($TaskUser)) { [System.Security.Principal.WindowsIdentity]::GetCurrent().Name } else { $TaskUser.Trim() }
$powershellPath = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
if (-not (Test-Path -LiteralPath $powershellPath -PathType Leaf)) { throw "Windows PowerShell 5.1 was not found: $powershellPath" }
$action = New-ScheduledTaskAction -Execute $powershellPath -Argument ('-NoProfile -WindowStyle Hidden -File "{0}"' -f $AgentPath)
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $taskUser
$principal = New-ScheduledTaskPrincipal -UserId $taskUser -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit (New-TimeSpan -Days 3650) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable
if ($PSCmdlet.ShouldProcess($TaskName, 'Create per-user AD Lockout Monitor Scheduled Task')) {
    Register-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Description 'EssilorLuxottica Support Tools AD Lockout Monitor background agent (read-only).' -Force -ErrorAction Stop
}
