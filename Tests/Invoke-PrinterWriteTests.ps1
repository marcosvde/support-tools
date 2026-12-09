#requires -Version 5.1
[CmdletBinding()]
param()

# Actual transports, runspaces and WPF handlers; all endpoint commands are fixtures.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName System.Windows.Forms
$root = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'Core\SupportTools.Background.psm1') -Force -ErrorAction Stop
$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'PrinterManagement\PrinterManagement_Remote_GUI.ps1'), [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors.Message -join '; ') }
$script:assertions = 0
function Assert-Test {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
    $script:assertions++
}
function Get-TestFunction {
    param([string]$Name)
    $node = $ast.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $Name }, $true)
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
    if (-not (& $Until)) { throw ("Timed out waiting for fixture {0}/{1}. Started={2}; Calls={3}; Busy={4}; State={5}; Messages={6}; Logs={7}" -f $Action, $Mode, $shared.Started, $shared.Calls, $global:IsBusy, [bool]$script:PrinterWriteState.Operation, ($probe.Messages -join ' || '), ($probe.Logs -join ' || ')) }
}

function Test-TransportCase {
    param([string]$Mode, [string]$Action = 'RemovePrinter')
    . ([scriptblock]::Create((Get-TestFunction 'Invoke-PrinterActionTransport')))
    $probe = @{ Calls = @(); Logs = @(); Statuses = @(); Admin = $Mode -ne 'LocalDenied' }
    $global:CurrentDevice = [pscustomobject]@{ Name = 'wrong.example.invalid'; IsLocal = $false }
    function Test-RunningAsAdministrator { $probe.Admin }
    function Invoke-LocalPrinterAction { param($Action, $Arguments) $probe.Calls += 'Local'; [pscustomobject]@{ Method = 'Local'; Result = [pscustomobject]@{ PrinterName = $Arguments[0] } } }
    function Invoke-PrinterActionViaPSSession {
        param($Device, $Credential, $Action, $Arguments)
        Assert-Test ($Device.Name -eq 'target.example.invalid') 'Transport must use its explicit target rather than UI globals.'
        Assert-Test ($Credential.UserName -eq 'example.invalid\fixture') 'Transport must use its captured credential.'
        $probe.Calls += 'WinRM'
        if ($Mode -ne 'WinRM') { throw 'Synthetic WinRM failure.' }
        [pscustomobject]@{ Method = 'WinRM'; Result = [pscustomobject]@{ PrinterName = $Arguments[0] } }
    }
    function Invoke-PrinterRemoveViaScheduledTask {
        param($Device, $Credential, $PrinterName)
        $probe.Calls += 'Task'
        if ($Mode -ne 'Task') { throw 'Synthetic task failure.' }
        [pscustomobject]@{ Method = 'Task'; Result = [pscustomobject]@{ PrinterName = $PrinterName } }
    }
    function Invoke-PrinterActionViaCim {
        param($Device, $Credential, $Action, $Arguments)
        $probe.Calls += 'CIM'
        if ($Mode -ne 'CIM') { throw 'Synthetic CIM failure.' }
        [pscustomobject]@{ Method = 'CIM'; Result = [pscustomobject]@{ PrinterName = $Arguments[0] } }
    }
    function Test-AdminShareAccess { param($Device, $Credential) $probe.Calls += 'Share'; [pscustomobject]@{ Success = $false; Category = 'Unconfirmed'; FriendlyError = 'Synthetic share failure.' } }
    function Get-FriendlyRemoteError { param($Message) $Message }
    $device = [pscustomobject]@{ Name = 'target.example.invalid'; IsLocal = $Mode -like 'Local*' }
    $credential = [pscredential]::new('example.invalid\fixture', [Security.SecureString]::new())
    $status = @{ DirectRemoteWriteStatus = 'Not tested'; ScheduledTaskWriteStatus = 'Not tested'; RemoteWriteActionsAvailable = $false }
    $failed = $false
    try {
        $result = Invoke-PrinterActionTransport -Device $device -Credential $credential -Action $Action -Arguments @('Fixture printer', 'old-port', '192.0.2.2') -Status $status -LogAction { param($Message, $Level) $probe.Logs += $Message } -OnStatus { param($Status) $probe.Statuses += $Status.DirectRemoteWriteStatus }
    }
    catch { $failed = $true; $failure = $_.Exception.Message }
    if ($Mode -eq 'LocalDenied') {
        Assert-Test ($failed -and $probe.Calls.Count -eq 0) 'Unelevated local changes must fail before any printer or network command.'
    }
    elseif ($Mode -eq 'Local') {
        Assert-Test (-not $failed -and ($probe.Calls -join ',') -eq 'Local') 'Local mode must skip remote transports.'
    }
    elseif ($Mode -eq 'Failure') {
        Assert-Test ($failed -and $failure -like '*Remote write action failed*') 'Exhausted transports must report a failure.'
        Assert-Test (($probe.Calls -join ',') -eq $(if ($Action -eq 'RemovePrinter') { 'WinRM,Task,CIM,Share' } else { 'WinRM,CIM,Share' })) 'Fallback failure order must remain unchanged.'
        Assert-Test (-not $status.RemoteWriteActionsAvailable) 'Exhausted transports must not claim confirmed writes.'
    }
    else {
        Assert-Test (-not $failed -and $result.Method -eq $Mode) 'Successful fallback must retain its channel.'
        $expected = if ($Mode -eq 'WinRM') { 'WinRM' } elseif ($Mode -eq 'Task') { 'WinRM,Task' } elseif ($Action -eq 'RemovePrinter') { 'WinRM,Task,CIM' } else { 'WinRM,CIM' }
        Assert-Test (($probe.Calls -join ',') -eq $expected) 'Successful fallback must stop at the working channel.'
        Assert-Test $status.RemoteWriteActionsAvailable 'Successful remote writes must update captured channel status.'
        Assert-Test ($probe.Statuses.Count -gt 0) 'Remote channel progress must be published.'
    }
}
foreach ($mode in @('Local', 'LocalDenied', 'WinRM', 'Task', 'CIM', 'Failure')) { Test-TransportCase $mode }
foreach ($mode in @('WinRM', 'CIM', 'Failure')) { Test-TransportCase $mode UpdateIp }
'PASS: actual transport orchestration, explicit target/credential, local elevation and preserved fallback order.'

