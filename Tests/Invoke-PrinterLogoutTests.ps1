#requires -Version 5.1
[CmdletBinding()]param()
$ErrorActionPreference='Stop'
if([IntPtr]::Size -ne 8 -or [Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA'){throw 'Run with 64-bit Windows PowerShell -STA.'}
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName System.Windows.Forms
Add-Type -TypeDefinition @'
using System;
using System.Collections;
public static class PrinterLogoutFixture {
    public static Hashtable State;
    public static void Show(object owner, string message, string title, string buttons, string icon) {
        State["Dialogs"] = (int)State["Dialogs"] + 1;
        State["DialogOwner"] = owner;
        State["DialogMessage"] = message;
        State["BusyAtDialog"] = (bool)State["Busy"];
    }
}
'@
$root=Split-Path -Parent $PSScriptRoot
$graph=Import-Module (Join-Path $root 'Core\SupportTools.Graph.psm1') -Force -PassThru
& $graph {
    function script:Get-MgContext {
        [CmdletBinding()]param()
        $state=[PrinterLogoutFixture]::State
        $state.Reads++
        if($state.Mode -eq 'READFAIL' -or ($state.Mode -eq 'POSTREADFAIL' -and $state.Reads -gt 1)){throw 'Synthetic context read failure.'}
        $state.Context
    }
    function script:Connect-MgGraph {
        [CmdletBinding()]param($Scopes,$ContextScope,[switch]$NoWelcome)
        ([PrinterLogoutFixture]::State).Connections++
        throw 'Logout must never initiate Microsoft sign-in.'
    }
    function script:Disconnect-MgGraph {
        [CmdletBinding()]param()
        $state=[PrinterLogoutFixture]::State
        $state.Disconnects++
        if($state.Mode -eq 'DENIED'){throw [UnauthorizedAccessException]::new('Synthetic cache access denial.')}
        if($state.Mode -eq 'PARTIAL'){$state.Context=$null;throw [IO.IOException]::new('Synthetic authentication-record cleanup failure.')}
        if($state.Mode -in @('RACE','RACEACTIVE','FOREIGN','WRONGTYPE','WRONGMESSAGE')){
            if($state.Mode -ne 'RACEACTIVE'){$state.Context=$null}
            $message=if($state.Mode -eq 'WRONGMESSAGE'){'Synthetic different failure.'}else{'No application to sign out from.'}
            $exception=if($state.Mode -eq 'WRONGTYPE'){[IO.IOException]::new($message)}else{[ArgumentException]::new($message)}
            $id=if($state.Mode -eq 'FOREIGN'){'ForeignLogout'}else{'Microsoft.Graph.PowerShell.Authentication.Cmdlets.DisconnectMgGraph'}
            $PSCmdlet.ThrowTerminatingError([Management.Automation.ErrorRecord]::new($exception,$id,[Management.Automation.ErrorCategory]::CloseError,$null))
        }
        if($state.Mode -ne 'RETAINED'){$state.Context=$null}
    }
}
$script:assertions=0
function Assert-Test {param([bool]$Condition,[string]$Message)if(-not $Condition){throw $Message};$script:assertions++}
$tokens=$null;$errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'PrinterManagement\PrinterManagement_Remote_GUI.ps1'),[ref]$tokens,[ref]$errors)
Assert-Test ($errors.Count -eq 0) 'Printer Management must parse.'
function Get-TestFunction {
    param([string]$Name)
    $nodes=@($ast.EndBlock.Statements|Where-Object{$_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -eq $Name})
    if($nodes.Count -ne 1){throw ('Missing actual function: '+$Name)}
    $nodes[0].Extent.Text
}
function Get-TestStatement {
    param([string]$Prefix)
    $nodes=@($ast.EndBlock.Statements|Where-Object{$_.Extent.Text.StartsWith($Prefix)})
    if($nodes.Count -ne 1){throw ('Missing actual statement: '+$Prefix)}
    $nodes[0].Extent.Text
}
function Reset-TestState {
    param([string]$Mode)
    $state=@{Mode=$Mode;Context=[pscustomobject]@{Account='fixture@example.invalid';TenantId='fixture-tenant';Scopes=@('Device.Read.All','DeviceManagementManagedDevices.Read.All')};Reads=0;Disconnects=0;Connections=0;Imports=0;Dialogs=0;DialogOwner=$null;DialogMessage='';BusyAtDialog=$false;Busy=$false;Errors=0;Labels=0;Injected=$false;Logs=(New-Object 'System.Collections.Generic.List[string]')}
    if($Mode -eq 'EMPTY'){$state.Context=$null}
    [PrinterLogoutFixture]::State=$state
    return $state
}
function Import-RequiredGraphModules {([PrinterLogoutFixture]::State).Imports++}
. ([scriptblock]::Create((Get-TestFunction 'Disconnect-PrinterGraphSession')))

