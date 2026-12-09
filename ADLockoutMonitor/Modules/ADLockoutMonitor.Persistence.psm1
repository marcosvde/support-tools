Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'ADLockoutMonitor.Core.psm1')

function Get-ADLockoutMonitorRuntimeRoot {
    [CmdletBinding()]
    param([string]$Root = (Join-Path $env:LOCALAPPDATA 'EssilorLuxotticaSupportTools\ADLockoutMonitor'))
    return $Root
}

function ConvertTo-JsonUtf8Bytes {
    param([Parameter(Mandatory)]$InputObject)
    $json = $InputObject | ConvertTo-Json -Depth 20
    return (New-Object System.Text.UTF8Encoding($false)).GetBytes($json)
}

function Write-AtomicJsonDocument {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)]$InputObject
    )

    $directory = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $directory)) { [void][io.directory]::CreateDirectory($directory) }
    $temporaryPath = Join-Path $directory ('.{0}.{1}.tmp' -f ([io.path]::GetFileName($Path)), [guid]::NewGuid().ToString('N'))
    $backupPath = "$Path.bak"
    try {
        [io.file]::WriteAllBytes($temporaryPath, (ConvertTo-JsonUtf8Bytes -InputObject $InputObject))
        $lastError = $null
        for ($attempt = 1; $attempt -le 3; $attempt++) {
            try {
                if ([io.file]::Exists($Path)) { [io.file]::Replace($temporaryPath, $Path, $backupPath, $true) }
                else { [io.file]::Move($temporaryPath, $Path); [io.file]::Copy($Path, $backupPath, $true) }
                return
            }
            catch { $lastError = $_; if ($attempt -lt 3) { Start-Sleep -Milliseconds (100 * $attempt) } }
        }
        throw "Atomic JSON write failed after three attempts: $($lastError.Exception.Message)"
    }
    finally {
        if ([io.file]::Exists($temporaryPath)) { [io.file]::Delete($temporaryPath) }
    }
}

function Read-JsonDocumentStrict {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "JSON document does not exist: $Path" }
    $raw = [io.file]::ReadAllText($Path, [text.encoding]::UTF8)
    if ([string]::IsNullOrWhiteSpace($raw)) { throw "JSON document is empty: $Path" }
    return ($raw | ConvertFrom-Json -ErrorAction Stop)
}

function Read-OnlyJsonDocument {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [scriptblock]$Validator)
    $document = Read-JsonDocumentStrict -Path $Path
    if ($Validator -and -not (& $Validator $document)) { throw "JSON document failed logical validation: $Path" }
    return $document
}

function Move-JsonDocumentToQuarantine {
    param([Parameter(Mandatory)][string]$Path)
    $directory = Split-Path -Parent $Path
    $quarantine = Join-Path $directory 'quarantine'
    if (-not (Test-Path -LiteralPath $quarantine)) { [void][io.directory]::CreateDirectory($quarantine) }
    $destination = Join-Path $quarantine ('{0}.{1}.{2}.corrupt' -f ([io.path]::GetFileName($Path)), [datetime]::UtcNow.ToString('yyyyMMddTHHmmssfffZ'), [guid]::NewGuid().ToString('N'))
    [io.file]::Move($Path, $destination)
    return $destination
}

function Read-RecoverableJsonDocument {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [scriptblock]$Validator)

    try {
        $primaryDocument = Read-JsonDocumentStrict -Path $Path
        if ($Validator -and -not (& $Validator $primaryDocument)) { throw 'JSON document failed logical validation.' }
        return [pscustomobject]@{ Document = $primaryDocument; Source = 'Primary'; Recovered = $false; QuarantinedPath = $null }
    }
    catch {
        $primaryError = $_.Exception.Message
    }

    $backupPath = "$Path.bak"
    try { $backupDocument = Read-JsonDocumentStrict -Path $backupPath; if ($Validator -and -not (& $Validator $backupDocument)) { throw 'JSON document failed logical validation.' } }
    catch {
        $backupError = $_.Exception.Message
        $quarantined = @()
        if ([io.file]::Exists($Path)) { $quarantined += Move-JsonDocumentToQuarantine -Path $Path }
        if ([io.file]::Exists($backupPath)) { $quarantined += Move-JsonDocumentToQuarantine -Path $backupPath }
        throw "Both primary and backup JSON documents are unavailable or invalid for '$Path'. Both were preserved in quarantine. Primary: $primaryError Backup: $backupError"
    }

    $quarantinedPath = $null
    if ([io.file]::Exists($Path)) { $quarantinedPath = Move-JsonDocumentToQuarantine -Path $Path }
    $directory = Split-Path -Parent $Path
    $temporaryPath = Join-Path $directory ('.{0}.{1}.recovery.tmp' -f ([io.path]::GetFileName($Path)), [guid]::NewGuid().ToString('N'))
    try {
        [io.file]::Copy($backupPath, $temporaryPath, $true)
        [io.file]::Move($temporaryPath, $Path)
    }
    finally {
        if ([io.file]::Exists($temporaryPath)) { [io.file]::Delete($temporaryPath) }
    }
    return [pscustomobject]@{ Document = $backupDocument; Source = 'Backup'; Recovered = $true; QuarantinedPath = $quarantinedPath }
}

Export-ModuleMember -Function Get-ADLockoutMonitorRuntimeRoot, Write-AtomicJsonDocument, Read-RecoverableJsonDocument, Read-OnlyJsonDocument
