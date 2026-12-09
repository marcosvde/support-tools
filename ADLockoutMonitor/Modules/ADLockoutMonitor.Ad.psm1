Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'ADLockoutMonitor.Core.psm1')
$script:InteractiveDirectoryAuthentication = $false

function Enable-ADLockoutInteractiveDirectoryAuthentication {
    [CmdletBinding()]
    param()
    $script:InteractiveDirectoryAuthentication = $true
}

function Invoke-ADLockoutDirectoryRead {
    param([string]$Command, [hashtable]$Parameters)
    if ($script:InteractiveDirectoryAuthentication) {
        return Invoke-RiversideADRead -Command $Command -Parameters $Parameters
    }
    return (& $Command @Parameters)
}

function Import-ADLockoutActiveDirectoryModule {
    [CmdletBinding()]
    param()
    $previousLoadDefaultDrive = $env:ADPS_LoadDefaultDrive
    try {
        $env:ADPS_LoadDefaultDrive = '0'
        Import-Module ActiveDirectory -ErrorAction Stop
    }
    catch { throw "The ActiveDirectory PowerShell module is required for monitoring but could not be loaded: $($_.Exception.Message)" }
    finally { $env:ADPS_LoadDefaultDrive = $previousLoadDefaultDrive }
}

function Get-ADLockoutPdc {
    [CmdletBinding()]
    param([string]$DomainDnsName = $env:USERDNSDOMAIN, [string]$PreferredServer)
    Import-ADLockoutActiveDirectoryModule
    try {
        $servers = New-Object System.Collections.Generic.List[string]
        foreach ($server in @($PreferredServer, $DomainDnsName)) {
            if (-not [string]::IsNullOrWhiteSpace($server) -and -not @($servers | Where-Object { $_ -ieq $server.Trim() }).Count) {
                $servers.Add($server.Trim())
            }
        }
        $domain = $null
        $lastDiscoveryError = $null
        foreach ($server in $servers) {
            try {
                $domain = Invoke-ADLockoutDirectoryRead -Command Get-ADDomain -Parameters @{Server=$server;ErrorAction='Stop'}
                break
            }
            catch {
                if ($_.Exception -is [System.OperationCanceledException]) { throw }
                $lastDiscoveryError = $_
            }
        }
        if ($null -eq $domain -and $servers.Count -eq 0) {
            $domain = Invoke-ADLockoutDirectoryRead -Command Get-ADDomain -Parameters @{ErrorAction='Stop'}
        }
        if ($null -eq $domain -and $lastDiscoveryError) { throw $lastDiscoveryError }
        if ($null -eq $domain) { throw 'Active Directory did not return domain information.' }
        if ([string]::IsNullOrWhiteSpace($domain.PDCEmulator)) { throw 'The domain did not return a PDCEmulator value.' }
        return $domain.PDCEmulator
    }
    catch {
        if ($_.Exception -is [System.OperationCanceledException]) { throw }
        throw "Unable to discover the current PDC emulator: $($_.Exception.Message)"
    }
}

function Resolve-ADLockoutScope {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ScopeId, [Parameter(Mandatory)][string]$Pdc)
    $parsedGuid = [guid]::Empty
    if (-not [guid]::TryParse($ScopeId, [ref]$parsedGuid)) { throw "ScopeId is not a GUID: $ScopeId" }
    Import-ADLockoutActiveDirectoryModule
    try {
        $ou = Invoke-ADLockoutDirectoryRead -Command Get-ADOrganizationalUnit -Parameters @{Identity=$ScopeId;Server=$Pdc;Properties=@('ObjectGUID','DistinguishedName','Name');ErrorAction='Stop'}
        return [pscustomobject]@{ ScopeId=$ScopeId.ToLowerInvariant(); Resolved=$true; DistinguishedName=$ou.DistinguishedName; DisplayName=$ou.Name; Error=$null }
    }
    catch {
        if ($_.Exception -is [System.OperationCanceledException]) { throw }
        return [pscustomobject]@{ ScopeId=$ScopeId.ToLowerInvariant(); Resolved=$false; DistinguishedName=$null; DisplayName=$null; Error=$_.Exception.Message }
    }
}

