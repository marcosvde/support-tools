Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'ADLockoutMonitor.Core.psm1')

function Write-ADLockoutUnlockAuditEntry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RuntimeRoot,
        [Parameter(Mandatory)][string]$TargetSamAccountName,
        [Parameter(Mandatory)][string]$TargetObjectGuid,
        [string]$TargetDistinguishedName,
        [Parameter(Mandatory)][string]$PerformedByAccount,
        [Parameter(Mandatory)][string]$ConsoleUser,
        [Parameter(Mandatory)][ValidateSet('Success', 'Failed')][string]$Result,
        [string]$ErrorMessage,
        [bool]$PostUnlockConfirmedUnlocked
    )
    $logDirectory = Join-Path $RuntimeRoot 'logs'
    if (-not (Test-Path -LiteralPath $logDirectory)) { [void](New-Item -ItemType Directory -Path $logDirectory -Force) }
    $logPath = Join-Path $logDirectory 'unlock-audit.log'
    $entry = [ordered]@{
        TimestampUtc = [datetime]::UtcNow.ToString('o')
        TargetSamAccountName = $TargetSamAccountName
        TargetObjectGuid = $TargetObjectGuid
        TargetDistinguishedName = $TargetDistinguishedName
        PerformedByAccount = $PerformedByAccount
        ConsoleUser = $ConsoleUser
        Result = $Result
        Error = $ErrorMessage
        PostUnlockConfirmedUnlocked = $PostUnlockConfirmedUnlocked
    }
    [System.IO.File]::AppendAllText($logPath, (($entry | ConvertTo-Json -Depth 5 -Compress) + [Environment]::NewLine), (New-Object System.Text.UTF8Encoding($false)))
}

function Format-ADLockoutOperatorTimestamp {
    param($Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return '' }
    try { return (([datetime]$Value).ToUniversalTime().ToString('yyyy-MM-dd HH:mm') + ' UTC') } catch { return $Value }
}

function Format-ADLockoutOperatorDuration {
    param($Value, [datetime]$NowUtc = [datetime]::UtcNow)
    if ([string]::IsNullOrWhiteSpace($Value)) { return '' }
    try { $elapsed = $NowUtc.ToUniversalTime() - ([datetime]$Value).ToUniversalTime() } catch { return '' }
    if ($elapsed.TotalSeconds -lt 0) { return '' }
    if ($elapsed.TotalDays -ge 1) { return '{0}d {1}h' -f [int]$elapsed.Days, $elapsed.Hours }
    if ($elapsed.TotalHours -ge 1) { return '{0}h {1}m' -f [int]$elapsed.Hours, $elapsed.Minutes }
    return '{0}m' -f [int][math]::Max(0, [math]::Floor($elapsed.TotalMinutes))
}

