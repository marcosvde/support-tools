#requires -Version 5.1
[CmdletBinding()]param()
# Directory search speed-ups: the reusable AD context (no new jump-server session per search) and the one-trip batch read.
# Everything runs against fakes inside the module scope: no network, no domain controller, no real jump server.
$ErrorActionPreference = 'Stop'
$projectDir = Split-Path -Parent $PSScriptRoot
$script:count = 0
function Assert-Test([bool]$Condition, [string]$Message) { $script:count++; if (-not $Condition) { throw "FAIL: $Message" } }

Import-Module (Join-Path $projectDir 'Core\SupportTools.JumpServer.psm1') -Force
$module = Get-Module SupportTools.JumpServer
Assert-Test ($null -ne $module) 'JumpServer module imported'
foreach ($name in 'Enter-SupportToolsAdContext', 'Exit-SupportToolsAdContext', 'Register-SupportToolsAdContext', 'Clear-SupportToolsAdContextCache', 'Invoke-SupportToolsAdCommandBatch') {
    Assert-Test ($null -ne (Get-Command $name -ErrorAction SilentlyContinue)) "$name is exported"
}

# Fake connect inside the module scope: counts connections and hands out a fake healthy session.
$null = & $module {
    $script:FakeConnects = 0
    function script:Connect-SupportToolsAdEnvironment {
        param($Profile, [pscredential]$Credential)
        $script:FakeConnects++
        [pscustomobject]@{ Profile = $Profile; Credential = $Credential; Session = [pscustomobject]@{ State = 'Opened'; Availability = 'Available'; Id = $script:FakeConnects }; Server = 'dc.test'; Domain = 'test' }
    }
}
function Get-FakeConnects { & $module { $script:FakeConnects } }

$securePassword = ConvertTo-SecureString 'not-a-real-secret' -AsPlainText -Force
$credentialA = New-Object pscredential('userA', $securePassword)
$credentialB = New-Object pscredential('userB', $securePassword)
$profile = [pscustomobject]@{ Name = 'TestEnv'; JumpServer = 'jump.test'; DomainController = 'dc.test' }

Clear-SupportToolsAdContextCache

# 1. Sequential use opens ONE session.
$first = Enter-SupportToolsAdContext -Profile $profile -Credential $credentialA
Assert-Test ((Get-FakeConnects) -eq 1) 'first use connects once'
Assert-Test ([bool]$first.CacheKey) 'first context is cached'
Exit-SupportToolsAdContext $first
Assert-Test ($null -ne $first.Session) 'a cached context stays open after Exit'
$second = Enter-SupportToolsAdContext -Profile $profile -Credential $credentialA
Assert-Test ((Get-FakeConnects) -eq 1) 'second use reuses the session (no new connection)'
Assert-Test ([object]::ReferenceEquals($first, $second)) 'second use gets the same context'

# 2. A context in use is never shared: the concurrent caller gets a private one that is closed on Exit.
$private = Enter-SupportToolsAdContext -Profile $profile -Credential $credentialA
Assert-Test ((Get-FakeConnects) -eq 2) 'concurrent use opens a private session'
Assert-Test (-not [object]::ReferenceEquals($second, $private)) 'concurrent caller does not share the busy context'
Assert-Test (-not $private.CacheKey) 'private context is not cached'
Exit-SupportToolsAdContext $private
Assert-Test ($null -eq $private.Session) 'private context is closed on Exit'
Exit-SupportToolsAdContext $second
Assert-Test ($null -ne $second.Session) 'cached context survives the private one'

# 3. Different credentials never share a context.
$other = Enter-SupportToolsAdContext -Profile $profile -Credential $credentialB
Assert-Test ((Get-FakeConnects) -eq 3) 'another account gets its own session'
Assert-Test (-not [object]::ReferenceEquals($second, $other)) 'contexts are keyed by account'
Exit-SupportToolsAdContext $other

# 4. A broken session is dropped and replaced.
$third = Enter-SupportToolsAdContext -Profile $profile -Credential $credentialA
$third.Session.State = 'Broken'
Exit-SupportToolsAdContext $third
Assert-Test ($null -eq $third.Session) 'unhealthy context is closed when given back'
$fourth = Enter-SupportToolsAdContext -Profile $profile -Credential $credentialA
Assert-Test ((Get-FakeConnects) -eq 4) 'a new session replaces the broken one'
$fourth | Add-Member -NotePropertyName Broken -NotePropertyValue $true -Force
Exit-SupportToolsAdContext $fourth
Assert-Test ($null -eq $fourth.Session) 'a context flagged Broken is closed and dropped'
$fifth = Enter-SupportToolsAdContext -Profile $profile -Credential $credentialA
Assert-Test ((Get-FakeConnects) -eq 5) 'a context flagged Broken is not reused'
Exit-SupportToolsAdContext $fifth

