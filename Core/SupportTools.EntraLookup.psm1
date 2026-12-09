#requires -Version 5.1
Set-StrictMode -Version 2.0

# Read-only Entra ID lookups used when an object does not exist in on-premises AD
# (for example Entra joined, cloud-only devices). Requires an existing Microsoft Graph
# session with Device.Read.All and User.Read.All.

$script:EntraDeviceFields = 'id,deviceId,displayName,accountEnabled,operatingSystem,operatingSystemVersion,trustType,approximateLastSignInDateTime,registrationDateTime,isCompliant,isManaged,onPremisesSyncEnabled'
$script:EntraUserFields = 'id,displayName,userPrincipalName,accountEnabled,onPremisesSyncEnabled,onPremisesSamAccountName,jobTitle,department,createdDateTime'

function ConvertTo-SupportToolsODataLiteral {
    param([Parameter(Mandatory)][string]$Value)
    "'" + $Value.Replace("'", "''") + "'"
}

function Get-SupportToolsEntraValue {
    param($Item, [string]$Name)
    if ($null -eq $Item) { return $null }
    if ($Item -is [System.Collections.IDictionary]) { if ($Item.Contains($Name)) { return $Item[$Name] } else { return $null } }
    $property = $Item.PSObject.Properties[$Name]
    if ($property) { return $property.Value }
    return $null
}

function Invoke-SupportToolsEntraQuery {
    param([Parameter(Mandatory)][string]$Resource, [Parameter(Mandatory)][string]$Filter, [Parameter(Mandatory)][string]$Select)
    # Advanced query headers allow filters on properties such as onPremisesSamAccountName.
    $uri = 'https://graph.microsoft.com/v1.0/{0}?$filter={1}&$select={2}&$count=true&$top=10' -f $Resource, [Uri]::EscapeDataString($Filter), $Select
    $response = Invoke-MgGraphRequest -Method GET -Uri $uri -Headers @{ ConsistencyLevel = 'eventual' } -OutputType Hashtable -ErrorAction Stop
    @(Get-SupportToolsEntraValue $response 'value')
}

function ConvertTo-SupportToolsEntraResult {
    param([ValidateSet('Device', 'User')][string]$Kind, $Item, [int]$Count)
    $get = { param($n) Get-SupportToolsEntraValue $Item $n }
    $synced = [bool](& $get 'onPremisesSyncEnabled')
    if ($Kind -eq 'Device') {
        $trust = [string](& $get 'trustType')
        $join = switch ($trust) { 'AzureAd' { 'Entra joined' } 'ServerAd' { 'Hybrid joined' } 'Workplace' { 'Entra registered' } default { if ($trust) { $trust } else { 'Unknown join type' } } }
        $details = [ordered]@{
            'Join type' = $join; 'Operating system' = (('{0} {1}' -f (& $get 'operatingSystem'), (& $get 'operatingSystemVersion')).Trim())
            'Device ID' = & $get 'deviceId'; 'Managed' = & $get 'isManaged'; 'Compliant' = & $get 'isCompliant'
            'Registered' = & $get 'registrationDateTime'; 'Last sign-in' = & $get 'approximateLastSignInDateTime'
        }
    } else {
        $details = [ordered]@{
            'User principal name' = & $get 'userPrincipalName'; 'On-premises account' = & $get 'onPremisesSamAccountName'
            'Job title' = & $get 'jobTitle'; 'Department' = & $get 'department'; 'Created' = & $get 'createdDateTime'
        }
    }
    [pscustomobject]@{
        Kind = $Kind
        Id = [string](& $get 'id')
        DeviceId = if ($Kind -eq 'Device') { [string](& $get 'deviceId') } else { '' }
        Name = [string](& $get 'displayName')
        Enabled = & $get 'accountEnabled'
        SyncedFromAd = $synced
        Count = $Count
        Details = $details
    }
}

function Find-SupportToolsEntraObject {
    # Returns the first matching device (by display name) or user (by UPN, mail nickname or
    # on-premises sAMAccountName), or $null when nothing matches. Read-only.
    param([Parameter(Mandatory)][string]$Name)
    $Name = $Name.Trim()
    if (-not $Name -or $Name.Length -gt 256) { throw 'Enter a valid device or user name.' }
    $literal = ConvertTo-SupportToolsODataLiteral $Name
    if ($Name -notlike '*@*') {
        $devices = @(Invoke-SupportToolsEntraQuery -Resource 'devices' -Filter "displayName eq $literal" -Select $script:EntraDeviceFields)
        if ($devices.Count) {
            # Prefer the most recently active registration when stale duplicates exist.
            $best = @($devices | Sort-Object { [string](Get-SupportToolsEntraValue $_ 'approximateLastSignInDateTime') } -Descending)[0]
            return ConvertTo-SupportToolsEntraResult -Kind Device -Item $best -Count $devices.Count
        }
        $userFilter = "onPremisesSamAccountName eq $literal or mailNickname eq $literal"
    } else {
        $userFilter = "userPrincipalName eq $literal or mail eq $literal"
    }
    $users = @(Invoke-SupportToolsEntraQuery -Resource 'users' -Filter $userFilter -Select $script:EntraUserFields)
    if ($users.Count) { return ConvertTo-SupportToolsEntraResult -Kind User -Item $users[0] -Count $users.Count }
    return $null
}