function Resolve-ADLockoutBrowseRoots {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Pdc, [Parameter(Mandatory)][string[]]$BrowseRootIds)

    Import-ADLockoutActiveDirectoryModule
    $rootsByGuid = @{}
    foreach ($browseRootId in @($BrowseRootIds)) {
        $parsedGuid = [guid]::Empty
        if (-not [guid]::TryParse($browseRootId, [ref]$parsedGuid)) { throw "Configured browse root is not a GUID: $browseRootId" }
        try {
            $ou = Invoke-ADLockoutDirectoryRead -Command Get-ADOrganizationalUnit -Parameters @{Identity=$browseRootId;Server=$Pdc;Properties=@('ObjectGUID','DistinguishedName','Name');ErrorAction='Stop'}
            $scopeId = $ou.ObjectGUID.ToString().ToLowerInvariant()
            $rootsByGuid[$scopeId] = [pscustomobject]@{ ScopeId=$scopeId; Name=$ou.Name; DistinguishedName=$ou.DistinguishedName; DisplayPath=(Get-ADLockoutScopeDisplayPath -DistinguishedName $ou.DistinguishedName) }
        }
        catch { throw "Configured browse root '$browseRootId' could not be resolved on PDC '$Pdc': $($_.Exception.Message)" }
    }
    return @($rootsByGuid.Values | Sort-Object DisplayPath)
}

function Get-ADLockoutOrganizationalUnitCandidates {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Pdc,
        [string]$SearchBase,
        [ValidateRange(1, 500)][int]$ResultSetSize = 250
    )

    Import-ADLockoutActiveDirectoryModule
    if ([string]::IsNullOrWhiteSpace($SearchBase)) {
        $SearchBase = (Invoke-ADLockoutDirectoryRead -Command Get-ADDomain -Parameters @{Server=$Pdc;ErrorAction='Stop'}).DistinguishedName
    }
    try {
        return @(Invoke-ADLockoutDirectoryRead -Command Get-ADOrganizationalUnit -Parameters @{Server=$Pdc;SearchBase=$SearchBase;SearchScope='Subtree';Filter='*';ResultSetSize=$ResultSetSize;Properties=@('ObjectGUID','DistinguishedName','Name');ErrorAction='Stop'} |
            Sort-Object DistinguishedName |
            ForEach-Object {
                [pscustomobject]@{
                    ScopeId = $_.ObjectGUID.ToString().ToLowerInvariant()
                    Name = $_.Name
                    DistinguishedName = $_.DistinguishedName
                    DisplayName = ('{0} - {1}' -f $_.Name, $_.DistinguishedName)
                }
            })
    }
    catch { throw "Unable to enumerate organizational units from PDC '$Pdc': $($_.Exception.Message)" }
}

