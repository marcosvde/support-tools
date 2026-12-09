#requires -Version 5.1
[CmdletBinding()]
param()
$ErrorActionPreference='Stop'
Import-Module Microsoft.PowerShell.Utility -ErrorAction Stop
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName System.Windows.Forms
$root=Split-Path -Parent $PSScriptRoot
$fixtureRoot=Join-Path $root ('tmp\printer-completion\'+[guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory -Path $fixtureRoot -Force
$tokens=$null; $errors=$null
$guiAst=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'PrinterManagement\PrinterManagement_Remote_GUI.ps1'),[ref]$tokens,[ref]$errors)
if($errors.Count){throw ($errors.Message -join '; ')}
$queueAst=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'PrinterManagement\SupportTools.PrinterQueue.psm1'),[ref]$tokens,[ref]$errors)
if($errors.Count){throw ($errors.Message -join '; ')}
$script:assertions=0
function Assert-Test {param([bool]$Condition,[string]$Message) if(-not $Condition){throw $Message}; $script:assertions++}
function Get-TestFunction {
 param($Ast,[string]$Name)
 $nodes=@($Ast.EndBlock.Statements|Where-Object{$_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -eq $Name})
 if($nodes.Count -ne 1){throw "Missing production function: $Name"}; $nodes[0].Extent.Text
}
function Get-TestStatement {
 param([string]$Prefix)
 $nodes=@($guiAst.EndBlock.Statements|Where-Object{$_.Extent.Text.StartsWith($Prefix)})
 if($nodes.Count -ne 1){throw "Missing production statement: $Prefix"}; $nodes[0].Extent.Text
}
function Test-NativeQueue {
 param([string]$Action,[string]$Mode,[bool]$Local=$false)
 foreach($name in @('Get-PrinterQueueScript','Invoke-PrinterQueueOperation')){. ([scriptblock]::Create((Get-TestFunction $queueAst $name)))}
 $fixture=@{Mode='Seed'; Sessions=0; Removed=0; Cancels=@(); Pages=0; Jobs=@(); Credential=''; PrinterReads=0}
 foreach($id in @(7,8,9)){$fixture.Jobs += [pscustomobject]@{ID=$id; SubmittedTime=[datetime]'2026-01-01T10:00:00Z'; Size=120; TotalPages=2; PagesPrinted=0; JobStatus='Spooling'; DocumentName='Private fixture document'; UserName='Private fixture user'}}
 function Import-Module {param($Name,$ErrorAction)}
 function Test-PrinterQueueAdministrator {$Mode -ne 'LocalDenied'}
 function New-PrinterPSSession {
  param($Device,$Credential)
  Assert-Test ($Device.Name -eq 'target.example.invalid') 'Native transport must use its captured target.'
  if($fixture.Mode -eq 'SessionFailure'){throw 'Synthetic session failure.'}
  $fixture.Credential=$Credential.UserName; $fixture.Sessions++; [pscustomobject]@{Fixture=$true}
 }
 function Remove-PSSession {param($Session,$ErrorAction) $fixture.Removed++}
 function Invoke-Command {param($Session,$ScriptBlock,$ArgumentList,$ErrorAction) if($fixture.Mode -eq 'TransportFailure'){throw 'Synthetic transport failure.'}; & $ScriptBlock @ArgumentList}
 function Get-Printer {
  param($Name,$ErrorAction)
  $fixture.PrinterReads++
  [pscustomobject]@{Name='Fixture printer'; PortName=$(if($fixture.Mode -eq 'StalePort'){'changed'}else{'fixture-port'}); DriverName=$(if($fixture.Mode -eq 'StaleDriver'){'changed'}else{'Fixture driver'})}
 }
 function Get-PrinterPort {param($Name,$ErrorAction) [pscustomobject]@{Name='fixture-port'; PrinterHostAddress=$(if($fixture.Mode -eq 'StaleIp'){'192.0.2.99'}else{'192.0.2.1'})}}
 function Get-Service {param($Name,$ErrorAction) if($fixture.Mode -eq 'ServiceFailure'){throw 'Synthetic service read failure.'}; [pscustomobject]@{Status=$(if($fixture.Mode -eq 'Stopped'){'Stopped'}else{'Running'})}}
 function Get-PrintJob {param($PrinterName,$ErrorAction) if($fixture.Mode -eq 'ReadDenied'){throw 'Synthetic queue read denial.'}; $fixture.Jobs}
 function Remove-PrintJob {
  param($PrinterName,$ID,$ErrorAction)
  Assert-Test ($PrinterName -eq 'Fixture printer') 'Cancellation must use the captured printer.'
  if($fixture.Mode -eq 'Denied' -or ($fixture.Mode -eq 'Partial' -and $ID -eq 8)){throw [UnauthorizedAccessException]::new('Synthetic job cancellation denial.')}
  $fixture.Cancels += $ID
  if($fixture.Mode -ne 'NotRemoved'){$fixture.Jobs=@($fixture.Jobs|Where-Object{$_.ID -ne $ID})}
 }
 function Get-CimInstance {param($ClassName,$ErrorAction) [pscustomobject]@{Name='Fixture printer'; PortName=$(if($fixture.Mode -eq 'WrongCim'){'changed'}else{'fixture-port'}); DriverName='Fixture driver'}}
 function Invoke-CimMethod {
  param($InputObject,$MethodName,$ErrorAction)
  Assert-Test ($MethodName -eq 'PrintTestPage' -and $InputObject.Name -eq 'Fixture printer') 'Test page must invoke the fixed method on the captured printer.'
  $fixture.Pages++; [pscustomobject]@{ReturnValue=$(if($fixture.Mode -eq 'ReturnFailure'){5}else{0})}
 }
 $row=[pscustomobject]@{PrinterName='Fixture printer'; PortName='fixture-port'; PortIPAddress='192.0.2.1'; DriverName='Fixture driver'}
 $device=[pscustomobject]@{Name='target.example.invalid'; IsLocal=$Local}
 $credential=[pscredential]::new('example.invalid\fixture',[Security.SecureString]::new())
 $seed=Invoke-PrinterQueueOperation -Action ReadQueue -Device $device -Credential $credential -Row $row
 $selected=@($seed.Result.Jobs|Select-Object ID,Fingerprint)
 $fixture.Mode=$Mode
 if($Mode -eq 'Empty' -or $Mode -eq 'Gone'){$fixture.Jobs=@()}
 if($Mode -eq 'Many'){$fixture.Jobs=@(1..520|ForEach-Object{[pscustomobject]@{ID=$_; SubmittedTime=[datetime]'2026-01-01'; Size=1; TotalPages=1; JobStatus='Queued'}})}
 if($Mode -eq 'Reused'){$fixture.Jobs[0].DocumentName='Different fixture job'}
 if($Mode -eq 'InvalidSelection'){$selected[0].Fingerprint='invalid'}
 if($Mode -eq 'Duplicate'){$selected=@($selected[0],$selected[0])}
 if($Mode -eq 'NoCredential'){$credential=$null}
 $failed=$false; $failure=''
 try{$result=Invoke-PrinterQueueOperation -Action $Action -Device $device -Credential $credential -Row $row -SelectedJobs $selected}catch{$failed=$true; $failure=$_.Exception.Message}
 $expectFailure=$Mode -in @('StalePort','StaleDriver','StaleIp','SessionFailure','TransportFailure','NoCredential','InvalidSelection','Duplicate','ReadDenied') -or ($Action -eq 'TestPage' -and $Mode -in @('Stopped','WrongCim','ReturnFailure')) -or ($Action -ne 'ReadQueue' -and $Mode -eq 'LocalDenied')
 Assert-Test ($failed -eq $expectFailure) "Native outcome mismatch: $Action/$Mode. $failure"
 Assert-Test ($fixture.Sessions -eq $fixture.Removed) 'Native sessions must be removed after every successful or failed operation.'
 if($Local){Assert-Test ($fixture.Sessions -eq 0) 'Local mode must skip remote sessions.'}
 if($failed){Assert-Test ($fixture.Cancels.Count -eq 0 -or $Action -eq 'CancelJobs') 'Rejected reads/test pages must not cancel jobs.'; return}
 Assert-Test ($result.TargetName -eq $device.Name -and $result.PrinterName -eq $row.PrinterName) 'Native result must identify captured target and printer.'
 if($Action -eq 'ReadQueue'){
  Assert-Test ($fixture.Cancels.Count -eq 0 -and $fixture.Pages -eq 0) 'Queue reads must not mutate jobs or print pages.'
  Assert-Test (($result|ConvertTo-Json -Depth 6) -notlike '*Private fixture*') 'Document/user names must not leave the endpoint.'
  if($Mode -eq 'Many'){Assert-Test ($result.Result.Jobs.Count -eq 500 -and $result.Result.TotalJobs -eq 520 -and $result.Result.Truncated) 'Large queues must limit returned rows and disclose truncation.'}
  elseif($Mode -eq 'Empty'){Assert-Test ($result.Result.Jobs.Count -eq 0) 'Empty queue is a valid successful read.'}
  else{Assert-Test ($result.Result.Jobs.Count -eq 3 -and $result.Result.Jobs[0].Fingerprint -match '^[A-F0-9]{64}$') 'Queue reads must return usable stable job fingerprints.'}
  if($Mode -eq 'ServiceFailure'){Assert-Test ($result.Result.SpoolerStatus -eq 'Unknown') 'Service read failure must not discard an available queue.'}
 }elseif($Action -eq 'CancelJobs'){
  if($Mode -in @('Reused','Denied','Partial','NotRemoved')){
   Assert-Test ($result.Result.Status -eq 'Unconfirmed' -and $result.Result.UnconfirmedIDs.Count -eq 1) 'Reused/denied/unverified jobs must report unconfirmed cancellation.'
   Assert-Test ($result.Result.NotAttemptedIDs.Count -ge 1) 'Remaining selected jobs must be reported as not attempted after failure.'
   if($Mode -eq 'Reused'){Assert-Test ($fixture.Cancels.Count -eq 0) 'A reused job ID must never cancel its new owner.'}
   if($Mode -eq 'Partial'){Assert-Test ($result.Result.CancelledIDs.Count -eq 1 -and $fixture.Cancels[0] -eq 7) 'Partial cancellation must retain evidence of earlier confirmed changes.'}
  }elseif($Mode -eq 'Gone'){Assert-Test ($result.Result.AlreadyGoneIDs.Count -eq 3 -and $fixture.Cancels.Count -eq 0) 'Jobs absent before cancellation must be reported without issuing removal.'}
  else{Assert-Test ($result.Result.CancelledIDs.Count -eq 3 -and $fixture.Cancels.Count -eq 3) 'Only captured selected jobs must be removed and verified.'}
 }else{Assert-Test ($result.Result.Status -eq 'Submitted' -and $fixture.Pages -eq 1 -and $result.Result.Message -like '*physical page*') 'Test-page success must mean accepted submission, not verified physical printing.'}
}
foreach($mode in @('Success','Empty','Many','StalePort','StaleDriver','StaleIp','ServiceFailure','ReadDenied','SessionFailure','TransportFailure','NoCredential')){Test-NativeQueue ReadQueue $mode}
foreach($mode in @('Success','Gone','Reused','Denied','Partial','NotRemoved','InvalidSelection','Duplicate','StalePort','StaleDriver','StaleIp','TransportFailure')){Test-NativeQueue CancelJobs $mode}
foreach($mode in @('Success','Stopped','WrongCim','ReturnFailure','StaleIp','TransportFailure')){Test-NativeQueue TestPage $mode}
Test-NativeQueue ReadQueue Success $true
Test-NativeQueue CancelJobs LocalDenied $true
Test-NativeQueue TestPage LocalDenied $true
'PASS: actual local/WinRM queue scripts, selected-job fingerprints, reused/missing jobs, partial cancellation, test-page submission and session cleanup.'

