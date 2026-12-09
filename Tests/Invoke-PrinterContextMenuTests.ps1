#requires -Version 5.1
[CmdletBinding()]
param()

# Actual WPF menu/selection events; action handlers are fixtures and touch no endpoint.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName System.Windows.Forms
$root = Split-Path -Parent $PSScriptRoot
$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'PrinterManagement\PrinterManagement_Remote_GUI.ps1'), [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors.Message -join '; ') }
$script:assertions = 0
function Assert-Test {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
    $script:assertions++
}
function Get-TestFunction {
    param([string]$Name)
    $nodes = @($ast.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -eq $Name })
    if ($nodes.Count -ne 1) { throw "Missing production function: $Name" }
    return $nodes[0].Extent.Text
}
function Get-TestStatement {
    param([string]$Prefix)
    $nodes = @($ast.EndBlock.Statements | Where-Object { $_.Extent.Text.StartsWith($Prefix) })
    if ($nodes.Count -ne 1) { throw "Missing production statement: $Prefix" }
    return $nodes[0].Extent.Text
}
function Find-TestVisual {
    param([Windows.DependencyObject]$Parent, [type]$Type)
    if ($Type.IsInstanceOfType($Parent)) { return $Parent }
    for ($i = 0; $i -lt [Windows.Media.VisualTreeHelper]::GetChildrenCount($Parent); $i++) {
        $found = Find-TestVisual -Parent ([Windows.Media.VisualTreeHelper]::GetChild($Parent, $i)) -Type $Type
        if ($found) { return $found }
    }
    return $null
}
function Invoke-TestRightClick {
    param([Windows.UIElement]$Source)
    $event = [Windows.Input.MouseButtonEventArgs]::new([Windows.Input.Mouse]::PrimaryDevice, [Environment]::TickCount, [Windows.Input.MouseButton]::Right)
    $event.RoutedEvent = [Windows.UIElement]::PreviewMouseRightButtonDownEvent
    # WPF re-raises this direct event at the grid while preserving the clicked source.
    $event.Source = $Source
    $InventoryGrid.RaiseEvent($event)
    return $event
}
function Invoke-TestMenuOpening {
    # Access the actual subscribed ContextMenuOpening delegate with a keyboard source.
    $statement = Get-TestStatement 'if ($InventoryGrid)'
    $statementAst = [Management.Automation.Language.Parser]::ParseInput($statement, [ref]$tokens, [ref]$errors)
    $node = $statementAst.Find({ param($n) $n -is [Management.Automation.Language.InvokeMemberExpressionAst] -and $n.Member.Value -eq 'Add_ContextMenuOpening' }, $true)
    if (-not $node) { throw 'Missing actual ContextMenuOpening handler.' }
    $body = $node.Arguments[0].ScriptBlock.Extent.Text
    $event = [pscustomobject]@{ Handled = $false }
    & ([scriptblock]::Create("param(`$_) & $body")) $event
    return $event
}

