#requires -Version 5.1
[CmdletBinding()]
param()

# Exercise actual discovery/access workers and WPF handlers without endpoints.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName System.Windows.Forms
Add-Type -TypeDefinition 'public static class PrinterDiscoveryFixture { public static object State; }'
$root = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'Core\SupportTools.Background.psm1') -Force -ErrorAction Stop
$script:assertions = 0
$script:FunctionCache = @{}
function Assert-Test {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
    $script:assertions++
}
function Read-TestAst {
    param([string]$RelativePath)
    $tokens = $null; $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root $RelativePath), [ref]$tokens, [ref]$errors)
    Assert-Test ($errors.Count -eq 0) "$RelativePath must parse."
    return $ast
}
function Get-TestFunction {
    param($Ast, [string]$Name)
    $key = $Ast.Extent.File + '|' + $Name
    if ($script:FunctionCache.ContainsKey($key)) { return $script:FunctionCache[$key] }
    $subject = $Ast.Find({ param($Node) $Node -is [Management.Automation.Language.FunctionDefinitionAst] -and $Node.Name -eq $Name }, $true)
    if (-not $subject) { throw "Missing test subject: $Name" }
    $script:FunctionCache[$key] = $subject.Extent.Text
    return $subject.Extent.Text
}
function Get-TestStatement {
    param($Ast, [string]$Prefix)
    $subject = @($Ast.EndBlock.Statements | Where-Object { $_.Extent.Text.StartsWith($Prefix) })
    if ($subject.Count -ne 1) { throw "Expected one statement: $Prefix" }
    return $subject[0].Extent.Text
}
function Wait-TestDispatcher {
    param([scriptblock]$Until, [int]$TimeoutMs = 8000)
    $frame = New-Object System.Windows.Threading.DispatcherFrame
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(15)
    $tick = [EventHandler]{ if ((& $Until) -or $watch.ElapsedMilliseconds -gt $TimeoutMs) { $frame.Continue = $false } }.GetNewClosure()
    $timer.Add_Tick($tick); $timer.Start()
    try { [System.Windows.Threading.Dispatcher]::PushFrame($frame) }
    finally { $timer.Stop(); $timer.Remove_Tick($tick) }
    if (-not (& $Until)) { throw 'Timed out waiting for printer discovery fixture.' }
}
$ast = Read-TestAst 'PrinterManagement\PrinterManagement_Remote_GUI.ps1'
$inventoryAst = Read-TestAst 'Core\SupportTools.PrinterRemoteInventory.psm1'
$fixtureRoot = Join-Path $root ('tmp\printer-discovery-tests\' + [guid]::NewGuid().ToString('N'))
$null = New-Item -Path (Join-Path $fixtureRoot 'Core') -ItemType Directory -Force
@'
function Invoke-RiversideADRead {
    [CmdletBinding()]
    param($Command, $Parameters, [bool]$AllowPrompt = $true)
    $state = [PrinterDiscoveryFixture]::State
    $state.AdReads++
    if ($AllowPrompt) { throw 'A worker permitted interactive AD authentication.' }
    if ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $state.UiThread) { throw 'Directory query ran on the UI thread.' }
    try {
        while (-not $state.Release) { Start-Sleep -Milliseconds 20 }
        if ($state.Mode -eq 'ADFAIL') { throw 'Synthetic unexpected AD failure.' }
        if ($state.Mode -in @('RETRY', 'CACHE', 'RETRYFAIL', 'CANCEL', 'PROMPTCLOSE', 'PROMPTEDIT')) {
            if (-not $Parameters.Credential -or $Parameters.Credential.UserName -ne 'example.invalid\reader' -or $state.Mode -eq 'RETRYFAIL') {
                throw [UnauthorizedAccessException]::new('Synthetic directory authentication failure.')
            }
        }
        if ($state.Mode -in @('GRAPH', 'MISSING', 'GRAPHLOGINFAIL', 'GRAPHCLOSE', 'GRAPHCONTEXT', 'GRAPHSCOPE')) {
            $errorRecord = [Management.Automation.ErrorRecord]::new([InvalidOperationException]::new('Synthetic device absence.'), 'ADIdentityNotFoundException', [Management.Automation.ErrorCategory]::ObjectNotFound, $Parameters.Identity)
            $PSCmdlet.ThrowTerminatingError($errorRecord)
        }
        [pscustomobject]@{ Name = $Parameters.Identity; DistinguishedName = 'CN=Fixture,OU=T2,DC=example,DC=invalid'; Enabled = $true; ExtensionAttribute14 = 'Laptop' }
    }
    finally { $state.ReadFinally++ }
}
Export-ModuleMember -Function Invoke-RiversideADRead
'@ | Set-Content -LiteralPath (Join-Path $fixtureRoot 'Core\SupportTools.AdSession.psm1') -Encoding UTF8
@'
function Import-SupportToolsGraphModules { }
function Get-SupportToolsGraphContext {
    $state = [PrinterDiscoveryFixture]::State
    $account = if ($state.Mode -eq 'GRAPHCONTEXT') { 'other@example.invalid' } else { 'fixture@example.invalid' }
    $scopes = @('Device.Read.All', 'DeviceManagementManagedDevices.Read.All')
    if ($state.Mode -eq 'GRAPHSCOPE') { $scopes = @('Device.Read.All') }
    [pscustomobject]@{ Account = $account; TenantId = 'fixture-tenant'; Scopes = $scopes }
}
function Get-SupportToolsGraphDevice {
    param($Filter, $Search, $Property, $ConsistencyLevel, $ErrorAction)
    $state = [PrinterDiscoveryFixture]::State
    if ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $state.UiThread) { throw 'Graph query ran on the UI thread.' }
    $state.GraphReads++
    if ($state.Mode -ne 'MISSING') { [pscustomobject]@{ Id = 'fixture-object'; DeviceId = 'fixture-device'; DisplayName = $state.Mode; AccountEnabled = $true } }
}
function Get-SupportToolsGraphDeviceMemberOf {
    param($DeviceId, [switch]$All, $ErrorAction)
    [pscustomobject]@{ AdditionalProperties = @{ displayName = 'Fixture-Laptops' } }
}
function Invoke-MgGraphRequest {
    param($Method, $Uri, $ErrorAction)
    [pscustomobject]@{ value = @([pscustomobject]@{ id = 'fixture-managed'; deviceName = 'Fixture'; deviceCategoryDisplayName = 'Laptop'; manufacturer = 'Fixture'; model = 'Fixture model'; serialNumber = 'fixture-serial' }) }
}
Export-ModuleMember -Function Import-SupportToolsGraphModules, Get-SupportToolsGraphContext, Get-SupportToolsGraphDevice, Get-SupportToolsGraphDeviceMemberOf, Invoke-MgGraphRequest
'@ | Set-Content -LiteralPath (Join-Path $fixtureRoot 'Core\SupportTools.Graph.psm1') -Encoding UTF8
$remoteFixture = @'
function Test-AdminShareAccess {
    param($Device, $Credential)
    $state = [PrinterDiscoveryFixture]::State
    $state.ShareReads++
    if ($state.Mode -eq 'ACCESSFAIL') { throw 'Synthetic share diagnostic failure.' }
    if ($state.Mode -eq 'ACCESSSHARE') { return [pscustomobject]@{ Success = $false; Category = 'Other'; FriendlyError = 'Synthetic C$ root failure.' } }
    [pscustomobject]@{ Success = $true; Category = 'OK'; FriendlyError = $null }
}
function New-PrinterPSSession {
    param($Device, $Credential)
    if ($Credential.UserName -ne 'example.invalid\reader') { throw 'Missing fixture target credential.' }
    $state = [PrinterDiscoveryFixture]::State
    $state.SessionStarts++
    if ($state.Mode -eq 'ACCESSAUTH') { throw 'Synthetic WinRM authentication failure 0x8009030e.' }
    [pscustomobject]@{ Fixture = $true }
}
function Invoke-Command {
    param($Session, $ScriptBlock, $ErrorAction)
    $state = [PrinterDiscoveryFixture]::State
    $state.AccessReads++
    if ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $state.UiThread) { throw 'Remote diagnostic ran on the UI thread.' }
    while (-not $state.Release) { Start-Sleep -Milliseconds 20 }
    [pscustomobject]@{ LanmanServer = 'Running'; WinRM = 'Running' }
}
function Remove-PSSession { param($Session) ([PrinterDiscoveryFixture]::State).SessionsRemoved++ }
'@
$remoteFixture += "`n" + (Get-TestFunction $inventoryAst 'Get-RemoteErrorCategory') + "`n" + (Get-TestFunction $inventoryAst 'Get-FriendlyRemoteError')
$remoteFixture += "`nExport-ModuleMember -Function Test-AdminShareAccess, New-PrinterPSSession, Invoke-Command, Remove-PSSession, Get-RemoteErrorCategory, Get-FriendlyRemoteError"
$remoteFixture | Set-Content -LiteralPath (Join-Path $fixtureRoot 'Core\SupportTools.PrinterRemoteInventory.psm1') -Encoding UTF8

