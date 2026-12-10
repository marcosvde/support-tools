[CmdletBinding()]
param([string]$ProjectRoot)
if ([string]::IsNullOrWhiteSpace($ProjectRoot)) { $ProjectRoot = Split-Path -Parent $PSScriptRoot }

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
Import-Module (Join-Path $projectRoot 'Modules\ADLockoutMonitor.Core.psm1') -Force
Import-Module (Join-Path $projectRoot 'Modules\ADLockoutMonitor.Wpf.psm1') -Force
Import-Module (Join-Path $projectRoot 'Modules\ADLockoutMonitor.Console.psm1') -Force

$script:Passed = 0
$script:Failed = 0
function Assert-True {
    param([bool]$Condition, [string]$Message)
    if ($Condition) { $script:Passed++; return }
    $script:Failed++
    throw "Assertion failed: $Message"
}
function Assert-Throws {
    param([scriptblock]$ScriptBlock, [string]$Message)
    try { & $ScriptBlock } catch { $script:Passed++; return }
    $script:Failed++
    throw "Expected throw: $Message"
}

try {
    [xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"><Grid><TreeView Name="ScopeTree"/><ListBox Name="SelectedScopesList"/><TextBlock Name="SelectorStatus"/><Button Name="AddSelectedButton"/><Button Name="RemoveSelectedButton"/><Button Name="ApplyButton"/><Button Name="CancelButton"/></Grid></Window>
'@
    $reader = New-Object System.Xml.XmlNodeReader $xaml
    $window = [Windows.Markup.XamlReader]::Load($reader)
    $requiredNames = @('ScopeTree','SelectedScopesList','SelectorStatus','AddSelectedButton','RemoveSelectedButton','ApplyButton','CancelButton')
    $controls = Get-ADLockoutRequiredWpfControls -Window $window -Names $requiredNames
    Assert-True ($controls.Count -eq $requiredNames.Count) 'All required dialog controls resolve before handler registration'
    Assert-Throws { Get-ADLockoutRequiredWpfControls -Window $window -Names @('ScopeTree','MissingControl') } 'Missing required dialog control fails before ShowDialog'

    $scopeA = [pscustomobject]@{ ScopeId='11111111-1111-1111-1111-111111111111'; Name='RIVERSIDE'; DistinguishedName='OU=RIVERSIDE,OU=CA,OU=T2,DC=example,DC=com'; DisplayPath='T2 / CA / RIVERSIDE' }
    $scopeB = [pscustomobject]@{ ScopeId='22222222-2222-2222-2222-222222222222'; Name='SLR'; DistinguishedName='OU=SLR,OU=CA,OU=T2,DC=example,DC=com'; DisplayPath='T2 / CA / SLR' }
    $state = [pscustomobject]@{ Items = @(); Applied = $null; Cancelled = $false }
    $scopeTree = $controls['ScopeTree']
    $selectedScopesList = $controls['SelectedScopesList']
    $selectorStatus = $controls['SelectorStatus']
    [void]$scopeTree.Items.Add((New-Object Windows.Controls.TreeViewItem -Property @{ Tag = $scopeA; Header = $scopeA.Name }))
    $refresh = { $selectedScopesList.ItemsSource = @($state.Items) }.GetNewClosure()
    $addCoverage = {
        param($scope)
        try {
            if ($scopeTree.Items.Count -lt 1) { throw 'ScopeTree control was not available to the captured handler.' }
            $state.Items = @(Add-ADLockoutMonitoringScopeCoverage -ExistingScopes $state.Items -Scope $scope)
            & $refresh
            $selectorStatus.Text = 'Coverage added.'
        }
        catch { throw }
    }.GetNewClosure()
    $removeCoverage = {
        param([string]$scopeId)
        $state.Items = @(Remove-ADLockoutMonitoringScopeCoverage -ExistingScopes $state.Items -ScopeId $scopeId)
        & $refresh
    }.GetNewClosure()
    $applyCoverage = { $state.Applied = @(Copy-ADLockoutMonitoringScopes -Scopes $state.Items) }.GetNewClosure()
    $cancelCoverage = { $state.Cancelled = $true }.GetNewClosure()

    & $addCoverage $scopeA
    Assert-True ($state.Items.Count -eq 1 -and $selectedScopesList.Items.Count -eq 1) 'Captured Add handler retains ScopeTree and selected coverage control references safely'
    & $addCoverage $scopeB
    Assert-True ($state.Items.Count -eq 2 -and $selectedScopesList.Items.Count -eq 2) 'Repeated Add handler accumulates multiple scopes'
    & $applyCoverage
    Assert-True ($state.Applied.Count -eq 2) 'Captured Apply handler transfers all selected scopes'
    & $removeCoverage $scopeB.ScopeId
    Assert-True ($state.Items.Count -eq 1 -and $state.Applied.Count -eq 2) 'Working coverage changes after Apply do not mutate the applied copy'
    & $cancelCoverage
    Assert-True ($state.Cancelled -and $state.Applied.Count -eq 2) 'Cancel marker does not mutate the applied draft copy'
    Assert-True ((Get-ADLockoutOperatorUiErrorMessage -Operation 'Adding selected scope') -notmatch 'Exception|StackTrace') 'Operator error boundary is concise and does not expose a stack trace'
    $consoleSource = Get-Content -LiteralPath (Join-Path $projectRoot 'ADLockoutMonitor_Console.ps1') -Raw
    $tokens = $null; $parseErrors = $null
    $consoleAst = [System.Management.Automation.Language.Parser]::ParseInput($consoleSource, [ref]$tokens, [ref]$parseErrors)
    Assert-True ($parseErrors.Count -eq 0) 'Production Console parses in Windows PowerShell 5.1'
    $xamlAssignment = $consoleAst.Find({ param($node) $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -eq '[xml]$xaml' }, $true)
    $xamlLiteral = $xamlAssignment.Right.Find({ param($node) $node -is [System.Management.Automation.Language.StringConstantExpressionAst] }, $true)
    [xml]$productionXaml = $xamlLiteral.Value
    $productionReader = New-Object System.Xml.XmlNodeReader $productionXaml
    $productionWindow = [Windows.Markup.XamlReader]::Load($productionReader)
    $productionControls = Get-ADLockoutRequiredWpfControls -Window $productionWindow -Names @('HealthBanner','HealthDetail','HealthMessageValue','StartAgentButton')
    $refreshAst = $consoleAst.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Refresh-ADLockoutConsole' }, $true)
    $presentationStatements = @($refreshAst.Body.EndBlock.Statements | Where-Object { $_.Extent.Text -match '^\$(agentTaskStatus|agentRunsOutsideTask|showTaskMessageInBanner|HealthBanner|HealthDetail|HealthMessageValue|StartAgentButton)\b|^if \(\$agentTaskStatus\.State -eq ''Ready''|^Set-Visibility -Control \$StartAgentButton|\$HealthMessageValue\.Text \+=' })
    $presentationScript = [scriptblock]::Create(($presentationStatements.Extent.Text -join "`n"))
    $StartAgentButton = $productionControls['StartAgentButton']
    $HealthDetail = $productionControls['HealthDetail']
    $HealthBanner = $productionControls['HealthBanner']
    $HealthMessageValue = $productionControls['HealthMessageValue']
    & (Get-Module ADLockoutMonitor.Console) {
        param($Presentation, $StartAgentButton, $HealthDetail, $HealthMessageValue)
        function Set-Visibility { param($Control, [bool]$Visible) $Control.Visibility = if ($Visible) { 'Visible' } else { 'Collapsed' } }
        function Get-ScheduledTask { throw 'Access denied' }
        $healthDisplay = [pscustomobject]@{ Status='Stale'; IsStale=$true; Message='Agent heartbeat is stale.' }
        & $Presentation
    } $presentationScript $StartAgentButton $HealthDetail $HealthMessageValue
    Assert-True ($StartAgentButton.Visibility -eq 'Visible') 'Production recovery button remains visible when task inspection fails'
    Assert-True ($StartAgentButton.Content -eq 'Start Monitoring Agent') 'Unavailable task offers a start attempt'
    Assert-True ($HealthDetail.Text -match 'missing or inaccessible') 'Banner explains missing task or access boundary'
    Assert-True ($StartAgentButton.Background.Color.ToString() -eq '#FF0067C0') 'Production recovery button is blue'
    & (Get-Module ADLockoutMonitor.Console) {
        param($Presentation, $StartAgentButton, $HealthDetail, $HealthMessageValue)
        function Set-Visibility { param($Control, [bool]$Visible) $Control.Visibility = if ($Visible) { 'Visible' } else { 'Collapsed' } }
        function Get-ScheduledTask { throw 'Access denied' }
        $healthDisplay = [pscustomobject]@{ Status='Healthy'; IsStale=$false; Message='PDC monitoring completed successfully.' }
        & $Presentation
    } $presentationScript $StartAgentButton $HealthDetail $HealthMessageValue
    Assert-True ($StartAgentButton.Visibility -eq 'Collapsed') 'Fresh healthy heartbeat does not show a recovery action merely because task inspection is denied'
    Assert-True ($HealthDetail.Text -notmatch 'could not be inspected') 'Healthy banner excludes task-inspection warning'
    Assert-True ($HealthMessageValue.Text -match 'Scheduled task:.*Access denied') 'Agent Health retains task-inspection diagnostics'
    & (Get-Module ADLockoutMonitor.Console) {
        param($Presentation, $StartAgentButton, $HealthDetail, $HealthMessageValue)
        function Set-Visibility { param($Control, [bool]$Visible) $Control.Visibility = if ($Visible) { 'Visible' } else { 'Collapsed' } }
        function Get-ScheduledTask { return [pscustomobject]@{ State='Ready' } }
        $healthDisplay = [pscustomobject]@{ Status='Checking'; IsStale=$false; Message='Verification in progress: Querying lockouts.' }
        & $Presentation
    } $presentationScript $StartAgentButton $HealthDetail $HealthMessageValue
    Assert-True ($StartAgentButton.Visibility -eq 'Visible' -and $StartAgentButton.Content -eq 'Start Monitoring Agent') 'Production button offers start for a ready task'
    Assert-True ($HealthBanner.Text -eq 'Agent Status: Stopped' -and $HealthDetail.Text -notmatch 'in progress') 'A ready task overrides leftover checking progress in the banner'
    & (Get-Module ADLockoutMonitor.Console) {
        param($Presentation, $StartAgentButton, $HealthDetail, $HealthMessageValue)
        function Set-Visibility { param($Control, [bool]$Visible) $Control.Visibility = if ($Visible) { 'Visible' } else { 'Collapsed' } }
        function Get-ScheduledTask { return [pscustomobject]@{ State='Running' } }
        $healthDisplay = [pscustomobject]@{ Status='Stale'; IsStale=$true; Message='Agent heartbeat is stale.' }
        & $Presentation
    } $presentationScript $StartAgentButton $HealthDetail $HealthMessageValue
    Assert-True ($StartAgentButton.Visibility -eq 'Visible' -and $StartAgentButton.Content -eq 'Restart Monitoring Agent') 'Production button offers restart for a stale running task'
    & (Get-Module ADLockoutMonitor.Console) {
        param($Presentation, $StartAgentButton, $HealthDetail, $HealthMessageValue)
        function Set-Visibility { param($Control, [bool]$Visible) $Control.Visibility = if ($Visible) { 'Visible' } else { 'Collapsed' } }
        function Get-ScheduledTask { return [pscustomobject]@{ State='Running' } }
        $now = [datetime]::UtcNow
        $health = [pscustomobject]@{
            Status='Healthy'; Message='PDC monitoring completed successfully.'; LastHeartbeatUtc=$now.AddSeconds(-179).ToString('o')
            CycleInProgress=[pscustomobject]@{ StartedUtc=$now.AddSeconds(-119).ToString('o'); Stage='Querying lockouts' }
        }
        $healthDisplay = Get-ADLockoutConsoleHealthDisplay -Health $health -NowUtc $now
        & $Presentation
    } $presentationScript $StartAgentButton $HealthDetail $HealthMessageValue
    Assert-True ($HealthBanner.Text -eq 'Agent Status: Healthy' -and $HealthDetail.Text -match 'Last completed check: Healthy.*Querying lockouts' -and $StartAgentButton.Visibility -eq 'Collapsed') 'A routine running check retains the last result, shows progress, and does not offer a premature restart'
    & (Get-Module ADLockoutMonitor.Console) {
        param($Presentation, $StartAgentButton, $HealthDetail, $HealthMessageValue)
        function Set-Visibility { param($Control, [bool]$Visible) $Control.Visibility = if ($Visible) { 'Visible' } else { 'Collapsed' } }
        function Get-ScheduledTask { return [pscustomobject]@{ State='Ready' } }
        $health = [pscustomobject]@{ Status='Healthy'; Message='PDC monitoring completed successfully.'; LastHeartbeatUtc=[datetime]::UtcNow.ToString('o'); ProcessId=$PID }
        $healthDisplay = [pscustomobject]@{ Status='Healthy'; IsStale=$false; Message='PDC monitoring completed successfully.' }
        & $Presentation
    } $presentationScript $StartAgentButton $HealthDetail $HealthMessageValue
    Assert-True ($HealthBanner.Text -eq 'Agent Status: Healthy' -and $StartAgentButton.Visibility -eq 'Collapsed') 'An Agent running outside the scheduled task (dashboard or network-only start) with a healthy heartbeat must not be shown as Stopped'
    & (Get-Module ADLockoutMonitor.Console) {
        param($Presentation, $StartAgentButton, $HealthDetail, $HealthMessageValue)
        function Set-Visibility { param($Control, [bool]$Visible) $Control.Visibility = if ($Visible) { 'Visible' } else { 'Collapsed' } }
        function Get-ScheduledTask { return [pscustomobject]@{ State='Ready' } }
        $health = [pscustomobject]@{ Status='Healthy'; Message='x'; LastHeartbeatUtc=[datetime]::UtcNow.ToString('o'); ProcessId=2147000000 }
        $healthDisplay = [pscustomobject]@{ Status='Healthy'; IsStale=$false; Message='PDC monitoring completed successfully.' }
        & $Presentation
    } $presentationScript $StartAgentButton $HealthDetail $HealthMessageValue
    Assert-True ($HealthBanner.Text -eq 'Agent Status: Stopped' -and $StartAgentButton.Visibility -eq 'Visible') 'A healthy heartbeat whose process no longer exists and a ready task is still shown as Stopped'
    $productionWindow.Close()
    Assert-True ($consoleSource -notmatch 'Write-Error') 'Console UI error boundary does not emit technical exceptions to the user-visible PowerShell error stream'
    Assert-True ($consoleSource -match 'LastKnownPdc') 'Console uses the retained PDC when current discovery is unavailable'
}
catch {
    Write-Error $_
}
finally {
    Write-Host ('Passed: {0}; Failed: {1}' -f $script:Passed, $script:Failed)
}

if ($script:Failed -gt 0) { exit 1 }
