$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$modulePath = Join-Path $root 'Core\SupportTools.AdSession.psm1'
$guiPath = Join-Path $root 'PrinterManagement\PrinterManagement_Remote_GUI.ps1'

[void][Reflection.Assembly]::Load('Microsoft.ActiveDirectory.Management, Version=10.0.0.0, Culture=neutral, PublicKeyToken=31bf3856ad364e35')
Import-Module $modulePath -Force -ErrorAction Stop
$module = Get-Module SupportTools.AdSession

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

& $module {
    $script:mode = 'success'
    $script:promptCount = 0
    $script:callCount = 0
    $script:lastCredential = $null
    $script:cancelPrompt = $false
    $script:fakeCredential = [PSCredential]::Empty
    function script:Get-ADComputer {
        [CmdletBinding()]
        param([string]$Identity, [PSCredential]$Credential)
        $script:callCount++
        $script:lastCredential = $Credential
        if ($script:mode -eq 'denied' -and -not $PSBoundParameters.ContainsKey('Credential')) {
            throw [System.UnauthorizedAccessException]::new('Access denied.')
        }
        if ($script:mode -eq 'serverdown' -and -not $PSBoundParameters.ContainsKey('Credential')) {
            throw [Microsoft.ActiveDirectory.Management.ADServerDownException]::new('Directory unavailable.')
        }
        if ($script:mode -eq 'unexpected') {
            throw [System.InvalidOperationException]::new('Unexpected failure.')
        }
        if ($script:mode -eq 'notfound') {
            throw [Microsoft.ActiveDirectory.Management.ADIdentityNotFoundException]::new('Not found.')
        }
        return [pscustomobject]@{ Name = $Identity }
    }
    function script:Get-Credential {
        param([string]$Message)
        $script:promptCount++
        if ($script:cancelPrompt) { return $null }
        return $script:fakeCredential
    }
}

try {
    $result = Invoke-RiversideADRead -Command Get-ADComputer -Parameters @{ Identity = 'test-device' }
    Assert-True ($result.Name -eq 'test-device') 'The default AD query failed.'
    Assert-True ((& $module { $script:promptCount }) -eq 0) 'A successful AD query prompted for credentials.'

    & $module { $script:mode = 'denied' }
    $result = Invoke-RiversideADRead -Command Get-ADComputer -Parameters @{ Identity = 'test-device' } -WarningAction SilentlyContinue
    Assert-True ($result.Name -eq 'test-device') 'The AD query did not recover with a read credential.'
    Assert-True ((& $module { $script:promptCount }) -eq 1) 'The AD query did not prompt exactly once.'
    $null = Invoke-RiversideADRead -Command Get-ADComputer -Parameters @{ Identity = 'test-device' }
    Assert-True ((& $module { $script:promptCount }) -eq 1) 'The session credential was not reused.'
    Clear-RiversideADCredential
    Assert-True ($null -eq (& $module { $script:DirectoryCredential })) 'The session credential was not cleared.'

    & $module { $script:mode = 'serverdown'; $script:promptCount = 0 }
    $result = Invoke-RiversideADRead -Command Get-ADComputer -Parameters @{ Identity = 'test-device' } -WarningAction SilentlyContinue
    Assert-True ($result.Name -eq 'test-device' -and (& $module { $script:promptCount }) -eq 1) 'The AD server failure did not allow a credential retry.'
    Clear-RiversideADCredential

    & $module { $script:mode = 'denied' }
    & $module { $script:cancelPrompt = $true }
    $cancelled = $false
    try {
        $null = Invoke-RiversideADRead -Command Get-ADComputer -Parameters @{ Identity = 'test-device' } -WarningAction SilentlyContinue
    } catch [System.OperationCanceledException] { $cancelled = $true }
    Assert-True $cancelled 'Cancelling the credential prompt was not reported.'

    & $module { $script:mode = 'notfound'; $script:cancelPrompt = $false; $script:promptCount = 0 }
    $notFound = $false
    try {
        $null = Invoke-RiversideADRead -Command Get-ADComputer -Parameters @{ Identity = 'missing-device' }
    } catch [Microsoft.ActiveDirectory.Management.ADIdentityNotFoundException] { $notFound = $true }
    Assert-True ($notFound -and (& $module { $script:promptCount }) -eq 0) 'A missing device should not trigger an authentication prompt.'

    & $module { $script:mode = 'unexpected'; $script:promptCount = 0 }
    $unexpected = $false
    try {
        $null = Invoke-RiversideADRead -Command Get-ADComputer -Parameters @{ Identity = 'test-device' }
    } catch [System.InvalidOperationException] { $unexpected = $true }
    Assert-True ($unexpected -and (& $module { $script:promptCount }) -eq 0) 'An unexpected error was incorrectly handled as an authentication failure.'

    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($guiPath, [ref]$tokens, [ref]$errors)
    Assert-True ($errors.Count -eq 0) 'The Printer Management GUI has PowerShell syntax errors.'
    $action = $ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Invoke-PrinterAction'
    }, $true)
    Assert-True ($null -ne $action) 'The local printer action handler was not found.'
    Invoke-Expression $action.Extent.Text
    function Test-RunningAsAdministrator { return $false }
    function Invoke-LocalPrinterAction { throw 'Unexpected local printer action.' }
    $global:CurrentDevice = [pscustomobject]@{ IsLocal = $true }
    $blocked = $false
    try { $null = Invoke-PrinterAction -Action RemovePrinter -Arguments @('test-printer') }
    catch { $blocked = $_.Exception.Message -like '*administrator approval*' }
    Assert-True $blocked 'A local printer action was not blocked in an unelevated session.'

    'PASS: AD discovery authentication and local printer privilege guard.'
} finally {
    Remove-Module SupportTools.AdSession -Force -ErrorAction SilentlyContinue
    Remove-Variable CurrentDevice -Scope Global -ErrorAction SilentlyContinue
}