function Get-ADLockoutAgentTaskStatus {
    [CmdletBinding()]
    param([string]$TaskName = 'ADLockoutMonitor-Agent', [string]$TaskPath = '\EssilorLuxotticaTools\', [bool]$AgentIsStale = $false, [string]$KnownState, [string]$KnownError)
    try {
        # KnownState/KnownError carry a result read earlier in the background (Get-ScheduledTask
        # takes 1-3 s); only the stale-dependent action is recomputed here.
        if ($KnownError) { throw $KnownError }
        if ($KnownState) { $state = $KnownState }
        else {
            $task = Get-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -ErrorAction Stop
            $state = $task.State.ToString()
        }
        $canRestart = ($state -eq 'Running' -and $AgentIsStale)
        $action = if ($state -eq 'Disabled') { 'Disabled' } elseif ($state -eq 'Ready') { 'Start' } elseif (-not $AgentIsStale) { 'None' } elseif ($canRestart) { 'Restart' } else { 'Unavailable' }
        $message = if ($state -eq 'Disabled') { 'The Agent scheduled task is disabled. An authorized operator must enable it in Task Scheduler.' } elseif ($action -eq 'Unavailable') { "The Agent scheduled task cannot be started in its current state: $state." } else { '' }
        return [pscustomobject]@{ Found = $true; State = $state; CanStart = ($action -eq 'Start'); CanRestart = $canRestart; ShowAction = ($action -in @('Start', 'Restart', 'Unavailable')); Action = $action; Message = $message; Error = $null }
    }
    catch {
        $taskMissing = [bool]($_.Exception.Message -match '(?i)No MSFT_ScheduledTask|cannot find the (file|path)|not found|0x80070002')
        if ($taskMissing) {
            return [pscustomobject]@{ Found = $false; TaskMissing = $true; State = 'NotRegistered'; CanStart = $true; CanRestart = $false; ShowAction = $true; Action = 'Start'; Message = 'The Agent is not registered on this computer yet. Starting it registers a per-user logon task (no administrator needed) and starts it.'; Error = $_.Exception.Message }
        }
        return [pscustomobject]@{ Found = $false; State = 'Unknown'; CanStart = $false; CanRestart = $false; ShowAction = $AgentIsStale; Action = 'Unavailable'; Message = 'The Agent scheduled task could not be inspected. It may be missing or inaccessible to this Windows identity. An authorized administrator must verify its registration and permissions. No replacement task will be created.'; Error = $_.Exception.Message }
    }
}

# The scheduled-task query takes 1-3 s. When the Console enables background mode, it runs in a
# background runspace at most every 30 s and the UI thread only reads the last result (a neutral
# "Checking" status until the first one arrives). Without it (tests, scripts) the query is direct.
$script:TaskStatusBackground = $false
$script:TaskStatusCache = $null
$script:TaskStatusJob = $null
$script:TaskStatusForce = $false

function Enable-ADLockoutBackgroundTaskStatus { $script:TaskStatusBackground = $true }
function Request-ADLockoutTaskStatusRefresh { $script:TaskStatusForce = $true }

function Test-ADLockoutAgentRunsOutsideTask {
    # True when a healthy heartbeat was written by a live Agent process. The Agent may run without the scheduled task
    # (started by the dashboard, or with network-only credentials on a computer outside the domain).
    [CmdletBinding()]
    param($Health, [string]$Status)
    if (-not $Health -or $Status -ne 'Healthy') { return $false }
    if (-not $Health.PSObject.Properties['ProcessId'] -or -not $Health.ProcessId) { return $false }
    $heartbeatProcess = Get-Process -Id ([int]$Health.ProcessId) -ErrorAction SilentlyContinue
    return [bool]($heartbeatProcess -and $heartbeatProcess.ProcessName -eq 'powershell')
}

function Get-ADLockoutCachedTaskStatus {
    [CmdletBinding()]
    param([bool]$AgentIsStale = $false)
    if (-not $script:TaskStatusBackground) { return (Get-ADLockoutAgentTaskStatus -AgentIsStale $AgentIsStale) }
    $job = $script:TaskStatusJob
    if ($job -and $job.Handle.IsCompleted) {
        try {
            $result = @($job.Shell.EndInvoke($job.Handle))
            if ($result.Count -gt 0) { $script:TaskStatusCache = [pscustomobject]@{ State = $result[0].State; Error = $result[0].Error; AtUtc = [datetime]::UtcNow } }
        } catch { }
        try { $job.Shell.Dispose() } catch { }
        $script:TaskStatusJob = $null
    }
    $age = if ($script:TaskStatusCache) { ([datetime]::UtcNow - $script:TaskStatusCache.AtUtc).TotalSeconds } else { [double]::MaxValue }
    if (-not $script:TaskStatusJob -and ($script:TaskStatusForce -or $age -ge 30)) {
        $script:TaskStatusForce = $false
        try {
            $shell = [powershell]::Create()
            $null = $shell.AddScript({
                param($ModulePath)
                Import-Module $ModulePath
                $status = Get-ADLockoutAgentTaskStatus -AgentIsStale $false
                [pscustomobject]@{ State = $status.State; Error = $status.Error }
            }).AddArgument($PSCommandPath)
            $script:TaskStatusJob = [pscustomobject]@{ Shell = $shell; Handle = $shell.BeginInvoke() }
        } catch { $script:TaskStatusJob = $null }
    }
    if (-not $script:TaskStatusCache) {
        return [pscustomobject]@{ Found = $true; State = 'Checking'; CanStart = $false; CanRestart = $false; ShowAction = $false; Action = 'None'; Message = ''; Error = $null }
    }
    if ($script:TaskStatusCache.Error) { return (Get-ADLockoutAgentTaskStatus -AgentIsStale $AgentIsStale -KnownError $script:TaskStatusCache.Error) }
    return (Get-ADLockoutAgentTaskStatus -AgentIsStale $AgentIsStale -KnownState $script:TaskStatusCache.State)
}
function New-ADLockoutLockPopup {
    # Minimal Windows-style notice for newly locked accounts, bottom-right of the work area.
    # Returns the (not yet shown) window. OnUnlock receives the listed items when the button is used.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Items,
        [scriptblock]$OnUnlock,
        [bool]$CanUnlock = $false,
        [int]$AutoCloseSeconds = 90
    )
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
    [xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="340" SizeToContent="Height" WindowStyle="None" ResizeMode="NoResize" ShowInTaskbar="False" ShowActivated="False"
        Topmost="True" Background="White" BorderBrush="#C9D1D9" BorderThickness="1" WindowStartupLocation="Manual">
  <Grid>
    <Border Width="4" HorizontalAlignment="Left" Background="#C42B1C"/>
    <StackPanel Margin="16,10,10,12">
      <DockPanel>
        <Button Name="CloseButton" DockPanel.Dock="Right" Content="&#x2715;" Width="24" Height="22" Background="Transparent" BorderThickness="0" Foreground="#5A6673" ToolTip="Dismiss"/>
        <TextBlock Name="TitleText" FontSize="14" FontWeight="SemiBold" Foreground="#152238" VerticalAlignment="Center"/>
      </DockPanel>
      <TextBlock Name="BodyText" Margin="0,6,0,0" Foreground="#243447" TextWrapping="Wrap"/>
      <StackPanel Orientation="Horizontal" Margin="0,10,0,0">
        <Button Name="UnlockButton" Content="Unlock now" Padding="14,4" Background="#0067C0" Foreground="White" BorderThickness="0"/>
        <Button Name="DismissButton" Content="Dismiss" Padding="14,4" Margin="8,0,0,0"/>
      </StackPanel>
    </StackPanel>
  </Grid>
</Window>
'@
    $window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
    $title = $window.FindName('TitleText'); $body = $window.FindName('BodyText')
    $unlock = $window.FindName('UnlockButton'); $dismiss = $window.FindName('DismissButton'); $close = $window.FindName('CloseButton')
    $list = @($Items)
    $title.Text = if ($list.Count -eq 1) { 'Account locked' } else { "$($list.Count) accounts locked" }
    $lines = @($list | Select-Object -First 3 | ForEach-Object {
        $display = [string]$_.SamAccountName
        if ($_.PSObject.Properties['Name'] -and $_.Name) { $display += ' - ' + $_.Name }
        if ($_.PSObject.Properties['Tier'] -and $_.Tier) { $display += ' (' + $_.Tier + ')' }
        $display
    })
    if ($list.Count -gt 3) { $lines += "+ $($list.Count - 3) more" }
    $body.Text = $lines -join "`n"
    $unlock.Visibility = if ($CanUnlock -and $OnUnlock) { 'Visible' } else { 'Collapsed' }
    $unlock.Content = if ($list.Count -gt 1) { 'Unlock all' } else { 'Unlock now' }
    $window.Tag = [pscustomobject]@{ Items = $list }
    $dismiss.Add_Click({ $window.Close() }.GetNewClosure())
    $close.Add_Click({ $window.Close() }.GetNewClosure())
    $unlock.Add_Click({
        $window.Close()
        if ($OnUnlock) { & $OnUnlock $list }
    }.GetNewClosure())
    $window.Add_Loaded({
        $area = [Windows.SystemParameters]::WorkArea
        $window.Left = [Math]::Max($area.Left, $area.Right - $window.ActualWidth - 16)
        $window.Top = [Math]::Max($area.Top, $area.Bottom - $window.ActualHeight - 16)
        try { [System.Media.SystemSounds]::Asterisk.Play() } catch { }
    }.GetNewClosure())
    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromSeconds([Math]::Max(5, $AutoCloseSeconds))
    $timer.Add_Tick({ $timer.Stop(); $window.Close() }.GetNewClosure())
    $timer.Start()
    $window.Add_Closed({ $timer.Stop() }.GetNewClosure())
    return $window
}

function Start-ADLockoutMonitorAgentTask {
    [CmdletBinding()]
    param([string]$TaskName = 'ADLockoutMonitor-Agent', [string]$TaskPath = '\EssilorLuxotticaTools\', [switch]$Restart)
    if ($Restart) {
        $task = Get-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -ErrorAction Stop
        if ($task.State.ToString() -eq 'Running') {
            Stop-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -ErrorAction Stop
            $stopTimer = [System.Diagnostics.Stopwatch]::StartNew()
            do {
                $task = Get-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -ErrorAction Stop
                if ($task.State.ToString() -ne 'Running') { break }
                if ($stopTimer.Elapsed.TotalSeconds -ge 10) { throw 'The Agent task is still stopping. Wait before requesting another start.' }
                Start-Sleep -Milliseconds 200
            } while ($true)
        }
        if ($task.State.ToString() -ne 'Ready') { throw "The Agent task is not ready to start: $($task.State)." }
    }
    try { Start-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -ErrorAction Stop }
    catch {
        # The task only exists on computers where it was registered. Anywhere else, register the per-user logon task for the
        # current Windows user (no elevation needed) and start it; if that is not allowed, run the Agent hidden for this session.
        $missing = ($_.Exception.HResult -eq -2147024894 -or $_.Exception.Message -match '(?i)cannot find the (file|path)|No MSFT_ScheduledTask|not found|0x80070002')
        if (-not $missing) { throw }
        $registered = $false
        try { Register-ADLockoutMonitorAgentTask -TaskName $TaskName -TaskPath $TaskPath; $registered = $true; Write-ADLockoutSupportLog -Level Info -Message "Agent task registered for the current user: $TaskPath$TaskName" }
        catch { Write-ADLockoutSupportLog -Level Warning -Message "Agent task registration failed, starting the Agent directly: $($_.Exception.Message)" }
        if ($registered) { Start-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -ErrorAction Stop; Write-ADLockoutSupportLog -Level Info -Message 'Agent task started.' }
        else { Start-ADLockoutMonitorAgentProcess }
    }
}

function Write-ADLockoutSupportLog {
    # Appends to the shared Support Tools log so Coletar-Logs picks it up. Never throws.
    [CmdletBinding()]
    param([ValidateSet('Info', 'Warning', 'Error')][string]$Level = 'Info', [Parameter(Mandatory)][string]$Message)
    try {
        $directory = Join-Path $env:LOCALAPPDATA 'EssilorLuxotticaSupportTools\Logs'
        if (-not (Test-Path -LiteralPath $directory)) { [void](New-Item -ItemType Directory -Path $directory -Force) }
        $line = '{0} [{1}] AD Lockout Monitor: {2}' -f (Get-Date -Format o), $Level.ToUpperInvariant(), ($Message -replace '\s+', ' ')
        [System.IO.File]::AppendAllText((Join-Path $directory 'SupportTools.log'), $line + [Environment]::NewLine, (New-Object System.Text.UTF8Encoding($false)))
    } catch { }
}

function Register-ADLockoutMonitorAgentTask {
    # Per-user, interactive, limited logon task that runs the Agent from this installation. Read-only agent; no credentials stored.
    [CmdletBinding()]
    param([string]$TaskName = 'ADLockoutMonitor-Agent', [string]$TaskPath = '\EssilorLuxotticaTools\')
    $agentPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'ADLockoutMonitor_Agent.ps1'
    if (-not (Test-Path -LiteralPath $agentPath -PathType Leaf)) { throw "Agent script not found: $agentPath" }
    $powershellPath = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $user = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    $action = New-ScheduledTaskAction -Execute $powershellPath -Argument ('-NoProfile -WindowStyle Hidden -File "{0}" -AgentExecutionContext ScheduledTask' -f $agentPath)
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
    $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit (New-TimeSpan -Days 3650) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable
    [void](Register-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Description 'EssilorLuxottica Support Tools AD Lockout Monitor background agent (read-only).' -Force -ErrorAction Stop)
}

function Start-ADLockoutMonitorAgentProcess {
    # Fallback when a scheduled task cannot be registered: run the read-only Agent hidden for the current session.
    # With -Credential (computer outside the domain, for example Full Entra ID on the VPN) the Agent starts with
    # network-only credentials, like "runas /netonly": the domain account is used only to reach Active Directory, is
    # never written to disk, and the Agent stays read-only.
    [CmdletBinding()]
    param([pscredential]$Credential, [string]$Domain)
    $agentPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'ADLockoutMonitor_Agent.ps1'
    if (-not (Test-Path -LiteralPath $agentPath -PathType Leaf)) { throw "Agent script not found: $agentPath" }
    $powershellPath = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if ($Credential) {
        Import-Module (Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'Core\SupportTools.NetOnly.psm1') -Force -ErrorAction Stop
        $started = Start-SupportToolsNetOnlyProcess -Credential $Credential -Domain $Domain -FilePath $powershellPath `
            -Arguments ('-NoProfile -WindowStyle Hidden -File "{0}" -AgentExecutionContext Manual' -f $agentPath) -WorkingDirectory (Split-Path -Parent $agentPath)
        Start-Sleep -Seconds 4
        $alive = [bool](Get-Process -Id $started.ProcessId -ErrorAction SilentlyContinue)
        if (-not $alive) {
            Write-ADLockoutSupportLog -Level Warning -Message "The network-only Agent ended right after starting (form $($started.Form)). It exits at once when another Agent of this user is already running."
            return
        }
        Write-ADLockoutSupportLog -Level Info -Message "Agent started with network-only credentials (process $($started.ProcessId), form $($started.Form))."
        return
    }
    $errorFile = Join-Path $env:LOCALAPPDATA 'EssilorLuxotticaSupportTools\Logs\agent-start.err.txt'
    if (-not (Test-Path -LiteralPath (Split-Path -Parent $errorFile))) { [void](New-Item -ItemType Directory -Path (Split-Path -Parent $errorFile) -Force) }
    $process = Start-Process -FilePath $powershellPath -ArgumentList ('-NoProfile -WindowStyle Hidden -File "{0}" -AgentExecutionContext Manual' -f $agentPath) -WindowStyle Hidden -RedirectStandardError $errorFile -PassThru
    $null = $process.Handle   # cache the handle, otherwise ExitCode can read empty for a redirected process
    Start-Sleep -Seconds 4
    $process.WaitForExit(0) | Out-Null
    $startError = if (Test-Path -LiteralPath $errorFile) { [string](Get-Content -LiteralPath $errorFile -Raw -ErrorAction SilentlyContinue) } else { '' }
    if ($process.HasExited -and ($process.ExitCode -eq 2 -or $startError -match 'already running')) {
        # Exit code 2 = another Agent of this user already owns the per-user mutex: monitoring is running.
        Write-ADLockoutSupportLog -Level Info -Message 'The Agent is already running for this user.'
        return
    }
    if ($process.HasExited) {
        $detail = if (Test-Path -LiteralPath $errorFile) { [string](Get-Content -LiteralPath $errorFile -Raw -ErrorAction SilentlyContinue) } else { '' }
        Write-ADLockoutSupportLog -Level Error -Message "The Agent exited right after starting (exit code $($process.ExitCode)): $detail"
        throw "The Agent stopped right after starting (exit code $($process.ExitCode)). $detail Run Coletar-Logs.cmd and send the ZIP to support."
    }
    Write-ADLockoutSupportLog -Level Info -Message "Agent started directly (process $($process.Id)); no scheduled task could be registered."
}

function Test-ADLockoutComputerInDomain {
    [CmdletBinding()]
    param()
    try { return [bool](Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop).PartOfDomain } catch { return $true }
}

function Stop-ADLockoutMonitorAgentProcess {
    # Stops this user's Agent process(es) so a network-only Agent can take over the per-user mutex.
    [CmdletBinding()]
    param()
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    foreach ($candidate in @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -match 'ADLockoutMonitor_Agent' })) {
        try {
            $owner = Invoke-CimMethod -InputObject $candidate -MethodName GetOwner -ErrorAction Stop
            if ($owner -and ('{0}\{1}' -f $owner.Domain, $owner.User) -ieq $me) { Stop-Process -Id $candidate.ProcessId -Force -ErrorAction Stop }
        } catch { }
    }
    Start-Sleep -Milliseconds 800
}

function Start-ADLockoutMonitorAgentIfNeeded {
    # Used by the dashboard on every start so the Agent runs on any computer without anyone pressing a button.
    # A fresh heartbeat means nothing to do. Otherwise the existing scheduled task is started when there is one;
    # when there is none (or it cannot be started) the read-only Agent is started hidden for this session. The
    # per-user mutex makes a second start harmless. Registering a logon task stays an explicit action in the Console.
    [CmdletBinding()]
    param([string]$RuntimeRoot = (Join-Path $env:LOCALAPPDATA 'EssilorLuxotticaSupportTools\ADLockoutMonitor'), [int]$FreshSeconds = 180, [pscredential]$NetworkCredential, [string]$Domain)
    # A computer outside the domain (Full Entra ID on the VPN) has no domain identity: the Agent needs the signed-in
    # environment account as a network-only credential (nothing is stored). Computers in the domain keep their own identity.
    $useNetworkCredential = [bool]($NetworkCredential -and -not (Test-ADLockoutComputerInDomain))
    try {
        $healthPath = Join-Path $RuntimeRoot 'agent-health.json'
        if (Test-Path -LiteralPath $healthPath) {
            $health = Get-Content -LiteralPath $healthPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($health.PSObject.Properties['LastHeartbeatUtc'] -and $health.LastHeartbeatUtc) {
                $age = ([datetime]::UtcNow - ([datetime]$health.LastHeartbeatUtc).ToUniversalTime()).TotalSeconds
                if ($age -lt $FreshSeconds) {
                    # Running, but unable to reach the directory with this computer's own identity: hand over to a network-only Agent.
                    $message = if ($health.PSObject.Properties['Message']) { [string]$health.Message } else { '' }
                    $cannotReach = ($health.Status -in 'Degraded', 'Critical') -and ($message -match '(?i)Unable to (contact|discover)|server is not operational|access is denied|not authenticated|logon failure|unknown user name')
                    if (-not ($useNetworkCredential -and $cannotReach)) { return 'Running' }
                    Write-ADLockoutSupportLog -Level Info -Message 'The Agent cannot reach the directory with this computer identity; restarting it with network-only credentials.'
                    Stop-ADLockoutMonitorAgentProcess
                }
            }
        }
    } catch { }
    if ($useNetworkCredential) {
        try { Start-ADLockoutMonitorAgentProcess -Credential $NetworkCredential -Domain $Domain; return 'StartedNetOnly' }
        catch { Write-ADLockoutSupportLog -Level Warning -Message "Network-only start failed, trying the normal start: $($_.Exception.Message)" }
    }
    try {
        Start-ScheduledTask -TaskName 'ADLockoutMonitor-Agent' -TaskPath '\EssilorLuxotticaTools\' -ErrorAction Stop
        Write-ADLockoutSupportLog -Level Info -Message 'Dashboard started the existing Agent scheduled task.'
        return 'StartedTask'
    } catch { Write-ADLockoutSupportLog -Level Info -Message "Agent task not started by the dashboard ($($_.Exception.Message)); starting the Agent directly." }
    Start-ADLockoutMonitorAgentProcess
    return 'StartedDirect'
}

function Start-ADLockoutMonitorAgentTaskWithUac {
    [CmdletBinding()]
    param([string]$TaskName = 'ADLockoutMonitor-Agent', [string]$TaskPath = '\EssilorLuxotticaTools\', [switch]$Restart)
    $powershellPath = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (-not (Test-Path -LiteralPath $powershellPath -PathType Leaf)) { throw "Windows PowerShell 5.1 was not found: $powershellPath" }
    $safeTaskName = $TaskName.Replace("'", "''")
    $safeTaskPath = $TaskPath.Replace("'", "''")
    $restartCommand = if ($Restart) {
        @'
$task = Get-ScheduledTask -TaskName '__TASK_NAME__' -TaskPath '__TASK_PATH__' -ErrorAction Stop
if ($task.State.ToString() -eq 'Running') {
    Stop-ScheduledTask -TaskName '__TASK_NAME__' -TaskPath '__TASK_PATH__' -ErrorAction Stop
    $stopTimer = [System.Diagnostics.Stopwatch]::StartNew()
    do {
        $task = Get-ScheduledTask -TaskName '__TASK_NAME__' -TaskPath '__TASK_PATH__' -ErrorAction Stop
        if ($task.State.ToString() -ne 'Running') { break }
        if ($stopTimer.Elapsed.TotalSeconds -ge 10) { throw 'The Agent task is still stopping.' }
        Start-Sleep -Milliseconds 200
    } while ($true)
}
if ($task.State.ToString() -ne 'Ready') { throw "The Agent task is not ready to start: $($task.State)." }
'@
    }
    else { '' }
    $command = @"
`$ErrorActionPreference = 'Stop'
try {
    Import-Module ScheduledTasks -ErrorAction Stop
    $($restartCommand.Replace('__TASK_NAME__', $safeTaskName).Replace('__TASK_PATH__', $safeTaskPath))
    Start-ScheduledTask -TaskName '$safeTaskName' -TaskPath '$safeTaskPath' -ErrorAction Stop
    exit 0
}
catch { [Console]::Error.WriteLine(`$_.Exception.Message); exit 1 }
"@
    $encodedCommand = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    try {
        $process = Start-Process -FilePath $powershellPath -ArgumentList @('-NoProfile', '-NonInteractive', '-WindowStyle', 'Hidden', '-EncodedCommand', $encodedCommand) -Verb RunAs -Wait -PassThru -ErrorAction Stop
    }
    catch { throw "Windows administrator approval was cancelled or could not be started: $($_.Exception.Message)" }
    if ($process.ExitCode -ne 0) { throw "The elevated process could not start the existing Agent task (exit code $($process.ExitCode)). Verify the task registration and account permissions." }
}

function Get-ADLockoutEnabledRuleIdSet {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()]$MonitoringRules)
    $set = @{}
    foreach ($rule in @($MonitoringRules)) {
        if ($rule.PSObject.Properties['Enabled'] -and $rule.Enabled -and $rule.PSObject.Properties['RuleId'] -and $rule.RuleId) { $set[$rule.RuleId] = $true }
    }
    return $set
}

function Test-ADLockoutItemInEnabledRuleScope {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Item, [Parameter(Mandatory)]$EnabledRuleIdSet)
    $matchedRuleIds = if ($Item.PSObject.Properties['MatchedRuleIds']) { @($Item.MatchedRuleIds) } else { @() }
    foreach ($ruleId in $matchedRuleIds) { if ($EnabledRuleIdSet.ContainsKey($ruleId)) { return $true } }
    return $false
}

function Get-ADLockoutOperatorRowFieldValue {
    # Deliberately a simple function (no CmdletBinding): it runs several times per grid row, and advanced-function overhead dominated Console startup.
    param($Item, [string]$PropertyName, $Default = $null)
    $property = $Item.PSObject.Properties[$PropertyName]
    if ($property -and $null -ne $property.Value) { return $property.Value }
    return $Default
}

function Get-ADLockoutOccurrenceSummaryIndex {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()]$HistoryItems, [datetime]$NowUtc = [datetime]::UtcNow)
    $index = @{}
    foreach ($historyItem in @($HistoryItems)) {
        $guidValue = Get-ADLockoutOperatorRowFieldValue -Item $historyItem -PropertyName 'ObjectGuid' -Default $null
        if (-not $guidValue) { continue }
        $key = $guidValue.ToString().ToLowerInvariant()
        if (-not $index.ContainsKey($key)) { $index[$key] = [pscustomobject]@{ TotalOccurrences = 0; OccurrencesToday = 0 } }
        $index[$key].TotalOccurrences++
        $lockoutUtc = Get-ADLockoutOperatorRowFieldValue -Item $historyItem -PropertyName 'LockoutUtc' -Default $null
        if ($lockoutUtc) {
            try { if (([datetime]$lockoutUtc).ToUniversalTime().Date -eq $NowUtc.Date) { $index[$key].OccurrencesToday++ } } catch {}
        }
    }
    return $index
}

function Get-ADLockoutUniqueActiveItems {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()]$Items)
    $groups = [ordered]@{}
    foreach ($item in @($Items)) {
        $guidValue = Get-ADLockoutOperatorRowFieldValue -Item $item -PropertyName 'ObjectGuid' -Default $null
        $key = if ($guidValue) { $guidValue.ToString().ToLowerInvariant() } else { $item }
        if (-not $groups.Contains($key)) { $groups[$key] = @() }
        $groups[$key] = @($groups[$key]) + $item
    }
    $result = @()
    foreach ($key in $groups.Keys) {
        $latest = @($groups[$key] | Sort-Object { try { [datetime](Get-ADLockoutOperatorRowFieldValue -Item $_ -PropertyName 'LockoutUtc' -Default ([datetime]::MinValue)) } catch { [datetime]::MinValue } } -Descending)[0]
        $result += $latest
    }
    return $result
}

function Get-ADLockoutOperatorRow {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Item,
        [Parameter(Mandatory)]$SummaryIndex,
        [Parameter(Mandatory)]$ActiveIds,
        [Parameter(Mandatory)][AllowEmptyCollection()]$MonitoringRules,
        [Parameter(Mandatory)][ValidateSet('Active', 'History')][string]$Mode,
        $LocationCache = @{},
        [datetime]$NowUtc = [datetime]::UtcNow,
        $RecentlyUnlockedOccurrenceIds = @{}
    )
    $objectGuid = Get-ADLockoutOperatorRowFieldValue -Item $Item -PropertyName 'ObjectGuid' -Default ''
    $occurrenceId = Get-ADLockoutOperatorRowFieldValue -Item $Item -PropertyName 'OccurrenceId' -Default ''
    $samAccountName = Get-ADLockoutOperatorRowFieldValue -Item $Item -PropertyName 'SamAccountName' -Default ''
    $distinguishedName = Get-ADLockoutOperatorRowFieldValue -Item $Item -PropertyName 'DistinguishedName' -Default $null
    $name = Get-ADLockoutOperatorRowFieldValue -Item $Item -PropertyName 'Name' -Default $null
    $displayName = if (-not [string]::IsNullOrWhiteSpace($name)) { $name } else { $samAccountName }
    $location = if ($distinguishedName) {
        if (-not $LocationCache.ContainsKey($distinguishedName)) { $LocationCache[$distinguishedName] = Get-ADLockoutScopeDisplayPath -DistinguishedName $distinguishedName }
        $LocationCache[$distinguishedName]
    } else { 'Unknown' }
    $status = if ($occurrenceId -and $RecentlyUnlockedOccurrenceIds.ContainsKey($occurrenceId)) {
        'Unlocked (pending Agent sync)'
    }
    elseif ($Mode -eq 'Active') {
        switch (Get-ADLockoutOperatorRowFieldValue -Item $Item -PropertyName 'ReconciliationState' -Default $null) {
            'Unconfirmed' { 'Locked (unconfirmed)' }
            'ActiveOutsideCurrentScope' { 'Locked (outside scope)' }
            default { 'Locked' }
        }
    }
    else { if ($ActiveIds.ContainsKey($occurrenceId)) { 'Active now' } else { 'Resolved' } }
    $normalizedObjectGuid = if ($objectGuid) { $objectGuid.ToString().ToLowerInvariant() } else { $null }
    $summary = if ($normalizedObjectGuid -and $SummaryIndex.ContainsKey($normalizedObjectGuid)) { $SummaryIndex[$normalizedObjectGuid] } else { [pscustomobject]@{ TotalOccurrences = 0; OccurrencesToday = 0 } }
    $matchedRuleIds = @(Get-ADLockoutOperatorRowFieldValue -Item $Item -PropertyName 'MatchedRuleIds' -Default @())
    $ruleNames = @(foreach ($monitoringRule in @($MonitoringRules)) { if ($matchedRuleIds -contains $monitoringRule.RuleId) { $monitoringRule.Name } })
    $detectedSource = Get-ADLockoutOperatorRowFieldValue -Item $Item -PropertyName 'LastObservedUtc' -Default (Get-ADLockoutOperatorRowFieldValue -Item $Item -PropertyName 'ObservedUtc' -Default $null)
    $lockoutUtcValue = Get-ADLockoutOperatorRowFieldValue -Item $Item -PropertyName 'LockoutUtc' -Default $null
    return [pscustomobject]@{
        Name = $displayName
        Username = $samAccountName
        Status = $status
        Tier = Get-ADLockoutOperatorRowFieldValue -Item $Item -PropertyName 'Tier' -Default 'Unknown'
        Location = $location
        LockedAt = Format-ADLockoutOperatorTimestamp -Value $lockoutUtcValue
        LockedFor = Format-ADLockoutOperatorDuration -Value $lockoutUtcValue -NowUtc $NowUtc
        DetectedAt = Format-ADLockoutOperatorTimestamp -Value $detectedSource
        Recurring = if ($summary.TotalOccurrences -gt 1) { "Yes ($($summary.TotalOccurrences)x)" } else { 'No' }
        OccurrencesToday = $summary.OccurrencesToday
        MonitoringScope = if ($ruleNames.Count -gt 0) { $ruleNames -join '; ' } else { '(unmatched rule)' }
        RawItem = $Item
    }
}

function Get-ADLockoutConsoleDocument {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [scriptblock]$Validator, [switch]$ReadOnly)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try {
        if ($ReadOnly) { return Read-OnlyJsonDocument -Path $Path -Validator $Validator }
        return (Read-RecoverableJsonDocument -Path $Path -Validator $Validator).Document
    }
    catch { return [pscustomobject]@{ ReadError = $_.Exception.Message } }
}

function Initialize-ADLockoutConsoleConfiguration {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RuntimeRoot, [Parameter(Mandatory)][string]$DefaultConfigPath)
    $configPath = Join-Path $RuntimeRoot 'config.json'
    $defaultConfig = Get-Content -LiteralPath $DefaultConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json -ErrorAction Stop
    if (-not (Test-Path -LiteralPath $configPath)) {
        Write-AtomicJsonDocument -Path $configPath -InputObject $defaultConfig
    }
    $configuration = (Read-RecoverableJsonDocument -Path $configPath -Validator { param($document) (Test-ADLockoutMonitorConfiguration -Configuration $document).IsValid }).Document
    if ($null -eq $configuration.PSObject.Properties['BrowseRootIds'] -and $null -ne $defaultConfig.PSObject.Properties['BrowseRootIds']) {
        $configuration | Add-Member -NotePropertyName BrowseRootIds -NotePropertyValue @($defaultConfig.BrowseRootIds) -Force
        Write-AtomicJsonDocument -Path $configPath -InputObject $configuration
    }
    return $configuration
}

function Save-ADLockoutConsoleConfiguration {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RuntimeRoot, [Parameter(Mandatory)]$Configuration)
    $stagedConfiguration = $Configuration | ConvertTo-Json -Depth 20 | ConvertFrom-Json -ErrorAction Stop
    $validation = Test-ADLockoutMonitorConfiguration -Configuration $stagedConfiguration
    if (-not $validation.IsValid) { throw ('Configuration was not saved: ' + ($validation.Errors -join ' ')) }
    $stagedConfiguration.ConfigurationRevision = [int]$stagedConfiguration.ConfigurationRevision + 1
    Write-AtomicJsonDocument -Path (Join-Path $RuntimeRoot 'config.json') -InputObject $stagedConfiguration
    return $stagedConfiguration
}

function Get-ADLockoutConsoleRuleById {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Configuration, [Parameter(Mandatory)][string]$RuleId)
    return @($Configuration.MonitoringRules | Where-Object { $_.RuleId -eq $RuleId } | Select-Object -First 1)[0]
}

function Remove-ADLockoutConsoleRuleConfiguration {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RuntimeRoot, [Parameter(Mandatory)]$Configuration, [Parameter(Mandatory)][string]$RuleId)
    $existingRule = Get-ADLockoutConsoleRuleById -Configuration $Configuration -RuleId $RuleId
    if ($null -eq $existingRule) { throw 'The selected monitoring rule no longer exists in the current configuration.' }
    $stagedConfiguration = $Configuration | ConvertTo-Json -Depth 20 | ConvertFrom-Json -ErrorAction Stop
    $stagedConfiguration.MonitoringRules = @($stagedConfiguration.MonitoringRules | Where-Object { $_.RuleId -ne $RuleId })
    return Save-ADLockoutConsoleConfiguration -RuntimeRoot $RuntimeRoot -Configuration $stagedConfiguration
}

function Get-ADLockoutConsoleHealthDisplay {
    [CmdletBinding()]
    param($Health, [int]$PollingIntervalSeconds = 60, [datetime]$NowUtc = [datetime]::UtcNow)
    if ($null -eq $Health) { return [pscustomobject]@{ Status='Not started'; IsStale=$true; Message='No heartbeat exists. Monitoring is not currently demonstrated as running.' } }
    if ($Health.PSObject.Properties['ReadError']) { return [pscustomobject]@{ Status='Degraded'; IsStale=$true; Message=$Health.ReadError } }
    try { $heartbeat = ([datetime]$Health.LastHeartbeatUtc).ToUniversalTime() } catch { return [pscustomobject]@{ Status='Degraded'; IsStale=$true; Message='Agent heartbeat is invalid.' } }
    $now = $NowUtc.ToUniversalTime()
    if ($Health.PSObject.Properties['CycleInProgress']) {
        $cycle = $Health.CycleInProgress
        $started = [datetimeoffset]::MinValue
        if ($null -eq $cycle -or -not $cycle.PSObject.Properties['StartedUtc'] -or -not $cycle.PSObject.Properties['Stage'] -or
            [string]::IsNullOrWhiteSpace($cycle.Stage) -or -not [datetimeoffset]::TryParse([string]$cycle.StartedUtc, [ref]$started) -or
            $started.UtcDateTime -lt $heartbeat -or $started.UtcDateTime -gt $now) {
            return [pscustomobject]@{ Status='Degraded'; IsStale=$true; Message='Agent cycle progress is invalid. The current monitoring state is unconfirmed.' }
        }
        $cycleLimitSeconds = 240
        if (($now - $started.UtcDateTime).TotalSeconds -ge $cycleLimitSeconds) {
            return [pscustomobject]@{ Status='Stale'; IsStale=$true; Message="Agent cycle did not finish within $cycleLimitSeconds seconds. Last stage: $($cycle.Stage). Absence of lockouts is not evidence of no lockouts." }
        }
        $progressMessage = "Verification in progress: $($cycle.Stage). The lockout list is from the last completed update."
        if ($Health.Status -in @('Healthy', 'Degraded', 'Critical')) {
            return [pscustomobject]@{ Status=$Health.Status; IsStale=$false; Message="Last completed check: $($Health.Status). $($Health.Message) $progressMessage" }
        }
        return [pscustomobject]@{ Status='Checking'; IsStale=$false; Message=$progressMessage }
    }
    $threshold = [math]::Max(150, ($PollingIntervalSeconds * 2) + 30)
    if (($now - $heartbeat).TotalSeconds -gt $threshold) { return [pscustomobject]@{ Status='Stale'; IsStale=$true; Message="Agent heartbeat is older than $threshold seconds. Absence of lockouts is not evidence of no lockouts." } }
    return [pscustomobject]@{ Status=$Health.Status; IsStale=$false; Message=$Health.Message }
}

Export-ModuleMember -Function Test-ADLockoutAgentRunsOutsideTask, Start-ADLockoutMonitorAgentIfNeeded, Start-ADLockoutMonitorAgentProcess, Test-ADLockoutComputerInDomain, Stop-ADLockoutMonitorAgentProcess, Write-ADLockoutSupportLog, New-ADLockoutLockPopup, Enable-ADLockoutBackgroundTaskStatus, Request-ADLockoutTaskStatusRefresh, Get-ADLockoutCachedTaskStatus, Write-ADLockoutUnlockAuditEntry, Format-ADLockoutOperatorTimestamp, Format-ADLockoutOperatorDuration, Get-ADLockoutAgentTaskStatus, Start-ADLockoutMonitorAgentTask, Start-ADLockoutMonitorAgentTaskWithUac, Get-ADLockoutEnabledRuleIdSet, Test-ADLockoutItemInEnabledRuleScope, Get-ADLockoutOccurrenceSummaryIndex, Get-ADLockoutUniqueActiveItems, Get-ADLockoutOperatorRow, Get-ADLockoutConsoleDocument, Initialize-ADLockoutConsoleConfiguration, Save-ADLockoutConsoleConfiguration, Get-ADLockoutConsoleRuleById, Remove-ADLockoutConsoleRuleConfiguration, Get-ADLockoutConsoleHealthDisplay
