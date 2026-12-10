# =====================================================================
# Start-dashboard.ps1
# EssilorLuxottica Support Tools - Portable dashboard
# =====================================================================

function Initialize-DashboardWin32 {
    # Compiling the native helper costs about half a second, so the launcher (which already starts PowerShell
    # hidden) sets SUPPORTTOOLS_LAUNCHER and the helper is compiled after the window is on screen.
    if ('Win32' -as [type]) { return }
    # Declared in memory (System.Reflection.Emit): no C# compiler run and no temporary DLL on disk.
    $assembly = [AppDomain]::CurrentDomain.DefineDynamicAssembly((New-Object Reflection.AssemblyName 'DashboardWin32Assembly'), [Reflection.Emit.AssemblyBuilderAccess]::Run)
    $type = $assembly.DefineDynamicModule('DashboardWin32Module').DefineType('Win32', 'Public, Class, BeforeFieldInit')
    foreach ($import in @(
            @{ Name = 'ShowWindow'; Dll = 'user32.dll'; Return = [int]; Params = [Type[]]@([int], [int]) },
            @{ Name = 'SetForegroundWindow'; Dll = 'user32.dll'; Return = [bool]; Params = [Type[]]@([IntPtr]) },
            @{ Name = 'GetConsoleWindow'; Dll = 'kernel32.dll'; Return = [int]; Params = [Type[]]@() })) {
        $method = $type.DefinePInvokeMethod($import.Name, $import.Dll, 'Public, Static, PinvokeImpl', [Reflection.CallingConventions]::Standard, $import.Return, $import.Params, [Runtime.InteropServices.CallingConvention]::Winapi, [Runtime.InteropServices.CharSet]::Ansi)
        $method.SetImplementationFlags($method.GetMethodImplementationFlags() -bor [Reflection.MethodImplAttributes]::PreserveSig)
    }
    [void]$type.CreateType()
}
if (-not $env:SUPPORTTOOLS_LAUNCHER) {
    Initialize-DashboardWin32
    [Win32]::ShowWindow([Win32]::GetConsoleWindow(), 0)
}

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName System.Windows.Forms

$Global:ToolRoot = $PSScriptRoot
$Global:ChildPids = New-Object System.Collections.Generic.List[Int32]

