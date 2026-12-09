#requires -Version 5.1
[CmdletBinding()]
param()

# Actual scripts, transports, runspaces and WPF handlers; no real endpoint changes.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName System.Windows.Forms
$root = Split-Path -Parent $PSScriptRoot
$guiPath = Join-Path $root 'PrinterManagement\PrinterManagement_Remote_GUI.ps1'
$diagnosticPath = Join-Path $root 'PrinterManagement\SupportTools.PrinterDiagnostics.psm1'
Import-Module (Join-Path $root 'Core\SupportTools.Background.psm1') -Force -ErrorAction Stop
$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($guiPath, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors.Message -join '; ') }
$moduleAst = [Management.Automation.Language.Parser]::ParseFile($diagnosticPath, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors.Message -join '; ') }
$script:assertions = 0
function Assert-Test {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
    $script:assertions++
}
function Get-TestFunction {
    param([string]$Name, $Source = $ast)
    $node = $Source.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $Name }, $true)
    if (-not $node) { throw "Missing production function: $Name" }
    return $node.Extent.Text
}
function Get-TestStatement {
    param([string]$Prefix)
    $nodes = @($ast.EndBlock.Statements | Where-Object { $_.Extent.Text.StartsWith($Prefix) })
    if ($nodes.Count -ne 1) { throw "Missing production statement: $Prefix" }
    return $nodes[0].Extent.Text
}
function Wait-TestDispatcher {
    param([scriptblock]$Until, [int]$TimeoutMs = 7000)
    $frame = New-Object Windows.Threading.DispatcherFrame
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(15)
    $tick = [EventHandler]{ if ((& $Until) -or $watch.ElapsedMilliseconds -gt $TimeoutMs) { $frame.Continue = $false } }.GetNewClosure()
    $timer.Add_Tick($tick); $timer.Start()
    try { [Windows.Threading.Dispatcher]::PushFrame($frame) }
    finally { $timer.Stop(); $timer.Remove_Tick($tick) }
    if (-not (& $Until)) { throw "Dispatcher fixture timed out: $Action/$Mode. Logs=$($probe.Logs -join ' | '); Messages=$($probe.Messages -join ' | ')" }
}