# 5. Idle contexts expire.
$null = & $module { $script:AdContextIdleMinutes = -1 }
$expired = Enter-SupportToolsAdContext -Profile $profile -Credential $credentialA
Assert-Test ((Get-FakeConnects) -eq 6) 'an idle-expired context is replaced'
Assert-Test ($null -eq $fifth.Session) 'the expired context was closed'
Exit-SupportToolsAdContext $expired
$null = & $module { $script:AdContextIdleMinutes = 15 }

# 6. Cache survives module re-import (background runspaces re-import it with -Force).
Import-Module (Join-Path $projectDir 'Core\SupportTools.JumpServer.psm1') -Force
$module = Get-Module SupportTools.JumpServer
$before = $expired
$null = & $module {
    $script:FakeConnects = 100
    function script:Connect-SupportToolsAdEnvironment { param($Profile, [pscredential]$Credential) $script:FakeConnects++; [pscustomobject]@{ Profile = $Profile; Credential = $Credential; Session = [pscustomobject]@{ State = 'Opened'; Availability = 'Available' }; Server = 'dc.test'; Domain = 'test' } }
}
$after = Enter-SupportToolsAdContext -Profile $profile -Credential $credentialA
Assert-Test ([object]::ReferenceEquals($before, $after)) 'the cached context is found again after a module re-import'
Assert-Test ((Get-FakeConnects) -eq 100) 'no connection after a module re-import'
Exit-SupportToolsAdContext $after

# 7. Clear closes idle contexts, and a busy one is closed when its caller gives it back.
$busy = Enter-SupportToolsAdContext -Profile $profile -Credential $credentialA
Clear-SupportToolsAdContextCache
Assert-Test ($null -ne $busy.Session) 'clear does not close a context that is in use'
Exit-SupportToolsAdContext $busy
Assert-Test ($null -eq $busy.Session) 'a context cleared while in use is closed when returned'
$idle = Enter-SupportToolsAdContext -Profile $profile -Credential $credentialA
Exit-SupportToolsAdContext $idle
Clear-SupportToolsAdContextCache
Assert-Test ($null -eq $idle.Session) 'clear closes idle contexts'

# 8. The sign-in context registered by the dashboard is reused without a new connection.
$signIn = & $module { param($p, $c) Connect-SupportToolsAdEnvironment -Profile $p -Credential $c } $profile $credentialA
$connectsAfterSignIn = Get-FakeConnects
Assert-Test ((Register-SupportToolsAdContext -Context $signIn -Credential $credentialA) -eq $true) 'sign-in context registered'
$reused = Enter-SupportToolsAdContext -Profile $profile -Credential $credentialA
Assert-Test ([object]::ReferenceEquals($signIn, $reused)) 'first search after sign-in reuses the sign-in session'
Assert-Test ((Get-FakeConnects) -eq $connectsAfterSignIn) 'no connection for the first search after sign-in'
Exit-SupportToolsAdContext $reused
Clear-SupportToolsAdContextCache

# 9. A failed connect leaves no half-open slot behind.
$null = & $module { function script:Connect-SupportToolsAdEnvironment { param($Profile, [pscredential]$Credential) throw 'cannot connect (test)' } }
$failed = $false
try { $null = Enter-SupportToolsAdContext -Profile $profile -Credential $credentialA } catch { $failed = $_.Exception.Message -match 'cannot connect' }
Assert-Test $failed 'a failed connect surfaces its error'
$null = & $module { function script:Connect-SupportToolsAdEnvironment { param($Profile, [pscredential]$Credential) [pscustomobject]@{ Profile = $Profile; Credential = $Credential; Session = $null; Server = 'dc.test'; Domain = 'test' } } }
$recovered = Enter-SupportToolsAdContext -Profile $profile -Credential $credentialA
Assert-Test ([bool]$recovered.CacheKey) 'the next attempt after a failed connect is cached normally'
Exit-SupportToolsAdContext $recovered
Clear-SupportToolsAdContextCache