$corePathModule = Join-Path $Global:ToolRoot 'Core\SupportTools.Paths.psm1'
$coreLoggingModule = Join-Path $Global:ToolRoot 'Core\SupportTools.Logging.psm1'
$coreErrorsModule = Join-Path $Global:ToolRoot 'Core\SupportTools.Errors.psm1'
$coreDiagnosticsModule = Join-Path $Global:ToolRoot 'Core\SupportTools.Diagnostics.psm1'
Import-Module -Name $corePathModule -Force -ErrorAction Stop
Import-Module -Name $coreLoggingModule -Force -ErrorAction Stop
Import-Module -Name $coreErrorsModule -Force -ErrorAction Stop
Import-Module -Name $coreDiagnosticsModule -Force -ErrorAction Stop
Import-Module (Join-Path $Global:ToolRoot 'Core\SupportTools.Background.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $Global:ToolRoot 'Core\SupportTools.JumpServer.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $Global:ToolRoot 'Core\SupportTools.Session.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $Global:ToolRoot 'Core\SupportTools.Distribution.psm1') -ErrorAction Stop
# Warm standby process: opening LAPS or the Monitor Console skips the cold start. Optional; every failure falls back to a normal start.
try { Import-Module (Join-Path $Global:ToolRoot 'Core\SupportTools.Standby.psm1') -ErrorAction Stop } catch { }
Import-Module (Join-Path $Global:ToolRoot 'Core\SupportTools.Prerequisites.psm1') -ErrorAction Stop
# The dark theme must be active before the first window (the environment dialog) opens.
try { Import-Module (Join-Path $Global:ToolRoot 'Core\SupportTools.Theme.psm1') -ErrorAction Stop; Enable-SupportToolsDarkTheme } catch { }
Import-Module (Join-Path $Global:ToolRoot 'Core\SupportTools.AdSession.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $Global:ToolRoot 'Core\SupportTools.Graph.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $Global:ToolRoot 'Core\SupportTools.GraphAuthentication.psm1') -ErrorAction Stop
# Union of the read-only Microsoft Graph permissions used by the tools, requested once.
$Global:MicrosoftScopes = @('Device.Read.All', 'DeviceManagementManagedDevices.Read.All', 'User.Read.All')
$script:DashboardReadState = @{ Operation = $null }
$Global:SupportToolsEnvironment = Get-SupportToolsEnvironment -Root $Global:ToolRoot

$Global:Tools = @(
    @{ Key = "ADTools"; RequiresDirectory = $true; Label = "AD Tools"; Category = "Identity & AD"; Path = "ADTools\ADTools_GUI.ps1"; Description = "Manage AD users and computers" },
    @{ Key = "LAPS"; RequiresDirectory = $true; Label = "LAPS Lookup"; Category = "Identity & AD"; Path = "LAPSLookup\LAPSLookup_GUI.ps1"; Description = "Retrieve local admin passwords" },
    @{ Key = "ADLockoutMonitor"; Label = "AD Lockout Monitor"; Category = "Identity & AD"; Path = "ADLockoutMonitor\ADLockoutMonitor_Console.ps1"; Description = "Monitor lockouts and Agent health" },
    @{ Key = "RemoveApps"; Label = "Remove Apps"; Category = "Device Support"; Path = "RemoveApps\RemoveApps_GUI.ps1"; Description = "Remove built-in Windows apps" },
    @{ Key = "ScreenConnect"; Label = "ScreenConnect"; Category = "Device Support"; Path = "ScreenConnect\InstallScreenConnect_GUI.ps1"; Description = "Deploy the remote support client" },
    @{ Key = "GlobalProtect"; RequiresDirectory = $true; Label = "GlobalProtect Portal"; Category = "Device Support"; Path = "GlobalProtect\UpdateGlobalProtectPortal_GUI.ps1"; Description = "Update VPN portal settings" },
    @{ Key = "PrinterManagement"; RequiresDirectory = $true; Label = "Printer Management"; Category = "Device Support"; Path = "PrinterManagement\PrinterManagement_Remote_GUI.ps1"; Description = "Inventory, install, and manage printers" },
    @{ Key = "NetworkDrives"; Label = "Network Drives"; Category = "Device Support"; Path = "NetworkDrives\NetworkDrives_GUI.ps1"; Description = "List the console user's saved network drives" },
    @{ Key = "Labzilla"; RequiresDirectory = $true; Label = "Install Labzilla"; Category = "Installers"; Path = "Labzilla\InstallLabzilla_GUI.ps1"; Description = "Deploy Labzilla tools and shortcuts" },
    @{ Key = "EmployeePortal"; RequiresDirectory = $true; Label = "Employee Portal"; Category = "Installers"; Path = "EmployeePortal\EmployeePortal_GUI.ps1"; Description = "Deploy the employee services portal" }
)

function Get-ToolPath {
    param([Parameter(Mandatory)][string]$RelativePath)
    return Get-SupportToolPath -Root $Global:ToolRoot -RelativePath $RelativePath
}

function Invoke-DashboardDiagnosticRead {
    param($Request, $Progress)
    $ErrorActionPreference = 'Stop'
    Import-Module -Name $Request.ModulePath -Force -ErrorAction Stop
    Get-SupportToolsDiagnosticReport -Root $Request.Root -Tools $Request.Tools
}

function Start-DashboardDiagnostics {
    if ($script:DashboardReadState.Operation) { return }
    $DiagnosticsButton.IsEnabled = $false
    $DiagnosticsProgress.Visibility = [System.Windows.Visibility]::Visible
    $StatusText.Text = 'Running read-only diagnostics...'
    $request = @{ Root = $Global:ToolRoot; Tools = @($Global:Tools); ModulePath = $coreDiagnosticsModule }
    try {
        $null = Start-SupportToolsBackgroundRead -Dispatcher $window.Dispatcher -State $script:DashboardReadState `
            -Worker ${function:Invoke-DashboardDiagnosticRead} -Arguments @($request) `
            -OnSuccess {
                param($Report, $Context)
                $lines = @($Report | ForEach-Object {
                    '[{0}] {1}: {2}' -f $_.Status.ToUpperInvariant(), $_.Name, $_.Details
                })
                $StatusText.Text = 'Read-only diagnostics completed.'
                $DiagnosticsProgress.Visibility = [System.Windows.Visibility]::Collapsed
                Show-Message ($lines -join [Environment]::NewLine) 'Dashboard Diagnostics' 'Information'
            } -OnError {
                param($Failure, $Context)
                $message = Get-SupportToolsErrorMessage -ErrorRecord $Failure
                Write-SupportToolsLog -Level Error -Message "Dashboard diagnostics failed: $message"
                $StatusText.Text = 'Read-only diagnostics failed.'
                $DiagnosticsProgress.Visibility = [System.Windows.Visibility]::Collapsed
                Show-Message "Diagnostics failed:`n$message" 'Dashboard Diagnostics' 'Error'
            } -OnFinished {
                param($Context)
                $DiagnosticsButton.IsEnabled = $true
                $DiagnosticsProgress.Visibility = [System.Windows.Visibility]::Collapsed
            }
    }
    catch {
        $DiagnosticsButton.IsEnabled = $true
        $DiagnosticsProgress.Visibility = [System.Windows.Visibility]::Collapsed
        $message = Get-SupportToolsErrorMessage -ErrorRecord $_
        Write-SupportToolsLog -Level Error -Message "Dashboard diagnostics failed: $message"
        $StatusText.Text = 'Read-only diagnostics failed.'
        Show-Message "Diagnostics failed:`n$message" 'Dashboard Diagnostics' 'Error'
    }
}

function Show-Message {
    param(
        [string]$Message,
        [string]$Title = "EssilorLuxottica Support Tools",
        [string]$Icon = "Information"
    )

    if ($script:window) {
        [System.Windows.MessageBox]::Show(
            $script:window,
            $Message,
            $Title,
            [System.Windows.MessageBoxButton]::OK,
            [System.Windows.MessageBoxImage]::$Icon
        ) | Out-Null
    }
    else {
        [System.Windows.MessageBox]::Show(
            $Message,
            $Title,
            [System.Windows.MessageBoxButton]::OK,
            [System.Windows.MessageBoxImage]::$Icon
        ) | Out-Null
    }
}

function Set-ProcessWindowForeground {
    param([Parameter(Mandatory)][System.Diagnostics.Process]$Process)

    for ($i = 0; $i -lt 30; $i++) {
        try {
            $Process.Refresh()
            if ($Process.HasExited) { return }
            if ($Process.MainWindowHandle -ne [IntPtr]::Zero) {
                Initialize-DashboardWin32
                [Win32]::ShowWindow($Process.MainWindowHandle.ToInt32(), 9) | Out-Null
                [Win32]::SetForegroundWindow($Process.MainWindowHandle) | Out-Null
                return
            }
        }
        catch {
            return
        }
        Start-Sleep -Milliseconds 200
    }
}

function Update-DashboardEnvironment {
    if (-not $EnvironmentText) { return }
    $session = Get-SupportToolsSession
    if ($session) {
        $route = if ($session.Profile.JumpServer) { "via $($session.Profile.JumpServer)" } else { 'direct' }
        $EnvironmentText.Text = "AD: {0} | {1}" -f $session.Profile.Name, $session.Credential.UserName
        $EnvironmentText.ToolTip = "AD environment: {0}`nDomain controller: {1} ({2})`nUser: {3}" -f $session.Profile.Name, $session.Profile.DomainController, $route, $session.Credential.UserName
        $EnvironmentText.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#7FB8F5')
        $EnvironmentButton.Content = 'CHANGE'
        $SignOutButton.Visibility = [System.Windows.Visibility]::Visible
    }
    else {
        $EnvironmentText.Text = 'AD: not signed in'
        $EnvironmentText.ToolTip = 'AD environment not signed in. AD tools will ask for it when opened.'
        $EnvironmentText.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#F5A524')
        $EnvironmentButton.Content = 'SIGN IN'
        $SignOutButton.Visibility = [System.Windows.Visibility]::Collapsed
    }
}

function Request-DashboardEnvironment {
    # Shows the environment selector; on success the sign-in is shared with every tool started afterwards.
    $context = Show-SupportToolsJumpServerDialog -ToolName 'Support Tools'
    if (-not $context) { return $false }
    Publish-SupportToolsSession -Context $context
    # Tools open their own jump server sessions. The validated session stays open as the idle cached context, so the
    # first search and unlock skip the jump-server connect (it is closed on sign-out, exit or after 15 idle minutes).
    $kept = $false
    try { Clear-SupportToolsAdContextCache } catch { }
    try { $kept = Register-SupportToolsAdContext -Context $context -Credential $context.Credential } catch { }
    if (-not $kept) { Disconnect-SupportToolsAdEnvironment $context }
    Update-DashboardEnvironment
    if ($StatusText) { $StatusText.Text = "Signed in to $($context.Profile.Name)." }
    return $true
}

$script:DashboardMicrosoftAccount = $null
function Get-DashboardMicrosoftAccount {
    # Account returned by the background sign-in. The dashboard never loads the Graph module
    # on its UI thread (that froze the window for ~5 s); the token cache is shared with the tools.
    return $script:DashboardMicrosoftAccount
}

function Update-DashboardMicrosoft {
    param([string]$Problem)
    if (-not $MicrosoftText) { return }
    $account = Get-DashboardMicrosoftAccount
    $converter = [System.Windows.Media.BrushConverter]::new()
    if ($account) {
        $MicrosoftText.Text = "Microsoft: $account"
        $MicrosoftText.ToolTip = "Microsoft (Entra ID / Intune): $account`nTools reuse this session."
        $MicrosoftText.Foreground = $converter.ConvertFromString('#7FB8F5')
        $MicrosoftButton.Visibility = [System.Windows.Visibility]::Collapsed
        $MicrosoftSignOutButton.Visibility = [System.Windows.Visibility]::Visible
    }
    else {
        $MicrosoftText.Text = if ($Problem) { "Microsoft: $Problem" } else { 'Microsoft: not signed in' }
        $MicrosoftText.ToolTip = if ($Problem) { "Microsoft (Entra ID / Intune): $Problem" } else { 'Microsoft (Entra ID / Intune) not signed in. Tools will ask when needed.' }
        $MicrosoftText.Foreground = $converter.ConvertFromString($(if ($Problem) { '#FF7878' } else { '#F5A524' }))
        $MicrosoftButton.Visibility = [System.Windows.Visibility]::Visible
        $MicrosoftSignOutButton.Visibility = [System.Windows.Visibility]::Collapsed
    }
}

function Request-DashboardMicrosoftSignIn {
    # Same owned sign-in flow the tools use; tools then reuse the cached session.
    if (Test-SupportToolsGraphSignInActive -Owner $window) { return }
    $MicrosoftButton.IsEnabled = $false
    $problem = $null
    $StatusText.Text = 'Signing in to Microsoft (Entra ID / Intune)...'
    $MicrosoftText.Text = 'Microsoft: signing in...'
    try {
        # Module load, cached-session reuse and any login all run in the background; the
        # dashboard stays usable (-PreserveOwnerContent) while it happens.
        $result = Invoke-SupportToolsGraphSignIn -Owner $window -GraphModulePath (Join-Path $Global:ToolRoot 'Core\SupportTools.Graph.psm1') -Scopes $Global:MicrosoftScopes -BackgroundOnly -PreserveOwnerContent
        $script:DashboardMicrosoftAccount = [string]$result.Account
        $StatusText.Text = 'Signed in to Microsoft. Tools will reuse this session.'
    }
    catch [System.OperationCanceledException] {
        $StatusText.Text = 'Microsoft sign-in cancelled.'
    }
    catch {
        $message = Get-SupportToolsErrorMessage -ErrorRecord $_
        Write-SupportToolsLog -Level Error -Message "Dashboard Microsoft sign-in failed: $message"
        $problem = if ($message -like 'Missing Microsoft Graph*') { $message } else { 'sign-in failed. See the status line.' }
        if ($message -like 'Missing Microsoft Graph*') { $script:OfferGraphInstall = $true }
        $StatusText.Text = "Microsoft sign-in failed: $message"
    }
    finally {
        $MicrosoftButton.IsEnabled = $true
        Update-DashboardMicrosoft -Problem $problem
        if ($script:OfferGraphInstall) { $script:OfferGraphInstall = $false; Start-DashboardGraphInstall }
    }
}

$script:OfferGraphInstall = $false
$script:GraphInstallState = @{ Operation = $null }

function Invoke-DashboardGraphInstallRead {
    param($Request, $Progress)
    $ErrorActionPreference = 'Stop'
    Import-Module -Name $Request.ModulePath -Force -ErrorAction Stop
    @(Install-SupportToolsGraphModules)
}

function Start-DashboardGraphInstall {
    if ($script:GraphInstallState.Operation) { return }
    $answer = [Windows.MessageBox]::Show($window, "The Microsoft Graph PowerShell module is not installed on this computer. It is needed for the Microsoft (Entra ID / Intune) sign-in and device lookups.`n`nInstall it now for your user only (about 100 MB from the PowerShell Gallery, no administrator rights)?", 'Microsoft Graph module', [Windows.MessageBoxButton]::YesNo, [Windows.MessageBoxImage]::Question)
    if ($answer -ne [Windows.MessageBoxResult]::Yes) { return }
    $StatusText.Text = 'Installing the Microsoft Graph PowerShell module for your user (this can take a few minutes)...'
    $DiagnosticsProgress.Visibility = [Windows.Visibility]::Visible
    $request = @{ ModulePath = (Join-Path $Global:ToolRoot 'Core\SupportTools.Prerequisites.psm1') }
    try {
        $null = Start-SupportToolsBackgroundRead -Dispatcher $window.Dispatcher -State $script:GraphInstallState `
            -Worker ${function:Invoke-DashboardGraphInstallRead} -Arguments @($request) `
            -OnSuccess { param($Result, $Context) $StatusText.Text = 'Microsoft Graph module installed. Signing in...'; Request-DashboardMicrosoftSignIn } `
            -OnError {
                param($Failure, $Context)
                $message = Get-SupportToolsErrorMessage -ErrorRecord $Failure
                Write-SupportToolsLog -Level Error -Message "Graph module installation failed: $message"
                $StatusText.Text = 'Microsoft Graph module installation failed.'
                Show-Message ("The module could not be installed:`n$message`n`nCheck the internet/proxy access to the PowerShell Gallery, or install it manually: Install-Module Microsoft.Graph.Authentication, Microsoft.Graph.Identity.DirectoryManagement -Scope CurrentUser") 'Microsoft Graph module' 'Error'
            } `
            -OnFinished { param($Context) $DiagnosticsProgress.Visibility = [Windows.Visibility]::Collapsed }
    }
    catch { $DiagnosticsProgress.Visibility = [Windows.Visibility]::Collapsed; $StatusText.Text = "Could not start the installation: $($_.Exception.Message)" }
}

function Update-DashboardAdmin {
    if (-not $AdminText) { return }
    $names = @{}
    foreach ($type in 'AD2', 'AD3') {
        $credential = Get-SupportToolsAdminCredential -Type $type
        $names[$type] = if ($credential) { $credential.UserName } else { $null }
    }
    $text = foreach ($type in 'AD2', 'AD3') { if ($names[$type]) { "{0}: {1}" -f $type, $names[$type] } else { "{0}: -" -f $type } }
    $AdminText.Text = $text -join ' | '
    $AdminText.ToolTip = "Administrative accounts shared with the tools opened from now on.`nAD2: $(if ($names.AD2) { $names.AD2 } else { 'not signed in' })`nAD3: $(if ($names.AD3) { $names.AD3 } else { 'not signed in' })"
    $signedIn = [bool]($names.AD2 -or $names.AD3)
    $AdminText.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString($(if ($signedIn) { '#7FB8F5' } else { '#F5A524' }))
    $AdminAD2Button.Content = if ($names.AD2) { 'AD2 CHANGE' } else { 'AD2 LOGIN' }
    $AdminAD3Button.Content = if ($names.AD3) { 'AD3 CHANGE' } else { 'AD3 LOGIN' }
    $AdminSignOutButton.Visibility = if ($signedIn) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed }
}

function Request-DashboardAdminSignIn {
    # Asks once for the AD2 / AD3 account, checks it against the domain controller (the same
    # direct ADWS route LAPS and the other tools use) and shares it with the tools opened afterwards.
    param([Parameter(Mandatory)][ValidateSet('AD2', 'AD3')][string]$Type, [switch]$Silent)
    $saved = Get-SupportToolsSavedAdminCredential -Type $Type
    $remember = $true
    if ($Silent -and $saved) { $credential = $saved }
    else {
        # The remembered account (if any) is prefilled; the box decides whether it stays remembered.
        $answer = Show-SupportToolsAdminCredentialDialog -Type $Type -Saved $saved -Owner $window
        if (-not $answer) { $StatusText.Text = "$Type sign-in cancelled."; return $false }
        $credential = $answer.Credential
        $remember = $answer.Remember
    }
    $session = Get-SupportToolsSession
    $server = if ($session) { $session.Profile.DomainController } else { 'ELCORP.GROUP' }
    $StatusText.Text = "Checking $Type account on $server..."
    $window.Cursor = [System.Windows.Input.Cursors]::Wait
    $window.Dispatcher.Invoke([Action] {}, [System.Windows.Threading.DispatcherPriority]::Background)
    try {
        $context = Connect-SupportToolsAdEnvironment -Profile ([pscustomobject]@{ Name = $Type; JumpServer = ''; DomainController = $server }) -Credential $credential
        Disconnect-SupportToolsAdEnvironment $context
        Publish-SupportToolsAdminCredential -Type $Type -Credential $credential
        # Remember (or forget) only after the domain accepted the account.
        try {
            if ($remember) { Save-SupportToolsSavedAdminCredential -Type $Type -Credential $credential }
            else { Remove-SupportToolsSavedAdminCredential -Type $Type }
        } catch { Write-SupportToolsLog -Level Warning -Message "Dashboard could not update the remembered $Type account: $($_.Exception.Message)" }
        $StatusText.Text = "$Type signed in as $($credential.UserName)" + $(if ($remember) { ' (remembered).' } else { '.' }) + ' Tools opened from now on will use it.'
        return $true
    }
    catch {
        $message = Get-SupportToolsErrorMessage -ErrorRecord $_
        Write-SupportToolsLog -Level Warning -Message "Dashboard $Type sign-in failed: $message"
        # A remembered account the domain refuses is forgotten, so it cannot lock the account out.
        if ($Silent -and $saved -and $message -match '(?i)password|credential|logon|authenticat|access is denied|rejected|locked') {
            try { Remove-SupportToolsSavedAdminCredential -Type $Type } catch { }
            $message += ' The remembered account was removed; sign in again.'
        }
        $StatusText.Text = "$Type sign-in failed for '$($credential.UserName)': $message"
        return $false
    }
    finally {
        $window.Cursor = $null
        Update-DashboardAdmin
    }
}

function Confirm-DashboardEnvironment {
    param([Parameter(Mandatory)][string]$ToolKey)
    $tool = $Global:Tools | Where-Object Key -eq $ToolKey | Select-Object -First 1
    if (-not $tool -or -not $tool.ContainsKey('RequiresDirectory') -or -not $tool.RequiresDirectory) { return $true }
    if (Get-SupportToolsSession) { return $true }
    if (Request-DashboardEnvironment) { return $true }
    if ($StatusText) { $StatusText.Text = "$($tool.Label) needs an environment sign-in. Opening was cancelled." }
    return $false
}

function Start-DashboardStandby {
    # Starts (or restarts, after one was used) the warm standby process a few seconds later, so it does not compete with the tool just opened.
    param([int]$DelaySeconds = 3)
    if (-not (Get-Command Start-SupportToolsStandby -ErrorAction SilentlyContinue)) { return }
    if ($script:StandbyTimer) { $script:StandbyTimer.Stop() }
    $script:StandbyTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:StandbyTimer.Interval = [TimeSpan]::FromSeconds([Math]::Max(1, $DelaySeconds))
    $script:StandbyTimer.Add_Tick({
        $script:StandbyTimer.Stop()
        try { $null = Start-SupportToolsStandby -Root $Global:ToolRoot } catch { }
    })
    $script:StandbyTimer.Start()
}

function Start-DashboardToolProcess {
    # Starts a tool hidden. Its error output goes to a log file; when the tool ends within seconds with an error,
    # the technician is told why (a hidden window that never appears gives no clue otherwise).
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$ToolKey, [Parameter(Mandatory)][string]$Label)
    $logDirectory = Join-Path $env:LOCALAPPDATA 'EssilorLuxotticaSupportTools\logs'
    $null = New-Item -ItemType Directory -Path $logDirectory -Force
    Get-ChildItem -LiteralPath $logDirectory -Filter 'startup-*.err.txt' -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-2) } | Remove-Item -Force -ErrorAction SilentlyContinue
    $errorFile = Join-Path $logDirectory ('startup-{0}-{1}.err.txt' -f $ToolKey, (Get-Date -Format 'yyyyMMddHHmmss'))
    $process = $null
    # LAPS and the Monitor Console are the slowest to open: the warm standby process takes them when it is ready.
    if ($ToolKey -in @('LAPS', 'ADLockoutMonitor') -and (Get-Command Invoke-SupportToolsStandbyTool -ErrorAction SilentlyContinue) -and $Path.StartsWith($Global:ToolRoot, [StringComparison]::OrdinalIgnoreCase)) {
        try {
            $process = Invoke-SupportToolsStandbyTool -RelativePath $Path.Substring($Global:ToolRoot.Length).TrimStart('\', '/') -ErrorFile $errorFile
            if ($process) { Start-DashboardStandby -DelaySeconds 4 }
        } catch { $process = $null }
    }
    if (-not $process) {
        $process = Start-Process -FilePath (Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe') -WindowStyle Hidden `
            -ArgumentList @('-NoProfile', '-STA', '-File', "`"$Path`"") -RedirectStandardError $errorFile -PassThru
    }
    if ($process) {
        $timer = New-Object System.Windows.Threading.DispatcherTimer
        $timer.Interval = [TimeSpan]::FromSeconds(10)
        $timer.Add_Tick({
            $timer.Stop()
            try {
                if (-not $process.HasExited) { return }
                $text = if (Test-Path -LiteralPath $errorFile) { [string](Get-Content -LiteralPath $errorFile -Raw -ErrorAction SilentlyContinue) } else { '' }
                if ($process.ExitCode -ne 0 -or -not [string]::IsNullOrWhiteSpace($text)) {
                    $detail = if ([string]::IsNullOrWhiteSpace($text)) { "Exit code $($process.ExitCode)." } else { $text.Trim() }
                    if ($detail.Length -gt 900) { $detail = $detail.Substring(0, 900) + '...' }
                    Write-SupportToolsLog -Level Error -Message "$Label closed right after opening: $detail"
                    $StatusText.Text = "$Label did not start."
                    Show-Message "$Label closed right after opening.`n`n$detail`n`nDetails: $errorFile" 'Tool did not start' 'Error'
                }
                elseif (Test-Path -LiteralPath $errorFile) { Remove-Item -LiteralPath $errorFile -Force -ErrorAction SilentlyContinue }
            } catch { }
        }.GetNewClosure())
        $timer.Start()
    }
    return $process
}

function Invoke-Tool {
    param(
        [Parameter(Mandatory)][string]$RelativePath,
        [Parameter(Mandatory)][string]$ToolKey,
        [string]$Query = ''
    )

    $path = Get-ToolPath $RelativePath

    if (-not (Test-Path -LiteralPath $path)) {
        Show-Message "Script not found:`n$path" "Tool Missing" "Error"
        Update-DashboardStatus
        return
    }
    if (-not (Confirm-DashboardEnvironment -ToolKey $ToolKey)) { return }

    try {
        # The tool reads this once when it opens and searches it right away (single dashboard search).
        if ($Query) { $env:SUPPORTTOOLS_QUERY = $Query }
        $arguments = @(
            "-NoProfile", "-STA",
            "-File", "`"$path`""
        )

        $toolLabel = @($Global:Tools | Where-Object Key -eq $ToolKey | Select-Object -First 1 -ExpandProperty Label)[0]
        $process = Start-DashboardToolProcess -Path $path -ToolKey $ToolKey -Label $(if ($toolLabel) { $toolLabel } else { $ToolKey })

        if ($process) {
            $Global:ChildPids.Add($process.Id)
            Set-LastOpenedTool -ToolKey $ToolKey
            $tool = $Global:Tools | Where-Object Key -eq $ToolKey | Select-Object -First 1
            $StatusText.Text = "Opened $($tool.Label)."
            Set-ProcessWindowForeground -Process $process
        }
        Remove-Item Env:SUPPORTTOOLS_QUERY -ErrorAction SilentlyContinue
    }
    catch {
        Remove-Item Env:SUPPORTTOOLS_QUERY -ErrorAction SilentlyContinue
        $message = Get-SupportToolsErrorMessage -ErrorRecord $_
        Write-SupportToolsLog -Level Error -Message "Launch failed for '$path': $message"
        Show-Message "Launch failed:`n$message" "Launch Error" "Error"
    }
}

function Invoke-IndependentConsole {
    param(
        [Parameter(Mandatory)][string]$RelativePath,
        [Parameter(Mandatory)][string]$ToolKey
    )

    $path = Get-ToolPath $RelativePath
    if (-not (Test-Path -LiteralPath $path)) {
        Show-Message "Script not found:`n$path" "Tool Missing" "Error"
        Update-DashboardStatus
        return
    }
    if (-not (Confirm-DashboardEnvironment -ToolKey $ToolKey)) { return }

    try {
        $null = Start-DashboardToolProcess -Path $path -ToolKey $ToolKey -Label 'AD Lockout Monitor Console'
        Set-LastOpenedTool -ToolKey $ToolKey
        $StatusText.Text = "Opened AD Lockout Monitor Console. It remains independent when the dashboard closes."
    }
    catch {
        $message = Get-SupportToolsErrorMessage -ErrorRecord $_
        Write-SupportToolsLog -Level Error -Message "Independent console launch failed for '$path': $message"
        Show-Message "Launch failed:`n$message" "Launch Error" "Error"
    }
}

function Set-DashboardInitialBounds {
    param($Window, $WorkArea)
    if (-not $WorkArea) { $WorkArea = [Windows.SystemParameters]::WorkArea }
    $Window.MinWidth = [Math]::Min($Window.MinWidth, $WorkArea.Width)
    $Window.MinHeight = [Math]::Min($Window.MinHeight, $WorkArea.Height)
    $Window.Width = [Math]::Min($Window.Width, $WorkArea.Width)
    $Window.Height = [Math]::Min($Window.Height, $WorkArea.Height)
}

[xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
    Title="EssilorLuxottica Support Tools" Height="740" Width="1000"
        MinHeight="560" MinWidth="780"
        ResizeMode="CanResizeWithGrip" WindowStartupLocation="CenterScreen"
        Background="#2B2B2B" TextOptions.TextFormattingMode="Display" UseLayoutRounding="True">
    <Window.Resources>
        <FontFamily x:Key="IconFont">Segoe Fluent Icons, Segoe MDL2 Assets</FontFamily>
        <Style TargetType="TextBlock"><Setter Property="Foreground" Value="#C8C8C8"/></Style>
        <Style TargetType="Button" x:Key="ToolButton">
            <Setter Property="MinHeight" Value="62"/>
            <Setter Property="Margin" Value="0,0,0,8"/>
            <Setter Property="Padding" Value="12,8"/>
            <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
            <Setter Property="Background" Value="#343434"/>
            <Setter Property="BorderBrush" Value="#424242"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                                BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="10">
                            <ContentPresenter HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalAlignment="Center" Margin="{TemplateBinding Padding}"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter Property="Background" Value="#3E3E3E"/>
                                <Setter Property="BorderBrush" Value="#7FB8F5"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.45"/></Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style TargetType="Button" x:Key="ToolIconButton">
            <Setter Property="Width" Value="52"/>
            <Setter Property="Height" Value="52"/>
            <Setter Property="Margin" Value="0,0,10,10"/>
            <Setter Property="Padding" Value="0"/>
            <Setter Property="Background" Value="#343434"/>
            <Setter Property="BorderBrush" Value="#424242"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                                BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="12">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter Property="Background" Value="#3E3E3E"/>
                                <Setter Property="BorderBrush" Value="#7FB8F5"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.45"/></Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>        <Style TargetType="Button" x:Key="SmallButton">
            <Setter Property="Height" Value="30"/>
            <Setter Property="MinWidth" Value="88"/>
            <Setter Property="Margin" Value="8,0,0,0"/>
            <Setter Property="Padding" Value="12,3"/>
            <Setter Property="Foreground" Value="#E6E6E6"/>
            <Setter Property="Background" Value="#3A3A3A"/>
            <Setter Property="BorderBrush" Value="#4E4E4E"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="8">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" Margin="{TemplateBinding Padding}"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True"><Setter Property="Background" Value="#4E4E4E"/></Trigger>
                            <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.45"/></Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style TargetType="Button" x:Key="IconButton">
            <Setter Property="Width" Value="36"/>
            <Setter Property="Height" Value="36"/>
            <Setter Property="Margin" Value="4,0,0,0"/>
            <Setter Property="FontFamily" Value="{StaticResource IconFont}"/>
            <Setter Property="FontSize" Value="16"/>
            <Setter Property="Foreground" Value="#C8C8C8"/>
            <Setter Property="Background" Value="Transparent"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border Name="Back" Background="{TemplateBinding Background}" CornerRadius="8">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Back" Property="Background" Value="#454545"/><Setter Property="Foreground" Value="#FFFFFF"/></Trigger>
                            <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.4"/></Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style TargetType="Button" x:Key="ChipButton">
            <Setter Property="Height" Value="24"/>
            <Setter Property="MinWidth" Value="66"/>
            <Setter Property="Margin" Value="6,0,0,0"/>
            <Setter Property="Padding" Value="10,0"/>
            <Setter Property="FontSize" Value="11"/>
            <Setter Property="Foreground" Value="#E6E6E6"/>
            <Setter Property="Background" Value="#454545"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border Name="Back" Background="{TemplateBinding Background}" CornerRadius="12">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" Margin="{TemplateBinding Padding}"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Back" Property="Background" Value="#5A5A5A"/></Trigger>
                            <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.45"/></Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style TargetType="TextBlock" x:Key="SectionTitle">
            <Setter Property="FontSize" Value="13"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Foreground" Value="#FFFFFF"/>
            <Setter Property="Margin" Value="0,0,0,2"/>
        </Style>
    </Window.Resources>

    <Grid Name="DashboardContent" Margin="20" MaxWidth="1320">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <Grid Grid.Row="0" Margin="0,0,0,12">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <Border Width="44" Height="44" CornerRadius="12" Background="#3C5A82" Margin="0,0,12,0" VerticalAlignment="Center">
                <TextBlock Text="&#xE7EF;" FontFamily="{StaticResource IconFont}" FontSize="22" Foreground="#FFFFFF" HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <StackPanel Grid.Column="1" VerticalAlignment="Center">
                <TextBlock Text="EssilorLuxottica Support Tools" FontSize="22" FontWeight="SemiBold" Foreground="#FFFFFF" TextWrapping="Wrap"/>
                <TextBlock Text="Search a computer or user, or open a tool" FontSize="12" Foreground="#969696" Margin="0,2,0,0" TextWrapping="Wrap"/>
            </StackPanel>
            <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center">
                <Button Name="UpdateAvailableButton" Content="UPDATE" Style="{StaticResource SmallButton}" Visibility="Collapsed" Background="#3C5A82" BorderBrush="#3C5A82" Margin="0,0,8,0" ToolTip="A new version is available"/>
                <Button Name="RefreshButton" Content="&#xE72C;" Style="{StaticResource IconButton}" ToolTip="Refresh tool status"/>
                <Button Name="DiagnosticsButton" Content="&#xE9D9;" Style="{StaticResource IconButton}" ToolTip="Run read-only diagnostics"/>
                <Button Name="OpenFolderButton" Content="&#xE8B7;" Style="{StaticResource IconButton}" ToolTip="Open the tools folder"/>
            </StackPanel>
        </Grid>

        <Border Grid.Row="1" Background="#343434" BorderBrush="#424242" BorderThickness="1"
                CornerRadius="10" Padding="12,8" Margin="0,0,0,12">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="18"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/>
                    <RowDefinition Height="Auto"/>
                </Grid.RowDefinitions>
                <TextBlock Name="ToolStatusText" FontWeight="SemiBold" Foreground="#6ED282" VerticalAlignment="Center"/>
                <TextBlock Grid.Column="2" Name="RootText" FontSize="11" Foreground="#969696" TextTrimming="CharacterEllipsis" VerticalAlignment="Center"/>
                <StackPanel Grid.Column="3" Orientation="Horizontal" Margin="12,0,0,0">
                    <TextBlock Name="AdminText" FontWeight="SemiBold" VerticalAlignment="Center" Margin="0,0,4,0"/>
                    <Button Name="AdminAD2Button" Content="AD2 LOGIN" Style="{StaticResource ChipButton}"/>
                    <Button Name="AdminAD3Button" Content="AD3 LOGIN" Style="{StaticResource ChipButton}"/>
                    <Button Name="AdminSignOutButton" Content="SIGN OUT" Style="{StaticResource ChipButton}"/>
                </StackPanel>
                <Grid Grid.Row="1" Grid.ColumnSpan="4" Margin="0,8,0,0">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                        <ColumnDefinition Width="18"/>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                    </Grid.ColumnDefinitions>
                    <TextBlock Name="EnvironmentText" FontWeight="SemiBold" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
                    <StackPanel Grid.Column="1" Orientation="Horizontal">
                        <Button Name="EnvironmentButton" Content="SIGN IN" Style="{StaticResource ChipButton}"/>
                        <Button Name="SignOutButton" Content="SIGN OUT" Style="{StaticResource ChipButton}"/>
                    </StackPanel>
                    <Border Grid.Column="2" Width="1" Background="#4E4E4E" HorizontalAlignment="Center" Margin="0,2"/>
                    <TextBlock Grid.Column="3" Name="MicrosoftText" FontWeight="SemiBold" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
                    <StackPanel Grid.Column="4" Orientation="Horizontal">
                        <Button Name="MicrosoftButton" Content="SIGN IN" Style="{StaticResource ChipButton}"/>
                        <Button Name="MicrosoftSignOutButton" Content="SIGN OUT" Style="{StaticResource ChipButton}"/>
                    </StackPanel>
                </Grid>
            </Grid>
        </Border>

        <Border Grid.Row="2" Name="SearchCard" Background="#3A3A3A" BorderBrush="#4E4E4E" BorderThickness="1" CornerRadius="12" Padding="14,0" Height="52">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <TextBlock Text="&#xE721;" FontFamily="{StaticResource IconFont}" FontSize="18" Foreground="#969696" VerticalAlignment="Center" Margin="0,0,12,0"/>
                <TextBox Grid.Column="1" Name="SearchBox" Background="Transparent" BorderThickness="0" Foreground="#FFFFFF" CaretBrush="#FFFFFF"
                         FontSize="16" VerticalAlignment="Center" VerticalContentAlignment="Center" Padding="0" MaxLength="120"/>
                <TextBlock Grid.Column="1" Name="SearchHint" Text="Computer name or user (LAPS password, AD details, unlock)..." FontSize="15" Foreground="#7A7A7A"
                           VerticalAlignment="Center" IsHitTestVisible="False"/>
                <Button Grid.Column="2" Name="SearchClearButton" Content="&#xE711;" Style="{StaticResource IconButton}" Width="30" Height="30" FontSize="12" Visibility="Collapsed" ToolTip="Clear"/>
                <Button Grid.Column="3" Name="SearchButton" Content="SEARCH" Style="{StaticResource SmallButton}" MinWidth="84" Background="#3C5A82" BorderBrush="#3C5A82"/>
            </Grid>
        </Border>

        <Border Grid.Row="3" Name="LockoutCard" Visibility="Collapsed" Margin="0,10,0,0" Background="#3A2D2D" BorderBrush="#7A3B3B" BorderThickness="1" CornerRadius="10" Padding="10">
            <Grid>
                <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
                <Grid Margin="2,0,2,8">
                    <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
                    <TextBlock Text="&#xE72E;" FontFamily="{StaticResource IconFont}" FontSize="16" Foreground="#FF7878" VerticalAlignment="Center" Margin="0,0,10,0"/>
                    <TextBlock Grid.Column="1" Name="LockoutTitle" FontWeight="SemiBold" Foreground="#FFB0B0" VerticalAlignment="Center"/>
                    <Button Grid.Column="2" Name="LockoutOpenButton" Content="OPEN MONITOR" Style="{StaticResource ChipButton}" MinWidth="110"/>
                </Grid>
                <ScrollViewer Grid.Row="1" MaxHeight="170" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
                    <StackPanel Name="LockoutPanel"/>
                </ScrollViewer>
            </Grid>
        </Border>
        <Border Grid.Row="4" Name="ResultsCard" Visibility="Collapsed" Margin="0,10,0,0" Background="#303030" BorderBrush="#424242" BorderThickness="1" CornerRadius="10" Padding="10">
            <Grid>
                <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
                <Grid Margin="2,0,2,8">
                    <TextBlock Name="ResultsTitle" FontWeight="SemiBold" Foreground="#FFFFFF" VerticalAlignment="Center"/>
                    <ProgressBar Name="SearchProgress" Width="90" Height="4" IsIndeterminate="True" Visibility="Collapsed" HorizontalAlignment="Right" VerticalAlignment="Center" Foreground="#7FB8F5" Background="#454545" BorderThickness="0"/>
                </Grid>
                <ScrollViewer Grid.Row="1" MaxHeight="230" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
                    <StackPanel Name="ResultsPanel"/>
                </ScrollViewer>
            </Grid>
        </Border>

        <ScrollViewer Name="ToolsScroll" Grid.Row="5" Margin="0,16,0,0" VerticalScrollBarVisibility="Auto"
                      HorizontalScrollBarVisibility="Disabled" CanContentScroll="False" PanningMode="VerticalOnly">
        <WrapPanel Orientation="Horizontal">
            <StackPanel Margin="0,0,34,6">
                <Border Height="3" Background="#7FB8F5" CornerRadius="2" Margin="0,0,0,8"/>
                <TextBlock Text="Identity &amp; AD" Style="{StaticResource SectionTitle}" Margin="0,0,0,10"/>
                <WrapPanel Orientation="Horizontal">
                    <Button Name="ADLockoutMonitorButton" Style="{StaticResource ToolIconButton}" ToolTip="AD Lockout Monitor - Monitor lockouts and Agent health" AutomationProperties.Name="AD Lockout Monitor">
                        <Grid><TextBlock Text="&#xE72E;" FontFamily="{StaticResource IconFont}" FontSize="24" Foreground="#7FB8F5" HorizontalAlignment="Center" VerticalAlignment="Center"/><Border Name="LockoutBadge" Visibility="Collapsed" MinWidth="18" Height="18" CornerRadius="9" Background="#E5484D" HorizontalAlignment="Right" VerticalAlignment="Top" Margin="0,-30,-24,0"><TextBlock Name="LockoutBadgeText" Text="0" FontSize="10" FontWeight="Bold" Foreground="#FFFFFF" HorizontalAlignment="Center" VerticalAlignment="Center" Margin="4,0"/></Border></Grid>
                    </Button>
                </WrapPanel>
            </StackPanel>
            <StackPanel Margin="0,0,34,6">
                <Border Height="3" Background="#6ED282" CornerRadius="2" Margin="0,0,0,8"/>
                <TextBlock Text="Device Support" Style="{StaticResource SectionTitle}" Margin="0,0,0,10"/>
                <WrapPanel Orientation="Horizontal">
                    <Button Name="RemoveAppsButton" Style="{StaticResource ToolIconButton}" ToolTip="Remove Apps - Remove built-in Windows apps" AutomationProperties.Name="Remove Apps">
                        <Grid><TextBlock Text="&#xE74D;" FontFamily="{StaticResource IconFont}" FontSize="24" Foreground="#6ED282" HorizontalAlignment="Center" VerticalAlignment="Center"/></Grid>
                    </Button>
                    <Button Name="ScreenConnectButton" Style="{StaticResource ToolIconButton}" ToolTip="ScreenConnect - Deploy the remote support client" AutomationProperties.Name="ScreenConnect">
                        <Grid><TextBlock Text="&#xE8AF;" FontFamily="{StaticResource IconFont}" FontSize="24" Foreground="#6ED282" HorizontalAlignment="Center" VerticalAlignment="Center"/></Grid>
                    </Button>
                    <Button Name="GlobalProtectButton" Style="{StaticResource ToolIconButton}" ToolTip="GlobalProtect Portal - Update VPN portal settings" AutomationProperties.Name="GlobalProtect Portal">
                        <Grid><TextBlock Text="&#xE774;" FontFamily="{StaticResource IconFont}" FontSize="24" Foreground="#6ED282" HorizontalAlignment="Center" VerticalAlignment="Center"/></Grid>
                    </Button>
                    <Button Name="PrinterManagementButton" Style="{StaticResource ToolIconButton}" ToolTip="Printer Management - Inventory, install, and manage printers" AutomationProperties.Name="Printer Management">
                        <Grid><TextBlock Text="&#xE749;" FontFamily="{StaticResource IconFont}" FontSize="24" Foreground="#6ED282" HorizontalAlignment="Center" VerticalAlignment="Center"/></Grid>
                    </Button>
                    <Button Name="NetworkDrivesButton" Style="{StaticResource ToolIconButton}" ToolTip="Network Drives - List the console user's saved network drives" AutomationProperties.Name="Network Drives">
                        <Grid><TextBlock Text="&#xE8CE;" FontFamily="{StaticResource IconFont}" FontSize="24" Foreground="#6ED282" HorizontalAlignment="Center" VerticalAlignment="Center"/></Grid>
                    </Button>
                </WrapPanel>
            </StackPanel>
            <StackPanel Margin="0,0,34,6">
                <Border Height="3" Background="#F5A524" CornerRadius="2" Margin="0,0,0,8"/>
                <TextBlock Text="Installers" Style="{StaticResource SectionTitle}" Margin="0,0,0,10"/>
                <WrapPanel Orientation="Horizontal">
                    <Button Name="LabzillaButton" Style="{StaticResource ToolIconButton}" ToolTip="Install Labzilla - Deploy Labzilla tools and shortcuts" AutomationProperties.Name="Install Labzilla">
                        <Grid><TextBlock Text="&#xE7B8;" FontFamily="{StaticResource IconFont}" FontSize="24" Foreground="#F5A524" HorizontalAlignment="Center" VerticalAlignment="Center"/></Grid>
                    </Button>
                    <Button Name="EmployeePortalButton" Style="{StaticResource ToolIconButton}" ToolTip="Employee Portal - Deploy the employee services portal" AutomationProperties.Name="Employee Portal">
                        <Grid><TextBlock Text="&#xE716;" FontFamily="{StaticResource IconFont}" FontSize="24" Foreground="#F5A524" HorizontalAlignment="Center" VerticalAlignment="Center"/></Grid>
                    </Button>
                </WrapPanel>
            </StackPanel>
        </WrapPanel>
        </ScrollViewer>

        <Grid Grid.Row="6" Margin="0,12,0,0">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <Grid VerticalAlignment="Center" Margin="0,0,16,0">
                <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                <ProgressBar Name="DiagnosticsProgress" Width="90" Height="4" Margin="0,0,10,0" IsIndeterminate="True" Visibility="Collapsed" Foreground="#7FB8F5" Background="#454545" BorderThickness="0"/>
                <TextBlock Grid.Column="1" Name="StatusText" Text="Ready." VerticalAlignment="Center" Foreground="#969696" TextWrapping="Wrap"/>
            </Grid>
            <Button Grid.Column="1" Name="ExitButton" Content="EXIT" Style="{StaticResource SmallButton}" Width="96"/>
        </Grid>
    </Grid>
</Window>
"@

$reader = New-Object System.Xml.XmlNodeReader $xaml
$window = [Windows.Markup.XamlReader]::Load($reader)
Set-DashboardInitialBounds -Window $window

$RootText = $window.FindName("RootText")
$StatusText = $window.FindName("StatusText")
$DiagnosticsProgress = $window.FindName("DiagnosticsProgress")
$ToolStatusText = $window.FindName("ToolStatusText")
$RefreshButton = $window.FindName("RefreshButton")
$DiagnosticsButton = $window.FindName("DiagnosticsButton")
$OpenFolderButton = $window.FindName("OpenFolderButton")
$ExitButton = $window.FindName("ExitButton")
$EnvironmentText = $window.FindName("EnvironmentText")
$EnvironmentButton = $window.FindName("EnvironmentButton")
$SignOutButton = $window.FindName("SignOutButton")
$MicrosoftText = $window.FindName("MicrosoftText")
$MicrosoftButton = $window.FindName("MicrosoftButton")
$MicrosoftSignOutButton = $window.FindName("MicrosoftSignOutButton")
$AdminText = $window.FindName("AdminText")
$AdminAD2Button = $window.FindName("AdminAD2Button")
$AdminAD3Button = $window.FindName("AdminAD3Button")
$AdminSignOutButton = $window.FindName("AdminSignOutButton")
$SearchBox = $window.FindName("SearchBox")
$SearchHint = $window.FindName("SearchHint")
$SearchButton = $window.FindName("SearchButton")
$SearchClearButton = $window.FindName("SearchClearButton")
$ResultsCard = $window.FindName("ResultsCard")
$ResultsTitle = $window.FindName("ResultsTitle")
$ResultsPanel = $window.FindName("ResultsPanel")
$SearchProgress = $window.FindName("SearchProgress")
$UpdateAvailableButton = $window.FindName("UpdateAvailableButton")
$LockoutCard = $window.FindName("LockoutCard")
$LockoutTitle = $window.FindName("LockoutTitle")
$LockoutPanel = $window.FindName("LockoutPanel")
$LockoutOpenButton = $window.FindName("LockoutOpenButton")
$LockoutBadge = $window.FindName("LockoutBadge")
$LockoutBadgeText = $window.FindName("LockoutBadgeText")

$buttonMap = @{
    ADLockoutMonitor = $window.FindName("ADLockoutMonitorButton")
    RemoveApps = $window.FindName("RemoveAppsButton")
    ScreenConnect = $window.FindName("ScreenConnectButton")
    GlobalProtect = $window.FindName("GlobalProtectButton")
    PrinterManagement = $window.FindName("PrinterManagementButton")
    NetworkDrives = $window.FindName("NetworkDrivesButton")
    Labzilla = $window.FindName("LabzillaButton")
    EmployeePortal = $window.FindName("EmployeePortalButton")
}

function Set-LastOpenedTool {
    param([Parameter(Mandatory)][string]$ToolKey)

    foreach ($entry in $buttonMap.GetEnumerator()) {
        if (-not $entry.Value) { continue }
        $entry.Value.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#343434")
        $entry.Value.BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#424242")
        $entry.Value.BorderThickness = [System.Windows.Thickness]::new(1)
    }

    $activeButton = $buttonMap[$ToolKey]
    if ($activeButton) {
        $activeButton.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#3C5A82")
        $activeButton.BorderBrush = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#7FB8F5")
        $activeButton.BorderThickness = [System.Windows.Thickness]::new(2)
    }
}

function Update-DashboardStatus {
    $RootText.Text = "Running from $($Global:SupportToolsEnvironment.SourceRoot)"

    $missing = New-Object System.Collections.Generic.List[String]
    $availableCount = 0

    foreach ($tool in $Global:Tools) {
        $button = $buttonMap[$tool.Key]
        $exists = Test-Path -LiteralPath (Get-ToolPath $tool.Path)

        if ($button) {
            $button.IsEnabled = $exists
            $button.ToolTip = if ($exists) { $tool.Description } else { "Missing: $(Get-ToolPath $tool.Path)" }
        }

        if (-not $exists) {
            $missing.Add($tool.Label)
        }
        else {
            $availableCount++
        }
    }

    if ($missing.Count -eq 0) {
        $ToolStatusText.Text = "{0}/{1} tools available" -f $availableCount, $Global:Tools.Count
        $ToolStatusText.Foreground = [System.Windows.Media.BrushConverter]::new().ConvertFromString("#6ED282")
    }
    else {
        $ToolStatusText.Text = "{0}/{1} tools available | Missing: {2}" -f $availableCount, $Global:Tools.Count, ($missing -join ", ")
        $ToolStatusText.Foreground = [System.Windows.Media.Brushes]::IndianRed
    }
}

$buttonMap.ADLockoutMonitor.Add_Click({ Invoke-IndependentConsole -RelativePath "ADLockoutMonitor\ADLockoutMonitor_Console.ps1" -ToolKey "ADLockoutMonitor" })
$buttonMap.RemoveApps.Add_Click({ Invoke-Tool -RelativePath "RemoveApps\RemoveApps_GUI.ps1" -ToolKey "RemoveApps" })
$buttonMap.ScreenConnect.Add_Click({ Invoke-Tool -RelativePath "ScreenConnect\InstallScreenConnect_GUI.ps1" -ToolKey "ScreenConnect" })
$buttonMap.GlobalProtect.Add_Click({ Invoke-Tool -RelativePath "GlobalProtect\UpdateGlobalProtectPortal_GUI.ps1" -ToolKey "GlobalProtect" })
$buttonMap.PrinterManagement.Add_Click({ Invoke-Tool -RelativePath "PrinterManagement\PrinterManagement_Remote_GUI.ps1" -ToolKey "PrinterManagement" })
$buttonMap.NetworkDrives.Add_Click({ Invoke-Tool -RelativePath "NetworkDrives\NetworkDrives_GUI.ps1" -ToolKey "NetworkDrives" })
$buttonMap.Labzilla.Add_Click({ Invoke-Tool -RelativePath "Labzilla\InstallLabzilla_GUI.ps1" -ToolKey "Labzilla" })
$buttonMap.EmployeePortal.Add_Click({ Invoke-Tool -RelativePath "EmployeePortal\EmployeePortal_GUI.ps1" -ToolKey "EmployeePortal" })

$RefreshButton.Add_Click({
    Update-DashboardStatus
    $StatusText.Text = "Tool status refreshed."
})

$DiagnosticsButton.Add_Click({ Start-DashboardDiagnostics })

$EnvironmentButton.Add_Click({ $null = Request-DashboardEnvironment })
$SignOutButton.Add_Click({
    Clear-SupportToolsSession
    try { Clear-SupportToolsAdContextCache } catch { }
    Update-DashboardEnvironment
    $StatusText.Text = 'Signed out. Tools opened from now on will not receive the environment sign-in.'
})

$AdminAD2Button.Add_Click({ $null = Request-DashboardAdminSignIn -Type AD2 })
$AdminAD3Button.Add_Click({ $null = Request-DashboardAdminSignIn -Type AD3 })
$AdminSignOutButton.Add_Click({
    Clear-SupportToolsAdminCredential
    Update-DashboardAdmin
    $StatusText.Text = 'AD2/AD3 signed out. Tools opened from now on will ask for them.'
})

$MicrosoftButton.Add_Click({ Request-DashboardMicrosoftSignIn })
$script:DashboardSignOutState = @{ Operation = $null }
$MicrosoftSignOutButton.Add_Click({
    # Signed out in the background as well, so the Graph module never loads on the UI thread.
    if ($script:DashboardSignOutState.Operation) { return }
    $MicrosoftSignOutButton.IsEnabled = $false
    $StatusText.Text = 'Signing out of Microsoft...'
    try {
        $null = Start-SupportToolsBackgroundRead -Dispatcher $window.Dispatcher -State $script:DashboardSignOutState `
            -Arguments @(@{ GraphModulePath = (Join-Path $Global:ToolRoot 'Core\SupportTools.Graph.psm1') }) `
            -Worker {
                param($Request, $Progress)
                $ErrorActionPreference = 'Stop'
                Import-Module $Request.GraphModulePath -Force -ErrorAction Stop
                Import-SupportToolsGraphModules -AuthenticationOnly
                # Nothing to sign out of counts as signed out.
                try { Disconnect-SupportToolsGraphSession } catch { if ($_.Exception.Message -notmatch '(?i)no application|not signed in|no account') { throw } }
            } `
            -OnSuccess {
                param($Results, $Context)
                $script:DashboardMicrosoftAccount = $null
                $StatusText.Text = 'Signed out of Microsoft. Tools will ask again when they need Entra ID or Intune.'
            } `
            -OnError { param($Failure, $Context) $StatusText.Text = "Microsoft sign-out failed: $($Failure.Exception.Message)" } `
            -OnFinished { param($Context) $MicrosoftSignOutButton.IsEnabled = $true; Update-DashboardMicrosoft }
    }
    catch {
        $MicrosoftSignOutButton.IsEnabled = $true
        $StatusText.Text = "Microsoft sign-out failed: $($_.Exception.Message)"
    }
})

$OpenFolderButton.Add_Click({
    try {
        Start-Process explorer.exe -ArgumentList $Global:ToolRoot | Out-Null
        $StatusText.Text = "Opened tools folder."
    }
    catch {
        Show-Message "Unable to open tools folder:`n$($_.Exception.Message)" "Open Folder" "Error"
    }
})

# ---------------------------------------------------------------------
# Single search: one box finds computers and users in the signed-in AD environment and offers the
# tool actions (LAPS password, AD Tools) for each match. The tools open with the name already searched.
# ---------------------------------------------------------------------
$script:DashboardSearchState = @{ Operation = $null }
$script:DashboardToolPaths = @{ LAPS = 'LAPSLookup\LAPSLookup_GUI.ps1'; ADTools = 'ADTools\ADTools_GUI.ps1' }

function ConvertTo-DashboardLdapValue {
    param([string]$Text)
    $escaped = $Text.Replace('\', '\5c').Replace('*', '\2a').Replace('(', '\28').Replace(')', '\29')
    return $escaped.Replace([string][char]0, '\00')
}

function Invoke-DashboardSearchRead {
    param($Request, $Progress)
    $ErrorActionPreference = 'Stop'
    Import-Module -Name $Request.ModulePath -Force -ErrorAction Stop
    # A validated context is reused between searches (no new jump-server session each time); computers and users
    # are read in one round trip. A stale cached session is dropped and the search retried once on a fresh one.
    $q = $Request.Query
    $batch = @(
        [pscustomobject]@{ Command = 'Get-ADComputer'; Parameters = @{
            LDAPFilter = "(|(name=$q*)(dnshostname=$q*))"; Properties = @('OperatingSystem', 'Enabled', 'DistinguishedName'); ResultSetSize = 8 } }
        [pscustomobject]@{ Command = 'Get-ADUser'; Parameters = @{
            LDAPFilter = "(&(objectCategory=person)(|(samaccountname=$q*)(displayname=*$q*)(userprincipalname=$q*)(mail=$q*)))"
            Properties = @('DisplayName', 'Enabled', 'LockedOut', 'mail', 'Department', 'DistinguishedName'); ResultSetSize = 8 } }
    )
    $context = Enter-SupportToolsAdContext -Profile $Request.Profile -Credential $Request.Credential
    try {
        try { $answers = Invoke-SupportToolsAdCommandBatch -Context $context -Requests $batch }
        catch {
            if (-not ($context.PSObject.Properties['CacheKey'] -and $context.CacheKey -and $context.Session)) { throw }
            $context | Add-Member -NotePropertyName Broken -NotePropertyValue $true -Force
            Exit-SupportToolsAdContext $context   # a broken context is closed and dropped from the cache
            $context =Enter-SupportToolsAdContext -Profile $Request.Profile -Credential $Request.Credential
            $answers = Invoke-SupportToolsAdCommandBatch -Context $context -Requests $batch
        }
        $computers = @($answers[0]); $users = @($answers[1])
        $shortOu = { param($dn) $parts = @(([string]$dn -split ',(?=(?:OU|CN)=)') | Where-Object { $_ -like 'OU=*' } | ForEach-Object { $_.Substring(3) }); if ($parts.Count) { ($parts | Select-Object -First 3) -join ' / ' } else { '' } }
        return [pscustomobject]@{
            Computers = @($computers | ForEach-Object { [pscustomobject]@{ Name = [string]$_.Name; Os = [string]$_.OperatingSystem; Enabled = [bool]$_.Enabled; Ou = (& $shortOu $_.DistinguishedName) } })
            Users = @($users | ForEach-Object { [pscustomobject]@{ Sam = [string]$_.SamAccountName; Display = [string]$_.DisplayName; Enabled = [bool]$_.Enabled; Locked = [bool]$_.LockedOut; Mail = [string]$_.mail; Department = [string]$_.Department; Ou = (& $shortOu $_.DistinguishedName) } })
        }
    }
    finally { Exit-SupportToolsAdContext $context }
}

function Add-DashboardResultRow {
    # One result card: glyph, title, detail line and the action buttons ($Actions = @{ Label; Tool; Query }).
    param([string]$Glyph, [string]$Accent, [string]$Title, [string]$Detail, [object[]]$Actions, [string]$DetailColor = '#969696', [Windows.Controls.Panel]$Panel, [switch]$PassThru)
    if (-not $Panel) { $Panel = $ResultsPanel }
    $converter = [System.Windows.Media.BrushConverter]::new()
    $card = New-Object Windows.Controls.Border
    $card.Background = $converter.ConvertFromString('#383838'); $card.CornerRadius = [Windows.CornerRadius]::new(8)
    $card.Padding = [Windows.Thickness]::new(10, 8, 10, 8); $card.Margin = [Windows.Thickness]::new(0, 0, 0, 6)
    $grid = New-Object Windows.Controls.Grid
    foreach ($width in 'Auto', '*', 'Auto') {
        $column = New-Object Windows.Controls.ColumnDefinition
        $column.Width = if ($width -eq '*') { [Windows.GridLength]::new(1, 'Star') } else { [Windows.GridLength]::Auto }
        [void]$grid.ColumnDefinitions.Add($column)
    }
    $icon = New-Object Windows.Controls.TextBlock
    $icon.Text = $Glyph; $icon.FontFamily = $window.Resources['IconFont']; $icon.FontSize = 20
    $icon.Foreground = $converter.ConvertFromString($Accent); $icon.VerticalAlignment = 'Center'; $icon.Margin = [Windows.Thickness]::new(0, 0, 12, 0)
    [void]$grid.Children.Add($icon)
    $text = New-Object Windows.Controls.StackPanel
    [Windows.Controls.Grid]::SetColumn($text, 1); $text.VerticalAlignment = 'Center'
    $name = New-Object Windows.Controls.TextBlock
    $name.Text = $Title; $name.FontWeight = 'SemiBold'; $name.Foreground = [Windows.Media.Brushes]::White; $name.TextTrimming = 'CharacterEllipsis'
    [void]$text.Children.Add($name)
    if ($Detail) {
        $line = New-Object Windows.Controls.TextBlock
        $line.Text = $Detail; $line.FontSize = 11; $line.Foreground = $converter.ConvertFromString($DetailColor); $line.TextTrimming = 'CharacterEllipsis'
        [void]$text.Children.Add($line)
    }
    [void]$grid.Children.Add($text)
    $buttons = New-Object Windows.Controls.StackPanel
    [Windows.Controls.Grid]::SetColumn($buttons, 2); $buttons.Orientation = 'Horizontal'; $buttons.VerticalAlignment = 'Center'
    foreach ($action in @($Actions)) {
        $button = New-Object Windows.Controls.Button
        $button.Style = $window.Resources['ChipButton']; $button.Content = $action.Label; $button.MinWidth = 96
        $button.Tag = [pscustomobject]@{ Tool = $action.Tool; Query = $action.Query }
        $button.Add_Click({
            param($sender, $eventArgs)
            $tool = [string]$sender.Tag.Tool
            if ($tool -eq 'Unlock') { Start-DashboardUnlock -Sam ([string]$sender.Tag.Query); return }
            Invoke-Tool -RelativePath $script:DashboardToolPaths[$tool] -ToolKey $tool -Query ([string]$sender.Tag.Query)
        })
        [void]$buttons.Children.Add($button)
    }
    [void]$grid.Children.Add($buttons)
    $card.Child = $grid
    $card.Tag = [pscustomobject]@{ Detail = $(if ($Detail) { $line } else { $null }); Icon = $icon; Buttons = $buttons }
    [void]$Panel.Children.Add($card)
    if ($PassThru) { return $card }
}

function Show-DashboardSearchResults {
    param([string]$Query, $Result)
    $ResultsPanel.Children.Clear()
    $count = 0
    if ($Result) {
        foreach ($computer in @($Result.Computers)) {
            $count++
            $detail = (@($computer.Os, $(if ($computer.Enabled) { 'Enabled' } else { 'Disabled' }), $computer.Ou) | Where-Object { $_ }) -join '  |  '
            Add-DashboardResultRow -Glyph ([string][char]0xE7F8) -Accent '#7FB8F5' -Title $computer.Name -Detail $detail -Actions @(
                @{ Label = 'LAPS PASSWORD'; Tool = 'LAPS'; Query = $computer.Name }, @{ Label = 'AD TOOLS'; Tool = 'ADTools'; Query = $computer.Name })
        }
        foreach ($user in @($Result.Users)) {
            $count++
            $title = if ($user.Display) { '{0}  ({1})' -f $user.Display, $user.Sam } else { $user.Sam }
            $state = @($(if ($user.Locked) { 'LOCKED OUT' } elseif ($user.Enabled) { 'Enabled' } else { 'Disabled' }), $user.Department, $user.Mail, $user.Ou) | Where-Object { $_ }
            $userActions = @(@{ Label = 'AD TOOLS'; Tool = 'ADTools'; Query = $user.Sam })
            if ($user.Locked) { $userActions = @(@{ Label = 'UNLOCK'; Tool = 'Unlock'; Query = $user.Sam }) + $userActions }
            Add-DashboardResultRow -Glyph ([string][char]0xE77B) -Accent $(if ($user.Locked) { '#FF7878' } else { '#F5A524' }) -Title $title -Detail ($state -join '  |  ') -DetailColor $(if ($user.Locked) { '#FF7878' } else { '#969696' }) -Actions $userActions
        }
    }
    $ResultsTitle.Text = if ($count -eq 0) { "No directory match for '$Query'." } else { "$count match(es) for '$Query'" }
    # Entra-only devices are not in AD: LAPS also looks them up in Entra ID / Intune.
    Add-DashboardResultRow -Glyph ([string][char]0xE721) -Accent '#969696' -Title "Look up '$Query' as a device in LAPS" -Detail 'Also searches Entra ID / Intune (devices that are not in Active Directory).' -Actions @(
        @{ Label = 'LAPS PASSWORD'; Tool = 'LAPS'; Query = $Query })
}

function Start-DashboardSearch {
    $query = $SearchBox.Text.Trim()
    if ($query.Length -lt 2) { $StatusText.Text = 'Type at least two characters to search.'; return }
    Stop-SupportToolsBackgroundRead -State $script:DashboardSearchState
    $ResultsCard.Visibility = [Windows.Visibility]::Visible
    $ResultsPanel.Children.Clear()
    $session = Get-SupportToolsSession
    if (-not $session) {
        Show-DashboardSearchResults -Query $query -Result $null
        $ResultsTitle.Text = "Sign in to an AD environment to search the directory. You can still open LAPS for '$query'."
        return
    }
    $ResultsTitle.Text = "Searching '$query'..."
    $SearchProgress.Visibility = [Windows.Visibility]::Visible
    $SearchButton.IsEnabled = $false
    $request = @{ Query = (ConvertTo-DashboardLdapValue $query); Profile = $session.Profile; Credential = $session.Credential; ModulePath = (Join-Path $Global:ToolRoot 'Core\SupportTools.JumpServer.psm1') }
    try {
        $null = Start-SupportToolsBackgroundRead -Dispatcher $window.Dispatcher -State $script:DashboardSearchState `
            -Worker ${function:Invoke-DashboardSearchRead} -Arguments @($request) -Context $query `
            -OnSuccess { param($Result, $Context) Show-DashboardSearchResults -Query $Context -Result @($Result)[0]; $StatusText.Text = 'Search completed.' } `
            -OnError {
                param($Failure, $Context)
                $message = Get-SupportToolsErrorMessage -ErrorRecord $Failure
                Write-SupportToolsLog -Level Warning -Message "Dashboard search failed: $message"
                Show-DashboardSearchResults -Query $Context -Result $null
                $ResultsTitle.Text = "Directory search failed: $message"
                $StatusText.Text = 'Directory search failed.'
            } `
            -OnFinished { param($Context) $SearchProgress.Visibility = [Windows.Visibility]::Collapsed; $SearchButton.IsEnabled = $true }
    }
    catch {
        $SearchProgress.Visibility = [Windows.Visibility]::Collapsed; $SearchButton.IsEnabled = $true
        $ResultsTitle.Text = "Directory search failed: $($_.Exception.Message)"
    }
}

function Clear-DashboardSearch {
    Stop-SupportToolsBackgroundRead -State $script:DashboardSearchState
    $SearchBox.Text = ''
    $ResultsPanel.Children.Clear()
    $ResultsCard.Visibility = [Windows.Visibility]::Collapsed
    $SearchProgress.Visibility = [Windows.Visibility]::Collapsed
    $SearchButton.IsEnabled = $true
}

$SearchButton.Add_Click({ Start-DashboardSearch })
$SearchClearButton.Add_Click({ Clear-DashboardSearch; $SearchBox.Focus() | Out-Null })
$SearchBox.Add_TextChanged({
    $has = $SearchBox.Text.Length -gt 0
    $SearchHint.Visibility = if ($has) { [Windows.Visibility]::Collapsed } else { [Windows.Visibility]::Visible }
    $SearchClearButton.Visibility = if ($has) { [Windows.Visibility]::Visible } else { [Windows.Visibility]::Collapsed }
})
$SearchBox.Add_KeyDown({
    param($sender, $eventArgs)
    if ($eventArgs.Key -eq 'Return') { $eventArgs.Handled = $true; Start-DashboardSearch }
    elseif ($eventArgs.Key -eq 'Escape') { $eventArgs.Handled = $true; Clear-DashboardSearch }
})
$window.Add_ContentRendered({ $SearchBox.Focus() | Out-Null })
# ---------------------------------------------------------------------
# Unlock and lockout alerts: the AD Lockout Monitor Agent publishes the accounts it sees locked out.
# The dashboard shows them in a red card (and a badge on the monitor icon) with an UNLOCK button, and
# search results offer UNLOCK for any locked user. The unlock uses the signed-in AD session, verifies the
# result and writes the same unlock audit log as the Console.
# ---------------------------------------------------------------------
$script:DashboardUnlockState = @{ Operation = $null }
$script:AgentEnsureState = @{ Operation = $null }
$script:UnlockedSams = @{}
$script:LockoutSignature = $null
$script:LockoutFirstRead = $true
$script:LockoutRuntimeRoot = Join-Path $env:LOCALAPPDATA 'EssilorLuxotticaSupportTools\ADLockoutMonitor'

function Invoke-DashboardUnlockRead {
    param($Request, $Progress)
    $ErrorActionPreference = 'Stop'
    Import-Module -Name $Request.ModulePath -Force -ErrorAction Stop
    Import-Module -Name $Request.ConsoleModulePath -Force -ErrorAction Stop
    # Get-ADLockoutTier lives in the Core module; the background runspace does not inherit the dashboard's modules.
    $moduleDirectory = Split-Path -Parent $Request.ConsoleModulePath
    if ($moduleDirectory) { Import-Module -Name (Join-Path $moduleDirectory 'ADLockoutMonitor.Core.psm1') -Force -ErrorAction Stop }
    $context = Enter-SupportToolsAdContext -Profile $Request.Profile -Credential $Request.Credential
    try {
        $lookup = @{ LDAPFilter = "(samaccountname=$($Request.SamFilter))"; Properties = @('LockedOut', 'DistinguishedName', 'ObjectGUID') }
        try { $found = @(Invoke-SupportToolsAdCommand -Context $context -Command 'Get-ADUser' -Parameters $lookup) }
        catch {
            # Read-only lookup: a stale cached session is dropped and the lookup retried once on a fresh one (never the unlock itself).
            if (-not ($context.PSObject.Properties['CacheKey'] -and $context.CacheKey -and $context.Session)) { throw }
            $context | Add-Member -NotePropertyName Broken -NotePropertyValue $true -Force
            Exit-SupportToolsAdContext $context
            $context = Enter-SupportToolsAdContext -Profile $Request.Profile -Credential $Request.Credential
            $found = @(Invoke-SupportToolsAdCommand -Context $context -Command 'Get-ADUser' -Parameters $lookup)
        }
        if ($found.Count -ne 1) { throw "Account '$($Request.Sam)' was not found (or is ambiguous)." }
        $user = $found[0]
        $failure = $null; $verified = $false
        # Same rule as the Console: T2 accounts are unlocked with the AD2 administrative account, T3 with AD3.
        $tier = Get-ADLockoutTier -DistinguishedName ([string]$user.DistinguishedName)
        $adminType = switch ($tier) { 'T2' { 'AD2' } 'T3' { 'AD3' } default { $null } }
        if (-not $adminType) { throw "'$($Request.Sam)' is not in a T2/T3 organizational unit. Unlock it from the AD Lockout Monitor Console." }
        $adminCredential = if ($adminType -eq 'AD2') { $Request.Ad2 } else { $Request.Ad3 }
        if (-not $adminCredential) { throw "'$($Request.Sam)' is a $tier account: sign in the $adminType account first (use $adminType LOGIN in the dashboard)." }
        try {
            $null = Invoke-SupportToolsAdCommand -Context $context -Command 'Unlock-ADAccount' -Credential $adminCredential -Parameters @{ Identity = [string]$user.DistinguishedName }
            $after = @(Invoke-SupportToolsAdCommand -Context $context -Command 'Get-ADUser' -Parameters @{ Identity = [string]$user.DistinguishedName; Properties = @('LockedOut') })
            $verified = ($after.Count -eq 1) -and (-not [bool]$after[0].LockedOut)
            if (-not $verified) { $failure = 'The unlock completed but the account still reads as locked out (replication may take a moment).' }
        }
        catch { $failure = $_.Exception.Message }
        try {
            Write-ADLockoutUnlockAuditEntry -RuntimeRoot $Request.RuntimeRoot -TargetSamAccountName $Request.Sam -TargetObjectGuid ([string]$user.ObjectGUID) `
                -TargetDistinguishedName ([string]$user.DistinguishedName) -PerformedByAccount $adminCredential.UserName -ConsoleUser ([Environment]::UserName) `
                -Result $(if ($verified) { 'Success' } else { 'Failed' }) -ErrorMessage $failure -PostUnlockConfirmedUnlocked $verified
        } catch { }
        return [pscustomobject]@{ Sam = $Request.Sam; Success = $verified; Error = $failure }
    }
    finally { Exit-SupportToolsAdContext $context }
}

function Invoke-DashboardAgentEnsureRead {
    param($Request, $Progress)
    $ErrorActionPreference = 'Stop'
    Import-Module -Name $Request.ConsoleModulePath -Force -ErrorAction Stop
    Start-ADLockoutMonitorAgentIfNeeded -RuntimeRoot $Request.RuntimeRoot -NetworkCredential $Request.Credential -Domain $Request.Domain
}

function Start-DashboardAgentEnsure {
    # Silent: the monitor Agent must run on every computer that opens the dashboard. Result goes to the log only.
    $request = @{ RuntimeRoot = $script:LockoutRuntimeRoot; ConsoleModulePath = (Join-Path $Global:ToolRoot 'ADLockoutMonitor\Modules\ADLockoutMonitor.Console.psm1'); Credential = $null; Domain = '' }
    try {
        # Direct route only: a jump server is reached from the Console, not from the Agent.
        $environment = Get-SupportToolsSession
        if ($environment -and $environment.Credential -and -not $environment.Profile.JumpServer) {
            $request.Credential = $environment.Credential
            $controller = [string]$environment.Profile.DomainController
            if ($controller -match '^[^.]+\.(.+)$') { $request.Domain = $Matches[1] }
        }
    } catch { }
    try {
        $null = Start-SupportToolsBackgroundRead -Dispatcher $window.Dispatcher -State $script:AgentEnsureState `
            -Worker ${function:Invoke-DashboardAgentEnsureRead} -Arguments @($request) `
            -OnSuccess { param($Result, $Context) } `
            -OnError { param($Failure, $Context) try { Write-SupportToolsLog -Level Warning -Message ('Monitor Agent could not be started automatically: ' + $Failure.Exception.Message) } catch { } }
    } catch { }
}

function Invoke-DashboardDirectUnlockRead {
    # The Console's own route: the account is identified by the Agent's ObjectGuid, the unlock runs on the
    # directory server with the AD2 (T2) / AD3 (T3) account. No AD environment sign-in is needed, so it works
    # on any computer that can run the Console.
    param($Request, $Progress)
    $ErrorActionPreference = 'Stop'
    $modules = $Request.ModuleRoot
    Import-Module (Join-Path $modules 'ADLockoutMonitor.Core.psm1') -Force -ErrorAction Stop
    Import-Module (Join-Path $modules 'ADLockoutMonitor.Console.psm1') -Force -ErrorAction Stop
    Import-Module (Join-Path $modules 'ADLockoutMonitor.Ad.psm1') -Force -ErrorAction Stop
    $pdc = Get-ADLockoutPdc -PreferredServer $Request.DirectoryHint
    $failure = $null
    try { $result = Invoke-ADLockoutAccountUnlock -ObjectGuid $Request.ObjectGuid -Pdc $pdc -Credential $Request.Credential -UnlockServer $Request.DirectoryHint }
    catch { $result = [pscustomobject]@{ UnlockSucceeded = $false; VerifiedUnlocked = $false; Server = $pdc; Error = $_.Exception.Message } }
    $verified = [bool]($result.UnlockSucceeded -and $result.VerifiedUnlocked)
    $failure = if ($verified) { $null } else { [string]$result.Error }
    try {
        Write-ADLockoutUnlockAuditEntry -RuntimeRoot $Request.RuntimeRoot -TargetSamAccountName $Request.Sam -TargetObjectGuid $Request.ObjectGuid `
            -TargetDistinguishedName $Request.DistinguishedName -PerformedByAccount $Request.Credential.UserName -ConsoleUser ([Environment]::UserName) `
            -Result $(if ($verified) { 'Success' } else { 'Failed' }) -ErrorMessage $failure -PostUnlockConfirmedUnlocked $verified
    } catch { }
    [pscustomobject]@{ Sam = $Request.Sam; Success = $verified; Error = $failure }
}

function Get-DashboardLockoutItem {
    param([string]$Sam)
    try {
        $statePath = Join-Path $script:LockoutRuntimeRoot 'current-lockouts.json'
        if (-not (Test-Path -LiteralPath $statePath)) { return $null }
        return @((Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json).Items | Where-Object { $_ -and $_.SamAccountName -ieq $Sam -and $_.ObjectGuid } | Select-Object -First 1)[0]
    } catch { return $null }
}

function Start-DashboardUnlock {
    param([string]$Sam)
    if ([string]::IsNullOrWhiteSpace($Sam)) { return }
    $session = Get-SupportToolsSession
    $lockoutItem = Get-DashboardLockoutItem -Sam $Sam
    if (-not $session -and -not $lockoutItem) { $StatusText.Text = 'Sign in to an AD environment to unlock accounts that the AD Lockout Monitor does not list.'; return }
    if ($script:DashboardUnlockState.Operation) { $StatusText.Text = 'Another unlock is still running.'; return }
    $config = $null
    try { $config = Get-Content -LiteralPath (Join-Path $script:LockoutRuntimeRoot 'config.json') -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
    if ($config -and $config.PSObject.Properties['UnlockEnabled'] -and -not [bool]$config.UnlockEnabled) { $StatusText.Text = 'Unlock is disabled in the AD Lockout Monitor settings (UnlockEnabled).'; return }
    $answer = [Windows.MessageBox]::Show($window, "Unlock the account '$Sam'?`n`nIt is unlocked with your AD2 (T2) or AD3 (T3) account, as in the Console, and recorded in the unlock audit log.", 'Unlock account', [Windows.MessageBoxButton]::YesNo, [Windows.MessageBoxImage]::Question)
    if ($answer -ne [Windows.MessageBoxResult]::Yes) { return }
    if ($lockoutItem) {
        # Direct route (same as the Console), independent of the AD environment sign-in.
        $type = switch ([string]$lockoutItem.Tier) { 'T2' { 'AD2' } 'T3' { 'AD3' } default { $null } }
        if (-not $type) { $StatusText.Text = "'$Sam' is not a T2/T3 account. Unlock it from the AD Lockout Monitor Console."; return }
        $credential = Get-SupportToolsAdminCredential -Type $type
        if (-not $credential) {
            if (-not (Request-DashboardAdminSignIn -Type $type)) { return }
            $credential = Get-SupportToolsAdminCredential -Type $type
            if (-not $credential) { return }
        }
        $hint = $null
        if ($config -and $config.PSObject.Properties['PreferredDirectoryServer'] -and $config.PreferredDirectoryServer) { $hint = [string]$config.PreferredDirectoryServer }
        elseif ($session -and $session.Profile.DomainController) { $hint = [string]$session.Profile.DomainController }
        $directRequest = @{
            Sam = $Sam; ObjectGuid = [string]$lockoutItem.ObjectGuid; DistinguishedName = [string]$lockoutItem.DistinguishedName
            Credential = $credential; DirectoryHint = $hint; RuntimeRoot = $script:LockoutRuntimeRoot
            ModuleRoot = (Join-Path $Global:ToolRoot 'ADLockoutMonitor\Modules')
        }
        $StatusText.Text = "Unlocking $Sam with $($credential.UserName)..."
        try {
            $null = Start-SupportToolsBackgroundRead -Dispatcher $window.Dispatcher -State $script:DashboardUnlockState `
                -Worker ${function:Invoke-DashboardDirectUnlockRead} -Arguments @($directRequest) -Context $Sam `
                -OnSuccess {
                    param($Result, $Context)
                    $outcome = @($Result)[0]
                    if ($outcome -and $outcome.Success) {
                        $script:UnlockedSams[$Context.ToLowerInvariant()] = [datetime]::UtcNow
                        $StatusText.Text = "Unlocked $Context."
                        Update-DashboardLockouts
                        if ($SearchBox.Text.Trim().Length -ge 2 -and $ResultsCard.Visibility -eq [Windows.Visibility]::Visible) { Start-DashboardSearch }
                    }
                    else {
                        $StatusText.Text = "Could not unlock $Context."
                        Show-Message ("Could not unlock '$Context':`n" + $(if ($outcome) { $outcome.Error } else { 'No result.' })) 'Unlock account' 'Error'
                    }
                } `
                -OnError {
                    param($Failure, $Context)
                    $message = Get-SupportToolsErrorMessage -ErrorRecord $Failure
                    Write-SupportToolsLog -Level Warning -Message "Dashboard unlock failed: $message"
                    $StatusText.Text = "Could not unlock $Context."
                    Show-Message ("Could not unlock '$Context':`n$message") 'Unlock account' 'Error'
                }
        }
        catch { $StatusText.Text = "Could not unlock $Sam`: $($_.Exception.Message)" }
        return
    }
    $StatusText.Text = "Unlocking $Sam..."
    $operator = if ($session.Credential) { [string]$session.Credential.UserName } else { [Environment]::UserName }
    $request = @{
        Sam = $Sam; SamFilter = (ConvertTo-DashboardLdapValue $Sam); Profile = $session.Profile; Credential = $session.Credential; Operator = $operator
        Ad2 = (Get-SupportToolsAdminCredential -Type AD2); Ad3 = (Get-SupportToolsAdminCredential -Type AD3)
        RuntimeRoot = $script:LockoutRuntimeRoot
        ModulePath = (Join-Path $Global:ToolRoot 'Core\SupportTools.JumpServer.psm1')
        ConsoleModulePath = (Join-Path $Global:ToolRoot 'ADLockoutMonitor\Modules\ADLockoutMonitor.Console.psm1')
    }
    try {
        $null = Start-SupportToolsBackgroundRead -Dispatcher $window.Dispatcher -State $script:DashboardUnlockState `
            -Worker ${function:Invoke-DashboardUnlockRead} -Arguments @($request) -Context $Sam `
            -OnSuccess {
                param($Result, $Context)
                $outcome = @($Result)[0]
                if ($outcome -and $outcome.Success) {
                    $script:UnlockedSams[$Context.ToLowerInvariant()] = [datetime]::UtcNow
                    $StatusText.Text = "Unlocked $Context."
                    Update-DashboardLockouts
                    if ($SearchBox.Text.Trim().Length -ge 2 -and $ResultsCard.Visibility -eq [Windows.Visibility]::Visible) { Start-DashboardSearch }
                }
                else {
                    $StatusText.Text = "Could not unlock $Context."
                    Show-Message ("Could not unlock '$Context':`n" + $(if ($outcome) { $outcome.Error } else { 'No result.' })) 'Unlock account' 'Error'
                }
            } `
            -OnError {
                param($Failure, $Context)
                $message = Get-SupportToolsErrorMessage -ErrorRecord $Failure
                Write-SupportToolsLog -Level Warning -Message "Dashboard unlock failed: $message"
                $StatusText.Text = "Could not unlock $Context."
                Show-Message ("Could not unlock '$Context':`n$message") 'Unlock account' 'Error'
            }
    }
    catch { $StatusText.Text = "Could not unlock $Sam`: $($_.Exception.Message)" }
}

