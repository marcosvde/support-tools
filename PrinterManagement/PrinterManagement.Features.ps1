# Printer queue, bounded history and explicit operator exports.
$script:PrinterQueueView = $null
$script:PrinterHistoryEnabled = $true
$script:PrinterHistoryPath = Join-Path $env:LOCALAPPDATA 'EssilorLuxotticaSupportTools\PrinterManagement\OperationHistory.json'
$script:PrinterHistory = @()

function Update-PrinterHistoryGrid {
    if (-not $HistoryGrid) { return }
    $filter = [string]$HistoryFilterBox.Text
    $outcome = [string]$HistoryOutcomeCombo.SelectedItem
    $success = @('Completed','Submitted','Connected','Running','Read')
    $items = @($script:PrinterHistory | Where-Object {
        ($outcome -eq 'All' -or [string]::IsNullOrWhiteSpace($outcome) -or ($outcome -eq 'Success' -and $_.Outcome -in $success) -or ($outcome -eq 'Attention' -and $_.Outcome -notin $success)) -and
        ([string]::IsNullOrWhiteSpace($filter) -or (($_.Timestamp,$_.Operation,$_.Target,$_.Printer,$_.Outcome -join ' ').IndexOf($filter,[StringComparison]::OrdinalIgnoreCase) -ge 0))
    } | Sort-Object Timestamp -Descending)
    Set-DataGridItemsSource -Grid $HistoryGrid -Items $items
    $HistoryCountText.Text = '{0} operation(s)' -f $items.Count
}

function Initialize-PrinterHistory {
    try { $script:PrinterHistory = @(Get-PrinterOperationHistory -Path $script:PrinterHistoryPath) }
    catch { $script:PrinterHistory = @(); Write-Log 'Operation history could not be loaded. The existing history file will not be overwritten.' 'WARNING' }
    Update-PrinterHistoryGrid
}

function Add-PrinterHistory {
    param([string]$Operation, [string]$Target = '', [string]$Printer = '', [string]$Outcome)
    if (-not $script:PrinterHistoryEnabled) { return }
    try {
        Add-PrinterOperationRecord -Path $script:PrinterHistoryPath -Operation $Operation -Target $Target -Printer $Printer -Outcome $Outcome
        $script:PrinterHistory = @(Get-PrinterOperationHistory -Path $script:PrinterHistoryPath)
        Update-PrinterHistoryGrid
    }
    catch { Write-Log 'The operation result is unchanged, but its history entry could not be saved.' 'WARNING' }
}

function Show-PrinterReportSaveDialog {
    param([string]$Kind)
    $dialog = New-Object Microsoft.Win32.SaveFileDialog
    $extension = if ($Kind -eq 'Logs') { '.txt' } else { '.csv' }
    $dialog.DefaultExt = $extension
    $dialog.Filter = if ($Kind -eq 'Logs') { 'Text files (*.txt)|*.txt' } else { 'CSV files (*.csv)|*.csv' }
    $dialog.FileName = 'Printer{0}-{1}{2}' -f $Kind, (Get-Date).ToString('yyyyMMdd-HHmmss'), $extension
    $dialog.OverwritePrompt = $true
    if ($dialog.ShowDialog($window)) { return $dialog.FileName }
    return $null
}

function Start-PrinterReportExport {
    param([ValidateSet('Inventory','History','Logs')][string]$Kind)
    if ($global:IsBusy -or $script:PrinterWritePending -or $script:PrinterWindowClosed) { return }
    $items = @(); $logText = ''
    if ($Kind -eq 'Inventory') { $items = @($global:RemoteInventory | Select-Object PrinterName,PortName,PortIPAddress,DriverName,PrinterStatus,Default,Shared,ComputerName,CatalogPrinter,CatalogIP) }
    elseif ($Kind -eq 'History') { $items = @($HistoryGrid.ItemsSource | Select-Object Timestamp,Operation,Target,Printer,Outcome) }
    else { $logText = ([Windows.Documents.TextRange]::new($LogBox.Document.ContentStart,$LogBox.Document.ContentEnd)).Text }
    Set-Busy $true
    try {
        $path = Show-PrinterReportSaveDialog -Kind $Kind
        if ([string]::IsNullOrWhiteSpace($path) -or $script:PrinterWindowClosed) { return }
        Export-PrinterReport -Path $path -Kind $Kind -Items $items -LogText $logText
        Write-Log ('{0} export saved: {1}' -f $Kind,$path) 'OK'
        Add-PrinterHistory -Operation ('Export ' + $Kind) -Outcome Completed
        Set-FooterStatus ('{0} export saved.' -f $Kind)
    }
    catch { Show-PrinterDiagnosticMessage -Message ('Could not save the report: {0}' -f $_.Exception.Message) -Title 'Export Failed' -Icon Warning | Out-Null }
    finally { if (-not $script:PrinterWindowClosed) { Set-Busy $false } }
}

