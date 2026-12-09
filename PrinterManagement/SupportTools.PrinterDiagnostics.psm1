Set-StrictMode -Version 2.0

function Get-PrinterSpoolerRestartScript {
    return {
        $ErrorActionPreference = 'Stop'
        Restart-Service -Name Spooler -Force -ErrorAction Stop
        Stop-Process -Name SystemSettings -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 3
        $service = Get-Service -Name Spooler -ErrorAction Stop
        [pscustomobject]@{ Status = [string]$service.Status }
    }
}

function Get-PrinterConnectionDiagnosticScript {
    return {
        param([string]$PrinterName, [string]$ExpectedPort, [string]$ExpectedIp, [int]$TimeoutMs)
        $ErrorActionPreference = 'Stop'
        Import-Module PrintManagement -ErrorAction Stop

        function Read-ConfirmedPrinterPort {
            $printers = @(Get-Printer -Name ([WildcardPattern]::Escape($PrinterName)) -ErrorAction Stop | Where-Object { $_.Name -eq $PrinterName })
            if ($printers.Count -ne 1 -or $printers[0].PortName -ne $ExpectedPort) {
                throw 'The selected printer or port changed. Reload inventory before testing again.'
            }
            $ports = @(Get-PrinterPort -Name ([WildcardPattern]::Escape($ExpectedPort)) -ErrorAction Stop | Where-Object { $_.Name -eq $ExpectedPort })
            if ($ports.Count -ne 1 -or $ports[0].PrinterHostAddress -ne $ExpectedIp) {
                throw 'The selected printer IP changed or its TCP/IP port is unavailable. Reload inventory before testing again.'
            }
            return [pscustomobject]@{ Printer = $printers[0]; Port = $ports[0] }
        }

        function Test-ConfiguredPrinterTcpConnection {
            param([string]$Address, [int]$Port, [int]$Timeout)
            $client = New-Object Net.Sockets.TcpClient
            $waitHandle = $null
            try {
                $pending = $client.BeginConnect([Net.IPAddress]::Parse($Address), $Port, $null, $null)
                $waitHandle = $pending.AsyncWaitHandle
                if (-not $waitHandle.WaitOne($Timeout)) {
                    return [pscustomobject]@{ Status = 'Timeout'; Detail = 'TCP connection timed out.' }
                }
                $client.EndConnect($pending)
                return [pscustomobject]@{ Status = 'Connected'; Detail = 'TCP connection accepted; no print data was sent.' }
            }
            catch {
                $exception = $_.Exception
                while ($exception.InnerException) { $exception = $exception.InnerException }
                $status = 'Error'
                if ($exception -is [Net.Sockets.SocketException]) {
                    switch ([string]$exception.SocketErrorCode) {
                        'ConnectionRefused' { $status = 'Refused' }
                        'TimedOut' { $status = 'Timeout' }
                        { $_ -in @('HostUnreachable', 'NetworkUnreachable', 'NetworkDown', 'HostDown') } { $status = 'Unreachable' }
                    }
                    return [pscustomobject]@{ Status = $status; Detail = 'TCP socket error: {0}.' -f $exception.SocketErrorCode }
                }
                return [pscustomobject]@{ Status = $status; Detail = 'TCP connection could not be completed.' }
            }
            finally {
                $client.Close()
                if ($waitHandle) { $waitHandle.Close() }
            }
        }

        $ip = [Net.IPAddress]::None
        if ([string]::IsNullOrWhiteSpace($PrinterName) -or [string]::IsNullOrWhiteSpace($ExpectedPort) -or
            -not [Net.IPAddress]::TryParse($ExpectedIp, [ref]$ip) -or $ip.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork) {
            throw 'A named printer with a captured IPv4 TCP/IP port is required.'
        }
        if ($TimeoutMs -lt 100 -or $TimeoutMs -gt 10000) { throw 'The TCP timeout must be between 100 and 10000 milliseconds.' }
        $confirmed = Read-ConfirmedPrinterPort
        $protocol = 'Unsupported'
        $tcpPort = 0
        $port = $confirmed.Port
        if ($port.PSObject.Properties['Protocol']) {
            if ([string]$port.Protocol -in @('1', 'RAW')) {
                $protocol = 'RAW'
                if ($port.PSObject.Properties['PortNumber']) { $null = [int]::TryParse([string]$port.PortNumber, [ref]$tcpPort) }
            }
            elseif ([string]$port.Protocol -in @('2', 'LPR')) { $protocol = 'LPR'; $tcpPort = 515 }
        }
        $tcp = [pscustomobject]@{ Status = 'Unsupported'; Detail = 'TCP/IP protocol or port metadata is unsupported; no connection was attempted.' }
        if ($protocol -ne 'Unsupported' -and $tcpPort -ge 1 -and $tcpPort -le 65535) {
            $tcp = Test-ConfiguredPrinterTcpConnection -Address $ExpectedIp -Port $tcpPort -Timeout $TimeoutMs
        }
        else { $tcpPort = 0 }

        $spooler = 'Unknown'
        $spoolerDetail = ''
        try { $spooler = [string](Get-Service -Name Spooler -ErrorAction Stop).Status }
        catch { $spoolerDetail = 'Spooler state could not be read.' }
        $jobCount = $null
        $jobDetail = ''
        try { $jobCount = (Get-PrintJob -PrinterName $PrinterName -ErrorAction Stop | Measure-Object).Count }
        catch { $jobDetail = 'Print job count could not be read.' }
        # Reject a result if endpoint configuration changed while reads were running.
        $final = Read-ConfirmedPrinterPort
        foreach ($name in @('Protocol', 'PortNumber')) {
            $before = if ($port.PSObject.Properties[$name]) { [string]$port.$name } else { '' }
            $after = if ($final.Port.PSObject.Properties[$name]) { [string]$final.Port.$name } else { '' }
            if ($before -ne $after) { throw 'The printer protocol or TCP port changed during the test. Reload inventory before testing again.' }
        }
        [pscustomobject]@{
            OriginComputer = [string]$env:COMPUTERNAME
            PrinterName = $PrinterName; PortName = $ExpectedPort; IPAddress = $ExpectedIp
            Protocol = $protocol; TcpPort = $tcpPort; Tcp = $tcp
            PrinterStatus = [string]$final.Printer.PrinterStatus
            SpoolerStatus = $spooler; SpoolerDetail = $spoolerDetail
            JobCount = $jobCount; JobDetail = $jobDetail
        }
    }
}