# Locked-out rows are kept by OccurrenceId: new lockouts slide in, an unlocked account turns green with a check
# mark and then fades out. $script:DashboardAnimate = $false removes rows immediately (tests).
$script:DashboardAnimate = $true
$script:LockoutRows = @{}
$script:LockoutOrder = @()
$script:LockoutStamp = ''

function Get-DashboardLockoutAge {
    param($Item)
    try {
        $span = [datetime]::UtcNow - ([datetime]$Item.LockoutUtc).ToUniversalTime()
        if ($span.TotalHours -ge 1) { return ('locked {0}h {1}m ago' -f ([int]$span.Hours + 24 * [int]$span.Days), $span.Minutes) }
        return ('locked {0}m ago' -f [int][math]::Max(0, [math]::Floor($span.TotalMinutes)))
    } catch { return '' }
}

function Get-DashboardLockoutDetail {
    param($Item)
    $ou = ''
    $ouParts = @(([string]$Item.DistinguishedName -split ',(?=(?:OU|CN)=)') | Where-Object { $_ -like 'OU=*' } | ForEach-Object { $_.Substring(3) })
    if ($ouParts.Count) { $ou = ($ouParts | Select-Object -First 3) -join ' / ' }
    return (@((Get-DashboardLockoutAge $Item), [string]$Item.Tier, $ou) | Where-Object { $_ }) -join '  |  '
}

