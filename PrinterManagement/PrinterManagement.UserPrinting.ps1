# Signed-in user printing and per-user output-bin preferences.
$script:PrinterUserView=$null
. (Join-Path $PSScriptRoot 'PrinterManagement.OutputConfiguration.ps1')

function Get-PrinterUserXaml {
    return @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Title="User Printing Preferences" Width="760" Height="540" MinWidth="620" MinHeight="500" WindowStartupLocation="CenterOwner" Background="#F3F5F7">
 <Grid Margin="18">
  <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
  <TextBlock Name="UserPrinterTitle" FontSize="18" FontWeight="SemiBold" TextWrapping="Wrap" Margin="0,0,0,14"/>
  <StackPanel Grid.Row="1"><TextBlock Text="Signed-in user"/><ComboBox Name="UserSession" DisplayMemberPath="Display" Margin="0,5,0,12" MinHeight="30"/><TextBlock Name="UserPreferenceStatus" Text="Loading signed-in users..." TextWrapping="Wrap"/></StackPanel>
  <StackPanel Grid.Row="2" Margin="0,16,0,10"><TextBlock Text="Output bin for this user"/><ComboBox Name="UserOutputBin" DisplayMemberPath="UiDisplay" IsTextSearchEnabled="True" TextSearch.TextPath="UiDisplay" MaxDropDownHeight="300" Margin="0,5,0,8" MinHeight="30"/><TextBlock Name="UserOutputSource" Text="Installed outputs have not been confirmed." TextWrapping="Wrap" Foreground="#536171"/><Button Name="UserConfigureOutputs" Content="CONFIGURE OUTPUTS" HorizontalAlignment="Right" Padding="10,5" Margin="0,8,0,8" ToolTip="Record the physical outputs verified on this printer. This does not change printer preferences."/><TextBlock Text="Automatic choices are separate from physical outputs. Applying a bin changes only this user's default; applications may override it." TextWrapping="Wrap" Foreground="#536171"/></StackPanel>
  <WrapPanel Grid.Row="3" HorizontalAlignment="Right"><Button Name="UserReload" Content="RELOAD USERS" Padding="10,5" Margin="0,0,8,8"/><Button Name="UserPrintPage" Content="PRINT TEST PAGE" Padding="10,5" Margin="0,0,8,8"/><Button Name="UserApply" Content="APPLY OUTPUT BIN" Padding="10,5" Margin="0,0,8,8"/><Button Name="UserClose" Content="CLOSE" Padding="10,5" Margin="0,0,0,8"/></WrapPanel>
  <Grid Grid.Row="4"><Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions><ProgressBar Name="UserProgress" Width="70" Height="6" IsIndeterminate="True" Visibility="Collapsed" Margin="0,0,10,0"/><TextBlock Name="UserFooter" Grid.Column="1" Text="Ready." TextWrapping="Wrap"/></Grid>
 </Grid>
</Window>
'@
}

function Test-PrinterUserContext {
    param($Context)
    if($Context.Session){
        $selected=$Context.View.Session.SelectedItem
        if(-not $selected -or $selected.Sid -cne $Context.Session.Sid -or $selected.SessionId -ne $Context.Session.SessionId -or $selected.LogonTime -ne $Context.Session.LogonTime){return $false}
    }
    return ($script:PrinterUserView -and -not $script:PrinterUserView.Closed -and [object]::ReferenceEquals($script:PrinterUserView,$Context.View) -and
        (Test-PrinterInventoryTarget $Context) -and [object]::ReferenceEquals($InventoryGrid.SelectedItem,$Context.OriginalRow) -and
        (Get-ObjectValue $Context.OriginalRow 'PrinterName') -ceq $Context.Row.PrinterName -and (Get-ObjectValue $Context.OriginalRow 'PortName') -ceq $Context.Row.PortName -and
        (Get-ObjectValue $Context.OriginalRow 'DriverName') -ceq $Context.Row.DriverName -and (Get-ObjectValue $Context.OriginalRow 'PortIPAddress') -ceq $Context.Row.PortIPAddress -and
        (Get-ObjectValue $Context.OriginalRow 'CatalogPrinter') -ceq (Get-ObjectValue $Context.Row 'CatalogPrinter'))
}

