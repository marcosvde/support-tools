#requires -Version 5.1
[CmdletBinding()]param()
$ErrorActionPreference='Stop'
if([IntPtr]::Size -ne 8 -or [Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA'){throw 'Run this test with 64-bit Windows PowerShell -STA.'}
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName System.Windows.Forms
$root=Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'Core\SupportTools.Background.psm1') -Force
$auth=Import-Module (Join-Path $root 'Core\SupportTools.GraphAuthentication.psm1') -Force -PassThru
Import-Module (Join-Path $root 'PrinterManagement\SupportTools.PrinterAuthentication.psm1') -Force
Add-Type -TypeDefinition @'
using System;
using System.Collections;
using System.Runtime.InteropServices;
public static class SupportToolsGraphAuthenticationFixture { public static Hashtable State; }
public static class SupportToolsGraphAuthenticationNativeFixture {
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr CreateWindowEx(uint ex, string cls, string title, uint style, int x, int y, int w, int h, IntPtr owner, IntPtr menu, IntPtr instance, IntPtr parameter);
    [DllImport("user32.dll")] public static extern bool DestroyWindow(IntPtr window);
    [DllImport("user32.dll")] public static extern bool EnableWindow(IntPtr window, bool enabled);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr window, IntPtr order, int x, int y, int w, int h, uint flags);
}
'@
$fixtureRoot=Join-Path $root ('tmp\printer-auth-tests\'+[guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory -Path (Join-Path $fixtureRoot 'Core') -Force
$graphPath=Join-Path $fixtureRoot 'Core\SupportTools.Graph.psm1'
$mock=@'
function Import-SupportToolsGraphModules { }
function Get-MgContext {
    [CmdletBinding()]param()
    $state=[SupportToolsGraphAuthenticationFixture]::State
    if($state.Mode -eq 'CONTEXTFAIL'){throw 'Synthetic context read failure.'}
    return $state.Context
}
function Connect-MgGraph {
    [CmdletBinding()]param($Scopes,$ContextScope,[switch]$NoWelcome)
    $state=[SupportToolsGraphAuthenticationFixture]::State
    if([Threading.Thread]::CurrentThread.ManagedThreadId -eq $state.UiThread){throw 'Authentication ran on the UI thread.'}
    $state.Connections++;$state.Scopes=@($Scopes);$state.ContextScope=$ContextScope
    try {
        while(-not $state.Release){Start-Sleep -Milliseconds 10}
        if($state.Mode -eq 'FAIL'){throw 'Synthetic sign-in rejection.'}
        if($state.Mode -eq 'PROVIDERCANCEL'){throw [OperationCanceledException]::new('Synthetic provider cancellation.')}
        $state.Context=if($state.Mode -eq 'EMPTY'){$null}else{[pscustomobject]@{Account='fixture@example.invalid';TenantId='fixture-tenant';Scopes=$(if($state.Mode -eq 'INCOMPLETE'){@('Device.Read.All')}else{@($Scopes)})}}
    }
    finally{$state.Cleanups++}
}
'@
((Get-Content -LiteralPath (Join-Path $root 'Core\SupportTools.Graph.psm1') -Raw)+"`r`n"+$mock)|Set-Content -LiteralPath $graphPath -Encoding UTF8
Import-Module $graphPath -Force
$script:assertions=0
function Assert-Test {param([bool]$Condition,[string]$Message)if(-not $Condition){throw $Message};$script:assertions++}
$tokens=$null;$errors=$null
$guiAst=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'PrinterManagement\PrinterManagement_Remote_GUI.ps1'),[ref]$tokens,[ref]$errors)
Assert-Test ($errors.Count -eq 0) 'GUI must parse.'
$authAst=[Management.Automation.Language.Parser]::ParseFile($auth.Path,[ref]$tokens,[ref]$errors)
Assert-Test ($errors.Count -eq 0) 'Authentication module must parse.'
function Get-TestFunction {param($Ast,[string]$Name)$node=@($Ast.EndBlock.Statements|Where-Object{$_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -eq $Name});if($node.Count -ne 1){throw ('Missing function: '+$Name)};$node[0].Extent.Text}
function Get-TestStatement {param([string]$Prefix)$node=@($guiAst.EndBlock.Statements|Where-Object{$_.Extent.Text.StartsWith($Prefix)});if($node.Count -ne 1){throw ('Missing statement: '+$Prefix)};$node[0].Extent.Text}
function Invoke-ActivatedEvent {param($Window)$null=$Window.GetType().GetMethod('OnActivated',[Reflection.BindingFlags]'NonPublic,Instance').Invoke($Window,@([EventArgs]::Empty))}
function Invoke-EscapeEvent {param($Window)$event=[Windows.Input.KeyEventArgs]::new([Windows.Input.Keyboard]::PrimaryDevice,[Windows.PresentationSource]::FromVisual($Window),0,[Windows.Input.Key]::Escape);$event.RoutedEvent=[Windows.Input.Keyboard]::PreviewKeyDownEvent;$Window.RaiseEvent($event);return $event.Handled}
function Wait-TestDispatcher {
    param([scriptblock]$Condition)
    $deadline=[DateTime]::UtcNow.AddSeconds(5)
    while(-not (& $Condition)){
        if([DateTime]::UtcNow -gt $deadline){throw 'Dispatcher wait timed out.'}
        $frame=New-Object Windows.Threading.DispatcherFrame
        $timer=New-Object Windows.Threading.DispatcherTimer
        $timer.Interval=[TimeSpan]::FromMilliseconds(10)
        $tick={$frame.Continue=$false}.GetNewClosure();$timer.Add_Tick($tick);$timer.Start()
        try{[Windows.Threading.Dispatcher]::PushFrame($frame)}finally{$timer.Stop();$timer.Remove_Tick($tick)}
    }
}