function Test-NativePrinterCase {
    param([string]$Channel, [string]$Action, [string]$Mode)
    $name = if ($Channel -eq 'WinRM') { 'Invoke-PrinterActionViaPSSession' } elseif ($Channel -eq 'CIM') { 'Invoke-PrinterActionViaCim' } else { 'Invoke-LocalPrinterAction' }
    . ([scriptblock]::Create((Get-TestFunction $name)))
    $fixture = @{ Exists = $true; Port = 'old-port'; SessionRemoved = 0; CimRemoved = 0; CreatedPorts = 0; Sets = 0; Removes = 0; Starts = 0 }
    function Import-Module { param($Name, $ErrorAction) }
    function New-PrinterPSSession { param($Device, $Credential) [pscustomobject]@{ Fixture = $true } }
    function New-PrinterCimSession { param($Device, $Credential) [pscustomobject]@{ Fixture = $true } }
    function Remove-PSSession { param($Session) $fixture.SessionRemoved++ }
    function Remove-CimSession { param($CimSession, $ErrorAction) $fixture.CimRemoved++ }
    function Invoke-Command { param($Session, $ScriptBlock, $ArgumentList, $ErrorAction) & $ScriptBlock @ArgumentList }
    function Get-Service { param($Name, $ErrorAction) [pscustomobject]@{ Status = 'Running' } }
    function Start-Service { param($Name, $ErrorAction) $fixture.Starts++ }
    function whoami { param([Parameter(ValueFromRemainingArguments)]$Rest) 'Fixture identity' }
    function Get-Printer {
        param($Name, $CimSession, $ErrorAction)
        if ($Mode -eq 'Missing' -and $fixture.Sets -eq 0 -and $fixture.Removes -eq 0) { throw 'Synthetic missing printer.' }
        if (-not $fixture.Exists) { return }
        $port = if ($Mode -eq 'StalePort' -and $fixture.Sets -eq 0) { 'changed-port' } else { $fixture.Port }
        [pscustomobject]@{ Name = $Name; PortName = $port; DriverName = 'Fixture driver'; Type = 'Local'; Shared = $false; Published = $false }
    }
    function Get-PrinterPort {
        param($Name, $CimSession, $ErrorAction)
        if ($Mode -eq 'PortConflict') { [pscustomobject]@{ Name = $Name; PrinterHostAddress = '192.0.2.99' } }
    }
    function Add-PrinterPort { param($Name, $PrinterHostAddress, $CimSession, $ErrorAction) $fixture.CreatedPorts++ }
    function Set-Printer {
        param($Name, $PortName, $CimSession, $ErrorAction)
        $fixture.Sets++
        if ($Mode -eq 'Partial') { throw 'Synthetic failure after port creation.' }
        if ($Mode -ne 'Verification') { $fixture.Port = $PortName }
    }
    function Remove-Printer {
        param($Name, $CimSession, $ErrorAction)
        $fixture.Removes++
        if ($Mode -eq 'Denied') { throw [UnauthorizedAccessException]::new('Synthetic printer denial.') }
        if ($Mode -ne 'Verification') { $fixture.Exists = $false }
    }
    $parameters = @{ Action = $Action; Arguments = @('Fixture printer', 'old-port', '192.0.2.2') }
    if ($Channel -ne 'Local') { $parameters.Device = [pscustomobject]@{ Name = 'target.example.invalid' }; $parameters.Credential = [pscredential]::Empty }
    $failed = $false
    try { $result = & $name @parameters } catch { $failed = $true }
    Assert-Test ($failed -eq ($Mode -ne 'Success')) 'Native action must report denial, stale input, partial or unverified changes as failure.'
    Assert-Test ($fixture.SessionRemoved -eq $(if ($Channel -eq 'WinRM') { 1 } else { 0 })) 'Actual WinRM transport must release its session on every result.'
    Assert-Test ($fixture.CimRemoved -eq $(if ($Channel -eq 'CIM') { 1 } else { 0 })) 'Actual CIM transport must release its session on every result.'
    if ($Mode -in @('Missing', 'StalePort', 'PortConflict')) { Assert-Test ($fixture.CreatedPorts -eq 0 -and $fixture.Sets -eq 0 -and $fixture.Removes -eq 0) 'Rejected native inputs must not mutate printers or ports.' }
    if ($Mode -eq 'Partial') { Assert-Test ($fixture.CreatedPorts -eq 1 -and $fixture.Sets -eq 1) 'Partial action failure must remain distinguishable from no change.' }
    if ($Mode -eq 'Success') { Assert-Test ($result.Result.Status -eq $(if ($Action -eq 'UpdateIp') { 'Updated' } else { 'Removed' })) 'Successful native action must verify its final state.' }
}
foreach ($channel in @('WinRM', 'CIM', 'Local')) {
    foreach ($mode in @('Success', 'Missing', 'StalePort', 'PortConflict', 'Partial', 'Verification')) { Test-NativePrinterCase $channel UpdateIp $mode }
    foreach ($mode in @('Success', 'Missing', 'Denied', 'Verification')) { Test-NativePrinterCase $channel RemovePrinter $mode }
}
'PASS: actual local/WinRM/CIM action scripts, stale ports, conflicts, partial changes, denied writes, final-state verification and session cleanup.'