function Test-NativeDiagnosticCase {
    param([string]$Mode, [bool]$Local = $false)
    foreach ($name in @('Get-PrinterSpoolerRestartScript', 'Get-PrinterConnectionDiagnosticScript', 'Invoke-PrinterSpoolerRestart', 'Invoke-PrinterConnectionDiagnostic')) {
        . ([scriptblock]::Create((Get-TestFunction $name $moduleAst)))
    }
    $fixture = @{ Mode = $Mode; Sessions = 0; Removed = 0; Restarts = 0; Settings = 0; Reads = 0; TcpCalls = 0; Closed = 0; Handle = $null; PortReads = 0; Jobs = 0; Ip = '127.0.0.1'; Protocol = '1'; Number = 0 }
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $fixture.Number = $listener.LocalEndpoint.Port
    if ($Mode -eq 'Refused') { $listener.Stop() }
    if ($Mode -eq 'Lpr') { $fixture.Protocol = '2' }
    if ($Mode -eq 'Unsupported') { $fixture.Protocol = 'WSD' }
    if ($Mode -eq 'MissingProtocol') { $fixture.Protocol = $null }
    if ($Mode -eq 'BadPort') { $fixture.Number = 70000 }
    if ($Mode -eq 'StaleIp') { $fixture.Ip = '192.0.2.99' }
    function Import-Module { param($Name, [switch]$Force, $ErrorAction) }
    function New-PrinterPSSession {
        param($Device, $Credential)
        Assert-Test ($Device.Name -eq 'target.example.invalid') 'Transport must use its explicit target.'
        Assert-Test ($Credential.UserName -eq 'example.invalid\fixture') 'Transport must use its explicit credential.'
        if ($Mode -eq 'SessionFailure') { throw 'Synthetic session failure.' }
        $fixture.Sessions++; [pscustomobject]@{ Fixture = $true }
    }
    function Remove-PSSession { param($Session, $ErrorAction) $fixture.Removed++ }
    function Invoke-Command {
        param($Session, $ScriptBlock, $ArgumentList, $ErrorAction)
        if ($Mode -eq 'TransportFailure') { throw 'Synthetic transport failure.' }
        if ($Mode -eq 'InvalidResponse') { return [pscustomobject]@{ Status = 'Stopped'; PrinterName = 'wrong' } }
        & $ScriptBlock @ArgumentList
    }
    function Restart-Service {
        param($Name, [switch]$Force, $ErrorAction)
        Assert-Test ($Name -eq 'Spooler' -and $Force) 'Actual remote restart must preserve the intended service and force flag.'
        $fixture.Restarts++
        if ($Mode -eq 'RestartDenied') { throw [UnauthorizedAccessException]::new('Synthetic restart denial.') }
    }
    function Stop-Process { param($Name, [switch]$Force, $ErrorAction) Assert-Test ($Name -eq 'SystemSettings') 'Restart must preserve Settings closure.'; $fixture.Settings++ }
    function Start-Sleep { param($Seconds) Assert-Test ($Seconds -eq 3) 'Restart must preserve the settling period.' }
    function Get-Service {
        param($Name, $ErrorAction)
        $fixture.Reads++
        if ($Mode -eq 'ServiceFailure') { throw 'Synthetic service read failure.' }
        [pscustomobject]@{ Status = $(if ($Mode -eq 'Stopped') { 'Stopped' } else { 'Running' }) }
    }
    function Get-Printer {
        param($Name, $ErrorAction)
        if ($Mode -eq 'MissingPrinter') { return }
        [pscustomobject]@{ Name = 'Fixture printer'; PortName = $(if ($Mode -eq 'StalePort') { 'changed-port' } else { 'fixture-port' }); PrinterStatus = 'Normal' }
    }
    function Get-PrinterPort {
        param($Name, $ErrorAction)
        $fixture.PortReads++
        if ($Mode -eq 'PortFailure') { throw 'Synthetic port read failure.' }
        $port = [pscustomobject]@{ Name = 'fixture-port'; PrinterHostAddress = $fixture.Ip; PortNumber = $fixture.Number }
        if ($null -ne $fixture.Protocol) { $port | Add-Member NoteProperty Protocol $fixture.Protocol }
        if ($Mode -eq 'ChangedDuringRead' -and $fixture.PortReads -gt 1) { $port.PortNumber++ }
        return $port
    }
    function Get-PrintJob {
        param($PrinterName, $ErrorAction)
        $fixture.Jobs++
        if ($Mode -eq 'JobFailure') { throw 'Synthetic job count denial.' }
        [pscustomobject]@{ DocumentName = 'Must never be returned'; UserName = 'Must never be returned' }
    }
    function New-Object {
        param($TypeName)
        if ($TypeName -ne 'Net.Sockets.TcpClient') { throw "Unexpected native constructor: $TypeName" }
        $fixture.TcpCalls++
        $fixture.Handle = [Threading.ManualResetEvent]::new($Mode -ne 'Timeout')
        $client = [pscustomobject]@{ State = $fixture }
        $client | Add-Member ScriptMethod BeginConnect {
            param($Address, $Port, $Callback, $State)
            if ($this.State.Mode -eq 'Lpr') { Assert-Test ($Port -eq 515) 'LPR must probe TCP 515 rather than assume RAW 9100.' }
            return [pscustomobject]@{ AsyncWaitHandle = $this.State.Handle }
        }
        $client | Add-Member ScriptMethod EndConnect {
            param($Pending)
            if ($this.State.Mode -eq 'Refused') { throw [Net.Sockets.SocketException]::new(10061) }
            if ($this.State.Mode -eq 'Unreachable') { throw [Net.Sockets.SocketException]::new(10065) }
            if ($this.State.Mode -eq 'SocketError') { throw [InvalidOperationException]::new('Synthetic socket failure.') }
        }
        $client | Add-Member ScriptMethod Close { $this.State.Closed++ }
        return $client
    }
    $device = [pscustomobject]@{ Name = 'target.example.invalid'; IsLocal = $Local }
    $credential = [pscredential]::new('example.invalid\fixture', [Security.SecureString]::new())
    $row = [pscustomobject]@{ PrinterName = 'Fixture printer'; PortName = 'fixture-port'; PortIPAddress = '127.0.0.1' }
    if ($Mode -eq 'InvalidIp') { $row.PortIPAddress = 'invalid' }
    if ($Mode -eq 'MissingCredential') { $credential = $null }
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $failed = $false
    try {
        if ($Mode -like 'Restart*' -or $Mode -in @('Stopped', 'InvalidResponse')) { $result = Invoke-PrinterSpoolerRestart -Device $device -Credential $credential }
        else { $result = Invoke-PrinterConnectionDiagnostic -Device $device -Credential $credential -Row $row -TimeoutMs 150 }
    }
    catch { $failed = $true; $failureMessage = $_.Exception.Message }
    finally { $listener.Stop() }
    $expectFailure = $Mode -in @('RestartDenied', 'Stopped', 'InvalidResponse', 'MissingPrinter', 'StalePort', 'StaleIp', 'PortFailure', 'ChangedDuringRead', 'InvalidIp', 'SessionFailure', 'TransportFailure', 'MissingCredential')
    Assert-Test ($failed -eq $expectFailure) "Native fixture outcome mismatch: $Mode / local=$Local. $failureMessage"
    Assert-Test ($fixture.Sessions -eq $fixture.Removed) 'Every created remote session must be cleaned up, including failed reads/writes.'
    if ($Local) { Assert-Test ($fixture.Sessions -eq 0) 'Local diagnostic must not open a remote session or require elevation.' }
    if ($Mode -like 'Restart*') {
        Assert-Test ($fixture.Restarts -eq 1) 'Confirmed restart must invoke the actual remote service command once.'
        if ($Mode -eq 'RestartSuccess') { Assert-Test ($result.Status -eq 'Running' -and $fixture.Settings -eq 1 -and $fixture.Reads -eq 1) 'Restart success requires final service verification.' }
    }
    elseif (-not $failed) {
        $expected = if ($Mode -in @('Unsupported', 'MissingProtocol', 'BadPort')) { 'Unsupported' } elseif ($Mode -eq 'SocketError') { 'Error' } elseif ($Mode -in @('Timeout', 'Refused', 'Unreachable')) { $Mode } else { 'Connected' }
        Assert-Test ($result.Diagnostic.Tcp.Status -eq $expected) "TCP result mismatch: $Mode. Result=$($result.Diagnostic | ConvertTo-Json -Depth 5 -Compress)"
        Assert-Test ($result.TargetName -eq $device.Name -and $result.Diagnostic.OriginComputer -eq $env:COMPUTERNAME) 'Diagnostic must identify requested target and actual probe origin.'
        Assert-Test ($fixture.Restarts -eq 0 -and $fixture.Settings -eq 0) 'Connection diagnostics must not mutate services or processes.'
        Assert-Test (($result | ConvertTo-Json -Depth 6) -notlike '*Must never be returned*') 'Only job count may leave the endpoint, never document/user data.'
        if ($Mode -eq 'JobFailure') { Assert-Test ($null -eq $result.Diagnostic.JobCount -and $result.Diagnostic.JobDetail) 'Job denial must not discard TCP results or become zero jobs.' }
        if ($Mode -eq 'ServiceFailure') { Assert-Test ($result.Diagnostic.SpoolerStatus -eq 'Unknown' -and $result.Diagnostic.SpoolerDetail) 'Service read failure must preserve independent TCP results.' }
        if ($Mode -in @('Unsupported', 'MissingProtocol', 'BadPort')) { Assert-Test ($fixture.TcpCalls -eq 0) 'Unsupported protocol/port metadata must not guess a TCP port.' }
        if ($Mode -eq 'Connected') { Assert-Test ($result.Diagnostic.TcpPort -eq $fixture.Number) 'RAW must use actual configured TCP port.' }
    }
    if ($fixture.TcpCalls -gt 0) {
        Assert-Test ($fixture.Closed -eq 1 -and $fixture.Handle.SafeWaitHandle.IsClosed) 'TCP client and native wait handle must close on all probe outcomes.'
        if ($Mode -eq 'Timeout') { Assert-Test ($watch.ElapsedMilliseconds -lt 1500) 'TCP timeout must be bounded.' }
    }
    if ($Mode -in @('MissingPrinter', 'StalePort', 'StaleIp', 'PortFailure', 'InvalidIp')) { Assert-Test ($fixture.TcpCalls -eq 0) 'Invalid or stale metadata must be rejected before a TCP probe.' }
}
foreach ($mode in @('Connected', 'Refused', 'Timeout', 'Unreachable', 'SocketError', 'Lpr', 'Unsupported', 'MissingProtocol', 'BadPort', 'MissingPrinter', 'StalePort', 'StaleIp', 'PortFailure', 'ChangedDuringRead', 'InvalidIp', 'ServiceFailure', 'JobFailure', 'SessionFailure', 'TransportFailure', 'MissingCredential', 'RestartSuccess', 'RestartDenied', 'Stopped', 'InvalidResponse')) { Test-NativeDiagnosticCase $mode }
Test-NativeDiagnosticCase Connected $true
Test-NativeDiagnosticCase JobFailure $true
'PASS: actual local/WinRM diagnostic and restart scripts, configured RAW/LPR ports, bounded TCP results, stale metadata, independent reads and session cleanup.'

