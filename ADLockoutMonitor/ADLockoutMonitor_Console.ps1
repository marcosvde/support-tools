[CmdletBinding()]
param(
    [string]$RuntimeRoot = (Join-Path $env:LOCALAPPDATA 'EssilorLuxotticaSupportTools\ADLockoutMonitor'),
    [switch]$RunScopeSelectorInteractionTest,
    [switch]$RunRuleEditorApplyInteractionTest,
    [switch]$RunRuleCrudInteractionTest,
    [switch]$RunUnlockDialogInteractionTest
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'Core\SupportTools.AdSession.psm1') -ErrorAction Stop
Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'Core\SupportTools.Version.psm1') -ErrorAction Stop
Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'Core\SupportTools.Session.psm1') -ErrorAction Stop
Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'Core\SupportTools.JumpServer.psm1') -ErrorAction Stop
Add-Type -AssemblyName PresentationFramework
$moduleRoot = Join-Path $PSScriptRoot 'Modules'
Import-Module (Join-Path $moduleRoot 'ADLockoutMonitor.Core.psm1') -Force
Import-Module (Join-Path $moduleRoot 'ADLockoutMonitor.Persistence.psm1') -Force
Import-Module (Join-Path $moduleRoot 'ADLockoutMonitor.Console.psm1') -Force
Import-Module (Join-Path $moduleRoot 'ADLockoutMonitor.Ad.psm1') -Force
Import-Module (Join-Path $moduleRoot 'ADLockoutMonitor.Wpf.psm1') -Force
Enable-ADLockoutInteractiveDirectoryAuthentication

function Set-Visibility {
    param([Parameter(Mandatory)]$Control, [Parameter(Mandatory)][bool]$Visible)
    $Control.Visibility = if ($Visible) { [Windows.Visibility]::Visible } else { [Windows.Visibility]::Collapsed }
}

$script:ScopeResolveCache = @{}
function Get-ScopeCacheForRule {
    param([Parameter(Mandatory)]$Rule, [string]$Pdc)
    $cachedById = @{}
    if ($null -ne $Rule.PSObject.Properties['ScopeCache']) {
        foreach ($cached in @($Rule.ScopeCache)) { if ($cached.ScopeId) { $cachedById[$cached.ScopeId.ToString().ToLowerInvariant()] = $cached } }
    }
    $scopes = @()
    foreach ($scopeId in @($Rule.ScopeIds)) {
        $key = $scopeId.ToString().ToLowerInvariant()
        $resolved = $null
        if (-not [string]::IsNullOrWhiteSpace($Pdc)) {
            # One lookup per scope every few minutes, instead of one per rule selection.
            $cacheKey = "$Pdc|$key"
            $hit = if ($script:ScopeResolveCache.ContainsKey($cacheKey)) { $script:ScopeResolveCache[$cacheKey] } else { $null }
            if ($hit -and ([datetime]::UtcNow - $hit.AtUtc).TotalMinutes -lt 5) { $resolved = $hit.Resolved }
            else {
                $resolved = Resolve-ADLockoutScope -ScopeId $scopeId -Pdc $Pdc
                if ($resolved -and $resolved.Resolved) { $script:ScopeResolveCache[$cacheKey] = [pscustomobject]@{ Resolved = $resolved; AtUtc = [datetime]::UtcNow } }
            }
        }
        if ($resolved -and $resolved.Resolved) {
            $scopes += [pscustomobject]@{ ScopeId=$resolved.ScopeId; Name=$resolved.DisplayName; DistinguishedName=$resolved.DistinguishedName; DisplayPath=(Get-ADLockoutScopeDisplayPath $resolved.DistinguishedName); Tier=(Get-ADLockoutTier $resolved.DistinguishedName) }
        }
        else {
            $cached = if ($cachedById.ContainsKey($key)) { $cachedById[$key] } else { $null }
            $lastKnownPath = if ($cached -and $cached.DisplayPath) { $cached.DisplayPath } elseif ($cached -and $cached.DistinguishedName) { Get-ADLockoutScopeDisplayPath $cached.DistinguishedName } else { $key }
            $reason = if ($resolved) { $resolved.Error } else { 'The PDC is unavailable; cached scope information is shown and preserved.' }
            $cachedDistinguishedName = if ($cached) { $cached.DistinguishedName } else { $null }
            $scopes += [pscustomobject]@{ ScopeId=$key; Name='Unresolved scope'; DistinguishedName=$null; DisplayPath=('Unresolved scope - last known: ' + $lastKnownPath); Tier='Unknown'; Error=$reason; CachedDistinguishedName=$cachedDistinguishedName }
        }
    }
    return $scopes
}

function Get-CoverageText {
    param($Scopes)
    $paths = @($Scopes | ForEach-Object { $_.DisplayPath })
    if ($paths.Count -eq 0) { return 'No scopes configured' }
    return ($paths -join '; ')
}


function Get-NormalizedEditorScopes {
    param([Parameter(Mandatory)]$Scopes)
    $resolved = @($Scopes | Where-Object { $_.DistinguishedName })
    $unresolved = @($Scopes | Where-Object { -not $_.DistinguishedName })
    $canonicalResolved = if ($resolved.Count -gt 0) { @(Get-CanonicalMonitoringScopes -Scopes $resolved) } else { @() }
    $unresolvedById = @{}
    foreach ($scope in $unresolved) { if (-not $unresolvedById.ContainsKey($scope.ScopeId)) { $unresolvedById[$scope.ScopeId] = $scope } }
    return @($canonicalResolved) + @($unresolvedById.Values)
}

function Update-ADLockoutRuleEditorScopesFromDialog {
    param([Parameter(Mandatory)][AllowNull()][AllowEmptyCollection()]$ExistingScopes, $DialogResult)
    $existing = if ($null -eq $ExistingScopes) { @() } else { @($ExistingScopes) }
    if ($null -eq $DialogResult) { return $existing }
    $unresolved = @($existing | Where-Object { -not $_.DistinguishedName })
    return @(Get-NormalizedEditorScopes -Scopes (@($DialogResult) + $unresolved))
}

# Directory target: the domain controller registered in the environment selector and the sign-in
# already made there. Order: environment inherited from the dashboard, then the last used
# environment saved on this computer (its remembered password is reused), then the domain default.
$script:DirectoryHint = $null
function Initialize-ADLockoutDirectoryContext {
    $session = Get-SupportToolsSession
    if ($session) { $script:DirectoryHint = $session.Profile.DomainController; return $session.Credential }
    try {
        $stored = Get-SupportToolsJumpServerList
        $last = @($stored.Profiles | Where-Object { $_.Name -ieq $stored.LastUsed }) | Select-Object -First 1
        if ($last) {
            $script:DirectoryHint = $last.DomainController
            $secret = ConvertFrom-SupportToolsRememberedSecret -Secret $last.Secret
            if ($secret -and $last.UserName) {
                $credential = New-Object System.Management.Automation.PSCredential($last.UserName, $secret)
                Set-RiversideADReadCredential -Credential $credential
                return $credential
            }
        }
    } catch { }
    return $null
}
Enable-ADLockoutBackgroundTaskStatus
$script:DirectoryCredential = Initialize-ADLockoutDirectoryContext
# Prepare the module and the AD connection in the background while the window opens.
if ($script:DirectoryHint) { Start-SupportToolsAdWarmup -Server $script:DirectoryHint -Credential $script:DirectoryCredential }

# The PDC rarely changes: discover it once and reuse it for a few minutes instead of a
# network round trip on every rule selection, scope browser and unlock.
$script:PdcCache = $null
function Get-ADLockoutConsolePdc {
    param([switch]$Force)
    if (-not $Force -and $script:PdcCache -and ([datetime]::UtcNow - $script:PdcCache.AtUtc).TotalMinutes -lt 5) { return $script:PdcCache.Pdc }
    $pdc = Get-ADLockoutPdc -PreferredServer $script:DirectoryHint
    $script:PdcCache = [pscustomobject]@{ Pdc = $pdc; AtUtc = [datetime]::UtcNow }
    return $pdc
}

$script:ConsoleUiErrors = New-Object System.Collections.Generic.List[string]
$script:OperatorRowLocationCache = @{}
$script:RecentlyUnlockedOccurrenceIds = @{}
$script:LastUnlockNotifiedOccurrenceId = $null
$script:MainWindow = $null
$script:ScopeSelectorAutomationAction = $null

function Report-ADLockoutConsoleUiError {
    param([Parameter(Mandatory)][string]$Operation, [Parameter(Mandatory)]$ErrorRecord, $StatusControl)
    $technicalDetail = ('{0} UTC | {1} | {2}' -f [datetime]::UtcNow.ToString('o'), $Operation, $ErrorRecord.Exception.ToString())
    $script:ConsoleUiErrors.Add($technicalDetail)
    try { [System.Diagnostics.Trace]::TraceError($technicalDetail) } catch {}
    if ($StatusControl) { $StatusControl.Text = Get-ADLockoutOperatorUiErrorMessage -Operation $Operation }
}

function Refresh-ADLockoutScopeSelectorCoverage {
    param([Parameter(Mandatory)]$Context)
    $Context.SelectedScopesList.ItemsSource = @($Context.SelectionState.Items)
}

function New-ADLockoutScopeTreeHeader {
    # Folder icon (Segoe icon font, closed/open) + name + optional tier badge.
    param([string]$Text, [string]$Tier, [bool]$IsTierRoot)
    $color = switch ($Tier) { 'T2' { '#0067C0' } 'T3' { '#7A3FB0' } default { '#5A6673' } }
    $brush = [Windows.Media.BrushConverter]::new().ConvertFromString($color)
    $panel = New-Object Windows.Controls.StackPanel
    $panel.Orientation = 'Horizontal'
    $icon = New-Object Windows.Controls.TextBlock
    $icon.FontFamily = New-Object Windows.Media.FontFamily('Segoe Fluent Icons, Segoe MDL2 Assets')
    $icon.Text = [string][char]0xE8B7
    $icon.FontSize = 15
    $icon.Foreground = $brush
    $icon.Margin = '0,0,7,0'
    $icon.VerticalAlignment = 'Center'
    [void]$panel.Children.Add($icon)
    $label = New-Object Windows.Controls.TextBlock
    $label.Text = $Text
    $label.VerticalAlignment = 'Center'
    if ($IsTierRoot) { $label.FontWeight = 'SemiBold' }
    [void]$panel.Children.Add($label)
    if ($IsTierRoot -and $Tier) {
        $badge = New-Object Windows.Controls.Border
        $badge.Background = $brush
        $badge.CornerRadius = New-Object Windows.CornerRadius(8)
        $badge.Padding = '7,0,7,1'
        $badge.Margin = '8,0,0,0'
        $badgeText = New-Object Windows.Controls.TextBlock
        $badgeText.Text = $Tier
        $badgeText.Foreground = [Windows.Media.Brushes]::White
        $badgeText.FontSize = 11
        $badge.Child = $badgeText
        [void]$panel.Children.Add($badge)
    }
    return $panel
}

function Set-ADLockoutScopeTreeIcon {
    param($Item, [bool]$Open)
    try {
        $glyph = if ($Open) { 0xE838 } else { 0xE8B7 }
        $Item.Header.Children[0].Text = [string][char]$glyph
    } catch { }
}

function New-ADLockoutScopeSelectorTreeItem {
    param([Parameter(Mandatory)]$Scope, [Parameter(Mandatory)]$Context)
    $item = New-Object Windows.Controls.TreeViewItem
    $text = if ($Scope.IsTierRoot) { $Scope.DisplayPath } else { $Scope.Name }
    $item.Header = New-ADLockoutScopeTreeHeader -Text $text -Tier $Scope.Tier -IsTierRoot ([bool]$Scope.IsTierRoot)
    $item.Tag = $Scope
    $item.ToolTip = $Scope.DisplayPath + "`n" + $Scope.DistinguishedName
    # Placeholder child so the expander arrow shows; the real children load on first expand.
    $placeholder = New-Object Windows.Controls.TreeViewItem
    $placeholder.Header = 'Loading...'
    $placeholder.IsEnabled = $false
    [void]$item.Items.Add($placeholder)
    $item.Add_Collapsed({ param($sender, $eventArgs) if ($eventArgs.OriginalSource -eq $sender) { Set-ADLockoutScopeTreeIcon -Item $sender -Open $false } }.GetNewClosure())
    $item.Add_Expanded({
        param($sender, $eventArgs)
        try {
            if ($eventArgs.OriginalSource -ne $sender) { return }
            Set-ADLockoutScopeTreeIcon -Item $sender -Open $true
            if ($sender.Tag.PSObject.Properties['ChildrenLoaded'] -and $sender.Tag.ChildrenLoaded) { return }
            $sender.Items.Clear()
            $children = @(Get-UniqueADLockoutScopeNodes -Scopes @(Get-ADLockoutMonitoringScopeChildren -Pdc $Context.Pdc -ParentDistinguishedName $sender.Tag.DistinguishedName -Tier $sender.Tag.Tier))
            foreach ($child in $children) { [void]$sender.Items.Add((New-ADLockoutScopeSelectorTreeItem -Scope $child -Context $Context)) }
            $sender.Tag | Add-Member -NotePropertyName ChildrenLoaded -NotePropertyValue $true -Force
        }
        catch {
            $sender.Items.Clear()
            Report-ADLockoutConsoleUiError -Operation 'Loading child OUs' -ErrorRecord $_ -StatusControl $Context.SelectorStatus
        }
    }.GetNewClosure())
    return $item
}

function Refresh-ADLockoutScopeSelectorTree {
    param([Parameter(Mandatory)]$Context)
    $Context.ScopeTree.Items.Clear()
    $query = $Context.SearchBox.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($query)) {
        foreach ($root in @($Context.TierRoots | Sort-Object Tier, DistinguishedName)) { [void]$Context.ScopeTree.Items.Add((New-ADLockoutScopeSelectorTreeItem -Scope $root -Context $Context)) }
        $Context.SelectorStatus.Text = 'Expand a real T2 or T3 branch, then add the selected subtree to coverage.'
        return
    }
    if ($query.Length -lt 2) { $Context.SelectorStatus.Text = 'Type at least two characters to search actual readable OUs.'; return }
    try {
        $matches = @(Get-UniqueADLockoutScopeNodes -Scopes @(Find-ADLockoutMonitoringScope -Pdc $Context.Pdc -TierRoots $Context.TierRoots -SearchText $query))
        foreach ($match in $matches) {
            $item = New-Object Windows.Controls.TreeViewItem
            $item.Header = New-ADLockoutScopeTreeHeader -Text $match.DisplayPath -Tier $match.Tier -IsTierRoot $false
            $item.Tag = $match
            $item.ToolTip = $match.DistinguishedName
            [void]$Context.ScopeTree.Items.Add($item)
        }
        $Context.SelectorStatus.Text = if ($matches.Count -eq 0) { 'No readable OU matches. Search never creates a scope.' } else { "$($matches.Count) actual OU match(es) found. Each path supplies parent context." }
    }
    catch { Report-ADLockoutConsoleUiError -Operation 'Searching OUs' -ErrorRecord $_ -StatusControl $Context.SelectorStatus }
}