function Get-ADLockoutMonitoringScopeTree {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Pdc,
        [string[]]$BrowseRootIds,
        [ValidateRange(1, 5000)][int]$ResultSetSize = 2500,
        # Return only the T2/T3 roots; children are loaded when a node is expanded
        # (Get-ADLockoutMonitoringScopeChildren), saving one query per tier root.
        [switch]$RootsOnly
    )

    Import-ADLockoutActiveDirectoryModule
    try {
        $browseRoots = if (@($BrowseRootIds).Count -gt 0) { @(Resolve-ADLockoutBrowseRoots -Pdc $Pdc -BrowseRootIds $BrowseRootIds) } else { @() }
        # One query for both tier roots (each query to a remote DC costs seconds).
        $tierRootObjects = @(Invoke-ADLockoutDirectoryRead -Command Get-ADOrganizationalUnit -Parameters @{Server=$Pdc;LDAPFilter='(|(name=T2)(name=T3))';ResultSetSize=$ResultSetSize;Properties=@('ObjectGUID','DistinguishedName','Name');ErrorAction='Stop'})

        $includedTierRootObjects = @(Get-ADLockoutScopesWithinBrowseRoots -ScopeCandidates @($tierRootObjects | Where-Object { (Get-ADLockoutTier -DistinguishedName $_.DistinguishedName) -eq $_.Name } | ForEach-Object {
                [pscustomobject]@{ ScopeId=$_.ObjectGUID.ToString().ToLowerInvariant(); Name=$_.Name; DistinguishedName=$_.DistinguishedName; Tier=$_.Name; DisplayPath=(Get-ADLockoutScopeDisplayPath -DistinguishedName $_.DistinguishedName) }
            }) -BrowseRoots $browseRoots)
        $tierRoots = @(Get-UniqueADLockoutScopeNodes -Scopes @($includedTierRootObjects | ForEach-Object {
                [pscustomobject]@{
                    ScopeId = $_.ScopeId
                    Name = $_.Name
                    DistinguishedName = $_.DistinguishedName
                    ParentDistinguishedName = Get-ADLockoutParentDistinguishedName -DistinguishedName $_.DistinguishedName
                    Tier = $_.Name
                    DisplayPath = Get-ADLockoutScopeDisplayPath -DistinguishedName $_.DistinguishedName
                    IsTierRoot = $true
                }
            }))

        $itemsByGuid = @{}
        foreach ($root in $tierRoots) { $itemsByGuid[$root.ScopeId] = $root }
        foreach ($root in $(if ($RootsOnly) { @() } else { $tierRoots })) {
            $children = @(Invoke-ADLockoutDirectoryRead -Command Get-ADOrganizationalUnit -Parameters @{Server=$Pdc;SearchBase=$root.DistinguishedName;SearchScope='OneLevel';Filter='*';ResultSetSize=$ResultSetSize;Properties=@('ObjectGUID','DistinguishedName','Name');ErrorAction='Stop'})
            foreach ($ou in $children) {
                $scopeId = $ou.ObjectGUID.ToString().ToLowerInvariant()
                if ($itemsByGuid.ContainsKey($scopeId)) { continue }
                $itemsByGuid[$scopeId] = [pscustomobject]@{
                    ScopeId = $scopeId
                    Name = $ou.Name
                    DistinguishedName = $ou.DistinguishedName
                    ParentDistinguishedName = Get-ADLockoutParentDistinguishedName -DistinguishedName $ou.DistinguishedName
                    Tier = $root.Tier
                    DisplayPath = Get-ADLockoutScopeDisplayPath -DistinguishedName $ou.DistinguishedName
                    IsTierRoot = $false
                }
            }
        }
        return @(Get-UniqueADLockoutScopeNodes -Scopes @($itemsByGuid.Values))
    }
    catch { throw "Unable to enumerate the readable T2/T3 monitoring hierarchy from PDC '$Pdc': $($_.Exception.Message)" }
}

function Get-ADLockoutMonitoringScopeChildren {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Pdc,
        [Parameter(Mandatory)][string]$ParentDistinguishedName,
        [Parameter(Mandatory)][ValidateSet('T2','T3')][string]$Tier,
        [ValidateRange(1, 1000)][int]$ResultSetSize = 500
    )

    Import-ADLockoutActiveDirectoryModule
    try {
        return @(Invoke-ADLockoutDirectoryRead -Command Get-ADOrganizationalUnit -Parameters @{Server=$Pdc;SearchBase=$ParentDistinguishedName;SearchScope='OneLevel';Filter='*';ResultSetSize=$ResultSetSize;Properties=@('ObjectGUID','DistinguishedName','Name');ErrorAction='Stop'} |
            Sort-Object Name |
            ForEach-Object {
                [pscustomobject]@{
                    ScopeId = $_.ObjectGUID.ToString().ToLowerInvariant()
                    Name = $_.Name
                    DistinguishedName = $_.DistinguishedName
                    ParentDistinguishedName = Get-ADLockoutParentDistinguishedName -DistinguishedName $_.DistinguishedName
                    Tier = $Tier
                    DisplayPath = Get-ADLockoutScopeDisplayPath -DistinguishedName $_.DistinguishedName
                    IsTierRoot = $false
                }
            })
    }
    catch { throw "Unable to enumerate child organizational units from PDC '$Pdc': $($_.Exception.Message)" }
}