function Hide-DashboardLockoutCardIfEmpty {
    if ($LockoutPanel.Children.Count -eq 0 -and $script:LockoutRows.Count -eq 0) {
        $LockoutCard.Visibility = [Windows.Visibility]::Collapsed
        $LockoutBadge.Visibility = [Windows.Visibility]::Collapsed
    }
}

function Complete-DashboardLockoutRow {
    # The account was unlocked: success colours and check mark, a short pause, then the row fades and collapses.
    param([Windows.Controls.Border]$Card)
    if (-not $Card) { return }
    if (-not $script:DashboardAnimate) { $LockoutPanel.Children.Remove($Card); return }
    $converter = [System.Windows.Media.BrushConverter]::new()
    $parts = $Card.Tag
    try {
        $Card.Background = $converter.ConvertFromString('#1F4D35')
        if ($parts.Icon) { $parts.Icon.Text = [string][char]0xE73E; $parts.Icon.Foreground = $converter.ConvertFromString('#5FD38A') }
        if ($parts.Detail) { $parts.Detail.Text = 'Unlocked'; $parts.Detail.Foreground = $converter.ConvertFromString('#8FE0AE') }
        if ($parts.Buttons) { $parts.Buttons.Visibility = [Windows.Visibility]::Collapsed }
        $scale = New-Object Windows.Media.ScaleTransform(1, 1)
        $Card.LayoutTransform = $scale
        $Card.RenderTransformOrigin = [Windows.Point]::new(0.5, 0.5)
    } catch { }
    # No closures: the handlers run in the script scope (functions and controls resolve there); the row travels in Tag.
    $timer = New-Object System.Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(1100)
    $timer.Tag = $Card
    $timer.Add_Tick({
        param($sender, $eventArgs)
        $sender.Stop()
        $row = $sender.Tag
        try {
            $row.BeginAnimation([Windows.UIElement]::OpacityProperty, (New-Object Windows.Media.Animation.DoubleAnimation(1, 0, [Windows.Duration][TimeSpan]::FromMilliseconds(380))))
            $row.LayoutTransform.BeginAnimation([Windows.Media.ScaleTransform]::ScaleYProperty, (New-Object Windows.Media.Animation.DoubleAnimation(1, 0, [Windows.Duration][TimeSpan]::FromMilliseconds(380))))
            $remove = New-Object System.Windows.Threading.DispatcherTimer
            $remove.Interval = [TimeSpan]::FromMilliseconds(420)
            $remove.Tag = $row
            $remove.Add_Tick({
                param($s2, $e2)
                $s2.Stop()
                try { $LockoutPanel.Children.Remove($s2.Tag) } catch { }
                Hide-DashboardLockoutCardIfEmpty
            })
            $remove.Start()
        } catch { try { $LockoutPanel.Children.Remove($row) } catch { }; Hide-DashboardLockoutCardIfEmpty }
    })
    $timer.Start()
}