Import-Module (Join-Path $root 'PrinterManagement\SupportTools.PrinterReports.psm1') -Force
$historyPath=Join-Path $fixtureRoot 'history.json'
Assert-Test (@(Get-PrinterOperationHistory -Path $historyPath).Count -eq 0) 'Missing history must load as an empty list.'
Add-PrinterOperationRecord -Path $historyPath -Operation ReadQueue -Target 'target.example.invalid' -Printer 'Fixture printer' -Outcome Read
$history=@(Get-PrinterOperationHistory -Path $historyPath)
Assert-Test ($history.Count -eq 1 -and @($history[0].PSObject.Properties.Name).Count -eq 5) 'History must use the bounded five-field metadata schema.'
Assert-Test ((Get-Content -LiteralPath $historyPath -Raw) -notmatch 'Credential|DocumentName|UserName|password') 'History must not serialize credential or job content fields.'
$records=@(1..1000|ForEach-Object{[pscustomobject]@{Timestamp='2026-01-01T00:00:00.0000000Z'; Operation='Fixture'; Target='target.example.invalid'; Printer='Fixture printer'; Outcome='Completed'}})
ConvertTo-Json -InputObject $records -Depth 3|Set-Content -LiteralPath $historyPath -Encoding UTF8
Add-PrinterOperationRecord -Path $historyPath -Operation TestPage -Outcome Submitted
$history=@(Get-PrinterOperationHistory -Path $historyPath)
Assert-Test ($history.Count -eq 1000 -and $history[-1].Operation -eq 'TestPage') 'History retention must preserve the latest operation while limiting records to 1000.'
Assert-Test (@(Get-ChildItem -LiteralPath $fixtureRoot -Filter '.history-*.tmp').Count -eq 0) 'Atomic history writes must clean their own temporary files.'
foreach($bad in @('not json','[{"Timestamp":"invalid","Operation":"x","Target":"x","Printer":"x","Outcome":"x"}]','[{"Timestamp":"2026-01-01","Operation":"x","Target":"x","Printer":"x","Outcome":"x","Password":"fixture"}]')){
 Set-Content -LiteralPath $historyPath -Value $bad -Encoding UTF8
 $before=(Get-FileHash -LiteralPath $historyPath).Hash; $failed=$false
 try{Add-PrinterOperationRecord -Path $historyPath -Operation Fixture -Outcome Read}catch{$failed=$true}
 Assert-Test ($failed -and (Get-FileHash -LiteralPath $historyPath).Hash -eq $before) 'Corrupt/invalid history must be rejected without overwriting it.'
}
[IO.File]::WriteAllText($historyPath,('x'*1048577)); $failed=$false
try{Get-PrinterOperationHistory -Path $historyPath|Out-Null}catch{$failed=$true}
Assert-Test $failed 'Oversized history must be rejected before parsing.'
$inventoryPath=Join-Path $fixtureRoot 'inventory.csv'
$unsafe=[pscustomobject]@{PrinterName='=1+1'; PortName="`t@formula"; DriverName='Fixture driver'; Credential='Never export this'; PrinterStatus='Normal'}
Export-PrinterReport -Path $inventoryPath -Kind Inventory -Items @($unsafe)
$csv=@(Import-Csv -LiteralPath $inventoryPath)
Assert-Test ($csv[0].PrinterName -eq "'=1+1" -and $csv[0].PortName.StartsWith("'")) 'CSV exports must neutralize spreadsheet formulas including whitespace prefixes.'
Assert-Test ((Get-Content -LiteralPath $inventoryPath -Raw) -notlike '*Never export this*') 'Inventory export must include only approved inventory columns.'
Export-PrinterReport -Path (Join-Path $fixtureRoot 'empty.csv') -Kind History
Assert-Test ((Get-Content -LiteralPath (Join-Path $fixtureRoot 'empty.csv')).StartsWith('"Timestamp","Operation"')) 'Empty exports must retain CSV headers.'
$logsPath=Join-Path $fixtureRoot 'logs.txt'
Export-PrinterReport -Path $logsPath -Kind Logs -LogText "Normal activity`r`npassword=HiddenFixture`r`naccess_token: HiddenFixture`r`n`"client_secret`": `"HiddenFixture`"`r`nAuthorization: Bearer HiddenFixture"
$logs=Get-Content -LiteralPath $logsPath -Raw
Assert-Test ($logs -notlike '*HiddenFixture*' -and $logs -like '*Normal activity*') 'Log export must redact explicit secrets while retaining ordinary activity.'
$failed=$false
try{Export-PrinterReport -Path (Join-Path $fixtureRoot 'missing\x.csv') -Kind Inventory}catch{$failed=$true}
Assert-Test $failed 'Report write failures must be reported rather than claimed as saved.'
'PASS: actual bounded history, atomic cleanup, corrupt/oversized rejection, CSV field selection/formula safety and explicit log redaction.'

