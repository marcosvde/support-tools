Set-StrictMode -Version Latest

function New-ADLockoutNotificationOutboxItems {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Occurrences,
        [Parameter(Mandatory)]$MonitoringRules,
        [Parameter(Mandatory)]$EnabledProviders,
        [Parameter(Mandatory)]$ExistingItems,
        [AllowNull()][AllowEmptyCollection()]$OccurrenceHistory = @(),
        [datetime]$CreatedUtc = [datetime]::UtcNow
    )

    $existingKeys = @{}
    foreach ($item in @($ExistingItems)) { if ($item.DeduplicationKey) { $existingKeys[$item.DeduplicationKey] = $true } }
    $newItems = @()
    foreach ($occurrence in @($Occurrences)) {
        $matches = @(Get-MonitoringRuleMatch -MonitoringRules $MonitoringRules -ResolvedScopeIds $occurrence.MatchedScopeIds)
        $occurrence.MatchedRuleIds = @($matches | ForEach-Object { $_.RuleId } | Select-Object -Unique)
        $recurrenceSummary = Get-LockoutRecurrenceSummary -Occurrences $OccurrenceHistory -ObjectGuid $occurrence.ObjectGuid -AsOfUtc $CreatedUtc
        $normalizedOccurrenceGuid = $occurrence.ObjectGuid.ToString().ToLowerInvariant()
        $occurrencesToday = 0
        foreach ($historyItem in @($OccurrenceHistory)) {
            if (-not ($historyItem.PSObject.Properties['ObjectGuid'] -and $historyItem.ObjectGuid.ToString().ToLowerInvariant() -eq $normalizedOccurrenceGuid)) { continue }
            if (-not ($historyItem.PSObject.Properties['LockoutUtc'] -and $historyItem.LockoutUtc)) { continue }
            try { if (([datetime]$historyItem.LockoutUtc).ToUniversalTime().Date -eq $CreatedUtc.ToUniversalTime().Date) { $occurrencesToday++ } } catch {}
        }
        foreach ($provider in @($EnabledProviders | Where-Object { $_.Enabled })) {
            foreach ($match in $matches) {
                foreach ($recipient in @($match.Recipients)) {
                    $destination = ConvertTo-NormalizedEmailDestination -Destination $recipient.ToString()
                    $key = Get-NotificationDeduplicationKey -OccurrenceId $occurrence.OccurrenceId -Provider $provider.ProviderId -Destination $destination
                    if ($existingKeys.ContainsKey($key)) { continue }
                    $accountDisplayName = if ($occurrence.PSObject.Properties['Name'] -and $occurrence.Name) { $occurrence.Name } else { $occurrence.SamAccountName }
                    $newItems += [pscustomobject]@{
                        NotificationId = [guid]::NewGuid().ToString().ToLowerInvariant()
                        SchemaVersion = 1
                        OccurrenceId = $occurrence.OccurrenceId
                        Provider = $provider.ProviderId
                        ProviderType = $provider.Type
                        NormalizedDestination = $destination
                        DeduplicationKey = $key
                        State = 'Pending'
                        AttemptCount = 0
                        NextAttemptUtc = $CreatedUtc.ToUniversalTime().ToString('o')
                        CreatedUtc = $CreatedUtc.ToUniversalTime().ToString('o')
                        LastAttemptUtc = $null
                        LastError = $null
                        MatchedRuleIds = @($occurrence.MatchedRuleIds)
                        AccountSamAccountName = $occurrence.SamAccountName
                        AccountDisplayName = $accountDisplayName
                        AccountDistinguishedName = $occurrence.DistinguishedName
                        AccountLockoutUtc = $occurrence.LockoutUtc
                        AccountTier = $occurrence.Tier
                        AccountTotalOccurrences = $recurrenceSummary.TotalOccurrences
                        AccountOccurrencesToday = $occurrencesToday
                    }
                    $existingKeys[$key] = $true
                }
            }
        }
    }
    return $newItems
}

function Get-ADLockoutNotificationEmailContent {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Item)
    $displayName = if ($Item.PSObject.Properties['AccountDisplayName'] -and $Item.AccountDisplayName) { $Item.AccountDisplayName } else { $Item.AccountSamAccountName }
    $lockoutLine = if ($Item.PSObject.Properties['AccountLockoutUtc'] -and $Item.AccountLockoutUtc) { $Item.AccountLockoutUtc } else { 'unknown' }
    $tierLine = if ($Item.PSObject.Properties['AccountTier'] -and $Item.AccountTier) { $Item.AccountTier } else { 'Unknown' }
    $dnLine = if ($Item.PSObject.Properties['AccountDistinguishedName'] -and $Item.AccountDistinguishedName) { $Item.AccountDistinguishedName } else { 'unknown' }
    $totalOccurrences = if ($Item.PSObject.Properties['AccountTotalOccurrences'] -and $null -ne $Item.AccountTotalOccurrences) { [int]$Item.AccountTotalOccurrences } else { 1 }
    $occurrencesToday = if ($Item.PSObject.Properties['AccountOccurrencesToday'] -and $null -ne $Item.AccountOccurrencesToday) { [int]$Item.AccountOccurrencesToday } else { 1 }
    $recurringLine = if ($totalOccurrences -gt 1) { "Yes ($totalOccurrences total)" } else { 'No' }
    $subjectSuffix = if ($totalOccurrences -gt 1) { ' (recurring)' } else { '' }
    $subject = "AD Lockout Monitor: $displayName ($($Item.AccountSamAccountName)) locked out$subjectSuffix"
    $body = "An Active Directory account monitored by AD Lockout Monitor was locked out.`r`n`r`nAccount: $displayName ($($Item.AccountSamAccountName))`r`nTier: $tierLine`r`nLocked at (UTC): $lockoutLine`r`nRecurring: $recurringLine`r`nOccurrences today: $occurrencesToday`r`nDistinguished Name: $dnLine`r`n`r`nThis is an automated notification. It does not identify the source workstation or cause of the lockout. Use the approved administrative workflow to unlock the account if needed."
    return [pscustomobject]@{ Subject = $subject; Body = $body }
}

