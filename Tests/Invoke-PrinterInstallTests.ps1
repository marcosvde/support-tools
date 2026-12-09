#requires -Version 5.1
[CmdletBinding()]
param()

# Actual package readers, installation scripts, runspaces and WPF callbacks.
# All driver/printer/session mutation commands below are offline fixtures.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName System.Windows.Forms
$root = Split-Path -Parent $PSScriptRoot
$ScriptRoot = Join-Path $root 'PrinterManagement'
Import-Module (Join-Path $root 'Core\SupportTools.Background.psm1') -Force -ErrorAction Stop
Import-Module (Join-Path $root 'Core\SupportTools.PrinterCatalog.psm1') -Force -DisableNameChecking -ErrorAction Stop
$tokens = $null; $errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'PrinterManagement\PrinterManagement_Remote_GUI.ps1'), [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw ($errors.Message -join '; ') }
$script:assertions = 0
function Assert-Test { param([bool]$Condition, [string]$Message) if (-not $Condition) { throw $Message }; $script:assertions++ }
function Get-TestFunction {
    param([string]$Name)
    $node = $ast.Find({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $Name}, $true)
    if (-not $node) { throw "Missing function: $Name" }
    $node.Extent.Text
}
function Get-TestStatement {
    param([string]$Prefix)
    $nodes = @($ast.EndBlock.Statements | Where-Object { $_.Extent.Text.StartsWith($Prefix) })
    if ($nodes.Count -ne 1) { throw "Missing statement: $Prefix" }
    $nodes[0].Extent.Text
}
function Wait-TestDispatcher {
    param([scriptblock]$Until, [int]$TimeoutMs = 10000)
    $frame = New-Object Windows.Threading.DispatcherFrame
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(15)
    $tick = [EventHandler]{ if ((& $Until) -or $watch.ElapsedMilliseconds -gt $TimeoutMs) { $frame.Continue = $false } }.GetNewClosure()
    $timer.Add_Tick($tick); $timer.Start()
    try { [Windows.Threading.Dispatcher]::PushFrame($frame) }
    finally { $timer.Stop(); $timer.Remove_Tick($tick) }
    if (-not (& $Until)) { throw ("Fixture timeout: {0}; stage={1}; started={2}; messages={3}; logs={4}" -f $Mode, $shared.Stage, $shared.Started, ($probe.Messages -join ' | '), ($probe.Logs -join ' | ')) }
}

