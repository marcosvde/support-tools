Set-StrictMode -Version 2.0

function Invoke-PrinterRemoteInventoryLog {
    param(
        [scriptblock]$LogAction,
        [string]$Message,
        [string]$Level = "INFO"
    )
    if ($LogAction) {
        & $LogAction $Message $Level
    }
}

function New-TemporaryAdminDrive {
    param([string]$ComputerName, [pscredential]$Credential)
    do {
        $driveName = "RIV" + ([guid]::NewGuid().ToString("N").Substring(0,8))
    } while (Get-PSDrive -Name $driveName -ErrorAction SilentlyContinue)
    $parameters = @{ Name = $driveName; PSProvider = 'FileSystem'; Root = "\\$ComputerName\C$"; Scope = 'Script'; ErrorAction = 'Stop' }
    if ($Credential) { $parameters.Credential = $Credential }
    try { New-PSDrive @parameters | Out-Null }
    catch {
        $connectionFailure = $_
        # A failed provider connection may have partially created this own drive.
        try { Remove-PSDrive -Name $driveName -Scope Script -Force -ErrorAction SilentlyContinue } catch { }
        throw $connectionFailure
    }
    return [pscustomobject]@{ Name = $driveName; Root = "${driveName}:" }
}

function Remove-TemporaryAdminDrive {
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) { return }
    try { Remove-PSDrive -Name $Name -Force -ErrorAction SilentlyContinue } catch { }
}

function Get-RemoteErrorCategory {
    [CmdletBinding()]
    param([string]$Message)
    if ([string]::IsNullOrWhiteSpace($Message)) { return "Unknown" }
    if ($Message -match "Access is denied|System error 5") { return "AccessDenied" }
    if ($Message -match "network path was not found|network name cannot be found|System error 53|cannot be found") { return "NetworkPathNotFound" }
    if ($Message -match "user name or password is incorrect|logon failure|password is invalid|System error 1326") { return "LogonFailure" }
    if ($Message -match "0x8009030e|0x80090311|TrustedHosts|specified logon session does not exist|Kerberos accepts domain user names") { return "TrustedHostsOrLocalAccountAuth" }
    if ($Message -match "RPC server is unavailable|0x800706BA") { return "RpcUnavailable" }
    return "Other"
}

function Get-FriendlyRemoteError {
    [CmdletBinding()]
    param([string]$Message)
    $category = Get-RemoteErrorCategory -Message $Message
    switch ($category) {
        "AccessDenied" { return "Access denied. LocalAccountTokenFilterPolicy may be missing or policy may block local admin remote access." }
        "NetworkPathNotFound" { return "Network path not found. Check DNS, online status, SMB 445, and firewall." }
        "LogonFailure" { return "Logon failed. Check the LAPS password and local admin account name." }
        "TrustedHostsOrLocalAccountAuth" { return "WinRM service is reachable, but local-account authentication failed. Add the target to TrustedHosts on the admin computer or use another supported remoting method." }
        "RpcUnavailable" { return "RPC/DCOM is unavailable. Check firewall, WMI/DCOM policy, and network profile." }
        default { return $Message }
    }
}

function Get-AdminShareNativeErrorCode {
    param([System.Management.Automation.ErrorRecord]$Failure)
    $exception = $Failure.Exception
    $candidate = $null
    while ($exception) {
        if ($exception -is [System.ComponentModel.Win32Exception] -and $exception.NativeErrorCode -gt 0) { return [int]$exception.NativeErrorCode }
        $hresult = [BitConverter]::ToUInt32([BitConverter]::GetBytes([int]$exception.HResult), 0)
        if (($hresult -band 4294901760) -eq 2147942400 -and ($hresult -band 65535) -ne 0 -and $null -eq $candidate) {
            $candidate = [int]($hresult -band 65535)
        }
        $exception = $exception.InnerException
    }
    return $candidate
}

