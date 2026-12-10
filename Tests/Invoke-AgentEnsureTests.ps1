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
        function script:Write-ADLockoutSupportLog { param($Level, $Message) }
        function script:Test-ADLockoutComputerInDomain { return [bool]$script:InDomain }
        function script:Stop-ADLockoutMonitorAgentProcess { $script:Calls += 'stop' }
        function script:Start-ADLockoutMonitorAgentProcess { param([pscredential]$Credential, [string]$Domain) $script:Calls += $(if ($Credential) { 'netonly' } else { 'direct' }) }
    }
    function Set-Heartbeat([datetime]$Utc) { [IO.File]::WriteAllText((Join-Path $runtime 'agent-health.json'), (@{ Status = 'Healthy'; LastHeartbeatUtc = $Utc.ToString('o') } | ConvertTo-Json)) }
    function Get-Calls { @(& $module { $script:Calls }) -join ',' }
    function Reset-Mocks([bool]$TaskThrows) { & $module { param($t) $script:Calls = @(); $script:TaskThrows = $t } $TaskThrows }

    function Set-InDomain([bool]$Value) { & $module { param($v) $script:InDomain = $v } $Value }
    function Set-HeartbeatStatus([string]$Status, [string]$Message, [int]$AgeSeconds) { [IO.File]::WriteAllText((Join-Path $runtime 'agent-health.json'), (@{ Status = $Status; Message = $Message; LastHeartbeatUtc = [datetime]::UtcNow.AddSeconds(-$AgeSeconds).ToString('o') } | ConvertTo-Json)) }
    $netCredential = [pscredential]::new('tech.account', (ConvertTo-SecureString 'not-a-real-password' -AsPlainText -Force))
    Set-InDomain $true

    Reset-Mocks $false; Set-Heartbeat ([datetime]::UtcNow.AddSeconds(-20))
    $result = Start-ADLockoutMonitorAgentIfNeeded -RuntimeRoot $runtime
    Assert-Test ($result -eq 'Running' -and (Get-Calls) -eq '') 'A fresh heartbeat must not start anything.'

    Reset-Mocks $false; Set-Heartbeat ([datetime]::UtcNow.AddMinutes(-30))
    $result = Start-ADLockoutMonitorAgentIfNeeded -RuntimeRoot $runtime
    Assert-Test ($result -eq 'StartedTask' -and (Get-Calls) -eq 'task') 'A stale heartbeat must start the existing task.'

    Reset-Mocks $true; Set-Heartbeat ([datetime]::UtcNow.AddMinutes(-30))
    $result = Start-ADLockoutMonitorAgentIfNeeded -RuntimeRoot $runtime
    Assert-Test ($result -eq 'StartedDirect' -and (Get-Calls) -eq 'task,direct') 'A missing task must fall back to a direct Agent start.'

    Remove-Item (Join-Path $runtime 'agent-health.json') -Force -ErrorAction SilentlyContinue
    Reset-Mocks $true
    $result = Start-ADLockoutMonitorAgentIfNeeded -RuntimeRoot $runtime
    Assert-Test ($result -eq 'StartedDirect') 'A computer where the Agent never ran (no health file) must start it.'

    [IO.File]::WriteAllText((Join-Path $runtime 'agent-health.json'), '{ not json')
    Reset-Mocks $true
    $result = Start-ADLockoutMonitorAgentIfNeeded -RuntimeRoot $runtime
    Assert-Test ($result -eq 'StartedDirect') 'A corrupt health file must not block the start.'

    # Computer outside the domain (Full Entra ID on the VPN): the Agent starts with the environment account as a network-only credential.
    Set-InDomain $false
    Remove-Item (Join-Path $runtime 'agent-health.json') -Force -ErrorAction SilentlyContinue
    Reset-Mocks $false
    $result = Start-ADLockoutMonitorAgentIfNeeded -RuntimeRoot $runtime -NetworkCredential $netCredential -Domain 'elcorp.group'
    Assert-Test ($result -eq 'StartedNetOnly' -and (Get-Calls) -eq 'netonly') 'Outside the domain the Agent must start with network-only credentials.'

    Reset-Mocks $false
    $result = Start-ADLockoutMonitorAgentIfNeeded -RuntimeRoot $runtime
    Assert-Test ($result -eq 'StartedTask') 'Outside the domain without a credential the normal start applies.'

    Set-InDomain $true; Reset-Mocks $false; Remove-Item (Join-Path $runtime 'agent-health.json') -Force -ErrorAction SilentlyContinue
    $result = Start-ADLockoutMonitorAgentIfNeeded -RuntimeRoot $runtime -NetworkCredential $netCredential -Domain 'elcorp.group'
    Assert-Test ($result -eq 'StartedTask' -and (Get-Calls) -eq 'task') 'A computer in the domain must keep its own identity (no network-only Agent).'

    Set-InDomain $false; Reset-Mocks $false
    Set-HeartbeatStatus 'Degraded' 'Unable to discover the current PDC emulator: Unable to contact the server.' 20
    $result = Start-ADLockoutMonitorAgentIfNeeded -RuntimeRoot $runtime -NetworkCredential $netCredential -Domain 'elcorp.group'
    Assert-Test ($result -eq 'StartedNetOnly' -and (Get-Calls) -eq 'stop,netonly') 'An Agent that cannot reach the directory must be replaced by a network-only Agent.'

    Reset-Mocks $false
    Set-HeartbeatStatus 'Healthy' 'PDC monitoring completed successfully.' 20
    $result = Start-ADLockoutMonitorAgentIfNeeded -RuntimeRoot $runtime -NetworkCredential $netCredential -Domain 'elcorp.group'
    Assert-Test ($result -eq 'Running' -and (Get-Calls) -eq '') 'A healthy Agent must be left alone.'

    # Account name forms tried for the network-only session (Full Entra ID computers refuse some of them).
    Import-Module (Join-Path $projectDir 'Core\SupportTools.NetOnly.psm1') -Force
    $forms = @(Get-SupportToolsNetOnlyForms -UserName 'tech.account' -Domain 'elcorp.group')
    Assert-Test ($forms[0].Name -eq 'ImplicitUpn' -and $forms[0].User -eq 'tech.account@elcorp.group' -and $null -eq $forms[0].Domain -and $forms.Count -eq 4) 'A bare account name must try user@domain first, then domain, null domain and NetBIOS.'
    $forms = @(Get-SupportToolsNetOnlyForms -UserName 'ELCORP\tech.account')
    Assert-Test ($forms.Count -eq 1 -and $forms[0].User -eq 'tech.account' -and $forms[0].Domain -eq 'ELCORP') 'DOMAIN\user must be split.'
    $forms = @(Get-SupportToolsNetOnlyForms -UserName 'tech.account@elcorp.group')
    Assert-Test ($forms.Count -eq 1 -and $forms[0].Name -eq 'Upn') 'A UPN is used as is.'
    Assert-Test (-not (Select-String -Path (Join-Path $projectDir 'Core\SupportTools.NetOnly.psm1') -Pattern 'Set-Content|Out-File|AppendAllText|WriteAllText' -Quiet)) 'The network-only module must never write the credential to disk.'

    # The dashboard calls it after the window is up and silently.
    $dashboard = [IO.File]::ReadAllText((Join-Path $projectDir 'Start-dashboard.ps1'))
    Assert-Test ($dashboard -match 'Initialize-DashboardWin32; Start-DashboardAgentEnsure') 'The dashboard must ensure the Agent after it is shown.'
    Assert-Test ($dashboard -match 'Start-ADLockoutMonitorAgentIfNeeded') 'The dashboard worker must call the ensure function.'
    "PASS: $script:count agent ensure assertions; fresh heartbeat, existing task, direct fallback, first run, corrupt state and network-only start outside the domain."
}
finally { Remove-Item -LiteralPath $runtime -Recurse -Force -ErrorAction SilentlyContinue }
