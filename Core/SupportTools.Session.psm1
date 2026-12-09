#requires -Version 5.1
Set-StrictMode -Version 2.0

# Shares the environment chosen in the dashboard (jump server, domain controller and
# sign-in) with the tools it starts. The data lives only in the dashboard process
# environment, which child processes inherit. The password is protected with DPAPI for
# the current Windows user and is never written to disk.

$script:SessionVariable = 'SUPPORTTOOLS_SESSION'

function Publish-SupportToolsSession {
    param([Parameter(Mandatory)]$Context)
    $profile = $Context.Profile
    $data = [ordered]@{
        Schema           = 1
        Name             = [string]$profile.Name
        JumpServer       = [string]$profile.JumpServer
        DomainController = [string]$profile.DomainController
        UserName         = [string]$Context.Credential.UserName
        Secret           = ConvertFrom-SecureString -SecureString $Context.Credential.Password
    }
    [Environment]::SetEnvironmentVariable($script:SessionVariable, ($data | ConvertTo-Json -Compress), 'Process')
}

function Clear-SupportToolsSession {
    [Environment]::SetEnvironmentVariable($script:SessionVariable, $null, 'Process')
}

function Get-SupportToolsSession {
    # Returns @{ Profile; Credential } or $null when no usable session was inherited.
    $raw = [Environment]::GetEnvironmentVariable($script:SessionVariable, 'Process')
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    try {
        $data = $raw | ConvertFrom-Json -ErrorAction Stop
        if ($data.Schema -ne 1 -or -not $data.UserName -or -not $data.DomainController -or -not $data.Secret) { return $null }
        $password = ConvertTo-SecureString -String ([string]$data.Secret) -ErrorAction Stop
        [pscustomobject]@{
            Profile    = [pscustomobject]@{ Name = [string]$data.Name; JumpServer = [string]$data.JumpServer; DomainController = [string]$data.DomainController; UserName = [string]$data.UserName }
            Credential = New-Object System.Management.Automation.PSCredential([string]$data.UserName, $password)
        }
    } catch {
        # A damaged or foreign value (another user, another machine) is ignored.
        return $null
    }
}

function Get-SupportToolsSessionServer {
    param([string]$Default)
    $session = Get-SupportToolsSession
    if ($session) { return $session.Profile.DomainController }
    return $Default
}

# AD2 / AD3 administrative accounts signed in once in the dashboard. Same rules as the
# environment: process environment only (inherited by tools started afterwards), password
# protected with DPAPI for the current Windows user, never written to disk.
function Get-SupportToolsAdminVariable {
    param([Parameter(Mandatory)][ValidateSet('AD2', 'AD3')][string]$Type)
    return "SUPPORTTOOLS_ADMIN_$Type"
}

function Publish-SupportToolsAdminCredential {
    param(
        [Parameter(Mandatory)][ValidateSet('AD2', 'AD3')][string]$Type,
        [Parameter(Mandatory)][System.Management.Automation.PSCredential]$Credential
    )
    $data = [ordered]@{
        Schema   = 1
        UserName = [string]$Credential.UserName
        Secret   = ConvertFrom-SecureString -SecureString $Credential.Password
    }
    [Environment]::SetEnvironmentVariable((Get-SupportToolsAdminVariable $Type), ($data | ConvertTo-Json -Compress), 'Process')
}

function Get-SupportToolsAdminCredential {
    # Returns the shared PSCredential, or $null when none (or a damaged one) was inherited.
    param([Parameter(Mandatory)][ValidateSet('AD2', 'AD3')][string]$Type)
    $raw = [Environment]::GetEnvironmentVariable((Get-SupportToolsAdminVariable $Type), 'Process')
    if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
    try {
        $data = $raw | ConvertFrom-Json -ErrorAction Stop
        if ($data.Schema -ne 1 -or -not $data.UserName -or -not $data.Secret) { return $null }
        $password = ConvertTo-SecureString -String ([string]$data.Secret) -ErrorAction Stop
        return (New-Object System.Management.Automation.PSCredential([string]$data.UserName, $password))
    } catch { return $null }
}

function Clear-SupportToolsAdminCredential {
    param([ValidateSet('AD2', 'AD3')][string[]]$Type = @('AD2', 'AD3'))
    foreach ($item in $Type) { [Environment]::SetEnvironmentVariable((Get-SupportToolsAdminVariable $item), $null, 'Process') }
}