try {
    foreach($mode in @('SUCCESS','EMPTY','RACE','DENIED','PARTIAL','RETAINED','RACEACTIVE','FOREIGN','WRONGTYPE','WRONGMESSAGE','READFAIL','POSTREADFAIL')){
        $state=Reset-TestState $mode
        $result=$null;$failure=$null
        try{$result=Disconnect-PrinterGraphSession}catch{$failure=$_}
        $expectedFailure=$mode -notin @('SUCCESS','EMPTY','RACE')
        Assert-Test (($null -ne $failure) -eq $expectedFailure) ($mode+': helper must distinguish the exact no-session condition from real failures.')
        Assert-Test ($state.Connections -eq 0 -and $state.Imports -eq 1) ($mode+': logout must never create or restore a login.')
        if($expectedFailure){Assert-Test ($null -eq $result) ($mode+': failed or unverified cleanup must not return success.')}
        else{Assert-Test ($result.State -eq $(if($mode -eq 'SUCCESS'){'SignedOut'}else{'NoActiveSession'})) ($mode+': explicit logout and absent process context must remain distinct.')}
        Assert-Test ($state.Disconnects -eq $(if($mode -in @('EMPTY','READFAIL')){0}else{1})) ($mode+': SDK logout must be called at most once, only after a context check.')
        if($mode -eq 'SUCCESS'){
            $again=Disconnect-PrinterGraphSession
            Assert-Test ($again.State -eq 'NoActiveSession' -and $state.Disconnects -eq 1) 'A second logout after success must be idempotent without reconnecting or claiming a second cache removal.'
        }
    }
    'PASS: actual module-local logout helper and shared SDK wrapper, empty/repeated sessions, exact race evidence, verification and real/partial cleanup failures.'

    foreach($mode in @('SUCCESS','EMPTY','RACE','DENIED','PARTIAL','RETAINED','FOREIGN','READFAIL','POSTREADFAIL','DUPLICATE','BUSY','SIGNIN','CLOSED','EARLYCLOSE')){
        $state=Reset-TestState $mode
        . ([scriptblock]::Create((Get-TestStatement '[xml]$xaml =')))
        $reader=New-Object Xml.XmlNodeReader $xaml
        $window=[Windows.Markup.XamlReader]::Load($reader)
        foreach($node in $xaml.SelectNodes('//*[@Name]')){Set-Variable -Name $node.Name -Value $window.FindName($node.Name)}
        $window.Left=-30000;$window.Top=-30000;$window.WindowStartupLocation='Manual';$window.ShowInTaskbar=$false
        $script:PrinterWindowClosed=$false;$script:PrinterGraphSignInActive=($mode -eq 'SIGNIN')
        $script:PrinterWritePending=$false;$script:PrinterWriteState=@{Operation=$null};$script:PrinterReadState=@{Operation=$null}
        $global:IsBusy=($mode -eq 'BUSY');$state.Busy=$global:IsBusy
        $global:GraphConnected=$true;$global:GraphUser='fixture@example.invalid'
        $global:CurrentDevice=$null;$global:RemoteInventory=@();$global:RemoteWriteActionsAvailable=$false;$global:LastInventoryMethod=''
        $FooterStatusText.Text='Previous status.'
        function Update-ActionButtons {
            $state.Busy=$global:IsBusy
            if($global:IsBusy -and -not $state.Injected){
                $state.Injected=$true
                if($mode -eq 'DUPLICATE'){$DisconnectGraphButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))}
                if($mode -eq 'EARLYCLOSE'){$window.Close()}
            }
        }
        function Update-SessionLabels {$state.Labels++}
        function Write-Log {param($Message,$Level)$state.Logs.Add($Message)}
        function Write-ModuleError {param($ErrorRecord,$Operation)$state.Errors++;return 'Synthetic safe logout failure.'}
        function Stop-SupportToolsBackgroundRead {param($State)if($State.Operation){throw 'Unexpected running fixture read.'}}
        . ([scriptblock]::Create((Get-TestFunction 'Set-FooterStatus')))
        . ([scriptblock]::Create((Get-TestFunction 'Set-Busy')))
        . ([scriptblock]::Create((Get-TestStatement '$window.Add_Closing(')))
        . ([scriptblock]::Create((Get-TestStatement '$DisconnectGraphButton.Add_Click(').Replace('[System.Windows.MessageBox]::Show','[PrinterLogoutFixture]::Show')))
        try {
            $window.Show()
            if($mode -eq 'CLOSED'){$window.Close()}
            $DisconnectGraphButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
            $expectedError=$mode -in @('DENIED','PARTIAL','RETAINED','FOREIGN','READFAIL','POSTREADFAIL')
            $ignored=$mode -in @('BUSY','SIGNIN','CLOSED','EARLYCLOSE')
            Assert-Test ($state.Dialogs -eq $(if($expectedError){1}else{0}) -and $state.Errors -eq $state.Dialogs) ($mode+': only real/unverified failures may show an error.')
            Assert-Test ($state.Connections -eq 0) ($mode+': GUI logout must never launch sign-in.')
            if($ignored){
                Assert-Test ($state.Disconnects -eq 0 -and $state.Imports -eq 0) ($mode+': busy/sign-in/closed guards must precede SDK operations.')
                Assert-Test ($global:GraphConnected -and $global:GraphUser -eq 'fixture@example.invalid') ($mode+': an ignored request must preserve displayed session state.')
            }
            elseif($expectedError){
                Assert-Test ([object]::ReferenceEquals($state.DialogOwner,$window) -and $state.BusyAtDialog) ($mode+': failure dialog must be owned, with duplicate actions disabled until dismissal.')
                Assert-Test ($FooterStatusText.Text -eq 'Azure logout failed. Saved sign-in removal was not confirmed.') ($mode+': failure must replace a stale success footer.')
                if($mode -in @('PARTIAL','FOREIGN')){Assert-Test (-not $global:GraphConnected -and $null -eq $global:GraphUser) ($mode+': failure after context removal must synchronize displayed state without claiming cache cleanup.')}
                else{Assert-Test ($global:GraphConnected -and $global:GraphUser -eq 'fixture@example.invalid') ($mode+': retained/unreadable context must not be falsely reported disconnected.')}
            }
            else{
                Assert-Test (-not $global:GraphConnected -and $null -eq $global:GraphUser) ($mode+': verified logout or absent context must clear stale connected labels.')
                if($mode -in @('EMPTY','RACE')){Assert-Test ($FooterStatusText.Text -like 'No active Azure session*Saved Microsoft sign-in may still be reused.') ($mode+': absent process session must not claim stored cache removal.')}
                else{Assert-Test ($FooterStatusText.Text -eq 'Azure signed out. Other tools may need to sign in again.' -and $state.Disconnects -eq 1) ($mode+': verified logout must succeed once, including reentrant attempts.')}
            }
            if(-not $script:PrinterWindowClosed -and $mode -notin @('BUSY','SIGNIN')){Assert-Test (-not $global:IsBusy -and $DisconnectGraphButton.IsEnabled -and $SearchDeviceButton.IsEnabled) ($mode+': controls must recover after success, no-session or error.')}
            if($mode -eq 'SUCCESS'){
                $DisconnectGraphButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                Assert-Test ($state.Disconnects -eq 1 -and $state.Dialogs -eq 0 -and $FooterStatusText.Text -like 'No active Azure session*') 'Repeated actual WPF clicks must not throw after an earlier successful logout.'
            }
            if($mode -eq 'EARLYCLOSE'){Assert-Test (-not $window.IsVisible -and $script:PrinterWindowClosed) 'Close processed by Set-Busy must stop logout before any SDK call.'}
            if($mode -eq 'PARTIAL'){Assert-Test (@($state.Logs|Where-Object{$_ -like '*logout completed*'}).Count -eq 0) 'Partial cache failure must never emit a successful logout log.'}
        }
        finally{$script:PrinterGraphSignInActive=$false;$window.Close();$reader.Close();$global:IsBusy=$false}
    }
    'PASS: actual WPF logout binding, busy/sign-in/close guards, reentry, repeated clicks, neutral absent-session feedback, owned failures, partial-state synchronization and control recovery.'
    "PASS: $script:assertions offline printer logout assertions in PowerShell $($PSVersionTable.PSVersion)."
}
finally{Remove-Module $graph -Force}