function Format-SupportToolsStorage {
    param($Bytes)
    $value = 0.0
    if ($null -eq $Bytes -or -not [double]::TryParse([string]$Bytes, [ref]$value) -or $value -le 0) { return $null }
    return ('{0:N0} GB' -f ($value / 1GB))
}

function Format-SupportToolsGraphDate {
    # Graph dates as local "yyyy-MM-dd HH:mm"; empty / unset (0001-01-01) values give $null.
    param($Value)
    if ($null -eq $Value -or "$Value" -eq '') { return $null }
    $parsed = [DateTimeOffset]::MinValue
    if ($Value -is [datetime]) { $parsed = [DateTimeOffset]$Value }
    elseif (-not [DateTimeOffset]::TryParse([string]$Value, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsed)) { return [string]$Value }
    if ($parsed.Year -le 1601) { return $null }
    return $parsed.ToLocalTime().ToString('yyyy-MM-dd HH:mm')
}

function Get-SupportToolsIntuneLastLoggedOnUser {
    # Last user who signed in to a managed device (Intune usersLoggedOn, Graph beta only).
    # Returns "Name (upn) at date", or $null when unknown. Never throws: optional detail.
    param([Parameter(Mandatory)][string]$ManagedDeviceId, [hashtable]$UserCache = @{})
    if ($ManagedDeviceId -notmatch '^[0-9a-fA-F-]{36}$') { return $null }
    try {
        $uri = "https://graph.microsoft.com/beta/deviceManagement/managedDevices/$ManagedDeviceId`?`$select=id,usersLoggedOn"
        $device = Invoke-MgGraphRequest -Method GET -Uri $uri -OutputType Hashtable -ErrorAction Stop
        $sessions = @(Get-SupportToolsEntraValue $device 'usersLoggedOn' | Where-Object { $_ })
        if (-not $sessions.Count) { return $null }
        $last = @($sessions | Sort-Object { $date = Get-SupportToolsEntraValue $_ 'lastLogOnDateTime'; if ($date -is [datetime]) { $date.ToUniversalTime().ToString('o') } else { [string]$date } } -Descending)[0]
        $userId = [string](Get-SupportToolsEntraValue $last 'userId')
        $when = Format-SupportToolsGraphDate (Get-SupportToolsEntraValue $last 'lastLogOnDateTime')
        $name = $userId
        if ($userId -match '^[0-9a-fA-F-]{36}$') {
            if (-not $UserCache.ContainsKey($userId)) {
                try {
                    $user = Invoke-MgGraphRequest -Method GET -Uri "https://graph.microsoft.com/v1.0/users/$userId`?`$select=displayName,userPrincipalName" -OutputType Hashtable -ErrorAction Stop
                    $display = [string](Get-SupportToolsEntraValue $user 'displayName'); $upn = [string](Get-SupportToolsEntraValue $user 'userPrincipalName')
                    $UserCache[$userId] = if ($display -and $upn) { "$display ($upn)" } elseif ($upn) { $upn } else { $display }
                } catch { $UserCache[$userId] = $userId }
            }
            $name = $UserCache[$userId]
        }
        if (-not $name) { return $null }
        if ($when) { return "$name at $when" }
        return $name
    } catch { return $null }
}