function Find-ADLockoutMonitoringScope {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Pdc,
        [Parameter(Mandatory)]$TierRoots,
        [AllowEmptyString()][string]$SearchText,
        [ValidateRange(1, 250)][int]$ResultSetSize = 100
    )

    $query = $SearchText.Trim()
    if ([string]::IsNullOrWhiteSpace($query)) { return @() }
    $escaped = $query.Replace('\', '\5c').Replace('*', '\2a').Replace('(', '\28').Replace(')', '\29').Replace([string][char]0, '\00')
    $results = @{}
    foreach ($root in @($TierRoots)) {
        $matches = @(Invoke-ADLockoutDirectoryRead -Command Get-ADOrganizationalUnit -Parameters @{Server=$Pdc;SearchBase=$root.DistinguishedName;SearchScope='Subtree';LDAPFilter=('(name=*{0}*)' -f $escaped);ResultSetSize=$ResultSetSize;Properties=@('ObjectGUID','DistinguishedName','Name');ErrorAction='Stop'})
        foreach ($ou in $matches) {
            $scopeId = $ou.ObjectGUID.ToString().ToLowerInvariant()
            $results[$scopeId] = [pscustomobject]@{ ScopeId=$scopeId; Name=$ou.Name; DistinguishedName=$ou.DistinguishedName; ParentDistinguishedName=(Get-ADLockoutParentDistinguishedName -DistinguishedName $ou.DistinguishedName); Tier=$root.Tier; DisplayPath=(Get-ADLockoutScopeDisplayPath $ou.DistinguishedName); IsTierRoot=$false }
        }
    }
    return @(Get-UniqueADLockoutScopeNodes -Scopes @($results.Values))
}

function ConvertTo-ADLockoutSnapshot {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$DirectoryUsers, [Parameter(Mandatory)][string[]]$MatchedScopeIds, [datetime]$ObservedUtc = [datetime]::UtcNow)
    $occurrences = @()
    foreach ($user in @($DirectoryUsers)) {
        $rawLockoutTime = [Int64]$user.LockoutTime
        if ($rawLockoutTime -le 0) { continue }
        $displayName = if ($user.PSObject.Properties['Name']) { $user.Name } else { $null }
        $occurrence = New-LockoutOccurrence -ObjectGuid ([guid]$user.ObjectGUID) -RawLockoutTime $rawLockoutTime -SamAccountName $user.SamAccountName -DistinguishedName $user.DistinguishedName -ObservedUtc $ObservedUtc -Name $displayName
        $occurrence.MatchedScopeIds = @($MatchedScopeIds | Select-Object -Unique)
        $occurrences += $occurrence
    }
    return $occurrences
}

function Get-PdcActiveLockoutSnapshot {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Pdc, [Parameter(Mandatory)]$ResolvedScopes, [datetime]$ObservedUtc = [datetime]::UtcNow)
    Import-ADLockoutActiveDirectoryModule
    $usersByOccurrenceId = @{}
    foreach ($scope in @($ResolvedScopes | Where-Object { $_.Resolved })) {
        try {
            $lockedAccounts = @(Invoke-ADLockoutDirectoryRead -Command Search-ADAccount -Parameters @{LockedOut=$true;UsersOnly=$true;SearchBase=$scope.DistinguishedName;SearchScope='Subtree';Server=$Pdc;ErrorAction='Stop'})
            # One batched read per 40 accounts instead of one round trip per account.
            $users = New-Object System.Collections.Generic.List[object]
            for ($offset = 0; $offset -lt $lockedAccounts.Count; $offset += 40) {
                $chunk = @($lockedAccounts | Select-Object -Skip $offset -First 40)
                $guidFilter = '(|' + (($chunk | ForEach-Object { '(objectGUID=' + ((([guid]$_.ObjectGUID).ToByteArray() | ForEach-Object { '\{0:x2}' -f $_ }) -join '') + ')' }) -join '') + ')'
                foreach ($found in @(Invoke-ADLockoutDirectoryRead -Command Get-ADUser -Parameters @{LDAPFilter=$guidFilter;SearchBase=$scope.DistinguishedName;SearchScope='Subtree';Server=$Pdc;Properties=@('ObjectGUID','SamAccountName','DistinguishedName','LockoutTime');ErrorAction='Stop'})) { $users.Add($found) }
            }
            foreach ($user in $users) {
                foreach ($item in (ConvertTo-ADLockoutSnapshot -DirectoryUsers @($user) -MatchedScopeIds @($scope.ScopeId) -ObservedUtc $ObservedUtc)) {
                    if ($usersByOccurrenceId.ContainsKey($item.OccurrenceId)) { $usersByOccurrenceId[$item.OccurrenceId].MatchedScopeIds = @($usersByOccurrenceId[$item.OccurrenceId].MatchedScopeIds + $item.MatchedScopeIds | Select-Object -Unique) }
                    else { $usersByOccurrenceId[$item.OccurrenceId] = $item }
                }
            }
        }
        catch { throw "PDC query failed for resolved scope '$($scope.ScopeId)': $($_.Exception.Message)" }
    }
    return @($usersByOccurrenceId.Values)
}