# 10. Concurrent callers across real runspaces: nobody shares a busy context and every session is closed in the end.
$pool = [runspacefactory]::CreateRunspacePool(1, 6); $pool.Open()
$jobs = @()
$modulePath = Join-Path $projectDir 'Core\SupportTools.JumpServer.psm1'
foreach ($i in 1..6) {
    $ps = [powershell]::Create(); $ps.RunspacePool = $pool
    $null = $ps.AddScript({
        param($ModulePath, $Profile, $Credential)
        Import-Module $ModulePath -Force
        $m = Get-Module SupportTools.JumpServer
        & $m { function script:Connect-SupportToolsAdEnvironment { param($Profile, [pscredential]$Credential) [pscustomobject]@{ Profile = $Profile; Credential = $Credential; Session = [pscustomobject]@{ State = 'Opened'; Availability = 'Available' }; Server = 'dc.test'; Domain = 'test' } } }
        $context = Enter-SupportToolsAdContext -Profile $Profile -Credential $Credential
        Start-Sleep -Milliseconds 150
        $result = [pscustomobject]@{ Context = $context; Cached = [bool]$context.CacheKey }
        Exit-SupportToolsAdContext $context
        $result
    }).AddArgument($modulePath).AddArgument($profile).AddArgument($credentialA)
    $jobs += [pscustomobject]@{ Shell = $ps; Handle = $ps.BeginInvoke() }
}
$results = foreach ($job in $jobs) { $job.Shell.EndInvoke($job.Handle); $job.Shell.Dispose() }
$pool.Close(); $pool.Dispose()
$cachedOnes = @($results | Where-Object { $_.Cached })
Assert-Test ($cachedOnes.Count -le 1) 'at most one concurrent caller holds the cached context'
$sessionsStillOpen = @($results | Where-Object { -not $_.Cached -and $null -ne $_.Context.Session })
Assert-Test ($sessionsStillOpen.Count -eq 0) 'every private session is closed'
Clear-SupportToolsAdContextCache

# 11. Batch read: one call, ordered answers, server and credential injected, NotFound tolerated only when asked.
$null = & $module {
    $script:BatchCalls = New-Object System.Collections.ArrayList
    function script:Get-ADComputer {
        [CmdletBinding()] param($Identity, $Properties, $Server, $Credential, $LDAPFilter, $ResultSetSize)
        $null = $script:BatchCalls.Add(@{ Command = 'Get-ADComputer'; Server = $Server; HasCredential = ($null -ne $Credential); EAP = $ErrorActionPreference })
        if ($Identity -eq 'missing') {
            $record = New-Object System.Management.Automation.ErrorRecord((New-Object System.Exception 'not found'), 'ADIdentityNotFoundException', 'ObjectNotFound', $Identity)
            $PSCmdlet.ThrowTerminatingError($record)
        }
        if ($Identity -eq 'denied') { throw 'access denied' }
        [pscustomobject]@{ Name = "PC-$Identity" }
    }
    function script:Get-ADUser {
        [CmdletBinding()] param($Identity, $Properties, $Server, $Credential)
        $null = $script:BatchCalls.Add(@{ Command = 'Get-ADUser'; Server = $Server; HasCredential = ($null -ne $Credential) })
        [pscustomobject]@{ SamAccountName = "U-$Identity" }
    }
}
$direct = [pscustomobject]@{ Profile = $profile; Credential = $credentialA; Session = $null; Server = 'dc.direct'; Domain = 'test' }
$answers = Invoke-SupportToolsAdCommandBatch -Context $direct -Requests @(
    [pscustomobject]@{ Command = 'Get-ADComputer'; Parameters = @{ Identity = 'one' } },
    [pscustomobject]@{ Command = 'Get-ADUser'; Parameters = @{ Identity = 'one' } })
Assert-Test ($answers.Count -eq 2) 'batch returns one answer per request'
Assert-Test ($answers[0][0].Name -eq 'PC-one' -and $answers[1][0].SamAccountName -eq 'U-one') 'batch answers keep the request order'
$calls = & $module { $script:BatchCalls }
Assert-Test (@($calls | Where-Object { $_.Server -eq 'dc.direct' -and $_.HasCredential }).Count -eq 2) 'batch injects the server and credential'
Assert-Test ($calls[0].EAP -eq 'Stop') 'batch reads fail loudly (ErrorAction Stop)'

$tolerated = Invoke-SupportToolsAdCommandBatch -Context $direct -Requests @(
    [pscustomobject]@{ Command = 'Get-ADComputer'; TolerateNotFound = $true; Parameters = @{ Identity = 'missing' } },
    [pscustomobject]@{ Command = 'Get-ADUser'; TolerateNotFound = $true; Parameters = @{ Identity = 'two' } })
Assert-Test (@($tolerated[0]).Count -eq 0) 'an unknown computer is an empty answer when tolerated'
Assert-Test ($tolerated[1][0].SamAccountName -eq 'U-two') 'the user answer is still returned after a tolerated miss'

