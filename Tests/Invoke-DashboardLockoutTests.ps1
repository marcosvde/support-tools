#requires -Version 5.1
[CmdletBinding()]param()
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
$root = Split-Path -Parent $PSScriptRoot
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'Start-dashboard.ps1'), [ref]$null, [ref]$null)
$assignment = @($ast.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.AssignmentStatementAst] -and $_.Left.Extent.Text -match '\$xaml$' })[0]
. ([scriptblock]::Create($assignment.Extent.Text))
foreach ($name in 'Add-DashboardResultRow', 'Get-DashboardEnabledRuleIds', 'Get-DashboardLockoutAge', 'Get-DashboardLockoutDetail', 'Hide-DashboardLockoutCardIfEmpty', 'Complete-DashboardLockoutRow', 'Add-DashboardLockoutRow', 'Update-DashboardLockouts', 'Invoke-DashboardUnlockRead', 'Invoke-DashboardDirectUnlockRead', 'Get-DashboardLockoutItem', 'ConvertTo-DashboardLdapValue') {
    $function = $ast.Find({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name }, $true)
    . ([scriptblock]::Create($function.Extent.Text))
}
$script:count = 0
function Assert-Test($Value, $Message) { if (-not $Value) { throw $Message }; $script:count++ }

$window = [Windows.Markup.XamlReader]::Parse($xaml.OuterXml)
foreach ($n in 'LockoutCard', 'LockoutTitle', 'LockoutPanel', 'LockoutBadge', 'LockoutBadgeText', 'StatusText', 'ResultsPanel') { Set-Variable $n ($window.FindName($n)) }
$script:DashboardToolPaths = @{ LAPS = 'x'; ADTools = 'y' }
function Invoke-Tool { }
function Start-DashboardUnlock { param($Sam) $script:UnlockRequested = $Sam }
function Get-ADLockoutTier { param($DistinguishedName) if ($DistinguishedName -match 'OU=T2') { 'T2' } elseif ($DistinguishedName -match 'OU=T3') { 'T3' } else { 'Unknown' } }

