Set-StrictMode -Version 2.0

function Write-SupportToolsLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Message,

        [ValidateSet('Information', 'Warning', 'Error')]
        [string]$Level = 'Information',

        [string]$LogDirectory
    )

    try {
    if ([string]::IsNullOrWhiteSpace($LogDirectory)) {
        $LogDirectory = Join-Path $env:LOCALAPPDATA 'EssilorLuxotticaSupportTools\Logs'
    }

    if (-not (Test-Path -LiteralPath $LogDirectory)) {
        New-Item -ItemType Directory -Path $LogDirectory -Force -ErrorAction Stop | Out-Null
    }

    $logPath = Join-Path $LogDirectory 'SupportTools.log'
    # Serialize append/rotation across processes without making logging fatal.
    $mutex = New-Object Threading.Mutex($false, 'Local\EssilorLuxotticaSupportToolsLog')
    $acquired = $false
    try {
    try { $acquired = $mutex.WaitOne(1000) } catch [Threading.AbandonedMutexException] { $acquired = $true }
    if (-not $acquired) { throw 'The shared log is busy.' }
    if ((Test-Path -LiteralPath $logPath) -and (Get-Item -LiteralPath $logPath -ErrorAction Stop).Length -ge 5MB) {
        Move-Item -LiteralPath $logPath -Destination ($logPath + '.1') -Force -ErrorAction Stop
    }
    $entry = '{0} [{1}] {2}' -f ([DateTime]::Now.ToString('o')), $Level.ToUpperInvariant(), $Message
    Add-Content -LiteralPath $logPath -Value $entry -Encoding UTF8 -ErrorAction Stop
    } finally { if ($acquired) { $mutex.ReleaseMutex() }; $mutex.Dispose() }
    } catch {
        Write-Warning ("Support Tools logging failed: {0}" -f $_.Exception.Message) -WarningAction Continue
    }
}

Export-ModuleMember -Function Write-SupportToolsLog
