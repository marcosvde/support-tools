Set-StrictMode -Version 2.0

function Get-SupportToolsDiagnosticReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Root,

        [Parameter(Mandatory)]
        [object[]]$Tools
    )

    $results = New-Object System.Collections.Generic.List[object]

    $psVersion = $PSVersionTable.PSVersion
    $psStatus = if ($psVersion.Major -eq 5) { 'Pass' } else { 'Warning' }
    $results.Add([pscustomobject]@{
        Name = 'Windows PowerShell'
        Status = $psStatus
        Details = $psVersion.ToString()
    })

    foreach ($moduleName in @('ActiveDirectory', 'Microsoft.Graph.Authentication', 'Microsoft.Graph.Identity.DirectoryManagement')) {
        $installed = [bool](Get-Module -ListAvailable -Name $moduleName)
        $results.Add([pscustomobject]@{
            Name = "Module: $moduleName"
            Status = if ($installed) { 'Pass' } else { 'Warning' }
            Details = if ($installed) { 'Available' } else { 'Not installed on this computer' }
        })
    }

    foreach ($tool in $Tools) {
        $path = [System.IO.Path]::GetFullPath((Join-Path $Root $tool.Path))
        $exists = Test-Path -LiteralPath $path -PathType Leaf
        $results.Add([pscustomobject]@{
            Name = "Tool: $($tool.Label)"
            Status = if ($exists) { 'Pass' } else { 'Fail' }
            Details = if ($exists) { 'Script found' } else { "Missing: $path" }
        })
    }

    $taskName = 'ADLockoutMonitor-Agent'
    $taskPaths = @('\EssilorLuxotticaTools\', '\RiversideTools\')
    $task = $null
    $taskPath = $null
    foreach ($candidatePath in $taskPaths) {
        try {
            $task = Get-ScheduledTask -TaskName $taskName -TaskPath $candidatePath -ErrorAction Stop
            $taskPath = $candidatePath
            break
        }
        catch {
        }
    }

    if ($null -ne $task) {
        try {
            $taskState = [string]$task.State
        }
        catch {
            $taskState = 'Unknown'
        }
        $results.Add([pscustomobject]@{
            Name = 'AD Lockout Monitor Agent'
            Status = if ($taskState -in @('Running', 'Ready')) { 'Pass' } else { 'Warning' }
            Details = "Scheduled task found at $taskPath; state: $taskState"
        })
    }
    else {
        $results.Add([pscustomobject]@{
            Name = 'AD Lockout Monitor Agent'
            Status = 'Warning'
            Details = 'Scheduled task not available or not accessible in this session'
        })
    }

    $healthCandidates = @(
        (Join-Path $env:LOCALAPPDATA 'EssilorLuxotticaSupportTools\ADLockoutMonitor\agent-health.json'),
        (Join-Path $env:LOCALAPPDATA 'RiversideTools\ADLockoutMonitor\agent-health.json')
    )
    $healthPath = $healthCandidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
    if (-not $healthPath) {
        $results.Add([pscustomobject]@{
            Name = 'AD Lockout Monitor Health'
            Status = 'Warning'
            Details = 'No agent-health.json heartbeat document was found'
        })
    }
    else {
        try {
            $health = Get-Content -LiteralPath $healthPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            $heartbeat = ([datetime]$health.LastHeartbeatUtc).ToUniversalTime()
            $runtimeRoot = Split-Path -Parent $healthPath
            $pollingIntervalSeconds = 60
            $configPath = Join-Path $runtimeRoot 'config.json'
            if (Test-Path -LiteralPath $configPath -PathType Leaf) {
                $configuration = Get-Content -LiteralPath $configPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
                $configuredInterval = 0
                if ([int]::TryParse([string]$configuration.PollingIntervalSeconds, [ref]$configuredInterval) -and $configuredInterval -ge 30 -and $configuredInterval -le 3600) {
                    $pollingIntervalSeconds = $configuredInterval
                }
            }
            $staleThresholdSeconds = [math]::Max(150, ($pollingIntervalSeconds * 2) + 30)
            $ageSeconds = ([datetime]::UtcNow - $heartbeat).TotalSeconds
            $healthStatus = if ($ageSeconds -gt $staleThresholdSeconds) { 'Warning' } elseif ($health.Status -eq 'Healthy') { 'Pass' } else { 'Warning' }
            $results.Add([pscustomobject]@{
                Name = 'AD Lockout Monitor Health'
                Status = $healthStatus
                Details = "Status: $($health.Status); heartbeat age: $([math]::Round($ageSeconds)) seconds; stale threshold: $staleThresholdSeconds seconds"
            })
        }
        catch {
            $results.Add([pscustomobject]@{
                Name = 'AD Lockout Monitor Health'
                Status = 'Warning'
                Details = "Health document is unreadable or has an invalid heartbeat: $healthPath"
            })
        }
    }

    return $results.ToArray()
}

Export-ModuleMember -Function Get-SupportToolsDiagnosticReport
