Set-StrictMode -Version 2.0

function Test-PrinterQueueAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    return ([Security.Principal.WindowsPrincipal]::new($identity)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-PrinterQueueScript {
    return {
        param([string]$Action, [object]$Row, [object[]]$SelectedJobs)
        $ErrorActionPreference = 'Stop'
        Import-Module PrintManagement -ErrorAction Stop
        function Assert-QueuePrinter {
            $matches = @(Get-Printer -Name ([WildcardPattern]::Escape([string]$Row.PrinterName)) -ErrorAction Stop | Where-Object { $_.Name -eq $Row.PrinterName })
            if ($matches.Count -ne 1 -or $matches[0].PortName -ne $Row.PortName -or $matches[0].DriverName -ne $Row.DriverName) {
                throw 'The captured printer, driver or port changed. Reload inventory before retrying.'
            }
            if (-not [string]::IsNullOrWhiteSpace([string]$Row.PortIPAddress)) {
                $ports = @(Get-PrinterPort -Name ([WildcardPattern]::Escape([string]$Row.PortName)) -ErrorAction Stop | Where-Object { $_.Name -eq $Row.PortName })
                if ($ports.Count -ne 1 -or $ports[0].PrinterHostAddress -ne $Row.PortIPAddress) { throw 'The captured printer IP changed. Reload inventory before retrying.' }
            }
        }
        function Get-QueueJobFingerprint {
            param($Job)
            # Hash stable identity fields on the endpoint; document/user names never leave it.
            $parts = foreach ($name in @('ID', 'SubmittedTime', 'Size', 'TotalPages', 'DocumentName', 'UserName')) {
                $value = if ($Job.PSObject.Properties[$name]) { $Job.$name } else { $null }
                if ($value -is [datetime]) { $value = $value.ToUniversalTime().ToString('o') }
                [string]$value
            }
            $hash = [Security.Cryptography.SHA256]::Create()
            try { return ([BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes(($parts | ConvertTo-Json -Compress))))).Replace('-', '') }
            finally { $hash.Dispose() }
        }
        function Get-QueueJobs {
            return @(Get-PrintJob -PrinterName ([string]$Row.PrinterName) -ErrorAction Stop)
        }
        Assert-QueuePrinter
        if ($Action -eq 'ReadQueue') {
            $spooler = 'Unknown'
            try { $spooler = [string](Get-Service -Name Spooler -ErrorAction Stop).Status } catch { }
            $jobs = @(Get-QueueJobs)
            $items = @($jobs | Select-Object -First 500 | ForEach-Object {
                $job = $_
                $submitted = if ($job.PSObject.Properties['SubmittedTime'] -and $job.SubmittedTime) { ([datetime]$job.SubmittedTime).ToUniversalTime().ToString('o') } else { '' }
                [pscustomobject]@{
                    ID = [uint32]$job.ID; Status = [string]$job.JobStatus; Submitted = $submitted
                    TotalPages = if ($job.PSObject.Properties['TotalPages']) { $job.TotalPages } else { $null }
                    PagesPrinted = if ($job.PSObject.Properties['PagesPrinted']) { $job.PagesPrinted } else { $null }
                    Size = if ($job.PSObject.Properties['Size']) { $job.Size } else { $null }
                    Fingerprint = Get-QueueJobFingerprint -Job $job
                }
            })
            Assert-QueuePrinter
            return [pscustomobject]@{ Status = 'Read'; Jobs = $items; TotalJobs = $jobs.Count; Truncated = ($jobs.Count -gt 500); SpoolerStatus = $spooler }
        }
        if ($Action -eq 'TestPage') {
            if ([string](Get-Service -Name Spooler -ErrorAction Stop).Status -ne 'Running') { throw 'Spooler is not Running. No test page was submitted.' }
            $printers = @(Get-CimInstance -ClassName Win32_Printer -ErrorAction Stop | Where-Object { $_.Name -eq $Row.PrinterName })
            if ($printers.Count -ne 1 -or $printers[0].PortName -ne $Row.PortName -or $printers[0].DriverName -ne $Row.DriverName) { throw 'The test-page printer could not be confirmed.' }
            Assert-QueuePrinter
            $reply = Invoke-CimMethod -InputObject $printers[0] -MethodName PrintTestPage -ErrorAction Stop
            if ($null -eq $reply -or -not $reply.PSObject.Properties['ReturnValue'] -or [uint32]$reply.ReturnValue -ne 0) { throw 'Windows did not confirm test-page submission.' }
            return [pscustomobject]@{ Status = 'Submitted'; Message = 'Windows accepted the test-page request. Verify the physical page at the printer.' }
        }
        if ($Action -ne 'CancelJobs' -or $SelectedJobs.Count -lt 1 -or $SelectedJobs.Count -gt 500) { throw 'Select between 1 and 500 jobs to cancel.' }
        $ids = @{}
        foreach ($selected in $SelectedJobs) {
            if ([uint32]$selected.ID -lt 1 -or [string]$selected.Fingerprint -notmatch '^[A-Fa-f0-9]{64}$' -or $ids.ContainsKey([uint32]$selected.ID)) { throw 'The captured job selection is invalid.' }
            $ids[[uint32]$selected.ID] = $true
        }
        $cancelled = @(); $gone = @(); $unconfirmed = @(); $message = ''
        foreach ($selected in $SelectedJobs) {
            try {
                Assert-QueuePrinter
                $current = @(Get-QueueJobs | Where-Object { [uint32]$_.ID -eq [uint32]$selected.ID })
                if ($current.Count -eq 0) { $gone += [uint32]$selected.ID; continue }
                if ($current.Count -ne 1 -or (Get-QueueJobFingerprint $current[0]) -cne [string]$selected.Fingerprint) {
                    throw 'A selected job ID now belongs to a different job. Refresh the queue and confirm again.'
                }
                Remove-PrintJob -PrinterName ([string]$Row.PrinterName) -ID ([uint32]$selected.ID) -ErrorAction Stop
                $remaining = @(Get-QueueJobs | Where-Object { [uint32]$_.ID -eq [uint32]$selected.ID })
                if ($remaining.Count -gt 0 -and (Get-QueueJobFingerprint $remaining[0]) -ceq [string]$selected.Fingerprint) { throw 'Windows still reports the selected job after cancellation.' }
                $cancelled += [uint32]$selected.ID
            }
            catch {
                $unconfirmed += [uint32]$selected.ID
                # Return partial evidence without persisting raw remote errors or job content.
                $message = 'Cancellation could not be confirmed for all selected jobs. Refresh before retrying; earlier cancellations may already have occurred.'
                break
            }
        }
        [pscustomobject]@{
            Status = if ($unconfirmed.Count) { 'Unconfirmed' } else { 'Completed' }
            CancelledIDs = $cancelled; AlreadyGoneIDs = $gone; UnconfirmedIDs = $unconfirmed; Message = $message
            NotAttemptedIDs = @($SelectedJobs | Where-Object { $_.ID -notin @($cancelled + $gone + $unconfirmed) } | ForEach-Object { [uint32]$_.ID })
        }
    }
}