function Add-DashboardLockoutRow {
    param($Item)
    $name = if ($Item.Name -and $Item.Name -ne $Item.SamAccountName) { '{0}  ({1})' -f $Item.Name, $Item.SamAccountName } else { [string]$Item.SamAccountName }
    $card = Add-DashboardResultRow -Panel $LockoutPanel -Glyph ([string][char]0xE72E) -Accent '#FF7878' -Title $name -Detail (Get-DashboardLockoutDetail $Item) -DetailColor '#C99A9A' -PassThru -Actions @(
        @{ Label = 'UNLOCK'; Tool = 'Unlock'; Query = [string]$Item.SamAccountName }, @{ Label = 'AD TOOLS'; Tool = 'ADTools'; Query = [string]$Item.SamAccountName })
    # Newest first: the row was appended, move it to the top.
    $LockoutPanel.Children.Remove($card); $LockoutPanel.Children.Insert(0, $card)
    if ($script:DashboardAnimate -and $script:LockoutRendered) {
        $card.Opacity = 0
        $slide = New-Object Windows.Media.TranslateTransform(0, -14)
        $card.RenderTransform = $slide
        $card.BeginAnimation([Windows.UIElement]::OpacityProperty, (New-Object Windows.Media.Animation.DoubleAnimation(0, 1, [Windows.Duration][TimeSpan]::FromMilliseconds(420))))
        $slide.BeginAnimation([Windows.Media.TranslateTransform]::YProperty, (New-Object Windows.Media.Animation.DoubleAnimation(-14, 0, [Windows.Duration][TimeSpan]::FromMilliseconds(420))))
    }
    return $card
}

