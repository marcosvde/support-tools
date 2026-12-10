#requires -Version 5.1
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
Add-Type -AssemblyName System.IO.Compression

function Resolve-SupportToolsContainedPath {
    param([string]$Root, [string]$Relative)
    if ([string]::IsNullOrWhiteSpace($Relative) -or [IO.Path]::IsPathRooted($Relative) -or $Relative.Contains(':')) { throw 'A relative package path is required.' }
    foreach ($part in ($Relative -split '[\\/]')) {
        if (-not $part -or $part -in @('.', '..') -or $part.TrimEnd(' ', '.') -cne $part -or $part.IndexOfAny([IO.Path]::GetInvalidFileNameChars()) -ge 0 -or $part -match '^(?i:CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])(?:\.|$)') { throw 'Unsafe package path.' }
    }
    $base = [IO.Path]::GetFullPath($Root).TrimEnd('\')
    $target = [IO.Path]::GetFullPath((Join-Path $base $Relative))
    if (-not $target.StartsWith($base + '\', [StringComparison]::OrdinalIgnoreCase)) { throw 'Package path escapes its root.' }
    $probe = $target
    while ($probe) {
        if (Test-Path -LiteralPath $probe) {
            if ((Get-Item -LiteralPath $probe -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Reparse points are not permitted in package paths.' }
        }
        $parent = [IO.Path]::GetDirectoryName($probe)
        if ($parent -eq $probe) { break }; $probe = $parent
    }
    return $target
}

function Get-SupportToolsSha256 {
    # Same upper-case SHA-256 as Get-FileHash, computed directly with .NET: the version bar of every tool verifies dozens of files at startup.
    param([string]$Path)
    $stream = [IO.File]::Open([IO.Path]::GetFullPath($Path), [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
    try {
        $sha256 = [Security.Cryptography.SHA256]::Create()
        try { return ([BitConverter]::ToString($sha256.ComputeHash($stream))).Replace('-', '') }
        finally { $sha256.Dispose() }
    }
    finally { $stream.Dispose() }
}

function Read-SupportToolsJson {
    param([string]$Path, [long]$MaxBytes = 10MB)
    $item = Get-Item -LiteralPath $Path -ErrorAction Stop
    if ($item.Length -gt $MaxBytes) { throw 'Package metadata exceeds its size limit.' }
    Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
}

function Get-SupportToolsSource {
    param([string]$Root)
    $settings = Join-Path $Root 'update-source.settings.json'
    if (Test-Path -LiteralPath $settings) {
        $source = [string](Read-SupportToolsJson $settings).Source
        if ($source -match '^https://[^\s]+$') { return $source.TrimEnd('/') }
        if (-not [IO.Path]::IsPathRooted($source)) { throw 'Update source must be an absolute folder path or an https:// address.' }
        return $source
    }
    # A fresh installation follows the public GitHub release channel; SAVE SOURCE in the updater changes it.
    'https://github.com/marcosvde/support-tools/releases/latest/download'
}

function Get-SupportToolsPayloadSource {
    # Printer drivers and vendor installers are not part of the GitHub release: they are copied from a folder.
    # Order: PayloadSource in update-source.settings.json, else the update source when it is a folder, else the company share.
    param([string]$Root)
    $settings = Join-Path $Root 'update-source.settings.json'
    if (Test-Path -LiteralPath $settings) {
        $data = Read-SupportToolsJson $settings
        if ($data.PSObject.Properties['PayloadSource'] -and [IO.Path]::IsPathRooted([string]$data.PayloadSource)) { return [string]$data.PayloadSource }
    }
    $source = Get-SupportToolsSource $Root
    if ($source -notmatch '^https://') { return $source }
    '\\ca.essilor.pvt\dep\it_operations\w11\SupportTools'
}

function Get-SupportToolsRemoteBase {
    param([Parameter(Mandatory)][string]$Url)
    if ($Url -notmatch '^https://[^\s]+$') { throw 'A remote update source must be an https:// address.' }
    return ($Url.TrimEnd('/') -replace '/latest\.json$', '')
}

function Invoke-SupportToolsHttpDownload {
    # Bounded download over TLS 1.2 with the system proxy and the signed-in user's proxy credentials.
    # HttpWebRequest starts faster than Invoke-WebRequest and the size limit is enforced while streaming.
    param([Parameter(Mandatory)][string]$Url, [Parameter(Mandatory)][string]$Destination, [long]$MaxBytes = 512MB)
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
    # The release descriptor must never come from a proxy or CDN cache: a stale latest.json hides new versions.
    if ($Url -match '/latest\.json$') { $Url = $Url + '?nocache=' + [guid]::NewGuid().ToString('N') }
    $request = [Net.HttpWebRequest]::Create($Url)
    $request.CachePolicy = New-Object Net.Cache.RequestCachePolicy([Net.Cache.RequestCacheLevel]::BypassCache)
    $request.Headers.Add('Cache-Control', 'no-cache')
    $request.Timeout = 30000; $request.ReadWriteTimeout = 30000; $request.UserAgent = 'SupportTools-Updater'
    $request.Proxy = [Net.WebRequest]::GetSystemWebProxy()
    if ($request.Proxy) { $request.Proxy.Credentials = [Net.CredentialCache]::DefaultCredentials }
    $response = $request.GetResponse()
    try {
        $input = $response.GetResponseStream()
        $output = [IO.File]::Create($Destination)
        try {
            $buffer = New-Object byte[] 81920; $total = 0L
            while (($read = $input.Read($buffer, 0, $buffer.Length)) -gt 0) {
                $total += $read
                if ($total -gt $MaxBytes) { throw 'A downloaded update file exceeds its size limit.' }
                $output.Write($buffer, 0, $read)
            }
        }
        finally { $output.Dispose(); $input.Dispose() }
    }
    catch { Remove-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue; throw }
    finally { $response.Dispose() }
}

function Read-SupportToolsRemoteBytes {
    # Small, bounded download over TLS 1.2 (GitHub Releases or any https feed).
    param([string]$Url, [string]$Destination, [long]$MaxBytes)
    Invoke-SupportToolsHttpDownload -Url $Url -Destination $Destination -MaxBytes $MaxBytes
}
function Get-SupportToolsAvailableVersion {
    # Light check used by the dashboard: reads only latest.json (folder or https) and returns its version.
    param([Parameter(Mandatory)][string]$Source)
    if ($Source -match '^https://') {
        $temp = Join-Path ([IO.Path]::GetTempPath()) ('supporttools-latest-' + [guid]::NewGuid().ToString('N') + '.json')
        try {
            Read-SupportToolsRemoteBytes -Url ((Get-SupportToolsRemoteBase $Source) + '/latest.json') -Destination $temp -MaxBytes 1MB
            $latest = Read-SupportToolsJson $temp
        } finally { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    } else { $latest = Read-SupportToolsJson (Resolve-SupportToolsContainedPath $Source 'latest.json') }
    if ($latest.Schema -ne 1 -or $latest.Version -notmatch '^\d+\.\d+\.\d+$' -or $latest.Build -notmatch '^[a-zA-Z0-9.-]+$') { throw 'Invalid release descriptor.' }
    return [pscustomobject]@{ Version = [string]$latest.Version; Build = [string]$latest.Build }
}

function Sync-SupportToolsRemoteFeed {
    # Mirrors the published release (latest.json, manifest and package) into a local cache folder,
    # then every existing check (SHA-256, manifest, managed paths, increasing versions) runs on that folder.
    # GitHub Release assets are flat, so a file is fetched by its leaf name and stored at its feed path.
    param([Parameter(Mandatory)][string]$Url, [string]$CacheRoot)
    $base = Get-SupportToolsRemoteBase $Url
    if (-not $CacheRoot) { $CacheRoot = Join-Path $env:LOCALAPPDATA 'EssilorLuxotticaSupportTools\feed-cache' }
    $stage = Join-Path $CacheRoot ('incoming-' + [guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $stage -Force
    try {
        Read-SupportToolsRemoteBytes -Url ($base + '/latest.json') -Destination (Join-Path $stage 'latest.json') -MaxBytes 1MB
        $latest = Read-SupportToolsJson (Join-Path $stage 'latest.json')
        if ($latest.Schema -ne 1 -or $latest.Version -notmatch '^\d+\.\d+\.\d+$' -or $latest.Build -notmatch '^[a-zA-Z0-9.-]+$') { throw 'Invalid release descriptor.' }
        $relatives = @([string]$latest.Manifest, [string]$latest.Package)
        if ($latest.PSObject.Properties['Delta'] -and $latest.Delta -and $latest.Delta.Package) { $relatives += [string]$latest.Delta.Package }
        foreach ($relative in $relatives) {
            $target = Resolve-SupportToolsContainedPath $stage $relative
            $null = New-Item -ItemType Directory -Path (Split-Path $target) -Force
            Read-SupportToolsRemoteBytes -Url ($base + '/' + [IO.Path]::GetFileName($relative.Replace('/', '\'))) -Destination $target -MaxBytes 512MB
        }
        $final = Join-Path $CacheRoot 'current'
        if (Test-Path -LiteralPath $final) { Remove-Item -LiteralPath $final -Recurse -Force }
        Move-Item -LiteralPath $stage -Destination $final
        return $final
    } catch {
        Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
        throw
    }
}

function Test-SupportToolsManagedPath {
    param([string]$Path)
    $pathText = $Path.Replace('/', '\')
    if ($pathText -match '(^|\\)(Tests|Docs|output|tmp|\.git|\.codex|\.agents)(\\|$)' -or $pathText -match '(?i)(\.bak|\.settings\.|EntraLapsBrowserChoice|config\.json)') { return $false }
    if ($pathText -in @('release.json','payload-manifest.json','Start-dashboard.ps1','Launch-Dashboard.vbs','Update-SupportTools.ps1','README.md','README_DashboardLauncher.txt','README_Updates.md','Instalar.ps1','Instalar.cmd','Desinstalar.ps1','Coletar-Logs.ps1','Coletar-Logs.cmd','Diagnose-Startup.ps1','Diagnose-Startup.cmd','Core\KnownIssues.txt')) { return $true }
    if ($pathText -in @('PrinterManagement\Data\PrinterCatalog.csv','PrinterManagement\Data\DriverCatalog.draft.json','PrinterManagement\Data\DriverCatalog.review.csv','EmployeePortal\Employee Portal.html','ScreenConnect\InstallerProvenance.json','ADLockoutMonitor\Config\config.default.json')) { return $true }
    if ($pathText -like 'Tools\*.ps1') { return $true }
    # Files added by later releases: scripts, launchers and text at the root, and the JSON/text data of Core and the monitor.
    # Settings, logs and per-computer data are excluded by the first rule. Every file is still verified by SHA-256 against the manifest.
    if ($pathText -match '^[^\\]+\.(ps1|cmd|vbs)$' -or $pathText -match '^Core\\[^\\]+\.(json|txt)$' -or $pathText -match '^ADLockoutMonitor\\Config\\[^\\]+\.json$') { return $true }
    return ($pathText -match '^(Core|ADTools|ADLockoutMonitor|EmployeePortal|GlobalProtect|LAPSLookup|Labzilla|NetworkDrives|PrinterManagement|RemoveApps|ScreenConnect)\\' -and $pathText -notmatch '\\(Data|teraterm|APPS)\\' -and [IO.Path]::GetExtension($pathText) -in @('.ps1','.psm1','.cs','.txt'))
}

function Test-SupportToolsFileManifest {
    param($Manifest, [switch]$Application)
    if ($Manifest.Schema -ne 1 -or @($Manifest.Files).Count -gt 10000 -or @($Manifest.Files).Count -eq 0) { throw 'Invalid file manifest.' }
    $seen = @{}
    foreach ($file in $Manifest.Files) {
        $null = Resolve-SupportToolsContainedPath -Root $env:TEMP -Relative ([string]$file.Path)
        if ($seen.ContainsKey($file.Path) -or $file.Hash -notmatch '^[A-Fa-f0-9]{64}$' -or $file.Length -lt 0 -or $file.Length -gt 1GB) { throw 'Invalid or duplicate manifest file.' }
        if ($Application -and -not (Test-SupportToolsManagedPath $file.Path)) { throw 'Release attempts to replace unmanaged data.' }
        $seen[$file.Path] = $true
    }
}

function Assert-SupportToolsFiles {
    param([string]$Root, $Files, [switch]$Exact)
    $seen = @{}
    foreach ($file in $Files) {
        $path = Resolve-SupportToolsContainedPath $Root $file.Path
        if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or (Get-Item -LiteralPath $path).Length -ne $file.Length -or (Get-SupportToolsSha256 $path) -ine $file.Hash) { throw "Missing or changed package file: $($file.Path)" }
        $seen[$file.Path.Replace('/', '\')] = $true
    }
    if ($Exact) {
        foreach ($item in Get-ChildItem -LiteralPath $Root -Recurse -Force -File) {
            $relative = $item.FullName.Substring($Root.TrimEnd('\').Length + 1)
            if (-not $seen.ContainsKey($relative)) { throw "Unexpected package file: $relative" }
        }
    }
}

function Expand-SupportToolsVerifiedArchive {
    param([string]$Archive, [string]$Destination, $Files)
    $allowed = @{}; $total = 0L
    foreach ($file in $Files) { $allowed[$file.Path.Replace('/', '\')] = $file; $total += [long]$file.Length }
    if ($total -gt 2GB) { throw 'Package expansion exceeds its bound.' }
    $zip = [IO.Compression.ZipFile]::OpenRead($Archive)
    try {
        if ($zip.Entries.Count -gt 20000) { throw 'Too many archive entries.' }
        $seen = @{}; $expanded = 0L
        foreach ($entry in $zip.Entries) {
            $relative = $entry.FullName.Replace('/', '\').TrimEnd('\')
            $target = Resolve-SupportToolsContainedPath $Destination $relative
            if (-not $entry.Name) { continue }
            if ($seen.ContainsKey($relative) -or -not $allowed.ContainsKey($relative) -or $entry.Length -ne $allowed[$relative].Length) { throw 'Archive does not match its file manifest.' }
            $seen[$relative] = $true; $expanded += $entry.Length
            if ($expanded -gt $total) { throw 'Archive expansion exceeds its manifest.' }
            $null = New-Item -ItemType Directory -Path ([IO.Path]::GetDirectoryName($target)) -Force
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $target, $false)
        }
        if ($seen.Count -ne $allowed.Count) { throw 'Archive is incomplete.' }
    } finally { $zip.Dispose() }
    Assert-SupportToolsFiles $Destination $Files -Exact
}

function Open-SupportToolsInstallationLease {
    param([string]$Root, [switch]$Exclusive)
    $path = Resolve-SupportToolsContainedPath $Root '.supporttools-update.lock'
    if ($Exclusive) { return [IO.File]::Open($path, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) }
    if (-not (Test-Path -LiteralPath $path)) {
        $create = [IO.File]::Open($path, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::Write, [IO.FileShare]::ReadWrite); $create.Dispose()
    }
    $lease = [IO.File]::Open($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    try {
        $transactions = Resolve-SupportToolsContainedPath $Root '.supporttools-updates'
        if (Test-Path -LiteralPath $transactions) {
            foreach ($pending in Get-ChildItem -LiteralPath $transactions -Directory) {
                if ((Test-Path -LiteralPath (Join-Path $pending.FullName 'pending.json')) -and -not (Test-Path -LiteralPath (Join-Path $pending.FullName 'complete.txt'))) { throw 'An interrupted update requires recovery before opening tools. See README_Updates.md.' }
            }
        }
        return $lease
    } catch { $lease.Dispose(); throw }
}

function Get-SupportToolsLatestRelease {
    param([string]$Source)
    $latest = Read-SupportToolsJson (Resolve-SupportToolsContainedPath $Source 'latest.json')
    if ($latest.Schema -ne 1 -or $latest.Version -notmatch '^\d+\.\d+\.\d+$' -or $latest.Build -notmatch '^[a-zA-Z0-9.-]+$') { throw 'Invalid release descriptor.' }
    $path = Resolve-SupportToolsContainedPath $Source $latest.Manifest
    if ((Get-SupportToolsSha256 $path) -ine $latest.ManifestHash) { throw 'Release manifest checksum failed.' }
    $manifest = Read-SupportToolsJson $path
    Test-SupportToolsFileManifest $manifest -Application
    if ($manifest.Build -cne $latest.Build -or $manifest.Version -cne $latest.Version) { throw 'Release identity mismatch.' }
    [pscustomobject]@{ Descriptor = $latest; Manifest = $manifest; ManifestPath = $path }
}

function Stop-SupportToolsInstalledAgent {
    # The AD Lockout Monitor Agent is a background component of this installation and has no window to close. It is stopped
    # before an update (it would otherwise block it for good) and the dashboard starts it again when it reopens. Only an Agent
    # whose command line points into THIS installation is stopped; tool windows and other installations are never touched.
    # The same goes for an idle warm standby process (Core\Standby-Host.ps1): it is waiting for a tool and has no window. Once it
    # has taken a tool its pipe is gone, and it is then a running tool window that is never stopped here.
    param([string]$Root)
    $stopped = 0
    $pipeNames = $null
    foreach ($process in @(Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe' OR Name = 'pwsh.exe'" -ErrorAction Stop)) {
        $line = [string]$process.CommandLine
        if ($process.ProcessId -eq $PID -or -not $line -or $line.IndexOf($Root, [StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
        $isAgent = $line -match 'ADLockoutMonitor_Agent\.ps1'
        $isIdleStandby = $false
        if ($line -match 'Standby-Host\.ps1' -and $line -match '-Pipe\s+"?(SupportTools\.Standby\.[0-9a-f]{32})') {
            if ($null -eq $pipeNames) { $pipeNames = @([IO.Directory]::GetFiles('\\.\pipe\') | ForEach-Object { [IO.Path]::GetFileName($_) }) }
            $isIdleStandby = $pipeNames -contains $Matches[1]
        }
        if ($isAgent -or $isIdleStandby) {
            Stop-Process -Id $process.ProcessId -Force -ErrorAction Stop
            Wait-Process -Id $process.ProcessId -Timeout 10 -ErrorAction SilentlyContinue
            $stopped++
        }
    }
    return $stopped
}

function Invoke-SupportToolsApplicationUpdate {
    param([string]$Root, [string]$Source, [string]$ExpectedBuild)
    $lease = $null; $work = $null; $journal = @(); $mutating = $false
    try {
        try { $lease = Open-SupportToolsInstallationLease $Root -Exclusive } catch { throw 'Close all Support Tools windows before updating. A tool is open or the installation folder is not writable.' }
        $transactionRoot = Resolve-SupportToolsContainedPath $Root '.supporttools-updates'
        if (Test-Path -LiteralPath $transactionRoot) {
            foreach ($pending in Get-ChildItem -LiteralPath $transactionRoot -Directory) {
                if ((Test-Path -LiteralPath (Join-Path $pending.FullName 'pending.json')) -and -not (Test-Path -LiteralPath (Join-Path $pending.FullName 'complete.txt'))) { throw "An interrupted update requires recovery: $($pending.FullName). See README_Updates.md." }
            }
        }
        $release = Get-SupportToolsLatestRelease $Source
        if ($release.Descriptor.Build -cne $ExpectedBuild) { throw 'The published release changed. Check for updates again.' }
        $oldPath = Resolve-SupportToolsContainedPath $Root 'release-files.json'
        $old = $null
        if (Test-Path -LiteralPath $oldPath) {
            $old = Read-SupportToolsJson $oldPath; Test-SupportToolsFileManifest $old -Application
            if ($old.Build -ceq $ExpectedBuild) { Assert-SupportToolsFiles $Root $old.Files; return 'Already current.' }
            if ([version]$release.Manifest.Version -le [version]$old.Version) { throw 'Release versions must increase. Downgrades and reused versions are not allowed.' }
            Assert-SupportToolsFiles $Root $old.Files
        }
        $null = Stop-SupportToolsInstalledAgent $Root
        # Old unversioned windows do not hold leases. Inspect local PowerShell processes as well.
        foreach ($process in Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe' OR Name = 'pwsh.exe'" -ErrorAction Stop) {
            if ($process.ProcessId -ne $PID -and $process.CommandLine -and $process.CommandLine.IndexOf($Root, [StringComparison]::OrdinalIgnoreCase) -ge 0) { throw 'Another PowerShell process is using this installation. Close it before updating.' }
        }
        $package = $release.Descriptor; $selectedFiles = @($release.Manifest.Files)
        if ($old -and $package.PSObject.Properties['Delta'] -and $package.Delta -and $package.Delta.BaseManifestHash -ieq (Get-SupportToolsSha256 $oldPath)) {
            $package = $package.Delta
            $selectedFiles = @($release.Manifest.Files | Where-Object { $package.Paths -contains $_.Path })
        }
        $work = Join-Path $transactionRoot ([guid]::NewGuid().ToString('N'))
        $stage = Join-Path $work 'stage'; $backup = Join-Path $work 'backup'
        $null = New-Item -ItemType Directory -Path $stage -Force
        $archive = Join-Path $work 'application.zip'
        Copy-Item -LiteralPath (Resolve-SupportToolsContainedPath $Source $package.Package) -Destination $archive
        if ((Get-SupportToolsSha256 $archive) -ine $package.PackageHash) { throw 'Application archive checksum failed.' }
        Expand-SupportToolsVerifiedArchive $archive $stage $selectedFiles
        # Complete the staged target from unchanged verified baseline files for a delta.
        foreach ($file in $release.Manifest.Files) {
            $target = Resolve-SupportToolsContainedPath $stage $file.Path
            if (-not (Test-Path -LiteralPath $target)) {
                $null = New-Item -ItemType Directory -Path (Split-Path $target) -Force
                Copy-Item -LiteralPath (Resolve-SupportToolsContainedPath $Root $file.Path) -Destination $target
            }
        }
        Assert-SupportToolsFiles $stage $release.Manifest.Files -Exact
        $paths = @($release.Manifest.Files.Path)
        if ($old) { $paths += @($old.Files.Path) }
        $paths += 'release-files.json'; $paths = @($paths | Sort-Object -Unique)
        # Preserve local files that collide with the initial adoption of a managed release.
        if (-not $old) {
            foreach ($file in $release.Manifest.Files) {
                $existing = Resolve-SupportToolsContainedPath $Root $file.Path
                if ((Test-Path -LiteralPath $existing) -and (Get-SupportToolsSha256 $existing) -ine $file.Hash) { throw "Unversioned local file differs from this release: $($file.Path). Use a fresh extracted installation or review it first." }
            }
        }
        foreach ($relative in $paths) {
            $target = Resolve-SupportToolsContainedPath $Root $relative
            $saved = Resolve-SupportToolsContainedPath $backup $relative
            $existed = Test-Path -LiteralPath $target -PathType Leaf
            if ($existed) { $null = New-Item -ItemType Directory -Path (Split-Path $saved) -Force; Copy-Item -LiteralPath $target -Destination $saved }
            $journal += [pscustomobject]@{ Path = $relative; Existed = [bool]$existed; Hash = $(if ($existed) { Get-SupportToolsSha256 $saved } else { $null }); Length = $(if ($existed) { (Get-Item -LiteralPath $saved).Length } else { 0 }) }
        }
        [IO.File]::WriteAllText((Join-Path $work 'pending.json'), ($journal | ConvertTo-Json -Depth 5), [Text.Encoding]::UTF8)
        $mutating = $true
        foreach ($entry in $journal) {
            $target = Resolve-SupportToolsContainedPath $Root $entry.Path
            $staged = Resolve-SupportToolsContainedPath $stage $entry.Path
            if ($entry.Path -eq 'release-files.json') { continue }
            if (Test-Path -LiteralPath $staged) { $null = New-Item -ItemType Directory -Path (Split-Path $target) -Force; Copy-Item -LiteralPath $staged -Destination $target -Force }
            elseif (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Force }
        }
        Copy-Item -LiteralPath $release.ManifestPath -Destination $oldPath -Force
        Assert-SupportToolsFiles $Root $release.Manifest.Files
        [IO.File]::WriteAllText((Join-Path $work 'complete.txt'), 'Update verified.', [Text.Encoding]::UTF8)
        $mutating = $false
        return "Updated to $($release.Manifest.Version). Backup: $backup"
    } catch {
        $failure = $_
        if ($mutating) {
            try {
                Restore-SupportToolsUpdateFiles $Root $work
            } catch { throw "Update failed and rollback needs manual recovery in $work. Original error: $($failure.Exception.Message). Recovery error: $($_.Exception.Message)" }
        }
        throw $failure
    } finally { if ($lease) { $lease.Dispose() } }
}

function Get-SupportToolsExecutionPolicyReport {
    $lines = @('Effective execution policy: ' + (Get-ExecutionPolicy))
    $lines += @(Get-ExecutionPolicy -List | ForEach-Object { '{0}={1}' -f $_.Scope, $_.ExecutionPolicy })
    $lines -join '; '
}

function Set-SupportToolsRemoteSignedPolicy {
    # Ensures the LocalMachine scope allows the locally installed, unsigned Support Tools scripts.
    # Explicitly authorized by the tool owner: changes only LocalMachine, and only when it is
    # Undefined, Restricted or AllSigned. More permissive values are left unchanged.
    $current = [string](Get-ExecutionPolicy -Scope LocalMachine)
    if ($current -notin @('Undefined', 'Restricted', 'AllSigned')) {
        return "Execution policy check: LocalMachine is $current; no change needed. " + (Get-SupportToolsExecutionPolicyReport)
    }
    $command = "try { Set-ExecutionPolicy -Scope LocalMachine -ExecutionPolicy RemoteSigned -Force -ErrorAction Stop } catch { if (`$_.FullyQualifiedErrorId -notlike 'ExecutionPolicyOverride*') { exit 1 } }; exit 0"
    try {
        $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
        if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
            # A more specific scope (Process or Group Policy) raises ExecutionPolicyOverride after applying the value.
            try { Set-ExecutionPolicy -Scope LocalMachine -ExecutionPolicy RemoteSigned -Force -ErrorAction Stop }
            catch { if ($_.FullyQualifiedErrorId -notlike 'ExecutionPolicyOverride*') { throw } }
        } else {
            # LocalMachine requires elevation: request it through UAC for this single command.
            $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
            $powershell = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
            $process = Start-Process -FilePath $powershell -ArgumentList @('-NoProfile', '-NonInteractive', '-EncodedCommand', $encoded) -Verb RunAs -WindowStyle Hidden -Wait -PassThru -ErrorAction Stop
            if ($process.ExitCode -ne 0) { throw "Elevated policy change exited with code $($process.ExitCode)." }
        }
    } catch {
        return "Execution policy check: LocalMachine is $current and could not be set to RemoteSigned ($($_.Exception.Message)). " + (Get-SupportToolsExecutionPolicyReport)
    }
    $updated = [string](Get-ExecutionPolicy -Scope LocalMachine)
    if ($updated -ne 'RemoteSigned') { return "Execution policy check: LocalMachine is still $updated after the change attempt. " + (Get-SupportToolsExecutionPolicyReport) }
    "Execution policy check: LocalMachine changed from $current to RemoteSigned. " + (Get-SupportToolsExecutionPolicyReport)
}

function Restore-SupportToolsUpdateFiles {
    param([string]$Root, [string]$Transaction)
    $document = Read-SupportToolsJson (Join-Path $Transaction 'pending.json')
    $journal = @($document)
    if ($journal.Count -eq 0 -or $journal.Count -gt 10001) { throw 'Invalid recovery journal.' }
    $backup = Join-Path $Transaction 'backup'; $seen = @{}
    foreach ($entry in $journal) {
        if ($seen.ContainsKey($entry.Path) -or $entry.Existed -isnot [bool] -or ($entry.Path -ne 'release-files.json' -and -not (Test-SupportToolsManagedPath $entry.Path))) { throw 'Recovery journal contains an unsafe file.' }
        $seen[$entry.Path] = $true
        $null = Resolve-SupportToolsContainedPath $Root $entry.Path
        if ($entry.Existed) {
            if ($entry.Hash -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Recovery journal is missing a backup hash.' }
            Assert-SupportToolsFiles $backup @($entry)
        }
    }
    foreach ($entry in $journal) {
        $target = Resolve-SupportToolsContainedPath $Root $entry.Path
        if ($entry.Existed) {
            $null = New-Item -ItemType Directory -Path (Split-Path $target) -Force
            Copy-Item -LiteralPath (Resolve-SupportToolsContainedPath $backup $entry.Path) -Destination $target -Force
        } elseif (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Force }
    }
    Assert-SupportToolsFiles $Root @($journal | Where-Object Existed)
    foreach ($entry in $journal | Where-Object { -not $_.Existed }) {
        if (Test-Path -LiteralPath (Resolve-SupportToolsContainedPath $Root $entry.Path)) { throw 'Recovery could not remove a newly introduced managed file.' }
    }
    [IO.File]::WriteAllText((Join-Path $Transaction 'complete.txt'), 'Backup restored and verified.', [Text.Encoding]::UTF8)
}

function Restore-SupportToolsUpdate {
    param([string]$Root, [ValidatePattern('^[a-fA-F0-9]{32}$')][string]$TransactionId)
    $lease = Open-SupportToolsInstallationLease $Root -Exclusive
    try {
        $transaction = Resolve-SupportToolsContainedPath $Root ('.supporttools-updates\' + $TransactionId)
        if (Test-Path -LiteralPath (Join-Path $transaction 'complete.txt')) { throw 'This transaction is already complete.' }
        Restore-SupportToolsUpdateFiles $Root $transaction
        'Backup restored and verified. Reopen the dashboard.'
    } finally { $lease.Dispose() }
}

function Get-SupportToolsPayload {
    param([string]$Root, [string]$Name, [switch]$ZipOnly, [switch]$VerifyOnly)
    $manifest = Read-SupportToolsJson (Resolve-SupportToolsContainedPath $Root 'payload-manifest.json')
    if ($manifest.Schema -ne 1) { throw 'Invalid payload manifest.' }
    $matches = @($manifest.Packages | Where-Object { $_.Name -ceq $Name })
    if ($matches.Count -ne 1) { throw "Package is not part of the approved release: $Name" }
    $package = $matches[0]
    Test-SupportToolsFileManifest ([pscustomobject]@{ Schema = 1; Files = $package.Files })
    $destination = Resolve-SupportToolsContainedPath $Root $package.Destination
    $archive = Resolve-SupportToolsContainedPath $Root $package.LocalArchive
    if ($package.Kind -eq 'Driver') {
        if ($package.Destination -cne ('CorePackages\Printer Drivers\' + $Name) -or $package.LocalArchive -cne ('CorePackages\Printer Driver Zips\' + $Name + '.zip')) { throw 'Invalid driver cache location.' }
    } elseif ($package.Name -notin @('ScreenConnect','Labzilla') -or $package.Destination -cne $package.Name) { throw 'Invalid vendor payload location.' }
    if ($VerifyOnly) { Assert-SupportToolsPayloadFiles $destination $package; return $destination }
    $guardPath = Resolve-SupportToolsContainedPath $Root ('.payload-' + (Get-SupportToolsSha256 (Join-Path $Root 'payload-manifest.json')).Substring(0,16) + '-' + ($Name -replace '[^a-zA-Z0-9]', '_') + '.lock')
    $guard = $null; $work = $null; $replacePrevious = $false
    $receiptPath = $null
    if ($package.Kind -eq 'Driver') { $receiptPath = Resolve-SupportToolsContainedPath $Root ('CorePackages\Driver Cache State\' + $Name + '.json') }
    try {
        try { $guard = [IO.File]::Open($guardPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) } catch { throw 'Package download is busy or this installation is not writable. Retry after the other download finishes.' }
        if (-not $ZipOnly -and (Test-Path -LiteralPath $destination)) {
            try {
                Assert-SupportToolsPayloadFiles $destination $package
            } catch {
                # Never silently overwrite an existing divergent package.
                if ($package.Kind -eq 'Driver') {
                    if (-not (Test-Path -LiteralPath $receiptPath)) { throw 'Local driver cache differs from its release manifest. Preserve/review the folder before downloading it again.' }
                    $previous = Read-SupportToolsJson $receiptPath
                    if ($previous.Name -cne $Name -or $previous.Version -ceq $package.Version -or $previous.Version -notmatch '^[A-Fa-f0-9]{64}$') { throw 'Local driver cache changed unexpectedly. Preserve/review it before downloading again.' }
                    Test-SupportToolsFileManifest $previous
                    Assert-SupportToolsFiles $destination $previous.Files -Exact
                    $replacePrevious = $true
                }
            }
            if ($package.Kind -eq 'Driver' -and -not $replacePrevious) { Write-SupportToolsDriverReceipt $receiptPath $package; return $destination }
            if ($package.Kind -ne 'Driver') {
                $allPresent = $true
                try { Assert-SupportToolsPayloadFiles $destination $package } catch { $allPresent = $false }
                if ($allPresent) { return $destination }
            }
        }
        if (-not (Test-Path -LiteralPath $archive) -or (Get-SupportToolsSha256 $archive) -ine $package.Hash) {
            $source = Get-SupportToolsPayloadSource $Root
            $null = New-Item -ItemType Directory -Path (Split-Path $archive) -Force
            $partial = $archive + '.' + [guid]::NewGuid().ToString('N') + '.partial'
            try {
                Copy-Item -LiteralPath (Resolve-SupportToolsContainedPath $source $package.Archive) -Destination $partial
                if ((Get-Item -LiteralPath $partial).Length -ne $package.Length -or (Get-SupportToolsSha256 $partial) -ine $package.Hash) { throw 'Downloaded payload checksum failed.' }
                Move-Item -LiteralPath $partial -Destination $archive -Force
            } finally { if (Test-Path -LiteralPath $partial) { Remove-Item -LiteralPath $partial -Force } }
        }
        if ($ZipOnly) { return $archive }
        $work = Resolve-SupportToolsContainedPath $Root ('.payload-stage-' + [guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $work
        $archiveFiles = $package.Files
        if ($package.Kind -eq 'Driver') {
            $archiveFiles = @($package.Files | ForEach-Object { [pscustomobject]@{ Path=($Name+'\'+$_.Path);Hash=$_.Hash;Length=$_.Length } })
        }
        Expand-SupportToolsVerifiedArchive $archive $work $archiveFiles
        if ($package.Kind -eq 'Driver') {
            $null = New-Item -ItemType Directory -Path (Split-Path $destination) -Force
            $expanded = Resolve-SupportToolsContainedPath $work $Name
            $history = $null
            if ($replacePrevious) {
                # A recorded previous official cache may be upgraded; preserve it for recovery.
                $history = Resolve-SupportToolsContainedPath $Root ('CorePackages\Driver Cache History\' + $Name + '\' + $previous.Version + '-' + [guid]::NewGuid().ToString('N'))
                $null = New-Item -ItemType Directory -Path (Split-Path $history) -Force
                Move-Item -LiteralPath $destination -Destination $history
            }
            try { Move-Item -LiteralPath $expanded -Destination $destination }
            catch { if ($history) { Move-Item -LiteralPath $history -Destination $destination }; throw }
            Write-SupportToolsDriverReceipt $receiptPath $package
        } else {
            # Vendor payload files are disjoint from application sources and local settings.
            foreach ($file in $package.Files) {
                if ([IO.Path]::GetExtension($file.Path) -in @('.ps1','.psm1') -or $file.Path -match '(?i)settings|config') { throw 'Vendor payload attempts to replace application sources or settings.' }
                $target = Resolve-SupportToolsContainedPath $destination $file.Path
                $null = New-Item -ItemType Directory -Path (Split-Path $target) -Force
                Copy-Item -LiteralPath (Resolve-SupportToolsContainedPath $work $file.Path) -Destination $target -Force
            }
            Assert-SupportToolsPayloadFiles $destination $package
        }
        return $destination
    } finally {
        if ($guard) { $guard.Dispose() }
        if ($work -and (Test-Path -LiteralPath $work)) { $safe = Resolve-SupportToolsContainedPath $Root ([IO.Path]::GetFileName($work)); Remove-Item -LiteralPath $safe -Recurse -Force }
    }
}

function Write-SupportToolsDriverReceipt {
    param([string]$Path, $Package)
    $null = New-Item -ItemType Directory -Path (Split-Path $Path) -Force
    $temporary = $Path + '.' + [guid]::NewGuid().ToString('N') + '.partial'
    try {
        $receipt = [ordered]@{ Schema=1; Name=$Package.Name; Version=$Package.Version; Files=$Package.Files }
        [IO.File]::WriteAllText($temporary, ($receipt | ConvertTo-Json -Depth 8), [Text.Encoding]::UTF8)
        Move-Item -LiteralPath $temporary -Destination $Path -Force
    } finally { if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force } }
}

function Assert-SupportToolsPayloadFiles {
    param([string]$Destination, $Package)
    Assert-SupportToolsFiles $Destination $Package.Files -Exact:($Package.Kind -eq 'Driver')
    if ($Package.Name -eq 'Labzilla') {
        $teraTermFiles = @($Package.Files | Where-Object { $_.Path -like 'teraterm\*' } | ForEach-Object { [pscustomobject]@{Path=$_.Path.Substring(9);Hash=$_.Hash;Length=$_.Length} })
        Assert-SupportToolsFiles (Join-Path $Destination 'teraterm') $teraTermFiles -Exact
    }
}

Export-ModuleMember -Function Get-SupportToolsAvailableVersion,Sync-SupportToolsRemoteFeed,Resolve-SupportToolsContainedPath,Get-SupportToolsSha256,Read-SupportToolsJson,Get-SupportToolsSource,Get-SupportToolsPayloadSource,Test-SupportToolsManagedPath,Test-SupportToolsFileManifest,Assert-SupportToolsFiles,Expand-SupportToolsVerifiedArchive,Open-SupportToolsInstallationLease,Get-SupportToolsLatestRelease,Invoke-SupportToolsApplicationUpdate,Get-SupportToolsPayload,Restore-SupportToolsUpdate