$fixtureRoot = Join-Path $root ('tmp\printer-write-tests\' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $fixtureRoot -Force
$modulePath = Join-Path $fixtureRoot 'FixtureInventory.psm1'
@'
function Get-FriendlyRemoteError { param($Message) $Message }
function Test-AdminShareAccess { param($Device, $Credential) [pscustomobject]@{ Success = $false; Category = 'Unconfirmed'; FriendlyError = 'Synthetic share failure.' } }
Export-ModuleMember -Function Get-FriendlyRemoteError, Test-AdminShareAccess
'@ | Set-Content -LiteralPath $modulePath -Encoding UTF8

function Test-WriteGuiCase {
    param([string]$Action, [string]$Mode)
    $ToolRoot = $root
    . ([scriptblock]::Create((Get-TestStatement '[xml]$xaml =')))
    $reader = New-Object Xml.XmlNodeReader $xaml
    $window = [Windows.Markup.XamlReader]::Load($reader)
    foreach ($node in $xaml.SelectNodes('//*[@Name]')) { Set-Variable -Name $node.Name -Value $window.FindName($node.Name) }
    $script:PrinterReadState = @{ Operation = $null }
    $script:PrinterWriteState = @{ Operation = $null }
    $script:PrinterWritePending = $false
    $script:PrinterWindowClosed = $false
    $global:CurrentDevice = [pscustomobject]@{ Name = 'target.example.invalid'; IsLocal = $Mode -in @('Local', 'LocalDenied'); IsIntuneOnly = $false }
    $global:CurrentLocalCredential = $null
    $global:IsBusy = $false
    $global:RemoteWriteActionsAvailable = $true
    $global:DirectRemoteWriteStatus = 'Not tested'
    $global:ScheduledTaskWriteStatus = 'Not tested'
    $global:LastInventoryMethod = 'Fixture inventory'
    $global:LastConnectWiseRemoveCommand = ''; $global:LastConnectWiseUpdateIpCommand = ''
    $uiThread = [Threading.Thread]::CurrentThread.ManagedThreadId
    $probe = @{ Messages = @(); Logs = @(); Refresh = 0; Prompts = 0; UiTicks = 0; SummaryUpdates = 0; CredentialThread = 0; BusyAtMessage = $false }
    $shared = [hashtable]::Synchronized(@{ Started = $false; Calls = 0; Finally = 0; Gate = $false; WorkerThread = 0; Mode = $Mode; Device = ''; Printer = ''; Port = ''; Credential = '' })
    $row = [pscustomobject]@{ PrinterName = 'Fixture printer'; PortName = 'old-port'; PortIPAddress = '192.0.2.1'; DriverName = 'Fixture driver'; Default = 'True'; CatalogPrinter = 'Catalog fixture'; CatalogIP = '192.0.2.2' }
    $originalRow = $row
    $InventoryGrid.ItemsSource = [Collections.ObjectModel.ObservableCollection[object]]::new()
    $InventoryGrid.ItemsSource.Add($row); $InventoryGrid.SelectedItem = $row
    if ($Mode -eq 'MissingDevice') { $global:CurrentDevice = $null }
    if ($Mode -eq 'InvalidName') { $row.PrinterName = '' }
    if ($Mode -eq 'NoSelection') { $InventoryGrid.SelectedItem = $null }
    foreach ($name in @('Set-Busy', 'Update-ActionButtons', 'Test-PrinterRowIsTcpIp', 'Test-IPv4Address', 'Get-ObjectValue', 'Test-PrinterInventoryTarget', 'New-PrinterActionContext', 'Test-PrinterActionInput', 'Set-PrinterActionStatus', 'Get-PrinterWriteFunctionSources', 'Invoke-PrinterWriteWorker', 'Set-PrinterWriteFailure', 'Complete-PrinterWrite', 'Start-PrinterWrite', 'Start-UpdateIpPort', 'Start-RemoveSelectedPrinter', 'Invoke-PrinterActionTransport', 'Invoke-PrinterActionViaPSSession', 'Invoke-PrinterRemoveViaScheduledTask', 'Invoke-PrinterActionViaCim', 'Invoke-LocalPrinterAction', 'Test-RunningAsAdministrator')) {
        $text = (Get-TestFunction $name).Replace('[System.Windows.MessageBox]::Show(', 'Show-TestMessage -Values @(')
        . ([scriptblock]::Create($text))
    }
    function Show-TestMessage {
        param([object[]]$Values)
        $probe.Messages += ($Values -join ' | ')
        Assert-Test ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $uiThread) 'Confirmation/result dialogs must remain on the dispatcher.'
        if ($Values -contains 'YesNo') {
            if ($Mode -eq 'Declined') { return [Windows.MessageBoxResult]::No }
            if ($Mode -eq 'StaleConfirm') { $global:CurrentDevice = [pscustomobject]@{ Name = 'other.example.invalid'; IsLocal = $false } }
            if ($Mode -eq 'DuplicateConfirm') { Start-RemoveSelectedPrinter; Start-UpdateIpPort }
            if ($Mode -eq 'CloseConfirm') {
                $window.Close()
                Assert-Test (-not $script:PrinterWindowClosed -and $script:PrinterWritePending) 'Closing during confirmation must leave the pending operation owned by the UI.'
            }
            return [Windows.MessageBoxResult]::Yes
        }
        Assert-Test ($InventoryProgress.Visibility -eq [Windows.Visibility]::Collapsed) 'Progress must disappear before result/error dialogs.'
        if ($Values -contains 'Information') { $probe.BusyAtMessage = $global:IsBusy; Assert-Test $script:PrinterWritePending 'Success dialogs must retain write ownership until finished.' }
        return [Windows.MessageBoxResult]::OK
    }
    function Set-FooterStatus { param($Message) $FooterStatusText.Text = $Message }
    function Set-RemoteAccessSummary { param($BaseText, $InventoryStatus) $probe.SummaryUpdates++; Assert-Test ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $uiThread) 'Channel summary must update only on the dispatcher.' }
    function Write-Log { param($Message, $Level = 'INFO') $probe.Logs += $Message; Assert-Test ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $uiThread) 'Logs must update only on the dispatcher.' }
    function Write-RemoteActionDebugLog { param($Debug) }
    function Start-InventoryLoad { $probe.Refresh++; Assert-Test (-not $global:IsBusy -and -not $script:PrinterWritePending -and -not $script:PrinterWriteState.Operation) 'Refresh must start after write ownership is released.' }
    function Test-RunningAsAdministrator { $Mode -ne 'LocalDenied' }
    function Show-UpdateIpPortDialog {
        param($Row)
        Assert-Test ($Row.CatalogPrinter -eq 'Catalog fixture' -and $Row.CatalogIP -eq '192.0.2.2') 'Captured rows must preserve catalog display and suggested-IP input.'
        if ($Mode -eq 'NoIp') { return }
        if ($Mode -eq 'SameIp') { return '192.0.2.1' }
        if ($Mode -eq 'StaleInput') { $originalRow.PortName = 'modified-port' }
        return '192.0.2.2'
    }
    function Get-CurrentDeviceCredential {
        $probe.Prompts++; $probe.CredentialThread = [Threading.Thread]::CurrentThread.ManagedThreadId
        if ($Mode -eq 'CloseCredential') {
            $window.Close()
            Start-RemoveSelectedPrinter; Start-UpdateIpPort
            Assert-Test (-not $script:PrinterWindowClosed -and $script:PrinterWritePending) 'Close/duplicate events during sign-in must retain dispatcher ownership.'
        }
        if ($Mode -eq 'Cancelled') { throw [OperationCanceledException]::new('Synthetic credential cancellation.') }
        if ($Mode -eq 'MissingCredential') { return }
        if ($Mode -eq 'StaleCredential') { $global:CurrentDevice.Name = 'changed.example.invalid' }
        [pscredential]::new('example.invalid\fixture', [Security.SecureString]::new())
    }
    function Get-ConnectWiseRemovePrinterCommand { param($Printer) "Fixture removal for $($Printer.PrinterName)" }
    function Get-ConnectWiseUpdateIpCommand { param($PrinterName, $ExpectedPort, $NewIp) "Fixture update for $PrinterName / $ExpectedPort / $NewIp" }
    $originalSources = Get-PrinterWriteFunctionSources
    $originalSources['Invoke-PrinterActionViaPSSession'] = @'