function Invoke-DiscoveryCase {
    param([string]$Mode)
    . ([scriptblock]::Create((Get-TestStatement $ast '[xml]$xaml =')))
    $reader = New-Object System.Xml.XmlNodeReader $xaml
    $window = [Windows.Markup.XamlReader]::Load($reader)
    foreach ($node in $xaml.SelectNodes('//*[@Name]')) { Set-Variable -Name $node.Name -Value $window.FindName($node.Name) }
    $ToolRoot = $fixtureRoot; $ADServer = 'example.invalid'
    $script:PrinterReadState = @{ Operation = $null }; $script:PrinterWindowClosed = $false
    $global:IsBusy = $false; $global:IsRunningAsAdmin = $false
    $global:CurrentDevice = $null; $global:CurrentLocalCredential = $null
    $global:RemoteInventory = @(); $global:RemoteWriteActionsAvailable = $false
    $global:LastInventoryMethod = ''; $global:DirectRemoteWriteStatus = 'Not tested'; $global:ScheduledTaskWriteStatus = 'Not tested'
    $uiThread = [Threading.Thread]::CurrentThread.ManagedThreadId
    $fixture = [hashtable]::Synchronized(@{ Mode = $Mode; UiThread = $uiThread; Release = $false; AdReads = 0; ReadFinally = 0; GraphReads = 0; ShareReads = 0; SessionStarts = 0; AccessReads = 0; SessionsRemoved = 0; NetworkReads = 0 })
    [PrinterDiscoveryFixture]::State = $fixture
    $probe = @{ Prompts = 0; GraphLogins = 0; CacheSets = 0; CacheClears = 0; Cached = $null; Ticks = 0; Logs = New-Object 'System.Collections.Generic.List[object]' }
    if ($Mode -eq 'CACHE') { $probe.Cached = [pscredential]::new('example.invalid\stale', (New-Object Security.SecureString)) }
    function Write-Log {
        param($Message, $Level = 'INFO')
        Assert-Test ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $uiThread) 'Logs must be updated on the UI thread.'
        $probe.Logs.Add([pscustomobject]@{ Message = $Message; Level = $Level })
    }
    function Set-FooterStatus { param($Message) $FooterStatusText.Text = $Message }
    function Test-PrinterRowIsTcpIp { param($Row) return $false }
    function Set-RemoteAccessSummary { param($BaseText) $RemoteAccessText.Text = $BaseText }
    function Get-RiversideADReadCredential { return $probe.Cached }
    function Clear-RiversideADCredential { $probe.CacheClears++; $probe.Cached = $null }
    function Set-RiversideADReadCredential { param($Credential) $probe.CacheSets++; $probe.Cached = $Credential }
    function Read-SupportToolsCredential {
        param($Message)
        Assert-Test ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $uiThread -and $null -eq $script:PrinterReadState.Operation) 'AD prompts must occur on the UI after worker cleanup.'
        $probe.Prompts++
        if ($Mode -eq 'CANCEL') { return $null }
        if ($Mode -eq 'PROMPTCLOSE') { $window.Close() }
        if ($Mode -eq 'PROMPTEDIT') { $ComputerNameBox.Text = 'CHANGED' }
        [pscredential]::new('example.invalid\reader', (New-Object Security.SecureString))
    }
    function Connect-GraphSession {
        Assert-Test ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $uiThread -and $null -eq $script:PrinterReadState.Operation) 'Graph login must occur on the UI after the AD worker completes.'
        $probe.GraphLogins++
        if ($Mode -eq 'GRAPHLOGINFAIL') { throw 'Synthetic Graph login cancellation.' }
        if ($Mode -eq 'GRAPHCLOSE') { $window.Close() }
    }
    function Get-SupportToolsGraphContext { [pscustomobject]@{ Account = 'fixture@example.invalid'; TenantId = 'fixture-tenant'; Scopes = @('Device.Read.All', 'DeviceManagementManagedDevices.Read.All') } }
    function Get-CurrentDeviceCredential {
        Assert-Test ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $uiThread -and $null -eq $script:PrinterReadState.Operation) 'Target credentials must be acquired on the UI before the access worker.'
        $probe.Prompts++
        if ($Mode -eq 'ACCESSCANCEL') { throw 'Synthetic target credential cancellation.' }
        if ($Mode -eq 'ACCESSEDIT') { $global:CurrentDevice = [pscustomobject]@{ Name = 'CHANGED'; IsLocal = $false } }
        [pscredential]::new('example.invalid\reader', (New-Object Security.SecureString))
    }
    foreach ($name in @('Get-LocalAdminAccountName', 'Update-ActionButtons', 'Set-Busy', 'Show-Device', 'Get-DeviceTypeFromAdComputer', 'Search-ActiveDirectoryDevice', 'Get-GraphDeviceByName', 'Get-IntuneManagedDevice', 'Get-GraphDeviceGroupNames', 'Get-DeviceTypeFromGroupNames', 'Get-DeviceTypeFromIntuneManagedDevice', 'New-EntraLapsPortalUrl', 'Search-EntraDevice', 'Get-RemoteAccessDiagnostics', 'Test-PrinterDirectoryAuthenticationFailure', 'Get-PrinterReadFunctionSources', 'Invoke-PrinterQueryRead', 'Test-PrinterSearchTarget', 'Set-PrinterSearchFailure', 'Complete-PrinterSearchRead', 'Complete-PrinterSearchStage', 'Start-PrinterSearchStage', 'Start-DeviceSearch', 'Test-PrinterInventoryTarget', 'Complete-PrinterAccessRead', 'Set-PrinterAccessFailure', 'Start-RemoteAccessTest', 'Start-InventoryLoad')) {
        . ([scriptblock]::Create((Get-TestFunction $ast $name)))
    }
    # Only environment-dependent prerequisites are replaced; actual read/mapping functions remain.
    function Import-RequiredADModule { }
    function Test-IsLocalTarget { param($ComputerName) return $ComputerName -eq 'LOCAL' }
    function Test-NetworkReachability {
        param($ComputerName)
        $state = [PrinterDiscoveryFixture]::State
        if ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $state.UiThread) { throw 'Reachability ran on the UI thread.' }
        $state.NetworkReads++
        [pscustomobject]@{ Dns = $true; Ping = $true; WinRM = $true }
    }
    . ([scriptblock]::Create((Get-TestStatement $ast '$window.Add_Closing(')))
    . ([scriptblock]::Create((Get-TestStatement $ast '$ComputerNameBox.Add_KeyDown(')))
    $pulse = New-Object System.Windows.Threading.DispatcherTimer
    $pulse.Interval = [TimeSpan]::FromMilliseconds(20)
    $pulse.Add_Tick({ $probe.Ticks++ }); $pulse.Start()
    $isAccess = $Mode.StartsWith('ACCESS')
    $ComputerNameBox.Text = $Mode
    if ($isAccess) {
        $global:CurrentDevice = [pscustomobject]@{ Name = $Mode; IsLocal = $Mode -eq 'ACCESSLOCAL'; Reachability = [pscustomobject]@{ WinRM = $true } }
        $RemoteAccessText.Text = 'Initial diagnostic'
    }
    try {
        if ($isAccess) { Start-RemoteAccessTest } else { Start-DeviceSearch }
        if ($Mode -in @('ACCESSLOCAL', 'ACCESSCANCEL', 'ACCESSEDIT')) {
            Assert-Test ($null -eq $script:PrinterReadState.Operation -and -not $global:IsBusy -and $InventoryProgress.Visibility -eq 'Collapsed') 'A local check or aborted credential stage must not start a worker.'
            Assert-Test ($fixture.AccessReads -eq 0 -and $fixture.ShareReads -eq 0) 'Local/aborted checks must not touch remote channels.'
            Assert-Test ($probe.Prompts -eq $(if ($Mode -eq 'ACCESSLOCAL') { 0 } else { 1 })) 'Local checks must skip target credentials.'
            return
        }
        $operation = $script:PrinterReadState.Operation
        Assert-Test ($null -ne $operation -and $global:IsBusy) "$Mode must start a background read."
        Assert-Test ($ExitButton.IsEnabled -and $InventoryProgress.Visibility -eq 'Visible') 'Progress must be visible and EXIT enabled while reading.'
        foreach ($control in @($ComputerNameBox, $SearchDeviceButton, $TestAccessButton, $LoadInventoryButton, $ConnectGraphButton, $ClearSessionsButton, $DisconnectGraphButton, $AddPrinterFromCatalogButton, $UpdateIpPortButton, $RemoveSelectedPrinterButton)) {
            Assert-Test (-not $control.IsEnabled) 'Conflicting target/session/action controls must remain disabled.'
        }
        Start-DeviceSearch; Start-RemoteAccessTest; Start-InventoryLoad
        Assert-Test ([object]::ReferenceEquals($operation, $script:PrinterReadState.Operation)) 'Duplicate and conflicting requests must not replace the worker.'
        if ($Mode -notin @('ACCESSAUTH', 'ACCESSFAIL')) {
            Wait-TestDispatcher { $probe.Ticks -ge 3 -and ($fixture.AdReads -gt 0 -or $fixture.AccessReads -gt 0) }
            Assert-Test ($null -ne $script:PrinterReadState.Operation) 'The UI must service timer events while the query remains pending.'
        }
        if ($Mode -in @('SEARCHCLOSE', 'ACCESSCLOSE')) {
            $window.Close()
            Wait-TestDispatcher { $operation.Lease.IsReleased }
            Assert-Test ($script:PrinterWindowClosed -and $null -eq $script:PrinterReadState.Operation) 'Closing the window must cancel the pending read.'
            if ($isAccess) { Assert-Test ($fixture.SessionsRemoved -eq 1 -and $RemoteAccessText.Text -eq 'Initial diagnostic') 'Closing must run the actual diagnostic session finally block without applying results.' }
            else { Assert-Test ($fixture.ReadFinally -eq 1 -and $null -eq $global:CurrentDevice) 'Closing must run directory read cleanup and suppress device selection.' }
            return
        }
        if ($Mode -eq 'STALE') { $ComputerNameBox.Text = 'CHANGED' }
        if ($Mode -eq 'ACCESSSTALE') { $global:CurrentDevice = [pscustomobject]@{ Name = $Mode; IsLocal = $false } }
        $fixture.Release = $true
        Wait-TestDispatcher { $null -eq $script:PrinterReadState.Operation -and (-not $global:IsBusy -or $script:PrinterWindowClosed) }
        Assert-Test $operation.Lease.IsReleased 'The original worker must be released on completion.'
        if ($Mode -in @('PROMPTCLOSE', 'GRAPHCLOSE')) {
            Assert-Test ($script:PrinterWindowClosed -and $fixture.AdReads -eq 1 -and $fixture.GraphReads -eq 0 -and $probe.CacheSets -eq 0) 'Closing during sign-in must suppress continuation and cache updates.'
            return
        }
        Assert-Test (-not $global:IsBusy -and $ComputerNameBox.IsEnabled -and $InventoryProgress.Visibility -eq 'Collapsed') 'Every terminal result must restore the UI and stop progress.'
        if ($isAccess) {
            Assert-Test ($probe.Prompts -eq 1 -and $fixture.ShareReads -eq 1) 'Access must capture one target credential before its read.'
            if ($Mode -eq 'ACCESSFAIL') { Assert-Test ($FooterStatusText.Text -eq 'Remote access test failed.' -and $RemoteAccessText.Text -like '*Failed*') 'Access worker failures must be reported.' }
            elseif ($Mode -eq 'ACCESSSTALE') { Assert-Test ($FooterStatusText.Text -like '*discarded*' -and $RemoteAccessText.Text -eq 'Initial diagnostic') 'Access results must bind to the captured device object.' }
            else {
                Assert-Test ($FooterStatusText.Text -eq 'Remote access test completed.' -and $RemoteAccessText.Text -like '*WinRM auth:*') 'Access must preserve the diagnostic details.'
                if ($Mode -eq 'ACCESSSHARE') { Assert-Test ($RemoteAccessText.Text -like '*Other: Synthetic C$ root failure*') 'C$ failure must remain visible even when WinRM works.' }
                if ($Mode -eq 'ACCESSAUTH') { Assert-Test (@($probe.Logs | Where-Object { $_.Level -eq 'WARNING' }).Count -ge 2) 'WinRM authentication failure and TrustedHosts hints must retain warning feedback.' }
            }
            Assert-Test ($fixture.SessionsRemoved -eq $(if ($Mode -in @('ACCESSAUTH', 'ACCESSFAIL')) { 0 } else { 1 })) 'Actual diagnostic sessions must be removed.'
            Assert-Test (-not $global:RemoteWriteActionsAvailable) 'A read-only diagnostic must not grant write availability.'
        }
        elseif ($Mode -in @('ADFAIL', 'RETRYFAIL', 'CANCEL', 'MISSING', 'GRAPHLOGINFAIL', 'GRAPHCONTEXT', 'GRAPHSCOPE')) {
            Assert-Test ($null -eq $global:CurrentDevice -and $FooterStatusText.Text -eq 'Device validation failed.') 'Lookup/authentication failures must never validate a target.'
            if ($Mode -eq 'ADFAIL') { Assert-Test ($probe.Prompts -eq 0 -and $probe.GraphLogins -eq 0) 'Unexpected AD errors must not prompt or fall back to Entra.' }
            if ($Mode -in @('RETRYFAIL', 'CANCEL')) { Assert-Test ($probe.Prompts -eq 1 -and $probe.GraphLogins -eq 0 -and $probe.CacheSets -eq 0) 'A failed/cancelled AD retry must not fall back or cache credentials.' }
            if ($Mode -eq 'MISSING') { Assert-Test ($fixture.GraphReads -eq 2 -and $probe.GraphLogins -eq 1) 'Confirmed AD absence must preserve exact and fallback Graph searches.' }
            if ($Mode -in @('GRAPHCONTEXT', 'GRAPHSCOPE')) { Assert-Test ($fixture.GraphReads -eq 0) 'Mismatched account/tenant/scopes must fail before Graph reads.' }
        }
        elseif ($Mode -in @('STALE', 'PROMPTEDIT')) {
            Assert-Test ($null -eq $global:CurrentDevice -and $FooterStatusText.Text -like '*discarded*' -and $fixture.GraphReads -eq 0) 'Edited input must suppress stale lookup results and continuations.'
        }
        else {
            Assert-Test ($global:CurrentDevice.Name -eq $Mode -and $FooterStatusText.Text -eq 'Device validated.' -and $fixture.NetworkReads -eq 1) 'Successful discovery must preserve name and reachability results.'
            Assert-Test ($DeviceTypeText.Text -eq 'Laptop' -and $LoadInventoryButton.IsEnabled) 'Actual device mapping and action availability must be preserved.'
            if ($Mode -in @('RETRY', 'CACHE')) { Assert-Test ($fixture.AdReads -eq 2 -and $probe.Prompts -eq 1 -and $probe.CacheSets -eq 1 -and $probe.CacheClears -eq 1) 'Only a successful UI credential retry may refresh the shared AD read cache.' }
            if ($Mode -eq 'GRAPH') { Assert-Test ($probe.GraphLogins -eq 1 -and $probe.Prompts -eq 0 -and $global:CurrentDevice.IsIntuneOnly -and $global:CurrentDevice.IntuneManagedDevice.id -eq 'fixture-managed') 'Entra fallback must retain Graph device, group and Intune details.' }
            if ($Mode -eq 'LOCAL') { Assert-Test $global:CurrentDevice.IsLocal 'Discovery must preserve local-mode identification.' }
        }
    }
    finally { $fixture.Release = $true; Stop-SupportToolsBackgroundRead -State $script:PrinterReadState; $pulse.Stop(); $window.Close() }
}
try {
    foreach ($mode in @('AD', 'LOCAL', 'RETRY', 'CACHE', 'RETRYFAIL', 'CANCEL', 'ADFAIL', 'GRAPH', 'MISSING', 'GRAPHLOGINFAIL', 'GRAPHCONTEXT', 'GRAPHSCOPE', 'STALE', 'PROMPTEDIT', 'PROMPTCLOSE', 'GRAPHCLOSE', 'SEARCHCLOSE')) { Invoke-DiscoveryCase -Mode $mode }
    'PASS: actual AD/Entra discovery workers, dispatcher progress, credential retries, session context guards, device mapping, stale input, duplicate requests and close.'
    foreach ($mode in @('ACCESS', 'ACCESSSHARE', 'ACCESSAUTH', 'ACCESSFAIL', 'ACCESSLOCAL', 'ACCESSCANCEL', 'ACCESSEDIT', 'ACCESSSTALE', 'ACCESSCLOSE')) { Invoke-DiscoveryCase -Mode $mode }
    'PASS: actual remote access diagnostic worker, UI credentials, channel results, failure feedback, local mode, target binding and session cleanup.'
    Import-Module (Join-Path $root 'Core\SupportTools.AdSession.psm1') -Force -ErrorAction Stop
    $fixtureCredential = [pscredential]::new('example.invalid\reader', (New-Object Security.SecureString))
    Assert-Test ($null -eq (Get-RiversideADReadCredential)) 'The AD read cache must start empty.'
    Set-RiversideADReadCredential -Credential $fixtureCredential
    Assert-Test ([object]::ReferenceEquals((Get-RiversideADReadCredential), $fixtureCredential)) 'The AD read cache must preserve an explicitly validated in-memory credential.'
    Clear-RiversideADCredential
    Assert-Test ($null -eq (Get-RiversideADReadCredential)) 'Clearing AD sessions must clear the transferred read credential.'
}
finally {
    [PrinterDiscoveryFixture]::State = $null
    $resolvedFixture = [IO.Path]::GetFullPath($fixtureRoot)
    $expectedParent = [IO.Path]::GetFullPath((Join-Path $root 'tmp\printer-discovery-tests')) + [IO.Path]::DirectorySeparatorChar
    if (-not $resolvedFixture.StartsWith($expectedParent, [StringComparison]::OrdinalIgnoreCase)) { throw 'Unexpected fixture cleanup path.' }
    Remove-Item -LiteralPath $resolvedFixture -Recurse -Force
}
"PASS: $script:assertions offline printer discovery/access assertions in PowerShell $($PSVersionTable.PSVersion)."