# Bind/listen only on loopback and check the probe sends no application data.
function Test-RealLoopbackProbe {
    . ([scriptblock]::Create((Get-TestFunction 'Get-PrinterConnectionDiagnosticScript' $moduleAst)))
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $listener.Start(); $number = $listener.LocalEndpoint.Port
    function Import-Module { param($Name, $ErrorAction) }
    function Get-Printer { param($Name, $ErrorAction) [pscustomobject]@{ Name = 'Fixture printer'; PortName = 'fixture-port'; PrinterStatus = 'Normal' } }
    function Get-PrinterPort { param($Name, $ErrorAction) [pscustomobject]@{ Name = 'fixture-port'; PrinterHostAddress = '127.0.0.1'; Protocol = 1; PortNumber = $number } }
    function Get-Service { param($Name, $ErrorAction) [pscustomobject]@{ Status = 'Running' } }
    function Get-PrintJob { param($PrinterName, $ErrorAction) }
    $accepted = $null
    try {
        $result = & (Get-PrinterConnectionDiagnosticScript) 'Fixture printer' 'fixture-port' '127.0.0.1' 200
        Assert-Test ($result.Tcp.Status -eq 'Connected' -and $listener.Pending()) 'Actual TCP probe must establish a loopback connection.'
        $accepted = $listener.AcceptTcpClient()
        Assert-Test ($accepted.GetStream().ReadByte() -eq -1) 'Actual probe must close without sending application/print data.'
    }
    finally { if ($accepted) { $accepted.Close() }; $listener.Stop() }
}
Test-RealLoopbackProbe
'PASS: real loopback TCP connection and clean close without print data.'

