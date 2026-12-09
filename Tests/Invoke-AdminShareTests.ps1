#requires -Version 5.1
[CmdletBinding()]
param()

# Native error fixtures and local drives only; never contact an SMB endpoint.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName PresentationFramework
Add-Type -TypeDefinition @'
public class AdminShareHResultException : System.IO.IOException {
    public int FixtureCode { get { return HResult & 65535; } }
    public AdminShareHResultException(int code) : base("Localized HRESULT fixture.") { HResult = unchecked((int)0x80070000) | code; }
    public AdminShareHResultException(int code, System.Exception inner) : base("Wrapped HRESULT fixture.", inner) { HResult = unchecked((int)0x80070000) | code; }
}
'@
$root = Split-Path -Parent $PSScriptRoot
$modulePath = Join-Path $root 'Core\SupportTools.PrinterRemoteInventory.psm1'
$module = Import-Module $modulePath -Force -PassThru
$script:assertions = 0
function Assert-Test {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
    $script:assertions++
}
function Invoke-ShareCase {
    param([string]$Mode = 'One', [Exception]$ReadException, [Exception]$CreateException, [Exception]$CleanupException, [switch]$Compare, [switch]$CurrentIdentity, [switch]$NameCollision)
    $state = @{ Mode = $Mode; ReadException = $ReadException; CreateException = $CreateException; CleanupException = $CleanupException
        CreateCalls = 0; ReadCalls = 0; MetadataCalls = 0; RemoveCalls = 0; Emitted = 0; Credential = $null
        Name = ''; RemovedName = ''; Root = ''; Scope = ''; CredentialBound = $false; Recursive = $false
        NameCollision = [bool]$NameCollision; LookupCalls = 0; ExistingName = ''
    }
    & $module {
        param($State)
        $script:shareFixture = $State
        function script:Get-PSDrive {
            [CmdletBinding()]
            param($Name)
            $script:shareFixture.LookupCalls++
            if ($script:shareFixture.NameCollision -and $script:shareFixture.LookupCalls -eq 1) {
                $script:shareFixture.ExistingName = $Name
                [pscustomobject]@{ Name = $Name }
            }
        }
        function script:New-PSDrive {
            [CmdletBinding()]
            param($Name, $PSProvider, $Root, $Credential, $Scope)
            $script:shareFixture.CreateCalls++
            $script:shareFixture.Name = $Name; $script:shareFixture.Root = $Root; $script:shareFixture.Scope = $Scope
            $script:shareFixture.CredentialBound = $PSBoundParameters.ContainsKey('Credential'); $script:shareFixture.Credential = $Credential
            if ($script:shareFixture.CreateException) { throw $script:shareFixture.CreateException }
        }
        function script:Remove-PSDrive {
            [CmdletBinding()]
            param($Name, $Scope, [switch]$Force)
            $script:shareFixture.RemoveCalls++; $script:shareFixture.RemovedName = $Name
            if ($script:shareFixture.CleanupException) { throw $script:shareFixture.CleanupException }
        }
        function script:Get-Item {
            [CmdletBinding()]
            param($LiteralPath)
            $script:shareFixture.MetadataCalls++
            if ($script:shareFixture.Mode -eq 'MetadataFail') {
                $errorRecord = [Management.Automation.ErrorRecord]::new([AdminShareHResultException]::new(2), 'MetadataRootFixture', [Management.Automation.ErrorCategory]::ObjectNotFound, $LiteralPath)
                $PSCmdlet.ThrowTerminatingError($errorRecord)
            }
            [pscustomobject]@{ Name = 'sentinel-metadata' }
        }
        function script:Get-ChildItem {
            [CmdletBinding()]
            param($LiteralPath, [switch]$Force, [switch]$Recurse)
            $script:shareFixture.ReadCalls++; $script:shareFixture.Recursive = [bool]$Recurse
            if ($LiteralPath -ne ($script:shareFixture.Name + ':\')) { throw 'Unexpected literal drive root.' }
            if ($script:shareFixture.ReadException) { throw $script:shareFixture.ReadException }
            if ($script:shareFixture.Mode -eq 'Empty') { return }
            for ($i = 0; $i -lt 1000; $i++) {
                $script:shareFixture.Emitted++
                [pscustomobject]@{ Name = 'sentinel-child-name' }
            }
        }
    } $state
    $credential = if ($CurrentIdentity) { $null } else { [pscredential]::new('example.invalid\fixture', (New-Object Security.SecureString)) }
    $result = Test-AdminShareAccess -Device ([pscustomobject]@{ Name = 'fixture.invalid' }) -Credential $credential -CompareRootMetadata:$Compare
    Assert-Test ($state.CreateCalls -eq 1 -and $state.RemoveCalls -eq 1 -and $state.Name -eq $state.RemovedName) 'Every created/partially created drive must be cleaned up exactly once by its own name.'
    Assert-Test ($state.Name -match '^RIV[0-9a-f]{8}$' -and $state.Scope -eq 'Script' -and $state.Root -eq '\\fixture.invalid\C$') 'Drive creation must retain the correct UNC path and module scope.'
    if ($NameCollision) { Assert-Test ($state.Name -ne $state.ExistingName -and $state.RemovedName -ne $state.ExistingName -and $state.LookupCalls -eq 2) 'A pre-existing drive name must never be reused or cleaned up by the probe.' }
    Assert-Test ($state.CredentialBound -eq (-not $CurrentIdentity)) 'Current-identity probes must not bind a null credential.'
    if (-not $CurrentIdentity) { Assert-Test ([object]::ReferenceEquals($state.Credential, $credential)) 'The same credential must be used for the owned drive.' }
    Assert-Test (-not $state.Recursive -and -not $result.WriteAccessTested -and $result.Probe -eq 'DirectoryRead') 'The probe must remain a non-recursive read.'
    $json = $result | ConvertTo-Json -Depth 6
    Assert-Test ($json -notmatch 'sentinel|example.invalid\\\\fixture|SecureString') 'Credentials and directory entries must not appear in returned diagnostic data.'
    Assert-Test ($state.MetadataCalls -eq $(if ($Compare -and -not $CreateException) { 1 } else { 0 })) 'The legacy metadata probe must run only on an explicit comparison.'
    if ($CreateException -or $ReadException) {
        Assert-Test (-not $result.Success -and $result.Error -and $result.ErrorId) 'Errors must remain failures with their original evidence.'
        Assert-Test ($result.FailureStage -eq $(if ($CreateException) { 'CreateDrive' } else { 'ReadRoot' })) 'The failure stage must distinguish connection and read errors.'
    }
    else {
        Assert-Test ($result.Success -and $result.Category -eq 'OK' -and $null -eq $result.Error) 'A completed directory read must succeed, including an empty root.'
        Assert-Test ($state.ReadCalls -eq 1 -and $state.Emitted -lt 1000) 'A bounded read must not enumerate the entire fixture stream.'
    }
    if ($Mode -eq 'MetadataFail' -and $Compare) {
        Assert-Test ($result.Success -and -not $result.MetadataProbe.Success -and $result.MetadataProbe.NativeErrorCode -eq 2) 'A failed metadata probe must not override verified directory-read access.'
    }
    return $result
}
foreach ($mode in @('One', 'Empty')) { $null = Invoke-ShareCase -Mode $mode }
$null = Invoke-ShareCase -Mode MetadataFail -Compare
$null = Invoke-ShareCase -Compare
$null = Invoke-ShareCase -CurrentIdentity
$null = Invoke-ShareCase -NameCollision
$cases = @{
    5 = 'AccessDenied'; 86 = 'LogonFailure'; 1326 = 'LogonFailure'; 1327 = 'LogonFailure'; 1330 = 'LogonFailure'; 1331 = 'LogonFailure'; 1793 = 'LogonFailure'; 1909 = 'LogonFailure'
    1219 = 'CredentialConflict'; 67 = 'ShareUnavailable'; 53 = 'NetworkUnavailable'; 64 = 'NetworkUnavailable'; 1231 = 'NetworkUnavailable'; 1232 = 'NetworkUnavailable'
    2 = 'PathUnavailable'; 3 = 'PathUnavailable'; 87 = 'InvalidPath'; 123 = 'InvalidPath'
}
foreach ($code in $cases.Keys) {
    $result = Invoke-ShareCase -ReadException ([ComponentModel.Win32Exception]::new([int]$code, 'Localized native fixture.'))
    Assert-Test ($result.Category -eq $cases[$code] -and $result.NativeErrorCode -eq $code) "Native error $code must be classified without English message matching."
}
$result = Invoke-ShareCase -ReadException ([AdminShareHResultException]::new(5))
Assert-Test ($result.Category -eq 'AccessDenied' -and $result.NativeErrorCode -eq 5) 'Win32 HRESULTs must be decoded without signed conversion errors.'
$result = Invoke-ShareCase -ReadException ([AdminShareHResultException]::new(5, [ComponentModel.Win32Exception]::new(1326, 'Inner native fixture.')))
Assert-Test ($result.Category -eq 'LogonFailure' -and $result.NativeErrorCode -eq 1326) 'Explicit inner native evidence must take precedence over wrapper HRESULTs.'
$result = Invoke-ShareCase -CreateException ([ComponentModel.Win32Exception]::new(1219, 'Localized connection conflict.'))
Assert-Test ($result.Category -eq 'CredentialConflict') 'Connection conflicts must remain visible without disconnecting other connections.'
$result = Invoke-ShareCase -CreateException ([ComponentModel.Win32Exception]::new(5, 'Original connection denial.')) -CleanupException ([ComponentModel.Win32Exception]::new(53, 'Cleanup fixture failure.'))
Assert-Test ($result.NativeErrorCode -eq 5 -and $result.Error -like '*Original connection denial*') 'Cleanup errors must not replace the original connection cause.'
$result = Invoke-ShareCase -ReadException ([InvalidOperationException]::new('Could not find item \\\fixture.invalid\C$\\.'))
Assert-Test ($result.Category -eq 'Unconfirmed' -and $null -eq $result.NativeErrorCode) 'An opaque root message must not be treated as proof of denied access or share absence.'
'PASS: actual share helper, metadata disagreement, empty root, bounded reads, native/HRESULT categories, credential ownership and failure cleanup.'

Remove-Module SupportTools.PrinterRemoteInventory -Force
$module = Import-Module $modulePath -Force -PassThru
$fixtureRoot = Join-Path $root ('tmp\admin-share-tests\' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path (Join-Path $fixtureRoot 'root[fixture]'),(Join-Path $fixtureRoot 'empty'),(Join-Path $fixtureRoot 'Core'),(Join-Path $fixtureRoot 'PrinterManagement') -Force
'local fixture' | Set-Content -LiteralPath (Join-Path $fixtureRoot 'root[fixture]\sentinel-child-name.txt')
try {
    foreach ($relative in @('root[fixture]', 'empty')) {
        & $module {
            param($FixturePath)
            $script:localRoot = $FixturePath
            $script:lastDriveName = ''
            function script:New-TemporaryAdminDrive {
                param($ComputerName, $Credential)
                $name = 'RIV' + [guid]::NewGuid().ToString('N').Substring(0, 8)
                New-PSDrive -Name $name -PSProvider FileSystem -Root $script:localRoot -Scope Script -ErrorAction Stop | Out-Null
                $script:lastDriveName = $name
                [pscustomobject]@{ Name = $name; Root = $name + ':' }
            }
        } (Join-Path $fixtureRoot $relative)
        $result = Test-AdminShareAccess -Device ([pscustomobject]@{ Name = 'local-fixture' }) -CompareRootMetadata
        Assert-Test ($result.Success -and $result.MetadataProbe.Success) 'Actual Windows PowerShell directory/metadata reads must work with populated and empty local drive roots.'
        $remaining = & $module { Get-PSDrive -Name $script:lastDriveName -ErrorAction SilentlyContinue }
        Assert-Test ($null -eq $remaining) 'Actual module-scoped local drives must be removed after the probe.'
    }
    Import-Module (Join-Path $root 'Core\SupportTools.Background.psm1') -Force
    $state = [hashtable]::Synchronized(@{ Started = $false; Removed = 0; Callbacks = 0 })
    $slot = @{ Operation = $null }
    $operation = Start-SupportToolsBackgroundRead -Dispatcher ([Windows.Threading.Dispatcher]::CurrentDispatcher) -State $slot -Arguments @($modulePath, $state) -Worker {
        param($ModulePath, $State, $Progress)
        $module = Import-Module $ModulePath -Force -PassThru
        & $module {
            param($State)
            $script:cancelFixture = $State
            function script:New-PSDrive { param($Name, $PSProvider, $Root, $Scope, $ErrorAction) }
            function script:Remove-PSDrive { param($Name, $Scope, [switch]$Force, $ErrorAction) $script:cancelFixture.Removed++ }
            function script:Get-ChildItem {
                param($LiteralPath, [switch]$Force, $ErrorAction)
                $script:cancelFixture.Started = $true
                Start-Sleep -Seconds 30
            }
        } $State
        Test-AdminShareAccess -Device ([pscustomobject]@{ Name = 'fixture.invalid' })
    } -OnSuccess { $state.Callbacks++ } -OnError { $state.Callbacks++ }
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while (-not $state.Started -and $watch.ElapsedMilliseconds -lt 5000) { Start-Sleep -Milliseconds 10 }
    Assert-Test $state.Started 'The actual worker share probe must reach its read before cancellation.'
    Stop-SupportToolsBackgroundRead -State $slot
    while (-not $operation.Lease.IsReleased -and $watch.ElapsedMilliseconds -lt 5000) { Start-Sleep -Milliseconds 10 }
    Assert-Test ($operation.Lease.IsReleased -and $state.Removed -eq 1 -and $state.Callbacks -eq 0) 'Cancellation must release the worker and its own drive without delivering late UI callbacks.'
    'PASS: actual local provider roots and background cancellation cleanup.'

    $tokens = $null; $errors = $null
    $guiAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'PrinterManagement\PrinterManagement_Remote_GUI.ps1'), [ref]$tokens, [ref]$errors)
    Assert-Test ($errors.Count -eq 0) 'The GUI diagnostic consumers must parse.'
    foreach ($name in @('Get-RemoteAccessDiagnostics', 'Complete-PrinterAccessRead', 'Test-PrinterInventoryTarget')) {
        $subject = $guiAst.Find({ param($Node) $Node -is [Management.Automation.Language.FunctionDefinitionAst] -and $Node.Name -eq $name }, $true)
        . ([scriptblock]::Create($subject.Extent.Text))
    }
    $script:PrinterWindowClosed = $false
    $global:IsRunningAsAdmin = $false
    $global:CurrentDevice = [pscustomobject]@{ Name = 'fixture.invalid'; IsLocal = $false; Reachability = [pscustomobject]@{ WinRM = $true } }
    $RemoteAccessText = [pscustomobject]@{ Text = '' }
    $FooterStatusText = [pscustomobject]@{ Text = '' }
    $uiProbe = @{ Logs = New-Object 'System.Collections.Generic.List[object]'; SessionsRemoved = 0 }
    function Write-Log { param($Message, $Level) $uiProbe.Logs.Add([pscustomobject]@{ Message = $Message; Level = $Level }) }
    function New-PrinterPSSession { param($Device, $Credential) [pscustomobject]@{ Fixture = $true } }
    function Invoke-Command { param($Session, $ScriptBlock, $ErrorAction) [pscustomobject]@{ LanmanServer = 'Running'; WinRM = 'Running' } }
    function Remove-PSSession { param($Session) $uiProbe.SessionsRemoved++ }
    function Set-FooterStatus { param($Message) $FooterStatusText.Text = $Message }
    function Set-RemoteAccessSummary { param($BaseText) $RemoteAccessText.Text = $BaseText }
    foreach ($code in @(5, 67, 0)) {
        & $module {
            param($Code)
            $script:consumerCode = $Code
            function script:Get-ChildItem {
                [CmdletBinding()]
                param($LiteralPath, [switch]$Force)
                if ($script:consumerCode) { throw [ComponentModel.Win32Exception]::new($script:consumerCode, 'Localized GUI fixture.') }
                throw 'Opaque root fixture.'
            }
        } $code
        $diag = Get-RemoteAccessDiagnostics -Device $global:CurrentDevice
        $context = @{ Target = $global:CurrentDevice; Device = $global:CurrentDevice }
        Complete-PrinterAccessRead -Results @([pscustomobject]@{ State = 'Access'; Diagnostic = $diag }) -Context $context
        Assert-Test ($diag.WinRMAuthentication -eq 'OK' -and $diag.CShareCategory -eq $(if ($code -eq 5) { 'AccessDenied' } elseif ($code -eq 67) { 'ShareUnavailable' } else { 'Unconfirmed' })) 'Actual GUI consumers must preserve independent WinRM and C$ results.'
        Assert-Test ($FooterStatusText.Text -eq 'Remote access test completed.' -and $RemoteAccessText.Text -like '*C$:*') 'The actual access result must display the C$ outcome.'
        Assert-Test (@($uiProbe.Logs | Where-Object { $_.Message -match 'native code=' }).Count -gt 0) 'Structured C$ evidence must reach the GUI log.'
    }
    Assert-Test ($uiProbe.SessionsRemoved -eq 3 -and @($uiProbe.Logs | Where-Object { $_.Message -match 'LocalAccountTokenFilterPolicy|Probable Remote UAC|Prepare endpoint' }).Count -eq 0) 'Diagnostic sessions must be cleaned up and denied access must not be presented as a confirmed policy cause.'
    'PASS: actual GUI diagnostics, independent channels, native evidence and neutral denial feedback.'

    @'
function Test-AdminShareAccess {
    param($Device, $Credential, [switch]$CompareRootMetadata)
    if (-not $CompareRootMetadata) { throw 'The comparison command did not request the metadata probe.' }
    [pscustomobject]@{ Success = $true; Path = '\\fixture.invalid\C$'; Probe = 'DirectoryRead'; Category = 'OK'; NativeErrorCode = $null; FailureStage = $null; ErrorId = $null; FriendlyError = $null; Error = $null; MetadataProbe = [pscustomobject]@{ Success = $false }; WriteAccessTested = $false }
}
Export-ModuleMember -Function Test-AdminShareAccess
'@ | Set-Content -LiteralPath (Join-Path $fixtureRoot 'Core\SupportTools.PrinterRemoteInventory.psm1') -Encoding UTF8
    $probePath = Join-Path $root 'PrinterManagement\Invoke-AdminShareDiagnostic.ps1'
    $tokens = $null; $errors = $null
    $probeAst = [Management.Automation.Language.Parser]::ParseFile($probePath, [ref]$tokens, [ref]$errors)
    Assert-Test ($errors.Count -eq 0 -and -not $probeAst.ScriptRequirements.IsElevationRequired) 'The read-only comparison command must parse without requiring elevation.'
    $source = $probeAst.Extent.Text.Replace('$PSScriptRoot', ("'" + (Join-Path $fixtureRoot 'PrinterManagement').Replace("'", "''") + "'"))
    function Get-Credential { param($Message) return $null }
    $credential = [pscredential]::new('example.invalid\fixture', (New-Object Security.SecureString))
    foreach ($parameters in @(@{ Credential = $credential }, @{ UseCurrentIdentity = $true })) {
        $json = & ([scriptblock]::Create($source)) -ComputerName 'fixture.invalid' @parameters
        $report = $json | ConvertFrom-Json
        Assert-Test ($report.ReadAccess -and -not $report.RootMetadata.Success -and -not $report.WriteAccessTested) 'The actual comparison command must show divergent read/metadata evidence and remain read-only.'
        Assert-Test ($json -notmatch 'SecureString|example.invalid\\\\fixture|sentinel-child') 'The comparison command must never emit credentials or directory entries.'
    }
    $cancelled = $false
    try { $null = & ([scriptblock]::Create($source)) -ComputerName 'fixture.invalid' } catch [OperationCanceledException] { $cancelled = $true }
    Assert-Test $cancelled 'Cancelling the comparison credential prompt must abort before a share probe.'
    'PASS: actual read-only comparison command, explicit/current identity, safe output and credential cancellation.'
}
finally {
    if (Get-Variable -Name slot -ErrorAction SilentlyContinue) { Stop-SupportToolsBackgroundRead -State $slot }
    $resolvedFixture = [IO.Path]::GetFullPath($fixtureRoot)
    $expectedParent = [IO.Path]::GetFullPath((Join-Path $root 'tmp\admin-share-tests')) + [IO.Path]::DirectorySeparatorChar
    if (-not $resolvedFixture.StartsWith($expectedParent, [StringComparison]::OrdinalIgnoreCase)) { throw 'Unexpected fixture cleanup path.' }
    Remove-Item -LiteralPath $resolvedFixture -Recurse -Force
}
"PASS: $script:assertions offline admin-share assertions in PowerShell $($PSVersionTable.PSVersion)."
