Set-StrictMode -Version Latest

function Split-UnescapedDistinguishedName {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$DistinguishedName)

    $parts = New-Object System.Collections.Generic.List[string]
    $builder = New-Object System.Text.StringBuilder
    $escaped = $false
    foreach ($character in $DistinguishedName.ToCharArray()) {
        if ($escaped) {
            [void]$builder.Append($character)
            $escaped = $false
        }
        elseif ($character -eq '\') {
            [void]$builder.Append($character)
            $escaped = $true
        }
        elseif ($character -eq ',') {
            $parts.Add($builder.ToString())
            [void]$builder.Clear()
        }
        else {
            [void]$builder.Append($character)
        }
    }
    $parts.Add($builder.ToString())
    return $parts.ToArray()
}

function ConvertFrom-EscapedDistinguishedNameValue {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Value)

    return [regex]::Replace($Value, '\\([0-9A-Fa-f]{2}|.)', {
        param($match)
        $token = $match.Groups[1].Value
        if ($token -match '^[0-9A-Fa-f]{2}$') {
            return [char][convert]::ToInt32($token, 16)
        }
        return $token
    })
}

function Get-ADLockoutTier {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$DistinguishedName)

    $foundT2 = $false
    $foundT3 = $false
    foreach ($rdn in (Split-UnescapedDistinguishedName -DistinguishedName $DistinguishedName)) {
        if ($rdn -notmatch '^(?i:OU)=(.*)$') { continue }
        $value = ConvertFrom-EscapedDistinguishedNameValue -Value $matches[1]
        if ($value -ceq 'T2') { $foundT2 = $true }
        if ($value -ceq 'T3') { $foundT3 = $true }
    }

    if ($foundT2 -and -not $foundT3) { return 'T2' }
    if ($foundT3 -and -not $foundT2) { return 'T3' }
    return 'Unknown'
}

function New-LockoutOccurrence {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][guid]$ObjectGuid,
        [Parameter(Mandatory)][Int64]$RawLockoutTime,
        [Parameter(Mandatory)][string]$SamAccountName,
        [Parameter(Mandatory)][string]$DistinguishedName,
        [datetime]$ObservedUtc = [datetime]::UtcNow,
        [AllowNull()][string]$Name = $null
    )

    if ($RawLockoutTime -le 0) { throw 'RawLockoutTime must be a positive AD file time.' }
    try { $lockoutUtc = [datetime]::FromFileTimeUtc($RawLockoutTime) }
    catch { throw "RawLockoutTime is not a valid AD file time: $RawLockoutTime" }

    [pscustomobject]@{
        OccurrenceId = ('{0}|{1}' -f $ObjectGuid.ToString().ToLowerInvariant(), $RawLockoutTime.ToString([cultureinfo]::InvariantCulture))
        ObjectGuid = $ObjectGuid.ToString().ToLowerInvariant()
        RawLockoutTime = $RawLockoutTime.ToString([cultureinfo]::InvariantCulture)
        LockoutUtc = $lockoutUtc.ToString('o', [cultureinfo]::InvariantCulture)
        ObservedUtc = $ObservedUtc.ToUniversalTime().ToString('o', [cultureinfo]::InvariantCulture)
        SamAccountName = $SamAccountName
        Name = $Name
        DistinguishedName = $DistinguishedName
        Tier = Get-ADLockoutTier -DistinguishedName $DistinguishedName
        MatchedRuleIds = @()
        MatchedScopeIds = @()
    }
}

function ConvertTo-NormalizedEmailDestination {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Destination)

    $normalized = $Destination.Trim().ToLowerInvariant()
    if ([string]::IsNullOrWhiteSpace($normalized)) { throw 'Notification destination cannot be empty.' }
    if ($normalized -notmatch '^[^\s@]+@[^\s@]+\.[^\s@]+$') { throw "Notification destination is not a valid email address: $Destination" }
    return $normalized
}

function Get-NotificationDeduplicationKey {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$OccurrenceId,
        [Parameter(Mandatory)][string]$Provider,
        [Parameter(Mandatory)][string]$Destination
    )

    return ('{0}|{1}|{2}' -f $OccurrenceId, $Provider.Trim().ToLowerInvariant(), (ConvertTo-NormalizedEmailDestination -Destination $Destination))
}