function Get-AdminShareFailureDetails {
    param([System.Management.Automation.ErrorRecord]$Failure, [string]$Stage)
    $nativeCode = Get-AdminShareNativeErrorCode -Failure $Failure
    $category = 'Unconfirmed'
    $friendly = "C$ read access could not be confirmed during $Stage. See diagnostic details."
    switch ($nativeCode) {
        5 { $category = 'AccessDenied'; $friendly = 'C$ read access was denied. Check the account and applicable share/filesystem permissions.' }
        { $_ -in @(86, 1326, 1327, 1330, 1331, 1793, 1909) } { $category = 'LogonFailure'; $friendly = 'SMB sign-in failed. Check the account and credential validity for this target.' }
        1219 { $category = 'CredentialConflict'; $friendly = 'An SMB connection to this server already uses different credentials. Review that existing connection before retrying.' }
        67 { $category = 'ShareUnavailable'; $friendly = 'SMB reports that the share name is unavailable. Confirm that C$ exists on the intended target.' }
        { $_ -in @(53, 59, 64, 1231, 1232, 10060, 10061, 11001) } { $category = 'NetworkUnavailable'; $friendly = 'The SMB network path is unavailable. Check the target name, connectivity and SMB port 445.' }
        { $_ -in @(2, 3) } { $category = 'PathUnavailable'; $friendly = 'The C$ root could not be opened. Confirm the target path and share availability.' }
        { $_ -in @(87, 123) } { $category = 'InvalidPath'; $friendly = 'The target name or C$ path is invalid.' }
    }
    if ($category -eq 'Unconfirmed' -and $Failure.CategoryInfo.Category -eq [System.Management.Automation.ErrorCategory]::PermissionDenied) {
        $category = 'AccessDenied'; $friendly = 'C$ read access was denied. Check the account and applicable share/filesystem permissions.'
    }
    return [pscustomobject]@{
        Success = $false; Error = $Failure.Exception.Message; Category = $category; FriendlyError = $friendly
        FailureStage = $Stage; NativeErrorCode = $nativeCode; ErrorId = $Failure.FullyQualifiedErrorId
    }
}

