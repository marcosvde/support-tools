#requires -Version 5.1
[CmdletBinding()]
param()
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName System.Windows.Forms
$root=Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module (Join-Path $root 'Core\SupportTools.Background.psm1') -Force
$tokens=$null; $errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'PrinterManagement\PrinterManagement_Remote_GUI.ps1'),[ref]$tokens,[ref]$errors)
$queueSourceAst=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'PrinterManagement\SupportTools.PrinterQueue.psm1'),[ref]$tokens,[ref]$errors)
$fingerprintSource=$queueSourceAst.Find({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-QueueJobFingerprint'},$true).Extent.Text
$script:assertions=0
function Assert-Test {param([bool]$Condition,[string]$Message) if(-not $Condition){throw $Message}; $script:assertions++}
function Get-TestFunction {param($Name) ($ast.EndBlock.Statements|Where-Object{$_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -eq $Name}).Extent.Text}
function Wait-TestDispatcher {
 param([scriptblock]$Until)
 $frame=[Windows.Threading.DispatcherFrame]::new(); $watch=[Diagnostics.Stopwatch]::StartNew(); $timer=[Windows.Threading.DispatcherTimer]::new(); $timer.Interval=[timespan]::FromMilliseconds(15)
 $tick=[EventHandler]{if((& $Until) -or $watch.ElapsedMilliseconds -gt 8000){$frame.Continue=$false}}.GetNewClosure(); $timer.Add_Tick($tick); $timer.Start()
 try{[Windows.Threading.Dispatcher]::PushFrame($frame)}finally{$timer.Stop(); $timer.Remove_Tick($tick)}
 if(-not (& $Until)){throw "Background fixture timed out: $Action/$Mode. Stage=$($shared.Stage); Gate=$($shared.Gate); Started=$($shared.Started); Requests=$($probe.Requests.Count); Busy=$($view.Busy); Read=$([bool]$script:PrinterReadState.Operation); Write=$([bool]$script:PrinterWriteState.Operation); ReadDone=$($script:PrinterReadState.Operation.Lease.IsCompleted); ReadReleased=$($script:PrinterReadState.Operation.Lease.IsReleased); Summary=$($view.Summary.Text); ReadTimer=$($script:PrinterReadState.Operation.Timer.IsEnabled); Messages=$($probe.Messages -join ' | ')"}
}
$fixtureRoot=Join-Path $root ('tmp\printer-completion-background\'+[guid]::NewGuid().ToString('N')); $null=New-Item -ItemType Directory -Path $fixtureRoot -Force
$queueFixture=Join-Path $fixtureRoot 'Queue.psm1'; $inventoryFixture=Join-Path $fixtureRoot 'Inventory.psm1'
@'
function New-PrinterPSSession { param($Device,$Credential) throw 'Unexpected real session.' }
Export-ModuleMember -Function New-PrinterPSSession
'@|Set-Content -LiteralPath $inventoryFixture -Encoding UTF8
$mocks=@'

function Import-Module {param($Name,$ErrorAction)}
function New-PrinterPSSession {param($Device,$Credential) $global:PrinterQueueTestState.Sessions++; $global:PrinterQueueTestState.Credential=$Credential.UserName; [pscustomobject]@{Fixture=$true}}
function Remove-PSSession {param($Session,$ErrorAction) $global:PrinterQueueTestState.Removed++}
function Invoke-Command {param($Session,$ScriptBlock,$ArgumentList,$ErrorAction) & $ScriptBlock @ArgumentList}
function Get-Printer {
 param($Name,$ErrorAction)
 $fixture=$global:PrinterQueueTestState; $fixture.Stage='Printer'
 if(-not $fixture.Started){$fixture.Started=$true; $fixture.Thread=[Threading.Thread]::CurrentThread.ManagedThreadId; try{while(-not $fixture.Gate){Start-Sleep -Milliseconds 10}}finally{$fixture.Finally++}}
 if($fixture.Mode -eq 'Failure'){throw 'Synthetic endpoint failure.'}
 [pscustomobject]@{Name='Fixture printer'; PortName='fixture-port'; DriverName='Fixture driver'}
}
function Get-PrinterPort {param($Name,$ErrorAction) [pscustomobject]@{Name='fixture-port'; PrinterHostAddress='192.0.2.1'}}
function Get-Service {param($Name,$ErrorAction) [pscustomobject]@{Status='Running'}}
function Get-PrintJob {param($PrinterName,$ErrorAction) $global:PrinterQueueTestState.Stage='Jobs'; $global:PrinterQueueTestState.Jobs}
function Remove-PrintJob {param($PrinterName,$ID,$ErrorAction) $global:PrinterQueueTestState.Cancels++; $global:PrinterQueueTestState.Jobs=@()}
function Get-CimInstance {param($ClassName,$ErrorAction) [pscustomobject]@{Name='Fixture printer'; PortName='fixture-port'; DriverName='Fixture driver'}}
function Invoke-CimMethod {param($InputObject,$MethodName,$ErrorAction) $global:PrinterQueueTestState.Pages++; [pscustomobject]@{ReturnValue=0}}
function Test-PrinterQueueAdministrator {$true}
'@
([IO.File]::ReadAllText((Join-Path $root 'PrinterManagement\SupportTools.PrinterQueue.psm1'))+$mocks)|Set-Content -LiteralPath $queueFixture -Encoding UTF8

function Test-BackgroundQueue {
 param([string]$Action,[string]$Mode)
 $xmlNode=$ast.EndBlock.Statements|Where-Object{$_.Extent.Text.StartsWith('[xml]$xaml =')}
 . ([scriptblock]::Create($xmlNode.Extent.Text))
 $reader=New-Object Xml.XmlNodeReader $xaml; $window=[Windows.Markup.XamlReader]::Load($reader)
 foreach($node in $xaml.SelectNodes('//*[@Name]')){Set-Variable -Name $node.Name -Value $window.FindName($node.Name)}
 foreach($name in @('Set-Busy','Update-ActionButtons','Get-ObjectValue','Test-IPv4Address','Test-PrinterRowIsTcpIp','Test-PrinterInventoryTarget','Set-DataGridItemsSource','ConvertTo-ObjectCollection')){. ([scriptblock]::Create((Get-TestFunction $name)))}
 . (Join-Path $root 'PrinterManagement\PrinterManagement.Features.ps1')
 $script:PrinterHistoryEnabled=$false
 $script:PrinterReadState=@{Operation=$null}; $script:PrinterWriteState=@{Operation=$null}; $script:PrinterWritePending=$false; $script:PrinterWindowClosed=$false
 $global:IsBusy=$false; $global:RemoteWriteActionsAvailable=$true; $global:LastInventoryMethod='WinRM fixture'
 $global:CurrentDevice=[pscustomobject]@{Name='target.example.invalid'; IsLocal=$false}
 $row=[pscustomobject]@{PrinterName='Fixture printer'; PortName='fixture-port'; PortIPAddress='192.0.2.1'; DriverName='Fixture driver'}
 $InventoryGrid.ItemsSource=[Collections.ObjectModel.ObservableCollection[object]]::new(); $InventoryGrid.ItemsSource.Add($row); $InventoryGrid.SelectedItem=$row
 $shared=[hashtable]::Synchronized(@{Started=$false; Gate=$true; Thread=0; Finally=0; Sessions=0; Removed=0; Cancels=0; Pages=0; Credential=''; Mode='Seed'; Jobs=@([pscustomobject]@{ID=7; SubmittedTime=[datetime]'2026-01-01'; Size=1; TotalPages=1; PagesPrinted=0; JobStatus='Queued'; DocumentName='Fixture'; UserName='Fixture'})})
 . ([scriptblock]::Create($fingerprintSource))
 $seed=[pscustomobject]@{Result=[pscustomobject]@{Jobs=@([pscustomobject]@{ID=7; Fingerprint=Get-QueueJobFingerprint $shared.Jobs[0]; Status='Queued'})}}
 $shared.Started=$false; $shared.Gate=$false; $shared.Finally=0; $shared.Mode=$Mode; $shared.Thread=0
 $queueWindow=[Windows.Markup.XamlReader]::Parse((Get-PrinterQueueXaml))
 $view=@{Window=$queueWindow; Closed=$false; Busy=$false}
 foreach($pair in @{Grid='QueueGrid'; Summary='QueueSummary'; Footer='QueueFooter'; Progress='QueueProgress'; Refresh='QueueRefresh'; Cancel='QueueCancel'; TestPage='QueueTestPage'; Close='QueueClose'}.GetEnumerator()){$view[$pair.Key]=$queueWindow.FindName($pair.Value)}
 $view.Context=@{Target=$global:CurrentDevice; Device=[pscustomobject]@{Name='target.example.invalid'; IsLocal=$false}; OriginalRow=$row; Row=$row.PSObject.Copy()}
 $script:PrinterQueueView=$view
 Set-DataGridItemsSource -Grid $view.Grid -Items @($seed.Result.Jobs); $view.Grid.SelectedItem=$view.Grid.Items[0]
 $queueWindow.Add_Closing({Close-PrinterQueueView $_})
 $uiThread=[Threading.Thread]::CurrentThread.ManagedThreadId
 $probe=@{Messages=@(); Requests=@(); Ticks=0; Credentials=0}
 function Set-FooterStatus {param($Text) $FooterStatusText.Text=$Text}
 function Write-Log {param($Message,$Level) Assert-Test ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $uiThread) 'Queue logs must stay on the dispatcher.'}
 function Show-PrinterDiagnosticMessage {
  param($Message,$Title,$Buttons='OK',$Icon='Information')
  Assert-Test ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $uiThread) 'Queue dialogs must stay on the dispatcher.'; $probe.Messages+=$Message
  if($Buttons -eq 'YesNo'){if($Mode -eq 'Declined'){return [Windows.MessageBoxResult]::No}; return [Windows.MessageBoxResult]::Yes}
  Assert-Test ($view.Progress.Visibility -eq [Windows.Visibility]::Collapsed) 'Queue progress must collapse before result/error dialogs.'
  if($Action -ne 'ReadQueue' -and $shared.Started){Assert-Test $script:PrinterWritePending 'Queue writes must retain ownership during their result dialog.'}
  return [Windows.MessageBoxResult]::OK
 }
 function Get-CurrentDeviceCredential {
  Assert-Test ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $uiThread) 'Queue credentials must be acquired on the dispatcher.'; $probe.Credentials++
  if($Mode -eq 'CredentialCancelled'){throw [OperationCanceledException]::new('Synthetic credential cancellation.')}
  if($Mode -eq 'StaleCredential'){$global:CurrentDevice.Name='changed.example.invalid'}
  [pscredential]::new('example.invalid\fixture',[Security.SecureString]::new())
 }
 function Test-RunningAsAdministrator {$true}
 $workerText=${function:Invoke-PrinterQueueWorker}.ToString()
 $view.TestState=$shared; $view.TestProbe=$probe; $view.TestQueuePath=$queueFixture; $view.TestInventoryPath=$inventoryFixture; $view.TestMode=$Mode; $view.TestWorker=$workerText
 $ToolRoot=$root
 function Start-SupportToolsBackgroundRead {
  param($Dispatcher,$State,$Worker,$Arguments,$Context,$OnSuccess,$OnError,$OnFinished)
  $testView=$Context.View
  $Arguments[0].InventoryModule=$testView.TestInventoryPath; $Arguments[0].QueueModule=if($testView.TestMode -eq 'ModuleFailure'){$testView.TestQueuePath+'.missing'}else{$testView.TestQueuePath}; $Arguments[0].Fixture=$testView.TestState
  $testView.TestProbe.Requests+=,$Arguments[0]
  $fixtureWorker=[scriptblock]::Create("param(`$Request,`$Progress)`n`$global:PrinterQueueTestState=`$Request.Fixture`n`$Request.Fixture.Stage='WorkerInit'`n& {$($testView.TestWorker)} `$Request `$Progress")
  SupportTools.Background\Start-SupportToolsBackgroundRead -Dispatcher $Dispatcher -State $State -Worker $fixtureWorker -Arguments $Arguments -Context $Context -OnSuccess $OnSuccess -OnError $OnError -OnFinished $OnFinished
 }
 $timer=[Windows.Threading.DispatcherTimer]::new(); $timer.Interval=[timespan]::FromMilliseconds(20); $tick=[EventHandler]{$probe.Ticks++}.GetNewClosure(); $timer.Add_Tick($tick); $timer.Start()
 try{
  Start-PrinterQueueOperation $Action
  if($Mode -in @('Declined','CredentialCancelled','StaleCredential')){
   Assert-Test ($probe.Requests.Count -eq 0 -and -not $global:IsBusy -and -not $script:PrinterWritePending) 'Declined/cancelled/stale preparation must submit no worker and release ownership.'; return
  }
  if($Mode -eq 'ModuleFailure'){
   Wait-TestDispatcher {-not $script:PrinterReadState.Operation -and -not $script:PrinterWriteState.Operation}
   Assert-Test ($null -eq $probe.Requests[0].Credential -and -not $view.Busy -and -not $script:PrinterWritePending) 'Worker startup failure must release credentials and UI ownership.'; return
  }
  Wait-TestDispatcher {$shared.Started -and $probe.Ticks -ge 4}
  $operation=if($Action -eq 'ReadQueue'){$script:PrinterReadState.Operation}else{$script:PrinterWriteState.Operation}
  Assert-Test ($shared.Thread -ne $uiThread -and $view.Busy -and $view.Progress.Visibility -eq [Windows.Visibility]::Visible) 'Actual queue worker must run outside a responsive dispatcher with visible progress.'
  $requestCount=$probe.Requests.Count; Start-PrinterQueueOperation $Action
  Assert-Test ($probe.Requests.Count -eq $requestCount) 'Duplicate queue requests must not start a second worker.'
  if($Action -ne 'ReadQueue'){$queueWindow.Close(); Assert-Test (-not $view.Closed -and $script:PrinterWritePending) 'Normal closure must not cancel a submitted queue mutation.'}
  if($Mode -eq 'ReadClose'){
   $messages=$probe.Messages.Count; $queueWindow.Close(); Assert-Test ($view.Closed -and -not $script:PrinterReadState.Operation) 'Queue read closure must detach immediately.'
   Wait-TestDispatcher {$operation.Lease.IsReleased -and $shared.Removed -eq $shared.Sessions}
   Assert-Test ($null -eq $probe.Requests[0].Credential -and $probe.Messages.Count -eq $messages) 'Read cancellation must clean sessions/credentials without late result dialogs.'; return
  }
  if($Mode -eq 'StaleResult'){$global:CurrentDevice=[pscustomobject]@{Name='other.example.invalid'; IsLocal=$false}}
  $shared.Gate=$true
  $testReadState=$script:PrinterReadState; $testWriteState=$script:PrinterWriteState; $testProbe=$probe; $needRefresh=($Action -ne 'ReadQueue' -and $Mode -eq 'Success')
  $untilComplete={(-not $testReadState.Operation -and -not $testWriteState.Operation) -and (-not $needRefresh -or $testProbe.Requests.Count -eq 2)}.GetNewClosure()
  Wait-TestDispatcher $untilComplete
  Assert-Test ($operation.Lease.IsReleased -and $shared.Sessions -eq $shared.Removed) 'Queue completion must release every worker/session.'
  Assert-Test (@($probe.Requests|Where-Object{$null -ne $_.Credential}).Count -eq 0) 'All worker-owned credential references must be released.'
  Assert-Test (-not $view.Busy -and -not $global:IsBusy -and -not $script:PrinterWritePending) 'Queue completion must restore main-window and modal ownership.'
  if($Mode -eq 'Failure'){Assert-Test ($probe.Messages[-1] -like '*Synthetic endpoint failure*') 'Actual endpoint failure must reach the UI.'}
  elseif($Mode -eq 'StaleResult'){Assert-Test ($probe.Messages.Count -eq $(if($Action -eq 'ReadQueue'){0}else{1})) 'Stale results must not show success for a different target.'}
  elseif($Action -eq 'CancelJobs'){Assert-Test ($shared.Cancels -eq 1 -and $probe.Requests.Count -eq 2) 'Confirmed cancellation must run once and refresh the queue after releasing write ownership.'}
  elseif($Action -eq 'TestPage'){Assert-Test ($shared.Pages -eq 1 -and $probe.Requests.Count -eq 2) 'Accepted test page must run once and refresh the queue.'}
  else{Assert-Test ($view.Grid.Items.Count -eq 1 -and $view.Summary.Text -like '*Spooler: Running*') 'Actual queue read must populate the DataGrid.'}
 }finally{
  $shared.Gate=$true
  if($script:PrinterReadState.Operation -or $script:PrinterWriteState.Operation){Wait-TestDispatcher {-not $script:PrinterReadState.Operation -and -not $script:PrinterWriteState.Operation}}
  $timer.Stop(); $timer.Remove_Tick($tick); $script:PrinterWritePending=$false; $queueWindow.Close(); $script:PrinterQueueView=$null; $window.Close()
 }
}
foreach($action in @('ReadQueue','CancelJobs','TestPage')){foreach($mode in @('Success','Failure','ModuleFailure','StaleCredential','CredentialCancelled','StaleResult')){Test-BackgroundQueue $action $mode}}
Test-BackgroundQueue ReadQueue ReadClose
Test-BackgroundQueue CancelJobs Declined
Test-BackgroundQueue TestPage Declined
'PASS: actual queue runspaces, responsive dispatcher, UI credentials, startup/failure/stale guards, duplicate protection, asynchronous read cancellation and protected writes with refresh.'
"PASS: $script:assertions offline queue background assertions in PowerShell $($PSVersionTable.PSVersion)."
