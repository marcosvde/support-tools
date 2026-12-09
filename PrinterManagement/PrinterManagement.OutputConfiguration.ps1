$script:PrinterOutputConfigurationContext=$null

function Get-PrinterUserOutputDisplayChoices {
    param([object[]]$Options)
    $duplicates=@{}
    foreach($option in $Options){$label=[string]$option.Display;$duplicates[$label]=1+[int]$duplicates[$label]}
    foreach($option in $Options){
        $copy=$option.PSObject.Copy()
        $label=[string]$option.Display
        if($duplicates[$label] -gt 1){
            $label='{0} [{1}]' -f $label,$option.OptionName
            $sameId=@($Options|Where-Object {$_.Display -eq $option.Display -and $_.OptionName -ceq $option.OptionName})
            if($sameId.Count -gt 1){$label='{0} [{1}]' -f $label,$option.OptionNamespace}
        }
        $copy|Add-Member -NotePropertyName UiDisplay -NotePropertyValue $label -Force
        $copy
    }
}
function Update-PrinterOutputConfigurationFilter {
    param($Context,[string]$Text)
    $query=$Text.Trim()
    $visible=0
    foreach($box in $Context.Choices.Children){
        $match=($query.Length -eq 0 -or ([string]$box.Content).IndexOf($query,[StringComparison]::OrdinalIgnoreCase) -ge 0)
        $box.Visibility=if($match){[Windows.Visibility]::Visible}else{[Windows.Visibility]::Collapsed}
        if($match){$visible++}
    }
    $Context.Dialog.FindName('OutputConfigurationCount').Text='{0} of {1} driver choices shown. Filtering keeps checked choices.' -f $visible,$Context.Choices.Children.Count
}