$runtime = Join-Path $env:TEMP ('lockout-ui-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $runtime
$script:LockoutRuntimeRoot = $runtime
$script:UnlockedSams = @{}; $script:LockoutSignature = $null; $script:LockoutFirstRead = $true; $script:LockoutRows = @{}; $script:LockoutRendered = $false; $script:DashboardAnimate = $false; $script:MonitorRuleCache = @{ Stamp = ''; Ids = @{} }
function Write-Rules($Rules) { [IO.File]::WriteAllText((Join-Path $runtime 'config.json'), (@{ SchemaVersion = 1; MonitoringRules = @($Rules) } | ConvertTo-Json -Depth 4)) }
Write-Rules @(@{ RuleId = 'rule-1'; Enabled = $true })
function Write-State($Heartbeat, $Items) {
    [IO.File]::WriteAllText((Join-Path $runtime 'agent-health.json'), (@{ SchemaVersion = 1; Status = 'Healthy'; LastHeartbeatUtc = $Heartbeat.ToString('o') } | ConvertTo-Json))
    [IO.File]::WriteAllText((Join-Path $runtime 'current-lockouts.json'), (@{ SchemaVersion = 1; Items = @($Items) } | ConvertTo-Json -Depth 5))
}
function New-Item2($Sam, $Id) { @{ OccurrenceId = $Id; SamAccountName = $Sam; Name = "User $Sam"; LockoutUtc = [datetime]::UtcNow.AddMinutes(-5).ToString('o'); Tier = 'T2'; DistinguishedName = "CN=$Sam,OU=Botafogo,OU=BR,DC=x"; MatchedRuleIds = @('rule-1'); ObjectGuid = [guid]::NewGuid().ToString() } }
try {
    Write-State ([datetime]::UtcNow) @((New-Item2 'jsilva' 'a|1'), (New-Item2 'msouza' 'b|2'))
    Update-DashboardLockouts
    Assert-Test ($LockoutCard.Visibility -eq 'Visible') 'Locked accounts must show the alert card.'
    Assert-Test ($LockoutPanel.Children.Count -eq 2) 'Each locked account must have a row.'
    Assert-Test ($LockoutBadge.Visibility -eq 'Visible' -and $LockoutBadgeText.Text -eq '2') 'The monitor icon must show the lockout count.'
    Assert-Test ($StatusText.Text -notmatch 'New lockout') 'The first read must not announce existing lockouts as new.'
    $buttons = @($LockoutPanel.Children[0].Child.Children | Where-Object { $_ -is [Windows.Controls.StackPanel] } | ForEach-Object { $_.Children })
    Assert-Test ((@($buttons | ForEach-Object { $_.Content }) -contains 'UNLOCK')) 'Rows must offer UNLOCK.'
    $unlock = $buttons | Where-Object { $_.Content -eq 'UNLOCK' } | Select-Object -First 1
    Assert-Test ($unlock.Tag.Tool -eq 'Unlock' -and $unlock.Tag.Query) 'UNLOCK must carry the account name.'

    Write-State ([datetime]::UtcNow) @((New-Item2 'jsilva' 'a|1'), (New-Item2 'msouza' 'b|2'), (New-Item2 'newuser' 'c|3'))
    Update-DashboardLockouts
    Assert-Test ($StatusText.Text -eq 'New lockout: newuser') 'A new lockout must be announced.'
    Assert-Test ($LockoutBadgeText.Text -eq '3') 'The badge must follow the count.'

    $script:UnlockedSams['jsilva'] = [datetime]::UtcNow
    Update-DashboardLockouts
    Assert-Test ($LockoutPanel.Children.Count -eq 2) 'A just-unlocked account must disappear before the Agent refreshes.'

    Write-State ([datetime]::UtcNow.AddMinutes(-30)) @((New-Item2 'jsilva' 'a|1'))
    $script:UnlockedSams = @{}
    Update-DashboardLockouts
    Assert-Test ($LockoutCard.Visibility -eq 'Collapsed' -and $LockoutBadge.Visibility -eq 'Collapsed') 'A stopped Agent must not show stale lockouts.'

    # Respect the monitor: only accounts matched by an enabled rule, one row per account.
    $script:UnlockedSams = @{}; $script:LockoutRows = @{}; $script:LockoutRendered = $false; $LockoutPanel.Children.Clear()
    $outside = New-Item2 'outsider' 'o|1'; $outside.MatchedRuleIds = @('rule-other')
    $unmatched = New-Item2 'unmatched' 'o|2'; $unmatched.Remove('MatchedRuleIds')
    $dupA = New-Item2 'dup' 'd|1'; $dupB = New-Item2 'dup' 'd|2'; $dupB.ObjectGuid = $dupA.ObjectGuid; $dupA.LockoutUtc = [datetime]::UtcNow.AddMinutes(-20).ToString('o')
    Write-State ([datetime]::UtcNow) @((New-Item2 'inside' 'i|1'), $outside, $unmatched, $dupA, $dupB)
    Update-DashboardLockouts
    $titles = @($LockoutPanel.Children | ForEach-Object { $_.Child.Children[1].Children[0].Text })
    Assert-Test ($LockoutPanel.Children.Count -eq 2 -and ($titles -join '|') -match 'dup' -and ($titles -join '|') -match 'inside' -and ($titles -join '|') -notmatch 'outsider|unmatched') 'Only accounts matched by an enabled rule may be listed, one row per account.'
    Assert-Test ($LockoutBadgeText.Text -eq '2') 'The badge must count only the accounts of the enabled rules.'
    Write-Rules @(@{ RuleId = 'rule-1'; Enabled = $false })
    (Get-Item (Join-Path $runtime 'config.json')).LastWriteTimeUtc = [datetime]::UtcNow.AddSeconds(5)
    Update-DashboardLockouts
    Assert-Test ($LockoutPanel.Children.Count -eq 0 -and $LockoutCard.Visibility -eq 'Collapsed') 'A disabled rule must hide its accounts.'
    Write-Rules @(@{ RuleId = 'rule-1'; Enabled = $true }); (Get-Item (Join-Path $runtime 'config.json')).LastWriteTimeUtc = [datetime]::UtcNow.AddSeconds(10)

    # Animation: an unlocked row turns green with a check mark, stays briefly, then fades out and is removed; a new lockout slides in.
    $script:DashboardAnimate = $true; $script:LockoutRows = @{}; $script:LockoutRendered = $false; $script:UnlockedSams = @{}
    $LockoutPanel.Children.Clear()
    function Step-Dispatcher([double]$Seconds) { $end = [datetime]::UtcNow.AddSeconds($Seconds); while ([datetime]::UtcNow -lt $end) { [Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Action]{}, [Windows.Threading.DispatcherPriority]::ApplicationIdle); Start-Sleep -Milliseconds 40 } }
    Write-State ([datetime]::UtcNow) @((New-Item2 'ana' 'x|1'), (New-Item2 'bia' 'x|2'))
    Update-DashboardLockouts
    Assert-Test ($LockoutPanel.Children.Count -eq 2 -and $LockoutPanel.Children[0].Opacity -eq 1) 'Rows present at the first read must not animate in.'
    Write-State ([datetime]::UtcNow) @((New-Item2 'ana' 'x|1'), (New-Item2 'bia' 'x|2'), (New-Item2 'caio' 'x|3'))
    Update-DashboardLockouts
    Assert-Test ($LockoutPanel.Children.Count -eq 3 -and $LockoutPanel.Children[0].Opacity -eq 0) 'A new lockout must slide in on top.'
    Step-Dispatcher 0.7
    Write-State ([datetime]::UtcNow) @((New-Item2 'ana' 'x|1'), (New-Item2 'caio' 'x|3'))
    Update-DashboardLockouts
    $green = @($LockoutPanel.Children | Where-Object { $_.Tag.Detail.Text -eq 'Unlocked' })
    Assert-Test ($green.Count -eq 1 -and $green[0].Tag.Icon.Text -eq [string][char]0xE73E -and $LockoutPanel.Children.Count -eq 3) 'An unlocked row must show the success state before it disappears.'
    Assert-Test ($LockoutBadgeText.Text -eq '2') 'The badge must count only the still-locked accounts at once.'
    Step-Dispatcher 2.4
    Assert-Test ($LockoutPanel.Children.Count -eq 2) 'The unlocked row must be removed after its animation.'
    Write-State ([datetime]::UtcNow) @()
    Update-DashboardLockouts
    Step-Dispatcher 2.4
    Assert-Test ($LockoutCard.Visibility -eq 'Collapsed' -and $LockoutPanel.Children.Count -eq 0) 'The alert card must hide once the last row has faded out.'
    $script:DashboardAnimate = $false
    # Unlock worker with the directory layer replaced by recorders.
    $script:Calls = @(); $script:Audit = @(); $script:Locked = $true; $script:FailSet = $false
    function Import-Module { }
    function Connect-SupportToolsAdEnvironment { param($Profile, $Credential) [pscustomobject]@{ Server = 'dc01' } }
    function Disconnect-SupportToolsAdEnvironment { param($Context) }
    function Enter-SupportToolsAdContext { param($Profile, $Credential) [pscustomobject]@{ Server = 'dc01' } }
    function Exit-SupportToolsAdContext { param($Context) }
    function Write-ADLockoutUnlockAuditEntry { param($RuntimeRoot, $TargetSamAccountName, $TargetObjectGuid, $TargetDistinguishedName, $PerformedByAccount, $ConsoleUser, $Result, $ErrorMessage, $PostUnlockConfirmedUnlocked) $script:Audit += [pscustomobject]@{ Sam = $TargetSamAccountName; Result = $Result; Confirmed = $PostUnlockConfirmedUnlocked; By = $PerformedByAccount } }
    function Invoke-SupportToolsAdCommand {
        param($Context, $Command, $Parameters, $Credential)
        $script:Calls += $Command; if ($Command -eq 'Unlock-ADAccount') { $script:UsedCredential = $Credential }
        switch ($Command) {
            'Get-ADUser' { if ($Parameters.ContainsKey('LDAPFilter')) { return [pscustomobject]@{ DistinguishedName = 'CN=jsilva,OU=People,OU=T2,DC=x'; ObjectGUID = [guid]::NewGuid(); LockedOut = $true } } else { return [pscustomobject]@{ LockedOut = $script:Locked } } }
            'Unlock-ADAccount' { if ($script:FailSet) { throw 'Insufficient access rights' }; $script:Locked = $false }
        }
    }
    $ad2 = [pscredential]::new('ELCORP\AD2_tech', (ConvertTo-SecureString 'not-a-real-password' -AsPlainText -Force))
    $request = @{ Sam = 'jsilva'; SamFilter = 'jsilva'; Profile = $null; Credential = $null; Operator = 'ignored'; Ad2 = $ad2; Ad3 = $null; RuntimeRoot = $runtime; ModulePath = 'x'; ConsoleModulePath = 'y' }
    $result = Invoke-DashboardUnlockRead $request $null
    Assert-Test ($result.Success -and -not $result.Error) 'A verified unlock must succeed.'
    Assert-Test ($script:Calls -contains 'Unlock-ADAccount' -and $script:UsedCredential.UserName -eq 'ELCORP\AD2_tech') 'A T2 account must be unlocked with the AD2 credential.'
    Assert-Test ($script:Audit.Count -eq 1 -and $script:Audit[0].Result -eq 'Success' -and $script:Audit[0].By -eq 'ELCORP\AD2_tech' -and $script:Audit[0].Confirmed) 'A successful unlock must be audited with the operator.'
    $script:Locked = $true; $script:FailSet = $true; $script:Audit = @()
    $failed = Invoke-DashboardUnlockRead $request $null
    Assert-Test ((-not $failed.Success) -and $failed.Error -match 'Insufficient') 'A refused unlock must report the directory error.'
    Assert-Test ($script:Audit.Count -eq 1 -and $script:Audit[0].Result -eq 'Failed') 'A failed unlock must also be audited.'
    $script:FailSet = $false; $script:Locked = $true
    $noCredential = $request.Clone(); $noCredential.Ad2 = $null; $script:Calls = @()
    $missing = $false; try { Invoke-DashboardUnlockRead $noCredential $null | Out-Null } catch { $missing = $_.Exception.Message -match 'AD2' }
    Assert-Test ($missing -and $script:Calls -notcontains 'Unlock-ADAccount') 'Without the AD2 account the unlock must stop with a sign-in hint and no write.'
    function Invoke-SupportToolsAdCommand { param($Context, $Command, $Parameters) if ($Command -eq 'Get-ADUser') { if ($Parameters.ContainsKey('LDAPFilter')) { return @() } }; return $null }
    $threw = $false; try { Invoke-DashboardUnlockRead $request $null | Out-Null } catch { $threw = $true }
    Assert-Test $threw 'An unknown account must fail before any write.'
    # Direct route (no AD environment sign-in): item lookup from the Agent state, unlock through the Console's layer.
    Write-State ([datetime]::UtcNow) @((New-Item2 'jsilva' 'o1' | ForEach-Object { $_.ObjectGuid = [guid]::NewGuid().ToString(); $_ }))
    $item = Get-DashboardLockoutItem -Sam 'JSILVA'
    Assert-Test ($item -and $item.ObjectGuid -and $item.Tier -eq 'T2') 'A listed lockout must be found (case-insensitive) with its ObjectGuid and tier.'
    Assert-Test ($null -eq (Get-DashboardLockoutItem -Sam 'nobody')) 'An unlisted account must not be found.'
    $script:DirectCalls = @()
    function Get-ADLockoutPdc { param($PreferredServer) $script:DirectCalls += "pdc:$PreferredServer"; 'pdc01' }
    function Invoke-ADLockoutAccountUnlock { param($ObjectGuid, $Pdc, $Credential, $UnlockServer) $script:DirectCalls += "unlock:$ObjectGuid|$UnlockServer"; [pscustomobject]@{ UnlockSucceeded = $true; VerifiedUnlocked = $true; Server = $UnlockServer; Error = $null } }
    $script:Audit = @()
    $direct = @{ Sam = 'jsilva'; ObjectGuid = $item.ObjectGuid; DistinguishedName = $item.DistinguishedName; Credential = $ad2; DirectoryHint = 'dc-br'; RuntimeRoot = $runtime; ModuleRoot = 'x' }
    $r = Invoke-DashboardDirectUnlockRead $direct $null
    Assert-Test ($r.Success -and ($script:DirectCalls -contains "unlock:$($item.ObjectGuid)|dc-br") -and ($script:DirectCalls -contains 'pdc:dc-br')) 'The direct unlock must run on the preferred directory server without any AD environment session.'
    Assert-Test ($script:Audit.Count -eq 1 -and $script:Audit[0].Result -eq 'Success' -and $script:Audit[0].By -eq 'ELCORP\AD2_tech') 'The direct unlock must be audited with the administrative account.'
    function Invoke-ADLockoutAccountUnlock { param($ObjectGuid, $Pdc, $Credential, $UnlockServer) [pscustomobject]@{ UnlockSucceeded = $false; VerifiedUnlocked = $false; Server = $UnlockServer; Error = 'Unlock-ADAccount failed: Insufficient access rights' } }
    $script:Audit = @()
    $r = Invoke-DashboardDirectUnlockRead $direct $null
    Assert-Test ((-not $r.Success) -and $r.Error -match 'Insufficient' -and $script:Audit[0].Result -eq 'Failed') 'A refused direct unlock must report the error and be audited as failed.'
    # The search-result unlock runs in a background runspace that only has the modules it imports itself: every
# ADLockout* helper it calls must come from a module the worker imports (a missing Core import once broke the unlock).
$projectDir = Split-Path -Parent $PSScriptRoot
$dashboardAst = [Management.Automation.Language.Parser]::ParseFile((Join-Path $projectDir 'Start-dashboard.ps1'), [ref]$null, [ref]$null)
$workerAst = $dashboardAst.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-DashboardUnlockRead' }, $true)
$workerCommands = @($workerAst.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ -match '^[A-Za-z]+-ADLockout' } | Sort-Object -Unique)
$moduleDir = Join-Path $projectDir 'ADLockoutMonitor\Modules'
foreach ($commandName in $workerCommands) {
    $definedIn = Get-ChildItem -LiteralPath $moduleDir -Filter '*.psm1' | Where-Object { (Get-Content -LiteralPath $_.FullName -Raw) -match ('(?m)^\s*function ' + [regex]::Escape($commandName) + '\b') } | Select-Object -First 1
    $importedByConsole = $definedIn -and $definedIn.Name -eq 'ADLockoutMonitor.Console.psm1'
    $importedDirectly = $definedIn -and $workerAst.Extent.Text.Contains($definedIn.Name)
    Assert-Test ($importedByConsole -or $importedDirectly) "The search unlock worker must import the module that defines $commandName."
}
"PASS: $script:count lockout dashboard assertions; alert card, badge, new-lockout notice, stale Agent, unlock verification, refusal and audit."
}
finally {
    $window.Close()
    $safe = [IO.Path]::GetFullPath($runtime); if ($safe.StartsWith($env:TEMP, [StringComparison]::OrdinalIgnoreCase)) { Remove-Item -LiteralPath $safe -Recurse -Force }
}