function Get-PrinterQueueXaml {
    return @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Title="Printer Queue" Width="950" Height="550" MinWidth="720" MinHeight="400" WindowStartupLocation="CenterOwner" Background="#F3F5F7">
 <Grid Margin="16">
  <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
  <StackPanel Margin="0,0,0,12"><TextBlock Name="QueueTitle" FontSize="18" FontWeight="SemiBold" TextWrapping="Wrap"/><TextBlock Name="QueueSummary" Margin="0,6,0,0" TextWrapping="Wrap"/></StackPanel>
  <DataGrid Name="QueueGrid" Grid.Row="1" AutoGenerateColumns="False" IsReadOnly="True" CanUserAddRows="False" SelectionMode="Extended" SelectionUnit="FullRow" AlternatingRowBackground="#F8FAFC">
   <DataGrid.Columns>
    <DataGridTextColumn Header="Job ID" Binding="{Binding ID}" Width="75"/>
    <DataGridTextColumn Header="Status" Binding="{Binding Status}" Width="*"/>
    <DataGridTextColumn Header="Submitted (UTC)" Binding="{Binding Submitted}" Width="220"/>
    <DataGridTextColumn Header="Pages" Binding="{Binding TotalPages}" Width="70"/>
    <DataGridTextColumn Header="Printed" Binding="{Binding PagesPrinted}" Width="70"/>
    <DataGridTextColumn Header="Size (bytes)" Binding="{Binding Size}" Width="100"/>
   </DataGrid.Columns>
  </DataGrid>
  <WrapPanel Grid.Row="2" HorizontalAlignment="Right" Margin="0,12,0,8">
   <Button Name="QueueRefresh" Content="REFRESH QUEUE" Height="34" Padding="12,4" Margin="0,0,8,0"/>
   <Button Name="QueueCancel" Content="CANCEL SELECTED JOBS" Height="34" Padding="12,4" Margin="0,0,8,0" IsEnabled="False"/>
   <Button Name="QueueTestPage" Content="PRINT TEST PAGE" Height="34" Padding="12,4" Margin="0,0,8,0"/>
   <Button Name="QueueClose" Content="CLOSE" Height="34" Padding="12,4"/>
  </WrapPanel>
  <StackPanel Grid.Row="3" Orientation="Horizontal"><ProgressBar Name="QueueProgress" Width="80" Height="6" IsIndeterminate="True" Visibility="Collapsed" Margin="0,0,10,0"/><TextBlock Name="QueueFooter" Text="Ready." TextWrapping="Wrap"/></StackPanel>
 </Grid>
</Window>
'@
}

function Test-PrinterQueueContext {
    param($Context)
    return ($script:PrinterQueueView -and -not $script:PrinterQueueView.Closed -and
        [object]::ReferenceEquals($script:PrinterQueueView, $Context.View) -and
        (Test-PrinterInventoryTarget -Context $Context) -and
        [object]::ReferenceEquals($InventoryGrid.SelectedItem,$Context.OriginalRow) -and
        (Get-ObjectValue $Context.OriginalRow 'PrinterName') -ceq $Context.Row.PrinterName -and
        (Get-ObjectValue $Context.OriginalRow 'PortName') -ceq $Context.Row.PortName -and
        (Get-ObjectValue $Context.OriginalRow 'PortIPAddress') -ceq $Context.Row.PortIPAddress -and
        (Get-ObjectValue $Context.OriginalRow 'DriverName') -ceq $Context.Row.DriverName)
}

function Update-PrinterQueueButtons {
    $view = $script:PrinterQueueView
    if (-not $view -or $view.Closed) { return }
    $canWrite = (-not $view.Busy -and [bool]$global:RemoteWriteActionsAvailable)
    $view.Refresh.IsEnabled = -not $view.Busy
    $view.TestPage.IsEnabled = -not $view.Busy
    $view.Cancel.IsEnabled = ($canWrite -and $view.Grid.SelectedItems.Count -gt 0)
    $view.Grid.IsEnabled = -not $view.Busy
    $view.Close.IsEnabled = -not $script:PrinterWritePending
}

