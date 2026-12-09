Set-StrictMode -Version 2.0
$script:DirectoryCredential = $null
$script:SessionServer = $null

# Tools started from the dashboard inherit its environment sign-in; reads then need no prompt.
Import-Module (Join-Path $PSScriptRoot 'SupportTools.Session.psm1') -ErrorAction Stop
$script:InheritedSession = Get-SupportToolsSession
if ($script:InheritedSession) {
    $script:DirectoryCredential = $script:InheritedSession.Credential
    $script:SessionServer = $script:InheritedSession.Profile.DomainController
}

function Get-SupportToolsDirectoryServer {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Default)
    # Domain controller chosen in the dashboard environment, or the tool's default.
    if ($script:SessionServer) { return $script:SessionServer }
    return $Default
}

function Get-RiversideADReadCredential {
    [CmdletBinding()]
    param()
    return $script:DirectoryCredential
}

function Set-RiversideADReadCredential {
    [CmdletBinding()]
    param([Parameter(Mandatory)][pscredential]$Credential)
    # The caller has already validated this credential with a directory read.
    $script:DirectoryCredential = $Credential
}

function Clear-RiversideADCredential {
    [CmdletBinding()]
    param()

    $script:DirectoryCredential = $null
}

function Invoke-RiversideADRead {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('Get-ADComputer', 'Get-ADUser', 'Get-ADObject', 'Get-ADDomain', 'Get-ADOrganizationalUnit', 'Search-ADAccount')]
        [string]$Command,
        [Parameter(Mandatory)]
        [hashtable]$Parameters,
        [bool]$AllowPrompt = $true
    )

    $query = @{} + $Parameters
    $query.ErrorAction = 'Stop'
    if ($query.ContainsKey('Credential')) { return (& $Command @query) }
    if ($script:DirectoryCredential) { $query.Credential = $script:DirectoryCredential }

    try {
        return (& $Command @query)
    }
    catch [Microsoft.ActiveDirectory.Management.ADException], [Microsoft.ActiveDirectory.Management.ADServerDownException], [System.UnauthorizedAccessException], [System.Security.Authentication.AuthenticationException] {
        if ($_.FullyQualifiedErrorId -match 'ADIdentityNotFoundException' -or -not $AllowPrompt) { throw }
        Write-Warning "Active Directory lookup failed: $($_.Exception.Message)"
        $script:DirectoryCredential = $null
        $credential = Get-Credential -Message 'Enter a domain account (DOMAIN\username or AD UPN) for Active Directory lookup. Do not use the computer LocalAdmin account.'
        if (-not $credential) {
            throw [System.OperationCanceledException]::new('Active Directory sign-in cancelled. Device or user absence was not confirmed.')
        }
        $query.Credential = $credential
        $result = & $Command @query
        $script:DirectoryCredential = $credential
        return $result
    }
}

$script:AdWarmup = $null

function Start-SupportToolsAdWarmup {
    # The first Active Directory call of a process takes ~6 s (module load and ADWS channel
    # setup); later calls take ~1 s. Doing one harmless read in a background runspace while the
    # window opens moves that wait off the user's first search. Runs once per process, never
    # blocks, and ignores every failure. Read-only (Get-ADDomain).
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Server, [pscredential]$Credential)
    # Process-wide guard: tools re-import this module (-Force) in background runspaces.
    if (-not $Server -or [AppDomain]::CurrentDomain.GetData('SupportToolsAdWarmup')) { return }
    [AppDomain]::CurrentDomain.SetData('SupportToolsAdWarmup', $true)
    try {
        $shell = [powershell]::Create()
        $null = $shell.AddScript({
            param($TargetServer, $TargetCredential)
            try {
                $env:ADPS_LoadDefaultDrive = 0
                Import-Module ActiveDirectory -ErrorAction Stop
                $query = @{ Server = $TargetServer; ErrorAction = 'Stop' }
                if ($TargetCredential) { $query.Credential = $TargetCredential }
                $null = Get-ADDomain @query
            } catch { }
        }).AddArgument($Server).AddArgument($Credential)
        $script:AdWarmup = @{ Shell = $shell; Handle = $shell.BeginInvoke() }
    } catch { $script:AdWarmup = $null }
}

# Tools started from the dashboard (direct route) warm up right away with the validated sign-in.
if ($script:InheritedSession -and -not $script:InheritedSession.Profile.JumpServer) {
    Start-SupportToolsAdWarmup -Server $script:SessionServer -Credential $script:DirectoryCredential
}

Export-ModuleMember -Function Invoke-RiversideADRead, Clear-RiversideADCredential, Get-RiversideADReadCredential, Set-RiversideADReadCredential, Get-SupportToolsDirectoryServer, Start-SupportToolsAdWarmup