function Test-AdminShareAccess {
    [CmdletBinding()]
    param([object]$Device, [pscredential]$Credential, [switch]$CompareRootMetadata)
    $drive = $null
    $stage = 'CreateDrive'
    $metadata = $null
    $sharePath = "\\$($Device.Name)\C$"
    try {
        $drive = New-TemporaryAdminDrive -ComputerName $Device.Name -Credential $Credential
        if ($CompareRootMetadata) {
            try {
                $null = Get-Item -LiteralPath ($drive.Root + '\') -ErrorAction Stop
                $metadata = [pscustomobject]@{ Success = $true; Error = $null; Category = 'OK'; NativeErrorCode = $null; ErrorId = $null }
            }
            catch { $metadata = Get-AdminShareFailureDetails -Failure $_ -Stage 'ReadMetadata' }
        }
        $stage = 'ReadRoot'
        # Share-root metadata can fail independently of directory enumeration.
        # Empty roots also succeed; never use item count as an access decision.
        $null = Get-ChildItem -LiteralPath ($drive.Root + '\') -Force -ErrorAction Stop | Select-Object -First 1
        return [pscustomobject]@{
            Success = $true; Error = $null; Category = 'OK'; FriendlyError = $null
            Path = $sharePath; Probe = 'DirectoryRead'; FailureStage = $null; NativeErrorCode = $null; ErrorId = $null
            MetadataProbe = $metadata; WriteAccessTested = $false
        }
    }
    catch {
        $details = Get-AdminShareFailureDetails -Failure $_ -Stage $stage
        return [pscustomobject]@{
            Success = $false; Error = $details.Error; Category = $details.Category; FriendlyError = $details.FriendlyError
            Path = $sharePath; Probe = 'DirectoryRead'; FailureStage = $details.FailureStage
            NativeErrorCode = $details.NativeErrorCode; ErrorId = $details.ErrorId
            MetadataProbe = $metadata; WriteAccessTested = $false
        }
    }
    finally {
        if ($drive) { Remove-TemporaryAdminDrive -Name $drive.Name }
    }
}

function New-PrinterPSSession {
    [CmdletBinding()]
    param([object]$Device, [pscredential]$Credential)
    return New-PSSession -ComputerName $Device.Name -Credential $Credential -Authentication Negotiate -ErrorAction Stop
}

function New-PrinterCimSession {
    [CmdletBinding()]
    param([object]$Device, [pscredential]$Credential)
    $sessionOption = New-CimSessionOption -Protocol Dcom
    return New-CimSession -ComputerName $Device.Name -Credential $Credential -SessionOption $sessionOption -ErrorAction Stop
}

function Get-LocalPrinterInventory {
    [CmdletBinding()]
    param(
        [object]$Device,
        [scriptblock]$LogAction
    )
    Invoke-PrinterRemoteInventoryLog -LogAction $LogAction -Message "Loading printer inventory in Local Mode with Get-Printer / Get-PrinterPort." -Level "INFO"
    Import-Module PrintManagement -ErrorAction Stop
    $ports = @{}
    Get-PrinterPort -ErrorAction Stop | ForEach-Object { $ports[$_.Name] = $_ }
    $defaultNames = @(Get-CimInstance -ClassName Win32_Printer -ErrorAction SilentlyContinue | Where-Object { $_.Default } | Select-Object -ExpandProperty Name)

    $items = @(Get-Printer -ErrorAction Stop | ForEach-Object {
        $printer = $_
        $port = $ports[$printer.PortName]
        [pscustomobject]@{
            PrinterName = $printer.Name
            DriverName = $printer.DriverName
            PortName = $printer.PortName
            PortIPAddress = if ($port -and $port.PSObject.Properties['PrinterHostAddress'] -and $port.PrinterHostAddress) { [string]$port.PrinterHostAddress } else { "" }
            Shared = [string]$printer.Shared
            Default = [string]($defaultNames -contains $printer.Name)
            PrinterStatus = [string]$printer.PrinterStatus
            ComputerName = $env:COMPUTERNAME
        }
    } | Sort-Object PrinterName)

    return [pscustomobject]@{ Method = "Local Mode / Get-Printer"; Items = $items }
}

function Get-PrinterInventoryViaPSSession {
    [CmdletBinding()]
    param([object]$Device, [pscredential]$Credential)
    $session = $null
    try {
        $session = New-PrinterPSSession -Device $Device -Credential $Credential
        $items = Invoke-Command -Session $session -ScriptBlock {
            $ErrorActionPreference = "Stop"
            Import-Module PrintManagement -ErrorAction Stop
            $ports = @{}
            Get-PrinterPort -ErrorAction Stop | ForEach-Object { $ports[$_.Name] = $_ }
            $defaultNames = @(Get-CimInstance -ClassName Win32_Printer -ErrorAction SilentlyContinue | Where-Object { $_.Default } | Select-Object -ExpandProperty Name)

            @(Get-Printer -ErrorAction Stop | ForEach-Object {
                $printer = $_
                $port = $ports[$printer.PortName]
                [pscustomobject]@{
                    PrinterName = $printer.Name
                    DriverName = $printer.DriverName
                    PortName = $printer.PortName
                    PortIPAddress = if ($port -and $port.PSObject.Properties['PrinterHostAddress'] -and $port.PrinterHostAddress) { [string]$port.PrinterHostAddress } else { "" }
                    Shared = [string]$printer.Shared
                    Default = [string]($defaultNames -contains $printer.Name)
                    PrinterStatus = [string]$printer.PrinterStatus
                    ComputerName = $env:COMPUTERNAME
                }
            } | Sort-Object PrinterName)
        } -ErrorAction Stop
        return [pscustomobject]@{ Method = "WinRM / PowerShell Remoting"; Items = @($items) }
    }
    finally {
        if ($session) { Remove-PSSession $session -ErrorAction SilentlyContinue }
    }
}

function Get-PrinterInventoryViaCim {
    [CmdletBinding()]
    param([object]$Device, [pscredential]$Credential)
    $cim = $null
    try {
        $cim = New-PrinterCimSession -Device $Device -Credential $Credential
        $ports = @{}
        Get-PrinterPort -CimSession $cim -ErrorAction Stop | ForEach-Object { $ports[$_.Name] = $_ }
        $defaultNames = @(Get-CimInstance -ClassName Win32_Printer -CimSession $cim -ErrorAction SilentlyContinue | Where-Object { $_.Default } | Select-Object -ExpandProperty Name)
        $items = @(Get-Printer -CimSession $cim -ErrorAction Stop | ForEach-Object {
            $printer = $_
            $port = $ports[$printer.PortName]
            [pscustomobject]@{
                PrinterName = $printer.Name
                DriverName = $printer.DriverName
                PortName = $printer.PortName
                PortIPAddress = if ($port -and $port.PSObject.Properties['PrinterHostAddress'] -and $port.PrinterHostAddress) { [string]$port.PrinterHostAddress } else { "" }
                Shared = [string]$printer.Shared
                Default = [string]($defaultNames -contains $printer.Name)
                PrinterStatus = [string]$printer.PrinterStatus
                ComputerName = $Device.Name
            }
        } | Sort-Object PrinterName)
        return [pscustomobject]@{ Method = "CIM / DCOM"; Items = $items }
    }
    finally {
        if ($cim) { Remove-CimSession -CimSession $cim -ErrorAction SilentlyContinue }
    }
}

function Get-RemotePrinterInventory {
    [CmdletBinding()]
    param(
        [object]$Device,
        [pscredential]$Credential,
        [scriptblock]$LogAction
    )
    $winRmError = $null
    $cimError = $null

    try {
        Invoke-PrinterRemoteInventoryLog -LogAction $LogAction -Message "Loading printer inventory through WinRM / PowerShell Remoting." -Level "INFO"
        return Get-PrinterInventoryViaPSSession -Device $Device -Credential $Credential
    }
    catch {
        $winRmError = $_.Exception.Message
        Invoke-PrinterRemoteInventoryLog -LogAction $LogAction -Message ("WinRM inventory failed: {0}" -f $winRmError) -Level "WARNING"
    }

    try {
        Invoke-PrinterRemoteInventoryLog -LogAction $LogAction -Message "Trying CIM/DCOM fallback for printer inventory." -Level "INFO"
        return Get-PrinterInventoryViaCim -Device $Device -Credential $Credential
    }
    catch {
        $cimError = $_.Exception.Message
        Invoke-PrinterRemoteInventoryLog -LogAction $LogAction -Message ("CIM/DCOM inventory failed: {0}" -f $cimError) -Level "WARNING"
    }

    $shareTest = Test-AdminShareAccess -Device $Device -Credential $Credential
    if (-not $shareTest.Success -and $shareTest.Category -eq "AccessDenied") {
        throw "Remote access blocked. Probable Remote UAC filtering for local account. Prepare endpoint via ConnectWise by setting HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System\LocalAccountTokenFilterPolicy = 1."
    }
    if (-not $shareTest.Success) {
        throw "All remote inventory methods failed. WinRM: $(Get-FriendlyRemoteError -Message $winRmError) | CIM/DCOM: $(Get-FriendlyRemoteError -Message $cimError) | C$ diagnostic: $($shareTest.FriendlyError)"
    }
    throw "C$ access works, but remote inventory execution failed. WinRM: $(Get-FriendlyRemoteError -Message $winRmError) | CIM/DCOM: $(Get-FriendlyRemoteError -Message $cimError)"
}

Export-ModuleMember -Function Get-RemoteErrorCategory, Get-FriendlyRemoteError, Test-AdminShareAccess, New-PrinterPSSession, New-PrinterCimSession, Get-LocalPrinterInventory, Get-PrinterInventoryViaPSSession, Get-PrinterInventoryViaCim, Get-RemotePrinterInventory