. ([scriptblock]::Create((Get-TestStatement '[xml]$xaml =')))
$reader = New-Object Xml.XmlNodeReader $xaml
$window = [Windows.Markup.XamlReader]::Load($reader)
foreach ($node in $xaml.SelectNodes('//*[@Name]')) { Set-Variable -Name $node.Name -Value $window.FindName($node.Name) }
$script:PrinterReadState = @{ Operation = $null }; $script:PrinterWriteState = @{ Operation = $null }
$script:PrinterWritePending = $false; $script:PrinterWindowClosed = $false
$global:IsBusy = $false; $global:RemoteWriteActionsAvailable = $true
$global:CurrentDevice = [pscustomobject]@{ Name = 'target.example.invalid'; IsLocal = $false }
$rows = [Collections.ObjectModel.ObservableCollection[object]]::new()
$rows.Add([pscustomobject]@{ PrinterName = 'First printer'; PortName = '192.0.2.1'; PortIPAddress = '192.0.2.1' })
$rows.Add([pscustomobject]@{ PrinterName = 'Clicked printer'; PortName = '192.0.2.2'; PortIPAddress = '192.0.2.2' })
$rows.Add([pscustomobject]@{ PrinterName = 'USB printer'; PortName = 'USB001'; PortIPAddress = '' })
$InventoryGrid.ItemsSource = $rows
$InventoryGrid.Width = 850; $InventoryGrid.Height = 160
$InventoryGrid.Measure([Windows.Size]::new(900, 200))
$InventoryGrid.Arrange([Windows.Rect]::new(0, 0, 900, 200))
$InventoryGrid.UpdateLayout()
$probe = @{ Calls = @(); DetailsUpdates = 0 }
foreach ($name in @('Update-ActionButtons', 'Select-PrinterContextRow', 'Get-ObjectValue', 'Test-IPv4Address', 'Test-PrinterRowIsTcpIp')) { . ([scriptblock]::Create((Get-TestFunction $name))) }
function Update-SelectedPrinterDetails { $probe.DetailsUpdates++ }
function Start-SelectedPrinterDiagnostic { $probe.Calls += 'Test:' + $InventoryGrid.SelectedItem.PrinterName }
function Start-UpdateIpPort { $probe.Calls += 'Update:' + $InventoryGrid.SelectedItem.PrinterName }
function Start-RemoveSelectedPrinter { $probe.Calls += 'Remove:' + $InventoryGrid.SelectedItem.PrinterName }
function Show-SelectedPrinterDetails { $probe.Calls += 'Details:' + $InventoryGrid.SelectedItem.PrinterName }
function Open-PrinterQueue { param([switch]$TestPage) $probe.Calls += $(if($TestPage){'Page:'}else{'Queue:'}) + $InventoryGrid.SelectedItem.PrinterName }
function Open-PrinterUserPrinting { $probe.Calls += 'User:' + $InventoryGrid.SelectedItem.PrinterName }
. ([scriptblock]::Create((Get-TestStatement 'if ($InventoryGrid)')))
$rowA = $InventoryGrid.ItemContainerGenerator.ContainerFromIndex(0)
$rowB = $InventoryGrid.ItemContainerGenerator.ContainerFromIndex(1)
$rowUsb = $InventoryGrid.ItemContainerGenerator.ContainerFromIndex(2)
Assert-Test ($rowA -is [Windows.Controls.DataGridRow] -and $rowB -is [Windows.Controls.DataGridRow] -and $rowUsb -is [Windows.Controls.DataGridRow]) 'Fixture must generate actual DataGridRow containers.'
try {
    Assert-Test ($inventoryMenu.Items.Count -eq 8) 'Context menu must contain Queue/Page/User preferences/Test/Update/Remove, separator and Details.'
    Assert-Test ($script:MenuTestPrinter.Header -eq 'Test Printer' -and $script:MenuTestPrinter.ToolTip -like '*target computer*without sending print data*') 'Read-only test menu must explain its probe origin and behavior.'
    $InventoryGrid.SelectedItem = $rows[0]
    $InventoryGrid.SelectedItems.Add($rows[2]) | Out-Null
    $child = Find-TestVisual -Parent $rowB -Type ([Windows.Controls.TextBlock])
    Assert-Test ([bool]$child) 'Fixture must include actual cell content under the clicked row.'
    $event = Invoke-TestRightClick -Source $child
    Assert-Test (-not $event.Handled -and [object]::ReferenceEquals($InventoryGrid.SelectedItem, $rows[1])) ("Actual right-click event must select the clicked printer rather than retain a previous selection. Handled={0}; Selected={1}; Source={2}; OwnerMatches={3}" -f $event.Handled, $InventoryGrid.SelectedItem.PrinterName, $event.OriginalSource.GetType().Name, [object]::ReferenceEquals([Windows.Controls.ItemsControl]::ItemsControlFromItemContainer($rowB), $InventoryGrid))
    Assert-Test ($InventoryGrid.SelectedItems.Count -eq 1 -and [object]::ReferenceEquals($InventoryGrid.CurrentItem, $rows[1])) 'Right-click must establish exactly one current action target.'
    Assert-Test ($probe.DetailsUpdates -gt 0) 'Right-click selection must update the existing selected-printer display.'
    Assert-Test ($script:MenuTestPrinter.IsEnabled -and $script:MenuUpdate.IsEnabled -and $script:MenuRemove.IsEnabled -and $script:MenuDetails.IsEnabled) 'Available row actions must reflect the clicked printer and current write privilege.'
    foreach ($menu in @($script:MenuQueue,$script:MenuTestPage,$script:MenuUserPrinting,$script:MenuTestPrinter, $script:MenuUpdate, $script:MenuRemove, $script:MenuDetails)) {
        $menu.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.MenuItem]::ClickEvent))
    }
    Assert-Test (($probe.Calls -join '|') -eq 'Queue:Clicked printer|Page:Clicked printer|User:Clicked printer|Test:Clicked printer|Update:Clicked printer|Remove:Clicked printer|Details:Clicked printer') 'All actual menu bindings must reuse their handlers against the clicked row.'
    $inline = [Windows.Documents.Run]::new('Inline fixture')
    $child.Inlines.Add($inline)
    $InventoryGrid.SelectedItem = $rows[0]
    Assert-Test ((Select-PrinterContextRow -Source $inline) -and [object]::ReferenceEquals($InventoryGrid.SelectedItem, $rows[1])) 'A content-element source inside a real row must select that owning printer.'

    $global:RemoteWriteActionsAvailable = $false
    Update-ActionButtons
    Assert-Test ($script:MenuTestPage.IsEnabled -and $script:MenuUserPrinting.IsEnabled) 'User preference/test-page navigation must not depend on the administrative printer-write channel.'
    Assert-Test ($script:MenuTestPrinter.IsEnabled -and $script:MenuDetails.IsEnabled -and -not $script:MenuUpdate.IsEnabled -and -not $script:MenuRemove.IsEnabled) 'Read-only Test/Details must not require confirmed write privilege.'
    $event = Invoke-TestRightClick -Source $rowUsb
    Assert-Test (-not $event.Handled -and [object]::ReferenceEquals($InventoryGrid.SelectedItem, $rows[2])) 'USB row right-click must select that row.'
    Assert-Test (-not $script:MenuTestPrinter.IsEnabled -and -not $script:MenuUpdate.IsEnabled -and $script:MenuDetails.IsEnabled) 'TCP actions must remain disabled for USB rows.'
    $global:RemoteWriteActionsAvailable = $true; Update-ActionButtons
    Assert-Test ($script:MenuRemove.IsEnabled) 'USB removal must retain its existing independent write guard.'

    $event = Invoke-TestRightClick -Source $InventoryGrid
    Assert-Test ($event.Handled -and $null -eq $InventoryGrid.SelectedItem -and $InventoryGrid.SelectedItems.Count -eq 0) 'Empty grid right-click must suppress the menu and clear an old printer selection.'
    Assert-Test (-not $script:MenuTestPrinter.IsEnabled -and -not $script:MenuUpdate.IsEnabled -and -not $script:MenuRemove.IsEnabled -and -not $script:MenuDetails.IsEnabled) 'No row-specific action may remain enabled after an empty-grid click.'
    $header = Find-TestVisual -Parent $InventoryGrid -Type ([Windows.Controls.Primitives.DataGridColumnHeader])
    Assert-Test ([bool]$header) 'Fixture must include a real column header.'
    $InventoryGrid.SelectedItem = $rows[0]
    $event = Invoke-TestRightClick -Source $header
    Assert-Test ($event.Handled -and -not $InventoryGrid.SelectedItem) 'Column header right-click must not target a previously selected printer.'

    $InventoryGrid.SelectedItem = $rows[0]
    $keyboard = Invoke-TestMenuOpening
    Assert-Test (-not $keyboard.Handled -and [object]::ReferenceEquals($InventoryGrid.SelectedItem, $rows[0])) 'Keyboard menu opening must preserve the selected printer.'
    $InventoryGrid.UnselectAll()
    $keyboard = Invoke-TestMenuOpening
    Assert-Test $keyboard.Handled 'Keyboard context access without a selected printer must be suppressed.'

    foreach ($state in @('Busy', 'PendingWrite', 'ReadOperation', 'WriteOperation', 'Closed')) {
        $InventoryGrid.SelectedItem = $rows[0]
        $global:IsBusy = ($state -eq 'Busy')
        $script:PrinterWritePending = ($state -eq 'PendingWrite')
        $script:PrinterWindowClosed = ($state -eq 'Closed')
        $script:PrinterReadState.Operation = if ($state -eq 'ReadOperation') { [pscustomobject]@{ Fixture = $true } } else { $null }
        $script:PrinterWriteState.Operation = if ($state -eq 'WriteOperation') { [pscustomobject]@{ Fixture = $true } } else { $null }
        $event = Invoke-TestRightClick -Source $rowB
        Assert-Test ($event.Handled -and [object]::ReferenceEquals($InventoryGrid.SelectedItem, $rows[0])) "Right-click must not change the operation target while $state."
        $keyboard = Invoke-TestMenuOpening
        Assert-Test $keyboard.Handled "Keyboard menu must not open while $state."
    }
    $global:IsBusy = $false; $script:PrinterWritePending = $false; $script:PrinterWindowClosed = $false
    $script:PrinterReadState.Operation = $null; $script:PrinterWriteState.Operation = $null
    # Content elements can be the routed source even though they are not visuals.
    $content = [Windows.Controls.TextBlock]::new()
    $run = [Windows.Documents.Run]::new('Fixture content')
    $content.Inlines.Add($run)
    $foreignRow = [Windows.Controls.DataGridRow]::new(); $foreignRow.Item = $rows[1]
    $InventoryGrid.SelectedItem = $rows[0]
    Assert-Test (-not (Select-PrinterContextRow -Source $run) -and -not $InventoryGrid.SelectedItem) 'Detached content/foreign containers must not select an inventory target.'
    $InventoryGrid.SelectedItem = $rows[0]
    Assert-Test (-not (Select-PrinterContextRow -Source $foreignRow) -and -not $InventoryGrid.SelectedItem) 'A row belonging to a different grid must not become the inventory action target.'
    $InventoryGrid.SelectedItem = $rows[0]
    Assert-Test (-not (Select-PrinterContextRow -Source $null) -and -not $InventoryGrid.SelectedItem) 'Missing event source must not retain a previous action target.'
    'PASS: actual WPF right-click selection, action bindings, privilege/TCP guards, empty/header space, keyboard access and busy target protection.'
    "PASS: $script:assertions offline printer context-menu assertions in PowerShell $($PSVersionTable.PSVersion)."
}
finally {
    $global:IsBusy = $false; $script:PrinterWritePending = $false
    $script:PrinterReadState.Operation = $null; $script:PrinterWriteState.Operation = $null
    $window.Close()
}