$script:LockoutRendered = $false
$script:MonitorRuleCache = @{ Stamp = ''; Ids = @{} }
function Get-DashboardEnabledRuleIds {
    # Enabled monitoring rules from the monitor's config.json (re-read only when the file changes). When the file cannot
    # be read the last known set is kept.
    $path = Join-Path $script:LockoutRuntimeRoot 'config.json'
    try {
        if (-not (Test-Path -LiteralPath $path)) { return @{} }
        $stamp = [string](Get-Item -LiteralPath $path).LastWriteTimeUtc.Ticks
        if ($stamp -ne $script:MonitorRuleCache.Stamp) {
            $config = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
            $ids = @{}
            foreach ($rule in @($config.MonitoringRules)) {
                if ($rule -and $rule.PSObject.Properties['Enabled'] -and $rule.Enabled -and $rule.PSObject.Properties['RuleId'] -and $rule.RuleId) { $ids[[string]$rule.RuleId] = $true }
            }
            $script:MonitorRuleCache = @{ Stamp = $stamp; Ids = $ids }
        }
    } catch { }
    return $script:MonitorRuleCache.Ids
}

function Update-DashboardLockouts {
    # Reads the Agent's published state (small local files) and reconciles the rows. Silent when the Agent is not running.
    try {
        $healthPath = Join-Path $script:LockoutRuntimeRoot 'agent-health.json'
        $statePath = Join-Path $script:LockoutRuntimeRoot 'current-lockouts.json'
        if (-not ((Test-Path -LiteralPath $healthPath) -and (Test-Path -LiteralPath $statePath))) { $items = @() }
        else {
            $health = Get-Content -LiteralPath $healthPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $fresh = $health.LastHeartbeatUtc -and (([datetime]::UtcNow - ([datetime]$health.LastHeartbeatUtc).ToUniversalTime()).TotalMinutes -lt 10)
            $items = if ($fresh) { @((Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json).Items) } else { @() }
        }
    }
    catch { return }
    foreach ($key in @($script:UnlockedSams.Keys)) { if (([datetime]::UtcNow - $script:UnlockedSams[$key]).TotalMinutes -gt 3) { $script:UnlockedSams.Remove($key) } }
        # Same rule as the Console's Active Lockouts: only accounts matched by an enabled monitoring rule, one row per account.
    $enabledRules = Get-DashboardEnabledRuleIds
    $items = @($items | Where-Object {
        $_ -and $_.SamAccountName -and -not $script:UnlockedSams.ContainsKey(([string]$_.SamAccountName).ToLowerInvariant()) -and
        (@(if ($_.PSObject.Properties['MatchedRuleIds']) { $_.MatchedRuleIds } else { @() }) | Where-Object { $enabledRules.ContainsKey([string]$_) }).Count -gt 0
    })
    $latestByAccount = [ordered]@{}
    foreach ($item in ($items | Sort-Object { [string]$_.LockoutUtc } -Descending)) {
        $key = if ($item.PSObject.Properties['ObjectGuid'] -and $item.ObjectGuid) { ([string]$item.ObjectGuid).ToLowerInvariant() } else { ([string]$item.SamAccountName).ToLowerInvariant() }
        if (-not $latestByAccount.Contains($key)) { $latestByAccount[$key] = $item }
    }
    $items = @($latestByAccount.Values | Sort-Object { [string]$_.LockoutUtc })
    $current = @{}; foreach ($item in $items) { $current[[string]$item.OccurrenceId] = $item }

    # Rows whose lockout is gone: unlocked.
    foreach ($id in @($script:LockoutRows.Keys)) {
        if (-not $current.ContainsKey($id)) { $card = $script:LockoutRows[$id]; $script:LockoutRows.Remove($id); Complete-DashboardLockoutRow -Card $card }
    }
    # New lockouts (oldest first, each inserted on top, so the newest ends up first).
    $newOnes = @()
    foreach ($item in ($items | Select-Object -Last 25)) {
        $id = [string]$item.OccurrenceId
        if ($script:LockoutRows.ContainsKey($id)) { continue }
        $script:LockoutRows[$id] = Add-DashboardLockoutRow -Item $item
        $newOnes += [string]$item.SamAccountName
    }
    # Ages move on every refresh.
    foreach ($id in @($script:LockoutRows.Keys)) {
        $row = $script:LockoutRows[$id]
        if ($row.Tag -and $row.Tag.Detail -and $current.ContainsKey($id)) { $row.Tag.Detail.Text = Get-DashboardLockoutDetail $current[$id] }
    }
    $script:LockoutSignature = (@($current.Keys | Sort-Object) -join ';')
    if ($items.Count -gt 0) {
        $LockoutTitle.Text = if ($items.Count -eq 1) { '1 account locked out (AD Lockout Monitor)' } else { "$($items.Count) accounts locked out (AD Lockout Monitor)" }
        $LockoutBadgeText.Text = [string]$items.Count
        $LockoutBadge.Visibility = [Windows.Visibility]::Visible
        $LockoutCard.Visibility = [Windows.Visibility]::Visible
    }
    else {
        $LockoutBadge.Visibility = [Windows.Visibility]::Collapsed
        if ($LockoutPanel.Children.Count -eq 0) { $LockoutCard.Visibility = [Windows.Visibility]::Collapsed }
        else { $LockoutTitle.Text = 'All accounts unlocked' }
    }
    if ($newOnes.Count -gt 0 -and $script:LockoutRendered) { $StatusText.Text = 'New lockout: ' + ($newOnes -join ', ') }
    $script:LockoutRendered = $true
    $script:LockoutFirstRead = $false
}