function Get-SupportToolsIntuneUserDevices {
    # Intune managed devices of an Entra user, newest check-in first, with compliance and the
    # last logged-on user of each. Read-only. Requires DeviceManagementManagedDevices.Read.All.
    param([Parameter(Mandatory)][string]$UserId, [int]$Max = 15)
    if ($UserId -notmatch '^[0-9a-fA-F-]{36}$') { throw "Invalid Entra user object ID: $UserId" }
    $response = Invoke-MgGraphRequest -Method GET -Uri "https://graph.microsoft.com/v1.0/users/$UserId/managedDevices" -OutputType Hashtable -ErrorAction Stop
    $devices = @(Get-SupportToolsEntraValue $response 'value' | Where-Object { $_ })
    $sorted = @($devices | Sort-Object { $date = Get-SupportToolsEntraValue $_ 'lastSyncDateTime'; if ($date -is [datetime]) { $date.ToUniversalTime().ToString('o') } else { [string]$date } } -Descending | Select-Object -First $Max)
    $cache = @{}
    foreach ($item in $sorted) {
        $get = { param($n) Get-SupportToolsEntraValue $item $n }
        [pscustomobject]@{
            DeviceName       = [string](& $get 'deviceName')
            Compliance       = [string](& $get 'complianceState')
            LastCheckIn      = Format-SupportToolsGraphDate (& $get 'lastSyncDateTime')
            OperatingSystem  = (('{0} {1}' -f (& $get 'operatingSystem'), (& $get 'osVersion')).Trim())
            Model            = ((('{0} {1}' -f (& $get 'manufacturer'), (& $get 'model')).Trim()))
            SerialNumber     = [string](& $get 'serialNumber')
            LastLoggedOnUser = Get-SupportToolsIntuneLastLoggedOnUser -ManagedDeviceId ([string](& $get 'id')) -UserCache $cache
            Total            = $devices.Count
        }
    }
}

function Get-SupportToolsIntuneDevice {
    # Read-only Intune (managed device) data for an Entra device. Matches by Entra device ID
    # first, then by device name. Returns ordered details, or $null when not enrolled.
    # Requires DeviceManagementManagedDevices.Read.All.
    param([string]$AzureAdDeviceId, [string]$Name)
    $filters = @()
    if ($AzureAdDeviceId -match '^[0-9a-fA-F-]{36}$') { $filters += "azureADDeviceId eq '$AzureAdDeviceId'" }
    if ($Name -and $Name.Trim()) { $filters += 'deviceName eq ' + (ConvertTo-SupportToolsODataLiteral $Name.Trim()) }
    if (-not $filters.Count) { return $null }

    $devices = @()
    $found = 0
    foreach ($filter in $filters) {
        $uri = 'https://graph.microsoft.com/v1.0/deviceManagement/managedDevices?$filter={0}' -f [Uri]::EscapeDataString($filter)
        $response = Invoke-MgGraphRequest -Method GET -Uri $uri -OutputType Hashtable -ErrorAction Stop
        $devices = @(Get-SupportToolsEntraValue $response 'value')
        $found = $devices.Count
        if ($found) { break }
    }
    if (-not $found) { return $null }

    # Several enrollments of the same name: show the one that synced last.
    $item = @($devices | Sort-Object { [string](Get-SupportToolsEntraValue $_ 'lastSyncDateTime') } -Descending)[0]
    $get = { param($n) Get-SupportToolsEntraValue $item $n }
    $userName = [string](& $get 'userDisplayName')
    $upn = [string](& $get 'userPrincipalName')
    $primaryUser = if ($userName -and $upn) { "$userName ($upn)" } elseif ($upn) { $upn } else { $userName }
    $free = Format-SupportToolsStorage (& $get 'freeStorageSpaceInBytes')
    $total = Format-SupportToolsStorage (& $get 'totalStorageSpaceInBytes')
    $details = [ordered]@{
        'Intune device name' = & $get 'deviceName'
        'Primary user'       = $primaryUser
        'Last logged-on user' = Get-SupportToolsIntuneLastLoggedOnUser -ManagedDeviceId ([string](& $get 'id'))
        'Compliance'         = & $get 'complianceState'
        'Last check-in'      = Format-SupportToolsGraphDate (& $get 'lastSyncDateTime')
        'Enrolled'           = Format-SupportToolsGraphDate (& $get 'enrolledDateTime')
        'Ownership'          = & $get 'managedDeviceOwnerType'
        'Managed by'         = & $get 'managementAgent'
        'Enrollment type'    = & $get 'deviceEnrollmentType'
        'Manufacturer'       = & $get 'manufacturer'
        'Model'              = & $get 'model'
        'Serial number'      = & $get 'serialNumber'
        'OS version'         = (('{0} {1}' -f (& $get 'operatingSystem'), (& $get 'osVersion')).Trim())
        'Encrypted'          = & $get 'isEncrypted'
        'Storage free'       = if ($free -and $total) { "$free of $total" } else { $null }
        'Wi-Fi MAC'          = & $get 'wiFiMacAddress'
        'Ethernet MAC'       = & $get 'ethernetMacAddress'
        'Category'           = & $get 'deviceCategoryDisplayName'
    }
    [pscustomobject]@{ Id = [string](& $get 'id'); Count = $found; Details = $details }
}

Export-ModuleMember -Function Find-SupportToolsEntraObject, ConvertTo-SupportToolsODataLiteral, Get-SupportToolsIntuneDevice, Get-SupportToolsIntuneUserDevices