function Get-MonitoringRuleMatch {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$MonitoringRules,
        [Parameter(Mandatory)][string[]]$ResolvedScopeIds
    )

    $scopeSet = @{}
    foreach ($scopeId in $ResolvedScopeIds) { $scopeSet[$scopeId.ToLowerInvariant()] = $true }
    $matches = @()
    foreach ($rule in @($MonitoringRules)) {
        if (-not $rule.Enabled) { continue }
        $matchedScopeIds = @($rule.ScopeIds | Where-Object { $scopeSet.ContainsKey($_.ToString().ToLowerInvariant()) })
        if ($matchedScopeIds.Count -gt 0) {
            $matches += [pscustomobject]@{ RuleId = $rule.RuleId; ScopeIds = $matchedScopeIds; Recipients = @($rule.Recipients) }
        }
    }
    return $matches
}

function Get-LockoutRecurrenceSummary {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Occurrences,
        [Parameter(Mandatory)][string]$ObjectGuid,
        [datetime]$AsOfUtc = [datetime]::UtcNow
    )

    $userOccurrences = @($Occurrences | Where-Object { $_.ObjectGuid -eq $ObjectGuid.ToLowerInvariant() } | Sort-Object LockoutUtc -Descending)
    $latest = if ($userOccurrences.Count -gt 0) { $userOccurrences[0].LockoutUtc } else { $null }
    return [pscustomobject]@{
        ObjectGuid = $ObjectGuid.ToLowerInvariant()
        TotalOccurrences = $userOccurrences.Count
        OccurrencesLast30Days = @($userOccurrences | Where-Object { [datetime]$_.LockoutUtc -ge $AsOfUtc.ToUniversalTime().AddDays(-30) }).Count
        LatestLockoutUtc = $latest
    }
}

function Get-LockoutStateReconciliationDecision {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][bool]$PresentInCurrentScopeSnapshot,
        [Parameter(Mandatory)]$KnownAccountState
    )

    if ($PresentInCurrentScopeSnapshot) { return 'RetainActive' }
    if (-not $KnownAccountState.QuerySucceeded) { return 'RetainUnconfirmed' }
    if ($KnownAccountState.IsLockedOut) { return 'RetainActiveOutsideCurrentScope' }
    return 'Resolve'
}

function Test-ADLockoutDistinguishedNameSubtree {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RootDistinguishedName,
        [Parameter(Mandatory)][string]$CandidateDistinguishedName
    )

    $root = $RootDistinguishedName.Trim()
    $candidate = $CandidateDistinguishedName.Trim()
    if ([string]::IsNullOrWhiteSpace($root) -or [string]::IsNullOrWhiteSpace($candidate)) { return $false }
    if ($candidate.Equals($root, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    return $candidate.EndsWith(',' + $root, [System.StringComparison]::OrdinalIgnoreCase)
}

function Get-ADLockoutScopeDisplayPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$DistinguishedName)

    $ouNames = @()
    foreach ($rdn in (Split-UnescapedDistinguishedName -DistinguishedName $DistinguishedName)) {
        if ($rdn -notmatch '^(?i:OU)=(.*)$') { continue }
        $ouNames += ConvertFrom-EscapedDistinguishedNameValue -Value $matches[1]
    }
    [array]::Reverse($ouNames)
    return ($ouNames -join ' / ')
}

function Get-ADLockoutParentDistinguishedName {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$DistinguishedName)

    $rdns = @(Split-UnescapedDistinguishedName -DistinguishedName $DistinguishedName)
    if ($rdns.Count -le 1) { return $null }
    return ($rdns[1..($rdns.Count - 1)] -join ',')
}

