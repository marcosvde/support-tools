#requires -Version 5.1
[CmdletBinding()]param([Parameter(Mandatory)][ValidatePattern('^[a-fA-F0-9]{32}$')][string]$TransactionId)
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'Core\SupportTools.Distribution.psm1') -Force
Restore-SupportToolsUpdate -Root $root -TransactionId $TransactionId
