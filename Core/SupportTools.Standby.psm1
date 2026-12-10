Set-StrictMode -Version 2.0
# Dashboard side of the warm standby process (see Core\Standby-Host.ps1).
# One hidden, already-warm powershell.exe waits for the next tool; handing a tool over skips the cold start (WPF, JIT, module load).
# Any failure here returns $null and the caller starts the tool the normal way, so opening a tool never depends on the standby.

$script:StandbyProcess = $null
$script:StandbyPipe = $null

function Start-SupportToolsStandby {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)
    if ($env:SUPPORTTOOLS_STANDBY -eq 'off') { return $false }
    if ($script:StandbyProcess -and -not $script:StandbyProcess.HasExited) { return $true }
    $hostScript = Join-Path $Root 'Core\Standby-Host.ps1'
    if (-not (Test-Path -LiteralPath $hostScript -PathType Leaf)) { return $false }
    try {
        $pipe = 'SupportTools.Standby.' + [guid]::NewGuid().ToString('N')
        $powershell = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $script:StandbyProcess = Start-Process -FilePath $powershell -WindowStyle Hidden -PassThru -ErrorAction Stop `
            -ArgumentList @('-NoProfile', '-STA', '-File', "`"$hostScript`"", '-Pipe', $pipe, '-Root', "`"$Root`"", '-ParentPid', [string]$PID)
        $script:StandbyPipe = $pipe
        return $true
    }
    catch { $script:StandbyProcess = $null; $script:StandbyPipe = $null; return $false }
}

function Get-SupportToolsStandbyState {
    [CmdletBinding()]
    param()
    [pscustomobject]@{ Running = [bool]($script:StandbyProcess -and -not $script:StandbyProcess.HasExited); ProcessId = $(if ($script:StandbyProcess) { $script:StandbyProcess.Id } else { 0 }) }
}

function Invoke-SupportToolsStandbyTool {
    # Hands a tool to the warm process. Returns that process when it accepted the tool, or $null (caller falls back to a new process).
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$RelativePath, [string]$ErrorFile, [int]$ConnectMilliseconds = 150)
    $process = $script:StandbyProcess
    if (-not $process -or $process.HasExited -or -not $script:StandbyPipe) { return $null }
    $client = $null
    try {
        $client = New-Object IO.Pipes.NamedPipeClientStream('.', $script:StandbyPipe, [IO.Pipes.PipeDirection]::InOut)
        try { $client.Connect($ConnectMilliseconds) } catch { return $null }   # still warming up
        $environment = [ordered]@{}
        foreach ($entry in @(Get-ChildItem Env: | Where-Object { $_.Name -like 'SUPPORTTOOLS_*' })) { $environment[$entry.Name] = [string]$entry.Value }
        $payload = [pscustomobject]@{ RelativePath = $RelativePath; ErrorFile = $ErrorFile; Env = [pscustomobject]$environment } | ConvertTo-Json -Compress -Depth 4
        $writer = New-Object IO.StreamWriter($client, (New-Object Text.UTF8Encoding($false)))
        $writer.AutoFlush = $true
        $reader = New-Object IO.StreamReader($client, [Text.Encoding]::UTF8)
        $writer.WriteLine($payload)
        $read = $reader.ReadLineAsync()
        if (-not $read.Wait(3000)) { return $null }
        if ($read.Result -ne 'OK') { return $null }
        $script:StandbyProcess = $null
        $script:StandbyPipe = $null
        return $process
    }
    catch { return $null }
    finally { if ($client) { $client.Dispose() } }
}

function Stop-SupportToolsStandby {
    # Ends a standby that was never used (dashboard closing). A standby that already took a tool is not touched.
    [CmdletBinding()]
    param()
    $process = $script:StandbyProcess
    $script:StandbyProcess = $null
    $script:StandbyPipe = $null
    if ($process -and -not $process.HasExited) { try { Stop-Process -Id $process.Id -Force -ErrorAction Stop } catch { } }
}

Export-ModuleMember -Function Start-SupportToolsStandby, Get-SupportToolsStandbyState, Invoke-SupportToolsStandbyTool, Stop-SupportToolsStandby