function Get-CanonicalMonitoringScopes {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Scopes)

    $byGuid = @{}
    foreach ($scope in @($Scopes)) {
        if ($null -eq $scope -or [string]::IsNullOrWhiteSpace($scope.ScopeId) -or [string]::IsNullOrWhiteSpace($scope.DistinguishedName)) { throw 'Each monitoring scope requires ScopeId and DistinguishedName.' }
        $key = $scope.ScopeId.ToString().ToLowerInvariant()
        if (-not $byGuid.ContainsKey($key)) { $byGuid[$key] = $scope }
    }

    $canonical = New-Object System.Collections.Generic.List[object]
    foreach ($scope in @($byGuid.Values | Sort-Object { $_.DistinguishedName.Length }, { $_.DistinguishedName })) {
        $covered = $false
        foreach ($parentScope in $canonical) {
            if (Test-ADLockoutDistinguishedNameSubtree -RootDistinguishedName $parentScope.DistinguishedName -CandidateDistinguishedName $scope.DistinguishedName) { $covered = $true; break }
        }
        if (-not $covered) { $canonical.Add($scope) }
    }
    return $canonical.ToArray()
}

function Get-UniqueADLockoutScopeNodes {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()]$Scopes)

    $byGuid = @{}
    foreach ($scope in @($Scopes)) {
        if ($null -eq $scope -or [string]::IsNullOrWhiteSpace($scope.ScopeId)) { throw 'Each scope node requires ScopeId.' }
        $key = $scope.ScopeId.ToString().ToLowerInvariant()
        if (-not $byGuid.ContainsKey($key)) { $byGuid[$key] = $scope }
    }
    return @($byGuid.Values | Sort-Object Tier, DisplayPath, DistinguishedName)
}

function Copy-ADLockoutMonitoringScopes {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()]$Scopes)

    $copies = @()
    foreach ($scope in @($Scopes)) {
        if ($null -eq $scope) { continue }
        $properties = [ordered]@{}
        foreach ($property in $scope.PSObject.Properties) { $properties[$property.Name] = $property.Value }
        $copies += [pscustomobject]$properties
    }
    return $copies
}

function Add-ADLockoutMonitoringScopeCoverage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowNull()][AllowEmptyCollection()]$ExistingScopes,
        [Parameter(Mandatory)]$Scope
    )

    $combined = New-Object System.Collections.Generic.List[object]
    if ($null -ne $ExistingScopes) { foreach ($existingScope in @($ExistingScopes)) { $combined.Add($existingScope) } }
    $combined.Add($Scope)
    return @(Get-CanonicalMonitoringScopes -Scopes $combined.ToArray())
}

function Remove-ADLockoutMonitoringScopeCoverage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowNull()][AllowEmptyCollection()]$ExistingScopes,
        [Parameter(Mandatory)][string]$ScopeId
    )

    $existing = if ($null -eq $ExistingScopes) { @() } else { @($ExistingScopes) }
    $remaining = @($existing | Where-Object { -not $_.ScopeId.ToString().Equals($ScopeId, [System.StringComparison]::OrdinalIgnoreCase) })
    if ($remaining.Count -eq 0) { return @() }
    return @(Get-CanonicalMonitoringScopes -Scopes $remaining)
}

function Get-ADLockoutScopesWithinBrowseRoots {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$ScopeCandidates,
        [AllowEmptyCollection()]$BrowseRoots
    )

    $roots = @($BrowseRoots)
    if ($roots.Count -eq 0) { return @(Get-UniqueADLockoutScopeNodes -Scopes $ScopeCandidates) }
    $included = @()
    foreach ($candidate in @($ScopeCandidates)) {
        if ($null -eq $candidate -or [string]::IsNullOrWhiteSpace($candidate.DistinguishedName)) { throw 'Each scope candidate requires DistinguishedName.' }
        foreach ($root in $roots) {
            if ($null -eq $root -or [string]::IsNullOrWhiteSpace($root.DistinguishedName)) { throw 'Each browse root requires DistinguishedName.' }
            if (Test-ADLockoutDistinguishedNameSubtree -RootDistinguishedName $root.DistinguishedName -CandidateDistinguishedName $candidate.DistinguishedName) { $included += $candidate; break }
        }
    }
    return @(Get-UniqueADLockoutScopeNodes -Scopes $included)
}

function Find-ADLockoutScopeCandidates {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Candidates,
        [AllowEmptyString()][string]$SearchText
    )

    $query = $SearchText.Trim()
    if ([string]::IsNullOrWhiteSpace($query)) { return @($Candidates) }
    return @($Candidates | Where-Object { $_.Name -like ('*' + $query + '*') -or $_.DistinguishedName -like ('*' + $query + '*') })
}