$fixtureRoot = Join-Path $root ('tmp\printer-install-tests\' + [guid]::NewGuid().ToString('N'))
$driverRoot = Join-Path $fixtureRoot 'Printer Drivers'
$packagePath = Join-Path $driverRoot 'Fixture Driver'
$null = New-Item -ItemType Directory -Path $packagePath -Force
$infFile = Join-Path $packagePath 'driver.inf'
@'
[Version]
Signature="$Windows NT$"
[SourceDisksFiles.amd64]
payload.dll=1
'@ | Set-Content -LiteralPath $infFile -Encoding UTF8
Set-Content -LiteralPath (Join-Path $packagePath 'payload.dll') -Value 'Offline fixture payload' -Encoding ASCII
$catalog = [pscustomobject]@{ PRINTER = 'Fixture'; BRAND = 'Fixture'; MODEL = 'Model'; IP = '192.0.2.5' }
$driver = [pscustomobject]@{ Key = 'Fixture|Model'; PackageFolder = 'Fixture Driver'; InfPath = 'Fixture Driver\driver.inf'; DriverName = 'Fixture Driver'; InstallReady = 'Yes'; Status = 'CandidateMatched'; Confidence = 'High' }
$review = [pscustomobject]@{ BRAND = 'Fixture'; MODEL = 'Model'; Approval = 'Approved'; InstallReady = 'Yes' }
foreach ($name in @('Test-IPv4Address', 'Get-AddPrinterValidationResult', 'Get-InfPackageMissingSourceFiles', 'Get-DriverPackageSignature', 'Get-PrinterInstallPreparation')) { . ([scriptblock]::Create((Get-TestFunction $name))) }
function Write-Log { param($Message, $Level) }

try {
    foreach ($approval in @('Approved', 'TestRequired', 'Deferred', 'Unknown', 'Missing')) {
        $entry = if ($approval -eq 'Missing') { $null } else { [pscustomobject]@{ Approval = $approval } }
        $validation = Get-AddPrinterValidationResult -CatalogRow $catalog -DriverEntry $driver -ReviewEntry $entry
        Assert-Test ($validation.IsInstallAllowed -eq ($approval -eq 'Approved')) 'Production install must remain limited to Approved drivers.'
        Assert-Test ($validation.IsTestInstallAllowed -eq ($approval -in @('TestRequired', 'Missing'))) 'Test-only and missing-review behavior must preserve the existing catalog contract.'
    }
    $request = @{ CatalogRow = $catalog; DriverEntry = $driver; DriverRoot = $driverRoot }
    $info = Get-PrinterInstallPreparation $request
    Assert-Test ($info.LocalInfFull -eq $infFile -and $info.PrinterName -eq 'Fixture - Fixture Model') 'Actual preparation must resolve paths with spaces and preserve the printer name.'
    Assert-Test ($info.PackageSignature -eq (Get-DriverPackageSignature $packagePath)) 'Actual preparation must use the existing package metadata signature.'
    foreach ($mode in @('MissingPackage', 'MissingInf', 'MissingPayload', 'OutsideInf', 'AbsoluteInf', 'InvalidFolder', 'NestedFolder', 'TrailingFolder', 'InfAlias')) {
        $copy = [pscustomobject]@{ PackageFolder = $driver.PackageFolder; InfPath = $driver.InfPath; DriverName = $driver.DriverName }
        switch ($mode) {
            MissingPackage { $copy.PackageFolder = 'Missing'; $copy.InfPath = 'Missing\driver.inf' }
            MissingInf { $copy.InfPath = 'Fixture Driver\missing.inf' }
            MissingPayload { Move-Item -LiteralPath (Join-Path $packagePath 'payload.dll') -Destination (Join-Path $fixtureRoot 'payload.saved') }
            OutsideInf { $copy.InfPath = 'Fixture Driver\..\outside.inf' }
            AbsoluteInf { $copy.InfPath = $infFile }
            InvalidFolder { $copy.PackageFolder = '..' }
            NestedFolder { $copy.PackageFolder = 'Fixture Driver\nested' }
            TrailingFolder { $copy.PackageFolder = '.. ' }
            InfAlias { $copy.InfPath = 'Fixture Driver\.. \outside.inf' }
        }
        $failed = $false
        try { $null = Get-PrinterInstallPreparation @{ CatalogRow = $catalog; DriverEntry = $copy; DriverRoot = $driverRoot } } catch { $failed = $true }
        finally { if ($mode -eq 'MissingPayload') { Move-Item -LiteralPath (Join-Path $fixtureRoot 'payload.saved') -Destination (Join-Path $packagePath 'payload.dll') } }
        Assert-Test $failed 'Missing/incomplete packages and escaping catalog paths must fail before installation.'
    }
    'PASS: actual catalog approval/test-only rules, package readers/signature, missing files and bounded catalog paths.'

    function Test-InstallTransportCase {
        param([string]$Channel, [string]$Mode)
        foreach ($name in @('Invoke-PrinterInstallTransport', 'Test-PnPUtilDriverPackageSuccess')) { . ([scriptblock]::Create((Get-TestFunction $name))) }
        $fixture = @{ Copies = 0; Deletes = 0; Pnp = 0; DriverAdds = 0; PortAdds = 0; PrinterAdds = 0; SessionRemoved = 0; MarkerWrites = 0; DriverAvailable = $Mode -eq 'DriverPresent'; Added = $false; Logs = @(); Progress = @() }
        function Test-RunningAsAdministrator { $Mode -ne 'Unelevated' }
        function New-PSSession { param($ComputerName, $Credential, $ErrorAction) if ($Mode -eq 'AuthFailure') { throw 'Access is denied.' }; [pscustomobject]@{ Fixture = $true } }
        function Remove-PSSession { param($Session, $ErrorAction) $fixture.SessionRemoved++ }
        function Invoke-Command {
            param($Session, [object[]]$ArgumentList, $ScriptBlock, $ErrorAction)
            if ($ScriptBlock.ToString() -match '\$output = & \$pnpExe') { return Invoke-PrinterDriverPackageTool -InfFile $ArgumentList[0] }
            & $ScriptBlock @ArgumentList
        }
        function Invoke-PrinterDriverPackageTool {
            param($InfFile)
            $fixture.Pnp++
            $code = if ($Mode -in @('PnpFailure', 'PnpAllowed', 'PnpDriverAvailable')) { 1 } else { 0 }
            if ($Mode -eq 'PnpDriverAvailable') { $fixture.DriverAvailable = $true }
            [pscustomobject]@{ ExitCode = $code; StdOut = $(if ($Mode -eq 'PnpAllowed') { 'Driver package added successfully' } else { 'Fixture tool output' }); StdErr = '' }
        }
        function Get-PrinterDriver { param($Name, $ErrorAction) if ($fixture.DriverAvailable) { [pscustomobject]@{ Name = $Name } } }
        function Add-PrinterDriver {
            param($Name, $ErrorAction)
            $fixture.DriverAdds++
            if ($Mode -eq 'DriverDenied') { throw 'Synthetic driver denial.' }
            if ($Mode -eq 'DriverPresent') { throw 'Fixture existing-driver add response.' }
            $fixture.DriverAvailable = $true
        }
        function Get-PrinterPort { param($Name, $ErrorAction) if ($Mode -eq 'PortConflict') { [pscustomobject]@{ PrinterHostAddress = '192.0.2.99' } } }
        function Add-PrinterPort { param($Name, $PrinterHostAddress, $PortNumber, $ErrorAction) $fixture.PortAdds++ }
        function Get-Printer {
            param($Name, $ErrorAction)
            if ($Mode -eq 'PrinterExists' -or ($fixture.Added -and $Mode -ne 'VerifyMissing')) {
                [pscustomobject]@{ Name = $Name; PortName = $(if ($Mode -eq 'VerifyPort') { 'wrong-port' } else { $info.IP }); DriverName = $(if ($Mode -eq 'VerifyDriver') { 'wrong-driver' } else { $info.DriverName }) }
            }
        }
        function Add-Printer { param($Name, $DriverName, $PortName, $ErrorAction) $fixture.PrinterAdds++; if ($Mode -eq 'PrinterDenied') { throw 'Synthetic printer denial.' }; $fixture.Added = $true }
        function Test-Path {
            param($Path, $LiteralPath)
            $value = if ($LiteralPath) { $LiteralPath } else { $Path }
            if ($value -like '*.essilorluxottica-driver-source.txt') { return $Mode -in @('MarkerValid', 'MarkerStale') }
            if ($value -like '*.inf') { return $Mode -ne 'InfMissingAfterCopy' }
            return $true
        }
        function Get-Content {
            param($Path, [switch]$Raw, $ErrorAction)
            if ($Mode -eq 'MarkerValid') { return "SourceType=Package`nInfPath=$($info.InfPath)`nPackageSignature=$($info.PackageSignature)" }
            return 'Stale fixture marker'
        }
        function Get-Item { param($LiteralPath, [switch]$Force, $ErrorAction) [pscustomobject]@{ Attributes = $(if ($Mode -eq 'Reparse') { [IO.FileAttributes]::ReparsePoint } else { [IO.FileAttributes]::Directory }) } }
        function Remove-Item {
            param($LiteralPath, [switch]$Recurse, [switch]$Force, $ErrorAction)
            Assert-Test ($LiteralPath -eq 'C:\ProgramData\EssilorLuxotticaSupportTools\PrinterManagement\Drivers\Fixture Driver') 'Actual cleanup must be bounded to the captured staging package.'
            $fixture.Deletes++
            if ($Mode -eq 'CleanupFailure') { throw 'Synthetic staging cleanup failure.' }
        }
        function New-Item { param($ItemType, $Path, [switch]$Force) }
        function Copy-Item { param($LiteralPath, $Destination, $ToSession, [switch]$Recurse, [switch]$Force) $fixture.Copies++; if ($Mode -eq 'CopyFailure') { throw 'Synthetic copy failure.' } }
        function Set-Content { param($Path, $Value, $Encoding) $fixture.MarkerWrites++ }
        function Write-Host { param([Parameter(ValueFromRemainingArguments)]$Values) }
        $device = [pscustomobject]@{ Name = 'target.example.invalid'; IsLocal = $Channel -eq 'Local'; IsIntuneOnly = $true }
        $failed = $false
        try { $result = Invoke-PrinterInstallTransport -Device $device -Credential ([pscredential]::Empty) -Info $info -LogAction {param($Message,$Level) $fixture.Logs += $Message} -ProgressAction {param($Message) $fixture.Progress += $Message} }
        catch { $failed = $true; $failure = $_ }
        $success = $Mode -in @('Success', 'DriverPresent', 'MarkerValid', 'MarkerStale', 'PnpAllowed', 'PnpDriverAvailable')
        Assert-Test ($failed -ne $success) ("Actual installation must distinguish valid success and failure: {0}/{1}; Error={2}" -f $Channel, $Mode, $failure.Exception.Message)
        Assert-Test ($fixture.SessionRemoved -eq $(if ($Channel -eq 'Remote' -and $Mode -ne 'AuthFailure') { 1 } else { 0 })) 'Actual installation must remove its remote session on success/failure.'
        if ($success) { Assert-Test ($result.Status -eq 'Installed' -and $result.PrinterName -eq $info.PrinterName -and $result.DriverName -eq $info.DriverName -and $result.PortName -eq $info.IP) 'Actual installation must return the verified printer, driver and port.' }
        if ($Mode -eq 'DriverPresent') { Assert-Test ($fixture.Pnp -eq 0 -and $fixture.Copies -eq 0) 'Installed drivers must skip copy and pnputil.' }
        if ($Channel -eq 'Remote' -and $Mode -eq 'MarkerValid') { Assert-Test ($fixture.Copies -eq 0 -and $fixture.Deletes -eq 0 -and $fixture.Pnp -eq 1) 'Matching marker/INF must reuse staged files.' }
        if ($Channel -eq 'Remote' -and $Mode -in @('Success', 'MarkerStale')) { Assert-Test ($fixture.Copies -eq 1 -and $fixture.Deletes -eq 1 -and $fixture.MarkerWrites -eq 1) 'Invalid/missing markers must recopy, verify INF and rewrite the source marker.' }
        if ($Mode -in @('PnpFailure', 'DriverDenied', 'PortConflict', 'PrinterExists', 'CopyFailure', 'CleanupFailure', 'Reparse', 'InfMissingAfterCopy', 'Unelevated', 'AuthFailure')) { Assert-Test ($fixture.PrinterAdds -eq 0) 'Rejected installation stages must not create a printer.' }
        if ($Mode -eq 'AuthFailure') { Assert-Test ([bool]$failure.Exception.Data['PrinterInstallCredentialRejected']) 'Entra authentication rejection must be returned as explicit credential evidence.' }
        if ($Mode -eq 'Reparse') { Assert-Test ($fixture.Deletes -eq 0 -and $fixture.Copies -eq 0) 'Reparse staging must not be deleted or recopied.' }
    }
    foreach ($channel in @('Local', 'Remote')) {
        foreach ($mode in @('Success', 'DriverPresent', 'PnpFailure', 'PnpAllowed', 'PnpDriverAvailable', 'DriverDenied', 'PortConflict', 'PrinterExists', 'PrinterDenied', 'VerifyMissing', 'VerifyPort', 'VerifyDriver')) { Test-InstallTransportCase $channel $mode }
    }
    Test-InstallTransportCase Local Unelevated
    foreach ($mode in @('MarkerValid', 'MarkerStale', 'CopyFailure', 'CleanupFailure', 'Reparse', 'InfMissingAfterCopy', 'AuthFailure')) { Test-InstallTransportCase Remote $mode }
    'PASS: actual local/WinRM install scripts, driver/marker reuse, bounded staging cleanup, copy/INF failures, pnputil outcomes, duplicate printers, final verification and session cleanup.'

    function Test-InstallGuiCase {
        param([string]$Mode)
        . ([scriptblock]::Create((Get-TestStatement '[xml]$xaml =')))
        $reader = New-Object Xml.XmlNodeReader $xaml
        $window = [Windows.Markup.XamlReader]::Load($reader)
        foreach ($node in $xaml.SelectNodes('//*[@Name]')) { Set-Variable -Name $node.Name -Value $window.FindName($node.Name) }
        $DriverRoot = $driverRoot
        $global:CurrentDevice = [pscustomobject]@{ Name = 'target.example.invalid'; IsLocal = $Mode -in @('Local', 'LocalDenied', 'LocalApproval', 'LocalApprovalFailure'); IsIntuneOnly = $Mode -in @('AuthRejected', 'NewCredential') }
        $global:IsBusy = $false; $global:CurrentLocalCredential = $null
        $global:RemoteWriteActionsAvailable = $true; $global:LastInventoryMethod = 'Fixture'
        $script:PrinterWriteState = @{ Operation = $null }; $script:PrinterReadState = @{ Operation = $null }
        $script:PrinterWritePending = $false; $script:PrinterWindowClosed = $false
        $row = [pscustomobject]@{ PRINTER = 'Fixture'; BRAND = 'Fixture'; MODEL = 'Model'; IP = '192.0.2.5' }
        $draft = [pscustomobject]@{ Key = 'Fixture|Model'; PackageFolder = 'Fixture Driver'; InfPath = 'Fixture Driver\driver.inf'; DriverName = 'Fixture Driver'; InstallReady = 'Yes'; Status = 'CandidateMatched'; Confidence = 'High' }
        $approval = [pscustomobject]@{ BRAND = 'Fixture'; MODEL = 'Model'; Approval = $(if ($Mode -eq 'TestOnly') { 'TestRequired' } elseif ($Mode -eq 'Deferred') { 'Deferred' } else { 'Approved' }) }
        $global:DriverDraftEntries = @($draft); $global:DriverReviewEntries = @($approval)
        $uiThread = [Threading.Thread]::CurrentThread.ManagedThreadId
        $probe = @{ Messages = @(); Logs = @(); Prompts = 0; Confirms = 0; Refresh = 0; UiTicks = 0; SignatureAtConfirm = ''; WrongThread = $false }
        $shared = [hashtable]::Synchronized(@{ Stage = ''; Started = $false; Installs = 0; Finally = 0; Gate = $false; WorkerThread = 0; Mode = $Mode; Device = ''; Printer = ''; Prepared = 0 })
        foreach ($name in @('Set-Busy', 'Update-ActionButtons', 'Test-PrinterRowIsTcpIp', 'Test-IPv4Address', 'Get-ObjectValue', 'Test-PrinterInventoryTarget', 'Get-AddPrinterValidationResult', 'Copy-PrinterInstallRecord', 'New-PrinterInstallContext', 'Test-PrinterInstallInput', 'Get-PrinterInstallFunctionSources', 'Get-PrinterInstallPreparation', 'Get-InfPackageMissingSourceFiles', 'Get-DriverPackageSignature', 'Invoke-PrinterInstallWithLocalApproval', 'Invoke-PrinterInstallWorker', 'Set-PrinterInstallFailure', 'Complete-PrinterInstallStage', 'Start-PrinterInstallWorkerStage', 'Finish-PrinterInstallStage', 'Start-RemoteAddPrinter', 'Start-AddPrinterFromCatalog', 'Invoke-PrinterInstallTransport', 'Invoke-PrinterDriverPackageTool', 'Test-PnPUtilDriverPackageSuccess', 'Test-RunningAsAdministrator', 'Start-RemoveSelectedPrinter', 'Start-UpdateIpPort')) {
            . ([scriptblock]::Create((Get-TestFunction $name).Replace('[System.Windows.MessageBox]::Show(', 'Show-TestMessage -Values @(')))
        }
        function Write-Log { param($Message,$Level) $probe.Logs += $Message; Assert-Test ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $uiThread) 'Logs must remain on the dispatcher.' }
        function Set-FooterStatus { param($Message) $FooterStatusText.Text = $Message; Assert-Test ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $uiThread) 'Progress text must remain on the dispatcher.' }
        function Show-TestMessage {
            param([object[]]$Values)
            $probe.Messages += ($Values -join ' | ')
            Assert-Test ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $uiThread -and $InventoryProgress.Visibility -eq [Windows.Visibility]::Collapsed) 'Result/error dialogs must open on the dispatcher after progress disappears.'
            if ($Values -contains 'Information') { Assert-Test ($script:PrinterWritePending -and $global:IsBusy) 'Success dialog must retain installation ownership until OK.' }
            return [Windows.MessageBoxResult]::OK
        }
        function Start-InventoryLoad { $probe.Refresh++; Assert-Test (-not $script:PrinterWritePending -and -not $global:IsBusy -and -not $script:PrinterWriteState.Operation) 'Post-install refresh must follow worker and busy release.'; if ($Mode -eq 'RefreshFailure') { throw 'Synthetic refresh failure after successful install.' } }
        function Test-RunningAsAdministrator { $Mode -notin @('LocalDenied','LocalApproval','LocalApprovalFailure') }
        function Show-AddPrinterCatalogDialog {
            if ($Mode -eq 'SelectCancel') { return }
            Start-AddPrinterFromCatalog; Start-RemoveSelectedPrinter; Start-UpdateIpPort
            if ($Mode -eq 'SelectStale') { $global:CurrentDevice.Name = 'other.example.invalid' }
            return $row
        }
        function Show-AddPrinterPreviewDialog {
            param($CatalogRow,$DriverEntry,$ReviewEntry,$Validation)
            if ($Mode -eq 'PreviewCancel') { return 'Close' }
            if ($Mode -eq 'PreviewStale') { $draft.DriverName = 'Changed driver' }
            if ($Mode -eq 'TestOnly') { return 'TestInstall' }
            return 'Install'
        }
        function Show-AddPrinterInstallConfirmDialog {
            param($Device,$PrinterName,$IP,$DriverName,$InfPath,$PackageFolder,$Approval,$IsTestInstall)
            $probe.Confirms++
            Assert-Test ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $uiThread -and $InventoryProgress.Visibility -eq [Windows.Visibility]::Collapsed) 'Preparation must finish before the UI confirmation dialog.'
            Assert-Test ($Device.Name -eq 'target.example.invalid' -and $PrinterName -eq 'Fixture - Fixture Model' -and $DriverName -eq 'Fixture Driver') 'Confirmation must display captured target/catalog inputs.'
            Assert-Test ($IsTestInstall -eq ($Mode -eq 'TestOnly')) 'Test-only approval must remain explicit in confirmation.'
            $window.Close()
            Assert-Test (-not $script:PrinterWindowClosed -and $script:PrinterWritePending) 'Closing during confirmation must not release install ownership.'
            if ($Mode -eq 'ConfirmCancel') { return $false }
            if ($Mode -eq 'ConfirmStale') { $approval.Approval = 'Deferred' }
            if ($Mode -eq 'PackageChanged') { Add-Content -LiteralPath (Join-Path $packagePath 'payload.dll') -Value 'Changed fixture content' }
            return $true
        }
        function Get-CurrentDeviceCredential {
            $probe.Prompts++
            Assert-Test ([Threading.Thread]::CurrentThread.ManagedThreadId -eq $uiThread) 'Credential acquisition must remain on the dispatcher.'
            $window.Close()
            Assert-Test (-not $script:PrinterWindowClosed -and $script:PrinterWritePending) 'Closing during credential acquisition must not release ownership.'
            if ($Mode -eq 'CredentialCancel') { throw [OperationCanceledException]::new('Synthetic credential cancellation.') }
            if ($Mode -eq 'CredentialStale') { $global:CurrentDevice = [pscustomobject]@{ Name = 'changed.example.invalid'; IsLocal = $false; IsIntuneOnly = $false } }
            $global:CurrentLocalCredential = [pscredential]::new('example.invalid\fixture', [Security.SecureString]::new())
            return $global:CurrentLocalCredential
        }
        $sources = Get-PrinterInstallFunctionSources
        $actualPreparation = $sources['Get-PrinterInstallPreparation']
        $sources['Get-PrinterInstallPreparation'] = @'