param($Device, $Credential, $Action, $Arguments)
$fixture = $Request.Fixture
$fixture.Calls++; $fixture.Started = $true; $fixture.WorkerThread = [Threading.Thread]::CurrentThread.ManagedThreadId
$fixture.Device = $Device.Name; $fixture.Printer = $Arguments[0]; $fixture.Credential = $Credential.UserName
try {
    while (-not $fixture.Gate) { Start-Sleep -Milliseconds 15 }
    if ($fixture.Mode -eq 'Failure') { throw 'Synthetic remote write failure after submission.' }
    $status = if ($Action -eq 'RemovePrinter') { 'Removed' } else { 'Updated' }
    $name = if ($fixture.Mode -eq 'WrongPrinter') { 'Different printer' } else { $Arguments[0] }
    $port = if ($fixture.Mode -eq 'WrongPort') { 'unexpected-port' } else { $Arguments[2] }
    [pscustomobject]@{ Method = 'WinRM / Fixture'; Result = [pscustomobject]@{ PrinterName = $name; OldPort = $Arguments[1]; NewPort = $port; Status = $status } }
}
finally { $fixture.Finally++ }
'@
    $originalSources['Invoke-PrinterRemoveViaScheduledTask'] = 'param($Device, $Credential, $PrinterName) throw ''Synthetic task failure.'''
    $originalSources['Invoke-PrinterActionViaCim'] = 'param($Device, $Credential, $Action, $Arguments) throw ''Synthetic CIM failure.'''
    $originalSources['Invoke-LocalPrinterAction'] = @'