$fixtureRoot = Join-Path $root 'tmp\printer-diagnostics'
New-Item -ItemType Directory -Path $fixtureRoot -Force | Out-Null
$inventoryFixture = Join-Path $fixtureRoot 'Inventory.psm1'
@'
function New-PrinterPSSession { param($Device, $Credential) throw 'Unexpected real inventory transport.' }
Export-ModuleMember -Function New-PrinterPSSession
'@ | Set-Content -LiteralPath $inventoryFixture -Encoding UTF8
$diagnosticFixture = Join-Path $fixtureRoot 'Diagnostics.psm1'
$environmentMocks = @'

# Test-only endpoint fixtures inside a copy of the actual module.
function Import-Module { param($Name, [switch]$Force, $ErrorAction) }
function New-PrinterPSSession {
    param($Device, $Credential)
    $global:DiagnosticTestFixture.Sessions++
    $global:DiagnosticTestFixture.Credential = $Credential.UserName
    return [pscustomobject]@{ Fixture = $true }
}
function Remove-PSSession { param($Session, $ErrorAction) $global:DiagnosticTestFixture.Removed++ }
function Invoke-Command { param($Session, $ScriptBlock, $ArgumentList, $ErrorAction) & $ScriptBlock @ArgumentList }
function Wait-FixtureGate {
    $fixture = $global:DiagnosticTestFixture
    $fixture.Calls++; $fixture.Started = $true; $fixture.Thread = [Threading.Thread]::CurrentThread.ManagedThreadId
    try { while (-not $fixture.Gate) { Microsoft.PowerShell.Utility\Start-Sleep -Milliseconds 10 } }
    finally { $fixture.Finally++ }
    if ($fixture.Mode -eq 'Failure') { throw 'Synthetic endpoint failure.' }
}
function Restart-Service { param($Name, [switch]$Force, $ErrorAction) Wait-FixtureGate; $global:DiagnosticTestFixture.Restarts++ }
function Stop-Process { param($Name, [switch]$Force, $ErrorAction) $global:DiagnosticTestFixture.Settings++ }
function Start-Sleep { param($Seconds) }
function Get-Service { param($Name, $ErrorAction) [pscustomobject]@{ Status = $(if ($global:DiagnosticTestFixture.Mode -eq 'NotRunning') { 'Stopped' } else { 'Running' }) } }
function Get-Printer {
    param($Name, $ErrorAction)
    $fixture = $global:DiagnosticTestFixture
    if (-not $fixture.Started) { Wait-FixtureGate }
    $fixture.Printer = $Name
    [pscustomobject]@{ Name = 'Fixture printer'; PortName = 'fixture-port'; PrinterStatus = 'Normal' }
}
function Get-PrinterPort {
    param($Name, $ErrorAction)
    [pscustomobject]@{ Name = 'fixture-port'; PrinterHostAddress = '192.0.2.1'; Protocol = 'Unsupported'; PortNumber = 0 }
}
function Get-PrintJob { param($PrinterName, $ErrorAction) }
'@
([IO.File]::ReadAllText($diagnosticPath) + $environmentMocks) | Set-Content -LiteralPath $diagnosticFixture -Encoding UTF8

