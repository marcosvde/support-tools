[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $projectRoot 'Modules\ADLockoutMonitor.Core.psm1') -Force
Import-Module (Join-Path $projectRoot 'Modules\ADLockoutMonitor.Notifications.psm1') -Force

$script:Passed = 0
$script:Failed = 0
function Assert-True {
    param([bool]$Condition, [string]$Message)
    if ($Condition) { $script:Passed++; return }
    $script:Failed++
    throw "Assertion failed: $Message"
}
function Assert-Equal {
    param($Actual, $Expected, [string]$Message)
    if ($Actual -ceq $Expected) { $script:Passed++; return }
    $script:Failed++
    throw "Assertion failed: $Message Expected '$Expected'; actual '$Actual'."
}

function Start-FakeSmtpServer {
    param([Parameter(Mandatory)][int]$Port)
    $serverScript = {
        param($Port)
        $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $Port)
        $listener.Start()
        try {
            $client = $listener.AcceptTcpClient()
            $client.ReceiveTimeout = 10000
            $stream = $client.GetStream()
            $reader = New-Object System.IO.StreamReader($stream)
            $writer = New-Object System.IO.StreamWriter($stream)
            $writer.NewLine = "`r`n"
            $writer.AutoFlush = $true
            $transcript = New-Object System.Collections.Generic.List[string]
            $writer.WriteLine('220 fake-smtp ready')
            $inData = $false
            while ($true) {
                $line = $reader.ReadLine()
                if ($null -eq $line) { break }
                $transcript.Add($line)
                if ($inData) {
                    if ($line -eq '.') { $inData = $false; $writer.WriteLine('250 OK: queued') }
                    continue
                }
                if ($line -match '^(EHLO|HELO)') { $writer.WriteLine('250 fake-smtp hello') }
                elseif ($line -match '^MAIL FROM') { $writer.WriteLine('250 OK') }
                elseif ($line -match '^RCPT TO') { $writer.WriteLine('250 OK') }
                elseif ($line -match '^DATA') { $writer.WriteLine('354 Start mail input'); $inData = $true }
                elseif ($line -match '^QUIT') { $writer.WriteLine('221 Bye'); break }
                else { $writer.WriteLine('250 OK') }
            }
            $client.Close()
            return ($transcript -join "`n")
        }
        finally { $listener.Stop() }
    }
    return Start-Job -ScriptBlock $serverScript -ArgumentList $Port
}