# Native checks operate only on this test's windows, never the actual console or sign-in.
& $auth {Initialize-SupportToolsGraphAuthenticationFocus}
$handle=[SupportToolsGraphAuthenticationNativeFixture]::CreateWindowEx(0,'STATIC','Fixture',0x00CF0000,-30000,-30000,180,120,[IntPtr]::Zero,[IntPtr]::Zero,[IntPtr]::Zero,[IntPtr]::Zero)
$popups=@()
try {
    Assert-Test ($handle -ne [IntPtr]::Zero) 'Native fixture must create its own root HWND.'
    Assert-Test (-not [SupportTools.GraphAuthenticationFocus]::IsWindowVisible($handle)) 'Native host fixture must stay hidden.'
    $existingHandle=[SupportToolsGraphAuthenticationNativeFixture]::CreateWindowEx(0,'STATIC','Fixture',[Convert]::ToUInt32('90C00000',16),-30000,-30000,140,100,$handle,[IntPtr]::Zero,[IntPtr]::Zero,[IntPtr]::Zero);$popups+= $existingHandle
    $baseline=[SupportTools.GraphAuthenticationFocus]::OwnedVisiblePopups($handle)
    Assert-Test ($baseline -contains $existingHandle) 'Initial owner snapshot must include existing visible popups.'
    Assert-Test ([SupportTools.GraphAuthenticationFocus]::FindPopup($handle,$baseline) -eq [IntPtr]::Zero) 'Preexisting windows must not be selected.'
    $popupHandle=[SupportToolsGraphAuthenticationNativeFixture]::CreateWindowEx(0,'STATIC','Fixture',[Convert]::ToUInt32('90C00000',16),-30000,-30000,140,100,$handle,[IntPtr]::Zero,[IntPtr]::Zero,[IntPtr]::Zero);$popups+= $popupHandle
    Assert-Test ([SupportTools.GraphAuthenticationFocus]::FindPopup($handle,$baseline) -eq $popupHandle) 'New visible SDK-owned popup must be identified while host remains hidden.'
    $null=[SupportTools.GraphAuthenticationFocus]::FocusPopup($handle,$popupHandle)
    Assert-Test (-not [SupportTools.GraphAuthenticationFocus]::IsWindowVisible($handle)) 'Focusing authentication must never show its console/root host.'
    Assert-Test (-not [SupportTools.GraphAuthenticationFocus]::IsTopmost($popupHandle)) 'Focus must not leave a normally stacked popup topmost.'
    $null=[SupportToolsGraphAuthenticationNativeFixture]::SetWindowPos($popupHandle,[IntPtr](-1),0,0,0,0,0x13);$null=[SupportTools.GraphAuthenticationFocus]::FocusPopup($handle,$popupHandle)
    Assert-Test ([SupportTools.GraphAuthenticationFocus]::IsTopmost($popupHandle)) 'Existing popup topmost state must be preserved.'
    $null=[SupportToolsGraphAuthenticationNativeFixture]::SetWindowPos($popupHandle,[IntPtr](-2),0,0,0,0,0x13);$null=[SupportToolsGraphAuthenticationNativeFixture]::EnableWindow($popupHandle,$false)
    Assert-Test ([SupportTools.GraphAuthenticationFocus]::FindPopup($handle,$baseline) -eq [IntPtr]::Zero) 'Disabled popups must not steal focus from their active child.'
    $null=[SupportToolsGraphAuthenticationNativeFixture]::EnableWindow($popupHandle,$true);$null=[SupportTools.GraphAuthenticationFocus]::ShowWindow($popupHandle,0)
    Assert-Test ([SupportTools.GraphAuthenticationFocus]::FindPopup($handle,$baseline) -eq [IntPtr]::Zero) 'Hidden popup must not be shown by focus polling.'
    Assert-Test (-not [SupportTools.GraphAuthenticationFocus]::FocusPopup($handle,$handle)) 'Host itself must never be a focus target.'
    $otherHandle=[SupportToolsGraphAuthenticationNativeFixture]::CreateWindowEx(0,'STATIC','Fixture',0x10CF0000,-30000,-30000,140,100,[IntPtr]::Zero,[IntPtr]::Zero,[IntPtr]::Zero,[IntPtr]::Zero);$popups+= $otherHandle
    Assert-Test (-not [SupportTools.GraphAuthenticationFocus]::FocusPopup($handle,$otherHandle)) 'Unrelated windows must not be modified or focused.'
    Assert-Test (-not [SupportTools.GraphAuthenticationFocus]::IsWindowVisible($handle)) 'All native checks must preserve hidden host visibility.'
}finally{foreach($popupWindow in $popups){$null=[SupportToolsGraphAuthenticationNativeFixture]::DestroyWindow($popupWindow)};$null=[SupportToolsGraphAuthenticationNativeFixture]::DestroyWindow($handle)}

