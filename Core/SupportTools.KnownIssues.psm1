Set-StrictMode -Version 2.0
# Known-issue catalog (Core\KnownIssues.txt) and log analysis. Errors found in the logs are matched against the
# catalog and explained; errors that match nothing are reported as UNKNOWN so they can be added to the catalog.

function Get-SupportToolsKnownIssueCatalog {
    [CmdletBinding()]
    param([string]$Path = (Join-Path $PSScriptRoot 'KnownIssues.txt'))
    if (-not (Test-Path -LiteralPath $Path)) { return [pscustomobject]@{ RuntimeIssues = @(); CodeRules = @() } }
    $catalog = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($property in 'RuntimeIssues', 'CodeRules') {
        if (-not $catalog.PSObject.Properties[$property]) { $catalog | Add-Member -NotePropertyName $property -NotePropertyValue @() }
    }
    return $catalog
}

function Find-SupportToolsKnownIssue {
    # Returns the first catalog entry whose pattern matches the text, or $null.
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text, [object]$Catalog = (Get-SupportToolsKnownIssueCatalog))
    foreach ($issue in @($Catalog.RuntimeIssues)) {
        try { if ($Text -match $issue.Pattern) { return $issue } } catch { }
    }
    return $null
}

function Get-SupportToolsLogAnalysis {
    # Reads the shared log (ERROR and WARNING lines) and the startup error files of the last N days.
    [CmdletBinding()]
    param(
        [string]$DataRoot = (Join-Path $env:LOCALAPPDATA 'EssilorLuxotticaSupportTools'),
        [int]$Days = 7,
        [object]$Catalog = (Get-SupportToolsKnownIssueCatalog)
    )
    $since = (Get-Date).AddDays(-$Days)
    $entries = New-Object System.Collections.Generic.List[object]
    foreach ($logName in 'SupportTools.log', 'SupportTools.log.1') {
        foreach ($folder in @('Logs', 'logs' | Where-Object { $_ -ceq 'Logs' -or -not (Test-Path -LiteralPath (Join-Path $DataRoot 'Logs')) })) {
            $path = Join-Path (Join-Path $DataRoot $folder) $logName
            if (-not (Test-Path -LiteralPath $path)) { continue }
            foreach ($line in @(Get-Content -LiteralPath $path -Tail 3000 -Encoding UTF8 -ErrorAction SilentlyContinue)) {
                if ($line -notmatch '^(?<time>\S+) \[(?<level>ERROR|WARNING)\] (?<message>.*)$') { continue }
                $time = [datetime]::MinValue
                if (-not [datetime]::TryParse($Matches.time, [ref]$time) -or $time -lt $since) { continue }
                $entries.Add([pscustomobject]@{ Time = $time; Level = $Matches.level; Text = $Matches.message; Source = $logName })
            }
        }
    }
    foreach ($folder in @('Logs', 'logs' | Where-Object { $_ -ceq 'Logs' -or -not (Test-Path -LiteralPath (Join-Path $DataRoot 'Logs')) })) {
        $directory = Join-Path $DataRoot $folder
        if (-not (Test-Path -LiteralPath $directory)) { continue }
        foreach ($file in @(Get-ChildItem -LiteralPath $directory -Filter 'startup-*.err.txt' -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -ge $since -and $_.Length -gt 0 })) {
            $text = (Get-Content -LiteralPath $file.FullName -Raw -ErrorAction SilentlyContinue)
            if ($text) { $entries.Add([pscustomobject]@{ Time = $file.LastWriteTime; Level = 'ERROR'; Text = ($text -replace '\s+', ' ').Trim(); Source = $file.Name }) }
        }
    }
    $groups = @{}
    foreach ($entry in $entries) {
        $issue = Find-SupportToolsKnownIssue -Text $entry.Text -Catalog $Catalog
        $key = if ($issue) { $issue.Id } else { 'unknown:' + (($entry.Text -replace '\d+', '#') -replace '\s+', ' ').Substring(0, [math]::Min(80, ($entry.Text -replace '\d+', '#').Length)) }
        if (-not $groups.ContainsKey($key)) {
            $groups[$key] = [pscustomobject]@{
                Known = [bool]$issue; Id = if ($issue) { $issue.Id } else { 'unknown' }
                Title = if ($issue) { $issue.Title } else { 'Unknown error (not in the catalog yet)' }
                Cause = if ($issue) { $issue.Cause } else { '' }; Fix = if ($issue) { $issue.Fix } else { 'Send the Coletar-Logs ZIP to support so the error can be added to Core\KnownIssues.txt.' }
                Count = 0; Last = $entry.Time; Sample = $entry.Text
            }
        }
        $group = $groups[$key]; $group.Count++
        if ($entry.Time -gt $group.Last) { $group.Last = $entry.Time; $group.Sample = $entry.Text }
    }
    return @($groups.Values | Sort-Object @{ Expression = { $_.Known } }, @{ Expression = { $_.Last }; Descending = $true })
}

function Format-SupportToolsLogAnalysis {
    [CmdletBinding()]
    param([object[]]$Analysis)
    if (-not $Analysis -or $Analysis.Count -eq 0) { return 'No errors or warnings in the logs of the last days.' }
    $lines = foreach ($item in $Analysis) {
        $sample = if ($item.Sample.Length -gt 220) { $item.Sample.Substring(0, 220) + '...' } else { $item.Sample }
        '[{0}] {1} (x{2}, last {3:yyyy-MM-dd HH:mm})' -f $(if ($item.Known) { 'KNOWN' } else { 'UNKNOWN' }), $item.Title, $item.Count, $item.Last
        if ($item.Cause) { '    Cause: ' + $item.Cause }
        '    Fix:   ' + $item.Fix
        '    Log:   ' + $sample
    }
    return ($lines -join [Environment]::NewLine)
}

Export-ModuleMember -Function Get-SupportToolsKnownIssueCatalog, Find-SupportToolsKnownIssue, Get-SupportToolsLogAnalysis, Format-SupportToolsLogAnalysis
