#requires -Version 5.1
[CmdletBinding()]param(
    [Parameter(Mandatory)][ValidatePattern('^ELPrinterInstall-[A-Fa-f0-9]{32}$')][string]$PipeName,
    [Parameter(Mandatory)][ValidateRange(1,2147483647)][int]$ServerProcessId
)
$ErrorActionPreference='Stop'
if(-not [Environment]::Is64BitProcess){throw 'The local installer requires 64-bit Windows PowerShell.'}
$toolRoot=Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $PSScriptRoot 'SupportTools.PrinterLocalInstall.psm1') -Force
Initialize-PrinterInstallPipeIdentity
$definitions=@(Get-PrinterLocalInstallFunctionDefinitions (Join-Path $PSScriptRoot 'PrinterManagement_Remote_GUI.ps1'))
$pipe=[IO.Pipes.NamedPipeClientStream]::new('.',$PipeName,[IO.Pipes.PipeDirection]::InOut,[IO.Pipes.PipeOptions]::Asynchronous)
try{
    $pipe.Connect(30000)
    if([SupportTools.PrinterInstallPipeIdentity]::ReadServer($pipe.SafePipeHandle.DangerousGetHandle()) -ne [uint32]$ServerProcessId){throw 'The local installation request channel belongs to a different process.'}
    $request=Read-PrinterInstallPipeFrame $pipe $null -MaxBytes 32768 -TimeoutMs 60000
    $send={param($Frame)Write-PrinterInstallPipeFrame $pipe $Frame}
    $module=Get-Module SupportTools.PrinterLocalInstall
    & $module {param($Definitions,$Request,$Root,$Send,$Id). ([scriptblock]::Create($Definitions -join "`r`n"));Invoke-PrinterLocalInstallRequest $Request $Root $Send -ExpectedId $Id} $definitions $request $toolRoot $send $PipeName.Substring('ELPrinterInstall-'.Length)
}finally{$pipe.Dispose()}