function Update-PrinterUserButtons {
    $v=$script:PrinterUserView;if(-not $v -or $v.Closed){return}
    $ready=(-not $v.Busy -and $v.Session.SelectedItem -and $v.Preferences -and $v.Preferences.Fingerprint)
    $v.Session.IsEnabled=-not $v.Busy;$v.Bin.IsEnabled=($ready -and @($v.Preferences.Options).Count -gt 0)
    $canPrint=($ready -and (-not $v.Preferences.PSObject.Properties['CanPrintTest'] -or [bool]$v.Preferences.CanPrintTest))
    $v.Reload.IsEnabled=-not $v.Busy;$v.Print.IsEnabled=[bool]$canPrint
    $different=$false
    if($ready -and $v.Bin.SelectedItem){$different= -not (Test-PrinterUserChoice $v.Bin.SelectedItem $v.Preferences.Current)}
    $v.Apply.IsEnabled=($ready -and $different);$v.Close.IsEnabled=-not $script:PrinterWritePending
    $configure=$v.Window.FindName('UserConfigureOutputs')
    if($configure){$configure.IsEnabled=($ready -and $v.Preferences.PSObject.Properties['OutputState'] -and $v.Preferences.OutputState.Binding -and @(Get-PrinterUserDriverOutputs $v.Preferences).Count -gt 0)}
}

function Test-PrinterUserChoice {
    param($Left,$Right)
    if(-not $Left -or -not $Right){return $false}
    foreach($key in @('FeatureNamespace','FeatureName','OptionNamespace','OptionName')){if([string]$Left.$key -cne [string]$Right.$key){return $false}}
    return $true
}

function Invoke-PrinterUserWorker {
    param($Request,$Progress)
    $ErrorActionPreference='Stop'
    try {
        Import-Module $Request.InventoryModule -Force -ErrorAction Stop
        Import-Module $Request.UserModule -Force -ErrorAction Stop
        $Progress.Enqueue([pscustomobject]@{Message='Processing the selected user printing request.';Level='INFO'})
        Invoke-PrinterUserOperation -Action $Request.Action -Device $Request.Device -Credential $Request.Credential -Row $Request.Row -Session $Request.Session -Choice $Request.Choice -Fingerprint $Request.Fingerprint -OutputProfile $Request.OutputProfile -OutputFingerprint $Request.OutputFingerprint
    }finally{$Request.Credential=$null}
}

function Set-PrinterUserFailure {
    param($Context,[string]$Message)
    $Context.View.Progress.Visibility=[Windows.Visibility]::Collapsed
    if(-not (Test-PrinterUserContext $Context)){return}
    $Context.View.Preferences=$null
    $Context.View.AutoPrint=$false
    $note=if($Context.Submitted){'The request may already have printed or changed a preference. Reload before retrying.'}else{'No printing or preference change was submitted.'}
    $Context.View.Footer.Text='Request could not be confirmed. Reload users/preferences before retrying.'
    Write-Log ('User printing {0} on {1}: {2}' -f $Context.Action,$Context.Device.Name,$Message) 'ERROR'
    if($Context.Submitted){Add-PrinterHistory -Operation $Context.Action -Target $Context.Device.Name -Printer $Context.Row.PrinterName -Outcome Unconfirmed}
    Show-PrinterDiagnosticMessage -Message ($Message+"`r`n"+$note) -Title 'User Printing' -Icon Warning | Out-Null
}