param($Request)
$Request.Fixture.Prepared++
$Request.Fixture.Stage = $Request.Kind
if ($Request.Fixture.Mode -eq 'PrepareFailure') { throw 'Synthetic incomplete package.' }
& ([scriptblock]::Create($Request.Fixture.PreparationSource)) $Request
'@
        $shared.PreparationSource = $actualPreparation
        $sources['Test-RunningAsAdministrator'] = 'return $Request.Fixture.Mode -notin @(''LocalDenied'',''LocalApproval'',''LocalApprovalFailure'')'
        $sources['Invoke-PrinterInstallWithLocalApproval'] = @'
param($Request,$LogAction,$ProgressAction)
if($Request.Credential -or -not $Request.LocalInstallModule -or $Request.IsTestInstall){throw 'Invalid local approval fixture request.'}
if($Request.Fixture.Mode -eq 'LocalDenied'){
    $ex=[OperationCanceledException]::new('Windows administrator approval was cancelled.')
    $ex.Data['PrinterLocalInstallMayHaveChanged']=$false
    throw $ex
}
try{Invoke-PrinterInstallTransport -Device $Request.Device -Credential $null -Info $Request.Info -LogAction $LogAction -ProgressAction $ProgressAction}
catch{$_.Exception.Data['PrinterLocalInstallMayHaveChanged']=$true;throw}
'@
        $sources['Invoke-PrinterInstallTransport'] = @'
