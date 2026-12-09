# Static diagnostics for the whole code base. Run it before every release (the offline test suite and the
# publish workflow do): it fails on problems that have already hurt in the field and reports warnings for risky patterns.
#   Checks: syntax of every script, Import-Module / Join-Path file references exist, every referenced file is shipped
#   by the release manifest rules, internal functions that are called are defined somewhere, exported functions exist,
#   and the code rules of Core\KnownIssues.txt.
[CmdletBinding()]
param([string]$Root, [switch]$Quiet)
$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($Root)) { $Root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path) }
Import-Module (Join-Path $Root 'Core\SupportTools.Distribution.psm1') -Force
Import-Module (Join-Path $Root 'Core\SupportTools.KnownIssues.psm1') -Force
$findings = New-Object System.Collections.Generic.List[object]
function Add-Finding([string]$Severity, [string]$Rule, [string]$File, [int]$Line, [string]$Message) {
    $findings.Add([pscustomobject]@{ Severity = $Severity; Rule = $Rule; File = $File; Line = $Line; Message = $Message })
}
$skip = '(^|\\)(Tests|Docs|output|tmp|\.git|\.claude|\.codex|\.agents|CorePackages|Printer Drivers|teraterm)(\\|$)'
$files = @(Get-ChildItem -LiteralPath $Root -Recurse -File | Where-Object { $_.Extension -in '.ps1', '.psm1' -and $_.FullName.Substring($Root.Length + 1) -notmatch $skip })
$relative = @{}; foreach ($f in $files) { $relative[$f.FullName] = $f.FullName.Substring($Root.Length + 1) }

# 1. syntax + AST inventory
$asts = @{}; $defined = @{}; $legacy = '\\(PrinterManagement|GlobalProtect|ScreenConnect|Labzilla|EmployeePortal|RemoveApps|NetworkDrives|ADTools|LAPSLookup)\\'
foreach ($f in $files) {
    $errors = $null; $tokens = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errors)
    foreach ($e in @($errors)) { Add-Finding 'Error' 'syntax' $relative[$f.FullName] $e.Extent.StartLineNumber $e.Message }
    if ($ast) {
        $asts[$f.FullName] = $ast
        foreach ($fn in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)) { $defined[$fn.Name.ToLowerInvariant()] = $true }
    }
}

# 2. referenced files exist and are shipped; 3. internal commands are defined; 4. exports exist
$internal = '^[A-Za-z]+-(SupportTools|ADLockout|Dashboard)\w*$'
$builtinAllowed = @('Get-SupportToolsSession')   # defined in a module loaded at run time by name
foreach ($f in $files) {
    $ast = $asts[$f.FullName]; if (-not $ast) { continue }
    $rel = $relative[$f.FullName]; $text = [IO.File]::ReadAllText($f.FullName)
    foreach ($m in [regex]::Matches($text, "'((?:Core|ADLockoutMonitor|ADTools|LAPSLookup|Tools)\\[^'`"\r\n]+\.(?:psm1|ps1|json|cs))'")) {
        $target = $m.Groups[1].Value
        $line = ($text.Substring(0, $m.Index) -split "`n").Count
        $base = Split-Path -Parent $f.FullName
        $exists = (Test-Path -LiteralPath (Join-Path $Root $target)) -or (Test-Path -LiteralPath (Join-Path $base $target))
        if (-not $exists) { if ($m.Value -notmatch '\*') { Add-Finding 'Error' 'missing-file' $rel $line "Referenced file '$target' does not exist." } }
        elseif (-not (Test-SupportToolsManagedPath $target) -and $target -notmatch 'Tests\\') { Add-Finding 'Error' 'not-shipped' $rel $line "'$target' is referenced but the release rules do not ship it (Test-SupportToolsManagedPath)." }
    }
    foreach ($command in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true)) {
        $name = $command.GetCommandName(); if (-not $name -or $name -notmatch $internal) { continue }
        if (-not $defined.ContainsKey($name.ToLowerInvariant()) -and $name -notin $builtinAllowed) { Add-Finding 'Error' 'undefined-function' $rel $command.Extent.StartLineNumber "'$name' is called but defined nowhere in the code base." }
    }
    foreach ($export in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Export-ModuleMember' }, $true)) {
        $functionNames = @($export.CommandElements | Select-Object -Skip 1 | Where-Object { $_ -is [Management.Automation.Language.StringConstantExpressionAst] -and $_.Value -match '^[A-Za-z]+-\w+$' } | ForEach-Object { $_.Value })
        foreach ($exported in $functionNames) {
            if (-not $defined.ContainsKey($exported.ToLowerInvariant())) { Add-Finding 'Error' 'export-missing' $rel $export.Extent.StartLineNumber "Export-ModuleMember lists '$exported' which is not defined." }
        }
    }
}

# 5. catalog code rules
$catalog = Get-SupportToolsKnownIssueCatalog -Path (Join-Path $Root 'Core\KnownIssues.txt')
foreach ($issue in @($catalog.RuntimeIssues)) { try { [void][regex]::new($issue.Pattern) } catch { Add-Finding 'Error' 'catalog' 'Core\KnownIssues.txt' 0 "Invalid pattern for '$($issue.Id)'." } }
foreach ($rule in @($catalog.CodeRules)) {
    $filters = @($rule.FileFilter -split ';')
    foreach ($f in $files) {
        if (-not ($filters | Where-Object { $f.Name -like $_ })) { continue }
        if ($legacy -and $relative[$f.FullName] -match $legacy -and $rule.Severity -ne 'Error') { continue }
        $lineNumber = 0
        foreach ($line in [IO.File]::ReadAllLines($f.FullName)) {
            $lineNumber++
            if ($line.TrimStart().StartsWith('#')) { continue }
            if ($line -match $rule.Pattern) { Add-Finding $rule.Severity $rule.Id $relative[$f.FullName] $lineNumber "$($rule.Title). $($rule.Why) $($rule.Fix)" }
        }
    }
}

if (-not $Quiet) {
    foreach ($item in ($findings | Sort-Object Severity, File, Line)) { '{0,-7} {1,-24} {2}:{3}  {4}' -f $item.Severity, $item.Rule, $item.File, $item.Line, $item.Message }
    $errorCount = @($findings | Where-Object Severity -eq 'Error').Count
    "Code diagnostics: $($files.Count) scripts, $errorCount error(s), $(@($findings | Where-Object Severity -eq 'Warning').Count) warning(s)."
}
if (@($findings | Where-Object Severity -eq 'Error').Count -gt 0) { $global:LASTEXITCODE = 1; exit 1 }
$global:LASTEXITCODE = 0