param($Action, $Arguments)
$fixture = $Request.Fixture
$fixture.Calls++; $fixture.Started = $true; $fixture.WorkerThread = [Threading.Thread]::CurrentThread.ManagedThreadId
try {
    while (-not $fixture.Gate) { Start-Sleep -Milliseconds 15 }
    [pscustomobject]@{ Method = 'Local Fixture'; Result = [pscustomobject]@{ PrinterName = $Arguments[0]; NewPort = $Arguments[2]; Status = $(if ($Action -eq 'RemovePrinter') { 'Removed' } else { 'Updated' }) } }
}
finally { $fixture.Finally++ }
'@
    $originalSources['Test-RunningAsAdministrator'] = 'return $Request.Fixture.Mode -ne ''LocalDenied'''
    function Get-PrinterWriteFunctionSources { $originalSources }
    # Wrap only the environmental module path and test state; execute the actual worker/dispatcher helper.
    $actualWorker = ${function:Invoke-PrinterWriteWorker}.ToString()
    function Start-SupportToolsBackgroundRead {
        param($Dispatcher, $State, $Worker, $Arguments, $Context, $OnSuccess, $OnError, $OnProgress, $OnFinished)
        $Arguments[0].InventoryModule = if ($Mode -eq 'ModuleFailure') { Join-Path $fixtureRoot 'Missing.psm1' } else { $modulePath }
        $Arguments[0].Fixture = $shared
        $script:lastRequest = $Arguments[0]
        SupportTools.Background\Start-SupportToolsBackgroundRead -Dispatcher $Dispatcher -State $State -Worker ([scriptblock]::Create($actualWorker)) -Arguments $Arguments -Context $Context -OnSuccess $OnSuccess -OnError $OnError -OnProgress $OnProgress -OnFinished $OnFinished
    }
    . ([scriptblock]::Create((Get-TestStatement '$window.Add_Closing(')))
    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(20)
    $tick = [EventHandler]{ $probe.UiTicks++ }.GetNewClosure()
    $timer.Add_Tick($tick); $timer.Start()
    try {
        if ($Action -eq 'RemovePrinter') { Start-RemoveSelectedPrinter } else { Start-UpdateIpPort }
        $noStart = $Mode -in @('Declined', 'Cancelled', 'MissingCredential', 'StaleConfirm', 'StaleCredential', 'StaleInput', 'LocalDenied', 'NoIp', 'SameIp', 'MissingDevice', 'InvalidName', 'NoSelection')
        if ($noStart) {
            Assert-Test ($null -eq $script:PrinterWriteState.Operation -and $shared.Calls -eq 0) 'Declined, cancelled or stale input must not submit a write.'
            Assert-Test (-not $global:IsBusy -and -not $script:PrinterWritePending) 'Preparation failures must release busy/write ownership.'
            Assert-Test ($probe.Refresh -eq 0) 'Unsubmitted changes must not refresh as successful writes.'
            Assert-Test (($probe.Messages -join ' ') -notlike '*may already have been applied*') 'Pre-submission failures must not imply that a write was sent.'
            return
        }
        if ($Mode -eq 'ModuleFailure') {
            Wait-TestDispatcher { -not $script:PrinterWriteState.Operation }
            Assert-Test ($shared.Calls -eq 0 -and $null -eq $script:lastRequest.Credential -and -not $script:PrinterWritePending) 'Module startup failure must release credentials and busy ownership without an endpoint command.'
            Assert-Test ($probe.Refresh -eq 0 -and ($probe.Messages[-1] -like '*could not be confirmed*')) 'Worker startup failures must report an unconfirmed result rather than success.'
            return
        }
        $operation = $script:PrinterWriteState.Operation
        Wait-TestDispatcher { $shared.Started -and $probe.UiTicks -ge 5 }
        Assert-Test ($operation -and $global:IsBusy -and $script:PrinterWritePending) 'Submitted writes must own busy state until completion.'
        Assert-Test ($InventoryProgress.Visibility -eq [Windows.Visibility]::Visible) 'Progress must remain visible while the write runs.'
        Assert-Test (-not $ExitButton.IsEnabled -and -not $SearchDeviceButton.IsEnabled -and -not $RemoveSelectedPrinterButton.IsEnabled -and -not $UpdateIpPortButton.IsEnabled) 'Conflicting actions and Exit must be disabled while a write runs.'
        Assert-Test ($shared.WorkerThread -ne $uiThread -and $probe.UiTicks -ge 5) 'Actual writes must run outside the responsive dispatcher.'
        Start-RemoveSelectedPrinter; Start-UpdateIpPort
        Assert-Test ($shared.Calls -eq 1) 'Duplicate write requests must not start another action.'
        $window.Close()
        Assert-Test (-not $script:PrinterWindowClosed -and [object]::ReferenceEquals($script:PrinterWriteState.Operation, $operation)) 'Normal close must not cancel/dispose a submitted write.'
        Assert-Test ($FooterStatusText.Text -like '*does not undo*') 'Blocked close must explain that a submitted write is not undone.'
        if ($Mode -eq 'StaleResult') {
            $statusAtChange = $global:DirectRemoteWriteStatus
            $global:CurrentDevice = [pscustomobject]@{ Name = 'other.example.invalid'; IsLocal = $false }
        }
        $shared.Gate = $true
        Wait-TestDispatcher { -not $script:PrinterWriteState.Operation }
        Assert-Test ($operation.Lease.IsReleased -and $shared.Finally -eq 1) 'Completion must release worker resources and execute transport cleanup.'
        Assert-Test ($null -eq $script:lastRequest.Credential) 'Worker-owned credential references must be released.'
        Assert-Test (-not $global:IsBusy -and -not $script:PrinterWritePending -and $InventoryProgress.Visibility -eq [Windows.Visibility]::Collapsed) 'Completion must restore the UI and hide progress.'
        Assert-Test ($shared.Device -eq 'target.example.invalid' -or $Mode -eq 'Local') 'Submitted writes must retain the original target.'
        if ($Mode -eq 'StaleResult') {
            Assert-Test ($probe.Refresh -eq 0 -and $probe.Messages.Count -eq 1 -and $global:DirectRemoteWriteStatus -eq $statusAtChange) 'Stale results must not claim success or refresh a different target.'
        }
        elseif ($Mode -in @('Failure', 'WrongPrinter', 'WrongPort')) {
            Assert-Test ($probe.Refresh -eq 0 -and ($probe.Messages[-1] -like '*may already have been applied*')) 'Unconfirmed/invalid results must explain possible partial application rather than report success.'
            if ($Mode -eq 'Failure') { Assert-Test (($global:LastConnectWiseRemoveCommand + $global:LastConnectWiseUpdateIpCommand) -like '*Fixture*') 'Failure must generate fallback only from captured printer inputs.' }
        }
        else {
            Assert-Test ($probe.Refresh -eq 1 -and $probe.BusyAtMessage) 'Success must refresh once after the result dialog without releasing write ownership early.'
            Assert-Test (($probe.Logs -join ' ') -like $(if ($Action -eq 'UpdateIp') { '*Fixture printer:*->*192.0.2.2*' } else { '*Removed printer*Driver and port were not removed*' })) 'Success must preserve the printer/port details in activity logs.'
        }
        Assert-Test ($probe.CredentialThread -eq $uiThread -or $Mode -eq 'Local') 'Credentials must be acquired on the UI thread.'
        $window.Close()
        Assert-Test $script:PrinterWindowClosed 'Window closure must be permitted after write completion.'
    }
    finally {
        $shared.Gate = $true
        if ($script:PrinterWriteState.Operation) { Wait-TestDispatcher { -not $script:PrinterWriteState.Operation } }
        $timer.Stop(); $timer.Remove_Tick($tick)
        $script:PrinterWritePending = $false
        $window.Close()
    }
}
try {
    foreach ($action in @('RemovePrinter', 'UpdateIp')) {
        foreach ($mode in @('Success', 'Local', 'LocalDenied', 'Failure', 'WrongPrinter', 'Declined', 'Cancelled', 'MissingCredential', 'StaleConfirm', 'StaleCredential', 'StaleResult', 'DuplicateConfirm', 'CloseConfirm', 'CloseCredential', 'MissingDevice', 'InvalidName', 'NoSelection', 'ModuleFailure')) { Test-WriteGuiCase $action $mode }
    }
    foreach ($mode in @('NoIp', 'SameIp', 'StaleInput', 'WrongPort')) { Test-WriteGuiCase UpdateIp $mode }
    'PASS: actual GUI handlers/workers, responsive dispatcher, progress/dialog ordering, credentials, captured inputs, duplicates, failures, stale results and protected close.'
}
finally {
    $resolvedFixture = [IO.Path]::GetFullPath($fixtureRoot)
    $fixtureParent = [IO.Path]::GetFullPath((Join-Path $root 'tmp\printer-write-tests')) + [IO.Path]::DirectorySeparatorChar
    if (-not $resolvedFixture.StartsWith($fixtureParent, [StringComparison]::OrdinalIgnoreCase)) { throw 'Unsafe fixture cleanup path.' }
    Remove-Item -LiteralPath $resolvedFixture -Recurse -Force
}
"PASS: $script:assertions offline printer-write assertions in PowerShell $($PSVersionTable.PSVersion)."
