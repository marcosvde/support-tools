[CmdletBinding()]
param(
    [ValidateRange(1, 2147483647)][int]$MaxIterations = 0,
    [string]$RuntimeRoot = (Join-Path $env:LOCALAPPDATA 'EssilorLuxotticaSupportTools\ADLockoutMonitor'),
    [ValidateSet('ScheduledTask', 'Manual', 'Test')][string]$AgentExecutionContext = 'Manual'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:AgentVersion = '1.0.2'
$script:LastObservedPdc = $null
# The PDC and the OU scopes change rarely, and every query to a remote PDC costs seconds. Both are
# re-validated every 10 minutes (and immediately after any failure) instead of every cycle.
$script:PdcDiscoveredUtc = $null
$script:ResolvedScopeCache = @{}
$script:LastLifecycleFailureKey = $null
$script:MonitoringCycleNumber = 0
$script:CycleProgress = $null
$script:CycleClock = $null
$script:CycleStageOffsetMs = 0
$script:CycleStageTimings = $null

function Write-AgentLifecycleLog {
    param(
        [Parameter(Mandatory)][string]$Event,
        [Parameter(Mandatory)][string]$Message,
        $Data = $null
    )
    try {
        $logDirectory = Join-Path $RuntimeRoot 'logs'
        if (-not (Test-Path -LiteralPath $logDirectory)) { [void](New-Item -ItemType Directory -Path $logDirectory -Force) }
        $logPath = Join-Path $logDirectory 'agent-lifecycle.log'
        if ((Test-Path -LiteralPath $logPath) -and (Get-Item -LiteralPath $logPath).Length -ge 524288) {
            $oldestArchive = "$logPath.3"
            if (Test-Path -LiteralPath $oldestArchive) { Remove-Item -LiteralPath $oldestArchive -Force }
            for ($archiveIndex = 2; $archiveIndex -ge 1; $archiveIndex--) {
                $archivePath = "$logPath.$archiveIndex"
                if (Test-Path -LiteralPath $archivePath) { Move-Item -LiteralPath $archivePath -Destination "$logPath.$($archiveIndex + 1)" -Force }
            }
            Move-Item -LiteralPath $logPath -Destination "$logPath.1" -Force
        }
        $entry = [ordered]@{
            TimestampUtc = [datetime]::UtcNow.ToString('o')
            Event = $Event
            ProcessId = $PID
            AgentVersion = $script:AgentVersion
            ExecutionContext = $AgentExecutionContext
            Message = $Message
            Data = $Data
        }
        [System.IO.File]::AppendAllText($logPath, (($entry | ConvertTo-Json -Depth 8 -Compress) + [Environment]::NewLine), (New-Object System.Text.UTF8Encoding($false)))
    }
    catch {
        try { [console]::Error.WriteLine("AD Lockout Monitor lifecycle logging failed: $($_.Exception.Message)") } catch { }
    }
}

function Get-AgentExecutionContextData {
    $data = [ordered]@{ HostName=$Host.Name; ParentProcessId=$null; ParentProcessName=$null; InvocationLine=$MyInvocation.Line }
    try {
        $currentProcess = Get-CimInstance Win32_Process -Filter "ProcessId=$PID"
        if ($currentProcess) {
            $data.ParentProcessId = $currentProcess.ParentProcessId
            $parentProcess = Get-CimInstance Win32_Process -Filter ("ProcessId={0}" -f $currentProcess.ParentProcessId)
            if ($parentProcess) { $data.ParentProcessName = $parentProcess.Name }
        }
    }
    catch { $data.ProcessContextLookupError = $_.Exception.Message }
    return [pscustomobject]$data
}

Write-AgentLifecycleLog -Event 'AgentBootstrap' -Message 'Agent process initialization started.' -Data (Get-AgentExecutionContextData)
$moduleRoot = Join-Path $PSScriptRoot 'Modules'
try {
    Import-Module (Join-Path $moduleRoot 'ADLockoutMonitor.Core.psm1') -Force
    Import-Module (Join-Path $moduleRoot 'ADLockoutMonitor.Persistence.psm1') -Force
    Import-Module (Join-Path $moduleRoot 'ADLockoutMonitor.Ad.psm1') -Force
    Import-Module (Join-Path $moduleRoot 'ADLockoutMonitor.Notifications.psm1') -Force
}
catch {
    Write-AgentLifecycleLog -Event 'FatalInitializationFailure' -Message $_.Exception.Message
    throw
}

function Set-AgentCycleStage {
    param([Parameter(Mandatory)][string]$Stage)

    if ($null -eq $script:CycleProgress) {
        $script:CycleProgress = [pscustomobject]@{ StartedUtc = [datetime]::UtcNow.ToString('o'); Stage = $Stage }
        $script:CycleClock = [Diagnostics.Stopwatch]::StartNew()
        $script:CycleStageOffsetMs = 0
        $script:CycleStageTimings = [ordered]@{}
    }
    else {
        $elapsedMs = $script:CycleClock.ElapsedMilliseconds
        $script:CycleStageTimings[$script:CycleProgress.Stage] = $elapsedMs - $script:CycleStageOffsetMs
        $script:CycleStageOffsetMs = $elapsedMs
        $script:CycleProgress.Stage = $Stage
    }

    try {
        $healthPath = Join-Path $RuntimeRoot 'agent-health.json'
        $health = Read-OnlyJsonDocument -Path $healthPath
        $health | Add-Member -NotePropertyName CycleInProgress -NotePropertyValue $script:CycleProgress -Force
        Write-AtomicJsonDocument -Path $healthPath -InputObject $health
    }
    catch {
        Write-AgentLifecycleLog -Event 'CycleProgressPersistenceFailure' -Message $_.Exception.Message
    }
}

function Write-AgentHealth {
    param(
        [string]$Status,
        [string]$Message,
        [string]$Pdc = $null,
        $DegradedScopes = @(),
        [bool]$CycleSucceeded = $false,
        $ScopeHealth = $null,
        $NotificationProviderHealth = $null
    )
    $healthPath = Join-Path $RuntimeRoot 'agent-health.json'
    $previous = $null
    if (Test-Path -LiteralPath $healthPath) {
        try { $previous = Read-OnlyJsonDocument -Path $healthPath } catch { $previous = $null }
    }
    $lastSuccessfulCycleUtc = $null
    $consecutiveFailures = 0
    $lastKnownPdc = $Pdc
    $previousStatus = $null
    if ($previous) {
        if ($previous.PSObject.Properties['LastSuccessfulCycleUtc']) { $lastSuccessfulCycleUtc = $previous.LastSuccessfulCycleUtc }
        if ($previous.PSObject.Properties['ConsecutiveFailures']) { $consecutiveFailures = [int]$previous.ConsecutiveFailures }
        if ($previous.PSObject.Properties['Status']) { $previousStatus = $previous.Status }
        if (-not $lastKnownPdc -and $previous.PSObject.Properties['LastKnownPdc']) { $lastKnownPdc = $previous.LastKnownPdc }
        elseif (-not $lastKnownPdc -and $previous.PSObject.Properties['Pdc']) { $lastKnownPdc = $previous.Pdc }
    }
    if ($CycleSucceeded) { $lastSuccessfulCycleUtc = [datetime]::UtcNow.ToString('o'); $consecutiveFailures = 0 }
    elseif ($Status -in @('Degraded', 'Critical')) { $consecutiveFailures++ }
    $health = [pscustomobject]@{
        SchemaVersion = 1
        Status = $Status
        Message = $Message
        LastHeartbeatUtc = [datetime]::UtcNow.ToString('o')
        Pdc = $Pdc
        LastKnownPdc = $lastKnownPdc
        LastSuccessfulCycleUtc = $lastSuccessfulCycleUtc
        ConsecutiveFailures = $consecutiveFailures
        LastError = if ($Status -in @('Degraded', 'Critical')) { $Message } else { $null }
        DegradedScopes = @($DegradedScopes)
        ScopeHealth = $ScopeHealth
        NotificationProviderHealth = @($NotificationProviderHealth)
        AgentVersion = $script:AgentVersion
        ProcessId = $PID
    }
    $cycleTiming = $null
    if ($null -ne $script:CycleProgress) {
        $elapsedMs = $script:CycleClock.ElapsedMilliseconds
        $script:CycleStageTimings[$script:CycleProgress.Stage] = $elapsedMs - $script:CycleStageOffsetMs
        $cycleTiming = [pscustomobject]@{
            StartedUtc = $script:CycleProgress.StartedUtc
            TotalMilliseconds = $elapsedMs
            StageMilliseconds = $script:CycleStageTimings
        }
        $health | Add-Member -NotePropertyName LastCycleTiming -NotePropertyValue $cycleTiming
    }
    Write-AtomicJsonDocument -Path $healthPath -InputObject $health
    if ($null -ne $cycleTiming) {
        $script:CycleProgress = $null
        Write-AgentLifecycleLog -Event 'CycleTiming' -Message "Monitoring cycle finished with status $Status." -Data $cycleTiming
    }
    $statusColor = switch ($Status) { 'Healthy' { 'Green' } 'Starting' { 'Cyan' } default { 'Yellow' } }
    $pdcLabel = if ($Pdc) { " | PDC: $Pdc" } else { '' }
    Write-Host ('[{0}] {1}{2} | {3}' -f [datetime]::Now.ToString('HH:mm:ss'), $Status, $pdcLabel, $Message) -ForegroundColor $statusColor
    $failureKey = if ($Status -in @('Degraded', 'Critical')) { "$Status|$Message" } else { $null }
    if ($failureKey -and $script:LastLifecycleFailureKey -ne $failureKey) {
        Write-AgentLifecycleLog -Event 'ConsecutiveFailureTransition' -Message $Message -Data ([ordered]@{ PreviousStatus=$previousStatus; ConsecutiveFailures=$consecutiveFailures })
        $script:LastLifecycleFailureKey = $failureKey
    }
    elseif ($CycleSucceeded -and $script:LastLifecycleFailureKey) {
        Write-AgentLifecycleLog -Event 'MonitoringRecovered' -Message 'A successful monitoring cycle cleared the prior degraded state.' -Data ([ordered]@{ PreviousStatus=$previousStatus; ConsecutiveFailures=$consecutiveFailures })
        $script:LastLifecycleFailureKey = $null
    }
}

function Read-AgentDocument {
    param([string]$Name, $DefaultDocument, [scriptblock]$Validator)
    $path = Join-Path $RuntimeRoot $Name
    if (-not (Test-Path -LiteralPath $path)) { return $DefaultDocument }
    return (Read-RecoverableJsonDocument -Path $path -Validator $Validator).Document
}

$script:ReadServerCache = @{}

function Resolve-AgentReadServer {
    # Returns the server to read from: the requested regional server when it answers, else the PDC.
    param([string]$Requested)
    $name = if ([string]::IsNullOrWhiteSpace($Requested)) { '' } else { $Requested.Trim() }
    $cached = $script:ReadServerCache[$name.ToLowerInvariant()]
    if ($cached -and (([datetime]::UtcNow - $cached.AtUtc).TotalMinutes -lt 10)) { return $cached.Server }
    $server = $null
    if ($name) {
        try {
            Import-ADLockoutActiveDirectoryModule
            $null = Get-ADDomain -Server $name -ErrorAction Stop
            $server = $name
        }
        catch { Write-AgentLifecycleLog -Event 'PreferredServerUnavailable' -Message "Read server $name could not be read; falling back to the PDC. $($_.Exception.Message)" }
    }
    if (-not $server) { $server = Get-ADLockoutPdc -PreferredServer $script:LastObservedPdc }
    $script:ReadServerCache[$name.ToLowerInvariant()] = @{ Server = $server; AtUtc = [datetime]::UtcNow }
    return $server
}

function Invoke-ADLockoutMonitorCycle {
    $script:MonitoringCycleNumber++
    $isFirstCycle = ($script:MonitoringCycleNumber -eq 1)
    $configPath = Join-Path $RuntimeRoot 'config.json'
    if (-not (Test-Path -LiteralPath $configPath)) {
        Write-AgentHealth -Status 'Degraded' -Message 'Configuration is missing. Open the Operator Console to create and save Monitoring Rules.'
        return 60
    }
    try { $config = (Read-RecoverableJsonDocument -Path $configPath -Validator { param($document) (Test-ADLockoutMonitorConfiguration -Configuration $document).IsValid }).Document }
    catch { Write-AgentHealth -Status 'Degraded' -Message "Configuration is unreadable; monitoring state was not changed. $($_.Exception.Message)"; return 60 }
    $validation = Test-ADLockoutMonitorConfiguration -Configuration $config
    if (-not $validation.IsValid) { Write-AgentHealth -Status 'Degraded' -Message ('Configuration is invalid: ' + ($validation.Errors -join ' ')); return 60 }

    if ($isFirstCycle) { Write-AgentHealth -Status 'Starting' -Message 'Configuration loaded. Discovering the authoritative PDC and configured OU scopes.' }

    Set-AgentCycleStage -Stage 'Discovering PDC'
    # Each rule reads from its own regional server (rule.ReadServer), else the global
    # PreferredDirectoryServer, else the PDC. The PDC is also the fallback when a server is unreachable.
    $globalServer = if ($config.PSObject.Properties['PreferredDirectoryServer'] -and -not [string]::IsNullOrWhiteSpace([string]$config.PreferredDirectoryServer)) { ([string]$config.PreferredDirectoryServer).Trim() } else { '' }
    $enabledRules = @($config.MonitoringRules | Where-Object { $_.Enabled })
    $scopeServer = @{}
    try {
        $pdc = $null
        foreach ($rule in $enabledRules) {
            $requested = if ($rule.PSObject.Properties['ReadServer'] -and -not [string]::IsNullOrWhiteSpace([string]$rule.ReadServer)) { ([string]$rule.ReadServer).Trim() } else { $globalServer }
            $ruleServerName = Resolve-AgentReadServer -Requested $requested
            if (-not $pdc) { $pdc = $ruleServerName }
            foreach ($scopeId in @($rule.ScopeIds)) { if (-not $scopeServer.ContainsKey("$scopeId")) { $scopeServer["$scopeId"] = $ruleServerName } }
        }
        if (-not $pdc) { $pdc = Resolve-AgentReadServer -Requested $globalServer }
    }
    catch { $script:ReadServerCache = @{}; Write-AgentHealth -Status 'Degraded' -Message $_.Exception.Message; return [int]$config.PollingIntervalSeconds }
    if ($script:LastObservedPdc -ne $pdc) {
        $eventName = if ($null -eq $script:LastObservedPdc) { 'PdcDiscovered' } else { 'PdcChanged' }
        Write-AgentLifecycleLog -Event $eventName -Message "Read server is $pdc." -Data ([ordered]@{ PreviousPdc=$script:LastObservedPdc; Pdc=$pdc })
        $script:LastObservedPdc = $pdc
    }
    $serversInUse = @($scopeServer.Values | Select-Object -Unique)
    $serversLabel = if ($serversInUse.Count -ge 1) { $serversInUse -join ', ' } else { $pdc }

    Set-AgentCycleStage -Stage 'Resolving OU scopes'
    $scopeIds = @($scopeServer.Keys)
    $resolvedScopes = @($scopeIds | ForEach-Object {
        $server = $scopeServer[$_]
        $cacheKey = "$server|$_"
        $cached = $script:ResolvedScopeCache[$cacheKey]
        if ($cached -and (([datetime]::UtcNow - $cached.AtUtc).TotalMinutes -lt 10)) { $cached.Scope }
        else {
            $scope = Resolve-ADLockoutScope -ScopeId $_ -Pdc $server
            if ($scope.Resolved) { $script:ResolvedScopeCache[$cacheKey] = @{ Scope = $scope; AtUtc = [datetime]::UtcNow } }
            $scope
        }
    })
    $degradedScopes = @($resolvedScopes | Where-Object { -not $_.Resolved })
    $scopeHealth = [pscustomobject]@{ ConfiguredScopeCount=@($scopeIds).Count; ResolvedScopeCount=@($resolvedScopes | Where-Object { $_.Resolved }).Count; UnresolvedScopes=@($degradedScopes) }
    $notificationProviderHealth = @($config.NotificationProviders | ForEach-Object {
        $providerState = 'Disabled'
        if ($_.Enabled) {
            if ($_.Type -eq 'DryRun') { $providerState = 'DryRun' }
            else { $providerState = 'Enabled' }
        }
        [pscustomobject]@{ ProviderId=$_.ProviderId; Type=$_.Type; Enabled=[bool]$_.Enabled; State=$providerState }
    })
    if (@($resolvedScopes | Where-Object { $_.Resolved }).Count -eq 0) {
        $script:ReadServerCache = @{}; $script:ResolvedScopeCache = @{}
        Write-AgentHealth -Status 'Degraded' -Message 'No configured OU scope resolved on its read server. Existing incidents were retained.' -Pdc $serversLabel -DegradedScopes $degradedScopes -ScopeHealth $scopeHealth -NotificationProviderHealth $notificationProviderHealth
        return [int]$config.PollingIntervalSeconds
    }

    Set-AgentCycleStage -Stage 'Querying lockouts'
    try {
        $snapshotById = @{}
        $activeSnapshot = @()
        foreach ($group in @($resolvedScopes | Where-Object { $_.Resolved } | Group-Object { $scopeServer["$($_.ScopeId)"] })) {
            foreach ($item in @(Get-PdcActiveLockoutSnapshot -Pdc $group.Name -ResolvedScopes @($group.Group))) {
                if ($snapshotById.ContainsKey($item.OccurrenceId)) { $snapshotById[$item.OccurrenceId].MatchedScopeIds = @($snapshotById[$item.OccurrenceId].MatchedScopeIds + $item.MatchedScopeIds | Select-Object -Unique) }
                else { $snapshotById[$item.OccurrenceId] = $item; $activeSnapshot += $item }
            }
        }
    }
    catch { $script:ReadServerCache = @{}; $script:ResolvedScopeCache = @{}; Write-AgentHealth -Status 'Degraded' -Message "$($_.Exception.Message) Existing incidents were retained." -Pdc $serversLabel -DegradedScopes $degradedScopes -ScopeHealth $scopeHealth -NotificationProviderHealth $notificationProviderHealth; return [int]$config.PollingIntervalSeconds }

    Set-AgentCycleStage -Stage 'Reconciling lockouts'
    $occurrenceDocument = Read-AgentDocument -Name 'occurrences.json' -DefaultDocument ([pscustomobject]@{ SchemaVersion=1; Items=@() }) -Validator { param($document) $null -ne $document.PSObject.Properties['SchemaVersion'] -and $document.SchemaVersion -eq 1 -and $null -ne $document.PSObject.Properties['Items'] }
    $currentStateDocument = Read-AgentDocument -Name 'current-lockouts.json' -DefaultDocument ([pscustomobject]@{ SchemaVersion=1; Items=@() }) -Validator { param($document) $null -ne $document.PSObject.Properties['SchemaVersion'] -and $document.SchemaVersion -eq 1 -and $null -ne $document.PSObject.Properties['Items'] }
    $notificationDocument = Read-AgentDocument -Name 'notifications.json' -DefaultDocument ([pscustomobject]@{ SchemaVersion=1; Items=@() }) -Validator { param($document) $null -ne $document.PSObject.Properties['SchemaVersion'] -and $document.SchemaVersion -eq 1 -and $null -ne $document.PSObject.Properties['Items'] }
    $existingById = @{}
    foreach ($item in @($occurrenceDocument.Items)) { $existingById[$item.OccurrenceId] = $item }
    foreach ($item in $activeSnapshot) {
        $matches = @(Get-MonitoringRuleMatch -MonitoringRules $config.MonitoringRules -ResolvedScopeIds $item.MatchedScopeIds)
        $item.MatchedRuleIds = @($matches | ForEach-Object { $_.RuleId } | Select-Object -Unique)
        if (-not $existingById.ContainsKey($item.OccurrenceId)) {
            $occurrenceDocument.Items = @($occurrenceDocument.Items) + $item
            $existingById[$item.OccurrenceId] = $item
        }
    }
    $activeIds = @{}; foreach ($item in $activeSnapshot) { $activeIds[$item.OccurrenceId] = $true }
    $retainedCurrentItems = @()
    $unconfirmedReconciliationCount = 0
    foreach ($item in @($currentStateDocument.Items)) {
        if ($activeIds.ContainsKey($item.OccurrenceId)) { $retainedCurrentItems += $item; continue }
        $itemServer = $pdc; foreach ($matchedScope in @($item.MatchedScopeIds)) { if ($scopeServer.ContainsKey("$matchedScope")) { $itemServer = $scopeServer["$matchedScope"]; break } }
        $knownAccountState = Get-PdcAccountLockoutState -Pdc $itemServer -ObjectGuid $item.ObjectGuid
        $reconciliation = Get-LockoutStateReconciliationDecision -PresentInCurrentScopeSnapshot $false -KnownAccountState $knownAccountState
        if ($reconciliation -eq 'RetainUnconfirmed') {
            $unconfirmedReconciliationCount++
            $item | Add-Member -NotePropertyName ReconciliationState -NotePropertyValue 'Unconfirmed' -Force
            $item | Add-Member -NotePropertyName ReconciliationMessage -NotePropertyValue 'PDC account-state confirmation failed; lockout was retained.' -Force
            $retainedCurrentItems += $item
        }
        elseif ($reconciliation -eq 'RetainActiveOutsideCurrentScope') {
            $item | Add-Member -NotePropertyName ReconciliationState -NotePropertyValue 'ActiveOutsideCurrentScope' -Force
            $item | Add-Member -NotePropertyName ReconciliationMessage -NotePropertyValue 'PDC confirms account remains locked but it was absent from the current configured scope snapshot.' -Force
            $item | Add-Member -NotePropertyName CurrentDistinguishedName -NotePropertyValue $knownAccountState.DistinguishedName -Force
            $retainedCurrentItems += $item
        }
    }
    $currentStateDocument.Items = @($retainedCurrentItems | Where-Object { -not $activeIds.ContainsKey($_.OccurrenceId) }) + @($activeSnapshot | ForEach-Object { $_ | Add-Member -NotePropertyName LastObservedUtc -NotePropertyValue ([datetime]::UtcNow.ToString('o')) -PassThru })
    Set-AgentCycleStage -Stage 'Processing notifications'
    $enabledProviders = @($config.NotificationProviders | Where-Object { $_.Enabled })
    $newNotifications = @(New-ADLockoutNotificationOutboxItems -Occurrences $activeSnapshot -MonitoringRules $config.MonitoringRules -EnabledProviders $enabledProviders -ExistingItems @($notificationDocument.Items) -OccurrenceHistory @($occurrenceDocument.Items))
    $notificationDocument.Items = @($notificationDocument.Items) + $newNotifications
    $notificationDocument.Items = @(Invoke-ADLockoutNotificationDelivery -Items @($notificationDocument.Items) -EnabledProviders $enabledProviders)
    Set-AgentCycleStage -Stage 'Saving monitoring results'
    Write-AtomicJsonDocument -Path (Join-Path $RuntimeRoot 'occurrences.json') -InputObject $occurrenceDocument
    Write-AtomicJsonDocument -Path (Join-Path $RuntimeRoot 'current-lockouts.json') -InputObject $currentStateDocument
    Write-AtomicJsonDocument -Path (Join-Path $RuntimeRoot 'notifications.json') -InputObject $notificationDocument
    if ($unconfirmedReconciliationCount -gt 0) {
        $message = "PDC monitoring completed, but $unconfirmedReconciliationCount known active lockout occurrence(s) could not be confirmed directly on the PDC and were retained as unconfirmed."
        $healthStatus = 'Degraded'
    }
    elseif ($degradedScopes.Count -gt 0) {
        $message = 'PDC monitoring completed with unresolved OU scopes; existing incidents were reconciled only from PDC evidence.'
        $healthStatus = 'Degraded'
    }
    else {
        $message = 'PDC monitoring completed successfully.'
        $healthStatus = 'Healthy'
    }
    Write-AgentHealth -Status $healthStatus -Message $message -Pdc $serversLabel -DegradedScopes $degradedScopes -CycleSucceeded $true -ScopeHealth $scopeHealth -NotificationProviderHealth $notificationProviderHealth
    return [int]$config.PollingIntervalSeconds
}

$sid = [security.principal.windowsidentity]::GetCurrent().User.Value -replace '[^A-Za-z0-9_-]', '_'
$mutex = New-Object threading.mutex($false, "Global\EssilorLuxotticaSupportTools.ADLockoutMonitor.$sid")
if (-not $mutex.WaitOne(0, $false)) {
    Write-AgentLifecycleLog -Event 'DuplicateInstanceRejected' -Message 'Another Agent instance already owns the per-user mutex.'
    [console]::Error.WriteLine('Another AD Lockout Monitor Agent instance is already running for this user.')
    $mutex.Dispose()
    exit 2
}
$normalExit = $false
try {
    Write-AgentLifecycleLog -Event 'AgentStarted' -Message 'Agent acquired the per-user mutex and entered its monitoring loop.' -Data ([ordered]@{ MaxIterations=$MaxIterations })
    $iteration = 0
    while ($MaxIterations -eq 0 -or $iteration -lt $MaxIterations) {
        $iteration++
        $script:CycleProgress = $null
        try { $interval = Invoke-ADLockoutMonitorCycle }
        catch {
            Write-AgentLifecycleLog -Event 'UnhandledCycleException' -Message $_.Exception.Message
            try { Write-AgentHealth -Status 'Degraded' -Message "Unexpected Agent failure: $($_.Exception.Message)" } catch { Write-AgentLifecycleLog -Event 'HealthPersistenceFailure' -Message $_.Exception.Message }
            $interval = 60
        }
        if ($MaxIterations -eq 0 -or $iteration -lt $MaxIterations) { Start-Sleep -Seconds $interval }
    }
    $normalExit = $true
    Write-AgentLifecycleLog -Event 'AgentExitedNormally' -Message 'Agent completed its configured bounded iteration count.' -Data ([ordered]@{ CompletedIterations=$iteration })
}
catch {
    Write-AgentLifecycleLog -Event 'FatalAgentException' -Message $_.Exception.Message
    throw
}
finally {
    Write-AgentLifecycleLog -Event 'AgentFinally' -Message 'Agent entered final mutex cleanup.' -Data ([ordered]@{ CompletedNormally=$normalExit })
    $mutex.ReleaseMutex() | Out-Null
    $mutex.Dispose()
}