function Send-ADLockoutMonitorEmail {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SmtpServer,
        [int]$SmtpPort = 25,
        [Parameter(Mandatory)][string]$FromAddress,
        [Parameter(Mandatory)][string]$ToAddress,
        [Parameter(Mandatory)][string]$Subject,
        [Parameter(Mandatory)][string]$Body,
        [bool]$UseTls = $false,
        [int]$TimeoutMilliseconds = 15000
    )
    $client = New-Object System.Net.Mail.SmtpClient($SmtpServer, $SmtpPort)
    $client.EnableSsl = $UseTls
    $client.Timeout = $TimeoutMilliseconds
    $message = New-Object System.Net.Mail.MailMessage($FromAddress, $ToAddress, $Subject, $Body)
    try { $client.Send($message) }
    finally { $message.Dispose(); $client.Dispose() }
}

function Invoke-ADLockoutNotificationDelivery {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Items,
        [Parameter(Mandatory)]$EnabledProviders,
        [datetime]$NowUtc = [datetime]::UtcNow
    )

    $providerById = @{}
    foreach ($provider in @($EnabledProviders | Where-Object { $_.Enabled })) { $providerById[$provider.ProviderId] = $provider }
    foreach ($item in @($Items | Where-Object { $_.State -in @('Pending', 'Retrying') })) {
        if ($item.State -eq 'Retrying' -and [datetime]$item.NextAttemptUtc -gt $NowUtc.ToUniversalTime()) { continue }
        $item.LastAttemptUtc = $NowUtc.ToUniversalTime().ToString('o')
        $item.AttemptCount = [int]$item.AttemptCount + 1
        try {
            if (-not $providerById.ContainsKey($item.Provider)) { throw "Notification provider '$($item.Provider)' is not enabled." }
            $provider = $providerById[$item.Provider]
            switch ($provider.Type) {
                'DryRun' {
                    $item.State = 'Sent'
                    $item.LastError = $null
                    if ($null -eq $item.PSObject.Properties['SentUtc']) { $item | Add-Member -NotePropertyName SentUtc -NotePropertyValue $null }
                    $item.SentUtc = $NowUtc.ToUniversalTime().ToString('o')
                }
                'Email' {
                    if ([string]::IsNullOrWhiteSpace($provider.SmtpServer)) { throw "Email provider '$($provider.ProviderId)' is missing SmtpServer." }
                    if ([string]::IsNullOrWhiteSpace($provider.FromAddress)) { throw "Email provider '$($provider.ProviderId)' is missing FromAddress." }
                    $port = if ($provider.PSObject.Properties['SmtpPort'] -and $provider.SmtpPort) { [int]$provider.SmtpPort } else { 25 }
                    $useTls = if ($provider.PSObject.Properties['UseTls']) { [bool]$provider.UseTls } else { $false }
                    $content = Get-ADLockoutNotificationEmailContent -Item $item
                    Send-ADLockoutMonitorEmail -SmtpServer $provider.SmtpServer -SmtpPort $port -FromAddress $provider.FromAddress -ToAddress $item.NormalizedDestination -Subject $content.Subject -Body $content.Body -UseTls $useTls
                    $item.State = 'Sent'
                    $item.LastError = $null
                    if ($null -eq $item.PSObject.Properties['SentUtc']) { $item | Add-Member -NotePropertyName SentUtc -NotePropertyValue $null }
                    $item.SentUtc = $NowUtc.ToUniversalTime().ToString('o')
                }
                default { throw "Provider type '$($provider.Type)' is not available for delivery." }
            }
        }
        catch {
            $item.LastError = $_.Exception.Message
            if ([int]$item.AttemptCount -ge 5) { $item.State = 'Failed'; $item.NextAttemptUtc = $null }
            else {
                $delaySeconds = [math]::Min(3600, [math]::Pow(2, [int]$item.AttemptCount) * 30)
                $item.State = 'Retrying'
                $item.NextAttemptUtc = $NowUtc.ToUniversalTime().AddSeconds($delaySeconds).ToString('o')
            }
        }
    }
    return $Items
}

Export-ModuleMember -Function New-ADLockoutNotificationOutboxItems, Invoke-ADLockoutNotificationDelivery, Get-ADLockoutNotificationEmailContent, Send-ADLockoutMonitorEmail