# The state machine, wait frame, GUI wrappers/handlers and workers remain actual source.
& $auth {
    function script:Get-SupportToolsGraphAuthenticationHostState {
        $state=[SupportToolsGraphAuthenticationFixture]::State
        $state.AuthContext=$script:SupportToolsGraphAuthenticationContext;$state.HostCaptures++
        if($state.Mode -eq 'HOSTFAIL'){throw 'Synthetic host inspection failure.'}
        if($state.Mode -eq 'NOHOST'){return $null}
        return @{Handle=[IntPtr]11;Existing=[IntPtr[]]@();LastPopup=[IntPtr]::Zero;Attempts=0}
    }
    function script:Find-SupportToolsGraphAuthenticationPopup {
        param($State)
        $fixture=[SupportToolsGraphAuthenticationFixture]::State
        if($fixture.Connections -eq 0 -or $fixture.Mode -eq 'NOPOPUP'){return [IntPtr]::Zero}
        return $fixture.Popup
    }
    function script:Focus-SupportToolsGraphAuthenticationPopup {
        param($State,$Popup)
        $fixture=[SupportToolsGraphAuthenticationFixture]::State
        if([Threading.Thread]::CurrentThread.ManagedThreadId -ne $fixture.UiThread){throw 'Focus left the UI thread.'}
        $fixture.FocusCalls++;$fixture.FocusedPopup=$Popup
        if($fixture.Mode -eq 'FOCUSFAIL'){throw 'Synthetic focus failure.'}
        return ($fixture.Mode -ne 'DENIED')
    }
}