try {
    $fakeSmtpPort = 28125
    $job = Start-FakeSmtpServer -Port $fakeSmtpPort
    Start-Sleep -Milliseconds 500

    Send-ADLockoutMonitorEmail -SmtpServer '127.0.0.1' -SmtpPort $fakeSmtpPort -FromAddress 'ad-lockout-monitor@essilorluxottica.ca' -ToAddress 'tech.one@example.com' -Subject 'AD Lockout Monitor: John Doe (jdoe) locked out' -Body 'Account: John Doe (jdoe)' -UseTls $false

    $transcript = Wait-Job $job -Timeout 10 | Receive-Job
    Remove-Job $job -Force -ErrorAction SilentlyContinue
    Assert-True ($transcript -match 'MAIL FROM:<ad-lockout-monitor@essilorluxottica\.ca>') 'Real SMTP send transmits the configured FromAddress in MAIL FROM'
    Assert-True ($transcript -match 'RCPT TO:<tech\.one@example\.com>') 'Real SMTP send transmits the recipient in RCPT TO'
    Assert-True ($transcript -match 'Subject: AD Lockout Monitor: John Doe \(jdoe\) locked out') 'Real SMTP send transmits the composed Subject header'
    Assert-True ($transcript -match 'Account: John Doe \(jdoe\)') 'Real SMTP send transmits the composed body'

    $fakeSmtpPort2 = 28126
    $job2 = Start-FakeSmtpServer -Port $fakeSmtpPort2
    Start-Sleep -Milliseconds 500
    $emailProvider = [pscustomobject]@{ ProviderId = 'email'; Type = 'Email'; Enabled = $true; SmtpServer = '127.0.0.1'; SmtpPort = $fakeSmtpPort2; UseTls = $false; FromAddress = 'ad-lockout-monitor@essilorluxottica.ca' }
    $pendingItem = [pscustomobject]@{
        NotificationId = [guid]::NewGuid().ToString()
        Provider = 'email'
        NormalizedDestination = 'tech.two@example.com'
        State = 'Pending'
        AttemptCount = 0
        NextAttemptUtc = [datetime]::UtcNow.ToString('o')
        LastAttemptUtc = $null
        LastError = $null
        AccountSamAccountName = 'asmith'
        AccountDisplayName = 'Anne Smith'
        AccountDistinguishedName = 'CN=Smith,OU=T3,OU=EL,DC=elcorp,DC=group'
        AccountLockoutUtc = '2026-08-19T09:00:00Z'
        AccountTier = 'T3'
    }
    $delivered = @(Invoke-ADLockoutNotificationDelivery -Items @($pendingItem) -EnabledProviders @($emailProvider))
    $transcript2 = Wait-Job $job2 -Timeout 10 | Receive-Job
    Remove-Job $job2 -Force -ErrorAction SilentlyContinue
    Assert-Equal $delivered[0].State 'Sent' 'A real Email provider delivery transitions a Pending item to Sent through an actual SMTP conversation'
    Assert-True ($null -ne $delivered[0].SentUtc) 'A delivered Email item records SentUtc'
    Assert-True ($transcript2 -match 'RCPT TO:<tech\.two@example\.com>') 'Delivery through Invoke-ADLockoutNotificationDelivery reaches the fake server with the right recipient'
    Assert-True ($transcript2 -match 'Anne Smith') 'Delivery through Invoke-ADLockoutNotificationDelivery composes the account display name into the message'

    $unreachableProvider = [pscustomobject]@{ ProviderId = 'email'; Type = 'Email'; Enabled = $true; SmtpServer = '127.0.0.1'; SmtpPort = 1; UseTls = $false; FromAddress = 'ad-lockout-monitor@essilorluxottica.ca' }
    $unreachableItem = [pscustomobject]@{
        NotificationId = [guid]::NewGuid().ToString()
        Provider = 'email'
        NormalizedDestination = 'tech.three@example.com'
        State = 'Pending'
        AttemptCount = 0
        NextAttemptUtc = [datetime]::UtcNow.ToString('o')
        LastAttemptUtc = $null
        LastError = $null
        AccountSamAccountName = 'bwong'
        AccountDisplayName = $null
        AccountDistinguishedName = 'CN=Wong,OU=T2,OU=EL,DC=elcorp,DC=group'
        AccountLockoutUtc = '2026-08-19T09:00:00Z'
        AccountTier = 'T2'
    }
    $failedDelivery = @(Invoke-ADLockoutNotificationDelivery -Items @($unreachableItem) -EnabledProviders @($unreachableProvider))
    Assert-Equal $failedDelivery[0].State 'Retrying' 'A real SMTP connection failure enters durable retry state rather than throwing out of the cycle'
    Assert-True (-not [string]::IsNullOrWhiteSpace($failedDelivery[0].LastError)) 'A real SMTP connection failure records LastError for operator visibility'

    Write-Host 'Production Email delivery interaction test: PASS'
}
catch {
    Write-Error $_
}
finally {
    Get-Job | Where-Object { $_.State -eq 'Running' } | Stop-Job -ErrorAction SilentlyContinue
    Get-Job | Remove-Job -Force -ErrorAction SilentlyContinue
    Write-Host ('Passed: {0}; Failed: {1}' -f $script:Passed, $script:Failed)
}

if ($script:Failed -gt 0) { exit 1 }