function Complete-PrinterUserOperation {
    param($Results,$Context)
    $v=$Context.View;$v.Progress.Visibility=[Windows.Visibility]::Collapsed
    if(-not (Test-PrinterUserContext $Context)){return}
    if($Results.Count -ne 1 -or $Results[0].Action -cne $Context.Action -or $Results[0].TargetName -cne $Context.Device.Name -or $Results[0].PrinterName -cne $Context.Row.PrinterName){throw 'The user-print response does not match the captured request.'}
    $reply=$Results[0];$r=$reply.Result
    if($Context.Action -eq 'ListUsers'){
        if($r.Status -ne 'Read' -or -not $r.PSObject.Properties['Users'] -or @($r.Users).Count -gt 256){throw 'The user inventory is invalid.'}
        $v.Preferences=$null;$v.Bin.ItemsSource=$null
        $collection=[Collections.ObjectModel.ObservableCollection[object]]::new();foreach($user in @($r.Users)){$collection.Add($user)}
        $v.Session.ItemsSource=$collection
        if($collection.Count -eq 1){$v.Session.SelectedIndex=0;$Context.Next='ReadPreferences';$v.Status.Text='Loading this user''s current preferences...'}
        else{$v.Session.SelectedIndex=-1;$v.Status.Text=if($collection.Count -eq 0){'No active user session is available. Sign in on the target and reload.'}else{'Choose the user whose preferences should be used.'};$v.Footer.Text=$v.Status.Text}
        return
    }
    if(-not $reply.Session -or $reply.Session.Sid -cne $Context.Session.Sid -or $reply.Session.SessionId -ne $Context.Session.SessionId -or $reply.Session.LogonTime -ne $Context.Session.LogonTime){throw 'The user-print response belongs to a different session.'}
    if($Context.Action -eq 'ReadPreferences'){
        if($r.Status -ne 'Read' -or $r.Fingerprint -notmatch '^[A-Fa-f0-9]{64}$' -or @($r.Options).Count -gt 256 -or ($r.PSObject.Properties['DriverOptions'] -and @($r.DriverOptions).Count -gt 256)){throw 'The driver returned invalid user preferences.'}
        $v.Preferences=$r
        $collection=[Collections.ObjectModel.ObservableCollection[object]]::new();foreach($option in @(Get-PrinterUserOutputDisplayChoices @($r.Options))){$collection.Add($option)};$v.Bin.ItemsSource=$collection
        foreach($option in $collection){if(Test-PrinterUserChoice $option $r.Current){$v.Bin.SelectedItem=$option;break}}
        $v.Status.Text='Current output bin: {0}' -f $r.OutputBin
        $v.Footer.Text=if($collection.Count -eq 0){'This driver does not expose an editable output bin. A test can still use its current preferences.'}else{'Preferences loaded for the selected user.'}
        if($r.PSObject.Properties['OutputState']){
            Update-PrinterUserOutputSource $v $r.OutputState
            $binding=$r.OutputState.Binding
            if($binding -and $r.OutputState.State -eq 'Unconfirmed' -and $v.OutputProfileLookupKey -cne $binding.Key){
                $v.OutputProfileLookupKey=$binding.Key
                try{
                    $saved=Get-PrinterOutputProfile -Binding $binding
                    if($saved){$v.OutputProfile=$saved;$Context.Next='ReadPreferences';$v.Footer.Text='Checking the saved output configuration for this printer...';return}
                }catch{$v.Footer.Text='Saved output configuration could not be loaded. It has not been used.';Write-Log $v.Footer.Text 'WARNING'}
            }
        }
        if($r.PSObject.Properties['CleanupWarning'] -and $r.CleanupWarning){$v.Footer.Text+="`r`n"+$r.CleanupWarning;Write-Log $r.CleanupWarning 'WARNING'}
        if($r.PSObject.Properties['CanPrintTest'] -and -not $r.CanPrintTest){$v.Footer.Text='Automated test pages are unavailable for this virtual/file queue.';$v.AutoPrint=$false}
        if($v.AutoPrint){$v.AutoPrint=$false;$Context.Next='PrintTestPage'}
        return
    }
    if($Context.Action -eq 'PrintTestPage'){
        if($r.Status -ne 'Submitted' -or $r.JobId -lt 1){throw 'Windows did not confirm a test-page job.'}
        $message='Test page submitted as {0}. Job ID: {1}. Output bin: {2}. Check the physical page.' -f $Context.Session.Account,$r.JobId,$r.OutputBin
    }else{
        if($r.Status -ne 'Completed'){throw 'The output-bin preference was not verified.'}
        $message='Output bin saved for {0}: {1}.' -f $Context.Session.Account,$r.OutputBin
        $v.Preferences=$null
        $Context.Next='ReadPreferences'
    }
    $v.Footer.Text=$message
    $cleanup=if($r.PSObject.Properties['CleanupWarning']){[string]$r.CleanupWarning}else{''}
    if($cleanup){$message+="`r`n"+$cleanup;$v.Footer.Text=$message}
    Add-PrinterHistory -Operation $Context.Action -Target $Context.Device.Name -Printer $Context.Row.PrinterName -Outcome $r.Status
    Write-Log $message 'OK'
    Show-PrinterDiagnosticMessage -Message $message -Title 'User Printing' -Icon $(if($cleanup){'Warning'}else{'Information'}) | Out-Null
}