# Actual features and GUI callbacks with safe storage/operation fixtures.
. ([scriptblock]::Create((Get-TestStatement '[xml]$xaml =')))
$reader=New-Object Xml.XmlNodeReader $xaml
$window=[Windows.Markup.XamlReader]::Load($reader)
foreach($node in $xaml.SelectNodes('//*[@Name]')){Set-Variable -Name $node.Name -Value $window.FindName($node.Name)}
foreach($name in @('Set-Busy','Update-ActionButtons','Get-ObjectValue','Test-IPv4Address','Test-PrinterRowIsTcpIp','Test-PrinterInventoryTarget','Set-DataGridItemsSource','ConvertTo-ObjectCollection')){. ([scriptblock]::Create((Get-TestFunction $guiAst $name)))}
. (Join-Path $root 'PrinterManagement\PrinterManagement.Features.ps1')
$script:PrinterHistoryPath=Join-Path $fixtureRoot 'ui-history.json'
$script:PrinterReadState=@{Operation=$null}; $script:PrinterWriteState=@{Operation=$null}; $script:PrinterWritePending=$false; $script:PrinterWindowClosed=$false
$global:IsBusy=$false; $global:RemoteWriteActionsAvailable=$true
$global:CurrentDevice=[pscustomobject]@{Name='target.example.invalid'; IsLocal=$false}
$global:LastInventoryMethod='WinRM fixture'; $global:RemoteInventory=@($unsafe)
$probe=@{Logs=@(); Messages=@(); Kind=''; Path=$null; Confirm='Yes'; WorkerRequest=$null; Credentials=0; Refreshed=0; Finished=$null; Success=$null; Error=$null; Context=$null}
function Write-Log {param($Message,$Level='INFO') $probe.Logs+=$Message}
function Set-FooterStatus {param($Text) $FooterStatusText.Text=$Text}
function Show-PrinterDiagnosticMessage {param($Message,$Title,$Buttons='OK',$Icon='Information') $probe.Messages+=$Message; if($Buttons -eq 'YesNo'){return [Windows.MessageBoxResult]::$($probe.Confirm)}; return [Windows.MessageBoxResult]::OK}
function Show-PrinterReportSaveDialog {param($Kind) $probe.Kind=$Kind; $probe.Path}
function Get-CurrentDeviceCredential {$probe.Credentials++; [pscredential]::Empty}
function Test-RunningAsAdministrator {$true}
function Start-SupportToolsBackgroundRead {
 param($Dispatcher,$State,$Worker,$Arguments,$Context,$OnSuccess,$OnError,$OnFinished)
 $State.Operation=[pscustomobject]@{Fixture=$true}; $probe.WorkerRequest=$Arguments[0]; $probe.Context=$Context; $probe.Success=$OnSuccess; $probe.Error=$OnError; $probe.Finished=$OnFinished
}
function Stop-SupportToolsBackgroundRead {param($State) $State.Operation=$null}
@('All','Success','Attention')|ForEach-Object{[void]$HistoryOutcomeCombo.Items.Add($_)}
$HistoryOutcomeCombo.SelectedIndex=0
Initialize-PrinterHistory
Add-PrinterHistory -Operation TestPage -Target 'target.example.invalid' -Printer 'Fixture printer' -Outcome Submitted
Add-PrinterHistory -Operation CancelJobs -Target 'other.example.invalid' -Printer 'Fixture printer' -Outcome Unconfirmed
Assert-Test ($HistoryGrid.Items.Count -eq 2) 'Actual history UI must display persisted operations.'
$HistoryFilterBox.Text='other'; Update-PrinterHistoryGrid
Assert-Test ($HistoryGrid.Items.Count -eq 1 -and $HistoryGrid.Items[0].Outcome -eq 'Unconfirmed') 'History text filter must select target/printer/outcome metadata.'
$HistoryFilterBox.Text=''; $HistoryOutcomeCombo.SelectedItem='Success'; Update-PrinterHistoryGrid
Assert-Test ($HistoryGrid.Items.Count -eq 1 -and $HistoryGrid.Items[0].Outcome -eq 'Submitted') 'History outcome filter must distinguish success from attention.'
$probe.Path=Join-Path $fixtureRoot 'ui-inventory.csv'; Start-PrinterReportExport Inventory
Assert-Test ((Test-Path -LiteralPath $probe.Path) -and -not $global:IsBusy -and $probe.Kind -eq 'Inventory') 'Actual export handler must save the inventory snapshot and restore UI state.'
$probe.Path=$null; $logsBefore=$probe.Logs.Count; Start-PrinterReportExport Logs
Assert-Test ($probe.Logs.Count -eq $logsBefore -and -not $global:IsBusy) 'Cancelled save dialog must create no export or success claim.'
$script:PrinterHistoryPath=Join-Path $fixtureRoot 'corrupt-ui.json'; Set-Content -LiteralPath $script:PrinterHistoryPath -Value 'invalid' -Encoding UTF8
$before=(Get-FileHash -LiteralPath $script:PrinterHistoryPath).Hash
Add-PrinterHistory -Operation TestPage -Outcome Submitted
Assert-Test ((Get-FileHash -LiteralPath $script:PrinterHistoryPath).Hash -eq $before -and $probe.Logs[-1] -like '*result is unchanged*') 'History failure must not overwrite data or invalidate an operation result.'
$script:PrinterHistoryEnabled=$false
$row=[pscustomobject]@{PrinterName='Fixture printer'; PortName='fixture-port'; PortIPAddress='192.0.2.1'; DriverName='Fixture driver'}
$InventoryGrid.ItemsSource=[Collections.ObjectModel.ObservableCollection[object]]::new(); $InventoryGrid.ItemsSource.Add($row); $InventoryGrid.SelectedItem=$row
$queueWindow=[Windows.Markup.XamlReader]::Parse((Get-PrinterQueueXaml))
$view=@{Window=$queueWindow; Grid=$queueWindow.FindName('QueueGrid'); Summary=$queueWindow.FindName('QueueSummary'); Footer=$queueWindow.FindName('QueueFooter'); Progress=$queueWindow.FindName('QueueProgress'); Refresh=$queueWindow.FindName('QueueRefresh'); Cancel=$queueWindow.FindName('QueueCancel'); TestPage=$queueWindow.FindName('QueueTestPage'); Close=$queueWindow.FindName('QueueClose'); Closed=$false; Busy=$false}
$view.Context=@{Target=$global:CurrentDevice; Device=[pscustomobject]@{Name=$global:CurrentDevice.Name; IsLocal=$false}; OriginalRow=$row; Row=$row.PSObject.Copy()}
$script:PrinterQueueView=$view; $ToolRoot=$root
$jobs=[Collections.ObjectModel.ObservableCollection[object]]::new(); $jobs.Add([pscustomobject]@{ID=7; Fingerprint=('A'*64); Status='Queued'}); $view.Grid.ItemsSource=$jobs; $view.Grid.SelectedItem=$jobs[0]
Update-PrinterQueueButtons
Assert-Test ($view.Cancel.IsEnabled -and $view.TestPage.IsEnabled) 'Queue write actions must be available with selected jobs and an authorized write channel.'
$probe.Confirm='No'; Start-PrinterQueueOperation CancelJobs
Assert-Test (-not $probe.WorkerRequest -and -not $view.Busy -and -not $script:PrinterWritePending) 'Declining cancellation must not submit a worker or retain ownership.'
$probe.Confirm='Yes'; Start-PrinterQueueOperation CancelJobs
Assert-Test ($probe.WorkerRequest.Action -eq 'CancelJobs' -and $probe.WorkerRequest.SelectedJobs[0].ID -eq 7 -and $script:PrinterWritePending -and $view.Busy) 'Actual cancellation starter must capture selected jobs and protect submitted writes.'
Assert-Test ($probe.Credentials -eq 1 -and -not $view.Cancel.IsEnabled -and -not $view.Close.IsEnabled) 'Credentials must be acquired before worker submission and conflicting queue controls disabled.'
$event=[pscustomobject]@{Cancel=$false}; Close-PrinterQueueView $event
Assert-Test ($event.Cancel -and -not $view.Closed) 'Queue closure must be blocked during a confirmed mutation.'
$request=$probe.WorkerRequest; Start-PrinterQueueOperation TestPage
Assert-Test ([object]::ReferenceEquals($probe.WorkerRequest,$request)) 'Duplicate queue mutations must not replace the captured request.'
$result=[pscustomobject]@{TargetName='target.example.invalid'; PrinterName='Fixture printer'; Action='CancelJobs'; Result=[pscustomobject]@{Status='Completed'; CancelledIDs=@(7); AlreadyGoneIDs=@(); UnconfirmedIDs=@(); NotAttemptedIDs=@(); Message=''}}
& $probe.Success @($result) $probe.Context
Assert-Test ($view.Progress.Visibility -eq [Windows.Visibility]::Collapsed -and $probe.Messages[-1] -like '*confirmed: 1*') 'Queue progress must collapse before the result dialog with confirmed counts.'
$probe.Context.Refresh=$false; $script:PrinterWriteState.Operation=$null; & $probe.Finished $probe.Context
Assert-Test (-not $view.Busy -and -not $global:IsBusy -and -not $script:PrinterWritePending) 'Actual completion callback must restore queue and main-window ownership.'
$global:RemoteWriteActionsAvailable=$false; Update-PrinterQueueButtons
Assert-Test (-not $view.Cancel.IsEnabled -and $view.TestPage.IsEnabled -and $view.Refresh.IsEnabled) 'User test-page navigation must remain available independently of the administrative cancellation channel.'
$probe.WorkerRequest=$null; Start-PrinterQueueOperation TestPage
Assert-Test (-not $probe.WorkerRequest) 'Unavailable write channel must prevent test-page submission.'
Start-PrinterQueueOperation ReadQueue
Assert-Test ($script:PrinterReadState.Operation -and -not $script:PrinterWritePending -and $view.Close.IsEnabled) 'Queue reads must use cancellable read ownership.'
$event=[pscustomobject]@{Cancel=$false}; Close-PrinterQueueView $event
Assert-Test (-not $event.Cancel -and $view.Closed -and -not $script:PrinterReadState.Operation -and -not $global:IsBusy) 'Read closure must detach the worker and restore main-window ownership.'
$queueWindow.Close(); $script:PrinterQueueView=$null
# Exercise the actual modal creation, button subscriptions and automatic test-page entry offscreen.
$realQueueXaml=Get-PrinterQueueXaml
function Get-PrinterQueueXaml { $realQueueXaml.Replace('WindowStartupLocation="CenterOwner"','WindowStartupLocation="Manual" Left="-10000" Top="-10000" ShowActivated="False" ShowInTaskbar="False"') }
$probe.OpenActions=@(); $probe.OpenWired=$false
function Open-PrinterUserPrinting {
 param([switch]$TestPage,$Owner=$window)
 Assert-Test ([bool]$TestPage) 'Actual queue test-page entry must select the user printing workflow.'
 $probe.OpenActions+='TestPage'
}
function Start-PrinterQueueOperation {
 param($Action)
 $probe.OpenActions+=$Action
 if($probe.OpenWired){return}
 $probe.OpenWired=$true
 $actualView=$script:PrinterQueueView
 Assert-Test ($actualView.Window.Owner -eq $window -and $actualView.Context.Row.PrinterName -eq 'Fixture printer') 'Actual queue dialog must own the main window and captured selected printer.'
 $actualView.Grid.ItemsSource=$jobs; $actualView.Grid.SelectedItem=$jobs[0]
 Update-PrinterQueueButtons
 foreach($button in @($actualView.Refresh,$actualView.TestPage,$actualView.Cancel)){$button.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))}
 $actualView.Close.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
}
$window.WindowStartupLocation=[Windows.WindowStartupLocation]::Manual; $window.Left=-10000; $window.Top=-10000; $window.ShowActivated=$false; $window.ShowInTaskbar=$false
$global:RemoteWriteActionsAvailable=$true
$window.Show()
$watchFlags=@{TimedOut=$false}; $watchdog=[Windows.Threading.DispatcherTimer]::new(); $watchdog.Interval=[timespan]::FromSeconds(5)
$testOwner=$window
$watchdog.Add_Tick([EventHandler]{$watchFlags.TimedOut=$true; $testOwner.Close()}.GetNewClosure()); $watchdog.Start()
try{
 Open-PrinterQueue
 Assert-Test (-not $watchFlags.TimedOut -and ($probe.OpenActions -join ',') -eq 'ReadQueue,ReadQueue,TestPage,CancelJobs' -and -not $script:PrinterQueueView) 'Actual modal queue must wire refresh, test page, selected cancellation and close.'
 $probe.OpenActions=@(); $probe.OpenWired=$false
 Open-PrinterQueue -TestPage
 Assert-Test (-not $watchFlags.TimedOut -and $probe.OpenActions[0] -eq 'TestPage' -and -not $script:PrinterQueueView) 'Context test-page entry must invoke confirmation workflow after the dialog is rendered.'
}finally{$watchdog.Stop(); $window.Close()}
'PASS: actual WPF queue starters/callbacks, selected inputs, confirmations, duplicates, protected write close, read close, history filters and explicit export handlers.'
& (Join-Path $root 'PrinterManagement\Tests\Invoke-PrinterQueueBackgroundTests.ps1')
"PASS: $script:assertions offline printer completion assertions in PowerShell $($PSVersionTable.PSVersion)."