function Get-PrinterUserDriverOutputs {
    param($Preferences)
    if(-not $Preferences){return}
    $options=if($Preferences.PSObject.Properties['DriverOptions']){@($Preferences.DriverOptions)}else{@($Preferences.Options)}
    foreach($option in $options){if(-not (Test-PrinterOutputAutomatic $option)){$option}}
}
function Update-PrinterUserOutputSource {
    param($View,$State)
    $label=$View.Window.FindName('UserOutputSource');if(-not $label){return}
    switch([string]$State.State){
        'Detected' {$label.Text='Detected: {0} physical output(s). The list is filtered using the printer''s output table.' -f $State.PhysicalCount}
        'Configured' {$label.Text='Technician-configured: {0} physical output(s). This saved configuration is valid for 30 days; revalidate after replacing the printer or changing accessories.' -f $State.PhysicalCount}
        'DriverUnavailable' {$label.Text=if($null -ne $State.PhysicalCount){'The printer reports {0} physical output(s), but this driver has no supported editable bin feature.' -f $State.PhysicalCount}else{'This driver has no supported editable output-bin feature. The physical output count is not confirmed.'}}
        default {
            $detail=switch([string]$State.Reason){
                'SnmpNotEnabled' {'The queue has no enabled discovery channel.'}
                'NoConfiguredSnmpCommunity' {'The queue has no configured discovery credential.'}
                'PhysicalOutputsCouldNotBeMapped' {'Physical output names could not be matched safely to this driver.'}
                'SavedConfigurationExpiredOrChanged' {'The saved configuration expired or its device/driver binding changed.'}
                default {'The printer did not provide a complete usable output inventory.'}
            }
            $label.Text='Installed outputs not confirmed. {0} Driver choices are shown. Use CONFIGURE OUTPUTS after checking the physical printer.' -f $detail
        }
    }
}
function Get-PrinterOutputConfigurationXaml {
    return @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Title="Configure Installed Outputs" Width="700" Height="550" MinWidth="600" MinHeight="480" WindowStartupLocation="CenterOwner" Background="#F3F5F7">
 <Grid Margin="18">
  <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
  <TextBlock Name="OutputConfigurationTitle" FontSize="17" FontWeight="SemiBold" TextWrapping="Wrap" Margin="0,0,0,10"/>
  <TextBlock Grid.Row="1" Text="Check only the physical outputs installed on this printer. Automatic driver choices are kept separately. Saving this list does not change anyone's printing preference." TextWrapping="Wrap" Margin="0,0,0,10"/>
  <StackPanel Grid.Row="2" Margin="0,0,0,10"><TextBlock Text="Find an output by name or driver identifier"/><TextBox Name="OutputConfigurationSearch" MinHeight="28" Margin="0,4,0,4"/><TextBlock Name="OutputConfigurationCount" TextWrapping="Wrap" Foreground="#536171"/></StackPanel>
  <ScrollViewer Grid.Row="3" VerticalScrollBarVisibility="Auto" Background="White" Padding="10"><StackPanel Name="OutputConfigurationChoices"/></ScrollViewer>
  <TextBlock Grid.Row="4" Name="OutputConfigurationNote" Text="This configuration is saved for this printer/driver on your support workstation for 30 days. Revalidate after a printer replacement or accessory change." TextWrapping="Wrap" Margin="0,10,0,10"/>
  <WrapPanel Grid.Row="5" HorizontalAlignment="Right"><Button Name="OutputConfigurationRemove" Content="REMOVE SAVED CONFIG" Padding="10,5" Margin="0,0,8,8"/><Button Name="OutputConfigurationSave" Content="SAVE CONFIGURATION" Padding="10,5" Margin="0,0,8,8"/><Button Name="OutputConfigurationCancel" Content="CANCEL" Padding="10,5" Margin="0,0,0,8"/></WrapPanel>
 </Grid>
</Window>
'@
}
function Save-PrinterUserOutputConfiguration {
    param($Context,[switch]$Remove)
    $v=$Context.View
    if(-not (Test-PrinterUserContext $Context) -or -not [object]::ReferenceEquals($v.Preferences,$Context.Preferences)){throw 'The target, user or preferences changed. Reload before configuring outputs.'}
    $binding=$Context.Preferences.OutputState.Binding
    $selected=@($Context.Choices.Children|Where-Object {$_.IsChecked}|ForEach-Object {$_.Tag})
    if(-not $Remove -and $selected.Count -eq 0){throw 'Select at least one physically installed output.'}
    $labels=@(Get-PrinterUserOutputDisplayChoices @($Context.Preferences.DriverOptions))
    $selectedKeys=@($selected|ForEach-Object {Get-PrinterOutputOptionKey $_})
    $message=if($Remove){'Remove the saved output configuration for {0}? This does not change printer preferences.' -f $binding.Address}else{'Confirm these physical outputs on {0}: {1}. Save this verified list for 30 days? No printer preference is changed by saving this list.' -f $binding.Address,(@($labels|Where-Object {(Get-PrinterOutputOptionKey $_) -cin $selectedKeys}|ForEach-Object {$_.UiDisplay}) -join ', ')}
    if((Show-PrinterDiagnosticMessage -Message $message -Title 'Confirm Installed Outputs' -Buttons YesNo -Icon Warning) -ne [Windows.MessageBoxResult]::Yes){return $false}
    if(-not (Test-PrinterUserContext $Context) -or -not [object]::ReferenceEquals($v.Preferences,$Context.Preferences)){throw 'The confirmed printer changed.'}
    $arguments=@{Binding=$binding;Options=@($Context.Preferences.DriverOptions);Selected=$selected;Remove=$Remove}
    if($Context.ProfilePath){$arguments.Path=$Context.ProfilePath}
    $profile=Save-PrinterOutputProfile @arguments
    $v.OutputProfile=$profile;$v.OutputProfileLookupKey=$binding.Key
    Write-Log ('Installed output configuration {0} for {1}.' -f $(if($Remove){'removed'}else{'saved'}),$binding.Address) 'OK'
    return $true
}
function Open-PrinterOutputConfiguration {
    $v=$script:PrinterUserView
    if(-not $v -or $v.Closed -or $v.Busy -or -not $v.Preferences -or -not $v.Preferences.PSObject.Properties['OutputState']){return}
    $preferences=$v.Preferences;$binding=$preferences.OutputState.Binding
    if(-not $binding){return}
    $dialog=[Windows.Markup.XamlReader]::Parse((Get-PrinterOutputConfigurationXaml));$dialog.Owner=$v.Window
    $dialog.FindName('OutputConfigurationTitle').Text='{0} — {1}' -f $v.Context.Row.PrinterName,$binding.Address
    if(-not $binding.Identity){$dialog.FindName('OutputConfigurationNote').Text+=' Device identity was not available; check the physical device before validating this list.'}
    $choices=$dialog.FindName('OutputConfigurationChoices')
    $known=@($preferences.Options|ForEach-Object {Get-PrinterOutputOptionKey $_})
    foreach($option in @(Get-PrinterUserOutputDisplayChoices @(Get-PrinterUserDriverOutputs $preferences))){
        $box=[Windows.Controls.CheckBox]::new();$box.Content=[string]$option.UiDisplay;$box.Tag=$option;$box.Margin=[Windows.Thickness]::new(0,4,0,4)
        $box.ToolTip='Driver option: {0} ({1})' -f $option.OptionName,$option.OptionNamespace
        $box.IsChecked=($preferences.OutputState.State -in @('Detected','Configured') -and (Get-PrinterOutputOptionKey $option) -cin $known)
        $choices.Children.Add($box)|Out-Null
    }
    $context=@{View=$v;Target=$v.Context.Target;Device=$v.Context.Device;OriginalRow=$v.Context.OriginalRow;Row=$v.Context.Row;Session=$null;Preferences=$preferences;Choices=$choices;Dialog=$dialog;Refresh=$false;ProfilePath=$null}
    # Script-scope event handlers retain the tool's function/session scope.
    $script:PrinterOutputConfigurationContext=$context
    Update-PrinterOutputConfigurationFilter $context ''
    $dialog.FindName('OutputConfigurationSearch').Add_TextChanged({Update-PrinterOutputConfigurationFilter $script:PrinterOutputConfigurationContext $script:PrinterOutputConfigurationContext.Dialog.FindName('OutputConfigurationSearch').Text})
    $dialog.FindName('OutputConfigurationSave').Add_Click({
        try{if(Save-PrinterUserOutputConfiguration $script:PrinterOutputConfigurationContext){$script:PrinterOutputConfigurationContext.Refresh=$true;$script:PrinterOutputConfigurationContext.Dialog.Close()}}
        catch{Show-PrinterDiagnosticMessage -Message $_.Exception.Message -Title 'Output Configuration' -Icon Warning|Out-Null}
    })
    $dialog.FindName('OutputConfigurationRemove').Add_Click({
        try{if(Save-PrinterUserOutputConfiguration $script:PrinterOutputConfigurationContext -Remove){$script:PrinterOutputConfigurationContext.Refresh=$true;$script:PrinterOutputConfigurationContext.Dialog.Close()}}
        catch{Show-PrinterDiagnosticMessage -Message $_.Exception.Message -Title 'Output Configuration' -Icon Warning|Out-Null}
    })
    $dialog.FindName('OutputConfigurationCancel').Add_Click({$script:PrinterOutputConfigurationContext.Dialog.Close()})
    $v.Busy=$true;Set-Busy $true;Update-PrinterUserButtons
    try{$null=$dialog.ShowDialog()}finally{$v.Busy=$false;$script:PrinterOutputConfigurationContext=$null;if(-not $script:PrinterWindowClosed){Set-Busy $false};Update-PrinterUserButtons}
    if($context.Refresh -and (Test-PrinterUserContext $context)){$v.Preferences=$null;Start-PrinterUserOperation ReadPreferences}
}
