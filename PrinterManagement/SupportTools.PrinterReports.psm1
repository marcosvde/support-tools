Set-StrictMode -Version 2.0

function ConvertTo-PrinterReportText {
    param([AllowNull()][object]$Value)
    $text = [string]$Value
    $text = $text -replace '[\x00-\x08\x0B\x0C\x0E-\x1F]', ''
    if ($text.Length -gt 2048) { $text = $text.Substring(0,2048) }
    if ($text -match '^\s*[=+@-]') { $text = "'" + $text }
    return $text
}

function Get-PrinterOperationHistory {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return @() }
    $file = Get-Item -LiteralPath $Path -ErrorAction Stop
    if (($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0 -or $file.Length -gt 1048576) { throw 'History file is oversized or is a reparse point.' }
    $data = [IO.File]::ReadAllText($file.FullName)
    if ([string]::IsNullOrWhiteSpace($data)) { return @() }
    $parsed = $data | ConvertFrom-Json -ErrorAction Stop
    $entries = @($parsed)
    if ($entries.Count -gt 1000) { throw 'History contains too many entries.' }
    foreach ($entry in $entries) {
        if (@($entry.PSObject.Properties.Name).Count -ne 5) { throw 'History schema is invalid.' }
        foreach ($name in @('Timestamp','Operation','Target','Printer','Outcome')) {
            if (-not $entry.PSObject.Properties[$name] -or $entry.$name -isnot [string] -or $entry.$name.Length -gt 256) { throw 'History schema is invalid.' }
        }
        $stamp = [datetime]::MinValue
        if (-not [datetime]::TryParse($entry.Timestamp, [ref]$stamp)) { throw 'History timestamp is invalid.' }
    }
    return $entries
}

function Save-PrinterOperationRecord {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Operation,
        [string]$Target = '', [string]$Printer = '', [Parameter(Mandatory)][string]$Outcome)
    $full = [IO.Path]::GetFullPath($Path)
    $directory = [IO.Path]::GetDirectoryName($full)
    $entries = @(Get-PrinterOperationHistory -Path $full)
    $record = [ordered]@{ Timestamp = (Get-Date).ToUniversalTime().ToString('o'); Operation = $Operation; Target = $Target; Printer = $Printer; Outcome = $Outcome }
    foreach ($name in @('Operation','Target','Printer','Outcome')) {
        $value = [string]$record[$name]
        if ($value.Length -gt 256 -or $value -match '[\r\n\x00]') { throw 'History metadata is invalid.' }
    }
    $entries = @($entries | Select-Object -Last 999) + [pscustomobject]$record
    $json = ConvertTo-Json -InputObject @($entries) -Depth 3
    if (([Text.Encoding]::UTF8.GetByteCount($json) + 3) -gt 1048576) { throw 'History would exceed the storage limit.' }
    $null = [IO.Directory]::CreateDirectory($directory)
    $dir = Get-Item -LiteralPath $directory -ErrorAction Stop
    if (($dir.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { throw 'History directory cannot be a reparse point.' }
    $temporary = Join-Path $directory ('.history-' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.File]::WriteAllText($temporary, $json, [Text.UTF8Encoding]::new($true))
        if ([IO.File]::Exists($full)) { [IO.File]::Replace($temporary, $full, [NullString]::Value) }
        else { [IO.File]::Move($temporary, $full) }
    }
    finally { if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) } }
}

function Add-PrinterOperationRecord {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Operation,
        [string]$Target = '', [string]$Printer = '', [Parameter(Mandatory)][string]$Outcome)
    $hash=[Security.Cryptography.SHA256]::Create()
    try{$key=([BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes([IO.Path]::GetFullPath($Path).ToUpperInvariant())))).Replace('-','')}
    finally{$hash.Dispose()}
    $mutex=[Threading.Mutex]::new($false,('Local\SupportToolsPrinterHistory_'+$key))
    $owned=$false
    try{
        try{$owned=$mutex.WaitOne(200)}catch [Threading.AbandonedMutexException]{$owned=$true}
        if(-not $owned){throw 'History is busy in another session.'}
        Save-PrinterOperationRecord -Path $Path -Operation $Operation -Target $Target -Printer $Printer -Outcome $Outcome
    }
    finally{if($owned){$mutex.ReleaseMutex()}; $mutex.Dispose()}
}

function Export-PrinterReport {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [ValidateSet('Inventory','History','Logs')][string]$Kind,
        [object[]]$Items = @(), [string]$LogText = '')
    if ($Kind -eq 'Logs') {
        # Redact explicit secret assignments if a provider included them in an error.
        $text = $LogText -replace '(?im)\b(password|passwd|access_token|refresh_token|client_secret|token|secret|authorization)["]?\s*[:=]\s*[^\r\n]+', '$1: [REDACTED]'
        [IO.File]::WriteAllText([IO.Path]::GetFullPath($Path), $text, [Text.UTF8Encoding]::new($true))
        return
    }
    $columns = if ($Kind -eq 'History') { @('Timestamp','Operation','Target','Printer','Outcome') } else { @('PrinterName','PortName','PortIPAddress','DriverName','PrinterStatus','Default','Shared','ComputerName','CatalogPrinter','CatalogIP') }
    $rows = @($Items | ForEach-Object {
        $item = $_; $record = [ordered]@{}
        foreach ($column in $columns) { $value = if ($item.PSObject.Properties[$column]) { $item.$column } else { '' }; $record[$column] = ConvertTo-PrinterReportText $value }
        [pscustomobject]$record
    })
    if ($rows.Count) { $csv = @($rows | ConvertTo-Csv -NoTypeInformation) }
    else { $csv = @('"' + ($columns -join '","') + '"') }
    [IO.File]::WriteAllLines([IO.Path]::GetFullPath($Path), [string[]]$csv, [Text.UTF8Encoding]::new($true))
}

Export-ModuleMember -Function Get-PrinterOperationHistory, Add-PrinterOperationRecord, Export-PrinterReport