function Invoke-PrinterQueueOperation {
    [CmdletBinding()]
    param([ValidateSet('ReadQueue','CancelJobs','TestPage')][string]$Action,
        [Parameter(Mandatory)][object]$Device, [pscredential]$Credential,
        [Parameter(Mandatory)][object]$Row, [object[]]$SelectedJobs = @())
    if ([string]::IsNullOrWhiteSpace([string]$Device.Name) -or [string]::IsNullOrWhiteSpace([string]$Row.PrinterName)) { throw 'A captured target and named printer are required.' }
    if ($Device.IsLocal -and $Action -ne 'ReadQueue' -and -not (Test-PrinterQueueAdministrator)) { throw 'Local print-job changes and test pages require an authorized elevated session.' }
    $session = $null
    try {
        $arguments = @($Action, $Row, @($SelectedJobs))
        $command = Get-PrinterQueueScript
        if ($Device.IsLocal) { $results = @(& $command @arguments) }
        else {
            if (-not $Credential) { throw 'A credential for the captured remote target is required.' }
            $session = New-PrinterPSSession -Device $Device -Credential $Credential
            $results = @(Invoke-Command -Session $session -ScriptBlock $command -ArgumentList $arguments -ErrorAction Stop)
        }
        if ($results.Count -ne 1 -or -not $results[0].PSObject.Properties['Status']) { throw 'The queue worker returned an invalid response.' }
        [pscustomobject]@{ TargetName = [string]$Device.Name; PrinterName = [string]$Row.PrinterName; Action = $Action; Result = $results[0] }
    }
    finally { if ($session) { Remove-PSSession -Session $session -ErrorAction SilentlyContinue } }
}

Export-ModuleMember -Function Get-PrinterQueueScript, Invoke-PrinterQueueOperation
