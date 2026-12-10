#requires -Version 5.1
<#
Warm standby process for Support Tools.

The dashboard starts one of these hidden, right after it opens. It loads WPF and the shared modules ahead of time,
then waits on a private named pipe (current user only). When the technician opens a tool, the dashboard hands the tool
over: this process runs it exactly as a fresh powershell.exe would, only without the cold-start cost. The tool stays
an independent process (it keeps running when the dashboard closes). One request is served, then the process ends.

Nothing is written to disk: the session variables travel through the pipe in memory only. The process refuses any
script that is not a registered tool entry of this installation.
#>
param(
    [Parameter(Mandatory)][string]$Pipe,
    [Parameter(Mandatory)][string]$Root,
    [int]$ParentPid = 0,
    [int]$IdleMinutes = 30
)
$ErrorActionPreference = 'Stop'

function Write-StandbyError {
    param([string]$ErrorFile, [string]$Text)
    if (-not $ErrorFile) { return }
    try { [IO.File]::WriteAllText($ErrorFile, $Text, [Text.Encoding]::UTF8) } catch { }
}

function Wait-StandbyRequest {
    # Waits for the dashboard, validates the request and applies the environment. Returns the tool script and error file, or $null to stop.
    param([string]$PipeName, [string]$InstallRoot, [int]$Parent, [int]$IdleLimitMinutes)
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $security = New-Object IO.Pipes.PipeSecurity
    $security.AddAccessRule((New-Object IO.Pipes.PipeAccessRule($identity.User, [IO.Pipes.PipeAccessRights]::ReadWrite, [Security.AccessControl.AccessControlType]::Allow)))
    $server = New-Object IO.Pipes.NamedPipeServerStream($PipeName, [IO.Pipes.PipeDirection]::InOut, 1, [IO.Pipes.PipeTransmissionMode]::Byte, [IO.Pipes.PipeOptions]::Asynchronous, 4096, 4096, $security)
    try {
        $idle = [Diagnostics.Stopwatch]::StartNew()
        $wait = $server.BeginWaitForConnection($null, $null)
        while (-not $wait.AsyncWaitHandle.WaitOne(2000)) {
            $parentGone = $Parent -gt 0 -and -not (Get-Process -Id $Parent -ErrorAction SilentlyContinue)
            if ($parentGone -or $idle.Elapsed.TotalMinutes -ge $IdleLimitMinutes) { return $null }
        }
        $server.EndWaitForConnection($wait)

        $reader = New-Object IO.StreamReader($server, [Text.Encoding]::UTF8)
        $writer = New-Object IO.StreamWriter($server, (New-Object Text.UTF8Encoding($false)))
        $writer.AutoFlush = $true
        $errorFile = $null
        try {
            $read = $reader.ReadLineAsync()
            if (-not $read.Wait(5000)) { throw 'No request received.' }
            $request = $read.Result | ConvertFrom-Json -ErrorAction Stop
            if ($request.PSObject.Properties['ErrorFile']) { $errorFile = [string]$request.ErrorFile }

            # Only a registered tool entry of this installation may run (never the dashboard or the updater).
            $metadata = Get-Content -LiteralPath (Join-Path $InstallRoot 'release.json') -Raw -Encoding UTF8 | ConvertFrom-Json
            $allowed = @($metadata.Modules.PSObject.Properties | ForEach-Object { [string]$_.Value.Entry } | Where-Object { $_ -and $_ -ne 'Start-dashboard.ps1' -and $_ -ne 'Update-SupportTools.ps1' })
            $relative = [string]$request.RelativePath
            if ($allowed -notcontains $relative) { throw "Not a registered tool entry: $relative" }
            $toolPath = Resolve-SupportToolsContainedPath $InstallRoot $relative
            if (-not (Test-Path -LiteralPath $toolPath -PathType Leaf)) { throw "Tool script not found: $relative" }

            # Reproduce the environment a fresh child process of the dashboard would have had (session, query, theme switch).
            $wanted = @{}
            if ($request.PSObject.Properties['Env'] -and $request.Env) {
                foreach ($property in $request.Env.PSObject.Properties) {
                    if ($property.Name -match '^SUPPORTTOOLS_[A-Za-z0-9_]{1,64}$') { $wanted[$property.Name] = [string]$property.Value }
                }
            }
            foreach ($entry in @(Get-ChildItem Env: | Where-Object { $_.Name -like 'SUPPORTTOOLS_*' })) {
                if (-not $wanted.ContainsKey($entry.Name)) { [Environment]::SetEnvironmentVariable($entry.Name, $null, 'Process') }
            }
            foreach ($name in $wanted.Keys) { [Environment]::SetEnvironmentVariable($name, $wanted[$name], 'Process') }
            $writer.WriteLine('OK')
            return [pscustomobject]@{ ToolPath = $toolPath; ErrorFile = $errorFile }
        }
        catch {
            try { $writer.WriteLine('ERR ' + ($_.Exception.Message -replace '[\r\n]+', ' ')) } catch { }
            Write-StandbyError $errorFile $_.Exception.Message
            return [pscustomobject]@{ ToolPath = $null; ErrorFile = $errorFile }
        }
    }
    finally { $server.Dispose() }
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
Import-Module (Join-Path $Root 'Core\SupportTools.Distribution.psm1') -ErrorAction Stop
Import-Module (Join-Path $Root 'Core\SupportTools.Version.psm1') -ErrorAction Stop
# The tools search Active Directory right after opening: load the module now so the first search skips the ~0.4 s import.
# Failure (no RSAT on this computer) is harmless: the tool then imports it itself and reports its own error.
$adDriveBefore = $env:ADPS_LoadDefaultDrive
try { $env:ADPS_LoadDefaultDrive = '0'; Import-Module ActiveDirectory -ErrorAction Stop } catch { }
finally { if ($null -eq $adDriveBefore) { Remove-Item Env:ADPS_LoadDefaultDrive -ErrorAction SilentlyContinue } else { $env:ADPS_LoadDefaultDrive = $adDriveBefore } }
Remove-Variable -Name adDriveBefore -ErrorAction SilentlyContinue
# Parse one small window so the XAML reader and the control templates are compiled before the technician needs them.
$null = [Windows.Markup.XamlReader]::Parse('<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"><Grid><Button Content="x"/><TextBox/><ComboBox/><DataGrid/><TabControl/></Grid></Window>')

$standbyJob = Wait-StandbyRequest -PipeName $Pipe -InstallRoot $Root -Parent $ParentPid -IdleLimitMinutes $IdleMinutes
if (-not $standbyJob -or -not $standbyJob.ToolPath) { exit $(if ($standbyJob) { 1 } else { 0 }) }

# The tool runs dot-sourced at the top level of this script, which is what a normal "powershell -File tool.ps1" start gives it:
# the tools build event handlers with GetNewClosure() that call the tool's own functions, and those are only found from this scope
# (running the tool from inside a function, or with "&", hides them). The host's own variables are removed first.
$toolToRun = $standbyJob.ToolPath
$errorFileToUse = $standbyJob.ErrorFile
Remove-Variable -Name Pipe, Root, ParentPid, IdleMinutes, standbyJob -ErrorAction SilentlyContinue
try { . $toolToRun }
catch {
    Write-StandbyError $errorFileToUse ($_.Exception.Message + [Environment]::NewLine + $_.ScriptStackTrace)
    exit 1
}