function Test-DiagnosticGuiCase {
    param([string]$Action, [string]$Mode)
    $ToolRoot = $root
    . ([scriptblock]::Create((Get-TestStatement '[xml]$xaml =')))
    $reader = New-Object Xml.XmlNodeReader $xaml
    $window = [Windows.Markup.XamlReader]::Load($reader)
    foreach ($node in $xaml.SelectNodes('//*[@Name]')) { Set-Variable -Name $node.Name -Value $window.FindName($node.Name) }
    $script:PrinterReadState = @{ Operation = $null }; $script:PrinterWriteState = @{ Operation = $null }
    $script:PrinterWritePending = $false; $script:PrinterWindowClosed = $false
    $global:CurrentDevice = [pscustomobject]@{ Name = 'target.example.invalid'; IsLocal = $Mode -eq 'Local' }
    $global:IsBusy = $false; $global:RemoteWriteActionsAvailable = $false; $global:LastInventoryMethod = 'Fixture inventory'
    $row = [pscustomobject]@{ PrinterName = 'Fixture printer'; PortName = 'fixture-port'; PortIPAddress = '192.0.2.1' }
    $InventoryGrid.ItemsSource = [Collections.ObjectModel.ObservableCollection[object]]::new()
    $InventoryGrid.ItemsSource.Add($row); $InventoryGrid.SelectedItem = $row
    if ($Mode -eq 'MissingDevice') { $global:CurrentDevice = $null }
    if ($Mode -eq 'NoSelection') { $InventoryGrid.SelectedItem = $null }
    if ($Mode -eq 'Wsd') { $row.PortName = 'WSD-fixture' }
    if ($Mode -eq 'NoInventory') { $global:LastInventoryMethod = '' }
    $uiThread = [Threading.Thread]::CurrentThread.ManagedThreadId
    $probe = @{ Messages = @(); Logs = @(); Prompts = 0; Ticks = 0 }
    $shared = [hashtable]::Synchronized(@{ Started = $false; Gate = $false; Calls = 0; Finally = 0; Thread = 0; Sessions = 0; Removed = 0; Restarts = 0; Settings = 0; Credential = ''; Printer = ''; Mode = $Mode })
    foreach ($name in @('Set-Busy', 'Update-ActionButtons', 'Test-PrinterRowIsTcpIp', 'Test-IPv4Address', 'Get-ObjectValue', 'Test-PrinterInventoryTarget', 'Test-PrinterDiagnosticInput', 'Invoke-PrinterDiagnosticWorker', 'Set-PrinterDiagnosticFailure', 'Complete-PrinterDiagnosticOperation', 'Start-PrinterDiagnosticOperation', 'Restart-RemotePrintSpooler', 'Start-SelectedPrinterDiagnostic')) {
        . ([scriptblock]::Create((Get-TestFunction $name)))
    }
    function Set-FooterStatus { param($Message) $FooterStatusText.Text = $Message }
    function Write-Log {
        param($Message, $Level = 'INFO')
        Assert-Test ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $uiThread) 'Logs must stay on the dispatcher.'
        $probe.Logs += $Message
    }
    function Show-PrinterDiagnosticMessage {
        param($Message, $Title, $Buttons = 'OK', $Icon = 'Information')
        Assert-Test ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $uiThread) 'Dialogs must stay on the dispatcher.'
        $probe.Messages += $Message
        if ($Buttons -eq 'YesNo') {
            Assert-Test ($script:PrinterWritePending -and $Message -like '*target.example.invalid*active print jobs*Windows Settings*') 'Restart confirmation must own pending write and identify target/impact.'
            Restart-RemotePrintSpooler; Start-SelectedPrinterDiagnostic
            if ($Mode -eq 'Declined') { return [Windows.MessageBoxResult]::No }
            if ($Mode -eq 'StaleConfirm') { $global:CurrentDevice.Name = 'changed.example.invalid' }
            if ($Mode -eq 'CloseConfirm') { $window.Close(); Assert-Test (-not $script:PrinterWindowClosed) 'Closing during restart confirmation must be blocked.' }
            return [Windows.MessageBoxResult]::Yes
        }
        Assert-Test ($InventoryProgress.Visibility -eq [Windows.Visibility]::Collapsed) 'Progress must disappear before every result/failure dialog.'
        if ($Action -eq 'RestartSpooler' -and $shared.Started) { Assert-Test $script:PrinterWritePending 'Submitted restart must retain ownership through its result dialog.' }
        return [Windows.MessageBoxResult]::OK
    }
    function Get-CurrentDeviceCredential {
        Assert-Test ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $uiThread) 'Credentials must be acquired on the dispatcher.'
        $probe.Prompts++
        if ($Mode -eq 'Cancelled') { throw [OperationCanceledException]::new('Synthetic credential cancellation.') }
        if ($Mode -eq 'MissingCredential') { return }
        if ($Mode -eq 'StaleCredential') { $global:CurrentDevice.Name = 'changed.example.invalid' }
        if ($Mode -eq 'StaleRowCredential') { $row.PortIPAddress = '192.0.2.99' }
        if ($Mode -eq 'CloseCredential') {
            $window.Close()
            Assert-Test ($script:PrinterWindowClosed -eq ($Action -eq 'Diagnostic')) 'Credential prompt must protect restart closure and permit read-only closure.'
        }
        [pscredential]::new('example.invalid\fixture', [Security.SecureString]::new())
    }
    $workerText = ${function:Invoke-PrinterDiagnosticWorker}.ToString()
    function Start-SupportToolsBackgroundRead {
        param($Dispatcher, $State, $Worker, $Arguments, $Context, $OnSuccess, $OnError, $OnProgress, $OnFinished)
        $Arguments[0].InventoryModule = $inventoryFixture
        $Arguments[0].DiagnosticModule = if ($Mode -eq 'ModuleFailure') { Join-Path $fixtureRoot 'missing.psm1' } else { $diagnosticFixture }
        $Arguments[0].Fixture = $shared
        $script:lastRequest = $Arguments[0]
        $fixtureWorker = [scriptblock]::Create("param(`$Request, `$Progress)`n`$global:DiagnosticTestFixture = `$Request.Fixture`n& { $workerText } `$Request `$Progress")
        SupportTools.Background\Start-SupportToolsBackgroundRead -Dispatcher $Dispatcher -State $State -Worker $fixtureWorker -Arguments $Arguments -Context $Context -OnSuccess $OnSuccess -OnError $OnError -OnProgress $OnProgress -OnFinished $OnFinished
    }
    . ([scriptblock]::Create((Get-TestStatement '$window.Add_Closing(')))
    Update-ActionButtons
    if ($Action -eq 'Diagnostic' -and $Mode -notin @('MissingDevice', 'NoSelection', 'Wsd')) { Assert-Test $TestSelectedPrinterButton.IsEnabled 'Read-only diagnostic must remain enabled without confirmed write privileges.' }
    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(20)
    $tick = [EventHandler]{ $probe.Ticks++ }.GetNewClosure()
    $timer.Add_Tick($tick); $timer.Start()
    try {
        if ($Action -eq 'RestartSpooler') { Restart-RemotePrintSpooler } else { Start-SelectedPrinterDiagnostic }
        $noStart = $Mode -in @('MissingDevice', 'Cancelled', 'MissingCredential', 'StaleCredential', 'StaleRowCredential') -or ($Action -eq 'RestartSpooler' -and $Mode -in @('Local', 'NoInventory', 'Declined', 'StaleConfirm')) -or ($Action -eq 'Diagnostic' -and $Mode -in @('NoSelection', 'Wsd', 'CloseCredential'))
        if ($noStart) {
            Assert-Test (-not $script:PrinterReadState.Operation -and -not $script:PrinterWriteState.Operation -and $shared.Calls -eq 0) 'Rejected/cancelled/stale input must not submit endpoint commands.'
            Assert-Test ((-not $global:IsBusy -or $script:PrinterWindowClosed) -and -not $script:PrinterWritePending) 'Pre-submission paths must restore ownership or finish closing the read-only window.'
            Assert-Test (($probe.Messages -join ' ') -notlike '*restart may already have occurred*') 'Unsubmitted restart must not imply endpoint mutation.'
            return
        }
        $state = if ($Action -eq 'RestartSpooler') { $script:PrinterWriteState } else { $script:PrinterReadState }
        $operation = $state.Operation
        if ($Mode -eq 'ModuleFailure') {
            Wait-TestDispatcher { -not $state.Operation }
            Assert-Test ($shared.Calls -eq 0 -and -not $global:IsBusy -and $null -eq $script:lastRequest.Credential) 'Module failure must report error and release credentials/ownership.'
            return
        }
        Wait-TestDispatcher { $shared.Started -and $probe.Ticks -ge 3 }
        Assert-Test ($global:IsBusy -and $InventoryProgress.Visibility -eq [Windows.Visibility]::Visible) 'Background operation must own busy/progress state.'
        Assert-Test ($shared.Thread -ne $uiThread -and $probe.Ticks -ge 3) 'Endpoint scripts must execute outside the responsive dispatcher.'
        Assert-Test (-not $SearchDeviceButton.IsEnabled -and -not $TestSelectedPrinterButton.IsEnabled -and -not $UpdateIpPortButton.IsEnabled) 'Conflicting actions must stay disabled while operation runs.'
        Restart-RemotePrintSpooler; Start-SelectedPrinterDiagnostic
        Assert-Test ($shared.Calls -eq 1) 'Duplicate requests must not submit another operation.'
        if ($Action -eq 'RestartSpooler') {
            $window.Close()
            Assert-Test (-not $script:PrinterWindowClosed -and $script:PrinterWritePending -and [object]::ReferenceEquals($state.Operation, $operation)) 'Close must not cancel a submitted service restart.'
            Assert-Test (-not $ExitButton.IsEnabled) 'Restart must disable Exit until result handling completes.'
        }
        else { Assert-Test $ExitButton.IsEnabled 'Read-only diagnostics must allow normal close/cancellation.' }
        if ($Mode -eq 'CloseRead') {
            $messages = $probe.Messages.Count; $logs = $probe.Logs.Count
            $window.Close()
            Assert-Test ($script:PrinterWindowClosed -and -not $state.Operation) 'Normal close must detach a read operation immediately.'
            Wait-TestDispatcher { $shared.Finally -eq 1 -and $operation.Lease.IsReleased }
            Assert-Test ($shared.Removed -eq $shared.Sessions -and $null -eq $script:lastRequest.Credential) 'Read cancellation must release sessions, request credentials and runspace lease.'
            Assert-Test ($probe.Messages.Count -eq $messages -and $probe.Logs.Count -eq $logs) 'Cancelled reads must not dispatch late UI results.'
            return
        }
        if ($Mode -eq 'StaleResult') { $global:CurrentDevice = [pscustomobject]@{ Name = 'other.example.invalid'; IsLocal = $false } }
        if ($Mode -eq 'StaleSelection') { $InventoryGrid.SelectedItem = $null }
        $shared.Gate = $true
        Wait-TestDispatcher { -not $state.Operation }
        Assert-Test ($operation.Lease.IsReleased -and $shared.Finally -eq 1 -and $shared.Removed -eq $shared.Sessions) 'Completion/failure must release endpoint and background resources.'
        Assert-Test ($null -eq $script:lastRequest.Credential -and -not $global:IsBusy -and -not $script:PrinterWritePending) 'Completion must release credentials and busy/write ownership.'
        Assert-Test ($InventoryProgress.Visibility -eq [Windows.Visibility]::Collapsed) 'Progress must remain hidden after completion.'
        Assert-Test ($script:lastRequest.Device.Name -eq 'target.example.invalid') 'Captured target must remain stable after submission.'
        if ($Mode -in @('StaleResult', 'StaleSelection')) {
            Assert-Test ($probe.Messages.Count -eq $(if ($Action -eq 'RestartSpooler') { 1 } else { 0 })) 'Stale results must not show a success/failure dialog for a different target or selection.'
        }
        elseif ($Mode -in @('Failure', 'NotRunning')) {
            Assert-Test ($probe.Messages[-1] -like '*Synthetic*' -or $probe.Messages[-1] -like '*not confirmed*') 'Actual endpoint failure/non-running service must not claim success.'
            if ($Action -eq 'RestartSpooler') { Assert-Test ($probe.Messages[-1] -like '*restart may already have occurred*') 'Submitted restart failure must explain unconfirmed mutation.' }
        }
        elseif ($Action -eq 'RestartSpooler') {
            Assert-Test ($shared.Restarts -eq 1 -and $shared.Settings -eq 1 -and $probe.Messages[-1] -like '*Spooler is Running*') 'Restart success requires actual service command, Settings closure and verified result.'
        }
        else {
            Assert-Test ($probe.Messages[-1] -like '*Probe origin*target.example.invalid*Unsupported*does not verify physical printing*') 'Diagnostic must disclose origin, unsupported metadata and limits of connection testing.'
            Assert-Test ($shared.Restarts -eq 0 -and $shared.Settings -eq 0) 'Read-only worker must not call mutation commands.'
            if ($Mode -eq 'Local') { Assert-Test ($probe.Prompts -eq 0 -and $shared.Sessions -eq 0) 'Local read must skip credentials and remote transport.' }
        }
        $window.Close(); Assert-Test $script:PrinterWindowClosed 'Close must work after operation completion.'
    }
    finally {
        $shared.Gate = $true
        if ($script:PrinterReadState.Operation -or $script:PrinterWriteState.Operation) { Wait-TestDispatcher { -not $script:PrinterReadState.Operation -and -not $script:PrinterWriteState.Operation } }
        $timer.Stop(); $timer.Remove_Tick($tick); $script:PrinterWritePending = $false; $window.Close()
    }
}
foreach ($mode in @('Success', 'Declined', 'Cancelled', 'MissingCredential', 'MissingDevice', 'NoInventory', 'Local', 'StaleConfirm', 'StaleCredential', 'CloseConfirm', 'CloseCredential', 'StaleResult', 'Failure', 'NotRunning', 'ModuleFailure')) { Test-DiagnosticGuiCase RestartSpooler $mode }
foreach ($mode in @('Success', 'Local', 'Cancelled', 'MissingCredential', 'MissingDevice', 'NoSelection', 'Wsd', 'StaleCredential', 'StaleRowCredential', 'CloseCredential', 'StaleResult', 'StaleSelection', 'Failure', 'CloseRead', 'ModuleFailure')) { Test-DiagnosticGuiCase Diagnostic $mode }
'PASS: actual WPF handlers/workers, UI credentials, confirmation, background progress, duplicates, stale results, independent privilege, protected restart close and asynchronous read cancellation.'