function Invoke-PrinterQueueWorker {
    param($Request,$Progress)
    $ErrorActionPreference = 'Stop'
    try {
        Import-Module $Request.InventoryModule -Force -ErrorAction Stop
        Import-Module $Request.QueueModule -Force -ErrorAction Stop
        $Progress.Enqueue([pscustomobject]@{ Message = 'Processing the captured printer queue on the target computer.'; Level = 'INFO' })
        return Invoke-PrinterQueueOperation -Action $Request.Action -Device $Request.Device -Credential $Request.Credential -Row $Request.Row -SelectedJobs $Request.SelectedJobs
    }
    finally { $Request.Credential = $null }
}

function Set-PrinterQueueFailure {
    param($Context,[string]$Message)
    $Context.View.Progress.Visibility = [Windows.Visibility]::Collapsed
    Add-PrinterHistory -Operation $Context.Action -Target $Context.Device.Name -Printer $Context.Row.PrinterName -Outcome $(if($Context.Submitted) {'Unconfirmed'} else {'Failed'})
    if (-not (Test-PrinterQueueContext $Context)) { return }
    $Context.View.Footer.Text = 'Operation could not be confirmed. Refresh before retrying.'
    $note = if ($Context.Submitted) { 'The request may already have affected the queue. Refresh before retrying; cancellation or printing is not undone by a failed response.' } else { 'No change request was submitted.' }
    Write-Log ('Queue operation {0} failed on {1}: {2}' -f $Context.Action,$Context.Device.Name,$Message) 'ERROR'
    Show-PrinterDiagnosticMessage -Message ($Message + "`r`n" + $note) -Title 'Printer Queue' -Icon Warning | Out-Null
}

function Complete-PrinterQueueOperation {
    param($Results,$Context)
    $view = $Context.View
    $view.Progress.Visibility = [Windows.Visibility]::Collapsed
    if (-not (Test-PrinterQueueContext $Context)) { return }
    if ($Results.Count -ne 1 -or $Results[0].TargetName -ne $Context.Device.Name -or $Results[0].PrinterName -ne $Context.Row.PrinterName -or $Results[0].Action -ne $Context.Action) { throw 'The queue worker returned an invalid target/printer response.' }
    $result = $Results[0].Result
    if ($Context.Action -eq 'ReadQueue') {
        if ($result.Status -ne 'Read' -or -not $result.PSObject.Properties['Jobs']) { throw 'The queue worker returned an invalid inventory.' }
        Set-DataGridItemsSource -Grid $view.Grid -Items @($result.Jobs)
        $view.Summary.Text = 'Spooler: {0} | Jobs: {1}{2}' -f $result.SpoolerStatus,$result.TotalJobs,$(if($result.Truncated){' (showing first 500; refresh before selecting other jobs)'}else{''})
        $view.Footer.Text = 'Queue loaded. Select job IDs to cancel, or print a test page.'
        Add-PrinterHistory -Operation 'ReadQueue' -Target $Context.Device.Name -Printer $Context.Row.PrinterName -Outcome Read
        return
    }
    if ($Context.Action -eq 'TestPage') {
        if ($result.Status -ne 'Submitted') { throw 'Windows did not confirm test-page submission.' }
        $message = 'Windows accepted the test-page request. Check the physical page at the printer.'
        Add-PrinterHistory -Operation TestPage -Target $Context.Device.Name -Printer $Context.Row.PrinterName -Outcome Submitted
    }
    else {
        if ($result.Status -notin @('Completed','Unconfirmed')) { throw 'The queue worker returned an invalid cancellation result.' }
        $message = 'Cancellation confirmed: {0} | Already absent: {1} | Unconfirmed: {2} | Not attempted: {3}.' -f @($result.CancelledIDs).Count,@($result.AlreadyGoneIDs).Count,@($result.UnconfirmedIDs).Count,@($result.NotAttemptedIDs).Count
        if ($result.Status -eq 'Unconfirmed') { $message += "`r`n" + $result.Message }
        Add-PrinterHistory -Operation CancelJobs -Target $Context.Device.Name -Printer $Context.Row.PrinterName -Outcome $result.Status
    }
    $Context.Refresh = $true
    $view.Footer.Text = $message
    Write-Log ('{0} on {1} / {2}: {3}' -f $Context.Action,$Context.Device.Name,$Context.Row.PrinterName,$message) $(if($result.Status -eq 'Unconfirmed'){'WARNING'}else{'OK'})
    Show-PrinterDiagnosticMessage -Message $message -Title 'Printer Queue' -Icon $(if($result.Status -eq 'Unconfirmed'){'Warning'}else{'Information'}) | Out-Null
}