$LockoutOpenButton.Add_Click({ $ADLockoutMonitorButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent)) })
# Real-time: the Agent state files are stat-checked every second and re-read only when they change
# (plus every 15 s so the "locked N min ago" text keeps moving).
$script:LockoutTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:LockoutTimer.Interval = [TimeSpan]::FromSeconds(1)
$script:LockoutLastFull = [datetime]::MinValue
$script:LockoutTimer.Add_Tick({
    try {
        $stamp = ''
        foreach ($name in 'current-lockouts.json', 'agent-health.json') {
            $file = Join-Path $script:LockoutRuntimeRoot $name
            if (Test-Path -LiteralPath $file) { $stamp += [string](Get-Item -LiteralPath $file).LastWriteTimeUtc.Ticks + ';' }
        }
        if ($stamp -ne $script:LockoutStamp -or ([datetime]::UtcNow - $script:LockoutLastFull).TotalSeconds -ge 15) {
            $script:LockoutStamp = $stamp; $script:LockoutLastFull = [datetime]::UtcNow
            Update-DashboardLockouts
        }
    } catch { }
})
$window.Add_ContentRendered({
    if ($script:LockoutTimer.IsEnabled) { return }
    $script:LockoutTimer.Start()
    Update-DashboardLockouts
})
# ---------------------------------------------------------------------
# Update notice: a light background check of the update source (shared folder or GitHub Releases) shows
# an UPDATE button when a newer version is published. Failures stay silent; the updater has the details.
# ---------------------------------------------------------------------
$script:UpdateCheckState = @{ Operation = $null }