function Test-ADLockoutMonitorConfiguration {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Configuration)

    $errors = New-Object System.Collections.Generic.List[string]
    if ($null -eq $Configuration.PSObject.Properties['SchemaVersion'] -or $Configuration.SchemaVersion -ne 1) { $errors.Add('Unsupported or missing configuration schema version.') }
    if ($null -eq $Configuration.PSObject.Properties['PollingIntervalSeconds'] -or $null -eq $Configuration.PollingIntervalSeconds -or $Configuration.PollingIntervalSeconds -lt 30 -or $Configuration.PollingIntervalSeconds -gt 3600) { $errors.Add('PollingIntervalSeconds must be between 30 and 3600.') }
    if ($null -eq $Configuration.PSObject.Properties['MonitoringRules'] -or $null -eq $Configuration.MonitoringRules) { $errors.Add('MonitoringRules is required.'); return [pscustomobject]@{ IsValid = $false; Errors = $errors.ToArray() } }
    if ($null -eq $Configuration.PSObject.Properties['NotificationProviders'] -or $null -eq $Configuration.NotificationProviders) { $errors.Add('NotificationProviders is required.') }
    if ($null -ne $Configuration.PSObject.Properties['PreferredDirectoryServer'] -and -not [string]::IsNullOrWhiteSpace([string]$Configuration.PreferredDirectoryServer) -and ([string]$Configuration.PreferredDirectoryServer).Trim() -notmatch '^(?=.{1,253}$)[A-Za-z0-9]([A-Za-z0-9-]{0,62})(\.[A-Za-z0-9]([A-Za-z0-9-]{0,62}))*$') { $errors.Add('PreferredDirectoryServer must be a domain controller host name when present.') }
    if ($null -ne $Configuration.PSObject.Properties['UnlockEnabled'] -and $null -ne $Configuration.UnlockEnabled -and $Configuration.UnlockEnabled -isnot [bool]) { $errors.Add('UnlockEnabled must be Boolean when present.') }
    if ($null -ne $Configuration.PSObject.Properties['BrowseRootIds']) {
        if ($null -eq $Configuration.BrowseRootIds -or @($Configuration.BrowseRootIds).Count -lt 1) { $errors.Add('BrowseRootIds must contain at least one approved OU objectGUID when configured.') }
        else { foreach ($browseRootId in @($Configuration.BrowseRootIds)) {
            $parsedBrowseRootGuid = [guid]::Empty
            if ($null -eq $browseRootId -or -not [guid]::TryParse($browseRootId.ToString(), [ref]$parsedBrowseRootGuid)) { $errors.Add('Each configured browse root must be an OU objectGUID.') }
        } }
    }
    $ruleIds = @{}
    foreach ($rule in @($Configuration.MonitoringRules)) {
        if ($null -eq $rule) { $errors.Add('MonitoringRules cannot contain a null rule.'); continue }
        if ($null -eq $rule.PSObject.Properties['RuleId'] -or [string]::IsNullOrWhiteSpace($rule.RuleId)) { $errors.Add('Monitoring rule is missing RuleId.'); continue }
        if ($ruleIds.ContainsKey($rule.RuleId)) { $errors.Add("Duplicate RuleId: $($rule.RuleId)") }
        $ruleIds[$rule.RuleId] = $true
        if ($null -eq $rule.PSObject.Properties['ScopeIds'] -or @($rule.ScopeIds).Count -lt 1) { $errors.Add("Rule $($rule.RuleId) must include at least one scope.") }
        elseif ($null -ne $rule.ScopeIds) { foreach ($scopeId in @($rule.ScopeIds)) { $parsedScopeGuid = [guid]::Empty; if ($null -eq $scopeId -or -not [guid]::TryParse($scopeId.ToString(), [ref]$parsedScopeGuid)) { $errors.Add("Rule $($rule.RuleId) has an invalid scope GUID.") } } }
        if ($null -ne $rule.PSObject.Properties['Recipients'] -and $null -ne $rule.Recipients) { foreach ($recipient in @($rule.Recipients)) { try { [void](ConvertTo-NormalizedEmailDestination -Destination $recipient.ToString()) } catch { $errors.Add($_.Exception.Message) } } }
        if ($null -ne $rule.PSObject.Properties['ReadServer'] -and -not [string]::IsNullOrWhiteSpace([string]$rule.ReadServer) -and ([string]$rule.ReadServer).Trim() -notmatch '^(?=.{1,253}$)[A-Za-z0-9]([A-Za-z0-9-]{0,62})(\.[A-Za-z0-9]([A-Za-z0-9-]{0,62}))*$') { $errors.Add("Rule $($rule.RuleId) ReadServer must be a domain controller host name when present.") }
        if ($null -eq $rule.PSObject.Properties['Enabled'] -or $rule.Enabled -isnot [bool]) { $errors.Add("Rule $($rule.RuleId) must explicitly declare Enabled as Boolean.") }
    }
    if ($null -ne $Configuration.PSObject.Properties['NotificationProviders'] -and $null -ne $Configuration.NotificationProviders) {
        foreach ($provider in @($Configuration.NotificationProviders)) {
            if ($null -eq $provider -or $null -eq $provider.PSObject.Properties['ProviderId'] -or [string]::IsNullOrWhiteSpace($provider.ProviderId) -or $null -eq $provider.PSObject.Properties['Type'] -or [string]::IsNullOrWhiteSpace($provider.Type) -or $null -eq $provider.PSObject.Properties['Enabled'] -or $provider.Enabled -isnot [bool]) { $errors.Add('Each notification provider requires ProviderId, Type, and Boolean Enabled.'); continue }
            if ($provider.Type -eq 'Email') {
                if ($provider.Enabled) {
                    if ($null -eq $provider.PSObject.Properties['SmtpServer'] -or [string]::IsNullOrWhiteSpace($provider.SmtpServer)) { $errors.Add("Email provider $($provider.ProviderId) requires SmtpServer.") }
                    if ($null -eq $provider.PSObject.Properties['FromAddress'] -or [string]::IsNullOrWhiteSpace($provider.FromAddress)) { $errors.Add("Email provider $($provider.ProviderId) requires FromAddress.") }
                }
                if ($null -ne $provider.PSObject.Properties['FromAddress'] -and -not [string]::IsNullOrWhiteSpace($provider.FromAddress)) { try { [void](ConvertTo-NormalizedEmailDestination -Destination $provider.FromAddress.ToString()) } catch { $errors.Add("Email provider $($provider.ProviderId) FromAddress: $($_.Exception.Message)") } }
                if ($null -ne $provider.PSObject.Properties['SmtpPort'] -and $null -ne $provider.SmtpPort) {
                    $parsedPort = 0
                    if (-not [int]::TryParse($provider.SmtpPort.ToString(), [ref]$parsedPort) -or $parsedPort -lt 1 -or $parsedPort -gt 65535) { $errors.Add("Email provider $($provider.ProviderId) SmtpPort must be between 1 and 65535.") }
                }
                if ($null -ne $provider.PSObject.Properties['UseTls'] -and $provider.UseTls -isnot [bool]) { $errors.Add("Email provider $($provider.ProviderId) UseTls must be Boolean when present.") }
            }
        }
    }
    return [pscustomobject]@{ IsValid = ($errors.Count -eq 0); Errors = $errors.ToArray() }
}

Export-ModuleMember -Function Get-ADLockoutTier, New-LockoutOccurrence, ConvertTo-NormalizedEmailDestination, Get-NotificationDeduplicationKey, Get-MonitoringRuleMatch, Get-LockoutRecurrenceSummary, Get-LockoutStateReconciliationDecision, Test-ADLockoutDistinguishedNameSubtree, Get-ADLockoutScopeDisplayPath, Get-ADLockoutParentDistinguishedName, Get-CanonicalMonitoringScopes, Get-UniqueADLockoutScopeNodes, Copy-ADLockoutMonitoringScopes, Add-ADLockoutMonitoringScopeCoverage, Remove-ADLockoutMonitoringScopeCoverage, Get-ADLockoutScopesWithinBrowseRoots, Find-ADLockoutScopeCandidates, Test-ADLockoutMonitorConfiguration
