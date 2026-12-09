#requires -Version 5.1
[CmdletBinding()]param()
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$ScriptRoot=Join-Path $root 'ScreenConnect';$supportToolsRoot=$root
Import-Module (Join-Path $root 'Core\SupportTools.Distribution.psm1') -Force
$tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $ScriptRoot 'InstallScreenConnect_GUI.ps1'),[ref]$tokens,[ref]$errors)
$node=@($ast.EndBlock.Statements|Where-Object{$_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -eq 'Get-SelectedScreenConnectInstallers'})[0]
. ([scriptblock]::Create($node.Extent.Text))
$global:InstallerMap=@{APP='ScreenConnect.ClientSetup.APP.exe';WEB='ScreenConnect.ClientSetup.WEB.exe'}
$script:Warnings=@();$script:Count=0
function Assert-Test($Value,$Message){if(-not $Value){throw $Message};$script:Count++}
function Assert-Throws([scriptblock]$Action,$Message){$threw=$false;try{& $Action|Out-Null}catch{$threw=$true};Assert-Test $threw $Message}
function Write-OutputLine($Message,$Color){$script:Warnings+=@($Message)}
$actual=@(Get-SelectedScreenConnectInstallers 'BOTH')
Assert-Test ($actual.Count -eq 2) 'Official local payloads must pass signature/exact-artifact checks without executing them.'
Assert-Test (($script:Warnings -join ' ') -like '*certificate-chain trust is not established*') 'Owner-attested trust must remain visibly distinct from Windows chain trust.'
$approved=Read-SupportToolsJson (Join-Path $ScriptRoot 'InstallerProvenance.json')
try {
 # Importing inside the production function creates a local command scope.
 # Dependencies are already loaded; omit only that import to expose fixture mocks.
 $source=$node.Extent.Text.Replace("    Import-Module (Join-Path `$supportToolsRoot 'Core\SupportTools.Distribution.psm1') -ErrorAction Stop",'    # Dependency already imported by this fixture.')
 . ([scriptblock]::Create($source))
 function Get-AuthenticodeSignature {param($LiteralPath)[pscustomobject]@{Status=[Management.Automation.SignatureStatus]::UnknownError;SignerCertificate=[pscustomobject]@{Thumbprint=$approved.SignerThumbprint}}}
 function Get-SupportToolsSha256 {param($Path)'0'*64}
 Assert-Throws {Get-SelectedScreenConnectInstallers 'APP'} 'An altered untrusted APP must be rejected.'
 Remove-Item Function:\Get-SupportToolsSha256
 function Get-AuthenticodeSignature {param($LiteralPath)[pscustomobject]@{Status=[Management.Automation.SignatureStatus]::HashMismatch;SignerCertificate=[pscustomobject]@{Thumbprint=$approved.SignerThumbprint}}}
 Assert-Throws {Get-SelectedScreenConnectInstallers 'APP'} 'A broken embedded signature must be rejected even with the approved file hash.'
 function Get-AuthenticodeSignature {param($LiteralPath)[pscustomobject]@{Status=[Management.Automation.SignatureStatus]::UnknownError;SignerCertificate=[pscustomobject]@{Thumbprint='0'*40}}}
 Assert-Throws {Get-SelectedScreenConnectInstallers 'APP'} 'A different signer must be rejected.'
 Assert-Throws {Get-SelectedScreenConnectInstallers 'WEB'} 'WEB must retain its normally trusted signature requirement.'
 "PASS: $script:Count installer provenance assertions; actual artifacts and changed hash/signer/signature failures. No installer was executed."
}finally{Remove-Item Function:\Get-AuthenticodeSignature,Function:\Get-SupportToolsSha256 -ErrorAction SilentlyContinue}