# Optional "remember" store for the AD2 / AD3 accounts, only when the technician ticks the
# box in the dashboard dialog. The password is encrypted with DPAPI for the current Windows
# user (same protection as the environment password); nothing else leaves the process.
function Get-SupportToolsSavedAdminStorePath {
    param([string]$Path)
    if ($Path) { return $Path }
    return (Join-Path (Join-Path $env:LOCALAPPDATA 'EssilorLuxotticaSupportTools') 'AdminAccounts.json')
}

function Read-SupportToolsSavedAdminStore {
    param([string]$Path)
    $file = Get-SupportToolsSavedAdminStorePath -Path $Path
    if (-not (Test-Path -LiteralPath $file)) { return @{} }
    try {
        $data = Get-Content -LiteralPath $file -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        $entries = @{}
        foreach ($type in 'AD2', 'AD3') {
            $entry = if ($data.PSObject.Properties[$type]) { $data.$type } else { $null }
            if ($entry -and $entry.UserName -and $entry.Secret -and [string]$entry.Secret -match '^[0-9a-fA-F]+$') { $entries[$type] = @{ UserName = [string]$entry.UserName; Secret = [string]$entry.Secret } }
        }
        return $entries
    } catch { return @{} }   # damaged store: treated as nothing remembered
}

function Write-SupportToolsSavedAdminStore {
    param([hashtable]$Entries, [string]$Path)
    $file = Get-SupportToolsSavedAdminStorePath -Path $Path
    $directory = Split-Path -Parent $file
    if (-not (Test-Path -LiteralPath $directory)) { [void](New-Item -ItemType Directory -Path $directory -Force) }
    $document = [ordered]@{ Schema = 1 }
    foreach ($type in 'AD2', 'AD3') { if ($Entries.ContainsKey($type)) { $document[$type] = [ordered]@{ UserName = $Entries[$type].UserName; Secret = $Entries[$type].Secret } } }
    $temp = $file + '.tmp'
    [IO.File]::WriteAllText($temp, ($document | ConvertTo-Json -Depth 4), [Text.Encoding]::UTF8)
    Move-Item -LiteralPath $temp -Destination $file -Force
}

function Save-SupportToolsSavedAdminCredential {
    param(
        [Parameter(Mandatory)][ValidateSet('AD2', 'AD3')][string]$Type,
        [Parameter(Mandatory)][System.Management.Automation.PSCredential]$Credential,
        [string]$Path
    )
    $entries = Read-SupportToolsSavedAdminStore -Path $Path
    $entries[$Type] = @{ UserName = [string]$Credential.UserName; Secret = (ConvertFrom-SecureString -SecureString $Credential.Password) }
    Write-SupportToolsSavedAdminStore -Entries $entries -Path $Path
}

function Get-SupportToolsSavedAdminCredential {
    # Returns the remembered PSCredential, or $null (nothing saved, damaged, other user/machine).
    param([Parameter(Mandatory)][ValidateSet('AD2', 'AD3')][string]$Type, [string]$Path)
    $entries = Read-SupportToolsSavedAdminStore -Path $Path
    if (-not $entries.ContainsKey($Type)) { return $null }
    try {
        $password = ConvertTo-SecureString -String $entries[$Type].Secret -ErrorAction Stop
        return (New-Object System.Management.Automation.PSCredential($entries[$Type].UserName, $password))
    } catch { return $null }
}

function Remove-SupportToolsSavedAdminCredential {
    param([ValidateSet('AD2', 'AD3')][string[]]$Type = @('AD2', 'AD3'), [string]$Path)
    $entries = Read-SupportToolsSavedAdminStore -Path $Path
    foreach ($item in $Type) { [void]$entries.Remove($item) }
    if ($entries.Count -eq 0) {
        $file = Get-SupportToolsSavedAdminStorePath -Path $Path
        if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue }
    } else { Write-SupportToolsSavedAdminStore -Entries $entries -Path $Path }
}

Export-ModuleMember -Function Publish-SupportToolsSession, Clear-SupportToolsSession, Get-SupportToolsSession, Get-SupportToolsSessionServer, Publish-SupportToolsAdminCredential, Get-SupportToolsAdminCredential, Clear-SupportToolsAdminCredential, Save-SupportToolsSavedAdminCredential, Get-SupportToolsSavedAdminCredential, Remove-SupportToolsSavedAdminCredential