function Start-PrinterQueueOperation {
    param([ValidateSet('ReadQueue','CancelJobs','TestPage')][string]$Action)
    $view = $script:PrinterQueueView
    if (-not $view -or $view.Closed -or $view.Busy -or $global:IsBusy -or $script:PrinterWritePending -or $script:PrinterReadState.Operation -or $script:PrinterWriteState.Operation) { return }
    $base = $view.Context
    $context = @{ View=$view; Target=$base.Target; Device=$base.Device; OriginalRow=$base.OriginalRow; Row=$base.Row; Action=$Action; Submitted=$false; Refresh=$false }
    if (-not (Test-PrinterQueueContext $context)) { $view.Footer.Text='The target/printer changed. Close the queue and reload inventory.'; return }
    $selected = @()
    if ($Action -eq 'CancelJobs') {
        $selected = @($view.Grid.SelectedItems | ForEach-Object { [pscustomobject]@{ ID=[uint32]$_.ID; Fingerprint=[string]$_.Fingerprint } })
        if ($selected.Count -eq 0) { return }
    }
    $write = $Action -ne 'ReadQueue'
    if ($write -and -not $global:RemoteWriteActionsAvailable) { $view.Footer.Text='This session does not have an available printer write channel.'; return }
    $view.Busy=$true
    if ($write) { $script:PrinterWritePending=$true }
    Set-Busy $true
    Update-PrinterQueueButtons
    $started=$false; $credential=$null
    try {
        if ($write) {
            $message = if ($Action -eq 'TestPage') { 'Print a physical Windows test page on {0}, from {1}?' -f $context.Row.PrinterName,$context.Device.Name } else { 'Cancel only selected job IDs {0} on {1}, from {2}? Earlier printing cannot be undone.' -f (($selected.ID)-join ', '),$context.Row.PrinterName,$context.Device.Name }
            if ((Show-PrinterDiagnosticMessage -Message $message -Title 'Confirm Printer Action' -Buttons YesNo -Icon Warning) -ne [Windows.MessageBoxResult]::Yes) { return }
            if ($context.Device.IsLocal -and -not (Test-RunningAsAdministrator)) { throw 'An authorized elevated session is required for local job cancellation or test pages.' }
        }
        if (-not (Test-PrinterQueueContext $context)) { throw 'The confirmed target/printer changed.' }
        if (-not $context.Device.IsLocal) { $credential=Get-CurrentDeviceCredential; if(-not $credential){throw 'A remote credential was not provided.'} }
        if (-not (Test-PrinterQueueContext $context)) { throw 'The target/printer changed during sign-in.' }
        $request=@{ Action=$Action; Device=$context.Device; Row=$context.Row; SelectedJobs=$selected; Credential=$credential; InventoryModule=(Join-Path $ToolRoot 'Core\SupportTools.PrinterRemoteInventory.psm1'); QueueModule=(Join-Path $ToolRoot 'PrinterManagement\SupportTools.PrinterQueue.psm1') }
        $view.Progress.Visibility=[Windows.Visibility]::Visible; $view.Footer.Text='Processing printer queue...'
        $state=if($write){$script:PrinterWriteState}else{$script:PrinterReadState}
        $context.Submitted=$write
        $null=Start-SupportToolsBackgroundRead -Dispatcher $view.Window.Dispatcher -State $state -Worker ${function:Invoke-PrinterQueueWorker} -Arguments @($request) -Context $context `
            -OnSuccess {param($Results,$Context) Complete-PrinterQueueOperation $Results $Context} `
            -OnError {param($Failure,$Context) Set-PrinterQueueFailure $Context $Failure.Exception.Message} `
            -OnFinished {
                param($Context)
                if($Context.Action -ne 'ReadQueue'){$script:PrinterWritePending=$false}
                $Context.View.Busy=$false
                if(-not $script:PrinterWindowClosed){Set-Busy $false}
                if(-not $Context.View.Closed){$Context.View.Progress.Visibility=[Windows.Visibility]::Collapsed; Update-PrinterQueueButtons}
                if($Context.Refresh -and (Test-PrinterQueueContext $Context)){
                    # Let the finished worker callback release its state before opening a new runspace.
                    $null=$Context.View.Window.Dispatcher.BeginInvoke([Action]{if($script:PrinterQueueView -and -not $script:PrinterQueueView.Closed){Start-PrinterQueueOperation ReadQueue}},[Windows.Threading.DispatcherPriority]::Background)
                }
            }
        $started=$true
    }
    catch { Set-PrinterQueueFailure $context $_.Exception.Message }
    finally {
        $credential=$null
        if(-not $started){$view.Busy=$false; if($write){$script:PrinterWritePending=$false}; if(-not $script:PrinterWindowClosed){Set-Busy $false}; Update-PrinterQueueButtons}
    }
}

function Close-PrinterQueueView {
    param($Event)
    $view=$script:PrinterQueueView
    if($script:PrinterWritePending -or $script:PrinterWriteState.Operation){$Event.Cancel=$true; $view.Footer.Text='A queue change is in progress. Wait for its result before closing.'; return}
    $view.Closed=$true
    Stop-SupportToolsBackgroundRead -State $script:PrinterReadState
    if(-not $script:PrinterWindowClosed){Set-Busy $false}
}

function Open-PrinterQueue {
    param([switch]$TestPage)
    if($TestPage){Open-PrinterUserPrinting -TestPage;return}
    if($global:IsBusy -or $script:PrinterWritePending -or $script:PrinterWindowClosed -or $script:PrinterQueueView){return}
    $row=$InventoryGrid.SelectedItem
    if(-not $global:CurrentDevice -or -not $row -or [string]::IsNullOrWhiteSpace((Get-ObjectValue $row 'PrinterName'))){return}
    $queueWindow=[Windows.Markup.XamlReader]::Parse((Get-PrinterQueueXaml))
    $queueWindow.Owner=$window
    $view=@{Window=$queueWindow; Closed=$false; Busy=$false}
    foreach($pair in @{Grid='QueueGrid'; Summary='QueueSummary'; Footer='QueueFooter'; Progress='QueueProgress'; Refresh='QueueRefresh'; Cancel='QueueCancel'; TestPage='QueueTestPage'; Close='QueueClose'}.GetEnumerator()){$view[$pair.Key]=$queueWindow.FindName($pair.Value)}
    $view.Context=@{Target=$global:CurrentDevice; Device=[pscustomobject]@{Name=[string]$global:CurrentDevice.Name; IsLocal=[bool]$global:CurrentDevice.IsLocal}; OriginalRow=$row; Row=[pscustomobject]@{PrinterName=Get-ObjectValue $row 'PrinterName'; PortName=Get-ObjectValue $row 'PortName'; PortIPAddress=Get-ObjectValue $row 'PortIPAddress'; DriverName=Get-ObjectValue $row 'DriverName'}}
    $queueWindow.FindName('QueueTitle').Text='{0} — {1}' -f $view.Context.Row.PrinterName,$view.Context.Device.Name
    $script:PrinterQueueView=$view
    $view.Refresh.Add_Click({Start-PrinterQueueOperation ReadQueue})
    $view.Cancel.Add_Click({Start-PrinterQueueOperation CancelJobs})
    $view.TestPage.Add_Click({Open-PrinterUserPrinting -Owner $script:PrinterQueueView.Window -TestPage})
    $view.Close.Add_Click({$script:PrinterQueueView.Window.Close()})
    $view.Grid.Add_SelectionChanged({Update-PrinterQueueButtons})
    $queueWindow.Add_Closing({Close-PrinterQueueView -Event $_})
    $view.AutoTestPage=[bool]$TestPage
    $queueWindow.Add_ContentRendered({if($script:PrinterQueueView.AutoTestPage){Start-PrinterQueueOperation TestPage}; if(-not $script:PrinterQueueView.Busy){Start-PrinterQueueOperation ReadQueue}})
    Update-PrinterQueueButtons
    try{$null=$queueWindow.ShowDialog()}
    finally{$script:PrinterQueueView=$null}
}