function Invoke-PrinterSpoolerRestart {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Device, [Parameter(Mandatory)][pscredential]$Credential)
    if ($Device.IsLocal -or [string]::IsNullOrWhiteSpace([string]$Device.Name)) { throw 'Spooler restart requires a remote target.' }
    $session = $null
    try {
        $session = New-PrinterPSSession -Device $Device -Credential $Credential
        $results = @(Invoke-Command -Session $session -ScriptBlock (Get-PrinterSpoolerRestartScript) -ErrorAction Stop)
        if ($results.Count -ne 1 -or $results[0].Status -ne 'Running') { throw 'Spooler restart was submitted, but the final Running state was not confirmed.' }
        [pscustomobject]@{ TargetName = [string]$Device.Name; Status = 'Running' }
    }
    finally { if ($session) { Remove-PSSession -Session $session -ErrorAction SilentlyContinue } }
}

function Invoke-PrinterConnectionDiagnostic {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Device, [pscredential]$Credential, [Parameter(Mandatory)][object]$Row,
        [ValidateRange(100,10000)][int]$TimeoutMs = 3000)
    if ([string]::IsNullOrWhiteSpace([string]$Device.Name)) { throw 'A target computer is required.' }
    $session = $null
    try {
        $arguments = @([string]$Row.PrinterName, [string]$Row.PortName, [string]$Row.PortIPAddress, $TimeoutMs)
        $command = Get-PrinterConnectionDiagnosticScript
        if ($Device.IsLocal) { $results = @(& $command @arguments) }
        else {
            if (-not $Credential) { throw 'A credential for the remote target is required.' }
            $session = New-PrinterPSSession -Device $Device -Credential $Credential
            $results = @(Invoke-Command -Session $session -ScriptBlock $command -ArgumentList $arguments -ErrorAction Stop)
        }
        if ($results.Count -ne 1 -or $results[0].PrinterName -ne $Row.PrinterName -or $results[0].PortName -ne $Row.PortName -or $results[0].IPAddress -ne $Row.PortIPAddress) {
            throw 'The printer diagnostic returned an invalid response.'
        }
        [pscustomobject]@{ TargetName = [string]$Device.Name; IsLocal = [bool]$Device.IsLocal; Diagnostic = $results[0] }
    }
    finally { if ($session) { Remove-PSSession -Session $session -ErrorAction SilentlyContinue } }
}

Export-ModuleMember -Function Get-PrinterSpoolerRestartScript, Get-PrinterConnectionDiagnosticScript, Invoke-PrinterSpoolerRestart, Invoke-PrinterConnectionDiagnostic
