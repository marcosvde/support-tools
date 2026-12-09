Set-StrictMode -Version 2.0

function Import-SupportToolsGraphModules {
    [CmdletBinding()]
    param(
        [switch]$DisableWamLogin,
        # Sign-in and Invoke-MgGraphRequest need only the authentication module (about 5 s to
        # load); Identity.DirectoryManagement (Get-MgDevice) adds about 16 s, so load it only
        # where those cmdlets are used.
        [switch]$AuthenticationOnly
    )

    $requiredModules = @('Microsoft.Graph.Authentication')
    if (-not $AuthenticationOnly) { $requiredModules += 'Microsoft.Graph.Identity.DirectoryManagement' }

    # Already loaded modules are skipped; Import-Module itself reports a missing module, so no
    # slow Get-Module -ListAvailable scan of every module folder is needed.
    $missingModules = New-Object System.Collections.Generic.List[string]
    foreach ($moduleName in $requiredModules) {
        if (Get-Module -Name $moduleName) { continue }
        try { Import-Module $moduleName -ErrorAction Stop }
        catch [System.IO.FileNotFoundException] { $missingModules.Add($moduleName) }
        catch {
            if ($_.FullyQualifiedErrorId -like 'Modules_ModuleNotFound*') { $missingModules.Add($moduleName) } else { throw }
        }
    }

    if ($missingModules.Count -gt 0) {
        throw "Missing Microsoft Graph PowerShell module(s): $($missingModules -join ', ')."
    }

    if ($DisableWamLogin) {
        try {
            Set-MgGraphOption -DisableLoginByWAM $true -ErrorAction Stop
        }
        catch {
            Write-Warning 'Unable to disable Graph WAM login; continuing with default Microsoft Graph authentication.'
        }
    }
}

function Get-SupportToolsGraphContext {
    [CmdletBinding()]
    param()

    return Get-MgContext -ErrorAction Stop
}

function Connect-SupportToolsGraphSession {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string[]]$Scopes
    )

    $context = Get-SupportToolsGraphContext
    $currentScopes = if ($context -and $context.Scopes) { @($context.Scopes) } else { @() }
    $missingScopes = @(
        $Scopes | Where-Object { $currentScopes -inotcontains $_ }
    )

    if (-not $context -or $missingScopes.Count -gt 0) {
        $requestedScopes = @(@($currentScopes) + @($Scopes) | Sort-Object -Unique)
        Connect-MgGraph -Scopes $requestedScopes -ContextScope CurrentUser -NoWelcome -ErrorAction Stop | Out-Null
        $context = Get-SupportToolsGraphContext
    }

    if (-not $context) {
        throw 'Microsoft Graph authentication completed without a usable context.'
    }
    if (@($Scopes | Where-Object { @($context.Scopes) -inotcontains $_ }).Count -gt 0) {
        throw 'Microsoft Graph authentication did not provide all required permissions.'
    }

    return $context
}

function Disconnect-SupportToolsGraphSession {
    [CmdletBinding()]
    param()

    Disconnect-MgGraph -ErrorAction Stop | Out-Null
}

# Direct Graph REST reads replacing Get-MgDevice / Get-MgDeviceMemberOf. They need only the
# authentication module (Invoke-MgGraphRequest), avoiding the ~16 s load of
# Microsoft.Graph.Identity.DirectoryManagement. Same parameters and result shape as the SDK
# cmdlets the tools used: properties read by name, groups with AdditionalProperties.
function Invoke-SupportToolsGraphGetAll {
    param([Parameter(Mandatory)][string]$Uri, [hashtable]$Headers = @{}, [switch]$All)
    $items = New-Object System.Collections.Generic.List[object]
    $next = $Uri
    while ($next) {
        $response = Invoke-MgGraphRequest -Method GET -Uri $next -Headers $Headers -OutputType Hashtable -ErrorAction Stop
        if ($response -and $response.ContainsKey('value')) { foreach ($item in @($response['value'])) { if ($null -ne $item) { $items.Add($item) } } }
        $next = if ($All -and $response -and $response.ContainsKey('@odata.nextLink')) { [string]$response['@odata.nextLink'] } else { $null }
    }
    foreach ($item in $items) { $item }
}

function Get-SupportToolsGraphDevice {
    [CmdletBinding()]
    param([string]$Filter, [string]$Search, [string[]]$Property, [string]$ConsistencyLevel)
    $query = New-Object System.Collections.Generic.List[string]
    if ($Filter) { $query.Add('$filter=' + [Uri]::EscapeDataString($Filter)) }
    if ($Search) { $query.Add('$search=' + [Uri]::EscapeDataString($Search)) }
    if ($Property) { $query.Add('$select=' + (($Property | ForEach-Object { [Uri]::EscapeDataString($_) }) -join ',')) }
    $headers = @{}
    if ($ConsistencyLevel) { $headers.ConsistencyLevel = $ConsistencyLevel; $query.Add('$count=true') }
    $uri = 'https://graph.microsoft.com/v1.0/devices'
    if ($query.Count) { $uri += '?' + ($query -join '&') }
    try {
        foreach ($item in Invoke-SupportToolsGraphGetAll -Uri $uri -Headers $headers) { [pscustomobject]$item }
    } catch {
        if ($ErrorActionPreference -in @('SilentlyContinue', 'Ignore')) { return }
        $PSCmdlet.ThrowTerminatingError($_)
    }
}

function Get-SupportToolsGraphDeviceMemberOf {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$DeviceId, [switch]$All)
    if ($DeviceId -notmatch '^[0-9a-fA-F-]{36}$') { throw "Invalid Entra device object ID: $DeviceId" }
    $uri = "https://graph.microsoft.com/v1.0/devices/$DeviceId/memberOf?`$select=id,displayName"
    try {
        foreach ($item in Invoke-SupportToolsGraphGetAll -Uri $uri -All:$All) {
            [pscustomobject]@{ Id = [string]$item['id']; DisplayName = [string]$item['displayName']; AdditionalProperties = $item }
        }
    } catch {
        if ($ErrorActionPreference -in @('SilentlyContinue', 'Ignore')) { return }
        $PSCmdlet.ThrowTerminatingError($_)
    }
}

Export-ModuleMember -Function Import-SupportToolsGraphModules, Get-SupportToolsGraphContext, Connect-SupportToolsGraphSession, Disconnect-SupportToolsGraphSession, Get-SupportToolsGraphDevice, Get-SupportToolsGraphDeviceMemberOf
