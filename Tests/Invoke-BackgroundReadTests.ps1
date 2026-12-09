#requires -Version 5.1
[CmdletBinding()]
param()

# Actual runspaces and WPF dispatchers; endpoints and credentials are fixtures.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Windows.Forms
$root = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'Core\SupportTools.Background.psm1') -Force -ErrorAction Stop
$script:assertions = 0
function Assert-Test {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
    $script:assertions++
}
function Wait-TestDispatcher {
    param([scriptblock]$Until, [int]$TimeoutMs = 6000)
    $frame = New-Object System.Windows.Threading.DispatcherFrame
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(15)
    $tick = [EventHandler]{
        if ((& $Until) -or $watch.ElapsedMilliseconds -gt $TimeoutMs) { $frame.Continue = $false }
    }.GetNewClosure()
    $timer.Add_Tick($tick)
    $timer.Start()
    try { [System.Windows.Threading.Dispatcher]::PushFrame($frame) }
    finally { $timer.Stop(); $timer.Remove_Tick($tick) }
    if (-not (& $Until)) { throw ("Timed out waiting for the fixture dispatcher. Ticks={0}; Progress={1}; Errors={2}; Failure={3}" -f $observed.UiTicks, $observed.Progress, $observed.Errors, $observed.Failure) }
}
$dispatcher = [System.Windows.Threading.Dispatcher]::CurrentDispatcher
$uiThread = [Threading.Thread]::CurrentThread.ManagedThreadId
$state = @{ Operation = $null }
$observed = @{ Success = 0; Errors = 0; Finished = 0; Progress = 0; UiTicks = 0; WrongThread = $false; Results = $null }
$pulse = New-Object System.Windows.Threading.DispatcherTimer
$pulse.Interval = [TimeSpan]::FromMilliseconds(20)
$pulse.Add_Tick({ $observed.UiTicks++ })
$pulse.Start()
try {
    $gate = [hashtable]::Synchronized(@{ Release = $false })
    $operation = Start-SupportToolsBackgroundRead -Dispatcher $dispatcher -State $state -Arguments @($gate) -Worker {
        param($Gate, $Progress)
        $Progress.Enqueue([pscustomobject]@{ Message = 'Fixture progress'; Level = 'INFO' })
        while (-not $Gate.Release) { Start-Sleep -Milliseconds 20 }
        [pscustomobject]@{ Value = 'fixture'; Thread = [Threading.Thread]::CurrentThread.ManagedThreadId }
    } -OnSuccess {
        param($Results, $Context)
        $observed.Success++; $observed.Results = $Results
        $observed.WrongThread = [Threading.Thread]::CurrentThread.ManagedThreadId -ne $uiThread
    } -OnError { param($Failure, $Context) $observed.Errors++; $observed.Failure = $Failure } `
      -OnProgress { param($Entry, $Context) $observed.Progress++; Assert-Test ($Entry.Message -eq 'Fixture progress') 'Progress data must arrive intact.'; Assert-Test ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $uiThread) 'Progress must execute on the UI thread.' } `
      -OnFinished { param($Context) $observed.Finished++ }
    $duplicate = $false
    try { $null = Start-SupportToolsBackgroundRead -Dispatcher $dispatcher -State $state -Worker {} -OnSuccess {} -OnError {} } catch { $duplicate = $true }
    Assert-Test $duplicate 'A duplicate read must be rejected.'
    Wait-TestDispatcher { $observed.UiTicks -ge 5 -and $observed.Progress -eq 1 }
    Assert-Test ($null -ne $state.Operation) 'UI ticks must occur while the worker is still running.'
    $gate.Release = $true
    Wait-TestDispatcher { $null -eq $state.Operation }
    Assert-Test ($observed.Success -eq 1 -and $observed.Errors -eq 0 -and $observed.Finished -eq 1) ("Success must complete once: {0}" -f $observed.Failure)
    Assert-Test ($observed.Progress -eq 1 -and $observed.UiTicks -ge 5) 'The dispatcher must remain active during work.'
    Assert-Test (-not $observed.WrongThread -and $observed.Results[0].Thread -ne $uiThread) 'Worker and UI callbacks must use different threads.'
    Assert-Test ($observed.Results[0].Value -eq 'fixture' -and $operation.Lease.IsReleased) 'Success must return data and release its runspace.'

    $operation = Start-SupportToolsBackgroundRead -Dispatcher $dispatcher -State $state -Worker { param($Progress) throw 'Synthetic read failure.' } `
        -OnSuccess { $observed.Success++ } -OnError { param($Failure, $Context) $observed.Errors++; $observed.Failure = $Failure; Assert-Test ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $uiThread) 'Failure must execute on the UI thread.' } -OnFinished { $observed.Finished++ }
    Wait-TestDispatcher { $null -eq $state.Operation }
    Assert-Test ($observed.Errors -eq 1 -and $observed.Finished -eq 2 -and $observed.Failure.Exception.Message -like '*Synthetic read failure*') 'Failure must be reported once with its cause.'
    Assert-Test $operation.Lease.IsReleased 'Failure must release its runspace.'

    $cleanup = [hashtable]::Synchronized(@{ Started = $false; Finally = $false })
    $operation = Start-SupportToolsBackgroundRead -Dispatcher $dispatcher -State $state -Arguments @($cleanup) -Worker {
        param($Cleanup, $Progress)
        try { $Cleanup.Started = $true; Start-Sleep -Seconds 30; 'late' }
        finally { $Cleanup.Finally = $true }
    } -OnSuccess { $observed.Success++ } -OnError { $observed.Errors++ } -OnFinished { $observed.Finished++ }
    Wait-TestDispatcher { $cleanup.Started }
    $watch = [Diagnostics.Stopwatch]::StartNew()
    Stop-SupportToolsBackgroundRead -State $state
    Assert-Test ($watch.ElapsedMilliseconds -lt 300 -and $null -eq $state.Operation) 'Cancellation must return promptly and clear the active read.'
    Stop-SupportToolsBackgroundRead -State $state
    Wait-TestDispatcher { $operation.Lease.IsReleased }
    Assert-Test $cleanup.Finally 'Cancellation must execute worker resource cleanup.'
    Assert-Test ($observed.Success -eq 1 -and $observed.Errors -eq 1 -and $observed.Finished -eq 2) 'Cancellation must suppress every UI callback.'
    Assert-Test ($null -eq $operation.Context -and $null -eq $operation.OnSuccess -and $null -eq $operation.OnProgress) 'Cancellation must detach UI references.'

    $callbackCase = @{ Errors = 0; Finished = 0 }
    $operation = Start-SupportToolsBackgroundRead -Dispatcher $dispatcher -State $state -Worker {
        param($Progress)
        $Progress.Enqueue('fixture')
        Start-Sleep -Seconds 30
    } -OnSuccess { throw 'Success must not execute after a progress failure.' } `
      -OnProgress { throw 'Synthetic progress callback failure.' } `
      -OnError { param($Failure, $Context) $callbackCase.Errors++; Assert-Test ($Failure.Exception.Message -like '*Synthetic progress callback failure*') 'Callback failures must preserve their cause.' } `
      -OnFinished { $callbackCase.Finished++ }
    Wait-TestDispatcher { $operation.Lease.IsReleased }
    Assert-Test ($null -eq $state.Operation -and $callbackCase.Errors -eq 1 -and $callbackCase.Finished -eq 1) 'A progress callback failure must cancel the read and restore the UI once.'

    $operation = Start-SupportToolsBackgroundRead -Dispatcher $dispatcher -State $state -Worker { param($Progress) 'fixture' } `
        -OnSuccess { $observed.Success++ } -OnError { $observed.Errors++ } -OnFinished { $observed.Finished++ }
    $operation.Timer.Stop()
    Wait-TestDispatcher { $operation.Lease.IsCompleted }
    Stop-SupportToolsBackgroundRead -State $state
    Wait-TestDispatcher { $operation.Lease.IsReleased }
    Assert-Test ($observed.Success -eq 1 -and $observed.Errors -eq 1 -and $observed.Finished -eq 2) 'Cancellation must suppress completed results awaiting the dispatcher.'
}
finally { Stop-SupportToolsBackgroundRead -State $state; $pulse.Stop() }
'PASS: actual runspaces, dispatcher responsiveness, result/error/progress ownership, duplicate protection and asynchronous cancellation.'

function Read-TestAst {
    param([string]$RelativePath)
    $tokens = $null; $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root $RelativePath), [ref]$tokens, [ref]$errors)
    Assert-Test ($errors.Count -eq 0) "$RelativePath must parse."
    return $ast
}
function Get-TestFunction {
    param($Ast, [string]$Name)
    $subject = $Ast.Find({ param($Node) $Node -is [Management.Automation.Language.FunctionDefinitionAst] -and $Node.Name -eq $Name }, $true)
    if (-not $subject) { throw "Missing test subject: $Name" }
    return $subject.Extent.Text
}
function Get-TestStatement {
    param($Ast, [string]$Prefix)
    $subject = @($Ast.EndBlock.Statements | Where-Object { $_.Extent.Text.StartsWith($Prefix) })
    if ($subject.Count -ne 1) { throw "Expected one statement: $Prefix" }
    return $subject[0].Extent.Text
}
$printerAst = Read-TestAst 'PrinterManagement\PrinterManagement_Remote_GUI.ps1'
$dashboardAst = Read-TestAst 'Start-dashboard.ps1'

function Invoke-InventoryModuleCase {
    param([string]$Mode)
    $slot = @{ Operation = $null }
    $fixture = [hashtable]::Synchronized(@{ Mode = $Mode; Started = $false; SessionRemoved = 0; CimRemoved = 0; Success = 0; Errors = 0; Result = $null })
    try {
        $operation = Start-SupportToolsBackgroundRead -Dispatcher $dispatcher -State $slot `
            -Arguments @((Join-Path $root 'Core\SupportTools.PrinterRemoteInventory.psm1'), $fixture) -Worker {
                param($ModulePath, $Fixture, $Progress)
                $ErrorActionPreference = 'Stop'
                $module = Import-Module $ModulePath -Force -PassThru
                & $module {
                    param($Fixture)
                    $script:fixture = $Fixture
                    function script:Import-Module { param($Name, $ErrorAction) }
                    function script:New-PrinterPSSession { param($Device, $Credential) [pscustomobject]@{ Fixture = $true } }
                    function script:Invoke-Command {
                        param($Session, $ScriptBlock, $ErrorAction)
                        $script:fixture.Started = $true
                        if ($script:fixture.Mode -eq 'Cancel') { Start-Sleep -Seconds 30 }
                        if ($script:fixture.Mode -in @('CIM', 'Failure')) { throw 'Synthetic WinRM failure.' }
                        [pscustomobject]@{ PrinterName = 'Fixture printer'; PortIPAddress = '192.0.2.1' }
                    }
                    function script:Remove-PSSession { param($Session, $ErrorAction) $script:fixture.SessionRemoved++ }
                    function script:New-PrinterCimSession { param($Device, $Credential) [pscustomobject]@{ Fixture = $true } }
                    function script:Remove-CimSession { param($CimSession, $ErrorAction) $script:fixture.CimRemoved++ }
                    function script:Get-PrinterPort { param($CimSession, $ErrorAction) [pscustomobject]@{ Name = 'fixture-port'; PrinterHostAddress = '192.0.2.1' } }
                    function script:Get-CimInstance { param($ClassName, $CimSession, $ErrorAction) [pscustomobject]@{ Name = 'Fixture printer'; Default = $true } }
                    function script:Get-Printer {
                        param($CimSession, $ErrorAction)
                        if ($script:fixture.Mode -eq 'Failure') { throw 'Synthetic CIM failure.' }
                        [pscustomobject]@{ Name = 'Fixture printer'; DriverName = 'Fixture driver'; PortName = 'fixture-port'; Shared = $false; PrinterStatus = 'Normal' }
                    }
                    function script:Test-AdminShareAccess { param($Device, $Credential) [pscustomobject]@{ Success = $false; Category = 'Other'; FriendlyError = 'Synthetic share failure.' } }
                } $Fixture
                $device = [pscustomobject]@{ Name = 'example.invalid'; IsLocal = $Fixture.Mode -eq 'Local' }
                $log = { param($Message, $Level) $Progress.Enqueue([pscustomobject]@{ Message = $Message; Level = $Level }) }.GetNewClosure()
                if ($device.IsLocal) { Get-LocalPrinterInventory -Device $device -LogAction $log }
                else { Get-RemotePrinterInventory -Device $device -Credential ([pscredential]::Empty) -LogAction $log }
            } -OnSuccess { param($Results, $Context) $fixture.Success++; $fixture.Result = $Results[0] } `
              -OnError { param($Failure, $Context) $fixture.Errors++; $fixture.Failure = $Failure.Exception.Message }
        if ($Mode -eq 'Cancel') {
            Wait-TestDispatcher { $fixture.Started }
            Stop-SupportToolsBackgroundRead -State $slot
            Wait-TestDispatcher { $operation.Lease.IsReleased }
            Assert-Test ($fixture.SessionRemoved -eq 1 -and $fixture.Success -eq 0 -and $fixture.Errors -eq 0) 'Cancellation must run the actual inventory module session finally block.'
            return
        }
        Wait-TestDispatcher { $null -eq $slot.Operation }
        Assert-Test $operation.Lease.IsReleased 'The actual inventory module must release its worker.'
        Assert-Test ($fixture.SessionRemoved -eq $(if ($Mode -eq 'Local') { 0 } else { 1 })) 'Actual WinRM session cleanup must occur on success and failure.'
        Assert-Test ($fixture.CimRemoved -eq $(if ($Mode -in @('CIM', 'Failure')) { 1 } else { 0 })) 'Actual CIM cleanup must occur on success and failure.'
        if ($Mode -eq 'Failure') { Assert-Test ($fixture.Errors -eq 1 -and $fixture.Success -eq 0 -and $fixture.Failure -like '*All remote inventory methods failed*') 'Actual fallback exhaustion must report failure.' }
        else {
            Assert-Test ($fixture.Success -eq 1 -and $fixture.Errors -eq 0 -and $fixture.Result.Items.Count -eq 1) 'The actual inventory module must return a single printer.'
            Assert-Test ($fixture.Result.Method -like $(if ($Mode -eq 'Local') { 'Local Mode*' } elseif ($Mode -eq 'CIM') { 'CIM*' } else { 'WinRM*' })) 'The actual inventory module must retain its connection method.'
        }
    }
    finally { Stop-SupportToolsBackgroundRead -State $slot }
}
foreach ($mode in @('Local', 'WinRM', 'CIM', 'Failure', 'Cancel')) { Invoke-InventoryModuleCase -Mode $mode }
'PASS: actual printer inventory module in runspaces, WinRM/CIM fallback, read failures and session cleanup on cancellation.'

$fixtureRoot = Join-Path $root ('tmp\background-read-tests\' + [guid]::NewGuid().ToString('N'))
$null = New-Item -Path (Join-Path $fixtureRoot 'Core') -ItemType Directory -Force
$fixtureModulePath = Join-Path $fixtureRoot 'Core\SupportTools.PrinterRemoteInventory.psm1'
@'
function Get-LocalPrinterInventory {
    param($Device, $LogAction)
    & $LogAction 'Fixture local read.' 'INFO'
    Start-Sleep -Milliseconds 600
    if ($Device.Name -eq 'Failure') { throw 'Synthetic inventory failure.' }
    if ($Device.Name -eq 'Invalid') { return 'invalid' }
    if ($Device.Name -eq 'Missing') { return }
    $items = @()
    if ($Device.Name -ne 'Empty') { $items = @([pscustomobject]@{ PrinterName = 'Fixture printer'; ComputerName = $Device.Name }) }
    [pscustomobject]@{ Method = 'Local Mode / Get-Printer'; Items = $items }
}
function Get-RemotePrinterInventory {
    param($Device, $Credential, $LogAction)
    if (-not $Credential -or $Credential.UserName -ne 'example.invalid\fixture') { throw 'Fixture credential was not supplied.' }
    & $LogAction 'Fixture remote read.' 'INFO'
    Start-Sleep -Milliseconds 600
    $method = if ($Device.Name -eq 'CIM') { 'CIM / DCOM' } else { 'WinRM / PowerShell Remoting' }
    [pscustomobject]@{ Method = $method; Items = @([pscustomobject]@{ PrinterName = 'Fixture remote printer'; ComputerName = $Device.Name }) }
}
Export-ModuleMember -Function Get-LocalPrinterInventory, Get-RemotePrinterInventory
'@ | Set-Content -LiteralPath $fixtureModulePath -Encoding UTF8
$fixtureDiagnosticsPath = Join-Path $fixtureRoot 'Core\SupportTools.Diagnostics.psm1'
@'
function Get-SupportToolsDiagnosticReport {
    param($Root, $Tools)
    Start-Sleep -Milliseconds 600
    if ($Tools[0].Label -eq 'Failure') { throw 'Synthetic diagnostics failure.' }
    [pscustomobject]@{ Status = 'Pass'; Name = 'Fixture diagnostics'; Details = $Tools[0].Label }
}
Export-ModuleMember -Function Get-SupportToolsDiagnosticReport
'@ | Set-Content -LiteralPath $fixtureDiagnosticsPath -Encoding UTF8

function Invoke-PrinterCase {
    param([string]$Mode = 'Local', [bool]$Admin = $false)
    . ([scriptblock]::Create((Get-TestStatement $printerAst '[xml]$xaml =')))
    $reader = New-Object System.Xml.XmlNodeReader $xaml
    $window = [Windows.Markup.XamlReader]::Load($reader)
    foreach ($node in $xaml.SelectNodes('//*[@Name]')) { Set-Variable -Name $node.Name -Value $window.FindName($node.Name) }
    $ToolRoot = $fixtureRoot
    $script:PrinterReadState = @{ Operation = $null }
    $script:PrinterWindowClosed = $false
    $global:CurrentDevice = [pscustomobject]@{ Name = $Mode; IsLocal = $Mode -notin @('WinRM', 'CIM', 'CancelCredential', 'EditedDuringCredential') }
    $originalDevice = $global:CurrentDevice
    $global:RemoteInventory = @(); $global:RemoteWriteActionsAvailable = $false
    $global:LastInventoryMethod = ''; $global:IsRunningAsAdmin = $Admin; $global:IsBusy = $false
    $probe = @{ Prompts = 0; Matches = 0; WrongThread = $false; Logs = New-Object 'System.Collections.Generic.List[object]' }
    $uiThread = [Threading.Thread]::CurrentThread.ManagedThreadId
    function Write-Log {
        param($Message, $Level)
        $probe.WrongThread = $probe.WrongThread -or ([Threading.Thread]::CurrentThread.ManagedThreadId -ne $uiThread)
        $probe.Logs.Add([pscustomobject]@{ Message = $Message; Level = $Level })
    }
    function Set-FooterStatus { param($Message) $FooterStatusText.Text = $Message }
    function Set-RemoteAccessSummary { param($BaseText, $InventoryStatus) $RemoteAccessText.Text = $InventoryStatus }
    function Update-SelectedPrinterDetails { Update-ActionButtons }
    function Test-PrinterRowIsTcpIp { param($Row) return $false }
    function Add-CatalogMatchToInventory {
        param($Items)
        $probe.Matches++
        Assert-Test ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $uiThread) 'Catalog matching must remain on the UI thread.'
        return $Items
    }
    function Get-CurrentDeviceCredential {
        $probe.Prompts++
        Assert-Test ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $uiThread) 'Credentials must be requested on the UI thread.'
        Assert-Test ($null -eq $script:PrinterReadState.Operation) 'No worker may start before credential acquisition finishes.'
        if ($Mode -eq 'CancelCredential') { throw 'Synthetic credential cancellation.' }
        if ($Mode -eq 'EditedDuringCredential') { $global:CurrentDevice = [pscustomobject]@{ Name = 'Changed'; IsLocal = $false } }
        return [pscredential]::new('example.invalid\fixture', (New-Object Security.SecureString))
    }
    foreach ($name in @('ConvertTo-ObjectCollection', 'Set-DataGridItemsSource', 'Set-Busy', 'Update-ActionButtons', 'Invoke-PrinterInventoryRead', 'Test-PrinterInventoryTarget', 'Set-PrinterInventoryFailure', 'Complete-PrinterInventoryRead', 'Start-InventoryLoad', 'Start-DeviceSearch', 'Start-RemoteAccessTest', 'Start-UpdateIpPort', 'Start-RemoveSelectedPrinter', 'Start-AddPrinterFromCatalog')) {
        . ([scriptblock]::Create((Get-TestFunction $printerAst $name)))
    }
    . ([scriptblock]::Create((Get-TestStatement $printerAst '$window.Add_Closing(')))
    try {
        Start-InventoryLoad
        if ($Mode -in @('CancelCredential', 'EditedDuringCredential')) {
            Assert-Test ($null -eq $script:PrinterReadState.Operation -and -not $global:IsBusy) 'Cancelled credentials or a changed target must not start a read.'
            Assert-Test ($InventoryProgress.Visibility -eq 'Collapsed' -and $ComputerNameBox.IsEnabled) 'An aborted start must restore controls.'
            return
        }
        $operation = $script:PrinterReadState.Operation
        Assert-Test ($null -ne $operation -and $global:IsBusy) 'Inventory must start a background read.'
        Assert-Test ($InventoryProgress.Visibility -eq 'Visible' -and $ExitButton.IsEnabled) 'Inventory must show progress and allow closing.'
        foreach ($control in @($ComputerNameBox, $SearchDeviceButton, $TestAccessButton, $LoadInventoryButton, $RefreshInventoryButton, $ConnectGraphButton, $DisconnectGraphButton, $ClearSessionsButton, $AddPrinterFromCatalogButton, $RemoveSelectedPrinterButton, $UpdateIpPortButton)) {
            Assert-Test (-not $control.IsEnabled) 'A conflicting target/session/action control must be disabled while reading.'
        }
        Start-InventoryLoad; Start-DeviceSearch; Start-RemoteAccessTest
        Start-UpdateIpPort; Start-RemoveSelectedPrinter; Start-AddPrinterFromCatalog
        Assert-Test ([object]::ReferenceEquals($script:PrinterReadState.Operation, $operation) -and [object]::ReferenceEquals($global:CurrentDevice, $originalDevice)) 'Duplicate and conflicting entry points must preserve the active read and target.'
        if ($Mode -eq 'Close') {
            $window.Close()
            Wait-TestDispatcher { $operation.Lease.IsReleased }
            Assert-Test ($script:PrinterWindowClosed -and $null -eq $script:PrinterReadState.Operation -and $probe.Matches -eq 0) 'Closing the actual window must cancel without applying results.'
            return
        }
        if ($Mode -eq 'Stale') { $global:CurrentDevice = [pscustomobject]@{ Name = 'Changed'; IsLocal = $true } }
        Wait-TestDispatcher { $null -eq $script:PrinterReadState.Operation }
        Assert-Test (-not $global:IsBusy -and $ComputerNameBox.IsEnabled -and $LoadInventoryButton.IsEnabled -and $InventoryProgress.Visibility -eq 'Collapsed') 'Completion must restore the UI.'
        Assert-Test ($operation.Lease.IsReleased -and -not $probe.WrongThread) 'Inventory must release its runspace and update logs only on the UI thread.'
        Assert-Test ($probe.Prompts -eq $(if ($originalDevice.IsLocal) { 0 } else { 1 })) 'Local mode must skip credentials; remote mode must acquire one credential.'
        if ($Mode -in @('Failure', 'Invalid', 'Missing')) {
            Assert-Test (-not $global:RemoteWriteActionsAvailable -and $global:LastInventoryMethod -eq '' -and $FooterStatusText.Text -eq 'Remote inventory failed.') 'Failure or invalid output must disable write availability and report failure.'
        }
        elseif ($Mode -eq 'Stale') {
            Assert-Test ($probe.Matches -eq 0 -and $global:RemoteInventory.Count -eq 0 -and $FooterStatusText.Text -like '*discarded*') 'Results must not be applied to a changed target.'
        }
        else {
            Assert-Test ($probe.Matches -eq 1 -and $global:RemoteInventory.Count -eq $(if ($Mode -eq 'Empty') { 0 } else { 1 })) 'Empty and single-item inventory must bind correctly.'
            Assert-Test ($InventoryGrid.Items.Count -eq $global:RemoteInventory.Count -and $FooterStatusText.Text -eq 'Printer inventory loaded.') 'The actual DataGrid must display the returned inventory.'
            Assert-Test ($global:RemoteWriteActionsAvailable -eq $(if ($originalDevice.IsLocal) { $Admin } else { $Mode -eq 'WinRM' })) 'Local elevation and remote WinRM write guards must remain intact.'
        }
    }
    finally { Stop-SupportToolsBackgroundRead -State $script:PrinterReadState; $window.Close() }
}
function Invoke-DashboardCase {
    param([string]$Mode = 'Success')
    . ([scriptblock]::Create((Get-TestStatement $dashboardAst '[xml]$xaml =')))
    $reader = New-Object System.Xml.XmlNodeReader $xaml
    $window = [Windows.Markup.XamlReader]::Load($reader)
    foreach ($name in @('DiagnosticsButton', 'DiagnosticsProgress', 'StatusText', 'ExitButton', 'ADLockoutMonitorButton')) { Set-Variable -Name $name -Value $window.FindName($name) }
    $script:DashboardReadState = @{ Operation = $null }
    $Global:ToolRoot = $fixtureRoot
    $Global:Tools = @(@{ Label = $Mode; Path = 'fixture.ps1' })
    $coreDiagnosticsModule = $fixtureDiagnosticsPath
    $probe = @{ Messages = 0; Logs = 0; Message = ''; WrongThread = $false }
    $uiThread = [Threading.Thread]::CurrentThread.ManagedThreadId
    function Show-Message {
        param($Message, $Title, $Icon)
        Assert-Test ($DiagnosticsProgress.Visibility -eq 'Collapsed') 'Diagnostics activity must stop before a success or error dialog opens.'
        $probe.Messages++; $probe.Message = $Message
        $probe.WrongThread = [Threading.Thread]::CurrentThread.ManagedThreadId -ne $uiThread
    }
    function Write-SupportToolsLog { param($Level, $Message) $probe.Logs++ }
    function Get-SupportToolsErrorMessage { param($ErrorRecord) $ErrorRecord.Exception.Message }
    foreach ($name in @('Invoke-DashboardDiagnosticRead', 'Start-DashboardDiagnostics')) { . ([scriptblock]::Create((Get-TestFunction $dashboardAst $name))) }
    . ([scriptblock]::Create((Get-TestStatement $dashboardAst '$DiagnosticsButton.Add_Click(')))
    . ([scriptblock]::Create((Get-TestStatement $dashboardAst '$window.Add_Closing(')))
    try {
        $DiagnosticsButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        $operation = $script:DashboardReadState.Operation
        Assert-Test ($null -ne $operation -and -not $DiagnosticsButton.IsEnabled -and $DiagnosticsProgress.Visibility -eq 'Visible') 'Dashboard diagnostics must run with progress and duplicate-click protection.'
        Start-DashboardDiagnostics
        Assert-Test ([object]::ReferenceEquals($operation, $script:DashboardReadState.Operation)) 'Repeated diagnostics must retain the active read.'
        Assert-Test ($ExitButton.IsEnabled -and $ADLockoutMonitorButton.IsEnabled) 'Dashboard tool launch and EXIT must remain enabled.'
        if ($Mode -eq 'Close') {
            $window.Close()
            Wait-TestDispatcher { $operation.Lease.IsReleased }
            Assert-Test ($probe.Messages -eq 0 -and $probe.Logs -eq 0 -and $null -eq $script:DashboardReadState.Operation) 'Closing the dashboard must suppress late messages and errors.'
            return
        }
        Wait-TestDispatcher { $null -eq $script:DashboardReadState.Operation }
        Assert-Test ($operation.Lease.IsReleased -and $DiagnosticsButton.IsEnabled -and $DiagnosticsProgress.Visibility -eq 'Collapsed') 'Diagnostics completion must release its runspace and restore the button.'
        Assert-Test ($probe.Messages -eq 1 -and -not $probe.WrongThread) 'Diagnostics must show one message on the UI thread.'
        if ($Mode -eq 'Failure') {
            Assert-Test ($probe.Logs -eq 1 -and $probe.Message -like '*Synthetic diagnostics failure*' -and $StatusText.Text -like '*failed*') 'Diagnostics failure must be reported and logged.'
        }
        else {
            Assert-Test ($probe.Message -eq '[PASS] Fixture diagnostics: Success' -and $StatusText.Text -eq 'Read-only diagnostics completed.') 'Diagnostic formatting and completion status must be preserved.'
        }
    }
    finally { Stop-SupportToolsBackgroundRead -State $script:DashboardReadState; $window.Close() }
}
try {
    foreach ($mode in @('Local', 'Empty', 'WinRM', 'CIM', 'Failure', 'Invalid', 'Missing', 'CancelCredential', 'EditedDuringCredential', 'Stale', 'Close')) { Invoke-PrinterCase -Mode $mode }
    Invoke-PrinterCase -Mode Local -Admin $true
    'PASS: actual printer handlers, UI-thread credentials, local/remote reads, catalog/DataGrid binding, privilege guards, failures, stale targets, conflicts and close.'
    foreach ($mode in @('Success', 'Failure', 'Close')) { Invoke-DashboardCase -Mode $mode }
    'PASS: actual dashboard handlers, progress, duplicate requests, result formatting, error reporting and close.'
    # Staged installation and post-install refresh are exercised by Invoke-PrinterInstallTests.ps1.
}
finally {
    $resolvedFixture = [IO.Path]::GetFullPath($fixtureRoot)
    $expectedParent = [IO.Path]::GetFullPath((Join-Path $root 'tmp\background-read-tests')) + [IO.Path]::DirectorySeparatorChar
    if (-not $resolvedFixture.StartsWith($expectedParent, [StringComparison]::OrdinalIgnoreCase)) { throw 'Unexpected fixture cleanup path.' }
    Remove-Item -LiteralPath $resolvedFixture -Recurse -Force
}
"PASS: $script:assertions offline background-read assertions in PowerShell $($PSVersionTable.PSVersion)."