function Invoke-AuthenticationCase {
    param([string]$Mode,[switch]$ExplicitButton,[switch]$ScopeExpansion,[switch]$AutomaticSearch)
    . ([scriptblock]::Create((Get-TestStatement '[xml]$xaml =')))
    $reader=New-Object Xml.XmlNodeReader $xaml;$window=[Windows.Markup.XamlReader]::Load($reader)
    foreach($node in $xaml.SelectNodes('//*[@Name]')){Set-Variable -Name $node.Name -Value $window.FindName($node.Name)}
    $window.Left=-30000;$window.Top=-30000;$window.WindowStartupLocation='Manual';$window.ShowInTaskbar=$false;$window.Topmost=($Mode -eq 'TOPMOST');$window.Show()
    $ToolRoot=if($Mode -eq 'STARTFAIL'){Join-Path $fixtureRoot 'missing'}else{$fixtureRoot}
    $script:PrinterWindowClosed=$false;$script:PrinterGraphSignInActive=$false;$script:PrinterWritePending=$false
    $script:PrinterReadState=@{Operation=$null};$script:PrinterWriteState=@{Operation=$null}
    $global:IsBusy=$false;$global:CurrentDevice=$null;$global:GraphConnected=$false;$global:GraphUser=$null
    $global:RemoteWriteActionsAvailable=$false;$global:RemoteInventory=@();$global:LastInventoryMethod=''
    $fixture=[hashtable]::Synchronized(@{Mode=$Mode;UiThread=[Threading.Thread]::CurrentThread.ManagedThreadId;Release=$false;Connections=0;Cleanups=0;Context=$null;Scopes=@();ContextScope='';HostCaptures=0;AuthContext=$null;Ticks=0;ActionSent=$false;Failure=$null;SearchStages=0;SearchFailure=$null;SearchGraph=$null;FocusCalls=0;Popup=[IntPtr]22;FocusedPopup=[IntPtr]::Zero;Stage=0;Logs=(New-Object 'System.Collections.Generic.List[string]')})
    if($ScopeExpansion){$fixture.Context=[pscustomobject]@{Account='fixture@example.invalid';TenantId='fixture-tenant';Scopes=@('Device.Read.All','User.Read')}}
    if($Mode -eq 'CACHED'){$fixture.Context=[pscustomobject]@{Account='fixture@example.invalid';TenantId='fixture-tenant';Scopes=@('device.read.all','DeviceManagementManagedDevices.Read.All')}}
    [SupportToolsGraphAuthenticationFixture]::State=$fixture
    function Import-RequiredGraphModules { }
    function Update-SessionLabels { }
    function Update-ActionButtons { if($Mode -eq 'EARLYCLOSE' -and $window.IsVisible){$window.Close()} }
    function Set-FooterStatus {param($Message)$FooterStatusText.Text=$Message}
    function Write-Log {param($Message,$Level) if([Threading.Thread]::CurrentThread.ManagedThreadId -ne $fixture.UiThread){throw 'Authentication log left the owning UI thread.'}; $fixture.Logs.Add($Message)}
    function Write-ModuleError {param($ErrorRecord,$Operation)$fixture.Failure=$ErrorRecord.Exception;return 'Synthetic safe login error.'}
    foreach($name in @('Connect-GraphSession','Ensure-GraphScopes','Set-Busy')){. ([scriptblock]::Create((Get-TestFunction $guiAst $name)))}
    . ([scriptblock]::Create((Get-TestStatement '$window.Add_Closing(')))
    if($AutomaticSearch){
        . ([scriptblock]::Create((Get-TestFunction $guiAst 'Complete-PrinterSearchStage')))
        $ComputerNameBox.Text='FIXTURE'
        function Test-PrinterSearchTarget {param($Context)return (-not $script:PrinterWindowClosed -and $ComputerNameBox.Text -eq $Context.SearchText)}
        function Start-PrinterSearchStage {param($Context)$fixture.SearchStages++;$fixture.SearchGraph=$Context.Graph}
        function Set-PrinterSearchFailure {param($Context,$Message)$fixture.SearchFailure=$Message}
    }
    if($ExplicitButton){. ([scriptblock]::Create((Get-TestStatement '$ConnectGraphButton.Add_Click(')))}
    $pulse=New-Object Windows.Threading.DispatcherTimer;$pulse.Interval=[TimeSpan]::FromMilliseconds(20)
    $tick={
        try {
            $fixture.Ticks++
            if($fixture.Ticks -gt 500){throw ('Authentication fixture timed out: {0}; connections={1}; host captures={2}; focus={3}.' -f $Mode,$fixture.Connections,$fixture.HostCaptures,$fixture.FocusCalls)}
            if($Mode -eq 'FOCUSFAIL'){return}
            if($fixture.Connections -gt 0 -and $fixture.Ticks -ge 3 -and ($fixture.FocusCalls -gt 0 -or $Mode -in @('NOHOST','NOPOPUP')) -and -not $fixture.ActionSent){
                if($Mode -in @('REFOCUS','NEWPOPUP')){
                    if($fixture.Stage -eq 0){$fixture.Stage=1;if($Mode -eq 'REFOCUS'){Invoke-ActivatedEvent $window}else{$fixture.Popup=[IntPtr]23};return}
                    if($fixture.FocusCalls -lt 2){return}
                    Assert-Test ($fixture.FocusCalls -eq 2) 'Only explicit module activation or a new popup may recover focus.'
                }
                if($Mode -in @('QUIET','DENIED') -and $fixture.Ticks -lt 25){return}
                Assert-Test ($window.OwnedWindows.Count -eq 0 -and $window.IsEnabled) 'Authentication must not add a dialog or disable the module window.'
                Assert-Test ($fixture.AuthContext.State.Operation -and $fixture.Cleanups -eq 0) ($Mode+': actual authentication worker must remain pending while dispatcher responds.')
                $fixture.ActionSent=$true
                if($Mode -eq 'QUIET'){Assert-Test ($fixture.FocusCalls -eq 1) 'An already focused popup must not continually take focus.'}
                if($Mode -eq 'DENIED'){Assert-Test ($fixture.FocusCalls -eq 3) 'Automatic foreground retries must be bounded.'}
                $duplicate=$null
                try{Invoke-SupportToolsGraphSignIn -Owner $window -Scopes @('Device.Read.All') -GraphModulePath $graphPath|Out-Null}catch{$duplicate=$_.Exception}
                Assert-Test ($duplicate.Message -like '*already in progress*' -and $fixture.Connections -eq 1) 'A reentrant sign-in must not create another worker.'
                if($ExplicitButton){
                    Assert-Test ($global:IsBusy -and -not $ConnectGraphButton.IsEnabled -and $ExitButton.IsEnabled) 'Manual sign-in must guard actions and retain EXIT.'
                    $ConnectGraphButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                    Assert-Test ($fixture.Connections -eq 1) 'Duplicate button requests must be ignored.'
                }
                if($Mode -eq 'CANCEL'){Assert-Test (Invoke-EscapeEvent $window) 'Escape must request asynchronous sign-in cancellation.'}
                elseif($Mode -eq 'CLOSE'){$window.Close();Assert-Test ($window.IsVisible -and -not $script:PrinterWindowClosed) 'Module X must wait for authentication cleanup before marking the window closed.'}
                else{if($Mode -eq 'STALE'){$ComputerNameBox.Text='CHANGED'};$fixture.Release=$true}
            }
        }
        catch{$fixture.Failure=$_.Exception;$fixture.Release=$true;if($fixture.AuthContext -and -not $fixture.AuthContext.Done){$null=Request-SupportToolsGraphSignInClose -Owner $window}}
    }.GetNewClosure()
    $pulse.Add_Tick($tick);$pulse.Start();$failure=$null
    try {
        try{
            if($AutomaticSearch){Complete-PrinterSearchStage -Context @{SearchText='FIXTURE';NextStage='Entra';Stage='AD';Credential=$null};if($fixture.SearchFailure){$failure=[OperationCanceledException]::new($fixture.SearchFailure)}}
            elseif($ExplicitButton){$ConnectGraphButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))}
            else{Connect-GraphSession;Ensure-GraphScopes -Scopes @('Device.Read.All')}
        }catch{$failure=$_.Exception}
        if($fixture.Failure){throw $fixture.Failure}
        if($Mode -eq 'EARLYCLOSE'){
            Assert-Test ($script:PrinterWindowClosed -and -not $window.IsVisible) 'Close during action disablement must exit before sign-in.'
            Assert-Test ($fixture.Connections -eq 0 -and $fixture.HostCaptures -eq 0 -and -not $global:GraphConnected) 'An already closed module must not start authentication.'
            $closedFailure=$null
            try{Invoke-SupportToolsGraphSignIn -Owner $window -Scopes @('Device.Read.All') -GraphModulePath $graphPath|Out-Null}catch{$closedFailure=$_.Exception}
            Assert-Test ($closedFailure -is [OperationCanceledException]) 'Closed-owner direct calls must be rejected before reading context or starting a worker.'
            return
        }
        if($Mode -eq 'CLOSE'){Wait-TestDispatcher {-not $window.IsVisible};Assert-Test $script:PrinterWindowClosed 'Deferred close must complete after lease release.'}
        $expectedFailure=$Mode -in @('FAIL','EMPTY','INCOMPLETE','CANCEL','CLOSE','STARTFAIL','HOSTFAIL','CONTEXTFAIL','FOCUSFAIL','PROVIDERCANCEL')
        if($ExplicitButton -and $Mode -in @('CANCEL','PROVIDERCANCEL')){Assert-Test ($failure -eq $null -and $FooterStatusText.Text -eq 'Microsoft sign-in cancelled.') 'Manual cancellation must restore control without another message box.'}
        else{Assert-Test (($null -ne $failure) -eq $expectedFailure) ($Mode+': expected outcome.')}
        Assert-Test ($window.OwnedWindows.Count -eq 0 -and $window.Topmost -eq ($Mode -eq 'TOPMOST')) 'No extra dialog or permanent topmost change may remain.'
        Assert-Test (-not $script:PrinterGraphSignInActive -and -not (Request-SupportToolsGraphSignInClose -Owner $window)) 'Finished/cached/failed sign-in must release both module guards.'
        if($expectedFailure){Assert-Test (-not $global:GraphConnected -and $null -eq $global:GraphUser) 'Failed/cancelled login must not claim a connected session.'}
        else{Assert-Test ($global:GraphConnected -and $global:GraphUser -eq 'fixture@example.invalid') 'Verified or cached sign-in must publish its account.'}
        if($Mode -in @('CACHED','CONTEXTFAIL')){Assert-Test ($fixture.HostCaptures -eq 0 -and $fixture.Connections -eq 0 -and $fixture.FocusCalls -eq 0) 'Cache/context read paths must avoid native focus and reconnects.'}
        elseif($Mode -eq 'HOSTFAIL'){Assert-Test ($fixture.Connections -eq 0) 'Host inspection failure must not start a worker.'}
        else{
            Assert-Test ($fixture.AuthContext.Lease.IsReleased -and $null -eq $fixture.AuthContext.State.Operation) 'All started workers must release authentication ownership.'
            if($Mode -ne 'STARTFAIL'){
                Assert-Test ($fixture.Ticks -ge 3 -and $fixture.Connections -eq 1 -and $fixture.Cleanups -eq 1) 'Dispatcher must respond and worker must clean up once.'
                Assert-Test ($fixture.ContextScope -eq 'CurrentUser' -and $fixture.Scopes -icontains 'DeviceManagementManagedDevices.Read.All') 'Actual shared connector must preserve cache and lookup permissions.'
                Assert-Test (@($fixture.Scopes|Where-Object{$_ -ieq 'Device.Read.All'}).Count -eq 1) 'Scope union must remain deduplicated.'
                if($ScopeExpansion){Assert-Test ($fixture.Scopes -icontains 'User.Read') 'Existing scopes must be preserved.'}
            }
        }
        if($Mode -in @('NOHOST','NOPOPUP')){Assert-Test ($fixture.FocusCalls -eq 0) 'Absent owned popup must not cause guessed focus or console display.'}
        if($Mode -in @('CANCEL','CLOSE','PROVIDERCANCEL') -and -not $ExplicitButton){Assert-Test ($failure -is [OperationCanceledException]) ($Mode+': cancellation must return a distinct outcome; got '+$failure.GetType().FullName)}
        if($Mode -ne 'CLOSE'){
            $before=$fixture.FocusCalls;Invoke-ActivatedEvent $window
            Assert-Test (-not (Invoke-EscapeEvent $window) -and $fixture.FocusCalls -eq $before) 'Temporary activation/keyboard handlers must be removed after completion.'
        }
        if($ExplicitButton){Assert-Test (-not $global:IsBusy -and $ConnectGraphButton.IsEnabled -and $SearchDeviceButton.IsEnabled) 'Manual sign-in must restore normal action enablement.'}
        if($AutomaticSearch){
            Assert-Test ($fixture.SearchStages -eq $(if($Mode -eq 'SUCCESS'){1}else{0})) 'Discovery may continue only after valid sign-in with the same input.'
            if($Mode -eq 'SUCCESS'){Assert-Test ($fixture.SearchGraph.Account -eq 'fixture@example.invalid' -and $fixture.SearchGraph.TenantId -eq 'fixture-tenant') 'Discovery must bind the verified session.'}
            if($Mode -eq 'STALE'){Assert-Test ($FooterStatusText.Text -like '*input changed*') 'Stale discovery input must discard the old result.'}
        }
    }
    finally{$fixture.Release=$true;$pulse.Stop();$pulse.Remove_Tick($tick);$window.Close();$reader.Close()}
}