param($Device,$Credential,$Info,$LogAction,$ProgressAction)
$fixture = $Request.Fixture
$fixture.Installs++; $fixture.Started = $true; $fixture.WorkerThread = [Threading.Thread]::CurrentThread.ManagedThreadId
$fixture.Device = $Device.Name; $fixture.Printer = $Info.PrinterName
try {
    & $ProgressAction 'Copying fixture package...'
    & $LogAction 'Fixture installation started.' 'INFO'
    while (-not $fixture.Gate) { Start-Sleep -Milliseconds 15 }
    if ($fixture.Mode -in @('AuthRejected','NewCredential')) { $ex = [UnauthorizedAccessException]::new('Fixture Entra sign-in denial.'); $ex.Data['PrinterInstallCredentialRejected'] = $true; throw $ex }
    if ($fixture.Mode -in @('InstallFailure','LocalApprovalFailure')) { throw 'Synthetic driver failure after staging.' }
    [pscustomobject]@{ Method = 'Fixture install'; PrinterName = $(if ($fixture.Mode -eq 'WrongPrinter') { 'Wrong printer' } else { $Info.PrinterName }); DriverName = $(if ($fixture.Mode -eq 'WrongDriver') { 'Wrong driver' } else { $Info.DriverName }); PortName = $(if ($fixture.Mode -eq 'WrongPort') { 'wrong-port' } else { $Info.IP }); Status = 'Installed' }
}
finally { $fixture.Finally++ }
'@
        function Get-PrinterInstallFunctionSources { $sources }
        $actualWorker = ${function:Invoke-PrinterInstallWorker}.ToString()
        function Start-SupportToolsBackgroundRead {
            param($Dispatcher,$State,$Worker,$Arguments,$Context,$OnSuccess,$OnError,$OnProgress,$OnFinished)
            $Arguments[0].Fixture = $shared
            if ($Arguments[0].Kind -eq 'Install') { $script:lastInstallRequest = $Arguments[0]; $script:lastInstallContext = $Context }
            SupportTools.Background\Start-SupportToolsBackgroundRead -Dispatcher $Dispatcher -State $State -Worker ([scriptblock]::Create($actualWorker)) -Arguments $Arguments -Context $Context -OnSuccess $OnSuccess -OnError $OnError -OnProgress $OnProgress -OnFinished $OnFinished
        }
        . ([scriptblock]::Create((Get-TestStatement '$window.Add_Closing(')))
        $timer = New-Object Windows.Threading.DispatcherTimer
        $timer.Interval = [TimeSpan]::FromMilliseconds(20)
        $tick = [EventHandler]{ $probe.UiTicks++ }.GetNewClosure()
        $timer.Add_Tick($tick); $timer.Start()
        try {
            Start-AddPrinterFromCatalog
            $noInstall = $Mode -in @('SelectCancel','SelectStale','PreviewCancel','PreviewStale','Deferred','LocalDenied','ConfirmCancel','ConfirmStale','CredentialCancel','CredentialStale','PrepareFailure','PackageChanged')
            if ($noInstall) {
                Wait-TestDispatcher { -not $script:PrinterWriteState.Operation }
                Assert-Test ($shared.Installs -eq 0 -and -not $global:IsBusy -and -not $script:PrinterWritePending -and $probe.Refresh -eq 0) 'Rejected/cancelled/stale preparation must not invoke installation or claim a successful refresh.'
                if ($Mode -eq 'PackageChanged') { Assert-Test (($probe.Messages -join ' ') -like '*changed after confirmation*') 'Changed package signature must prevent endpoint installation after confirmation.' }
                if ($Mode -eq 'LocalDenied') { Assert-Test ($probe.Confirms -eq 1 -and $shared.Prepared -eq 2 -and $probe.Prompts -eq 0 -and ($probe.Messages -join ' ') -like '*No printer installation was submitted*' -and ($probe.Messages -join ' ') -notlike '*may already have been created*') 'UAC cancellation must follow confirmation and preparation without claiming a partial install or acquiring remote credentials.' }
                return
            }
            Wait-TestDispatcher { $shared.Started -and $probe.UiTicks -ge 5 }
            $operation = $script:PrinterWriteState.Operation
            Assert-Test ($global:IsBusy -and $script:PrinterWritePending -and $InventoryProgress.Visibility -eq [Windows.Visibility]::Visible) 'Pending installation must own busy state with visible progress.'
            Assert-Test ($shared.Prepared -eq 2 -and $shared.WorkerThread -ne $uiThread -and $probe.UiTicks -ge 5) 'Both package validations and actual installation must run outside the responsive dispatcher.'
            Assert-Test (-not $ExitButton.IsEnabled -and -not $AddPrinterFromCatalogButton.IsEnabled -and -not $SearchDeviceButton.IsEnabled) 'Installation must block conflicting actions and EXIT.'
            Start-AddPrinterFromCatalog; Start-RemoteAddPrinter -CatalogRow $row -DriverEntry $draft -ReviewEntry $approval
            Assert-Test ($shared.Installs -eq 1) 'Duplicate installation requests must not invoke another worker.'
            $window.Close()
            Assert-Test (-not $script:PrinterWindowClosed -and [object]::ReferenceEquals($operation,$script:PrinterWriteState.Operation)) 'Normal closure must not cancel a submitted install.'
            if ($Mode -eq 'StaleResult') { $global:CurrentDevice = [pscustomobject]@{ Name = 'other.example.invalid'; IsLocal = $false; IsIntuneOnly = $false } }
            $replacement = $null
            if ($Mode -eq 'NewCredential') { $replacement = [pscredential]::new('example.invalid\replacement', [Security.SecureString]::new()); $global:CurrentLocalCredential = $replacement }
            $shared.Gate = $true
            Wait-TestDispatcher { -not $script:PrinterWriteState.Operation }
            Assert-Test ($operation.Lease.IsReleased -and $shared.Finally -eq 1) 'Finished installation must release the actual runspace and transport resources.'
            Assert-Test ($null -eq $script:lastInstallRequest.Credential -and $null -eq $script:lastInstallContext.CredentialReference) 'Worker/context credential references must be released after completion.'
            Assert-Test (-not $global:IsBusy -and -not $script:PrinterWritePending -and $InventoryProgress.Visibility -eq [Windows.Visibility]::Collapsed) 'Completion must restore the UI and progress visibility.'
            Assert-Test ($shared.Device -eq 'target.example.invalid' -and $shared.Printer -eq 'Fixture - Fixture Model') 'Installation must retain the original target and printer snapshot.'
            Assert-Test (($probe.Logs -join ' ') -like '*Target computer*target.example.invalid*' -and ($probe.Logs -join ' ') -like '*Driver approval*' -and ($probe.Logs -join ' ') -like '*Local INF path*driver.inf*') 'Installation must preserve captured target, approval and package details in logs without credentials.'
            if ($Mode -in @('InstallFailure','LocalApprovalFailure','WrongPrinter','WrongDriver','WrongPort','AuthRejected','NewCredential','StaleResult')) {
                Assert-Test ($probe.Refresh -eq 0 -and ($probe.Messages -join ' ') -notlike '*Printer installed successfully*') 'Unconfirmed or stale installation must not report success or refresh another target.'
                if ($Mode -in @('InstallFailure','LocalApprovalFailure')) { Assert-Test (($probe.Messages -join ' ') -like '*may already have been created*') 'Submitted failures must explain possible partial installation.' }
                if ($Mode -eq 'AuthRejected') { Assert-Test ($null -eq $global:CurrentLocalCredential) 'Explicit Entra authentication rejection must clear only its captured credential.' }
                if ($Mode -eq 'NewCredential') { Assert-Test ([object]::ReferenceEquals($replacement,$global:CurrentLocalCredential)) 'Old worker rejection must preserve a replacement credential.' }
            }
            else { Assert-Test ($probe.Refresh -eq 1 -and ($probe.Messages -join ' ') -like '*Printer installed successfully*') 'Verified success must show result and refresh exactly once after OK.' }
            if ($Mode -eq 'RefreshFailure') { Assert-Test (($probe.Messages -join ' ') -notlike '*Printer Installation Failed*' -and $FooterStatusText.Text -like '*Printer installed.*') 'A refresh failure must not misreport a verified installation as failed.' }
            $window.Close(); Assert-Test $script:PrinterWindowClosed 'Closure must be permitted after installation completion.'
        }
        finally {
            $shared.Gate = $true
            if ($script:PrinterWriteState.Operation) { Wait-TestDispatcher { -not $script:PrinterWriteState.Operation } }
            $timer.Stop(); $timer.Remove_Tick($tick); $script:PrinterWritePending = $false; $window.Close()
        }
    }
    foreach ($mode in @('Success','Local','LocalDenied','LocalApproval','LocalApprovalFailure','TestOnly','Deferred','SelectCancel','SelectStale','PreviewCancel','PreviewStale','PrepareFailure','ConfirmCancel','ConfirmStale','CredentialCancel','CredentialStale','PackageChanged','InstallFailure','WrongPrinter','WrongDriver','WrongPort','AuthRejected','NewCredential','StaleResult','RefreshFailure')) { Test-InstallGuiCase $mode }
    'PASS: actual staged GUI workers, UI confirmations/credentials, catalog guards, package revalidation, responsive dispatcher, duplicate/close protection, partial failures, credential ownership, stale results and refresh.'
}
finally {
    $resolved = [IO.Path]::GetFullPath($fixtureRoot)
    $parent = [IO.Path]::GetFullPath((Join-Path $root 'tmp\printer-install-tests')) + [IO.Path]::DirectorySeparatorChar
    if (-not $resolved.StartsWith($parent,[StringComparison]::OrdinalIgnoreCase)) { throw 'Unsafe fixture cleanup path.' }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
"PASS: $script:assertions offline printer-install assertions in PowerShell $($PSVersionTable.PSVersion)."