# OU structure is replicated, so browsing reads it from the registered regional DC (about 0.8 s per
# query) instead of the PDC (4-5 s per query when it is in another region). Lockout state is still
# read from the PDC by the Agent. The tree roots are cached for a few minutes.
function Get-ADLockoutBrowseServer {
    if ($script:DirectoryHint) { return $script:DirectoryHint }
    return (Get-ADLockoutConsolePdc)
}
$script:ScopeTreeCache = @{}
function Get-ADLockoutCachedScopeTree {
    param([string[]]$BrowseRootIds)
    $server = Get-ADLockoutBrowseServer
    $key = "$server|" + (@($BrowseRootIds) -join ',')
    $hit = if ($script:ScopeTreeCache.ContainsKey($key)) { $script:ScopeTreeCache[$key] } else { $null }
    if ($hit -and ([datetime]::UtcNow - $hit.AtUtc).TotalMinutes -lt 5) { return $hit }
    try { $nodes = @(Get-ADLockoutMonitoringScopeTree -Pdc $server -BrowseRootIds $BrowseRootIds -RootsOnly) }
    catch {
        # The registered DC is unreachable: fall back to the PDC.
        $fallback = Get-ADLockoutConsolePdc
        if ($fallback -ieq $server) { throw }
        $server = $fallback
        $nodes = @(Get-ADLockoutMonitoringScopeTree -Pdc $server -BrowseRootIds $BrowseRootIds -RootsOnly)
    }
    $entry = [pscustomobject]@{ Server = $server; Nodes = $nodes; AtUtc = [datetime]::UtcNow }
    $script:ScopeTreeCache[$key] = $entry
    return $entry
}

function Show-ScopeSelector {
    param([Parameter(Mandatory)]$InitialScopes, [string[]]$BrowseRootIds = $script:ConfiguredBrowseRootIds, [scriptblock]$AutomationAction = $script:ScopeSelectorAutomationAction)
    # Only the T2/T3 roots are needed to open the selector; children load when a node expands.
    $treeEntry = Get-ADLockoutCachedScopeTree -BrowseRootIds $BrowseRootIds
    $pdc = $treeEntry.Server
    $allScopes = @(Get-UniqueADLockoutScopeNodes -Scopes @($treeEntry.Nodes))
    [xml]$selectorXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Title="Choose Monitoring Scopes" Width="980" Height="650" MinWidth="760" MinHeight="500" WindowStartupLocation="CenterOwner" Background="#F4F6F8">
  <Grid Margin="16"><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
    <StackPanel><TextBlock Text="Choose OU subtrees" FontSize="20" FontWeight="SemiBold" Foreground="#152238"/><TextBlock Text="Selecting an OU includes all descendants. T2 and T3 remain separate real AD branches." Foreground="#5A6673" Margin="0,4,0,10"/><DockPanel><TextBlock Text="Search" VerticalAlignment="Center" Margin="0,0,8,0"/><TextBox Name="SearchBox" Width="330" ToolTip="Filters actual discovered OUs and retains their parent context"/></DockPanel></StackPanel>
    <Grid Grid.Row="1" Margin="0,12"><Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="16"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions><Border Background="White" BorderBrush="#CCD5DE" BorderThickness="1" CornerRadius="4" Padding="8"><TreeView Name="ScopeTree"/></Border><Grid Grid.Column="2"><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions><TextBlock Text="Selected coverage" FontWeight="SemiBold"/><ListBox Name="SelectedScopesList" Grid.Row="1" Margin="0,8" DisplayMemberPath="DisplayPath"/><WrapPanel Grid.Row="2"><Button Name="AddSelectedButton" Content="Add Selected Scope" Padding="12,5"/><Button Name="RemoveSelectedButton" Content="Remove" Padding="12,5" Margin="8,0,0,0"/></WrapPanel></Grid></Grid>
    <DockPanel Grid.Row="2" LastChildFill="False"><TextBlock Name="SelectorStatus" Foreground="#5A6673" VerticalAlignment="Center" Text="Select a node, then add it to coverage."/><Button Name="CancelButton" Content="Cancel" Padding="14,6" Margin="8,0,0,0"/><Button Name="ApplyButton" Content="Apply Scopes" Padding="14,6" Margin="8,0,0,0"/></DockPanel>
  </Grid>
</Window>
'@
    $reader = New-Object System.Xml.XmlNodeReader $selectorXaml
    $dialog = [Windows.Markup.XamlReader]::Load($reader)
    $null = Set-SupportToolsWindowFit $dialog
    $controls = Get-ADLockoutRequiredWpfControls -Window $dialog -Names @('SearchBox','ScopeTree','SelectedScopesList','AddSelectedButton','RemoveSelectedButton','ApplyButton','CancelButton','SelectorStatus')
    $initialResolvedScopes = @($InitialScopes | Where-Object { $_.DistinguishedName })
    $initialWorkingScopes = if ($initialResolvedScopes.Count -gt 0) { @(Copy-ADLockoutMonitoringScopes -Scopes (Get-CanonicalMonitoringScopes -Scopes $initialResolvedScopes)) } else { @() }
    $context = [pscustomobject]@{
        Pdc = $pdc
        TierRoots = @(Get-UniqueADLockoutScopeNodes -Scopes @($allScopes | Where-Object { $_.IsTierRoot }))
        SelectionState = [pscustomobject]@{ Items = $initialWorkingScopes }
        SearchBox = $controls['SearchBox']
        ScopeTree = $controls['ScopeTree']
        SelectedScopesList = $controls['SelectedScopesList']
        SelectorStatus = $controls['SelectorStatus']
        AddSelectedButton = $controls['AddSelectedButton']
        RemoveSelectedButton = $controls['RemoveSelectedButton']
        ApplyButton = $controls['ApplyButton']
        CancelButton = $controls['CancelButton']
        SearchDebounceTimer = (New-Object Windows.Threading.DispatcherTimer)
    }
    $context.SearchDebounceTimer.Interval = [timespan]::FromMilliseconds(350)
    $context.SearchDebounceTimer.Add_Tick({
        try { $context.SearchDebounceTimer.Stop(); Refresh-ADLockoutScopeSelectorTree -Context $context }
        catch { Report-ADLockoutConsoleUiError -Operation 'Refreshing scope search' -ErrorRecord $_ -StatusControl $context.SelectorStatus }
    }.GetNewClosure())
    Refresh-ADLockoutScopeSelectorTree -Context $context
    Refresh-ADLockoutScopeSelectorCoverage -Context $context
    $controls['SearchBox'].Add_TextChanged({ try { $context.SearchDebounceTimer.Stop(); $context.SearchDebounceTimer.Start() } catch { Report-ADLockoutConsoleUiError -Operation 'Refreshing scope search' -ErrorRecord $_ -StatusControl $context.SelectorStatus } }.GetNewClosure())
    $controls['AddSelectedButton'].Add_Click({
        try {
            if ($null -eq $context.ScopeTree.SelectedItem -or $null -eq $context.ScopeTree.SelectedItem.Tag) { $context.SelectorStatus.Text = 'Select a real OU node first.'; return }
            $context.SelectionState.Items = @(Add-ADLockoutMonitoringScopeCoverage -ExistingScopes $context.SelectionState.Items -Scope $context.ScopeTree.SelectedItem.Tag)
            Refresh-ADLockoutScopeSelectorCoverage -Context $context
            $context.SelectorStatus.Text = 'Coverage normalized: selected parent scopes replace redundant descendants.'
        }
        catch { Report-ADLockoutConsoleUiError -Operation 'Adding selected scope' -ErrorRecord $_ -StatusControl $context.SelectorStatus }
    }.GetNewClosure())
    $controls['RemoveSelectedButton'].Add_Click({
        try {
            if ($null -eq $context.SelectedScopesList.SelectedItem) { return }
            $context.SelectionState.Items = @(Remove-ADLockoutMonitoringScopeCoverage -ExistingScopes $context.SelectionState.Items -ScopeId $context.SelectedScopesList.SelectedItem.ScopeId)
            Refresh-ADLockoutScopeSelectorCoverage -Context $context
        }
        catch { Report-ADLockoutConsoleUiError -Operation 'Removing selected scope' -ErrorRecord $_ -StatusControl $context.SelectorStatus }
    }.GetNewClosure())
    $controls['ApplyButton'].Add_Click({
        try {
            $dialog.Tag = if ($context.SelectionState.Items.Count -gt 0) { @(Copy-ADLockoutMonitoringScopes -Scopes $context.SelectionState.Items) } else { @() }
            $dialog.DialogResult = $true
        }
        catch { Report-ADLockoutConsoleUiError -Operation 'Applying selected scopes' -ErrorRecord $_ -StatusControl $context.SelectorStatus }
    }.GetNewClosure())
    $controls['CancelButton'].Add_Click({
        try { $dialog.DialogResult = $false }
        catch { Report-ADLockoutConsoleUiError -Operation 'Cancelling scope selection' -ErrorRecord $_ -StatusControl $context.SelectorStatus }
    }.GetNewClosure())
    if ($script:MainWindow -and $script:MainWindow.IsVisible) { $dialog.Owner = $script:MainWindow }
    if ($AutomationAction) {
        $dialog.Add_Loaded({
            try { & $AutomationAction $context $dialog }
            catch { Report-ADLockoutConsoleUiError -Operation 'Running scope selector interaction test' -ErrorRecord $_ -StatusControl $context.SelectorStatus; $dialog.DialogResult = $false }
        }.GetNewClosure())
    }
    if ($dialog.ShowDialog()) { return @($dialog.Tag) }
    return $null
}

function Add-ADLockoutScopeSelectorAutomationSearchScope {
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Dialog, [Parameter(Mandatory)][string]$SearchText, [Parameter(Mandatory)][string]$ExpectedName)
    $Context.SearchBox.Text = $SearchText
    $Context.SearchDebounceTimer.Stop()
    Refresh-ADLockoutScopeSelectorTree -Context $Context
    $Dialog.UpdateLayout()
    $candidate = @($Context.ScopeTree.Items | Where-Object { $_.Tag -and $_.Tag.Name -eq $ExpectedName -and $_.Tag.DisplayPath -match '/ CA /' } | Select-Object -First 1)[0]
    if ($null -eq $candidate -or $null -eq $candidate.Tag) { throw "No actual '$ExpectedName' candidate under the CA hierarchy was returned to the production TreeView." }
    $candidate.IsSelected = $true
    $candidate.Focus()
    $Context.AddSelectedButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    if (@($Context.SelectionState.Items).Count -lt 1) { throw "Adding '$ExpectedName' did not commit a scope to dialog coverage." }
    return $candidate.Tag
}

function Show-UnlockAccountCredentialPrompt {
    param([Parameter(Mandatory)]$TargetItem, [scriptblock]$AutomationAction = $script:UnlockDialogAutomationAction)
    [xml]$unlockXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Title="Unlock Account" Width="480" Height="420" MinWidth="420" MinHeight="380" WindowStartupLocation="CenterOwner" Background="#F4F6F8">
  <Grid Margin="16"><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
    <TextBlock Text="Unlock this account?" FontSize="18" FontWeight="SemiBold" Foreground="#152238"/>
    <Border Grid.Row="1" Background="White" BorderBrush="#CCD5DE" BorderThickness="1" CornerRadius="4" Padding="10" Margin="0,10,0,10"><StackPanel><TextBlock Name="TargetSummaryText" TextWrapping="Wrap" FontWeight="SemiBold"/><TextBlock Name="TargetDetailText" TextWrapping="Wrap" Foreground="#5A6673" Margin="0,4,0,0"/></StackPanel></Border>
    <StackPanel Grid.Row="2"><TextBlock Name="CredentialLabelText" Text="Elevated account (AD2/AD3)" FontWeight="SemiBold" Margin="0,0,0,3"/><TextBox Name="CredentialUsernameBox" ToolTip="e.g. ELCORP\AD2_yourname"/><TextBlock Text="Password" FontWeight="SemiBold" Margin="0,10,0,3"/><PasswordBox Name="CredentialPasswordBox"/><TextBlock Name="UnlockDialogStatus" Foreground="#A15C00" Margin="0,10,0,0" TextWrapping="Wrap"/></StackPanel>
    <DockPanel Grid.Row="3" LastChildFill="False" Margin="0,14,0,0"><TextBlock Text="Your credential is never saved to disk." Foreground="#5A6673" VerticalAlignment="Center"/><Button Name="CancelUnlockButton" Content="Cancel" Padding="14,6" Margin="8,0,0,0"/><Button Name="ConfirmUnlockButton" Content="Unlock" Padding="14,6" Margin="8,0,0,0"/></DockPanel>
  </Grid>
</Window>
'@
    $reader = New-Object System.Xml.XmlNodeReader $unlockXaml
    $dialog = [Windows.Markup.XamlReader]::Load($reader)
    $controls = Get-ADLockoutRequiredWpfControls -Window $dialog -Names @('TargetSummaryText', 'TargetDetailText', 'CredentialLabelText', 'CredentialUsernameBox', 'CredentialPasswordBox', 'UnlockDialogStatus', 'ConfirmUnlockButton', 'CancelUnlockButton')
    $controls['TargetSummaryText'].Text = "$($TargetItem.SamAccountName) ($($TargetItem.Tier))"
    $controls['TargetDetailText'].Text = $TargetItem.DistinguishedName
    switch ($TargetItem.Tier) {
        'T2' { $controls['CredentialLabelText'].Text = 'Inform your AD2 account'; $controls['CredentialUsernameBox'].ToolTip = 'e.g. ELCORP\AD2_yourname' }
        'T3' { $controls['CredentialLabelText'].Text = 'Inform your AD3 account'; $controls['CredentialUsernameBox'].ToolTip = 'e.g. ELCORP\AD3_yourname' }
        default { $controls['CredentialLabelText'].Text = 'Elevated account (AD2/AD3)'; $controls['CredentialUsernameBox'].ToolTip = 'e.g. ELCORP\AD2_yourname or ELCORP\AD3_yourname' }
    }
    if ($script:MainWindow -and $script:MainWindow.IsVisible) { $dialog.Owner = $script:MainWindow }
    $controls['CancelUnlockButton'].Add_Click({ try { $dialog.DialogResult = $false } catch {} }.GetNewClosure())
    $controls['ConfirmUnlockButton'].Add_Click({
        try {
            $username = $controls['CredentialUsernameBox'].Text.Trim()
            if ([string]::IsNullOrWhiteSpace($username)) { $controls['UnlockDialogStatus'].Text = 'Enter the elevated account username.'; return }
            $securePassword = $controls['CredentialPasswordBox'].SecurePassword
            if ($securePassword.Length -eq 0) { $controls['UnlockDialogStatus'].Text = 'Enter the elevated account password.'; return }
            $dialog.Tag = New-Object System.Management.Automation.PSCredential($username, $securePassword)
            $dialog.DialogResult = $true
        }
        catch { $controls['UnlockDialogStatus'].Text = 'Unable to read the entered credential.' }
    }.GetNewClosure())
    if ($AutomationAction) {
        $dialog.Add_Loaded({ try { & $AutomationAction $controls $dialog } catch { $dialog.DialogResult = $false } }.GetNewClosure())
    }
    if ($dialog.ShowDialog()) { return $dialog.Tag }
    return $null
}