try{
    foreach($sample in @(
        @{Exception=[OperationCanceledException]::new('Fixture cancellation');Expected=$true},
        @{Exception=[InvalidOperationException]::new('Fixture wrapper',[OperationCanceledException]::new('Fixture cancellation'));Expected=$true},
        @{Exception=[UnauthorizedAccessException]::new('Denied, not a user cancel');Expected=$false}
    )){
        $record=[Management.Automation.ErrorRecord]::new($sample.Exception,'Fixture',[Management.Automation.ErrorCategory]::NotSpecified,$null)
        $cancelled=& $auth {param($Failure) Test-SupportToolsGraphAuthenticationCancellation -Failure $Failure} $record
        Assert-Test ($cancelled -eq $sample.Expected) 'Typed cancellation must be distinguished from permission denial.'
    }
    foreach($mode in @('SUCCESS','TOPMOST','CACHED','FAIL','EMPTY','INCOMPLETE','CANCEL','CLOSE','STARTFAIL','HOSTFAIL','CONTEXTFAIL','FOCUSFAIL','PROVIDERCANCEL','NOHOST','NOPOPUP','REFOCUS','NEWPOPUP','QUIET','DENIED')){Invoke-AuthenticationCase $mode}
    Invoke-AuthenticationCase SUCCESS -ScopeExpansion
    foreach($mode in @('SUCCESS','CACHED','CANCEL','PROVIDERCANCEL','EARLYCLOSE')){Invoke-AuthenticationCase $mode -ExplicitButton}
    foreach($mode in @('SUCCESS','CANCEL','STALE')){Invoke-AuthenticationCase $mode -AutomaticSearch}
    Assert-Test ($authAst.Extent.Text -notmatch 'ShowDialog|SHOW SIGN-IN|SignInStatus|Set-MgGraphOption|DisableWam|UseDeviceCode') 'Authentication must have no extra UI or broker-policy override.'
    'PASS: actual owned-popup detection/focus with hidden host, automatic/recovered/bounded focus, responsive runspaces, no extra dialog, cache/scopes, cancellation/close cleanup and discovery/manual guards.'
    "PASS: $script:assertions offline printer authentication assertions in PowerShell $($PSVersionTable.PSVersion)."
}finally{Remove-Module $auth -Force}
