[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
Add-Type -TypeDefinition @'
using System.Collections.Generic;
public static class GraphSessionTestMessageBox {
    public static List<string> Messages = new List<string>();
    public static void Show(string message) { Messages.Add(message); }
    public static void Show(string message, string title, string buttons, string icon) { Messages.Add(message); }
    public static void Show(object owner, string message, string title, string buttons, string icon) { Messages.Add(message); }
}
'@

$root = Split-Path -Parent $PSScriptRoot
$ToolRoot = $root
$supportToolsRoot = $root
$module = Import-Module (Join-Path $root 'Core\SupportTools.Graph.psm1') -Force -PassThru
$probe = @{
    Context = $null; Connections = 0; Disconnects = 0; RequestedScopes = @()
    ConnectError = $false; ContextError = $false; DisconnectError = $false
    EmptyContext = $false; IncompleteContext = $false; ContextScope = $null
}
& $module {
    param($State)
    $script:probe = $State
    function script:Get-MgContext {
        [CmdletBinding()] param()
        if ($script:probe.ContextError) { throw 'Mock context failure.' }
        return $script:probe.Context
    }
    function script:Connect-MgGraph {
        [CmdletBinding()]
        param([string[]]$Scopes, [string]$ContextScope, [switch]$NoWelcome)
        $script:probe.Connections++
        $script:probe.RequestedScopes = @($Scopes)
        $script:probe.ContextScope = $ContextScope
        if ($script:probe.ConnectError) { throw 'Mock login cancelled.' }
        $script:probe.Context = if ($script:probe.EmptyContext) { $null } else {
            [pscustomobject]@{
                Account = 'test'
                Scopes = if ($script:probe.IncompleteContext) { @('User.Read') } else { @($Scopes) }
            }
        }
    }
    function script:Disconnect-MgGraph {
        [CmdletBinding()] param()
        $script:probe.Disconnects++
        if ($script:probe.DisconnectError) { throw 'Mock logout failure.' }
        $script:probe.Context = $null
    }
} $probe

$script:assertions = 0
function Assert-Test {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
    $script:assertions++
}
function Assert-Throws {
    param([scriptblock]$Action, [string]$Pattern)
    $failure = $null
    try { & $Action | Out-Null } catch { $failure = $_ }
    Assert-Test ($null -ne $failure -and $failure.Exception.Message -match $Pattern) "Expected failure: $Pattern"
}
function Reset-Probe {
    $probe.Context = $null
    $probe.Connections = 0
    $probe.Disconnects = 0
    $probe.RequestedScopes = @()
    $probe.ContextScope = $null
    foreach ($key in @('ConnectError', 'ContextError', 'DisconnectError', 'EmptyContext', 'IncompleteContext')) {
        $probe[$key] = $false
    }
}

$bothScopes = @('Device.Read.All', 'DeviceManagementManagedDevices.Read.All')
try {
    $tokens = $null
    $errors = $null
    [Management.Automation.Language.Parser]::ParseFile($module.Path, [ref]$tokens, [ref]$errors) | Out-Null
    Assert-Test ($errors.Count -eq 0) 'Graph module must parse.'

    $probe.Context = [pscustomobject]@{ Account = 'test'; Scopes = @('device.read.all', 'User.Read') }
    Connect-SupportToolsGraphSession -Scopes @('Device.Read.All') | Out-Null
    Assert-Test ($probe.Connections -eq 0) 'A sufficient cached context must not reconnect (case insensitive).'

    Connect-SupportToolsGraphSession -Scopes $bothScopes | Out-Null
    Assert-Test ($probe.Connections -eq 1) 'Adding a missing permission must connect once.'
    Assert-Test ($probe.RequestedScopes -icontains 'User.Read') 'Adding permissions must retain existing scopes.'
    Assert-Test (@($probe.RequestedScopes | Where-Object { $_ -ieq 'Device.Read.All' }).Count -eq 1) 'Scope union must not contain duplicates.'
    Assert-Test ($probe.ContextScope -eq 'CurrentUser') 'Authentication must use the current-user SDK cache.'
    Connect-SupportToolsGraphSession -Scopes @('Device.Read.All') | Out-Null
    Assert-Test ($probe.Connections -eq 1) 'A narrower tool must reuse the expanded context.'

    foreach ($case in @(
        @{ Flag = 'ConnectError'; Pattern = 'Mock login cancelled' },
        @{ Flag = 'ContextError'; Pattern = 'Mock context failure' },
        @{ Flag = 'EmptyContext'; Pattern = 'without a usable context' },
        @{ Flag = 'IncompleteContext'; Pattern = 'all required permissions' }
    )) {
        Reset-Probe
        $probe[$case.Flag] = $true
        Assert-Throws { Connect-SupportToolsGraphSession -Scopes $bothScopes } $case.Pattern
    }
    Reset-Probe
    $probe.DisconnectError = $true
    Assert-Throws { Disconnect-SupportToolsGraphSession } 'Mock logout failure'

    $script:uiProbe = @{ Clears = 0; Errors = 0 }
    function Import-RequiredGraphModules { }
    # Module-local window/runspace ownership is exercised by Invoke-PrinterAuthenticationTests.
    function Invoke-PrinterGraphSignIn { param($Owner,$Scopes,$GraphModulePath) Connect-SupportToolsGraphSession -Scopes $Scopes }
    function Invoke-SupportToolsGraphSignIn { param($Owner,$Scopes,$GraphModulePath) Connect-SupportToolsGraphSession -Scopes $Scopes }
    function Clear-RiversideADCredential { $script:uiProbe.Clears++ }
    function Update-SessionStatusText { }
    function Update-SessionLabels { }
    function Set-Status { param($Text, $Color) }
    function Set-FooterStatus { param($Text) }
    function Write-Log { param($Text, $Level) }
    function Set-Busy { param([bool]$Busy) $global:IsBusy = $Busy }
    $script:PrinterWindowClosed = $false
    $script:PrinterGraphSignInActive = $false
    $global:IsBusy = $false
    function Write-ModuleError { param($ErrorRecord, $Operation) $script:uiProbe.Errors++; return $ErrorRecord.Exception.Message }
    function Write-LapsError { param($ErrorRecord, $Operation) $script:uiProbe.Errors++; return $ErrorRecord.Exception.Message }
    function Write-RemoveAppsError { param($ErrorRecord, $Operation) $script:uiProbe.Errors++; return $ErrorRecord.Exception.Message }
    $tools = @(
        'LAPSLookup\LAPSLookup_GUI.ps1',
        'ScreenConnect\InstallScreenConnect_GUI.ps1',
        'EmployeePortal\EmployeePortal_GUI.ps1',
        'GlobalProtect\UpdateGlobalProtectPortal_GUI.ps1',
        'Labzilla\InstallLabzilla_GUI.ps1',
        'RemoveApps\RemoveApps_GUI.ps1',
        'PrinterManagement\PrinterManagement_Remote_GUI.ps1'
    )
    foreach ($relative in $tools) {
        $path = Join-Path $root $relative
        $ast = [Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
        Assert-Test ($errors.Count -eq 0) "$relative must parse."
        $functions = $ast.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] }, $false)
        foreach ($name in @('Connect-GraphSession', 'Ensure-GraphScopes', 'Disconnect-PrinterGraphSession')) {
            $definition = @($functions | Where-Object { $_.Name -eq $name })
            if ($definition.Count) { . ([scriptblock]::Create($definition[0].Extent.Text)) }
            elseif ($name -eq 'Connect-GraphSession') { throw "Missing $name in $relative" }
        }
        Reset-Probe
        Connect-GraphSession
        if ($relative -notmatch '^LAPSLookup\\') {
            Ensure-GraphScopes -Scopes @('DeviceManagementManagedDevices.Read.All')
            Assert-Test ($probe.RequestedScopes.Count -eq 2 -and $probe.RequestedScopes -icontains 'Device.Read.All' -and $probe.RequestedScopes -icontains 'DeviceManagementManagedDevices.Read.All') "$relative must request exactly its two lookup permissions at initial sign-in."
        } else {
            Assert-Test ($probe.RequestedScopes.Count -eq 1 -and $probe.RequestedScopes[0] -eq 'Device.Read.All') 'LAPSLookup must not request unused Intune permissions.'
        }
        Assert-Test ($probe.Connections -eq 1) "$relative must connect only once for its lookup scopes."
        Connect-GraphSession
        Assert-Test ($probe.Connections -eq 1) "$relative must reuse a sufficient session."

        $importFunction = @($functions | Where-Object { $_.Name -eq 'Import-RequiredGraphModules' })[0]
        Assert-Test ($importFunction.Extent.Text -notmatch 'DisableWamLogin|Set-MgGraphOption') "$relative must not override broker configuration."

        if ($relative -match '^LAPSLookup\\') {
            # LAPS reuses the sign-ins made in the dashboard bar; it keeps no login/logout buttons.
            foreach ($button in @('LoginAD2Button', 'LoginAD3Button', 'ConnectGraphButton', 'ClearSessionsButton', 'DisconnectGraphButton')) {
                Assert-Test ($ast.Extent.Text -notmatch [regex]::Escape($button)) "$relative must not repeat the $button sign-in managed by the dashboard."
            }
            Assert-Test ($ast.Extent.Text -match 'Get-SupportToolsAdminCredential -Type AD2') "$relative must take over the AD2 account signed in from the dashboard."
            "PASS: $relative session reuse; sign-ins managed by the dashboard."
            continue
        }
        $handlers = @{}
        foreach ($button in @('ClearSessionsButton', 'DisconnectGraphButton')) {
            $statement = @($ast.EndBlock.Statements | Where-Object { $_.Extent.Text.StartsWith("`$$button.Add_Click(") })
            Assert-Test ($statement.Count -eq 1) "$relative must wire $button once."
            $text = $statement[0].PipelineElements[0].Expression.Arguments[0].ScriptBlock.Extent.Text
            $body = $text.Substring(1, $text.Length - 2).Replace('[System.Windows.MessageBox]::Show', '[GraphSessionTestMessageBox]::Show')
            $handlers[$button] = [scriptblock]::Create($body)
        }
        $global:CredsAD2 = 'test'
        $global:CredsAD3 = 'test'
        $global:GraphConnected = $true
        $global:GraphUser = 'test'
        $script:uiProbe.Clears = 0
        & $handlers.ClearSessionsButton | Out-Null
        Assert-Test ($script:uiProbe.Clears -eq 1 -and $null -eq $global:CredsAD2 -and $null -eq $global:CredsAD3) "$relative must clear AD credentials."
        Assert-Test ($probe.Disconnects -eq 0 -and $global:GraphConnected -and $global:GraphUser -eq 'test') "$relative AD clear must retain Azure."

        $probe.DisconnectError = $true
        $script:uiProbe.Errors = 0
        [GraphSessionTestMessageBox]::Messages.Clear()
        & $handlers.DisconnectGraphButton | Out-Null
        Assert-Test ($script:uiProbe.Errors -eq 1 -and [GraphSessionTestMessageBox]::Messages.Count -eq 1) "$relative must log and show logout errors."
        Assert-Test ($global:GraphConnected -and $global:GraphUser -eq 'test') "$relative must not claim logout succeeded after failure."
        $probe.DisconnectError = $false
        & $handlers.DisconnectGraphButton | Out-Null
        Assert-Test ($probe.Disconnects -eq 2 -and -not $global:GraphConnected -and $null -eq $global:GraphUser) "$relative must reset Azure state after successful explicit logout."

        $xamlAssignment = @($ast.EndBlock.Statements | Where-Object { $_.Extent.Text.StartsWith('[xml]$xaml =') })[0]
        . ([scriptblock]::Create($xamlAssignment.Extent.Text))
        $reader = New-Object System.Xml.XmlNodeReader $xaml
        $window = [Windows.Markup.XamlReader]::Load($reader)
        try {
            $status = $window.FindName('SessionStatusBlock')
            if ($status) {
                $status.Text = "AD2: ELCORP\test-account-with-long-display-name`nAD3: ELCORP\test-account-with-long-display-name`nADM Azure: test-account-with-long-display-name@example.invalid`n"
            }
            $content = $window.Content
            $content.Measure([Windows.Size]::new($window.Width, $window.Height))
            $content.Arrange([Windows.Rect]::new(0, 0, $window.Width, $window.Height))
            $content.UpdateLayout()
            $button = $window.FindName('DisconnectGraphButton')
            Assert-Test ($null -ne $button -and $button.ActualHeight -ge 32) "$relative logout button must be laid out."
            $point = $button.TranslatePoint([Windows.Point]::new(0, 0), $content)
            Assert-Test ($point.Y -ge 0 -and $point.Y + $button.ActualHeight -le $content.ActualHeight) "$relative logout must fit within the window."
            if ($status) {
                $panel = $button.Parent.Parent
                $position = $button.TranslatePoint([Windows.Point]::new(0, 0), $panel)
                Assert-Test ($position.Y + $button.ActualHeight -le $panel.ActualHeight) "$relative logout must fit within the sessions panel."
            }
        } finally {
            $window.Close()
            $reader.Close()
        }
        "PASS: $relative session reuse, separate clearing/logout, error feedback and layout."
    }
    "PASS: $script:assertions offline Graph/session assertions."
} finally {
    Remove-Module $module -Force
}