$threw = $false
try { $null = Invoke-SupportToolsAdCommandBatch -Context $direct -Requests @([pscustomobject]@{ Command = 'Get-ADComputer'; Parameters = @{ Identity = 'missing' } }) } catch { $threw = $true }
Assert-Test $threw 'an unknown identity still fails when not tolerated'
$threw = $false
try { $null = Invoke-SupportToolsAdCommandBatch -Context $direct -Requests @([pscustomobject]@{ Command = 'Get-ADComputer'; TolerateNotFound = $true; Parameters = @{ Identity = 'denied' } }) } catch { $threw = $_.Exception.Message -match 'access denied' }
Assert-Test $threw 'other errors are never swallowed by TolerateNotFound'
$threw = $false
try { $null = Invoke-SupportToolsAdCommandBatch -Context $direct -Requests @([pscustomobject]@{ Command = 'Remove-ADUser'; Parameters = @{ Identity = 'x' } }) } catch { $threw = $_.Exception.Message -match 'Unsupported' }
Assert-Test $threw 'batch refuses commands outside the read allow-list'
foreach ($writeCommand in 'Unlock-ADAccount', 'Set-ADObject') {
    $threw = $false
    try { $null = Invoke-SupportToolsAdCommandBatch -Context $direct -Requests @([pscustomobject]@{ Command = $writeCommand; Parameters = @{ Identity = 'x' } }) } catch { $threw = $_.Exception.Message -match 'read-only' }
    Assert-Test $threw "batch refuses the write command $writeCommand before anything runs"
}

# 12. The dashboard search worker: one batch round trip, mapped rows, and one retry on a stale cached session.
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $projectDir 'Start-dashboard.ps1'), [ref]$null, [ref]$null)
$workerAst = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-DashboardSearchRead' }, $true)
Assert-Test ($null -ne $workerAst) 'search worker found in the dashboard'
function Import-Module { }
. ([scriptblock]::Create($workerAst.Extent.Text))
$script:Enters = 0; $script:Exits = New-Object System.Collections.ArrayList; $script:Batches = 0; $script:FailFirst = $false
function Enter-SupportToolsAdContext { param($Profile, $Credential) $script:Enters++; [pscustomobject]@{ Id = $script:Enters; CacheKey = 'k'; Session = [pscustomobject]@{}; Server = 'dc' } }
function Exit-SupportToolsAdContext { param($Context) $null = $script:Exits.Add($Context) }
function Disconnect-SupportToolsAdEnvironment { param($Context) }
function Invoke-SupportToolsAdCommandBatch {
    param($Context, $Requests)
    $script:Batches++
    if ($script:FailFirst -and $script:Batches -eq 1) { throw 'session is broken (test)' }
    $computers = @([pscustomobject]@{ Name = 'PC1'; OperatingSystem = 'Windows 11'; Enabled = $true; DistinguishedName = 'CN=PC1,OU=T2,OU=Computers,DC=x' })
    $users = @([pscustomobject]@{ SamAccountName = 'jsilva'; DisplayName = 'J Silva'; Enabled = $true; LockedOut = $true; mail = 'j@x'; Department = 'IT'; DistinguishedName = 'CN=J,OU=People,OU=T2,DC=x' })
    return , @($computers, $users)
}
$searchRequest = @{ Query = 'jsilva'; Profile = $profile; Credential = $credentialA; ModulePath = 'x' }
$found = Invoke-DashboardSearchRead $searchRequest $null
Assert-Test ($script:Batches -eq 1 -and $script:Enters -eq 1) 'one search = one context and one batch round trip'
Assert-Test ($found.Computers[0].Name -eq 'PC1' -and $found.Users[0].Sam -eq 'jsilva' -and $found.Users[0].Locked) 'search rows are mapped from the batch answers'
Assert-Test ($script:Exits.Count -eq 1) 'the context is given back after the search'
$script:Batches = 0; $script:Enters = 0; $script:Exits.Clear(); $script:FailFirst = $true
$retried = Invoke-DashboardSearchRead $searchRequest $null
Assert-Test ($script:Batches -eq 2 -and $script:Enters -eq 2) 'a stale cached session is replaced and the read retried once'
Assert-Test ($retried.Users[0].Sam -eq 'jsilva') 'the retry returns the results'
Assert-Test ($script:Exits.Count -eq 2 -and $script:Exits[0].Broken) 'the stale context is flagged broken when given back'
function Enter-SupportToolsAdContext { param($Profile, $Credential) $script:Enters++; [pscustomobject]@{ CacheKey = $null; Session = $null; Server = 'dc' } }
$script:Batches = 0; $script:FailFirst = $true
$threw = $false; try { $null = Invoke-DashboardSearchRead $searchRequest $null } catch { $threw = $_.Exception.Message -match 'broken' }
Assert-Test ($threw -and $script:Batches -eq 1) 'a private or direct context is not retried: its error surfaces'

Write-Output "AdSearch tests passed: $script:count assertions"
