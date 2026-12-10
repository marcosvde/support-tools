#requires -Version 5.1
[CmdletBinding()]param()
# Actual dashboard routes, WPF handlers and shared authentication runspaces.
# Graph/provider calls and endpoint reads are offline fixtures. No real sign-in or writes.
$ErrorActionPreference='Stop'
if([IntPtr]::Size -ne 8 -or [Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA'){throw 'Use 64-bit Windows PowerShell -STA.'}
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName System.Windows.Forms
$root=Split-Path -Parent $PSScriptRoot
$script:assertions=0
function Assert-Test {param([bool]$Condition,[string]$Message)if(-not $Condition){throw $Message};$script:assertions++}
function Read-TestAst {
    param([string]$Path)
    $tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile($Path,[ref]$tokens,[ref]$errors)
    Assert-Test ($errors.Count -eq 0) "Source must parse: $Path"
    return $ast
}
function Get-TestFunction {
    param($Ast,[string]$Name)
    $matches=@($Ast.EndBlock.Statements|Where-Object {$_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -ceq $Name})
    if($matches.Count -eq 0){
        # Shared helpers moved to Core\SupportTools.Common.ps1 (dot-sourced by the tools).
        $sharedPath=Join-Path (Split-Path -Parent $PSScriptRoot) 'Core\SupportTools.Common.ps1'
        if(Test-Path -LiteralPath $sharedPath){
            $sharedAst=[Management.Automation.Language.Parser]::ParseFile($sharedPath,[ref]$null,[ref]$null)
            $matches=@($sharedAst.EndBlock.Statements|Where-Object {$_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -ceq $Name})
        }
    }
    if($matches.Count -ne 1){throw "Missing/ambiguous function: $Name"};$matches[0].Extent.Text
}
function Get-TestStatement {
    param($Ast,[string]$Prefix)
    $matches=@($Ast.EndBlock.Statements|Where-Object {$_.Extent.Text.StartsWith($Prefix)})
    if($matches.Count -ne 1){throw "Missing/ambiguous statement: $Prefix"};$matches[0]
}
function Pump-TestDispatcher {
    param([scriptblock]$Until)
    $watch=[Diagnostics.Stopwatch]::StartNew()
    while(-not (& $Until)){
        if($watch.ElapsedMilliseconds -gt 5000){throw 'Dispatcher cleanup timed out.'}
        $frame=[Windows.Threading.DispatcherFrame]::new();$timer=[Windows.Threading.DispatcherTimer]::new()
        $timer.Interval=[TimeSpan]::FromMilliseconds(15);$tick={$frame.Continue=$false}.GetNewClosure()
        $timer.Add_Tick($tick);$timer.Start()
        try{[Windows.Threading.Dispatcher]::PushFrame($frame)}finally{$timer.Stop();$timer.Remove_Tick($tick)}
    }
}

function Send-TestEscape {
    param($Window)
    $event=[Windows.Input.KeyEventArgs]::new([Windows.Input.Keyboard]::PrimaryDevice,[Windows.PresentationSource]::FromVisual($Window),0,[Windows.Input.Key]::Escape)
    $event.RoutedEvent=[Windows.Input.Keyboard]::PreviewKeyDownEvent
    $Window.RaiseEvent($event)
    return $event.Handled
}

$dashboard=Read-TestAst (Join-Path $root 'Start-dashboard.ps1')
. ([scriptblock]::Create((Get-TestStatement $dashboard '$Global:Tools =').Extent.Text))
Assert-Test ($Global:Tools.Count -eq 10) 'Audit must cover all ten actual dashboard routes.'
$graphTools=@();$nonGraphTools=@()
foreach($tool in $Global:Tools){
    $ast=Read-TestAst (Join-Path $root $tool.Path)
    if($ast.Extent.Text -match 'SupportTools.Graph.psm1'){
        $graphTools+=,$tool
        $connect=Get-TestFunction $ast 'Connect-GraphSession'
        Assert-Test ($connect -match 'Invoke-(SupportTools|Printer)GraphSignIn' -and $connect -notmatch 'Connect-SupportToolsGraphSession') "$($tool.Label) must use owned shared sign-in."
        Assert-Test ($ast.Extent.Text -notmatch 'Connect-MgGraph|Connect-AzAccount|Connect-AzureAD|Connect-MSGraph') "$($tool.Label) must not bypass the shared flow."
        if($tool.Key -ne 'PrinterManagement'){
            Assert-Test ($ast.Extent.Text -match 'SupportTools.GraphAuthentication.psm1') "$($tool.Label) must load the shared authentication owner."
            # LAPS and AD Tools request all their read scopes in a single sign-in.
            if($tool.Key -notin @('LAPS','ADTools')){
                Assert-Test ((Get-TestFunction $ast 'Ensure-GraphScopes') -match 'Invoke-SupportToolsGraphSignIn') 'Scope expansion must use the same focused flow.'
            }
        }
    }else{
        $nonGraphTools+=,$tool
        Assert-Test ($ast.Extent.Text -notmatch 'Connect-MgGraph|Connect-AzAccount|Connect-AzureAD|Connect-MSGraph|Connect-MsolService') "$($tool.Label) must not contain a separate Azure sign-in."
    }
}
Assert-Test ($graphTools.Count -eq 8 -and $nonGraphTools.Count -eq 2) 'Eight routes use Graph (AD Tools only for its Entra ID fallback); AD Lockout Monitor and Network Drives do not.'
$adapter=Read-TestAst (Join-Path $root 'PrinterManagement\SupportTools.PrinterAuthentication.psm1')
Assert-Test ($adapter.Extent.Text -match 'Core\\SupportTools.GraphAuthentication.psm1' -and (Get-TestFunction $adapter 'Invoke-PrinterGraphSignIn') -match 'Invoke-SupportToolsGraphSignIn') 'Printer Management compatibility adapter must delegate to the same implementation.'
'PASS: actual dashboard audit, all ten routes, eight shared Graph entry points and two tools without Azure sign-in.'

Add-Type -TypeDefinition @'
using System.Collections;
public static class DashboardAuthenticationFixture { public static Hashtable State; }
'@
$fixtureRoot=Join-Path $root ('tmp\dashboard-authentication-tests\'+[guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory -Path (Join-Path $fixtureRoot 'Core') -Force
$graphPath=Join-Path $fixtureRoot 'Core\SupportTools.Graph.psm1'
$provider=@'
function Import-SupportToolsGraphModules {}
function Get-MgContext { [CmdletBinding()]param() return [DashboardAuthenticationFixture]::State.Context }
function Connect-MgGraph {
    [CmdletBinding()]param($Scopes,$ContextScope,[switch]$NoWelcome)
    $state=[DashboardAuthenticationFixture]::State
    if([Threading.Thread]::CurrentThread.ManagedThreadId -eq $state.UiThread){throw 'Provider ran on the UI dispatcher.'}
    $state.Connections++;$state.Scopes=@($Scopes);$state.ContextScope=$ContextScope
    try{
        while(-not $state.Release){Start-Sleep -Milliseconds 10}
        if($state.Mode -eq 'FAIL'){throw 'Offline provider failure.'}
        if($state.Mode -eq 'PROVIDERCANCEL'){throw [OperationCanceledException]::new('Offline provider cancellation.')}
        $state.Context=if($state.Mode -eq 'EMPTY'){$null}else{[pscustomobject]@{Account='fixture@example.invalid';TenantId='fixture-tenant';Scopes=$(if($state.Mode -eq 'INCOMPLETE'){@('User.Read')}else{@($Scopes)})}}
    }finally{$state.Cleanups++}
}
'@
([IO.File]::ReadAllText((Join-Path $root 'Core\SupportTools.Graph.psm1'))+"`r`n"+$provider)|Set-Content -LiteralPath $graphPath -Encoding UTF8
Import-Module $graphPath -Force
$auth=Import-Module (Join-Path $root 'Core\SupportTools.GraphAuthentication.psm1') -Force -PassThru
& $auth {
    function script:Get-SupportToolsGraphAuthenticationHostState {
        $state=[DashboardAuthenticationFixture]::State;$state.HostCaptures++
        $state.AuthContext=$script:SupportToolsGraphAuthenticationContext
        return @{Handle=[IntPtr]11;Existing=[IntPtr[]]@();LastPopup=[IntPtr]::Zero;Attempts=0}
    }
    function script:Find-SupportToolsGraphAuthenticationPopup {
        param($State)if([DashboardAuthenticationFixture]::State.Connections){[IntPtr]22}else{[IntPtr]::Zero}
    }
    function script:Focus-SupportToolsGraphAuthenticationPopup {
        param($State,$Popup)
        $fixture=[DashboardAuthenticationFixture]::State
        if([Threading.Thread]::CurrentThread.ManagedThreadId -ne $fixture.UiThread){throw 'Focus left its UI dispatcher.'}
        $fixture.FocusCalls++;return $true
    }
}

function Test-ToolAuthentication {
    param($Tool,[string]$Mode,[switch]$Manual)
    $ast=Read-TestAst (Join-Path $root $Tool.Path)
    . ([scriptblock]::Create((Get-TestStatement $ast '[xml]$xaml =').Extent.Text))
    $reader=[Xml.XmlNodeReader]::new($xaml);$window=[Windows.Markup.XamlReader]::Load($reader)
    foreach($node in $xaml.SelectNodes('//*[@Name]')){Set-Variable -Name $node.Name -Value $window.FindName($node.Name)}
    $window.Left=-30000;$window.Top=-30000;$window.WindowStartupLocation='Manual';$window.ShowInTaskbar=$false;$window.Show()
    $ComputerNameBox.Text='FIXTUREPC';$supportToolsRoot=$fixtureRoot
    $global:CurrentDevice=$null;$global:GraphConnected=$false;$global:GraphUser=$null;$global:GraphLoginInProgress=$false
    $probe=[hashtable]::Synchronized(@{Mode=$Mode;Context=$null;UiThread=[Threading.Thread]::CurrentThread.ManagedThreadId;Connections=0;Scopes=@();ContextScope='';Release=$false;Cleanups=0;Ticks=0;Queries=0;Results=0;Errors=0;Messages=0;Status='';HostCaptures=0;FocusCalls=0;AuthContext=$null;Violation='';Checks=0})
    [DashboardAuthenticationFixture]::State=$probe
    if($Mode -eq 'CACHED'){$probe.Context=[pscustomobject]@{Account='fixture@example.invalid';TenantId='fixture-tenant';Scopes=@('Device.Read.All','DeviceManagementManagedDevices.Read.All')}}
    function Set-Status {param($Text,$Color)$probe.Status=$Text}
    function Write-OutputLine {param($Text,$Color)}
    function Clear-Output {}
    function Reset-DeviceFields {$global:CurrentDevice=$null}
    function Reset-ResultFields {$global:CurrentDevice=$null}
    function Update-SessionStatusText {}
    function Show-TestMessage {param($Values)$probe.Messages++}
    function Write-RemoveAppsError {param($ErrorRecord,$Operation)$probe.Errors++;$ErrorRecord.Exception.Message}
    function Write-LapsError {param($ErrorRecord,$Operation)$probe.Errors++;$ErrorRecord.Exception.Message}
    function Write-ModuleError {param($ErrorRecord,$Operation)$probe.Errors++;$ErrorRecord.Exception.Message}
    function Read-SupportToolsCredential {throw 'Unexpected real credential prompt.'}
    function Search-ActiveDirectoryDevice {$null}
    function Search-ActiveDirectoryLaps {$null}
    function Get-GraphDeviceByName {
        param($ComputerName)
        $context=Get-SupportToolsGraphContext
        Assert-Test ($context.Account -ceq 'fixture@example.invalid') 'Device lookup must use the authenticated session.'
        $probe.Queries++
        [pscustomobject]@{DisplayName=$ComputerName;Id='fixture-object';DeviceId='fixture-device';TrustType='AzureAd';IsManaged=$true;IsCompliant=$true;ManagementType='MDM';ApproximateLastSignInDateTime=$null;AccountEnabled=$true}
    }
    function Get-GraphDeviceGroupNames {@('Laptop')}
    function Get-DeviceTypeFromGroupNames {'Laptop'}
    function Get-DeviceTypeFromIntuneManagedDevice {'Laptop'}
    function Get-IntuneManagedDevice {
        param($ComputerName,$AzureAdDeviceId)
        Ensure-GraphScopes -Scopes @('DeviceManagementManagedDevices.Read.All')
        [pscustomobject]@{id='fixture-intune';deviceName=$ComputerName;deviceCategoryDisplayName='Laptop';manufacturer='Fixture';model='Fixture';serialNumber='Fixture'}
    }
    function Test-NetworkReachability {[pscustomobject]@{Dns=$false;Ping=$false;WinRM=$false}}
    function New-EntraLapsPortalUrl {param($ObjectId)'https://example.invalid/fixture'}
    function Format-EntraDeviceDetails {param($Device)'Fixture details'}
    function Show-DeviceResult {param($Device)$probe.Results++;$global:CurrentDevice=$Device}
    function Show-Result {param($Result)$probe.Results++;$global:CurrentDevice=$Result}
    $start=switch($Tool.Key){RemoveApps{'Start-RemoveAppsSearch'}LAPS{'Start-LapsLookup'}ScreenConnect{'Start-ScreenConnectSearch'}GlobalProtect{'Start-GlobalProtectPortalSearch'}Labzilla{'Start-LabzillaSearch'}EmployeePortal{'Start-EmployeePortalSearch'}}
    foreach($name in @('Import-RequiredGraphModules','Connect-GraphSession')){. ([scriptblock]::Create((Get-TestFunction $ast $name)))}
    if($Tool.Key -ne 'LAPS'){. ([scriptblock]::Create((Get-TestFunction $ast 'Ensure-GraphScopes')))}
    $search=if($Tool.Key -eq 'LAPS'){'Search-EntraLaps'}else{'Search-EntraDevice'}
    foreach($name in @($search,$start)){. ([scriptblock]::Create((Get-TestFunction $ast $name)))}
    # LAPS has no manual sign-in button any more (the dashboard bar owns it).
    $manualAction={}
    if($Tool.Key -ne 'LAPS'){
        $statement=Get-TestStatement $ast '$ConnectGraphButton.Add_Click('
        $block=$statement.PipelineElements[0].Expression.Arguments[0].ScriptBlock.Extent.Text
        $manualAction=[scriptblock]::Create($block.Substring(1,$block.Length-2).Replace('[System.Windows.MessageBox]::Show(', 'Show-TestMessage -Values @('))
    }
    $startAction=(Get-Command $start -CommandType Function).ScriptBlock
    $timer=[Windows.Threading.DispatcherTimer]::new();$timer.Interval=[TimeSpan]::FromMilliseconds(25)
    $tick=[EventHandler]{
        try{
            $probe.Ticks++
            if($probe.Connections -lt 1){return}
            if(-not $window.Content.IsEnabled -and (Test-SupportToolsGraphSignInActive -Owner $window)){$probe.Checks++}else{throw 'Pending authentication did not protect its owner content.'}
            if($probe.Checks -eq 2){
                & $startAction;& $manualAction
                if($probe.Connections -ne 1 -or $probe.Results -ne 0){throw 'Duplicate handlers resumed another request.'}
                if($Mode -eq 'CANCEL'){if(-not (Send-TestEscape $window)){throw 'The owning window did not handle Escape cancellation.'}}
                elseif($Mode -eq 'CLOSE'){$window.Close()}
                elseif($Mode -eq 'STALE'){$ComputerNameBox.Text='CHANGED'}
            }
            if($probe.Checks -ge 5){$probe.Release=$true}
        }catch{$probe.Violation=$_.Exception.Message;$probe.Release=$true}
    }.GetNewClosure()
    $timer.Add_Tick($tick);$timer.Start()
    try{
        if($Manual){& $manualAction}else{& $startAction}
        $timer.Stop()
        Assert-Test ([string]::IsNullOrEmpty($probe.Violation)) "Responsive owner/duplicate protection: $($Tool.Label) $Mode $($probe.Violation)"
        Assert-Test (-not (Test-SupportToolsGraphSignInActive -Owner $window) -and $window.Content.IsEnabled -and -not $global:GraphLoginInProgress) 'Sign-in must release its guard and restore owner/control state.'
        Assert-Test ($window.OwnedWindows.Count -eq 0 -and -not $window.Topmost) 'Authentication must leave no extra dialog or permanent topmost window.'
        if($Mode -eq 'CACHED'){
            Assert-Test ($probe.Connections -eq 0 -and $probe.HostCaptures -eq 0 -and $probe.FocusCalls -eq 0) 'A cached session must not open/reposition a login or start a provider.'
        }else{
            Assert-Test ($probe.Connections -eq 1 -and $probe.Cleanups -eq 1 -and $probe.Checks -ge 1) 'Authentication must run once outside the dispatcher with protected responsive content.'
            Assert-Test ($probe.AuthContext.Lease.IsReleased) 'Authentication runspace resources must be released.'
            Assert-Test ($probe.ContextScope -ceq 'CurrentUser') 'The shared connector must retain the SDK current-user cache.'
        }
        $success=$Mode -in @('SUCCESS','CACHED')
        Assert-Test ($probe.Queries -eq $(if($success -and -not $Manual){1}else{0}) -and $probe.Results -eq $(if($success -and -not $Manual){1}else{0})) "Only a valid automatic sign-in may resume the captured device lookup: $($Tool.Label) $Mode."
        if($success){
            Assert-Test ($global:GraphConnected -and $global:GraphUser -ceq 'fixture@example.invalid') 'Only valid authentication may publish a connected account.'
            if(-not $Manual){& $startAction;Assert-Test ($probe.Connections -eq $(if($Mode -eq 'CACHED'){0}else{1}) -and $probe.Queries -eq 2) 'Repeated device lookup and Intune scopes must reuse the same authenticated session.'}
        }elseif($Mode -in @('CANCEL','CLOSE','PROVIDERCANCEL')){
            Assert-Test (-not $global:GraphConnected -and $probe.Messages -eq 0 -and $probe.Status -like '*cancelled*') 'Cancellation must return control without a login error dialog or resumed query.'
        }
        if($Mode -eq 'CLOSE'){Pump-TestDispatcher {-not $window.IsVisible};Assert-Test (-not $window.IsVisible) 'Close must finish after asynchronous authentication cleanup.'}
        if($Mode -ne 'CACHED'){
            Assert-Test ($probe.Scopes.Count -eq $(if($Tool.Key -eq 'LAPS'){1}else{2})) 'Each tool must retain exactly its existing lookup permissions.'
        }
    }finally{$probe.Release=$true;$timer.Stop();$timer.Remove_Tick($tick);$window.Close();$reader.Close()}
}

try{
    # AD Tools' Entra fallback is covered by Invoke-ReliabilityTests and Invoke-EntraLookupTests.
    foreach($tool in $graphTools|Where-Object {$_.Key -notin @('PrinterManagement','ADTools')}){
        foreach($mode in @('SUCCESS','CACHED','FAIL','EMPTY','INCOMPLETE','CANCEL','PROVIDERCANCEL','CLOSE','STALE')){Test-ToolAuthentication $tool $mode}
        if($tool.Key -ne 'LAPS'){foreach($mode in @('SUCCESS','CACHED','FAIL','CANCEL','PROVIDERCANCEL','CLOSE')){Test-ToolAuthentication $tool $mode -Manual}}
        "PASS: $($tool.Label) actual automatic/manual handlers, shared runspaces, focus, cache/scopes, duplicate protection, failures, cancellation, close and stale input."
    }
    "PASS: $script:assertions offline dashboard authentication assertions in PowerShell $($PSVersionTable.PSVersion)."
}finally{
    Remove-Module $auth -Force
    $full=[IO.Path]::GetFullPath($fixtureRoot);$parent=[IO.Path]::GetFullPath((Join-Path $root 'tmp\dashboard-authentication-tests'))+'\'
    if(-not $full.StartsWith($parent,[StringComparison]::OrdinalIgnoreCase)){throw 'Unsafe fixture cleanup path.'}
    Remove-Item -LiteralPath $full -Recurse -Force
}
