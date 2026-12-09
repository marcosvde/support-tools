#requires -Version 5.1
[CmdletBinding()]param()
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework
$root=Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module (Join-Path $root 'Core\SupportTools.Background.psm1') -Force
$script:Count=0
function Assert-Test {param([bool]$Condition,[string]$Message)if(-not $Condition){throw $Message};$script:Count++}
function Wait-UserFixture {
    param([scriptblock]$Until)
    $frame=[Windows.Threading.DispatcherFrame]::new();$watch=[Diagnostics.Stopwatch]::StartNew();$timer=[Windows.Threading.DispatcherTimer]::new();$timer.Interval=[timespan]::FromMilliseconds(15)
    $tick=[EventHandler]{if((& $Until) -or $watch.Elapsed.TotalSeconds -gt 8){$frame.Continue=$false}}.GetNewClosure();$timer.Add_Tick($tick);$timer.Start()
    try{[Windows.Threading.Dispatcher]::PushFrame($frame)}finally{$timer.Stop();$timer.Remove_Tick($tick)}
    if(-not (& $Until)){throw 'User background fixture timed out.'}
}
$fixtureRoot=Join-Path $root ('tmp\printer-user-background\'+[guid]::NewGuid().ToString('N'));New-Item -ItemType Directory -Path $fixtureRoot -Force|Out-Null
$inventory=Join-Path $fixtureRoot 'Inventory.psm1';[IO.File]::WriteAllText($inventory,'# Isolated fixture inventory module.')
$userModule=Join-Path $fixtureRoot 'User.psm1'
[IO.File]::WriteAllText($userModule,@'
function Invoke-PrinterUserOperation {
 param($Action,$Device,$Credential,$Row,$Session,$Choice,$Fingerprint)
 $p=$Device.Probe;$p.Starts++;$p.Thread=[Threading.Thread]::CurrentThread.ManagedThreadId;$p.Action=$Action;$p.Session=$Session;$p.Choice=$Choice
 try {
  while(-not $p.Gate){Start-Sleep -Milliseconds 10}
  if($p.Mode -eq 'Failure'){throw 'Fixture endpoint failed.'}
  $result=if($Action -eq 'ListUsers'){[pscustomobject]@{Status='Read';Users=@($p.Users)}}elseif($Action -eq 'ReadPreferences'){[pscustomobject]@{Status='Read';Options=@($p.Bin);Current=$p.Bin;OutputBin='Bin 3';Fingerprint=('A'*64)}}elseif($Action -eq 'PrintTestPage'){[pscustomobject]@{Status='Submitted';JobId=7;OutputBin='Bin 3'}}else{[pscustomobject]@{Status='Completed';OutputBin='Bin 4'}}
  [pscustomobject]@{Action=$Action;TargetName=$(if($p.Mode -eq 'WrongTarget'){'other.example.invalid'}else{$Device.Name});PrinterName=$Row.PrinterName;Session=$Session;Result=$result}
 } finally {$p.Cleaned++}
}
Export-ModuleMember -Function Invoke-PrinterUserOperation
'@,[Text.UTF8Encoding]::new($true))
$tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'PrinterManagement\PrinterManagement_Remote_GUI.ps1'),[ref]$tokens,[ref]$errors)
foreach($name in @('Get-ObjectValue','Test-PrinterInventoryTarget')){. ([scriptblock]::Create(($ast.EndBlock.Statements | Where-Object {$_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -eq $name}).Extent.Text))}