function Test-LayoutAndBindings {
    . ([scriptblock]::Create((Get-TestStatement '[xml]$xaml =')))
    $reader = New-Object Xml.XmlNodeReader $xaml
    $window = [Windows.Markup.XamlReader]::Load($reader)
    $TestSelectedPrinterButton = $window.FindName('TestSelectedPrinterButton')
    $RestartSpoolerButton = $window.FindName('RestartSpoolerButton')
    $clicked = @{ Restart = 0; Diagnostic = 0 }
    function Restart-RemotePrintSpooler { $clicked.Restart++ }
    function Start-SelectedPrinterDiagnostic { $clicked.Diagnostic++ }
    . ([scriptblock]::Create((Get-TestStatement 'if ($RestartSpoolerButton)')))
    . ([scriptblock]::Create((Get-TestStatement 'if ($TestSelectedPrinterButton)')))
    $RestartSpoolerButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    $TestSelectedPrinterButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    Assert-Test ($clicked.Restart -eq 1 -and $clicked.Diagnostic -eq 1) 'Production click bindings must invoke their background starters.'
    $panel = $TestSelectedPrinterButton.Parent
    $panel.Measure([Windows.Size]::new(1040, [double]::PositiveInfinity))
    Assert-Test ($panel.DesiredSize.Width -le 1040) 'Selected-printer actions must wrap within the existing minimum-width inventory panel.'
    Assert-Test ($TestSelectedPrinterButton.ToolTip -like '*target computer*No print data*') 'Diagnostic tooltip must disclose origin and read-only behavior.'
    $window.Close()
}
Test-LayoutAndBindings
'PASS: actual button bindings and selected-printer action-row fit without adding a tab.'
"PASS: $script:assertions offline printer diagnostics assertions in PowerShell $($PSVersionTable.PSVersion)."