[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Title="EssilorLuxottica Support Tools - AD Lockout Monitor" Width="1180" Height="760" MinWidth="960" MinHeight="600" WindowStartupLocation="CenterScreen" Background="#F4F6F8">
 <DockPanel Margin="16"><Border Name="HealthBorder" DockPanel.Dock="Top" Background="#52606D" Padding="12" CornerRadius="4"><Grid><Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions><StackPanel><TextBlock Name="HealthBanner" Foreground="White" FontSize="17" FontWeight="SemiBold">Agent Status: Not started</TextBlock><TextBlock Name="HealthDetail" Foreground="#E6EDF3" TextWrapping="Wrap"/><Button Name="StartAgentButton" Content="Start Monitoring Agent" HorizontalAlignment="Left" Padding="10,4" Margin="0,8,0,0" Visibility="Collapsed"/></StackPanel><TextBlock Name="PdcBanner" Grid.Column="1" Foreground="#E6EDF3" VerticalAlignment="Center" TextAlignment="Right"/></Grid></Border>
 <TabControl Margin="0,12,0,0">
  <TabItem Header="Active Lockouts"><DockPanel Margin="10"><StackPanel DockPanel.Dock="Bottom" Orientation="Horizontal" Margin="0,8,0,0"><CheckBox Name="SelectAllActiveBox" Content="Select all" VerticalAlignment="Center" Margin="0,0,12,0" Visibility="Collapsed"/><Button Name="UnlockAccountButton" Content="Unlock Selected Account" Padding="10,4" Visibility="Collapsed"/><Button Name="UnlockAllButton" Content="Unlock All Selected" Padding="10,4" Margin="8,0,0,0" Visibility="Collapsed" ToolTip="Unlocks every selected row (tick Select all, or use Ctrl/Shift+click)"/><TextBlock Name="UnlockStatusText" Margin="10,0,0,0" VerticalAlignment="Center" Foreground="#5A6673" TextWrapping="Wrap"/></StackPanel><Grid><DataGrid Name="ActiveGrid" IsReadOnly="True" AutoGenerateColumns="False" HorizontalScrollBarVisibility="Auto"><DataGrid.ContextMenu><ContextMenu><MenuItem Name="UnlockContextMenuItem" Header="Unlock Selected Account"/></ContextMenu></DataGrid.ContextMenu><DataGrid.Columns><DataGridTextColumn Header="Username" Binding="{Binding Username}" Width="110" MinWidth="90"/><DataGridTextColumn Header="Name" Binding="{Binding Name}" Width="150" MinWidth="110"/><DataGridTextColumn Header="Status" Binding="{Binding Status}" Width="140" MinWidth="100"/><DataGridTextColumn Header="Tier" Binding="{Binding Tier}" Width="45" MinWidth="40"/><DataGridTextColumn Header="Location" Binding="{Binding Location}" Width="2*" MinWidth="200"/><DataGridTextColumn Header="Locked At" Binding="{Binding LockedAt}" Width="135" MinWidth="120"/><DataGridTextColumn Header="Locked For" Binding="{Binding LockedFor}" Width="85" MinWidth="70"/><DataGridTextColumn Header="Detected At" Binding="{Binding DetectedAt}" Width="135" MinWidth="120"/><DataGridTextColumn Header="Recurring" Binding="{Binding Recurring}" Width="75" MinWidth="65"/><DataGridTextColumn Header="Today" Binding="{Binding OccurrencesToday}" Width="55" MinWidth="45"/><DataGridTextColumn Header="Monitoring Rule" Binding="{Binding MonitoringScope}" Width="140" MinWidth="100"/></DataGrid.Columns></DataGrid><TextBlock Name="ActiveEmpty" Text="No active lockouts in the monitored scopes." Foreground="#5A6673" FontSize="15" HorizontalAlignment="Center" VerticalAlignment="Center"/></Grid></DockPanel></TabItem>
  <TabItem Header="History"><Grid Margin="10"><DataGrid Name="HistoryGrid" IsReadOnly="True" AutoGenerateColumns="False" HorizontalScrollBarVisibility="Auto"><DataGrid.Columns><DataGridTextColumn Header="Username" Binding="{Binding Username}" Width="110" MinWidth="90"/><DataGridTextColumn Header="Name" Binding="{Binding Name}" Width="150" MinWidth="110"/><DataGridTextColumn Header="Status" Binding="{Binding Status}" Width="100" MinWidth="90"/><DataGridTextColumn Header="Tier" Binding="{Binding Tier}" Width="45" MinWidth="40"/><DataGridTextColumn Header="Location" Binding="{Binding Location}" Width="2*" MinWidth="200"/><DataGridTextColumn Header="Locked At" Binding="{Binding LockedAt}" Width="135" MinWidth="120"/><DataGridTextColumn Header="Locked For" Binding="{Binding LockedFor}" Width="85" MinWidth="70"/><DataGridTextColumn Header="Detected At" Binding="{Binding DetectedAt}" Width="135" MinWidth="120"/><DataGridTextColumn Header="Recurring" Binding="{Binding Recurring}" Width="75" MinWidth="65"/><DataGridTextColumn Header="Today" Binding="{Binding OccurrencesToday}" Width="55" MinWidth="45"/><DataGridTextColumn Header="Monitoring Rule" Binding="{Binding MonitoringScope}" Width="140" MinWidth="100"/></DataGrid.Columns></DataGrid><TextBlock Name="HistoryEmpty" Text="No lockout occurrences have been recorded yet." Foreground="#5A6673" FontSize="15" HorizontalAlignment="Center" VerticalAlignment="Center"/></Grid></TabItem>
  <TabItem Header="Details"><Grid Margin="10"><TextBox Name="DetailsBox" IsReadOnly="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto"/><TextBlock Name="DetailsEmpty" Text="Select an Active Lockout or History row to view its details." Foreground="#5A6673" FontSize="15" HorizontalAlignment="Center" VerticalAlignment="Center"/></Grid></TabItem>
  <TabItem Header="Monitoring &amp; Alerts"><Grid Margin="10"><Grid.ColumnDefinitions><ColumnDefinition Width="1.1*"/><ColumnDefinition Width="16"/><ColumnDefinition Width="1*"/></Grid.ColumnDefinitions><Grid><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions><TextBlock Text="Monitoring Rules" FontSize="17" FontWeight="SemiBold" Foreground="#152238"/><DataGrid Name="RulesGrid" Grid.Row="1" IsReadOnly="True" AutoGenerateColumns="False" SelectedValuePath="RuleId" Margin="0,8,0,0"><DataGrid.Columns><DataGridCheckBoxColumn Header="Enabled" Binding="{Binding Enabled}" Width="70"/><DataGridTextColumn Header="Name" Binding="{Binding Name}" Width="130"/><DataGridTextColumn Header="Monitoring Coverage" Binding="{Binding Coverage}" Width="*"/><DataGridTextColumn Header="Recipients" Binding="{Binding Recipients}" Width="150"/><DataGridTextColumn Header="Health" Binding="{Binding Health}" Width="110"/></DataGrid.Columns><DataGrid.RowStyle><Style TargetType="DataGridRow"><Style.Triggers><DataTrigger Binding="{Binding Enabled}" Value="False"><Setter Property="Opacity" Value="0.65"/></DataTrigger></Style.Triggers></Style></DataGrid.RowStyle></DataGrid></Grid><Border Grid.Column="2" Background="White" BorderBrush="#CCD5DE" BorderThickness="1" CornerRadius="4" Padding="12"><ScrollViewer VerticalScrollBarVisibility="Auto"><StackPanel><TextBlock Text="Rule Editor" FontSize="17" FontWeight="SemiBold" Foreground="#152238"/><TextBlock Text="Rule Name" FontWeight="SemiBold" Margin="0,12,0,3"/><TextBox Name="RuleNameBox"/><CheckBox Name="RuleEnabledBox" Content="Enable monitoring for this rule" IsChecked="True" Margin="0,8,0,0"/><TextBlock Text="Monitoring Scopes" FontWeight="SemiBold" Margin="0,12,0,3"/><Button Name="ChangeScopesButton" Content="Browse / Change Monitoring Scopes" Padding="12,5" HorizontalAlignment="Left"/><TextBlock Name="ScopeSummary" Foreground="#5A6673" Margin="0,6,0,2" Text="No scopes selected."/><ListBox Name="SelectedScopesList" Height="120" DisplayMemberPath="DisplayPath"/><Button Name="RemoveScopeButton" Content="Remove Selected Scope" Padding="10,4" Margin="0,6,0,0" HorizontalAlignment="Left"/><TextBlock Text="Read server (regional domain controller)" FontWeight="SemiBold" Margin="0,12,0,3"/><Grid><Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions><TextBox Name="ReadServerBox" ToolTip="Server this rule reads lockouts from. Empty = default server. The PDC is used only if it fails."/><Button Name="ChooseReadServerButton" Grid.Column="1" Content="Choose..." Padding="10,3" Margin="6,0,0,0"/></Grid><TextBlock Text="Closest domain controller for these OUs. Falls back to the PDC if it does not answer." Foreground="#5A6673" FontSize="11" Margin="0,3,0,0"/><TextBlock Text="Email Notifications" FontWeight="SemiBold" Margin="0,12,0,3"/><CheckBox Name="EmailEnabledBox" Content="Enable recipients for this rule"/><TextBlock Text="Recipients" FontWeight="SemiBold" Margin="0,8,0,3"/><WrapPanel><TextBox Name="RecipientInputBox" Width="190"/><Button Name="AddRecipientButton" Content="Add Recipient" Padding="10,4" Margin="6,0,0,0"/></WrapPanel><ListBox Name="RecipientsList" Height="76" Margin="0,6,0,0"/><Button Name="RemoveRecipientButton" Content="Remove Selected Recipient" Padding="10,4" Margin="0,6,0,0" HorizontalAlignment="Left"/><TextBlock Name="RecipientWarning" Foreground="#A15C00" Margin="0,8,0,0" TextWrapping="Wrap"/><WrapPanel Margin="0,14,0,0"><Button Name="NewRuleButton" Content="New Rule" Padding="12,5"/><Button Name="SaveRuleButton" Content="Save Rule" Padding="12,5" Margin="8,0,0,0"/><Button Name="CancelRuleButton" Content="Cancel" Padding="12,5" Margin="8,0,0,0"/><Button Name="DeleteRuleButton" Content="Delete Rule" Padding="12,5" Margin="8,0,0,0" IsEnabled="False"/></WrapPanel><TextBlock Name="RuleStatus" Foreground="#5A6673" Margin="0,8,0,0" TextWrapping="Wrap"/></StackPanel></ScrollViewer></Border></Grid></TabItem>
  <TabItem Header="Agent Health"><ScrollViewer Margin="16" VerticalScrollBarVisibility="Auto"><StackPanel><TextBlock Name="HealthStatusValue" FontSize="19" FontWeight="SemiBold" Foreground="#152238"/><TextBlock Name="HealthHeartbeatValue" Margin="0,10,0,0"/><TextBlock Name="HealthCycleValue" Margin="0,4,0,0"/><TextBlock Name="HealthPdcValue" Margin="0,4,0,0"/><TextBlock Name="HealthReliabilityValue" Margin="0,4,0,0" TextWrapping="Wrap"/><TextBlock Name="HealthScopeValue" Margin="0,4,0,0" TextWrapping="Wrap"/><TextBlock Name="HealthProviderValue" Margin="0,4,0,0" TextWrapping="Wrap"/><TextBlock Name="HealthVersionValue" Margin="0,4,0,0"/><TextBlock Name="HealthMessageValue" Margin="0,4,0,0" TextWrapping="Wrap"/><TextBox Name="HealthDetailsBox" Height="220" Margin="0,12,0,0" IsReadOnly="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto"/></StackPanel></ScrollViewer></TabItem>
  <TabItem Header="Notifications"><Grid Margin="10"><DataGrid Name="NotificationsGrid" IsReadOnly="True" AutoGenerateColumns="True"/><TextBlock Name="NotificationsEmpty" Text="No notification activity has been recorded yet." Foreground="#5A6673" FontSize="15" HorizontalAlignment="Center" VerticalAlignment="Center"/></Grid></TabItem>
 </TabControl></DockPanel>
</Window>
'@
$reader = New-Object System.Xml.XmlNodeReader $xaml
$window = [Windows.Markup.XamlReader]::Load($reader)
$script:MainWindow = $window
foreach ($name in 'HealthBorder','HealthBanner','HealthDetail','StartAgentButton','PdcBanner','ActiveGrid','ActiveEmpty','UnlockAccountButton','SelectAllActiveBox','UnlockAllButton','UnlockContextMenuItem','UnlockStatusText','HistoryGrid','HistoryEmpty','DetailsBox','DetailsEmpty','RulesGrid','RuleNameBox','RuleEnabledBox','ChangeScopesButton','ScopeSummary','SelectedScopesList','RemoveScopeButton','ReadServerBox','ChooseReadServerButton','EmailEnabledBox','RecipientInputBox','AddRecipientButton','RecipientsList','RemoveRecipientButton','RecipientWarning','NewRuleButton','SaveRuleButton','CancelRuleButton','DeleteRuleButton','RuleStatus','HealthStatusValue','HealthHeartbeatValue','HealthCycleValue','HealthPdcValue','HealthReliabilityValue','HealthScopeValue','HealthProviderValue','HealthVersionValue','HealthMessageValue','HealthDetailsBox','NotificationsGrid','NotificationsEmpty') { Set-Variable -Name $name -Value $window.FindName($name) }

$config = Initialize-ADLockoutConsoleConfiguration -RuntimeRoot $RuntimeRoot -DefaultConfigPath (Join-Path $PSScriptRoot 'Config\config.default.json')
$consoleState = [pscustomobject]@{ Configuration = $config }
$script:ConfiguredBrowseRootIds = if ($null -ne $config.PSObject.Properties['BrowseRootIds']) { @($config.BrowseRootIds) } else { @() }
$script:UnlockEnabled = ($null -ne $config.PSObject.Properties['UnlockEnabled']) -and [bool]$config.UnlockEnabled
$script:UnlockDialogAutomationAction = $null
Set-Visibility -Control $UnlockAccountButton -Visible $script:UnlockEnabled
Set-Visibility -Control $UnlockAllButton -Visible $script:UnlockEnabled
Set-Visibility -Control $SelectAllActiveBox -Visible $script:UnlockEnabled
$UnlockContextMenuItem.IsEnabled = $script:UnlockEnabled
$ruleEditorState = [pscustomobject]@{ RuleId = $null; Scopes = @(); Recipients = @(); Baseline = $null }
$window.Tag = [pscustomobject]@{ RuleEditorState = $ruleEditorState }
$ruleEditorUiState = [pscustomobject]@{ SuppressSelection = $false }
$script:RuleEditorConfirmationAction = $null

function Refresh-RuleEditor {
    param([Parameter(Mandatory)]$State)
    $SelectedScopesList.ItemsSource = @($State.Scopes)
    $RecipientsList.ItemsSource = @($State.Recipients)
    $unresolvedCount = @($State.Scopes | Where-Object { -not $_.DistinguishedName }).Count
    $ScopeSummary.Text = if (@($State.Scopes).Count -eq 0) { 'No scopes selected.' } elseif ($unresolvedCount -gt 0) { "Selected coverage includes each chosen OU and descendants. $unresolvedCount scope(s) are unresolved and will be preserved." } else { 'Selected coverage includes each chosen OU and all descendants.' }
    $RecipientWarning.Text = if (@($State.Scopes).Count -gt 0 -and (-not $EmailEnabledBox.IsChecked -or @($State.Recipients).Count -eq 0)) { 'Lockouts will be monitored, but no notification recipients are configured.' } else { '' }
    $RecipientInputBox.IsEnabled = [bool]$EmailEnabledBox.IsChecked
    $AddRecipientButton.IsEnabled = [bool]$EmailEnabledBox.IsChecked
    $RemoveRecipientButton.IsEnabled = [bool]$EmailEnabledBox.IsChecked
    $DeleteRuleButton.IsEnabled = -not [string]::IsNullOrWhiteSpace($State.RuleId)
}

function Get-RuleEditorSnapshot {
    param([Parameter(Mandatory)]$State)
    $scopeIds = @($State.Scopes | ForEach-Object { $_.ScopeId.ToString().ToLowerInvariant() } | Sort-Object)
    $recipients = if ($EmailEnabledBox.IsChecked) { @($State.Recipients | ForEach-Object { $_.ToString().ToLowerInvariant() } | Sort-Object) } else { @() }
    return [pscustomobject]@{ RuleId=$State.RuleId; Name=$RuleNameBox.Text.Trim(); Enabled=[bool]$RuleEnabledBox.IsChecked; EmailEnabled=[bool]$EmailEnabledBox.IsChecked; ScopeIds=$scopeIds; Recipients=$recipients; ReadServer=$ReadServerBox.Text.Trim() }
}

function Set-RuleEditorBaseline {
    param([Parameter(Mandatory)]$State)
    $State.Baseline = Get-RuleEditorSnapshot -State $State
}

function Test-RuleEditorHasUnsavedChanges {
    param([Parameter(Mandatory)]$State)
    if ($null -eq $State.Baseline) { return $false }
    $current = Get-RuleEditorSnapshot -State $State
    $baseline = $State.Baseline
    if ($current.RuleId -ne $baseline.RuleId -or $current.Name -ne $baseline.Name -or $current.Enabled -ne $baseline.Enabled -or $current.EmailEnabled -ne $baseline.EmailEnabled -or $current.ReadServer -ne $baseline.ReadServer) { return $true }
    if (($current.ScopeIds -join ',') -ne ($baseline.ScopeIds -join ',')) { return $true }
    return (($current.Recipients -join ',') -ne ($baseline.Recipients -join ','))
}

function Confirm-ADLockoutRuleEditorAction {
    param([Parameter(Mandatory)][string]$Action, [Parameter(Mandatory)][string]$Message)
    if ($script:RuleEditorConfirmationAction) { return [bool](& $script:RuleEditorConfirmationAction $Action $Message) }
    return ([Windows.MessageBox]::Show($window, $Message, $Action, [Windows.MessageBoxButton]::YesNo, [Windows.MessageBoxImage]::Warning) -eq [Windows.MessageBoxResult]::Yes)
}

$script:AgentTaskStartConfirmationAction = $null
function Confirm-ADLockoutAgentTaskStart {
    param([Parameter(Mandatory)][string]$Message)
    if ($script:AgentTaskStartConfirmationAction) { return [bool](& $script:AgentTaskStartConfirmationAction $Message) }
    return ([Windows.MessageBox]::Show($window, $Message, 'Start Monitoring Agent?', [Windows.MessageBoxButton]::YesNo, [Windows.MessageBoxImage]::Question) -eq [Windows.MessageBoxResult]::Yes)
}

function Confirm-ADLockoutRuleEditorDiscard {
    param([Parameter(Mandatory)]$State)
    if (-not (Test-RuleEditorHasUnsavedChanges -State $State)) { return $true }
    return Confirm-ADLockoutRuleEditorAction -Action 'Discard unsaved changes?' -Message 'Discard unsaved changes to the current monitoring rule draft?'
}

function Set-RuleGridSelection {
    param([string]$RuleId)
    $ruleEditorUiState.SuppressSelection = $true
    try {
        if ([string]::IsNullOrWhiteSpace($RuleId)) { $RulesGrid.SelectedItem = $null; return }
        $matchingRows = @($RulesGrid.Items | Where-Object { $_.RuleId -eq $RuleId } | Select-Object -First 1)
        $RulesGrid.SelectedItem = if ($matchingRows.Count -gt 0) { $matchingRows[0] } else { $null }
    }
    finally { $ruleEditorUiState.SuppressSelection = $false }
}

function Reset-RuleEditor {
    param([Parameter(Mandatory)]$State)
    $State.RuleId = $null; $State.Scopes = @(); $State.Recipients = @()
    $RuleNameBox.Text = ''; $ReadServerBox.Text = [string]$script:DirectoryHint; $RuleEnabledBox.IsChecked = $true; $EmailEnabledBox.IsChecked = $false; $RuleStatus.Text = 'Create a rule by selecting one or more monitoring subtrees.'
    Refresh-RuleEditor -State $State
    Set-RuleEditorBaseline -State $State
}

function Load-RuleEditor {
    param([Parameter(Mandatory)]$Rule, [Parameter(Mandatory)]$State)
    $State.RuleId = $Rule.RuleId
    $RuleNameBox.Text = $Rule.Name
    $ReadServerBox.Text = if ($Rule.PSObject.Properties['ReadServer']) { [string]$Rule.ReadServer } else { '' }
    $pdcWarning = $null
    try { $pdc = Get-ADLockoutBrowseServer; $State.Scopes = @(Get-ScopeCacheForRule -Rule $Rule -Pdc $pdc) }
    catch { $State.Scopes = @(Get-ScopeCacheForRule -Rule $Rule); $pdcWarning = 'PDC unavailable. Cached scope details are shown; unresolved scopes are preserved.' }
    $State.Recipients = @($Rule.Recipients)
    $RuleEnabledBox.IsChecked = [bool]$Rule.Enabled
    $EmailEnabledBox.IsChecked = (@($State.Recipients).Count -gt 0)
    $RuleStatus.Text = if ($pdcWarning) { $pdcWarning } else { 'Editing selected rule. Scope identity remains objectGUID-based.' }
    Refresh-RuleEditor -State $State
    Set-RuleEditorBaseline -State $State
}

function Refresh-ADLockoutRulesGrid {
    $selectedRuleId = if ($RulesGrid.SelectedValue) { $RulesGrid.SelectedValue.ToString() } else { $ruleEditorState.RuleId }
    $RulesGrid.ItemsSource = @($consoleState.Configuration.MonitoringRules | ForEach-Object {
        $scopeObjects = if ($_.ScopeCache) { @($_.ScopeCache) } else { @() }
        $ruleHealth = if (-not $_.Enabled) { 'Disabled' } elseif (@($_.Recipients).Count -eq 0) { 'Monitoring only' } else { 'Recipients configured' }
        [pscustomobject]@{ RuleId=$_.RuleId; Enabled=[bool]$_.Enabled; Name=$_.Name; Coverage=(Get-CoverageText $scopeObjects); Recipients=(@($_.Recipients) -join '; '); Health=$ruleHealth }
    })
    Set-RuleGridSelection -RuleId $selectedRuleId
}

# Notice for newly locked accounts. Lockouts present when the Console opens are only seeded
# (they are already in the grid); later ones raise one minimal notice per refresh.
$script:SeenLockedOccurrenceIds = @{}
$script:LockNoticeSeeded = $false
$script:LockNoticeWindow = $null
function Show-ADLockoutNewLockNotice {
    param([object[]]$ActiveItems)
    $new = @()
    foreach ($item in $ActiveItems) {
        if (-not $item.PSObject.Properties['OccurrenceId'] -or -not $item.OccurrenceId) { continue }
        $id = [string]$item.OccurrenceId
        if ($script:SeenLockedOccurrenceIds.ContainsKey($id)) { continue }
        $script:SeenLockedOccurrenceIds[$id] = $true
        if ($script:LockNoticeSeeded) { $new += $item }
    }
    $script:LockNoticeSeeded = $true
    if ($new.Count -eq 0) { return }
    # A notice still on screen is replaced by one that also lists its pending accounts.
    if ($script:LockNoticeWindow -and $script:LockNoticeWindow.IsVisible) {
        $pending = @($script:LockNoticeWindow.Tag.Items | Where-Object { $_.PSObject.Properties['OccurrenceId'] -and $_.OccurrenceId -notin @($new | ForEach-Object { $_.OccurrenceId }) })
        $new = @($pending) + @($new)
        $script:LockNoticeWindow.Close()
    }
    $onUnlock = { param($items) Invoke-ADLockoutUnlockSelectedAccountsAction -Items $items -NoConfirm }.GetNewClosure()
    $script:LockNoticeWindow = New-ADLockoutLockPopup -Items $new -OnUnlock $onUnlock -CanUnlock ([bool]$script:UnlockEnabled)
    $script:LockNoticeWindow.Show()
}

function Refresh-ADLockoutConsole {
    # -DeferHistory (first refresh after the window opens): health, rules and the active lockouts are shown at once and the history and
    # notification grids, the slowest part, are filled right after, so the Console is usable immediately. -HistoryOnly is that second step.
    param([switch]$DeferHistory, [switch]$HistoryOnly)
    $applyHistory = {
        param($Data)
        $historyRows = @(@($Data.HistoryItems | Sort-Object LockoutUtc -Descending) | ForEach-Object { Get-ADLockoutOperatorRow -Item $_ -SummaryIndex $Data.SummaryIndex -ActiveIds $Data.ActiveIds -MonitoringRules $Data.MonitoringRules -Mode 'History' -LocationCache $script:OperatorRowLocationCache -NowUtc $Data.NowUtc -RecentlyUnlockedOccurrenceIds $script:RecentlyUnlockedOccurrenceIds })
        $HistoryGrid.ItemsSource = $historyRows; Set-Visibility -Control $HistoryEmpty -Visible ($historyRows.Count -eq 0)
        $NotificationsGrid.ItemsSource = @($Data.NotificationItems | Sort-Object CreatedUtc -Descending); Set-Visibility -Control $NotificationsEmpty -Visible (@($Data.NotificationItems).Count -eq 0)
    }
    if ($HistoryOnly) {
        $pending = $script:PendingHistory
        $script:PendingHistory = $null
        if ($pending) { & $applyHistory $pending }
        return
    }
    $health = Get-ADLockoutConsoleDocument -ReadOnly -Path (Join-Path $RuntimeRoot 'agent-health.json') -Validator { param($document) $null -ne $document.PSObject.Properties['SchemaVersion'] -and $document.SchemaVersion -eq 1 -and $null -ne $document.PSObject.Properties['Status'] -and $null -ne $document.PSObject.Properties['LastHeartbeatUtc'] }
    $occurrences = Get-ADLockoutConsoleDocument -ReadOnly -Path (Join-Path $RuntimeRoot 'occurrences.json') -Validator { param($document) $null -ne $document.PSObject.Properties['SchemaVersion'] -and $document.SchemaVersion -eq 1 -and $null -ne $document.PSObject.Properties['Items'] }
    $currentLockouts = Get-ADLockoutConsoleDocument -ReadOnly -Path (Join-Path $RuntimeRoot 'current-lockouts.json') -Validator { param($document) $null -ne $document.PSObject.Properties['SchemaVersion'] -and $document.SchemaVersion -eq 1 -and $null -ne $document.PSObject.Properties['Items'] }
    $notifications = Get-ADLockoutConsoleDocument -ReadOnly -Path (Join-Path $RuntimeRoot 'notifications.json') -Validator { param($document) $null -ne $document.PSObject.Properties['SchemaVersion'] -and $document.SchemaVersion -eq 1 -and $null -ne $document.PSObject.Properties['Items'] }
    $healthDisplay = Get-ADLockoutConsoleHealthDisplay -Health $health -PollingIntervalSeconds ([int]$consoleState.Configuration.PollingIntervalSeconds)
    $healthPdc = $null
    if ($health) {
        if ($health.PSObject.Properties['Pdc'] -and $health.Pdc) { $healthPdc = $health.Pdc }
        elseif ($health.PSObject.Properties['LastKnownPdc'] -and $health.LastKnownPdc) { $healthPdc = $health.LastKnownPdc }
    }
    $monitoringErrors = @($occurrences, $currentLockouts | Where-Object { $_ -and $_.PSObject.Properties['ReadError'] } | ForEach-Object { $_.ReadError })
    $notificationErrors = @($notifications | Where-Object { $_ -and $_.PSObject.Properties['ReadError'] } | ForEach-Object { $_.ReadError })
    if ($monitoringErrors.Count -gt 0) { $healthDisplay = [pscustomobject]@{ Status='Critical'; Message=('Monitoring state is unreadable; absence of displayed lockouts is not evidence of no lockouts. ' + ($monitoringErrors -join ' ')); IsStale=$true } }
    elseif ($notificationErrors.Count -gt 0) { $healthDisplay = [pscustomobject]@{ Status='Degraded'; Message=('Notification state is unreadable; monitoring state may still be current. ' + ($notificationErrors -join ' ')); IsStale=$healthDisplay.IsStale } }
    $agentTaskStatus = Get-ADLockoutCachedTaskStatus -AgentIsStale $healthDisplay.IsStale
    # The Agent can also run without the scheduled task (started by the dashboard, or with network-only credentials on a computer
    # outside the domain). A healthy heartbeat written by a live Agent process means monitoring is running, whatever the task says.
    $agentRunsOutsideTask = & { try { Test-ADLockoutAgentRunsOutsideTask -Health $health -Status $healthDisplay.Status } catch { $false } }
    if ($agentTaskStatus.State -eq 'Ready' -and -not $agentRunsOutsideTask -and $healthDisplay.Status -in @('Healthy', 'Checking', 'Starting', 'Stale', 'Not started')) {
        $healthDisplay = [pscustomobject]@{ Status='Stopped'; Message='The Agent scheduled task is not running. The lockout list is from the last completed update.'; IsStale=$true }
    }
    $HealthBanner.Text = 'Agent Status: ' + $healthDisplay.Status
    $showTaskMessageInBanner = ($healthDisplay.Status -ne 'Healthy' -or $agentTaskStatus.State -eq 'Disabled')
    $HealthDetail.Text = ($healthDisplay.Message + $(if ($showTaskMessageInBanner) { ' ' + $agentTaskStatus.Message })).Trim()
    $StartAgentButton.Content = switch ($agentTaskStatus.Action) { 'Restart' { 'Restart Monitoring Agent' }; default { 'Start Monitoring Agent' } }
    $StartAgentButton.ToolTip = if ($agentTaskStatus.Message) { $agentTaskStatus.Message } else { $StartAgentButton.Content }
    $StartAgentButton.Background = [Windows.Media.BrushConverter]::new().ConvertFromString('#0067C0')
    $StartAgentButton.Foreground = [Windows.Media.Brushes]::White
    Set-Visibility -Control $StartAgentButton -Visible ($agentTaskStatus.ShowAction -and -not $agentRunsOutsideTask)
    $PdcBanner.Text = if ($healthPdc) { 'PDC: ' + $healthPdc + "`nLast heartbeat: " + $health.LastHeartbeatUtc } else { 'PDC: not known yet' }
    $HealthBorder.Background = switch ($healthDisplay.Status) { 'Healthy' { [Windows.Media.Brushes]::ForestGreen }; 'Degraded' { [Windows.Media.Brushes]::DarkOrange }; 'Critical' { [Windows.Media.Brushes]::DarkRed }; 'Not started' { [Windows.Media.Brushes]::SlateGray }; default { [Windows.Media.Brushes]::SteelBlue } }
    $HealthStatusValue.Text = 'Agent Status: ' + $healthDisplay.Status
    $HealthHeartbeatValue.Text = if ($health) { 'Last Heartbeat: ' + $health.LastHeartbeatUtc } else { 'The monitoring Agent has not been started yet.' }
    $HealthCycleValue.Text = if ($health -and $health.PSObject.Properties['LastSuccessfulCycleUtc'] -and $health.LastSuccessfulCycleUtc) { 'Last Successful Cycle: ' + $health.LastSuccessfulCycleUtc } else { 'Last Successful Cycle: none yet' }
    $HealthPdcValue.Text = if ($healthPdc) { 'Current / Last Known PDC: ' + $healthPdc } else { 'Current / Last Known PDC: not available' }
    $HealthReliabilityValue.Text = if ($health -and $health.PSObject.Properties['ConsecutiveFailures']) { 'Consecutive Failures: ' + $health.ConsecutiveFailures + '; Last Error: ' + $(if ($health.LastError) { $health.LastError } else { 'none' }) } else { 'Consecutive Failures: not yet reported' }
    $HealthScopeValue.Text = if ($health -and $health.PSObject.Properties['ScopeHealth']) { 'Scope Health: ' + ($health.ScopeHealth | ConvertTo-Json -Depth 10 -Compress) } else { 'Scope Health: not yet reported' }
    $HealthProviderValue.Text = if ($health -and $health.PSObject.Properties['NotificationProviderHealth']) { 'Notification Provider Health: ' + ($health.NotificationProviderHealth | ConvertTo-Json -Depth 10 -Compress) } else { 'Notification Provider Health: not yet reported' }
    $HealthVersionValue.Text = if ($health -and $health.PSObject.Properties['AgentVersion']) { 'Agent Version: ' + $health.AgentVersion } else { 'Agent Version: not yet reported' }
    $HealthMessageValue.Text = 'Status detail: ' + $HealthDetail.Text
    if (-not $showTaskMessageInBanner -and (-not $agentTaskStatus.Found -or $agentTaskStatus.Message)) {
        $taskDiagnostic = if ($agentTaskStatus.Error) { $agentTaskStatus.Message + ' Error: ' + $agentTaskStatus.Error } else { $agentTaskStatus.Message }
        $HealthMessageValue.Text += ' Scheduled task: ' + $taskDiagnostic
    }
    $HealthDetailsBox.Text = if ($health) { $health | ConvertTo-Json -Depth 10 } else { 'No Agent health document exists yet.' }
    $historyItems = @(if ($occurrences -and -not $occurrences.PSObject.Properties['ReadError']) { @($occurrences.Items) } else { @() })
    $activeItems = @(if ($currentLockouts -and -not $currentLockouts.PSObject.Properties['ReadError']) { @($currentLockouts.Items) } else { @() })
    $notificationItems = @(if ($notifications -and -not $notifications.PSObject.Properties['ReadError']) { @($notifications.Items) } else { @() })
    $activeIds = @{}; foreach ($activeItem in $activeItems) { $activeIds[$activeItem.OccurrenceId] = $true }
    if ($script:LastUnlockNotifiedOccurrenceId -and -not $activeIds.ContainsKey($script:LastUnlockNotifiedOccurrenceId)) {
        $UnlockStatusText.Text = ''
        $script:LastUnlockNotifiedOccurrenceId = $null
    }
    $monitoringRules = @($consoleState.Configuration.MonitoringRules)
    $refreshNowUtc = [datetime]::UtcNow
    $occurrenceSummaryIndex = Get-ADLockoutOccurrenceSummaryIndex -HistoryItems $historyItems -NowUtc $refreshNowUtc
    $enabledRuleIdSet = Get-ADLockoutEnabledRuleIdSet -MonitoringRules $monitoringRules
    $inScopeActiveItems = @($activeItems | Where-Object { Test-ADLockoutItemInEnabledRuleScope -Item $_ -EnabledRuleIdSet $enabledRuleIdSet })
    $uniqueActiveItems = @(Get-ADLockoutUniqueActiveItems -Items $inScopeActiveItems | Where-Object { -not ($_.PSObject.Properties['OccurrenceId'] -and $_.OccurrenceId -and $script:RecentlyUnlockedOccurrenceIds.ContainsKey($_.OccurrenceId)) })
    try { Show-ADLockoutNewLockNotice -ActiveItems $uniqueActiveItems } catch { }
    $unlockExpiryUtc = $refreshNowUtc.AddMinutes(-5)
    foreach ($staleKey in @($script:RecentlyUnlockedOccurrenceIds.Keys | Where-Object { $script:RecentlyUnlockedOccurrenceIds[$_] -lt $unlockExpiryUtc })) { $script:RecentlyUnlockedOccurrenceIds.Remove($staleKey) }
    $activeRows = @($uniqueActiveItems | ForEach-Object { Get-ADLockoutOperatorRow -Item $_ -SummaryIndex $occurrenceSummaryIndex -ActiveIds $activeIds -MonitoringRules $monitoringRules -Mode 'Active' -LocationCache $script:OperatorRowLocationCache -NowUtc $refreshNowUtc -RecentlyUnlockedOccurrenceIds $script:RecentlyUnlockedOccurrenceIds })
    $historyData = @{ HistoryItems = $historyItems; SummaryIndex = $occurrenceSummaryIndex; ActiveIds = $activeIds; MonitoringRules = $monitoringRules; NowUtc = $refreshNowUtc; NotificationItems = $notificationItems }
    $keepSelectedIds = @{}
    foreach ($selectedRow in @($ActiveGrid.SelectedItems)) { if ($selectedRow -and $selectedRow.RawItem -and $selectedRow.RawItem.PSObject.Properties['OccurrenceId']) { $keepSelectedIds[[string]$selectedRow.RawItem.OccurrenceId] = $true } }
    $ActiveGrid.ItemsSource = $activeRows
    if ($SelectAllActiveBox.IsChecked) { $ActiveGrid.SelectAll() }
    elseif ($keepSelectedIds.Count -gt 0) { foreach ($row in $activeRows) { if ($row.RawItem.PSObject.Properties['OccurrenceId'] -and $keepSelectedIds.ContainsKey([string]$row.RawItem.OccurrenceId)) { [void]$ActiveGrid.SelectedItems.Add($row) } } }
    Set-Visibility -Control $ActiveEmpty -Visible ($activeRows.Count -eq 0)
    Refresh-ADLockoutRulesGrid
    Set-Visibility -Control $DetailsEmpty -Visible ([string]::IsNullOrWhiteSpace($DetailsBox.Text))
    if ($DeferHistory) {
        $script:PendingHistory = $historyData
        $null = $window.Dispatcher.BeginInvoke([Action]{ try { Refresh-ADLockoutConsole -HistoryOnly } catch { Report-ADLockoutConsoleUiError -Operation 'Loading history' -ErrorRecord $_ -StatusControl $RuleStatus } }, [System.Windows.Threading.DispatcherPriority]::Background)
    }
    else {
        $script:PendingHistory = $null
        & $applyHistory $historyData
    }
}

if ($RunScopeSelectorInteractionTest) {
    $automationAction = {
        param($context, $dialog)
        $firstCandidate = @($context.ScopeTree.Items | Where-Object { $_.Tag -and $_.Tag.Name -eq 'T2' } | Select-Object -First 1)[0]
        if ($null -eq $firstCandidate -or $null -eq $firstCandidate.Tag) { throw 'No configured T2 root was returned to the production TreeView.' }
        $firstCandidate.IsExpanded = $true
        $dialog.UpdateLayout()
        $firstCandidate = @($firstCandidate.Items | Where-Object { $_.Tag } | Select-Object -First 1)[0]
        if ($null -eq $firstCandidate -or $null -eq $firstCandidate.Tag) { throw 'Lazy-loaded production TreeView did not return a configured T2 child candidate.' }
        $firstCandidate.IsSelected = $true
        $firstCandidate.Focus()
        $context.AddSelectedButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
        if ($context.SelectionState.Items.Count -ne 1) { throw ('First Add did not commit scope coverage. Status: ' + $context.SelectorStatus.Text) }
        $firstCandidate.IsExpanded = $true
        $dialog.UpdateLayout()
        $childCandidate = @($firstCandidate.Items | Where-Object { $_.Tag } | Select-Object -First 1)[0]
        if ($null -eq $childCandidate -or $null -eq $childCandidate.Tag) { throw 'Lazy-loaded production TreeView did not return a descendant candidate.' }
        $childCandidate.IsSelected = $true
        $childCandidate.Focus()
        $context.AddSelectedButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
        if ($context.SelectionState.Items.Count -ne 1) { throw ('Adding a child covered by the selected parent did not canonicalize. Status: ' + $context.SelectorStatus.Text) }
        $context.SearchBox.Text = $firstCandidate.Tag.Name
        $context.SearchDebounceTimer.Stop()
        Refresh-ADLockoutScopeSelectorTree -Context $context
        $searchCandidate = @($context.ScopeTree.Items | Select-Object -First 1)[0]
        if ($null -eq $searchCandidate -or $null -eq $searchCandidate.Tag) { throw 'Search did not return the actual selected candidate.' }
        $searchCandidate.IsSelected = $true
        $searchCandidate.Focus()
        $context.AddSelectedButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
        if ($context.SelectionState.Items.Count -ne 1) { throw ('Search-result Add did not preserve canonical coverage. Status: ' + $context.SelectorStatus.Text) }
        $context.SearchBox.Text = ''
        $context.SearchDebounceTimer.Stop()
        Refresh-ADLockoutScopeSelectorTree -Context $context
        $secondCandidate = @($context.ScopeTree.Items | Where-Object { $_.Tag -and $_.Tag.Name -eq 'T3' } | Select-Object -First 1)[0]
        if ($null -eq $secondCandidate -or $null -eq $secondCandidate.Tag) { throw 'No configured T3 root was returned to the production TreeView.' }
        $secondCandidate.IsExpanded = $true
        $dialog.UpdateLayout()
        $secondCandidate = @($secondCandidate.Items | Where-Object { $_.Tag } | Select-Object -First 1)[0]
        if ($null -eq $secondCandidate -or $null -eq $secondCandidate.Tag) { throw 'Lazy-loaded production TreeView did not return a configured T3 child candidate.' }
        $secondCandidate.IsSelected = $true
        $secondCandidate.Focus()
        $context.AddSelectedButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
        if ($context.SelectionState.Items.Count -ne 2) { throw ('Second unrelated Add did not retain both coverage scopes. Status: ' + $context.SelectorStatus.Text) }
        $context.ApplyButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    }.GetNewClosure()
    $result = Show-ScopeSelector -InitialScopes @() -AutomationAction $automationAction
    if ($script:ConsoleUiErrors.Count -gt 0) { throw ('Production scope-selector diagnostic: ' + ($script:ConsoleUiErrors -join ' | ')) }
    if (@($result).Count -ne 2) { throw 'Production scope-selector interaction test did not return two applied scopes.' }
    $editorDraft = @(Update-ADLockoutRuleEditorScopesFromDialog -ExistingScopes @() -DialogResult $result)
    if ($editorDraft.Count -ne 2) { throw 'Production Rule Editor draft did not receive both applied scopes.' }
    $reopenAction = {
        param($context, $dialog)
        if ($context.SelectionState.Items.Count -ne 2) { throw 'Reopened selector did not restore both Rule Editor draft scopes.' }
        $temporaryCandidate = @($context.ScopeTree.Items | Where-Object { $_.Tag -and $_.Tag.Name -eq 'T2' } | Select-Object -First 1)[0]
        if ($null -eq $temporaryCandidate -or $null -eq $temporaryCandidate.Tag) { throw 'No temporary candidate was returned for Cancel validation.' }
        $temporaryCandidate.IsSelected = $true
        $temporaryCandidate.Focus()
        $context.AddSelectedButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
        $context.CancelButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    }.GetNewClosure()
    $cancelledResult = Show-ScopeSelector -InitialScopes $editorDraft -AutomationAction $reopenAction
    if ($script:ConsoleUiErrors.Count -gt 0) { throw ('Production scope-selector diagnostic after reopen: ' + ($script:ConsoleUiErrors -join ' | ')) }
    $editorDraftAfterCancel = @(Update-ADLockoutRuleEditorScopesFromDialog -ExistingScopes $editorDraft -DialogResult $cancelledResult)
    if ($editorDraftAfterCancel.Count -ne 2) { throw 'Cancel changed the Rule Editor draft.' }
    Write-Host ('Production scope-selector interaction test: PASS; applied scopes: ' + (@($editorDraft | ForEach-Object { $_.DisplayPath }) -join '; '))
    exit 0
}

$ChangeScopesButton.Add_Click({ try { $ruleEditorState = $window.Tag.RuleEditorState; $result = Show-ScopeSelector -InitialScopes $ruleEditorState.Scopes; if ($RunRuleEditorApplyInteractionTest) { Write-Host ('Rule Editor Apply diagnostic C: dialog result count=' + @($result).Count + '; paths=' + (@($result | ForEach-Object { $_.DisplayPath }) -join '; ')) }; $ruleEditorState.Scopes = @(Update-ADLockoutRuleEditorScopesFromDialog -ExistingScopes $ruleEditorState.Scopes -DialogResult $result); if ($RunRuleEditorApplyInteractionTest) { Write-Host ('Rule Editor Apply diagnostic C2: assigned draft count=' + @($ruleEditorState.Scopes).Count + '; paths=' + (@($ruleEditorState.Scopes | ForEach-Object { $_.DisplayPath }) -join '; ')) }; if ($null -ne $result) { Refresh-RuleEditor -State $ruleEditorState } } catch { Report-ADLockoutConsoleUiError -Operation 'Opening scope browser' -ErrorRecord $_ -StatusControl $RuleStatus } }.GetNewClosure())
function Invoke-ADLockoutProductionRuleEditorApplyInteractionTest {
    $ruleEditorState = $window.Tag.RuleEditorState
    Reset-RuleEditor -State $ruleEditorState
    $beforeDraft = @($ruleEditorState.Scopes)
    Write-Host ('Rule Editor Apply diagnostic A: draft count=' + $beforeDraft.Count)
    $script:ScopeSelectorAutomationAction = {
        param($context, $dialog)
        [void](Add-ADLockoutScopeSelectorAutomationSearchScope -Context $context -Dialog $dialog -SearchText 'Riverside' -ExpectedName 'RIVERSIDE')
        [void](Add-ADLockoutScopeSelectorAutomationSearchScope -Context $context -Dialog $dialog -SearchText 'Essilor' -ExpectedName 'ESSILOR')
        Write-Host ('Rule Editor Apply diagnostic B: dialog coverage count=' + @($context.SelectionState.Items).Count + '; paths=' + (@($context.SelectionState.Items | ForEach-Object { $_.DisplayPath }) -join '; '))
        $context.ApplyButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    }.GetNewClosure()
    $ChangeScopesButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    Write-Host ('Rule Editor Apply diagnostic D: draft count=' + @($ruleEditorState.Scopes).Count + '; paths=' + (@($ruleEditorState.Scopes | ForEach-Object { $_.DisplayPath }) -join '; '))
    Write-Host ('Rule Editor Apply diagnostic E: UI item count=' + $SelectedScopesList.Items.Count + '; summary=' + $ScopeSummary.Text + '; paths=' + (@($SelectedScopesList.Items | ForEach-Object { $_.DisplayPath }) -join '; '))
    if ($script:ConsoleUiErrors.Count -gt 0) { Write-Host ('Rule Editor Apply diagnostic error: ' + ($script:ConsoleUiErrors -join ' | ')) }
    if ($script:ConsoleUiErrors.Count -gt 0) { throw ('Production Rule Editor Apply diagnostic: ' + ($script:ConsoleUiErrors -join ' | ')) }
    if (@($ruleEditorState.Scopes).Count -ne 2) { throw 'Rule Editor draft did not retain both applied scopes through the actual Change Scopes handler.' }
    if ($SelectedScopesList.Items.Count -ne 2 -or $ScopeSummary.Text -eq 'No scopes selected.') { throw 'Rule Editor Monitoring Scopes UI was not refreshed after Apply.' }
    $draftBeforeCancel = @(Copy-ADLockoutMonitoringScopes -Scopes $ruleEditorState.Scopes)
    $script:ScopeSelectorAutomationAction = {
        param($context, $dialog)
        if (@($context.SelectionState.Items).Count -ne 2) { throw 'Reopened dialog did not initialize from the Rule Editor draft.' }
        [void](Add-ADLockoutScopeSelectorAutomationSearchScope -Context $context -Dialog $dialog -SearchText 'Riverside' -ExpectedName 'RIVERSIDE')
        $context.CancelButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    }.GetNewClosure()
    $ChangeScopesButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    if (@($ruleEditorState.Scopes).Count -ne 2 -or (@($ruleEditorState.Scopes | ForEach-Object { $_.ScopeId } | Sort-Object) -join ',') -ne (@($draftBeforeCancel | ForEach-Object { $_.ScopeId } | Sort-Object) -join ',')) { throw 'Cancel changed the actual Rule Editor draft.' }
    $RuleNameBox.Text = 'Production interaction draft save'
    $SaveRuleButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    $rawSavedConfig = Get-Content -LiteralPath (Join-Path $RuntimeRoot 'config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $rawSavedValidation = Test-ADLockoutMonitorConfiguration -Configuration $rawSavedConfig
    Write-Host ('Rule Editor Apply diagnostic raw save: rule count=' + @($rawSavedConfig.MonitoringRules).Count + '; validation=' + $rawSavedValidation.IsValid + '; errors=' + ($rawSavedValidation.Errors -join ' | '))
    $savedConfig = Initialize-ADLockoutConsoleConfiguration -RuntimeRoot $RuntimeRoot -DefaultConfigPath (Join-Path $PSScriptRoot 'Config\config.default.json')
    $savedScopeCount = if (@($savedConfig.MonitoringRules).Count -gt 0) { @($savedConfig.MonitoringRules[0].ScopeIds).Count } else { 0 }
    Write-Host ('Rule Editor Apply diagnostic save: status=' + $RuleStatus.Text + '; saved rule count=' + @($savedConfig.MonitoringRules).Count + '; saved scope count=' + $savedScopeCount)
    if ($script:ConsoleUiErrors.Count -gt 0) { Write-Host ('Rule Editor Apply diagnostic save error: ' + ($script:ConsoleUiErrors -join ' | ')) }
    if (@($savedConfig.MonitoringRules).Count -ne 1 -or @($savedConfig.MonitoringRules[0].ScopeIds).Count -ne 2) { throw 'Save Rule did not persist the already-applied Rule Editor draft.' }
    Write-Host 'Production Rule Editor Apply interaction test: PASS'
    exit 0
}
function Invoke-ADLockoutProductionRuleCrudInteractionTest {
    $ruleEditorState = $window.Tag.RuleEditorState
    $script:ConsoleUiErrors.Clear()
    Reset-RuleEditor -State $ruleEditorState
    Refresh-ADLockoutConsole
    $script:ScopeSelectorAutomationAction = {
        param($context, $dialog)
        [void](Add-ADLockoutScopeSelectorAutomationSearchScope -Context $context -Dialog $dialog -SearchText 'Riverside' -ExpectedName 'RIVERSIDE')
        [void](Add-ADLockoutScopeSelectorAutomationSearchScope -Context $context -Dialog $dialog -SearchText 'Essilor' -ExpectedName 'ESSILOR')
        $context.ApplyButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    }.GetNewClosure()
    $RuleNameBox.Text = 'Rule A'
    $RuleEnabledBox.IsChecked = $true
    $EmailEnabledBox.IsChecked = $true
    $RecipientInputBox.Text = 'rule.a@example.com'
    $AddRecipientButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    $ChangeScopesButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    $SaveRuleButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    $createdRule = @($consoleState.Configuration.MonitoringRules | Select-Object -First 1)[0]
    if ($null -eq $createdRule -or @($consoleState.Configuration.MonitoringRules).Count -ne 1 -or $RulesGrid.Items.Count -ne 1 -or @($createdRule.ScopeIds).Count -ne 2) { throw 'Create did not persist and render exactly one rule with two scopes.' }
    $ruleId = $createdRule.RuleId
    Set-RuleGridSelection -RuleId $null
    $RulesGrid.SelectedItem = @($RulesGrid.Items | Select-Object -First 1)[0]
    if ($ruleEditorState.RuleId -ne $ruleId -or $RuleNameBox.Text -ne 'Rule A' -or @($ruleEditorState.Scopes).Count -ne 2 -or @($ruleEditorState.Recipients).Count -ne 1 -or -not $RuleEnabledBox.IsChecked -or -not $EmailEnabledBox.IsChecked) { throw 'Selecting the real RulesGrid row did not hydrate the exact persisted rule.' }
    $RecipientsList.SelectedItem = @($RecipientsList.Items | Select-Object -First 1)[0]
    $RemoveRecipientButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    $RecipientInputBox.Text = 'rule.a.updated@example.com'
    $AddRecipientButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    $SaveRuleButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    $updatedRule = Get-ADLockoutConsoleRuleById -Configuration $consoleState.Configuration -RuleId $ruleId
    if (@($consoleState.Configuration.MonitoringRules).Count -ne 1 -or $updatedRule.RuleId -ne $ruleId -or @($updatedRule.Recipients)[0] -ne 'rule.a.updated@example.com' -or $RulesGrid.Items.Count -ne 1) { throw 'Update did not retain the same RuleId and single rendered rule.' }
    $RuleEnabledBox.IsChecked = $false
    $SaveRuleButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    $disabledRule = Get-ADLockoutConsoleRuleById -Configuration $consoleState.Configuration -RuleId $ruleId
    if ($disabledRule.Enabled -or @(Get-MonitoringRuleMatch -MonitoringRules @($disabledRule) -ResolvedScopeIds @($disabledRule.ScopeIds[0])).Count -ne 0 -or @($RulesGrid.Items | Select-Object -First 1)[0].Health -ne 'Disabled') { throw 'Disabled rule was not retained and excluded from matching.' }
    $RuleEnabledBox.IsChecked = $true
    $SaveRuleButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    $reEnabledRule = Get-ADLockoutConsoleRuleById -Configuration $consoleState.Configuration -RuleId $ruleId
    if (-not $reEnabledRule.Enabled -or $reEnabledRule.RuleId -ne $ruleId -or @(Get-MonitoringRuleMatch -MonitoringRules @($reEnabledRule) -ResolvedScopeIds @($reEnabledRule.ScopeIds[0])).Count -ne 1) { throw 'Re-enabled rule did not retain its identity and matching behavior.' }
    $RuleNameBox.Text = 'Unpersisted existing edit'
    $CancelRuleButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    if ($RuleNameBox.Text -ne 'Rule A' -or (Get-ADLockoutConsoleRuleById -Configuration $consoleState.Configuration -RuleId $ruleId).Name -ne 'Rule A') { throw 'Cancel did not restore the persisted existing rule.' }
    $RuleNameBox.Text = 'Draft that must not be discarded'
    $script:RuleEditorConfirmationAction = { param($action, $message) if ($action -eq 'Discard unsaved changes?') { return $false }; return $false }
    $NewRuleButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    if ($RuleNameBox.Text -ne 'Draft that must not be discarded' -or $ruleEditorState.RuleId -ne $ruleId) { throw 'Unsaved-change rejection did not retain the existing editor draft.' }
    $script:RuleEditorConfirmationAction = { param($action, $message) return $true }
    $NewRuleButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    $RuleNameBox.Text = 'Unsaved Rule B'
    $CancelRuleButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    if (@($consoleState.Configuration.MonitoringRules).Count -ne 1 -or $ruleEditorState.RuleId -or $RuleNameBox.Text) { throw 'Cancelling a new unsaved rule changed persisted configuration or retained the draft.' }
    $RulesGrid.SelectedItem = @($RulesGrid.Items | Where-Object { $_.RuleId -eq $ruleId } | Select-Object -First 1)[0]
    $historyPath = Join-Path $RuntimeRoot 'occurrences.json'
    $notificationsPath = Join-Path $RuntimeRoot 'notifications.json'
    if (-not (Test-Path -LiteralPath $historyPath) -or -not (Test-Path -LiteralPath $notificationsPath)) { throw 'The external CRUD harness did not provide Agent-owned historical fixtures.' }
    $historyBeforeDelete = Get-Content -LiteralPath $historyPath -Raw
    $notificationsBeforeDelete = Get-Content -LiteralPath $notificationsPath -Raw
    $script:RuleEditorConfirmationAction = { param($action, $message) return $false }
    $DeleteRuleButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    if (@($consoleState.Configuration.MonitoringRules).Count -ne 1) { throw 'Cancelled delete changed configuration.' }
    $script:RuleEditorConfirmationAction = { param($action, $message) return $true }
    $DeleteRuleButton.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    if (@($consoleState.Configuration.MonitoringRules).Count -ne 0 -or $RulesGrid.Items.Count -ne 0 -or $ruleEditorState.RuleId -or $DeleteRuleButton.IsEnabled -or (Get-Content -LiteralPath $historyPath -Raw) -ne $historyBeforeDelete -or (Get-Content -LiteralPath $notificationsPath -Raw) -ne $notificationsBeforeDelete) { throw ('Confirmed delete did not remove only configuration and clear the editor/grid. Rules=' + @($consoleState.Configuration.MonitoringRules).Count + '; Grid=' + $RulesGrid.Items.Count + '; RuleId=' + $ruleEditorState.RuleId + '; DeleteEnabled=' + $DeleteRuleButton.IsEnabled + '; HistoryPreserved=' + ((Get-Content -LiteralPath $historyPath -Raw) -eq $historyBeforeDelete) + '; NotificationsPreserved=' + ((Get-Content -LiteralPath $notificationsPath -Raw) -eq $notificationsBeforeDelete)) }
    if ($script:ConsoleUiErrors.Count -gt 0) { throw ('Production Rule CRUD interaction diagnostics: ' + ($script:ConsoleUiErrors -join ' | ')) }
    Write-Host 'Production Rule CRUD interaction test: PASS'
    exit 0
}
$RemoveScopeButton.Add_Click({ try { $ruleEditorState = $window.Tag.RuleEditorState; if ($SelectedScopesList.SelectedItem) { $scope = $SelectedScopesList.SelectedItem; if (-not $scope.DistinguishedName) { $RuleStatus.Text = 'Unresolved scopes are preserved to prevent accidental monitoring coverage loss. Resolve the PDC connection before removing this scope.'; return }; $id = $scope.ScopeId; $ruleEditorState.Scopes = @($ruleEditorState.Scopes | Where-Object { $_.ScopeId -ne $id }); Refresh-RuleEditor -State $ruleEditorState } } catch { Report-ADLockoutConsoleUiError -Operation 'Removing rule scope' -ErrorRecord $_ -StatusControl $RuleStatus } }.GetNewClosure())
$RuleEnabledBox.Add_Checked({ try { Refresh-RuleEditor -State $ruleEditorState } catch { Report-ADLockoutConsoleUiError -Operation 'Updating rule status' -ErrorRecord $_ -StatusControl $RuleStatus } }.GetNewClosure()); $RuleEnabledBox.Add_Unchecked({ try { Refresh-RuleEditor -State $ruleEditorState } catch { Report-ADLockoutConsoleUiError -Operation 'Updating rule status' -ErrorRecord $_ -StatusControl $RuleStatus } }.GetNewClosure())
$EmailEnabledBox.Add_Checked({ try { Refresh-RuleEditor -State $ruleEditorState } catch { Report-ADLockoutConsoleUiError -Operation 'Updating recipients' -ErrorRecord $_ -StatusControl $RuleStatus } }.GetNewClosure()); $EmailEnabledBox.Add_Unchecked({ try { Refresh-RuleEditor -State $ruleEditorState } catch { Report-ADLockoutConsoleUiError -Operation 'Updating recipients' -ErrorRecord $_ -StatusControl $RuleStatus } }.GetNewClosure())
$ChooseReadServerButton.Add_Click({
    try {
        $seed = if ($ReadServerBox.Text.Trim()) { $ReadServerBox.Text.Trim() } elseif ($script:DirectoryHint) { $script:DirectoryHint } else { $env:USERDNSDOMAIN }
        if (-not $seed) { $RuleStatus.Text = 'Type a domain controller or sign in to an environment first.'; return }
        $RuleStatus.Text = "Looking for domain controllers on $seed..."
        $window.Cursor = [Windows.Input.Cursors]::Wait
        $list = @(Find-SupportToolsDomainControllers -Seed $seed)
        $window.Cursor = $null
        if ($list.Count -eq 0) { $RuleStatus.Text = 'No domain controller found.'; return }
        $pick = if ($list.Count -eq 1) { $list[0] } else { Show-SupportToolsDomainControllerPicker -Items $list -Owner $window }
        if ($pick) { $ReadServerBox.Text = $pick.HostName; $RuleStatus.Text = "Read server set to $($pick.Name) ($($pick.Site)). Save the rule to apply." }
    }
    catch { $window.Cursor = $null; Report-ADLockoutConsoleUiError -Operation 'Choosing the read server' -ErrorRecord $_ -StatusControl $RuleStatus }
})
$AddRecipientButton.Add_Click({ try { $ruleEditorState = $window.Tag.RuleEditorState; $recipient = ConvertTo-NormalizedEmailDestination $RecipientInputBox.Text; if ($ruleEditorState.Recipients -notcontains $recipient) { $ruleEditorState.Recipients += $recipient }; $RecipientInputBox.Clear(); Refresh-RuleEditor -State $ruleEditorState } catch { Report-ADLockoutConsoleUiError -Operation 'Adding recipient' -ErrorRecord $_ -StatusControl $RuleStatus } }.GetNewClosure())
$RemoveRecipientButton.Add_Click({ try { $ruleEditorState = $window.Tag.RuleEditorState; if ($RecipientsList.SelectedItem) { $ruleEditorState.Recipients = @($ruleEditorState.Recipients | Where-Object { $_ -ne $RecipientsList.SelectedItem }); Refresh-RuleEditor -State $ruleEditorState } } catch { Report-ADLockoutConsoleUiError -Operation 'Removing recipient' -ErrorRecord $_ -StatusControl $RuleStatus } }.GetNewClosure())
$NewRuleButton.Add_Click({ try { $ruleEditorState = $window.Tag.RuleEditorState; if (Confirm-ADLockoutRuleEditorDiscard -State $ruleEditorState) { Reset-RuleEditor -State $ruleEditorState; Set-RuleGridSelection -RuleId $null } } catch { Report-ADLockoutConsoleUiError -Operation 'Creating rule draft' -ErrorRecord $_ -StatusControl $RuleStatus } }.GetNewClosure())
$CancelRuleButton.Add_Click({ try { $ruleEditorState = $window.Tag.RuleEditorState; $persistedRule = if ($ruleEditorState.RuleId) { Get-ADLockoutConsoleRuleById -Configuration $consoleState.Configuration -RuleId $ruleEditorState.RuleId } else { $null }; if ($persistedRule) { Load-RuleEditor -Rule $persistedRule -State $ruleEditorState; Set-RuleGridSelection -RuleId $persistedRule.RuleId; $RuleStatus.Text = 'Changes discarded. Persisted rule restored.' } else { Reset-RuleEditor -State $ruleEditorState; Set-RuleGridSelection -RuleId $null; $RuleStatus.Text = 'New rule draft discarded.' } } catch { Report-ADLockoutConsoleUiError -Operation 'Cancelling rule edit' -ErrorRecord $_ -StatusControl $RuleStatus } }.GetNewClosure())
$SaveRuleButton.Add_Click({
    try {
        $ruleEditorState = $window.Tag.RuleEditorState
        if ([string]::IsNullOrWhiteSpace($RuleNameBox.Text)) { throw 'Rule Name is required.' }
        if (@($ruleEditorState.Scopes).Count -lt 1) { throw 'Select at least one monitoring scope.' }
        $ruleEditorState.Scopes = @(Get-NormalizedEditorScopes -Scopes $ruleEditorState.Scopes)
        $recipientList = New-Object System.Collections.Generic.List[string]
        if ($EmailEnabledBox.IsChecked) { foreach ($recipient in @($ruleEditorState.Recipients)) { [void]$recipientList.Add($recipient) } }
        $ruleId = if ($ruleEditorState.RuleId) { $ruleEditorState.RuleId } else { [guid]::NewGuid().ToString().ToLowerInvariant() }
        $rule = [pscustomobject]@{ RuleId=$ruleId; Name=$RuleNameBox.Text.Trim(); Enabled=[bool]$RuleEnabledBox.IsChecked; ScopeIds=@($ruleEditorState.Scopes | ForEach-Object { $_.ScopeId }); ScopeCache=@($ruleEditorState.Scopes); Recipients=$recipientList.ToArray() }
        $readServerText = $ReadServerBox.Text.Trim()
        if ($readServerText) {
            if ($readServerText -notmatch '^(?=.{1,253}$)[A-Za-z0-9]([A-Za-z0-9-]{0,62})(\.[A-Za-z0-9]([A-Za-z0-9-]{0,62}))*$') { throw 'The read server must be a domain controller host name.' }
            $rule | Add-Member -NotePropertyName ReadServer -NotePropertyValue $readServerText -Force
        }
        $stagedConfiguration = $consoleState.Configuration | ConvertTo-Json -Depth 20 | ConvertFrom-Json -ErrorAction Stop
        $existing = @($stagedConfiguration.MonitoringRules | Where-Object { $_.RuleId -ne $rule.RuleId })
        $stagedConfiguration.MonitoringRules = @($existing) + @($rule)
        $consoleState.Configuration = Save-ADLockoutConsoleConfiguration -RuntimeRoot $RuntimeRoot -Configuration $stagedConfiguration
        $savedRule = Get-ADLockoutConsoleRuleById -Configuration $consoleState.Configuration -RuleId $ruleId
        Refresh-ADLockoutConsole; Load-RuleEditor -Rule $savedRule -State $ruleEditorState; Set-RuleGridSelection -RuleId $ruleId; $RuleStatus.Text = 'Rule saved. The Agent reloads configuration on its next cycle.'
    } catch {
        $validationMessages = @('Rule Name is required.','Select at least one monitoring scope.')
        if ($validationMessages -contains $_.Exception.Message) { $RuleStatus.Text = $_.Exception.Message }
        else { Report-ADLockoutConsoleUiError -Operation 'Saving rule' -ErrorRecord $_ -StatusControl $RuleStatus }
    }
}.GetNewClosure())
$DeleteRuleButton.Add_Click({
    try {
        $ruleEditorState = $window.Tag.RuleEditorState
        if ([string]::IsNullOrWhiteSpace($ruleEditorState.RuleId)) { return }
        $persistedRule = Get-ADLockoutConsoleRuleById -Configuration $consoleState.Configuration -RuleId $ruleEditorState.RuleId
        if ($null -eq $persistedRule) { throw 'The selected monitoring rule no longer exists in the current configuration.' }
        $coverage = Get-CoverageText (Get-ScopeCacheForRule -Rule $persistedRule)
        $message = "Delete Monitoring Rule?`n`n$($persistedRule.Name)`n`nMonitoring coverage:`n$coverage`n`nThis removes the rule configuration only. Historical lockout and notification records are not deleted."
        if (-not (Confirm-ADLockoutRuleEditorAction -Action 'Delete Monitoring Rule?' -Message $message)) { $RuleStatus.Text = 'Rule deletion cancelled.'; return }
        $consoleState.Configuration = Remove-ADLockoutConsoleRuleConfiguration -RuntimeRoot $RuntimeRoot -Configuration $consoleState.Configuration -RuleId $persistedRule.RuleId
        Reset-RuleEditor -State $ruleEditorState; Refresh-ADLockoutConsole; Set-RuleGridSelection -RuleId $null; $RuleStatus.Text = 'Rule deleted. Historical lockout and notification records were preserved.'
    }
    catch { Report-ADLockoutConsoleUiError -Operation 'Deleting monitoring rule' -ErrorRecord $_ -StatusControl $RuleStatus }
}.GetNewClosure())
$RulesGrid.Add_SelectionChanged({
    try {
        $ruleEditorState = $window.Tag.RuleEditorState
        if ($ruleEditorUiState.SuppressSelection -or $null -eq $RulesGrid.SelectedValue) { return }
        $selectedRule = Get-ADLockoutConsoleRuleById -Configuration $consoleState.Configuration -RuleId $RulesGrid.SelectedValue.ToString()
        if ($null -eq $selectedRule) { return }
        if ($selectedRule.RuleId -ne $ruleEditorState.RuleId -and -not (Confirm-ADLockoutRuleEditorDiscard -State $ruleEditorState)) { Set-RuleGridSelection -RuleId $ruleEditorState.RuleId; return }
        Load-RuleEditor -Rule $selectedRule -State $ruleEditorState
    }
    catch { Report-ADLockoutConsoleUiError -Operation 'Loading rule editor' -ErrorRecord $_ -StatusControl $RuleStatus }
}.GetNewClosure())
$StartAgentButton.Add_Click({
    try {
        $latestHealth = Get-ADLockoutConsoleDocument -ReadOnly -Path (Join-Path $RuntimeRoot 'agent-health.json') -Validator { param($document) $null -ne $document.PSObject.Properties['Status'] -and $null -ne $document.PSObject.Properties['LastHeartbeatUtc'] }
        $latestHealthDisplay = Get-ADLockoutConsoleHealthDisplay -Health $latestHealth -PollingIntervalSeconds ([int]$consoleState.Configuration.PollingIntervalSeconds)
        $taskStatus = Get-ADLockoutAgentTaskStatus -AgentIsStale $latestHealthDisplay.IsStale
        if ($taskStatus.Action -in @('None', 'Disabled')) { Refresh-ADLockoutConsole; return }
        $restart = ($taskStatus.Action -eq 'Restart')
        $confirmation = if ($taskStatus.PSObject.Properties['TaskMissing'] -and $taskStatus.TaskMissing) { 'The Agent is not registered on this computer yet. This registers a per-user logon task for your Windows account (no administrator needed) and starts the read-only Agent now. Continue?' } elseif ($restart) { 'This stops and restarts the existing AD Lockout Monitor Agent task. Monitoring will be briefly interrupted. Continue?' } elseif ($taskStatus.Action -eq 'Unavailable') { 'The task state could not be inspected. Try to start the existing task? No replacement task will be created.' } else { 'This starts the existing AD Lockout Monitor Agent scheduled task now, instead of waiting for the next logon. Continue?' }
        if (-not (Confirm-ADLockoutAgentTaskStart -Message $confirmation)) { return }
        # A computer outside the domain (for example Full Entra ID on the VPN) has no domain identity: the Agent then starts
        # with the signed-in environment account as a network-only credential (like runas /netonly). Nothing is stored.
        $networkCredential = $null
        try { if (-not (Test-ADLockoutComputerInDomain)) { $networkCredential = Get-RiversideADReadCredential } } catch { }
        if ($networkCredential) {
            $preferredServer = ''
            try { if ($consoleState.Configuration.PSObject.Properties['PreferredDirectoryServer']) { $preferredServer = [string]$consoleState.Configuration.PreferredDirectoryServer } } catch { }
            $networkDomain = if ($preferredServer -match '^[^.]+\.(.+)$') { $Matches[1] } else { '' }
            Stop-ADLockoutMonitorAgentProcess
            Start-ADLockoutMonitorAgentProcess -Credential $networkCredential -Domain $networkDomain
        }
        else {
            try { Start-ADLockoutMonitorAgentTask -Restart:$restart }
            catch {
                if ($_.Exception.HResult -eq -2147024891 -or $_.Exception.Message -match '(?i)access is denied') { Start-ADLockoutMonitorAgentTaskWithUac -Restart:$restart }
                else { throw }
            }
        }
        $RuleStatus.Text = 'Agent start requested. It may take a few seconds to reach Healthy status.'
        Request-ADLockoutTaskStatusRefresh
        Refresh-ADLockoutConsole
    }
    catch {
        Report-ADLockoutConsoleUiError -Operation 'Starting the monitoring Agent task' -ErrorRecord $_ -StatusControl $HealthDetail
        Write-ADLockoutSupportLog -Level Error -Message ('Starting the monitoring Agent failed: ' + $_.Exception.ToString())
        [void][Windows.MessageBox]::Show($window, $_.Exception.Message, 'Monitoring Task Failed', [Windows.MessageBoxButton]::OK, [Windows.MessageBoxImage]::Warning)
    }
}.GetNewClosure())
function Invoke-ADLockoutUnlockSelectedAccountAction {
    $credential = $null
    try {
        if (-not $script:UnlockEnabled) { return }
        $selected = $ActiveGrid.SelectedItem
        if ($null -eq $selected -or $null -eq $selected.RawItem) { $UnlockStatusText.Text = 'Select an active lockout first.'; return }
        $rawItem = $selected.RawItem
        if (-not $rawItem.PSObject.Properties['ObjectGuid'] -or [string]::IsNullOrWhiteSpace($rawItem.ObjectGuid)) { $UnlockStatusText.Text = 'The selected row has no resolvable account identity.'; return }
        $pdc = Get-ADLockoutConsolePdc
        # The AD2 (T2) / AD3 (T3) account already signed in on the dashboard is offered first;
        # the technician still confirms the privileged action and can choose another account.
        $sharedType = switch ($rawItem.Tier) { 'T2' { 'AD2' } 'T3' { 'AD3' } default { $null } }
        $shared = if ($sharedType) { Get-SupportToolsAdminCredential -Type $sharedType } else { $null }
        if ($shared) {
            $useShared = [Windows.MessageBox]::Show($window, "Unlock $($rawItem.SamAccountName) ($($rawItem.Tier)) with the $sharedType account already signed in?`n`n$($shared.UserName)`n`nYes = use it. No = enter another account.", 'Unlock Account', [Windows.MessageBoxButton]::YesNo, [Windows.MessageBoxImage]::Question)
            if ($useShared -eq [Windows.MessageBoxResult]::Yes) { $credential = $shared }
        }
        if ($null -eq $credential) { $credential = Show-UnlockAccountCredentialPrompt -TargetItem $rawItem }
        if ($null -eq $credential) { $UnlockStatusText.Text = 'Unlock cancelled.'; return }
        # The unlock runs on the regional DC registered in the dashboard environment (e.g. Brazil);
        # the monitoring read side stays on the PDC and sees the change after replication.
        $result = Invoke-ADLockoutAccountUnlock -ObjectGuid $rawItem.ObjectGuid -Pdc $pdc -Credential $credential -UnlockServer $script:DirectoryHint
        $unlockServerLabel = if ($result.PSObject.Properties['Server'] -and $result.Server) { $result.Server } else { 'the PDC' }
        $auditResult = if ($result.UnlockSucceeded -and $result.VerifiedUnlocked) { 'Success' } else { 'Failed' }
        Write-ADLockoutUnlockAuditEntry -RuntimeRoot $RuntimeRoot -TargetSamAccountName $rawItem.SamAccountName -TargetObjectGuid $rawItem.ObjectGuid -TargetDistinguishedName $rawItem.DistinguishedName -PerformedByAccount $credential.UserName -ConsoleUser ([Environment]::UserName) -Result $auditResult -ErrorMessage $result.Error -PostUnlockConfirmedUnlocked ([bool]$result.VerifiedUnlocked)
        if ($auditResult -eq 'Success') {
            $UnlockStatusText.Text = "Unlocked and confirmed on ${unlockServerLabel}: $($rawItem.SamAccountName)."
            if ($rawItem.PSObject.Properties['OccurrenceId'] -and $rawItem.OccurrenceId) {
                $script:RecentlyUnlockedOccurrenceIds[$rawItem.OccurrenceId] = [datetime]::UtcNow
                $script:LastUnlockNotifiedOccurrenceId = $rawItem.OccurrenceId
            }
            [void][Windows.MessageBox]::Show($window, "$($rawItem.SamAccountName) was unlocked and confirmed unlocked directly on ${unlockServerLabel}.`n`nIt leaves the Active Lockouts list once the change replicates to the PDC.", 'Unlock Account', [Windows.MessageBoxButton]::OK, [Windows.MessageBoxImage]::Information)
        }
        else {
            $UnlockStatusText.Text = "Unlock did not complete: $($result.Error)"
            [void][Windows.MessageBox]::Show($window, "$($rawItem.SamAccountName) was not unlocked.`n`n$($result.Error)", 'Unlock Account', [Windows.MessageBoxButton]::OK, [Windows.MessageBoxImage]::Warning)
        }
        Refresh-ADLockoutConsole
    }
    catch { Report-ADLockoutConsoleUiError -Operation 'Unlocking account' -ErrorRecord $_ -StatusControl $UnlockStatusText }
    finally { if ($credential) { try { $credential.Password.Dispose() } catch {} } }
}
$UnlockAccountButton.Add_Click({ Invoke-ADLockoutUnlockSelectedAccountAction }.GetNewClosure())
$UnlockContextMenuItem.Add_Click({ Invoke-ADLockoutUnlockSelectedAccountAction }.GetNewClosure())
function Invoke-ADLockoutUnlockSelectedAccountsAction {
    param([object[]]$Items, [switch]$NoConfirm)
    $credentials = @{}
    try {
        if (-not $script:UnlockEnabled) { return }
        $rows = if ($Items) { @($Items | ForEach-Object { [pscustomobject]@{ RawItem = $_ } }) } else { @($ActiveGrid.SelectedItems | Where-Object { $_ -and $_.RawItem }) }
        if ($rows.Count -eq 0) { $UnlockStatusText.Text = 'Select at least one active lockout (or tick Select all).'; return }
        $items = @(); $skipped = @()
        foreach ($row in $rows) {
            $raw = $row.RawItem
            if (-not $raw.PSObject.Properties['ObjectGuid'] -or [string]::IsNullOrWhiteSpace($raw.ObjectGuid)) { $skipped += "$($raw.SamAccountName) (no account identity)"; continue }
            if (-not $raw.PSObject.Properties['Tier'] -or $raw.Tier -notin @('T2', 'T3')) { $skipped += "$($raw.SamAccountName) (tier is not T2/T3)"; continue }
            $items += $raw
        }
        if ($items.Count -eq 0) { $UnlockStatusText.Text = 'None of the selected rows can be unlocked: ' + ($skipped -join '; '); return }
        $pdc = Get-ADLockoutConsolePdc
        # One account per tier: the dashboard AD2 (T2) / AD3 (T3) sign-in, or one prompt per tier.
        foreach ($tier in @($items | ForEach-Object { $_.Tier } | Select-Object -Unique)) {
            $sharedType = if ($tier -eq 'T2') { 'AD2' } else { 'AD3' }
            $credential = Get-SupportToolsAdminCredential -Type $sharedType
            if ($null -eq $credential) { $credential = Show-UnlockAccountCredentialPrompt -TargetItem (@($items | Where-Object { $_.Tier -eq $tier }))[0] }
            if ($null -eq $credential) { $UnlockStatusText.Text = 'Unlock cancelled.'; return }
            $credentials[$tier] = $credential
        }
        $serverLabel = if ($script:DirectoryHint) { $script:DirectoryHint } else { $pdc }
        $names = @($items | ForEach-Object { $_.SamAccountName })
        $preview = ($names | Select-Object -First 15) -join ', '
        if ($names.Count -gt 15) { $preview += ", ... (+$($names.Count - 15) more)" }
        $accountsText = (@($credentials.Keys | Sort-Object | ForEach-Object { "$_ : $($credentials[$_].UserName)" })) -join "`n"
        # The notice button names the accounts and is itself the explicit action; the grid asks first.
        if (-not $NoConfirm) {
            $answer = [Windows.MessageBox]::Show($window, "Unlock $($items.Count) account(s) on ${serverLabel}?`n`n$preview`n`nAccounts used:`n$accountsText", 'Unlock Selected Accounts', [Windows.MessageBoxButton]::YesNo, [Windows.MessageBoxImage]::Question, [Windows.MessageBoxResult]::No)
            if ($answer -ne [Windows.MessageBoxResult]::Yes) { $UnlockStatusText.Text = 'Unlock cancelled.'; return }
        }
        $done = @(); $failed = @(); $index = 0
        foreach ($raw in $items) {
            $index++
            $UnlockStatusText.Text = "Unlocking $index of $($items.Count): $($raw.SamAccountName)..."
            $window.Dispatcher.Invoke([Action] {}, [System.Windows.Threading.DispatcherPriority]::Background)
            $credential = $credentials[$raw.Tier]
            try {
                $result = Invoke-ADLockoutAccountUnlock -ObjectGuid $raw.ObjectGuid -Pdc $pdc -Credential $credential -UnlockServer $script:DirectoryHint
                $auditResult = if ($result.UnlockSucceeded -and $result.VerifiedUnlocked) { 'Success' } else { 'Failed' }
                Write-ADLockoutUnlockAuditEntry -RuntimeRoot $RuntimeRoot -TargetSamAccountName $raw.SamAccountName -TargetObjectGuid $raw.ObjectGuid -TargetDistinguishedName $raw.DistinguishedName -PerformedByAccount $credential.UserName -ConsoleUser ([Environment]::UserName) -Result $auditResult -ErrorMessage $result.Error -PostUnlockConfirmedUnlocked ([bool]$result.VerifiedUnlocked)
                if ($auditResult -eq 'Success') {
                    $done += $raw.SamAccountName
                    if ($raw.PSObject.Properties['OccurrenceId'] -and $raw.OccurrenceId) { $script:RecentlyUnlockedOccurrenceIds[$raw.OccurrenceId] = [datetime]::UtcNow }
                }
                else { $failed += "$($raw.SamAccountName): $($result.Error)" }
            }
            catch { $failed += "$($raw.SamAccountName): $($_.Exception.Message)" }
        }
        $UnlockStatusText.Text = "Unlocked $($done.Count) of $($items.Count) on ${serverLabel}." + $(if ($failed.Count) { " $($failed.Count) failed." })
        $summary = "Unlocked and confirmed on ${serverLabel}: $($done.Count) of $($items.Count)."
        if ($failed.Count) { $summary += "`n`nNot unlocked:`n" + ($failed -join "`n") }
        if ($skipped.Count) { $summary += "`n`nSkipped:`n" + ($skipped -join "`n") }
        if (-not $NoConfirm -or $failed.Count -or $skipped.Count) { [void][Windows.MessageBox]::Show($window, $summary, 'Unlock Selected Accounts', [Windows.MessageBoxButton]::OK, $(if ($failed.Count) { [Windows.MessageBoxImage]::Warning } else { [Windows.MessageBoxImage]::Information })) }
        $SelectAllActiveBox.IsChecked = $false
        Refresh-ADLockoutConsole
    }
    catch { Report-ADLockoutConsoleUiError -Operation 'Unlocking selected accounts' -ErrorRecord $_ -StatusControl $UnlockStatusText }
    finally { foreach ($item in $credentials.Values) { try { $item.Password.Dispose() } catch {} } }
}
$UnlockAllButton.Add_Click({ Invoke-ADLockoutUnlockSelectedAccountsAction }.GetNewClosure())
$SelectAllActiveBox.Add_Checked({ try { $ActiveGrid.SelectAll() } catch {} }.GetNewClosure())
$SelectAllActiveBox.Add_Unchecked({ try { $ActiveGrid.UnselectAll() } catch {} }.GetNewClosure())
$ActiveGrid.Add_PreviewMouseRightButtonDown({
    param($sender, $eventArgs)
    try {
        $hit = $sender.InputHitTest($eventArgs.GetPosition($sender))
        $node = $hit
        while ($node -and -not ($node -is [Windows.Controls.DataGridRow])) { $node = [Windows.Media.VisualTreeHelper]::GetParent($node) }
        if ($node) { $node.IsSelected = $true; $ActiveGrid.SelectedItem = $node.Item }
    }
    catch {}
}.GetNewClosure())
function Invoke-ADLockoutProductionUnlockDialogInteractionTest {
    $script:UnlockEnabled = $true
    Set-Visibility -Control $UnlockAccountButton -Visible $true
    if ($UnlockAccountButton.Visibility -ne [Windows.Visibility]::Visible) { throw 'Unlock button did not become visible when UnlockEnabled is true.' }
    if ($null -eq $UnlockContextMenuItem) { throw 'The Unlock context menu item was not found in the ActiveGrid XAML.' }

    $ActiveGrid.SelectedItem = $null
    $UnlockStatusText.Text = ''
    $UnlockContextMenuItem.RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.MenuItem]::ClickEvent)))
    if ($UnlockStatusText.Text -ne 'Select an active lockout first.') { throw 'The context menu Unlock item did not invoke the same shared unlock action as the button.' }

    $sampleTarget = [pscustomobject]@{ ObjectGuid = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'; SamAccountName = 'testuser'; Tier = 'T2'; DistinguishedName = 'CN=Test User,OU=T2,OU=EL,DC=elcorp,DC=group' }

    $script:UnlockDialogAutomationAction = {
        param($controls, $dialog)
        if ($controls['TargetSummaryText'].Text -notmatch 'testuser') { throw 'Dialog did not display the target account before requesting credentials.' }
        if ($controls['CredentialLabelText'].Text -ne 'Inform your AD2 account') { throw "Credential label did not reflect the T2 target's expected elevated account tier. Got: $($controls['CredentialLabelText'].Text)" }
        $controls['CredentialUsernameBox'].Text = 'ELCORP\AD2_faketech'
        $controls['CredentialPasswordBox'].Password = 'not-a-real-password'
        $controls['CancelUnlockButton'].RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    }.GetNewClosure()
    $cancelResult = Show-UnlockAccountCredentialPrompt -TargetItem $sampleTarget
    if ($null -ne $cancelResult) { throw 'Cancel did not return a null credential.' }

    $script:UnlockDialogAutomationAction = {
        param($controls, $dialog)
        $controls['ConfirmUnlockButton'].RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
        if ($dialog.DialogResult) { throw 'Confirm with empty credential fields incorrectly closed the dialog.' }
        if ([string]::IsNullOrWhiteSpace($controls['UnlockDialogStatus'].Text)) { throw 'Empty credential submission did not show a validation message.' }
        $controls['CredentialUsernameBox'].Text = 'ELCORP\AD2_faketech'
        $controls['CredentialPasswordBox'].Password = 'not-a-real-password'
        $controls['ConfirmUnlockButton'].RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    }.GetNewClosure()
    $confirmResult = Show-UnlockAccountCredentialPrompt -TargetItem $sampleTarget
    if ($null -eq $confirmResult) { throw 'Confirm with valid fields did not return a credential.' }
    if ($confirmResult.UserName -ne 'ELCORP\AD2_faketech') { throw 'Returned credential username does not match what was entered.' }
    if ($confirmResult.Password.Length -eq 0) { throw 'Returned credential has an empty password.' }
    $confirmResult.Password.Dispose()

    $sampleT3Target = [pscustomobject]@{ ObjectGuid = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'; SamAccountName = 'testuser3'; Tier = 'T3'; DistinguishedName = 'CN=Test User3,OU=T3,OU=EL,DC=elcorp,DC=group' }
    $script:UnlockDialogAutomationAction = {
        param($controls, $dialog)
        if ($controls['CredentialLabelText'].Text -ne 'Inform your AD3 account') { throw "Credential label did not reflect the T3 target's expected elevated account tier. Got: $($controls['CredentialLabelText'].Text)" }
        $controls['CancelUnlockButton'].RaiseEvent((New-Object Windows.RoutedEventArgs([Windows.Controls.Primitives.ButtonBase]::ClickEvent)))
    }.GetNewClosure()
    [void](Show-UnlockAccountCredentialPrompt -TargetItem $sampleT3Target)

    $script:UnlockEnabled = $false
    Set-Visibility -Control $UnlockAccountButton -Visible $false
    if ($UnlockAccountButton.Visibility -eq [Windows.Visibility]::Visible) { throw 'Unlock button remained visible after UnlockEnabled was turned off.' }

    if ($script:ConsoleUiErrors.Count -gt 0) { throw ('Production unlock dialog diagnostic: ' + ($script:ConsoleUiErrors -join ' | ')) }
    Write-Host 'Production unlock dialog interaction test: PASS'
    exit 0
}
$ActiveGrid.Add_SelectionChanged({ try { if ($ActiveGrid.SelectedItem) { $DetailsBox.Text = $ActiveGrid.SelectedItem.RawItem | ConvertTo-Json -Depth 10; Set-Visibility -Control $DetailsEmpty -Visible $false } } catch { Report-ADLockoutConsoleUiError -Operation 'Displaying active lockout details' -ErrorRecord $_ -StatusControl $RuleStatus } }.GetNewClosure())
$HistoryGrid.Add_SelectionChanged({ try { if ($HistoryGrid.SelectedItem) { $DetailsBox.Text = $HistoryGrid.SelectedItem.RawItem | ConvertTo-Json -Depth 10; Set-Visibility -Control $DetailsEmpty -Visible $false } } catch { Report-ADLockoutConsoleUiError -Operation 'Displaying lockout history details' -ErrorRecord $_ -StatusControl $RuleStatus } }.GetNewClosure())
$window.Add_ContentRendered({ try { $ruleEditorState = $window.Tag.RuleEditorState; Reset-RuleEditor -State $ruleEditorState; Refresh-ADLockoutConsole -DeferHistory } catch { Report-ADLockoutConsoleUiError -Operation 'Initializing Console' -ErrorRecord $_ -StatusControl $RuleStatus } }.GetNewClosure())
$window.Add_Closing({
    param($sender, $eventArgs)
    try { $ruleEditorState = $window.Tag.RuleEditorState; if ((Test-RuleEditorHasUnsavedChanges -State $ruleEditorState) -and -not (Confirm-ADLockoutRuleEditorDiscard -State $ruleEditorState)) { $eventArgs.Cancel = $true } }
    catch { Report-ADLockoutConsoleUiError -Operation 'Closing Console' -ErrorRecord $_ -StatusControl $RuleStatus; $eventArgs.Cancel = $true }
}.GetNewClosure())
$timer = New-Object Windows.Threading.DispatcherTimer; $timer.Interval = [timespan]::FromSeconds(10); $timer.Add_Tick({ try { Refresh-ADLockoutConsole } catch { Report-ADLockoutConsoleUiError -Operation 'Refreshing Console status' -ErrorRecord $_ -StatusControl $RuleStatus } }.GetNewClosure()); $timer.Start(); $window.Add_Closed({ $timer.Stop() }.GetNewClosure())
if ($RunRuleEditorApplyInteractionTest) { Invoke-ADLockoutProductionRuleEditorApplyInteractionTest }
if ($RunRuleCrudInteractionTest) { Invoke-ADLockoutProductionRuleCrudInteractionTest }
if ($RunUnlockDialogInteractionTest) { Invoke-ADLockoutProductionUnlockDialogInteractionTest }

Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'Core\SupportTools.Version.psm1') -ErrorAction Stop
$versionBar = Add-SupportToolsVersionBar -Window $window -Root (Split-Path -Parent $PSScriptRoot) -Tool 'ADLockoutMonitor'
$window.ShowDialog() | Out-Null