function Test-UserBackground {
    param([string]$Action,[string]$Mode)
    . (Join-Path $root 'PrinterManagement\PrinterManagement.UserPrinting.ps1')
    $window=[Windows.Window]::new();$window.WindowStartupLocation='Manual';$window.Left=-10000;$window.Top=-10000;$window.ShowInTaskbar=$false;$window.ShowActivated=$false;$window.Show()
    $dialog=[Windows.Markup.XamlReader]::Parse((Get-PrinterUserXaml));$dialog.Owner=$window
    $v=@{Window=$dialog;Busy=$false;Closed=$false;Preferences=$null;AutoPrint=($Mode -eq 'AutoPrint')}
    foreach($pair in @{Session='UserSession';Bin='UserOutputBin';Status='UserPreferenceStatus';Footer='UserFooter';Progress='UserProgress';Reload='UserReload';Print='UserPrintPage';Apply='UserApply';Close='UserClose'}.GetEnumerator()){$v[$pair.Key]=$dialog.FindName($pair.Value)}
    $script:PrinterUserView=$v;$script:PrinterReadState=@{Operation=$null};$script:PrinterWriteState=@{Operation=$null};$script:PrinterWritePending=$false;$script:PrinterWindowClosed=$false;$global:IsBusy=$false
    $session=[pscustomobject]@{Account='EXAMPLE\Fixture';Sid='S-1-5-21-1-2-3-1001';SessionId=1;LogonTime=12345}
    $bin=[pscustomobject]@{FeatureNamespace='urn:fixture:settings';FeatureName='JobOutputBin';OptionNamespace='urn:fixture:lexmark';OptionName='Bin3';Display='Bin 3'}
    $different=[pscustomobject]@{FeatureNamespace='urn:fixture:settings';FeatureName='JobOutputBin';OptionNamespace='urn:fixture:lexmark';OptionName='Bin4';Display='Bin 4'}
    $users=@($session)
    if($Mode -eq 'EmptyUsers'){$users=@()}
    if($Mode -eq 'MultipleUsers'){$users+=([pscustomobject]@{Account='EXAMPLE\Other';Sid='S-1-5-21-1-2-3-1002';SessionId=2;LogonTime=222})}
    $p=[hashtable]::Synchronized(@{Mode=$Mode;Gate=$false;Starts=0;Thread=0;Cleaned=0;Bin=$bin;Users=$users;Action='';Session=$null;Choice=$null})
    $global:CurrentDevice=[pscustomobject]@{Name='target.example.invalid';IsLocal=$false}
    $row=[pscustomobject]@{PrinterName='Fixture printer';DriverName='Fixture driver';PortName='fixture-port';PortIPAddress=''}
    $InventoryGrid=[Windows.Controls.DataGrid]::new();$InventoryGrid.Items.Add($row)|Out-Null;$InventoryGrid.SelectedItem=$row
    $v.Context=@{Target=$global:CurrentDevice;Device=[pscustomobject]@{Name=$global:CurrentDevice.Name;IsLocal=$false;Probe=$p};OriginalRow=$row;Row=$row.PSObject.Copy()}
    $sessionItems=[Collections.ObjectModel.ObservableCollection[object]]::new();$sessionItems.Add($session);$v.Session.ItemsSource=$sessionItems;$v.Session.SelectedItem=$session
    $v.Preferences=[pscustomobject]@{Options=@($bin,$different);Current=$bin;OutputBin='Bin 3';Fingerprint=('A'*64)}
    $binItems=[Collections.ObjectModel.ObservableCollection[object]]::new();$binItems.Add($bin);$binItems.Add($different);$v.Bin.ItemsSource=$binItems;$v.Bin.SelectedItem=$different
    $ToolRoot=$root;$ui=[Threading.Thread]::CurrentThread.ManagedThreadId;$probe=@{Credentials=0;Messages=@();History=@();Declined=($Mode -eq 'Declined')}
    function Set-Busy {param($Value)$global:IsBusy=$Value}
    function Write-Log {param($Message,$Level)}
    function Add-PrinterHistory {param($Operation,$Target,$Printer,$Outcome)$probe.History+=$Outcome}
    function Get-CurrentDeviceCredential {Assert-Test ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $ui) 'Endpoint credentials must be requested on the UI thread.';$probe.Credentials++;if($Mode -eq 'CredentialCancelled'){return $null};if($Mode -eq 'StaleCredential'){$global:CurrentDevice=[pscustomobject]@{Name='changed.example.invalid';IsLocal=$false}};return [pscredential]::new('example.invalid\fixture',[Security.SecureString]::new())}
    function Show-PrinterDiagnosticMessage {param($Message,$Title,$Buttons,$Icon)Assert-Test ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $ui) 'Confirmation/results must be handled by the dispatcher.';if($Buttons -eq 'YesNo'){return $(if($probe.Declined){[Windows.MessageBoxResult]::No}else{[Windows.MessageBoxResult]::Yes})};Assert-Test ($v.Progress.Visibility -eq [Windows.Visibility]::Collapsed) 'Progress must hide before feedback.';$probe.Messages+=$Message}
    # Run the production worker and lease; redirect only its module I/O boundary.
    function Start-SupportToolsBackgroundRead {
        param($Dispatcher,$State,$Worker,$Arguments,$Context,$OnSuccess,$OnError,$OnFinished)
        $Arguments[0].InventoryModule=$inventory;$Arguments[0].UserModule=$userModule
        SupportTools.Background\Start-SupportToolsBackgroundRead -Dispatcher $Dispatcher -State $State -Worker $Worker -Arguments $Arguments -Context $Context -OnSuccess $OnSuccess -OnError $OnError -OnFinished $OnFinished
    }
    try {
        Start-PrinterUserOperation $Action
        if($Mode -in @('Declined','CredentialCancelled','StaleCredential')){Assert-Test ($p.Starts -eq 0 -and -not $v.Busy -and -not $script:PrinterWritePending) 'Declined confirmation, cancelled credential or changed target must submit no worker.';return}
        Wait-UserFixture {$p.Starts -eq 1}
        Assert-Test ($p.Thread -ne $ui -and $v.Busy -and $v.Progress.Visibility -eq [Windows.Visibility]::Visible) 'Actual STA runspace must keep the dispatcher responsive with progress.'
        Start-PrinterUserOperation $Action;Assert-Test ($p.Starts -eq 1) 'Duplicate user requests must not start another worker.'
        if($Action -in @('PrintTestPage','SetOutputBin')){$event=[pscustomobject]@{Cancel=$false};Close-PrinterUserView $event;Assert-Test ($event.Cancel -and $script:PrinterWritePending) 'A confirmed user write must own its lifetime.'}
        if($Mode -eq 'CloseRead'){
            $lease=$script:PrinterReadState.Operation.Lease;$event=[pscustomobject]@{Cancel=$false};Close-PrinterUserView $event
            $p.Gate=$true;Wait-UserFixture {$lease.IsReleased};Assert-Test ($v.Closed -and -not $event.Cancel -and $probe.Messages.Count -eq 0) 'Read cancellation must clean up asynchronously without a late dialog.';return
        }
        if($Mode -eq 'StaleUser'){$sessionItems.Add([pscustomobject]@{Account='EXAMPLE\Other';Sid='S-1-5-21-1-2-3-1002';SessionId=2;LogonTime=222});$v.Session.SelectedIndex=1}
        $p.Gate=$true
        if($Action -eq 'ListUsers' -and $Mode -in @('Success','AutoPrint')){
            $expected=if($Mode -eq 'AutoPrint'){3}else{2}
            Wait-UserFixture {$p.Starts -eq $expected -and -not $v.Busy -and -not $script:PrinterReadState.Operation -and -not $script:PrinterWriteState.Operation}
            Assert-Test ($p.Cleaned -eq $expected -and -not $global:IsBusy -and -not $script:PrinterWritePending) 'User discovery and its deferred requests must release each actual background lease.'
            Assert-Test ($v.Session.SelectedItem.Sid -eq $session.Sid -and $v.Preferences.OutputBin -eq 'Bin 3') 'A single signed-in user must be selected and have preferences loaded automatically.'
            if($Mode -eq 'AutoPrint'){Assert-Test ($p.Action -eq 'PrintTestPage' -and $probe.Messages.Count -eq 1 -and $probe.Messages[0] -like '*EXAMPLE\Fixture*Job ID: 7*') 'Test-page intent must discover the user, read preferences and then confirm printing on the dispatcher.'}
            else{Assert-Test ($probe.Messages.Count -eq 0 -and $p.Action -eq 'ReadPreferences') 'Opening user preferences must not submit a physical page.'}
            return
        }
        Wait-UserFixture {-not $v.Busy -and -not $script:PrinterReadState.Operation -and -not $script:PrinterWriteState.Operation}
        Assert-Test (-not $global:IsBusy -and -not $script:PrinterWritePending -and $p.Cleaned -eq 1) 'Finished requests must release busy ownership and execute worker cleanup.'
        if($Action -eq 'ListUsers' -and $Mode -in @('EmptyUsers','MultipleUsers')){Assert-Test (-not $v.Session.SelectedItem -and -not $v.Preferences -and -not $v.Print.IsEnabled -and $probe.Messages.Count -eq 0) 'Empty or ambiguous user inventory must require an explicit user selection before any print action.';return}
        if($Mode -eq 'Success' -and $Action -eq 'SetOutputBin'){
            # Success schedules a fresh read after releasing write state.
            Wait-UserFixture {$p.Starts -eq 2 -and -not $v.Busy};Assert-Test ($p.Cleaned -eq 2 -and $v.Preferences.OutputBin -eq 'Bin 3') 'A verified change must refresh preferences after worker release.'
        }elseif($Mode -eq 'Success' -and $Action -eq 'ReadPreferences'){Assert-Test ($v.Preferences.OutputBin -eq 'Bin 3') ('Actual read callback must populate the selected user preferences. Footer={0}; Messages={1}' -f $v.Footer.Text,($probe.Messages -join '|'))}
        elseif($Mode -eq 'Success'){Assert-Test ($probe.Messages[-1] -like '*EXAMPLE\Fixture*Job ID: 7*') 'Actual print feedback must identify the selected user and accepted job.'}
        elseif($Mode -eq 'StaleUser'){Assert-Test ($probe.Messages.Count -eq 0) 'Results for a replaced session must not update the current user view.'}
        else{Assert-Test ($probe.Messages.Count -eq 1 -and -not $v.Preferences) 'Failures and mismatched responses must invalidate preferences and report once.'}
    }finally{$p.Gate=$true;Stop-SupportToolsBackgroundRead -State $script:PrinterReadState;$script:PrinterWritePending=$false;$dialog.Close();$window.Close()}
}
foreach($action in @('ReadPreferences','PrintTestPage','SetOutputBin')){foreach($mode in @('Success','Failure','WrongTarget','CredentialCancelled','StaleCredential','StaleUser')){Test-UserBackground $action $mode}}
Test-UserBackground PrintTestPage Declined
Test-UserBackground ReadPreferences CloseRead
foreach($mode in @('Success','AutoPrint','EmptyUsers','MultipleUsers','Failure','WrongTarget','CredentialCancelled','StaleCredential','CloseRead')){Test-UserBackground ListUsers $mode}
"PASS: $script:Count actual user-printing background assertions: dispatcher, UI credentials, captured sessions, confirmation, duplicates, feedback, stale results, refresh and asynchronous cancellation."
