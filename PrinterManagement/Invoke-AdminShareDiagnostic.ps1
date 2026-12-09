#requires -Version 5.1
[CmdletBinding(DefaultParameterSetName = 'Credential')]
param(
    [Parameter(Mandatory)][ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9._-]*$')][string]$ComputerName,
    [Parameter(ParameterSetName = 'Credential')][pscredential]$Credential,
    [Parameter(Mandatory, ParameterSetName = 'CurrentIdentity')][switch]$UseCurrentIdentity
)

$ErrorActionPreference = 'Stop'
$toolRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $toolRoot 'Core\SupportTools.PrinterRemoteInventory.psm1') -Force -ErrorAction Stop
try {
    if ($PSCmdlet.ParameterSetName -eq 'Credential' -and -not $Credential) {
        $Credential = Get-Credential -Message 'Enter the same target account used by Printer Management for this computer. The credential will be used only for this read-only comparison.'
        if (-not $Credential) { throw [OperationCanceledException]::new('Share diagnostic sign-in cancelled.') }
    }
    $result = Test-AdminShareAccess -Device ([pscustomobject]@{ Name = $ComputerName }) -Credential $Credential -CompareRootMetadata
    [pscustomobject]@{
        ComputerName = $ComputerName; SharePath = $result.Path; ReadAccess = $result.Success; Method = $result.Probe
        Category = $result.Category; NativeErrorCode = $result.NativeErrorCode; FailureStage = $result.FailureStage
        ErrorId = $result.ErrorId; Message = $result.FriendlyError; Detail = $result.Error
        RootMetadata = $result.MetadataProbe; WriteAccessTested = $false
    } | ConvertTo-Json -Depth 5
}
finally { $Credential = $null }