function Start-PrinterUserOperation {
    param([ValidateSet('ListUsers','ReadPreferences','PrintTestPage','SetOutputBin')][string]$Action)
    $v=$script:PrinterUserView
    if(-not $v -or $v.Closed -or $v.Busy -or $global:IsBusy -or $script:PrinterWritePending -or $script:PrinterReadState.Operation -or $script:PrinterWriteState.Operation){return}
    $base=$v.Context
    $c=@{View=$v;Target=$base.Target;Device=$base.Device;OriginalRow=$base.OriginalRow;Row=$base.Row;Action=$Action;Submitted=$false;Next='';Session=$null}
    if(-not (Test-PrinterUserContext $c)){$v.Footer.Text='The target/printer changed. Reload inventory.';return}
    $choice=$null;$fingerprint='';$outputFingerprint=''
    if($Action -ne 'ListUsers'){
        $selected=$v.Session.SelectedItem;if(-not $selected){return}
        $c.Session=[pscustomobject]@{Account=[string]$selected.Account;Sid=[string]$selected.Sid;SessionId=[int]$selected.SessionId;LogonTime=[long]$selected.LogonTime}
        if($Action -in @('PrintTestPage','SetOutputBin')){
            if(-not $v.Preferences){return};$fingerprint=[string]$v.Preferences.Fingerprint
            if($v.Preferences.PSObject.Properties['OutputFingerprint']){$outputFingerprint=[string]$v.Preferences.OutputFingerprint}
            if($Action -eq 'SetOutputBin'){
                $bin=$v.Bin.SelectedItem;if(-not $bin -or (Test-PrinterUserChoice $bin $v.Preferences.Current)){return}
                $choice=[pscustomobject]@{FeatureNamespace=[string]$bin.FeatureNamespace;FeatureName=[string]$bin.FeatureName;OptionNamespace=[string]$bin.OptionNamespace;OptionName=[string]$bin.OptionName;Display=[string]$bin.Display}
            }
        }
    }
    $write=$Action -in @('PrintTestPage','SetOutputBin');$started=$false;$credential=$null
    $v.Busy=$true;if($write){$script:PrinterWritePending=$true};Set-Busy $true;Update-PrinterUserButtons
    try {
        if($write){
            $message=if($Action -eq 'PrintTestPage'){'Print one physical test page on {0}, from {1}, as {2}, using the current preference ({3})?' -f $c.Row.PrinterName,$c.Device.Name,$c.Session.Account,$v.Preferences.OutputBin}else{'Change only {0}''s output-bin preference on {1}, from {2} to {3}?' -f $c.Session.Account,$c.Row.PrinterName,$v.Preferences.OutputBin,$choice.Display}
            if((Show-PrinterDiagnosticMessage -Message $message -Title 'Confirm User Printing' -Buttons YesNo -Icon Warning) -ne [Windows.MessageBoxResult]::Yes){return}
        }
        if(-not (Test-PrinterUserContext $c)){throw 'The confirmed printer changed.'}
        if(-not $c.Device.IsLocal){$credential=Get-CurrentDeviceCredential;if(-not $credential){throw 'No endpoint credential was provided.'}}
        if(-not (Test-PrinterUserContext $c)){throw 'The target/printer changed during authentication.'}
        $request=@{Action=$Action;Device=$c.Device;Row=$c.Row;Session=$c.Session;Choice=$choice;Fingerprint=$fingerprint;OutputProfile=$v.OutputProfile;OutputFingerprint=$outputFingerprint;Credential=$credential;InventoryModule=(Join-Path $ToolRoot 'Core\SupportTools.PrinterRemoteInventory.psm1');UserModule=(Join-Path $ToolRoot 'PrinterManagement\SupportTools.PrinterUserPrinting.psm1')}
        $v.Progress.Visibility=[Windows.Visibility]::Visible;$v.Footer.Text='Processing user printing request...'
        $state=if($write){$script:PrinterWriteState}else{$script:PrinterReadState};$c.Submitted=$write
        $null=Start-SupportToolsBackgroundRead -Dispatcher $v.Window.Dispatcher -State $state -Worker ${function:Invoke-PrinterUserWorker} -Arguments @($request) -Context $c `
            -OnSuccess {param($Results,$Context) Complete-PrinterUserOperation $Results $Context} `
            -OnError {param($Failure,$Context) Set-PrinterUserFailure $Context $Failure.Exception.Message} `
            -OnFinished {
                param($Context)
                if($Context.Action -in @('PrintTestPage','SetOutputBin')){$script:PrinterWritePending=$false}
                $Context.View.Busy=$false;if(-not $script:PrinterWindowClosed){Set-Busy $false}
                if(-not $Context.View.Closed){$Context.View.Progress.Visibility=[Windows.Visibility]::Collapsed;Update-PrinterUserButtons}
                if($Context.Next -and (Test-PrinterUserContext $Context)){
                    $Context.View.NextAction=$Context.Next
                    $script:PrinterUserDeferredView=$Context.View
                    $callback=[Action]{
                        if($script:PrinterUserView -and -not $script:PrinterUserView.Closed -and [object]::ReferenceEquals($script:PrinterUserView,$script:PrinterUserDeferredView)){
                            $next=$script:PrinterUserView.NextAction;$script:PrinterUserView.NextAction=''
                            if($next){Start-PrinterUserOperation $next}
                        }
                    }
                    $null=$Context.View.Window.Dispatcher.BeginInvoke($callback,[Windows.Threading.DispatcherPriority]::Background)
                }
            }
        $started=$true
    }catch{Set-PrinterUserFailure $c $_.Exception.Message}
    finally{$credential=$null;if(-not $started){$v.Busy=$false;if($write){$script:PrinterWritePending=$false};if(-not $script:PrinterWindowClosed){Set-Busy $false};Update-PrinterUserButtons}}
}

function Close-PrinterUserView {
    param($Event)
    $v=$script:PrinterUserView
    if($script:PrinterWritePending -or $script:PrinterWriteState.Operation){$Event.Cancel=$true;$v.Footer.Text='Wait for the confirmed print/preference request to finish before closing.';return}
    $v.Closed=$true;Stop-SupportToolsBackgroundRead -State $script:PrinterReadState
    if(-not $script:PrinterWindowClosed){Set-Busy $false}
}

function Open-PrinterUserPrinting {
    param([switch]$TestPage,$Owner=$window)
    if($global:IsBusy -or $script:PrinterWritePending -or $script:PrinterWindowClosed -or $script:PrinterUserView){return}
    $row=$InventoryGrid.SelectedItem;if(-not $row -or -not $global:CurrentDevice){return}
    if(-not (Get-Command Get-PrinterOutputProfile -ErrorAction SilentlyContinue)){Import-Module (Join-Path $ToolRoot 'PrinterManagement\SupportTools.PrinterUserPrinting.psm1') -ErrorAction Stop}
    $dialog=[Windows.Markup.XamlReader]::Parse((Get-PrinterUserXaml));$dialog.Owner=$Owner
    $v=@{Window=$dialog;Busy=$false;Closed=$false;Preferences=$null;AutoPrint=[bool]$TestPage;OutputProfile=$null;OutputProfileLookupKey=''}
    foreach($pair in @{Session='UserSession';Bin='UserOutputBin';Status='UserPreferenceStatus';Footer='UserFooter';Progress='UserProgress';Reload='UserReload';Print='UserPrintPage';Apply='UserApply';Close='UserClose'}.GetEnumerator()){$v[$pair.Key]=$dialog.FindName($pair.Value)}
    $v.Context=@{Target=$global:CurrentDevice;Device=[pscustomobject]@{Name=[string]$global:CurrentDevice.Name;IsLocal=[bool]$global:CurrentDevice.IsLocal};OriginalRow=$row;Row=[pscustomobject]@{PrinterName=Get-ObjectValue $row 'PrinterName';PortName=Get-ObjectValue $row 'PortName';DriverName=Get-ObjectValue $row 'DriverName';PortIPAddress=Get-ObjectValue $row 'PortIPAddress';EndpointName=[string]$global:CurrentDevice.Name;CatalogPrinter=Get-ObjectValue $row 'CatalogPrinter'}}
    $dialog.FindName('UserPrinterTitle').Text='{0} — {1}' -f $v.Context.Row.PrinterName,$v.Context.Device.Name
    $script:PrinterUserView=$v
    $v.Session.Add_SelectionChanged({if(-not $script:PrinterUserView.Busy){$script:PrinterUserView.Preferences=$null;$script:PrinterUserView.Bin.ItemsSource=$null;Start-PrinterUserOperation ReadPreferences}})
    $v.Bin.Add_SelectionChanged({Update-PrinterUserButtons})
    $v.Reload.Add_Click({Start-PrinterUserOperation ListUsers})
    $v.Print.Add_Click({Start-PrinterUserOperation PrintTestPage})
    $v.Apply.Add_Click({Start-PrinterUserOperation SetOutputBin})
    $dialog.FindName('UserConfigureOutputs').Add_Click({Open-PrinterOutputConfiguration})
    $v.Close.Add_Click({$script:PrinterUserView.Window.Close()})
    $dialog.Add_Closing({Close-PrinterUserView $_})
    $dialog.Add_ContentRendered({Start-PrinterUserOperation ListUsers})
    Update-PrinterUserButtons
    try{$null=$dialog.ShowDialog()}finally{$script:PrinterUserView=$null}
}
