Set-StrictMode -Version 2.0

Import-Module (Join-Path $PSScriptRoot 'SupportTools.Session.psm1') -ErrorAction Stop

function Get-SupportToolsSharedAdminCredential {
    # The AD2 / AD3 account signed in from the dashboard, when the prompt asks for one.
    param([Parameter(Mandatory)][string]$Message)
    if ($Message -notmatch '^\s*Enter (AD2|AD3) credentials') { return $null }
    return (Get-SupportToolsAdminCredential -Type $Matches[1].ToUpperInvariant())
}

function Read-SupportToolsCredential {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Message
    )

    # Signed in once in the dashboard: reuse it instead of asking again in every tool.
    $shared = Get-SupportToolsSharedAdminCredential -Message $Message
    if ($shared) { return $shared }

    $credential = Get-Credential -Message $Message
    return $credential
}

Export-ModuleMember -Function Read-SupportToolsCredential, Get-SupportToolsSharedAdminCredential