function Invoke-DashboardUpdateCheckRead {
    param($Request, $Progress)
    $ErrorActionPreference = 'Stop'
    Import-Module -Name $Request.ModulePath -Force -ErrorAction Stop
    Get-SupportToolsAvailableVersion -Source $Request.Source
}

function Start-DashboardUpdateCheck {
    if ($script:UpdateCheckState.Operation) { return }
    try { $source = Get-SupportToolsSource $Global:ToolRoot } catch { return }
    $request = @{ Source = $source; ModulePath = (Join-Path $Global:ToolRoot 'Core\SupportTools.Distribution.psm1') }
    try {
        $null = Start-SupportToolsBackgroundRead -Dispatcher $window.Dispatcher -State $script:UpdateCheckState `
            -Worker ${function:Invoke-DashboardUpdateCheckRead} -Arguments @($request) `
            -OnSuccess {
                param($Result, $Context)
                $latest = @($Result)[0]
                $installed = $null
                try { $installed = [version](Get-SupportToolsVersionInfo $Global:ToolRoot 'Dashboard').Suite } catch { }
                if ($latest -and $installed -and [version]$latest.Version -gt $installed) {
                    $UpdateAvailableButton.Content = "UPDATE $($latest.Version)"
                    $UpdateAvailableButton.ToolTip = "Version $($latest.Version) is available (installed: $installed). Opens the updater."
                    $UpdateAvailableButton.Visibility = [System.Windows.Visibility]::Visible
                    $StatusText.Text = "Version $($latest.Version) is available."
                }
                else { $UpdateAvailableButton.Visibility = [System.Windows.Visibility]::Collapsed }
            } `
            -OnError { param($Failure, $Context) try { Write-SupportToolsLog -Level Warning -Message "Update check failed: $($Failure.Exception.Message)" } catch { } }
    }
    catch { }
}

$UpdateAvailableButton.Add_Click({
    try {
        Start-Process -FilePath (Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe') -ArgumentList @('-NoProfile', '-STA', '-File', ('"' + (Join-Path $Global:ToolRoot 'Update-SupportTools.ps1') + '"')) -WindowStyle Hidden -ErrorAction Stop | Out-Null
        $window.Close()
    } catch { Show-Message $_.Exception.Message 'Updates' 'Error' }
})
$script:UpdateCheckTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:UpdateCheckTimer.Interval = [TimeSpan]::FromMinutes(30)
$script:UpdateCheckTimer.Add_Tick({ Start-DashboardUpdateCheck })
$window.Add_ContentRendered({
    if ($script:UpdateCheckTimer.IsEnabled) { return }
    $script:UpdateCheckTimer.Start()
    $null = $window.Dispatcher.BeginInvoke([Action]{ Start-DashboardUpdateCheck }, [System.Windows.Threading.DispatcherPriority]::ApplicationIdle)
})

$ExitButton.Add_Click({
$Global:ChildPids.Clear()
    $window.Close()
})

$window.Add_Closing({ Stop-SupportToolsBackgroundRead -State $script:DashboardReadState; if ($script:DashboardSearchState) { Stop-SupportToolsBackgroundRead -State $script:DashboardSearchState }; if ($script:UpdateCheckState) { Stop-SupportToolsBackgroundRead -State $script:UpdateCheckState }; if ($script:UpdateCheckTimer) { $script:UpdateCheckTimer.Stop() }; if ($script:LockoutTimer) { $script:LockoutTimer.Stop() }; if ($script:DashboardUnlockState) { Stop-SupportToolsBackgroundRead -State $script:DashboardUnlockState }; if ($script:GraphInstallState) { Stop-SupportToolsBackgroundRead -State $script:GraphInstallState } })
$window.Add_Closed({
$Global:ChildPids.Clear()
try { Clear-SupportToolsAdContextCache } catch { }
if ($script:StandbyTimer) { $script:StandbyTimer.Stop() }
if (Get-Command Stop-SupportToolsStandby -ErrorAction SilentlyContinue) { Stop-SupportToolsStandby }
})

# Dark title bar before the first paint, through the theme module's in-memory P/Invoke (no C# compile at startup).
try {
    $window.Add_SourceInitialized({
        try { Set-SupportToolsDarkTitleBar -Handle (New-Object Windows.Interop.WindowInteropHelper($window)).Handle } catch { }
    })
} catch { }
Update-DashboardStatus
Update-DashboardEnvironment
Update-DashboardAdmin
Update-DashboardMicrosoft

# Right after the dashboard first appears, sign in to Microsoft as well. With a cached
# session this completes silently; without the Graph modules it only reports the problem.
$script:MicrosoftStartupDone = $false
$window.Add_ContentRendered({
    if ($script:MicrosoftStartupDone) { return }
    $script:MicrosoftStartupDone = $true
    $startMicrosoft = {
        # A missing Graph module is reported by the sign-in itself (no slow module-folder scan here).
        Request-DashboardMicrosoftSignIn
    }
    $null = $window.Dispatcher.BeginInvoke([Action]$startMicrosoft, [System.Windows.Threading.DispatcherPriority]::ApplicationIdle)
})
$window.Add_ContentRendered({
    $window.Topmost = $true
    $window.Activate() | Out-Null
    $window.Topmost = $false
    $window.Activate() | Out-Null
})

function Initialize-DashboardVersionBar {
Import-Module (Join-Path $PSScriptRoot 'Core\SupportTools.Version.psm1') -ErrorAction Stop
$versionBar = Add-SupportToolsVersionBar -Window $window -Root $PSScriptRoot -Tool 'Dashboard'
$versionBar.Margin = '20,10,20,0'
$versionBar.MaxWidth = 1320
$versionBar.Background = [Windows.Media.BrushConverter]::new().ConvertFromString('#2B2B2B')
foreach ($versionControl in $versionBar.Children) {
    if ($versionControl -is [Windows.Controls.Button]) {
        $versionControl.Style = $window.Resources['SmallButton']
        $versionControl.Margin = '8,0,8,0'
    } elseif ($versionControl -is [Windows.Controls.TextBlock]) {
        $versionControl.Margin = '0,7,4,7'
        $versionControl.Foreground = [Windows.Media.BrushConverter]::new().ConvertFromString('#969696')
        $versionControl.FontSize = 11
    }
}
$updateButton = New-Object Windows.Controls.Button
$updateButton.Style = $window.Resources['SmallButton']
$updateButton.Content = 'UPDATES'; $updateButton.Margin = '8,0,0,0'
[Windows.Controls.DockPanel]::SetDock($updateButton, 'Right'); $versionBar.Children.Insert(0, $updateButton)
$updateButton.Add_Click({
    try {
        Start-Process -FilePath (Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe') -ArgumentList @('-NoProfile','-STA','-File', ('"' + (Join-Path $Global:ToolRoot 'Update-SupportTools.ps1') + '"')) -WindowStyle Hidden -ErrorAction Stop | Out-Null
        $window.Close()
    } catch { Show-Message $_.Exception.Message 'Updates' 'Error' }
})
}
$script:VersionBarDone = $false
$window.Add_ContentRendered({
    if ($script:VersionBarDone) { return }
    $script:VersionBarDone = $true
    $null = $window.Dispatcher.BeginInvoke([Action]{ Initialize-DashboardVersionBar; Initialize-DashboardWin32; Start-DashboardAgentEnsure; Start-DashboardStandby -DelaySeconds 3 }, [System.Windows.Threading.DispatcherPriority]::Background)
})
# Environment sign-in is requested before the dashboard opens. Cancelling keeps the
# dashboard usable; AD tools then ask for it when they are opened.
# While the selector is open, warm up Active Directory for the last used (direct) domain
# controller in the background, so CONNECT and the AD2 check do not pay the ~6 s first call.
try {
    $lastEnvironment = Get-SupportToolsJumpServerList
    $lastProfile = @($lastEnvironment.Profiles | Where-Object { $_.Name -ieq $lastEnvironment.LastUsed }) | Select-Object -First 1
    if ($lastProfile -and -not $lastProfile.JumpServer) { Start-SupportToolsAdWarmup -Server $lastProfile.DomainController }
} catch { }
# Right after the environment, the AD2/AD3 accounts remembered on this computer are restored
# silently (checked against the domain first). Without a remembered AD2 it is asked once;
# cancel to skip it and sign in later from the dashboard bar.
# The environment is requested before the dashboard window opens (nothing is shown behind the dialog).
# Only the slower AD2/AD3 restores run after the window is on screen.
$null = Request-DashboardEnvironment
$script:StartupSignInDone = $false
$window.Add_ContentRendered({
    if ($script:StartupSignInDone) { return }
    $script:StartupSignInDone = $true
    $null = $window.Dispatcher.BeginInvoke([Action]{
        $StatusText.Text = 'Restoring sign-ins...'
        if (Get-SupportToolsSavedAdminCredential -Type AD3) { $null = Request-DashboardAdminSignIn -Type AD3 -Silent }
        if (Get-SupportToolsSavedAdminCredential -Type AD2) { $null = Request-DashboardAdminSignIn -Type AD2 -Silent }
        if (-not (Get-SupportToolsAdminCredential -Type AD2)) { $null = Request-DashboardAdminSignIn -Type AD2 }
        Update-DashboardStatus
    }, [System.Windows.Threading.DispatcherPriority]::ApplicationIdle)
})
$window.ShowDialog() | Out-Null
