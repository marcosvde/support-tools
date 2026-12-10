#requires -Version 5.1
[CmdletBinding()]param()
# Warm standby process: a real round trip through the private pipe with a harmless fake tool in a temporary install copy.
# Nothing of the real installation runs: the host reads the temporary release.json and only that fake entry is allowed.
$ErrorActionPreference = 'Stop'
$projectDir = Split-Path -Parent $PSScriptRoot
$script:count = 0
function Assert-Test([bool]$Condition, [string]$Message) { $script:count++; if (-not $Condition) { throw "FAIL: $Message" } }

$work = Join-Path $env:TEMP ('standby-test-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $work -Force
$started = New-Object System.Collections.ArrayList
try {
    Copy-Item -LiteralPath (Join-Path $projectDir 'Core') -Destination (Join-Path $work 'Core') -Recurse -Force
    $null = New-Item -ItemType Directory -Path (Join-Path $work 'Fake') -Force
    $marker = Join-Path $work 'marker.json'
    [IO.File]::WriteAllText((Join-Path $work 'Fake\Fake_GUI.ps1'), @'
function Get-FakeToolValue { 'resolved' }
$closure = { Get-FakeToolValue }.GetNewClosure()
$closureResult = try { & $closure } catch { 'FAILED: ' + $_.Exception.Message }
$info = [ordered]@{ ClosureResult = $closureResult; ProcessId = $PID; Query = $env:SUPPORTTOOLS_QUERY; Stale = $env:SUPPORTTOOLS_STALE; Path = $env:PATH.Length -gt 0; Root = (Get-Variable Root -ErrorAction SilentlyContinue) -ne $null; Pipe = (Get-Variable Pipe -ErrorAction SilentlyContinue) -ne $null; ScriptRoot = $PSScriptRoot }
[IO.File]::WriteAllText($env:STANDBY_TEST_MARKER, ($info | ConvertTo-Json -Compress))
'@)
    [IO.File]::WriteAllText((Join-Path $work 'Fake\Throws_GUI.ps1'), "throw 'fake tool failed on purpose'")
    $metadata = @{ Version = '9.9.9'; Build = 'test'; Modules = @{
        Dashboard = @{ Version = '1'; Entry = 'Start-dashboard.ps1'; Folder = '' }
        Updater = @{ Version = '1'; Entry = 'Update-SupportTools.ps1'; Folder = '' }
        Fake = @{ Version = '1'; Entry = 'Fake\Fake_GUI.ps1'; Folder = 'Fake' }
        Throws = @{ Version = '1'; Entry = 'Fake\Throws_GUI.ps1'; Folder = 'Fake' } } }
    [IO.File]::WriteAllText((Join-Path $work 'release.json'), ($metadata | ConvertTo-Json -Depth 5))
    $env:STANDBY_TEST_MARKER = $marker

    Import-Module (Join-Path $projectDir 'Core\SupportTools.Standby.psm1') -Force

    function Wait-Handoff([string]$Relative, [string]$ErrorFile) {
        # The host needs a few seconds to warm up; until then the hand-over reports "not ready" ($null).
        $deadline = [Diagnostics.Stopwatch]::StartNew()
        do { $p = Invoke-SupportToolsStandbyTool -RelativePath $Relative -ErrorFile $ErrorFile; if ($p) { return $p }; Start-Sleep -Milliseconds 300 } while ($deadline.Elapsed.TotalSeconds -lt 40)
        return $null
    }

    # 1. No standby started: the caller must fall back.
    Assert-Test ($null -eq (Invoke-SupportToolsStandbyTool -RelativePath 'Fake\Fake_GUI.ps1')) 'hand-over without a standby returns $null'
    Assert-Test (-not (Get-SupportToolsStandbyState).Running) 'state shows not running before start'

    # 2. Round trip: the fake tool runs in the standby process with the forwarded environment and without the host variables.
    $env:SUPPORTTOOLS_QUERY = 'query-for-the-tool'
    $env:SUPPORTTOOLS_STALE = $null
    Assert-Test (Start-SupportToolsStandby -Root $work) 'standby starts'
    $standby = (Get-SupportToolsStandbyState).ProcessId
    Assert-Test ($standby -gt 0) 'standby has a process id'
    $null = $started.Add($standby)
    $process = Wait-Handoff 'Fake\Fake_GUI.ps1' (Join-Path $work 'err.txt')
    Assert-Test ($null -ne $process) 'standby accepted the registered tool'
    Assert-Test ($process.Id -eq $standby) 'the returned process is the standby process'
    Assert-Test (-not (Get-SupportToolsStandbyState).Running) 'after the hand-over the module no longer owns a standby'
    Assert-Test ($process.WaitForExit(20000)) 'the process ends when the tool ends'
    Assert-Test (Test-Path -LiteralPath $marker) 'the tool ran'
    $result = Get-Content -LiteralPath $marker -Raw | ConvertFrom-Json
    Assert-Test ($result.ProcessId -eq $standby) 'the tool ran inside the standby process'
    Assert-Test ($result.ClosureResult -eq 'resolved') "a GetNewClosure() handler finds the tool's own functions, as in a normal start ($($result.ClosureResult))"
    Assert-Test ($result.Query -eq 'query-for-the-tool') 'SUPPORTTOOLS_* variables are forwarded'
    Assert-Test (-not $result.Root -and -not $result.Pipe) 'host variables are not visible to the tool'
    Assert-Test ((Split-Path -Leaf $result.ScriptRoot) -eq 'Fake' -and (Test-Path -LiteralPath (Join-Path $result.ScriptRoot 'Fake_GUI.ps1'))) 'PSScriptRoot is the tool folder'
    Assert-Test (-not (Test-Path (Join-Path $work 'err.txt'))) 'no error file for a successful tool'
    Remove-Item -LiteralPath $marker -Force

    # 3. Not a registered tool: the dashboard and the updater entries, unknown scripts and traversal are refused; the host ends.
    foreach ($bad in 'Start-dashboard.ps1', 'Update-SupportTools.ps1', 'Core\Standby-Host.ps1', '..\outside.ps1', 'Fake\Missing_GUI.ps1') {
        Assert-Test (Start-SupportToolsStandby -Root $work) "standby restarts for '$bad'"
        $id = (Get-SupportToolsStandbyState).ProcessId; $null = $started.Add($id)
        $refused = $null; $deadline = [Diagnostics.Stopwatch]::StartNew()
        do { $refused = Invoke-SupportToolsStandbyTool -RelativePath $bad; if ($refused) { break }; if (-not (Get-Process -Id $id -ErrorAction SilentlyContinue)) { break }; Start-Sleep -Milliseconds 300 } while ($deadline.Elapsed.TotalSeconds -lt 40)
        Assert-Test ($null -eq $refused) "refused: $bad"
        Assert-Test (-not (Test-Path -LiteralPath $marker)) "nothing ran for: $bad"
        Stop-SupportToolsStandby
    }

    # 4. A tool that throws: the message reaches the error file and the exit code is 1.
    $errorFile = Join-Path $work 'throws.err.txt'
    Assert-Test (Start-SupportToolsStandby -Root $work) 'standby starts for the failing tool'
    $id = (Get-SupportToolsStandbyState).ProcessId; $null = $started.Add($id)
    $process = Wait-Handoff 'Fake\Throws_GUI.ps1' $errorFile
    Assert-Test ($null -ne $process) 'failing tool handed over'
    Assert-Test ($process.WaitForExit(20000)) 'failing tool process ends'
    Assert-Test ($process.ExitCode -eq 1) 'exit code 1 when the tool throws'
    Assert-Test ((Test-Path -LiteralPath $errorFile) -and ((Get-Content -LiteralPath $errorFile -Raw) -match 'fake tool failed on purpose')) 'error text written for the dashboard to show'

    # 5. An unused standby is stopped on request, and a dead one is not reused.
    Assert-Test (Start-SupportToolsStandby -Root $work) 'standby starts for the stop test'
    $id = (Get-SupportToolsStandbyState).ProcessId; $null = $started.Add($id)
    Stop-SupportToolsStandby
    Assert-Test (-not (Get-SupportToolsStandbyState).Running) 'state shows stopped'
    Start-Sleep -Milliseconds 500
    Assert-Test (-not (Get-Process -Id $id -ErrorAction SilentlyContinue)) 'the unused standby process is gone'
    Assert-Test ($null -eq (Invoke-SupportToolsStandbyTool -RelativePath 'Fake\Fake_GUI.ps1')) 'hand-over after stop returns $null'

    # 6. The kill switch.
    $env:SUPPORTTOOLS_STANDBY = 'off'
    try { Assert-Test (-not (Start-SupportToolsStandby -Root $work)) 'SUPPORTTOOLS_STANDBY=off prevents the standby' } finally { Remove-Item Env:SUPPORTTOOLS_STANDBY -ErrorAction SilentlyContinue }

    Write-Output "PASS: $($script:count) standby assertions; real pipe round trip, environment forwarding, registered-entry check, error reporting and cleanup."
}
finally {
    try { Stop-SupportToolsStandby } catch { }
    foreach ($id in $started) { Get-Process -Id $id -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue }
    Remove-Item Env:STANDBY_TEST_MARKER, Env:SUPPORTTOOLS_QUERY -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
