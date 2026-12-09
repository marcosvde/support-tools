[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
$root = Split-Path -Parent $PSScriptRoot
$tools = @(
    'ADTools\ADTools_GUI.ps1',
    'EmployeePortal\EmployeePortal_GUI.ps1',
    'GlobalProtect\UpdateGlobalProtectPortal_GUI.ps1',
    'Labzilla\InstallLabzilla_GUI.ps1',
    'RemoveApps\RemoveApps_GUI.ps1',
    'ScreenConnect\InstallScreenConnect_GUI.ps1',
    'LAPSLookup\LAPSLookup_GUI.ps1',
    'PrinterManagement\PrinterManagement_Remote_GUI.ps1',
    'NetworkDrives\NetworkDrives_GUI.ps1'
)

foreach ($relative in $tools) {
    $path = Join-Path $root $relative
    $tokens = $null
    $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
    if ($errors.Count) { throw ($errors -join "`n") }
    if ($ast.ScriptRequirements -and $ast.ScriptRequirements.IsElevationRequired) {
        throw "Opening requires elevation: $relative"
    }
    $startup = @($ast.EndBlock.Statements | Where-Object { $_ -isnot [Management.Automation.Language.FunctionDefinitionAst] })
    if ($startup.Extent.Text -match 'Start-ElevatedSelf|-Verb\s+RunAs') {
        throw "Opening still requests elevation: $relative"
    }
}

$probe = @{ Starts = 0; CredentialPrompts = 0 }
function Start-Process { $probe.Starts++ }
function Get-Credential { $probe.CredentialPrompts++; throw 'Unexpected credential prompt during startup.' }
function Read-SupportToolsCredential { $probe.CredentialPrompts++; throw 'Unexpected credential prompt during startup.' }

foreach ($relative in $tools | Where-Object { $_ -notmatch 'PrinterManagement|NetworkDrives|LAPSLookup' }) {
    $path = Join-Path $root $relative
    $tokens = $null
    $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
    $show = @($ast.EndBlock.Statements | Where-Object { $_.Extent.Text -match '^\$window\.ShowDialog\(\)' })
    if ($show.Count -ne 1) { throw "Cannot isolate the modal window call: $relative" }
    $source = $ast.Extent.Text.Remove($show[0].Extent.StartOffset, $show[0].Extent.Text.Length).Insert($show[0].Extent.StartOffset, 'Write-Output $window')
    $source = $source.Replace('$PSScriptRoot', ("'" + (Split-Path -Parent $path).Replace("'", "''") + "'"))
    if ($relative -eq 'ADTools\ADTools_GUI.ps1') {
        # The environment selector is modal: replace it with a synthetic, already-connected environment.
        $gate = "Show-SupportToolsJumpServerDialog -ToolName 'AD Tools'"
        if ($source.IndexOf($gate) -lt 0) { throw 'AD Tools must open the environment selector before its main window.' }
        $source = $source.Replace($gate, "[pscustomobject]@{Profile=[pscustomobject]@{Name='Test';JumpServer='';DomainController='dc.example.invalid';UserName='EXAMPLE\test'};Credential=[pscredential]::new('EXAMPLE\test',(New-Object Security.SecureString));Session=`$null;Server='dc.example.invalid';Domain=''}")
    }
    $testWindow = & ([scriptblock]::Create($source))
    try {
        if ($testWindow -isnot [Windows.Window]) { throw "The tool did not finish initializing its window: $relative" }
        if ($probe.Starts -or $probe.CredentialPrompts) { throw "Opening requested a process or credentials: $relative" }
        "PASS: $relative opens without elevation or credentials."
    } finally {
        if ($testWindow -is [Windows.Window]) { $testWindow.Close() }
    }
}
'PASS: startup elevation guards for all nine tool entry points.'