function Get-PdcAccountLockoutState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Pdc,
        [Parameter(Mandatory)][string]$ObjectGuid
    )

    $parsedGuid = [guid]::Empty
    if (-not [guid]::TryParse($ObjectGuid, [ref]$parsedGuid)) { throw "ObjectGuid is not a GUID: $ObjectGuid" }
    Import-ADLockoutActiveDirectoryModule
    try {
        $user = Invoke-ADLockoutDirectoryRead -Command Get-ADUser -Parameters @{Identity=$ObjectGuid;Server=$Pdc;Properties=@('LockedOut','DistinguishedName','ObjectGUID');ErrorAction='Stop'}
        return [pscustomobject]@{ QuerySucceeded=$true; Exists=$true; IsLockedOut=[bool]$user.LockedOut; DistinguishedName=$user.DistinguishedName; Error=$null }
    }
    catch {
        return [pscustomobject]@{ QuerySucceeded=$false; Exists=$false; IsLockedOut=$null; DistinguishedName=$null; Error=$_.Exception.Message }
    }
}

function Invoke-ADLockoutAccountUnlock {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ObjectGuid,
        [Parameter(Mandatory)][string]$Pdc,
        [Parameter(Mandatory)][pscredential]$Credential,
        # Writable domain controller that performs the unlock (for example the regional DC chosen in
        # the dashboard environment). Defaults to the PDC. The change replicates to the PDC.
        [string]$UnlockServer
    )

    $parsedGuid = [guid]::Empty
    if (-not [guid]::TryParse($ObjectGuid, [ref]$parsedGuid)) { throw "ObjectGuid is not a GUID: $ObjectGuid" }
    Import-ADLockoutActiveDirectoryModule
    $target = if ([string]::IsNullOrWhiteSpace($UnlockServer)) { $Pdc } else { $UnlockServer.Trim() }
    $targetLabel = if ($target -ieq $Pdc) { 'the PDC' } else { "domain controller $target" }
    try {
        $preCheckUser = Get-ADUser -Identity $ObjectGuid -Server $target -Credential $Credential -Properties DistinguishedName -ErrorAction Stop
    }
    catch {
        return [pscustomobject]@{ CredentialValid = $false; UnlockAttempted = $false; UnlockSucceeded = $false; VerifiedUnlocked = $false; DistinguishedName = $null; Server = $target; Error = "The provided credential could not read the target account through ${targetLabel}: $($_.Exception.Message)" }
    }
    try {
        Unlock-ADAccount -Identity $ObjectGuid -Server $target -Credential $Credential -ErrorAction Stop
    }
    catch {
        return [pscustomobject]@{ CredentialValid = $true; UnlockAttempted = $true; UnlockSucceeded = $false; VerifiedUnlocked = $false; DistinguishedName = $preCheckUser.DistinguishedName; Server = $target; Error = "Unlock-ADAccount failed: $($_.Exception.Message)" }
    }
    $verification = Get-PdcAccountLockoutState -Pdc $target -ObjectGuid $ObjectGuid
    $verifiedUnlocked = $verification.QuerySucceeded -and ($verification.IsLockedOut -eq $false)
    return [pscustomobject]@{
        CredentialValid = $true
        UnlockAttempted = $true
        UnlockSucceeded = $true
        VerifiedUnlocked = $verifiedUnlocked
        DistinguishedName = $preCheckUser.DistinguishedName
        Server = $target
        Error = if (-not $verifiedUnlocked) { "Unlock-ADAccount completed without error, but re-verification on $targetLabel did not confirm the account as unlocked." } else { $null }
    }
}

Export-ModuleMember -Function Enable-ADLockoutInteractiveDirectoryAuthentication, Import-ADLockoutActiveDirectoryModule, Get-ADLockoutPdc, Resolve-ADLockoutScope, Resolve-ADLockoutBrowseRoots, Get-ADLockoutOrganizationalUnitCandidates, Get-ADLockoutMonitoringScopeTree, Get-ADLockoutMonitoringScopeChildren, Find-ADLockoutMonitoringScope, ConvertTo-ADLockoutSnapshot, Get-PdcAccountLockoutState, Get-PdcActiveLockoutSnapshot, Invoke-ADLockoutAccountUnlock
