#requires -Version 5.1
[CmdletBinding()]param()
$ErrorActionPreference='Stop'
$root=Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$script:UiCount=0
function Assert-OutputUi {param([bool]$Value,[string]$Message)if(-not $Value){throw $Message};$script:UiCount++}
. (Join-Path $root 'PrinterManagement\PrinterManagement.UserPrinting.ps1')
$tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'PrinterManagement\PrinterManagement_Remote_GUI.ps1'),[ref]$tokens,[ref]$errors)
foreach($name in @('Get-ObjectValue','Test-PrinterInventoryTarget')){. ([scriptblock]::Create(($ast.EndBlock.Statements|Where-Object {$_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -eq $name}).Extent.Text))}
$device=[pscustomobject]@{Name='fixture.invalid';IsLocal=$true};$global:CurrentDevice=$device;$global:IsBusy=$false;$script:PrinterWindowClosed=$false;$script:PrinterWritePending=$false
$InventoryGrid=[Windows.Controls.DataGrid]::new();$InventoryGrid.Items.Add($row)|Out-Null;$InventoryGrid.SelectedItem=$row
$owner=[Windows.Window]::new();$owner.Left=-10000;$owner.Top=-10000;$owner.ShowInTaskbar=$false;$owner.ShowActivated=$false;$owner.Show()
$dialog=[Windows.Markup.XamlReader]::Parse((Get-PrinterUserXaml));$dialog.Owner=$owner;$dialog.WindowStartupLocation='Manual';$dialog.Left=-10000;$dialog.Top=-10000;$dialog.ShowInTaskbar=$false;$dialog.ShowActivated=$false;$dialog.Show()
$view=@{Window=$dialog;Busy=$false;Closed=$false;AutoPrint=$false;Preferences=$null;OutputProfile=$null;OutputProfileLookupKey=''}
foreach($pair in @{Session='UserSession';Bin='UserOutputBin';Status='UserPreferenceStatus';Footer='UserFooter';Progress='UserProgress';Reload='UserReload';Print='UserPrintPage';Apply='UserApply';Close='UserClose'}.GetEnumerator()){$view[$pair.Key]=$dialog.FindName($pair.Value)}
$view.Context=@{Target=$device;Device=$device;OriginalRow=$row;Row=$row};$script:PrinterUserView=$view
$session=[pscustomobject]@{Account='EXAMPLE\Fixture';Sid='S-1-5-21-1-2-3-1001';SessionId=1;LogonTime=12345};$view.Session.Items.Add($session)|Out-Null;$view.Session.SelectedItem=$session
$state=$configured.PSObject.Copy();$preferences=[pscustomobject]@{Status='Read';Options=$state.Options;DriverOptions=$options;OutputState=$state;OutputFingerprint=$state.Fingerprint;Current=$options[4];OutputBin='Bin 3';Fingerprint=('B'*64);CanPrintTest=$true}
$view.Preferences=$preferences;$view.Bin.ItemsSource=$preferences.Options;$view.Bin.SelectedItem=$options[5]
$ui=[Threading.Thread]::CurrentThread.ManagedThreadId;$probe=@{Declined=$false;Messages=@();Saves=0;Refreshes=0}
function Set-Busy {param($Value)$global:IsBusy=$Value}
function Write-Log {param($Message,$Level)}
function Show-PrinterDiagnosticMessage {param($Message,$Title,$Buttons,$Icon)Assert-OutputUi ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $ui) 'Output configuration confirmation must stay on the UI thread.';$probe.Messages+=$Message;if($Buttons -eq 'YesNo'){return $(if($probe.Declined){[Windows.MessageBoxResult]::No}else{[Windows.MessageBoxResult]::Yes})}}
function Start-PrinterUserOperation {param($Action)$probe.Refreshes++;Assert-OutputUi ($Action -eq 'ReadPreferences') 'Saving a local physical-output record must refresh preferences without submitting a printer write.'}
try {
    foreach($name in @('UserOutputSource','UserConfigureOutputs')){Assert-OutputUi ([bool]$dialog.FindName($name)) 'The actual user dialog must expose output provenance and the configuration action.'}
    foreach($source in @($resolved,$configured,$notConfirmed)){
        Update-PrinterUserOutputSource $view $source
        Assert-OutputUi ($dialog.FindName('UserOutputSource').Text -like $(switch($source.State){'Detected'{'Detected: 5*'};'Configured'{'Technician-configured: 5*'};default{'Installed outputs not confirmed*'}})) 'Detected/configured/unconfirmed states must be distinguished in actual controls.'
    }
    Update-PrinterUserButtons;Assert-OutputUi ($dialog.FindName('UserConfigureOutputs').IsEnabled) 'Loaded driver choices must allow explicit technician output configuration.'
    $view.Busy=$true;Update-PrinterUserButtons;Assert-OutputUi (-not $dialog.FindName('UserConfigureOutputs').IsEnabled) 'Output configuration must not conflict with an active background request.';$view.Busy=$false
    $config=[Windows.Markup.XamlReader]::Parse((Get-PrinterOutputConfigurationXaml));$config.Owner=$dialog;$choices=$config.FindName('OutputConfigurationChoices')
    foreach($option in @($options[1..5])){$box=[Windows.Controls.CheckBox]::new();$box.Tag=$option;$box.Content=$option.Display;$box.IsChecked=$true;$choices.Children.Add($box)|Out-Null}
    $context=@{View=$view;Target=$device;Device=$device;OriginalRow=$row;Row=$row;Session=$null;Preferences=$preferences;Choices=$choices;Dialog=$config;ProfilePath=(Join-Path $fixtureRoot 'UiOutputs.json')}
    Assert-OutputUi (Save-PrinterUserOutputConfiguration $context) 'Confirmed physical outputs must be saved through the actual UI handler.'
    Assert-OutputUi ($view.OutputProfile.OutputKeys.Count -eq 5 -and [IO.File]::Exists($context.ProfilePath)) 'The UI handler must save only the selected physical outputs to the chosen bounded store.'
    $before=[IO.File]::ReadAllText($context.ProfilePath);$probe.Declined=$true
    Assert-OutputUi (-not (Save-PrinterUserOutputConfiguration $context) -and [IO.File]::ReadAllText($context.ProfilePath) -ceq $before) 'Declined confirmation must not update the profile.';$probe.Declined=$false
    foreach($box in $choices.Children){$box.IsChecked=$false};$failed=$false;try{Save-PrinterUserOutputConfiguration $context}catch{$failed=$true}
    Assert-OutputUi $failed 'An empty physical-output list must be rejected before saving.'
    $choices.Children[0].IsChecked=$true;$global:CurrentDevice=[pscustomobject]@{Name='other.invalid';IsLocal=$true};$failed=$false;try{Save-PrinterUserOutputConfiguration $context}catch{$failed=$true}
    Assert-OutputUi $failed 'A replaced target must not receive a profile saved for the former printer.';$global:CurrentDevice=$device
    $view.Preferences=$preferences.PSObject.Copy();$failed=$false;try{Save-PrinterUserOutputConfiguration $context}catch{$failed=$true}
    Assert-OutputUi $failed 'A replaced preference snapshot must invalidate the configuration dialog.';$view.Preferences=$preferences
    Assert-OutputUi (Save-PrinterUserOutputConfiguration $context -Remove) 'Explicit profile removal must be available through the UI handler.'
    Assert-OutputUi ($null -eq $view.OutputProfile -and -not $script:PrinterWritePending) 'Configuration changes must not submit or own a physical printer write.'
    $config.Close()
    $duplicateChoices=@(Get-PrinterUserOutputDisplayChoices @((New-OutputChoice Upper 'Standard Top Bin' 'urn:fixture:hp'),(New-OutputChoice UpperStdTop 'Standard Top Bin' 'urn:fixture:hp'),(New-OutputChoice Unique 'Output Bin 4' 'urn:fixture:hp')))
    Assert-OutputUi ($duplicateChoices[0].UiDisplay -eq 'Standard Top Bin [Upper]' -and $duplicateChoices[1].UiDisplay -eq 'Standard Top Bin [UpperStdTop]' -and $duplicateChoices[2].UiDisplay -eq 'Output Bin 4') 'Repeated global-driver labels must be distinguishable while unique labels remain readable.'
    Assert-OutputUi ($duplicateChoices[0].Display -eq 'Standard Top Bin' -and $duplicateChoices[0].OptionName -eq 'Upper') 'UI disambiguation must preserve original driver labels and exact option identity.'
    $realConfigXaml=Get-PrinterOutputConfigurationXaml
    function Get-PrinterOutputConfigurationXaml {$realConfigXaml.Replace('WindowStartupLocation="CenterOwner"','WindowStartupLocation="Manual" Left="-10000" Top="-10000" ShowActivated="False" ShowInTaskbar="False"')}
    foreach($mode in @('Save','Remove','Cancel')){
        $view.Preferences=$preferences;$view.Busy=$false;$probe.Refreshes=0
        $modal=@{Mode=$mode;Seen=$false;Error=$null;Ticks=0}
        $timer=[Windows.Threading.DispatcherTimer]::new();$timer.Interval=[timespan]::FromMilliseconds(100)
        $timer.Add_Tick([EventHandler]{
            $modal.Ticks++
            if(-not $script:PrinterOutputConfigurationContext){if($modal.Ticks -gt 30){$modal.Error='Configuration dialog did not open.';$dialog.Close()};return}
            $timer.Stop();$c=$script:PrinterOutputConfigurationContext;$d=$c.Dialog;$modal.Seen=$true
            try{
                Assert-OutputUi ($d.Owner -eq $view.Window -and $c.Choices.Children.Count -eq 13 -and @($c.Choices.Children|Where-Object {$_.IsChecked}).Count -eq 5) ('Actual configuration modal must own the user window, exclude automatic choices and preselect five known outputs. Owner={0}; Choices={1}; Checked={2}; State={3}' -f ($d.Owner -eq $view.Window),$c.Choices.Children.Count,@($c.Choices.Children|Where-Object {$_.IsChecked}).Count,$c.Preferences.OutputState.State)
                $c.ProfilePath=Join-Path $fixtureRoot 'ModalOutputs.json'
                $d.FindName('OutputConfigurationSearch').Text='Bin 4'
                Assert-OutputUi (@($c.Choices.Children|Where-Object {$_.Visibility -eq [Windows.Visibility]::Visible}).Count -eq 1 -and @($c.Choices.Children|Where-Object {$_.IsChecked}).Count -eq 5) 'Actual search event must filter output labels without discarding hidden checked choices.'
                $d.FindName('OutputConfigurationSearch').Text='absent fixture'
                Assert-OutputUi ($d.FindName('OutputConfigurationCount').Text -like '0 of 13*') 'Empty search results must be explicit.'
                $name=switch($modal.Mode){'Save'{'OutputConfigurationSave'};'Remove'{'OutputConfigurationRemove'};default{'OutputConfigurationCancel'}}
                $d.FindName($name).RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
                if($d.IsVisible){throw 'Configuration event failed to close its dialog.'}
            }catch{$modal.Error=$_.Exception.Message;$d.Close()}
        })
        $timer.Start();try{Open-PrinterOutputConfiguration}finally{$timer.Stop()}
        if($modal.Error){throw $modal.Error}
        Assert-OutputUi ($modal.Seen -and -not $script:PrinterOutputConfigurationContext -and -not $view.Busy -and -not $global:IsBusy) 'Actual modal events must release busy state and dialog ownership.'
        Assert-OutputUi ($probe.Refreshes -eq $(if($mode -eq 'Cancel'){0}else{1})) 'Only confirmed save/removal must schedule a preference reread.'
        if($mode -eq 'Save'){Assert-OutputUi ($view.OutputProfile.OutputKeys.Count -eq 5) 'Saving a filtered view must include all five checked physical choices.'}
        if($mode -eq 'Remove'){Assert-OutputUi ($null -eq $view.OutputProfile) 'The actual removal event must clear the saved profile.'}
    }
    # Exercise the actual read callback: saved-profile reread must precede automatic test intent.
    $view.Preferences=$preferences;$view.AutoPrint=$true;$view.OutputProfileLookupKey='';$view.OutputProfile=$null
    $lookup=@{Count=0}
    function Get-PrinterOutputProfile {param($Binding)$lookup.Count++;return $profile}
    $context=@{Action='ReadPreferences';View=$view;Target=$device;Device=$device;OriginalRow=$row;Row=$row;Session=$session;Next=$null}
    $read=$preferences.PSObject.Copy();$read.OutputState=$notConfirmed
    $reply=[pscustomobject]@{Action='ReadPreferences';TargetName=$device.Name;PrinterName=$row.PrinterName;Session=$session;Result=$read}
    Complete-PrinterUserOperation @($reply) $context
    Assert-OutputUi ($context.Next -eq 'ReadPreferences' -and $view.AutoPrint -and $lookup.Count -eq 1 -and $view.OutputProfile) 'Saved output configuration must trigger exactly one reread before automatic print intent.'
    $context.Next=$null;$reply.Result=$preferences
    Complete-PrinterUserOperation @($reply) $context
    Assert-OutputUi ($context.Next -eq 'PrintTestPage' -and -not $view.AutoPrint -and $lookup.Count -eq 1) 'Configured reread must preserve automatic test intent without an authentication/read loop.'
}finally{$script:PrinterUserView=$null;$dialog.Close();$owner.Close()}
"PASS: $script:UiCount actual output-configuration WPF assertions: provenance, selection, UI confirmation, stale targets/preferences, cancellation and explicit save/removal."
