[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $projectRoot 'Modules\ADLockoutMonitor.Core.psm1') -Force
Import-Module (Join-Path $projectRoot 'Modules\ADLockoutMonitor.Persistence.psm1') -Force
Import-Module (Join-Path $projectRoot 'Modules\ADLockoutMonitor.Ad.psm1') -Force
Import-Module (Join-Path $projectRoot 'Modules\ADLockoutMonitor.Notifications.psm1') -Force
Import-Module (Join-Path $projectRoot 'Modules\ADLockoutMonitor.Console.psm1') -Force

$script:Passed = 0
$script:Failed = 0
function Assert-Equal {
    param($Actual, $Expected, [string]$Message)
    if ($Actual -ceq $Expected) { $script:Passed++; return }
    $script:Failed++
    throw "Assertion failed: $Message Expected '$Expected'; actual '$Actual'."
}
function Assert-True {
    param([bool]$Condition, [string]$Message)
    if ($Condition) { $script:Passed++; return }
    $script:Failed++
    throw "Assertion failed: $Message"
}
function Assert-Throws {
    param([scriptblock]$ScriptBlock, [string]$Message)
    try { & $ScriptBlock } catch { $script:Passed++; return }
    $script:Failed++
    throw "Expected throw: $Message"
}

try {
    $healthOutput = & {
        $tokens = $null
        $parseErrors = $null
        $agentAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $projectRoot 'ADLockoutMonitor_Agent.ps1'), [ref]$tokens, [ref]$parseErrors)
        if ($parseErrors.Count) { throw ($parseErrors -join "`n") }
        foreach ($definition in $agentAst.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -in @('Write-AgentHealth', 'Set-AgentCycleStage')
        }, $true)) {
            . ([scriptblock]::Create($definition.Extent.Text))
        }
        $RuntimeRoot = $projectRoot
        $script:AgentVersion = 'test'
        $script:LastLifecycleFailureKey = $null
        $script:CycleProgress = $null
        $probe = @{ Lines = New-Object System.Collections.Generic.List[object]; Health = New-Object System.Collections.Generic.List[object]; Events = New-Object System.Collections.Generic.List[object] }
        function Test-Path { return ($probe.Health.Count -gt 0) }
        function Read-OnlyJsonDocument { param($Path) $probe.Health[$probe.Health.Count - 1] | ConvertTo-Json -Depth 20 | ConvertFrom-Json }
        function Write-AtomicJsonDocument { param($Path, $InputObject) $probe.Health.Add(($InputObject | ConvertTo-Json -Depth 20 | ConvertFrom-Json)) }
        function Write-AgentLifecycleLog { param($Event, $Message, $Data) $probe.Events.Add([pscustomobject]@{ Event=$Event; Data=$Data }) }
        function Write-Host { param($Object, $ForegroundColor) $probe.Lines.Add([pscustomobject]@{ Text=$Object; Color=$ForegroundColor }) }
        Write-AgentHealth -Status Starting -Message 'Preparing monitoring.'
        Write-AgentHealth -Status Healthy -Message 'Monitoring completed.' -Pdc 'pdc.example.invalid' -CycleSucceeded $true
        Set-AgentCycleStage -Stage 'Discovering PDC'
        Set-AgentCycleStage -Stage 'Resolving OU scopes'
        Write-AgentHealth -Status Degraded -Message 'Configuration is missing.'
        return $probe
    }
    Assert-Equal $healthOutput.Lines.Count 3 'Agent displays one console status line for every health update'
    Assert-True ($healthOutput.Lines[0].Text -match '^\[\d{2}:\d{2}:\d{2}\] Starting \| Preparing monitoring\.$') 'Startup output includes local time, status and message without an empty PDC label'
    Assert-Equal $healthOutput.Lines[0].Color 'Cyan' 'Starting console status uses the Riverside color'
    Assert-True ($healthOutput.Lines[1].Text -match 'Healthy \| PDC: pdc\.example\.invalid \| Monitoring completed\.$') 'Healthy output includes the observed PDC and message'
    Assert-Equal $healthOutput.Lines[1].Color 'Green' 'Healthy console status uses the Riverside color'
    Assert-True ($healthOutput.Lines[2].Text -match 'Degraded \| Configuration is missing\.$') 'Degraded output makes the failure visible'
    Assert-Equal $healthOutput.Lines[2].Color 'Yellow' 'Degraded console status uses the Riverside color'
    Assert-Equal $healthOutput.Health[1].Pdc 'pdc.example.invalid' 'Persisted health retains its PDC'
    Assert-Equal $healthOutput.Health[2].LastHeartbeatUtc $healthOutput.Health[1].LastHeartbeatUtc 'Progress does not advance the completed heartbeat'
    Assert-Equal $healthOutput.Health[3].LastSuccessfulCycleUtc $healthOutput.Health[1].LastSuccessfulCycleUtc 'Progress preserves the last successful cycle'
    Assert-Equal $healthOutput.Health[3].CycleInProgress.StartedUtc $healthOutput.Health[2].CycleInProgress.StartedUtc 'Stage changes do not reset the cycle deadline'
    Assert-Equal $healthOutput.Health[3].CycleInProgress.Stage 'Resolving OU scopes' 'Progress identifies the current stage'
    Assert-True ($null -eq $healthOutput.Health[4].PSObject.Properties['CycleInProgress']) 'A failed cycle clears the progress marker'
    Assert-Equal $healthOutput.Health[4].LastError 'Configuration is missing.' 'Persisted health retains its failure detail'
    $timingEvent = @($healthOutput.Events | Where-Object Event -eq 'CycleTiming')[0]
    Assert-Equal (($timingEvent.Data.StageMilliseconds.Keys) -join ',') 'Discovering PDC,Resolving OU scopes' 'Completed cycle logs the measured stages'

    Assert-True ($null -ne (Get-Command Start-ADLockoutMonitorAgentTaskWithUac -Module ADLockoutMonitor.Console -ErrorAction SilentlyContinue)) 'UAC task starter is exported for the Console UI'

    $taskPresentation = & (Get-Module ADLockoutMonitor.Console) {
        function Get-ScheduledTask {
            param($TaskName, $TaskPath)
            if ($TaskPath -ne '\EssilorLuxotticaTools\') { throw "Unexpected task path: $TaskPath" }
            return [pscustomobject]@{ State='Ready' }
        }
        Get-ADLockoutAgentTaskStatus -AgentIsStale $true
        function Get-ScheduledTask { return [pscustomobject]@{ State='Running' } }
        Get-ADLockoutAgentTaskStatus -AgentIsStale $true
        Get-ADLockoutAgentTaskStatus -AgentIsStale $false
        function Get-ScheduledTask { return [pscustomobject]@{ State='Disabled' } }
        Get-ADLockoutAgentTaskStatus -AgentIsStale $true
        function Get-ScheduledTask { throw [System.UnauthorizedAccessException]::new('Access denied') }
        Get-ADLockoutAgentTaskStatus -AgentIsStale $true
        Get-ADLockoutAgentTaskStatus -AgentIsStale $false
        function Get-ScheduledTask { return [pscustomobject]@{ State='Ready' } }
        Get-ADLockoutAgentTaskStatus -AgentIsStale $false
    }
    $known = & (Get-Module ADLockoutMonitor.Console) {
        function Get-ScheduledTask { throw 'Get-ScheduledTask must not run when the state is already known.' }
        Get-ADLockoutAgentTaskStatus -AgentIsStale $true -KnownState 'Running'
        Get-ADLockoutAgentTaskStatus -AgentIsStale $false -KnownState 'Ready'
        Get-ADLockoutAgentTaskStatus -AgentIsStale $true -KnownError 'Access denied'
    }
    Assert-Equal $known[0].Action 'Restart' 'Known Running state with stale heartbeat offers restart without a new query'
    Assert-Equal $known[1].Action 'Start' 'Known Ready state offers start without a new query'
    Assert-True (-not $known[2].Found -and $known[2].Action -eq 'Unavailable') 'Known task query error keeps the inaccessible-task presentation'
    Assert-Equal $taskPresentation[0].Action 'Start' 'Ready task offers start'
    Assert-True $taskPresentation[0].ShowAction 'Stopped monitoring has a visible action'
    Assert-Equal $taskPresentation[1].Action 'Restart' 'Running task with stale heartbeat offers restart'
    Assert-True $taskPresentation[1].ShowAction 'Stale running task has a visible action'
    Assert-True (-not $taskPresentation[2].ShowAction) 'Current running monitoring hides recovery action'
    Assert-Equal $taskPresentation[3].Action 'Disabled' 'Disabled task requires authorized enablement'
    Assert-True (-not $taskPresentation[3].ShowAction) 'Disabled task does not offer a start it cannot perform'
    Assert-True $taskPresentation[4].ShowAction 'Stale task lookup failure offers a start attempt'
    Assert-True (-not $taskPresentation[4].CanStart) 'Access failure never claims task is startable'
    Assert-Equal $taskPresentation[4].Error 'Access denied' 'Task access error is retained for display'
    Assert-True (-not $taskPresentation[5].ShowAction) 'Fresh heartbeat suppresses recovery button when task lookup fails'
    Assert-True ($taskPresentation[6].Action -eq 'Start' -and $taskPresentation[6].ShowAction) 'A confirmed ready task offers start even with a fresh heartbeat'

    $taskProbe = [pscustomobject]@{ State='Running'; Starts=0; Stops=0; RejectStop=$false }
    & (Get-Module ADLockoutMonitor.Console) {
        param($Probe)
        function Get-ScheduledTask { return [pscustomobject]@{ State=$Probe.State } }
        function Stop-ScheduledTask {
            param($TaskName, $TaskPath)
            if ($TaskPath -ne '\EssilorLuxotticaTools\') { throw "Unexpected task path: $TaskPath" }
            if ($Probe.RejectStop) { throw 'Stop access denied' }
            $Probe.Stops++; $Probe.State='Ready'
        }
        function Start-ScheduledTask {
            param($TaskName, $TaskPath)
            if ($TaskPath -ne '\EssilorLuxotticaTools\') { throw "Unexpected task path: $TaskPath" }
            $Probe.Starts++
        }
        Start-ADLockoutMonitorAgentTask -Restart
        $Probe.State='Running'; $Probe.RejectStop=$true
        try { Start-ADLockoutMonitorAgentTask -Restart } catch { }
    } $taskProbe
    Assert-Equal $taskProbe.Stops 1 'Restart stops the existing running task once'
    Assert-Equal $taskProbe.Starts 1 'Restart starts only after successful stop; denied stop never starts'

    $uacProbe = [pscustomobject]@{ ExitCode=0; ArgumentList=$null; Verb=$null }
    & (Get-Module ADLockoutMonitor.Console) {
        param($Probe)
        function Start-Process {
            param([string]$FilePath, [string[]]$ArgumentList, [string]$Verb, [switch]$Wait, [switch]$PassThru, [string]$ErrorAction)
            $Probe.ArgumentList = $ArgumentList -join ' '
            $Probe.Verb = $Verb
            return [pscustomobject]@{ ExitCode=$Probe.ExitCode }
        }
        Start-ADLockoutMonitorAgentTaskWithUac -TaskName 'ADLockoutMonitor-Agent'
    } $uacProbe
    Assert-Equal $uacProbe.Verb 'RunAs' 'Access-denied fallback requests native Windows UAC elevation'
    Assert-True ($uacProbe.ArgumentList -match '-EncodedCommand') 'Elevated helper uses an encoded, non-interactive command'
    $encodedUacCommand = [regex]::Match($uacProbe.ArgumentList, '-EncodedCommand\s+([^\s]+)').Groups[1].Value
    $decodedUacCommand = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($encodedUacCommand))
    Assert-True ($decodedUacCommand -match "Start-ScheduledTask -TaskName 'ADLockoutMonitor-Agent' -TaskPath '\\EssilorLuxotticaTools\\'") 'Elevated helper starts only the requested existing task'
    Assert-True ($decodedUacCommand -notmatch 'Get-Credential|ConvertTo-SecureString|Password') 'Elevated helper never reads or persists credentials'
    $uacProbe.ArgumentList = $null
    & (Get-Module ADLockoutMonitor.Console) {
        param($Probe)
        function Start-Process {
            param([string]$FilePath, [string[]]$ArgumentList, [string]$Verb, [switch]$Wait, [switch]$PassThru, [string]$ErrorAction)
            $Probe.ArgumentList = $ArgumentList -join ' '
            return [pscustomobject]@{ ExitCode=0 }
        }
        Start-ADLockoutMonitorAgentTaskWithUac -Restart
    } $uacProbe
    $restartCommand = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String([regex]::Match($uacProbe.ArgumentList, '-EncodedCommand\s+([^\s]+)').Groups[1].Value))
    Assert-True ($restartCommand -match 'Stop-ScheduledTask' -and $restartCommand -match 'Start-ScheduledTask') 'Elevated restart stops and starts the existing task'
    $uacFailure = & (Get-Module ADLockoutMonitor.Console) {
        param($Probe)
        function Start-Process { return [pscustomobject]@{ ExitCode=1 } }
        try { Start-ADLockoutMonitorAgentTaskWithUac; 'Unexpected success' } catch { $_.Exception.Message }
    } ([pscustomobject]@{ ExitCode=1 })
    Assert-True ($uacFailure -match 'exit code 1') 'Elevated helper reports unsuccessful task start'
    $uacCancelled = & (Get-Module ADLockoutMonitor.Console) {
        function Start-Process { throw 'The operation was canceled by the user.' }
        try { Start-ADLockoutMonitorAgentTaskWithUac; 'Unexpected success' } catch { $_.Exception.Message }
    }
    Assert-True ($uacCancelled -match 'approval was cancelled') 'Cancelling UAC is reported without changing task state'

    $discoveryResults = & (Get-Module ADLockoutMonitor.Ad) {
        function Import-ADLockoutActiveDirectoryModule {}
        $script:discoveryCalls = New-Object System.Collections.Generic.List[string]
        function Get-ADDomain {
            param([string]$Server)
            $script:discoveryCalls.Add([string]$Server)
            switch ($Server) {
                'known-pdc.example.com' { return [pscustomobject]@{ PDCEmulator='current-pdc.example.com' } }
                'preferred-offline.example.com' { throw 'Preferred server unavailable.' }
                'example.com' { return [pscustomobject]@{ PDCEmulator='current-pdc.example.com' } }
                'unavailable.example' { throw 'Domain unavailable.' }
                'empty.example' { return [pscustomobject]@{ PDCEmulator='' } }
                default {
                    if (-not $Server) { return [pscustomobject]@{ PDCEmulator='default-pdc.example.com' } }
                    throw "Unexpected server: $Server"
                }
            }
        }
        $preferred = Get-ADLockoutPdc -PreferredServer ' known-pdc.example.com ' -DomainDnsName ' example.com '
        $preferredCalls = @($script:discoveryCalls); $script:discoveryCalls.Clear()
        $fallback = Get-ADLockoutPdc -PreferredServer 'preferred-offline.example.com' -DomainDnsName 'example.com'
        $fallbackCalls = @($script:discoveryCalls); $script:discoveryCalls.Clear()
        try { Get-ADLockoutPdc -DomainDnsName 'unavailable.example'; 'Unexpected success' }
        catch { 'Unavailable domain failed' }
        $failedDomainCalls = @($script:discoveryCalls); $script:discoveryCalls.Clear()
        try { Get-ADLockoutPdc -DomainDnsName 'empty.example'; 'Unexpected success' }
        catch { 'Empty PDC failed' }
        $script:discoveryCalls.Clear()
        $default = Get-ADLockoutPdc -DomainDnsName ''
        [pscustomobject]@{ Preferred=$preferred; PreferredCalls=$preferredCalls; Fallback=$fallback; FallbackCalls=$fallbackCalls; FailedDomain='Unavailable domain failed'; FailedDomainCalls=@($failedDomainCalls); EmptyPdc='Empty PDC failed'; Default=$default; DefaultCalls=@($script:discoveryCalls) }
    }
    Assert-Equal $discoveryResults.Preferred 'current-pdc.example.com' 'The last known domain controller is used to rediscover the current PDC'
    Assert-Equal ($discoveryResults.PreferredCalls -join ',') 'known-pdc.example.com' 'Preferred server is queried first'
    Assert-Equal $discoveryResults.PreferredCalls.Count 1 'A successful preferred-server query avoids domain locator discovery'
    Assert-Equal $discoveryResults.Fallback 'current-pdc.example.com' 'Domain-based discovery recovers when the preferred server is unavailable'
    Assert-Equal ($discoveryResults.FallbackCalls -join ',') 'preferred-offline.example.com,example.com' 'Fallback order is preferred DC then explicit DNS domain'
    Assert-Equal $discoveryResults.FailedDomain 'Unavailable domain failed' 'Unavailable domain is not treated as successful discovery'
    Assert-Equal $discoveryResults.FailedDomainCalls.Count 1 'A known but unavailable domain does not trigger slow implicit discovery'
    Assert-Equal $discoveryResults.EmptyPdc 'Empty PDC failed' 'Missing PDC remains an error'
    Assert-Equal $discoveryResults.Default 'default-pdc.example.com' 'Default discovery remains available when no server or domain is known'
    Assert-Equal $discoveryResults.DefaultCalls.Count 1 'Default discovery is only used when no explicit server is available'

    Assert-Equal (Get-ADLockoutTier 'CN=User,OU=T2,OU=Users,DC=example,DC=com') 'T2' 'Exact T2 component'
    Assert-Equal (Get-ADLockoutTier 'CN=User,OU=T3,OU=Users,DC=example,DC=com') 'T3' 'Exact T3 component'
    Assert-Equal (Get-ADLockoutTier 'CN=User,OU=Tier T2,OU=Users,DC=example,DC=com') 'Unknown' 'Substring is not T2'
    Assert-Equal (Get-ADLockoutTier 'CN=Smith\, Jane,OU=T2,DC=example,DC=com') 'T2' 'Escaped comma does not split RDN'
    Assert-Equal (Get-ADLockoutTier 'CN=User,OU=T2,OU=T3,DC=example,DC=com') 'Unknown' 'Ambiguous tiers remain Unknown'

    $guid = [guid]'f5d4be38-2c4d-4a76-a3e0-21cfbf4d0ad1'
    $rawTime = [datetime]::UtcNow.AddMinutes(-1).ToFileTimeUtc()
    $occurrence = New-LockoutOccurrence -ObjectGuid $guid -RawLockoutTime $rawTime -SamAccountName 'jsmith' -DistinguishedName 'CN=User,OU=T3,DC=example,DC=com'
    Assert-Equal $occurrence.OccurrenceId ("$($guid.ToString().ToLowerInvariant())|$rawTime") 'Occurrence identity preserves raw lockout time'
    Assert-Equal $occurrence.Tier 'T3' 'Occurrence tier'
    Assert-True ([datetime]$occurrence.LockoutUtc -is [datetime]) 'Normalized UTC persisted separately'
    $snapshot = ConvertTo-ADLockoutSnapshot -DirectoryUsers @([pscustomobject]@{ ObjectGUID=$guid; LockoutTime=$rawTime; SamAccountName='jsmith'; DistinguishedName='CN=User,OU=T3,DC=example,DC=com' }) -MatchedScopeIds @('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa')
    Assert-Equal @($snapshot).Count 1 'Synthetic PDC result converts to an occurrence'
    Assert-Equal @($snapshot)[0].MatchedScopeIds[0] 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa' 'Scope identity retained in snapshot'
    Assert-Throws { Get-PdcAccountLockoutState -Pdc 'invalid.example.test' -ObjectGuid 'not-a-guid' } 'Known-account reconciliation requires immutable GUID identity'
    Assert-Equal (Get-LockoutStateReconciliationDecision -PresentInCurrentScopeSnapshot $false -KnownAccountState ([pscustomobject]@{ QuerySucceeded=$true; IsLockedOut=$true })) 'RetainActiveOutsideCurrentScope' 'Moved but locked account is not resolved from scope absence'
    Assert-Equal (Get-LockoutStateReconciliationDecision -PresentInCurrentScopeSnapshot $false -KnownAccountState ([pscustomobject]@{ QuerySucceeded=$true; IsLockedOut=$false })) 'Resolve' 'Direct PDC unlocked state resolves a prior current incident'
    Assert-Equal (Get-LockoutStateReconciliationDecision -PresentInCurrentScopeSnapshot $false -KnownAccountState ([pscustomobject]@{ QuerySucceeded=$false; IsLockedOut=$null })) 'RetainUnconfirmed' 'PDC account-state failure retains a known incident'
    Assert-Equal (Get-LockoutStateReconciliationDecision -PresentInCurrentScopeSnapshot $false -KnownAccountState ([pscustomobject]@{ QuerySucceeded=$false; IsLockedOut=$null })) 'RetainUnconfirmed' 'Unconfirmed reconciliation is available to drive degraded Agent health'

    $scopeCa = [pscustomobject]@{ ScopeId='11111111-1111-1111-1111-111111111111'; Name='CA'; DistinguishedName='OU=CA,OU=AMERICAS,OU=T2,OU=EL,DC=example,DC=com'; DisplayPath='EL / T2 / AMERICAS / CA' }
    $scopeRiverside = [pscustomobject]@{ ScopeId='22222222-2222-2222-2222-222222222222'; Name='RIVERSIDE'; DistinguishedName='OU=RIVERSIDE,OU=CA,OU=AMERICAS,OU=T2,OU=EL,DC=example,DC=com'; DisplayPath='EL / T2 / AMERICAS / CA / RIVERSIDE' }
    $scopeOttawa = [pscustomobject]@{ ScopeId='33333333-3333-3333-3333-333333333333'; Name='OTTAWA'; DistinguishedName='OU=OTTAWA,OU=RIVERSIDE,OU=CA,OU=AMERICAS,OU=T2,OU=EL,DC=example,DC=com'; DisplayPath='EL / T2 / AMERICAS / CA / RIVERSIDE / OTTAWA' }
    $scopeLondon = [pscustomobject]@{ ScopeId='44444444-4444-4444-4444-444444444444'; Name='LONDON'; DistinguishedName='OU=LONDON,OU=RIVERSIDE,OU=CA,OU=AMERICAS,OU=T2,OU=EL,DC=example,DC=com'; DisplayPath='EL / T2 / AMERICAS / CA / RIVERSIDE / LONDON' }
    $scopeT3Ottawa = [pscustomobject]@{ ScopeId='55555555-5555-5555-5555-555555555555'; Name='OTTAWA'; DistinguishedName='OU=OTTAWA,OU=RIVERSIDE,OU=CA,OU=AMERICAS,OU=T3,OU=EL,DC=example,DC=com'; DisplayPath='EL / T3 / AMERICAS / CA / RIVERSIDE / OTTAWA' }
    $scopeSlr = [pscustomobject]@{ ScopeId='66666666-6666-6666-6666-666666666666'; Name='SLR'; DistinguishedName='OU=SLR,OU=CA,OU=AMERICAS,OU=T2,OU=EL,DC=example,DC=com'; DisplayPath='EL / T2 / AMERICAS / CA / SLR' }
    Assert-True (Test-ADLockoutDistinguishedNameSubtree -RootDistinguishedName $scopeCa.DistinguishedName -CandidateDistinguishedName $scopeOttawa.DistinguishedName) 'Parent scope matches a descendant user subtree'
    Assert-True (Test-ADLockoutDistinguishedNameSubtree -RootDistinguishedName $scopeRiverside.DistinguishedName -CandidateDistinguishedName $scopeOttawa.DistinguishedName) 'Entity scope matches descendant location'
    Assert-True (-not (Test-ADLockoutDistinguishedNameSubtree -RootDistinguishedName $scopeOttawa.DistinguishedName -CandidateDistinguishedName $scopeLondon.DistinguishedName)) 'Location scope does not match sibling location'
    Assert-True (Test-ADLockoutDistinguishedNameSubtree -RootDistinguishedName $scopeCa.DistinguishedName.ToLowerInvariant() -CandidateDistinguishedName $scopeOttawa.DistinguishedName.ToUpperInvariant()) 'DN subtree matching is case insensitive'
    Assert-True (-not (Test-ADLockoutDistinguishedNameSubtree -RootDistinguishedName $scopeOttawa.DistinguishedName -CandidateDistinguishedName 'OU=OTTAWA,OU=UNRELATED,OU=T2,OU=EL,DC=example,DC=com')) 'Similarly named unrelated OU does not match'
    Assert-Equal @(Get-CanonicalMonitoringScopes -Scopes @($scopeCa, $scopeRiverside, $scopeOttawa)).Count 1 'Parent plus descendants collapse to parent coverage'
    Assert-Equal @(Get-CanonicalMonitoringScopes -Scopes @($scopeCa, $scopeRiverside, $scopeOttawa))[0].ScopeId $scopeCa.ScopeId 'Canonical scope persistence retains the selected OU objectGUID'
    Assert-Equal @(Get-CanonicalMonitoringScopes -Scopes @($scopeRiverside, $scopeOttawa, $scopeLondon)).Count 1 'Entity plus sibling descendants collapse to entity coverage'
    Assert-Equal @(Get-CanonicalMonitoringScopes -Scopes @($scopeOttawa, $scopeLondon)).Count 2 'Sibling child scopes remain separate'
    Assert-Equal @(Get-CanonicalMonitoringScopes -Scopes @($scopeOttawa, $scopeOttawa)).Count 1 'Duplicate scope selection normalizes'
    Assert-Equal @(Get-CanonicalMonitoringScopes -Scopes @($scopeOttawa, $scopeT3Ottawa)).Count 2 'T2 and T3 branches remain distinct'
    Assert-Equal (Get-ADLockoutScopeDisplayPath -DistinguishedName $scopeOttawa.DistinguishedName) 'EL / T2 / AMERICAS / CA / RIVERSIDE / OTTAWA' 'Scope display path is derived from real DN components'
    Assert-Equal (Get-ADLockoutParentDistinguishedName -DistinguishedName 'OU=Foo\, Bar,OU=RIVERSIDE,OU=T2,DC=example,DC=com') 'OU=RIVERSIDE,OU=T2,DC=example,DC=com' 'Escaped comma does not break parent DN derivation'
    Assert-Equal (Get-ADLockoutTier -DistinguishedName 'OU=T3,OU=T2,OU=EL,DC=example,DC=com') 'Unknown' 'Ambiguous tier root remains Unknown'
    $searchCandidates = @($scopeRiverside, $scopeOttawa, $scopeLondon, $scopeT3Ottawa)
    Assert-Equal @(Find-ADLockoutScopeCandidates -Candidates $searchCandidates -SearchText 'Riverside').Count 4 'Search maps only actual enumerated candidates with matching hierarchy'
    Assert-Equal @(Find-ADLockoutScopeCandidates -Candidates $searchCandidates -SearchText 'NotPresent').Count 0 'Search does not fabricate an OU'
    $workingCoverage = @()
    $workingCoverage = @(Add-ADLockoutMonitoringScopeCoverage -ExistingScopes $workingCoverage -Scope $scopeRiverside)
    Assert-Equal $workingCoverage.Count 1 'Adding first scope creates one selected coverage root'
    Assert-Equal @(Add-ADLockoutMonitoringScopeCoverage -ExistingScopes $null -Scope $scopeRiverside).Count 1 'Empty dialog coverage represented as null safely accepts its first selected scope'
    $workingCoverage = @(Add-ADLockoutMonitoringScopeCoverage -ExistingScopes $workingCoverage -Scope $scopeSlr)
    Assert-Equal $workingCoverage.Count 2 'Adding an unrelated second scope retains both coverage roots'
    $workingCoverage = @(Add-ADLockoutMonitoringScopeCoverage -ExistingScopes $workingCoverage -Scope $scopeRiverside)
    Assert-Equal $workingCoverage.Count 2 'Adding a duplicate scope does not duplicate coverage'
    $workingCoverage = @(Add-ADLockoutMonitoringScopeCoverage -ExistingScopes $workingCoverage -Scope $scopeOttawa)
    Assert-Equal $workingCoverage.Count 2 'Adding a descendant under a selected parent does not add coverage'
    $childCoverage = @($scopeOttawa, $scopeLondon)
    $childCoverage = @(Add-ADLockoutMonitoringScopeCoverage -ExistingScopes $childCoverage -Scope $scopeRiverside)
    Assert-Equal $childCoverage.Count 1 'Adding a parent collapses selected descendant siblings'
    Assert-Equal $childCoverage[0].ScopeId $scopeRiverside.ScopeId 'Parent becomes the canonical selected coverage root'
    $remainingCoverage = @(Remove-ADLockoutMonitoringScopeCoverage -ExistingScopes $workingCoverage -ScopeId $scopeSlr.ScopeId.ToUpperInvariant())
    Assert-Equal $remainingCoverage.Count 1 'Removing a selected root removes only that root'
    Assert-Equal $remainingCoverage[0].ScopeId $scopeRiverside.ScopeId 'Removing sibling coverage retains the intended root'
    $editorDraft = @(Copy-ADLockoutMonitoringScopes -Scopes $workingCoverage)
    $browserWorkingCopy = @(Copy-ADLockoutMonitoringScopes -Scopes $editorDraft)
    $browserWorkingCopy = @(Remove-ADLockoutMonitoringScopeCoverage -ExistingScopes $browserWorkingCopy -ScopeId $scopeSlr.ScopeId)
    Assert-Equal $editorDraft.Count 2 'Cancel-style browser changes do not mutate the Rule Editor draft'
    $appliedDraft = @(Copy-ADLockoutMonitoringScopes -Scopes $browserWorkingCopy)
    Assert-Equal $appliedDraft.Count 1 'Apply-style conversion commits all selected coverage roots to the Rule Editor draft'
    Assert-Equal @(Copy-ADLockoutMonitoringScopes -Scopes $editorDraft).Count 2 'Reopening from a Rule Editor draft restores all selected coverage roots'
    $duplicateT2Root = [pscustomobject]@{ ScopeId=$scopeCa.ScopeId; Name='T2'; DistinguishedName='OU=T2,OU=EL,DC=example,DC=com'; Tier='T2'; DisplayPath='EL / T2'; IsTierRoot=$true }
    $t3Root = [pscustomobject]@{ ScopeId=$scopeT3Ottawa.ScopeId; Name='T3'; DistinguishedName='OU=T3,OU=EL,DC=example,DC=com'; Tier='T3'; DisplayPath='EL / T3'; IsTierRoot=$true }
    Assert-Equal @(Get-UniqueADLockoutScopeNodes -Scopes @($duplicateT2Root, $duplicateT2Root, $t3Root)).Count 2 'Repeated hierarchy results are deduplicated by objectGUID while T2 and T3 remain distinct'
    $operationalBrowseRoot = [pscustomobject]@{ ScopeId='77777777-7777-7777-7777-777777777777'; Name='EL'; DistinguishedName='OU=EL,DC=example,DC=com'; DisplayPath='EL' }
    $qualificationBrowseRoot = [pscustomobject]@{ ScopeId='88888888-8888-8888-8888-888888888888'; Name='EL_QUALIF'; DistinguishedName='OU=EL_QUALIF,DC=example,DC=com'; DisplayPath='EL_QUALIF' }
    $operationalTierRoot = [pscustomobject]@{ ScopeId='99999999-9999-9999-9999-999999999999'; Name='T2'; DistinguishedName='OU=T2,OU=EL,DC=example,DC=com'; Tier='T2'; DisplayPath='EL / T2'; IsTierRoot=$true }
    $qualificationTierRoot = [pscustomobject]@{ ScopeId='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'; Name='T2'; DistinguishedName='OU=T2,OU=EL_QUALIF,DC=example,DC=com'; Tier='T2'; DisplayPath='EL_QUALIF / T2'; IsTierRoot=$true }
    Assert-Equal @(Get-ADLockoutScopesWithinBrowseRoots -ScopeCandidates @($operationalTierRoot, $qualificationTierRoot) -BrowseRoots @($operationalBrowseRoot)).Count 1 'Configured operational browse root includes only its real descendant tiers'
    Assert-Equal @(Get-ADLockoutScopesWithinBrowseRoots -ScopeCandidates @($operationalTierRoot, $qualificationTierRoot) -BrowseRoots @($operationalBrowseRoot))[0].ScopeId $operationalTierRoot.ScopeId 'Configured root leaves qualification hierarchy out of the normal picker'
    Assert-Equal @(Get-ADLockoutScopesWithinBrowseRoots -ScopeCandidates @($operationalTierRoot, $qualificationTierRoot) -BrowseRoots @($operationalBrowseRoot, $qualificationBrowseRoot)).Count 2 'A second approved root can be enabled without a code change'

    Assert-Equal (ConvertTo-NormalizedEmailDestination '  Admin@Example.COM ') 'admin@example.com' 'Email normalization'
    Assert-Equal (Get-NotificationDeduplicationKey -OccurrenceId 'a|1' -Provider ' Email ' -Destination ' ADMIN@example.com ') 'a|1|email|admin@example.com' 'Deduplication key'
    Assert-Throws { ConvertTo-NormalizedEmailDestination 'not-an-email' } 'Invalid email rejected'

    $rules = @(
        [pscustomobject]@{ RuleId = 'one'; Enabled = $true; ScopeIds = @('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'); Recipients = @('A@example.com') },
        [pscustomobject]@{ RuleId = 'two'; Enabled = $true; ScopeIds = @('AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA'); Recipients = @('B@example.com') },
        [pscustomobject]@{ RuleId = 'off'; Enabled = $false; ScopeIds = @('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'); Recipients = @('C@example.com') }
    )
    Assert-Equal @(Get-MonitoringRuleMatch -MonitoringRules $rules -ResolvedScopeIds @('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa')).Count 2 'Overlapping rules are both retained'
    $outbox = @(New-ADLockoutNotificationOutboxItems -Occurrences @($snapshot) -MonitoringRules $rules -EnabledProviders @([pscustomobject]@{ ProviderId='dry-run'; Type='DryRun'; Enabled=$true }) -ExistingItems @())
    Assert-Equal $outbox.Count 2 'Overlapping rules create one pending item per destination'
    Assert-Equal @(New-ADLockoutNotificationOutboxItems -Occurrences @($snapshot) -MonitoringRules $rules -EnabledProviders @([pscustomobject]@{ ProviderId='dry-run'; Type='DryRun'; Enabled=$true }) -ExistingItems $outbox).Count 0 'Existing deduplication records prevent duplicate pending items'
    $delivered = @(Invoke-ADLockoutNotificationDelivery -Items $outbox -EnabledProviders @([pscustomobject]@{ ProviderId='dry-run'; Type='DryRun'; Enabled=$true }))
    Assert-True (@($delivered | Where-Object { $_.State -eq 'Sent' }).Count -eq 2) 'Dry-run provider transitions pending items to sent'
    $retryItem = [pscustomobject]@{ Provider='missing'; State='Pending'; NextAttemptUtc=[datetime]::UtcNow.AddSeconds(-1).ToString('o'); AttemptCount=0; LastAttemptUtc=$null; LastError=$null }
    $retrying = @(Invoke-ADLockoutNotificationDelivery -Items @($retryItem) -EnabledProviders @())
    Assert-Equal $retrying[0].State 'Retrying' 'Unavailable provider enters durable retry state'

    $providers = @([pscustomobject]@{ ProviderId='dry-run'; Type='DryRun'; Enabled=$true }, [pscustomobject]@{ ProviderId='email'; Type='Email'; Enabled=$false })
    $config = [pscustomobject]@{ SchemaVersion = 1; PollingIntervalSeconds = 60; MonitoringRules = $rules; NotificationProviders=$providers }
    Assert-True (Test-ADLockoutMonitorConfiguration -Configuration $config).IsValid 'Valid configuration'
    $invalidConfig = [pscustomobject]@{ SchemaVersion = 1; PollingIntervalSeconds = 15; MonitoringRules = @([pscustomobject]@{ RuleId='bad'; ScopeIds=@('not-a-guid'); Recipients=@('bad') }); NotificationProviders=$providers }
    Assert-True (-not (Test-ADLockoutMonitorConfiguration -Configuration $invalidConfig).IsValid) 'Invalid configuration rejected'
$preferredConfig = $config | ConvertTo-Json -Depth 20 | ConvertFrom-Json
$preferredConfig | Add-Member -NotePropertyName PreferredDirectoryServer -NotePropertyValue 'BRES9002.ELCORP.GROUP' -Force
Assert-True (Test-ADLockoutMonitorConfiguration -Configuration $preferredConfig).IsValid 'Preferred regional directory server accepted'
$preferredConfig.PreferredDirectoryServer = 'not a host!'
Assert-True (-not (Test-ADLockoutMonitorConfiguration -Configuration $preferredConfig).IsValid) 'Invalid preferred directory server rejected'
$ruleServerConfig = $config | ConvertTo-Json -Depth 20 | ConvertFrom-Json
$ruleServerConfig.MonitoringRules[0] | Add-Member -NotePropertyName ReadServer -NotePropertyValue 'BRES9002.ELCORP.GROUP' -Force
Assert-True (Test-ADLockoutMonitorConfiguration -Configuration $ruleServerConfig).IsValid 'Per-rule read server accepted'
$ruleServerConfig.MonitoringRules[0].ReadServer = 'bad host!'
Assert-True (-not (Test-ADLockoutMonitorConfiguration -Configuration $ruleServerConfig).IsValid) 'Invalid per-rule read server rejected'
    Assert-True (-not (Test-ADLockoutMonitorConfiguration -Configuration ([pscustomobject]@{})).IsValid) 'Malformed configuration degrades without throwing'
    Assert-True (-not (Test-ADLockoutMonitorConfiguration -Configuration ([pscustomobject]@{ SchemaVersion=1; PollingIntervalSeconds=60; MonitoringRules=@() })).IsValid) 'Missing notification providers degrades without throwing'
    Assert-True (-not (Test-ADLockoutMonitorConfiguration -Configuration ([pscustomobject]@{ SchemaVersion=1; PollingIntervalSeconds=60; MonitoringRules=@($null); NotificationProviders=$providers })).IsValid) 'Null monitoring rule degrades without throwing'
    Assert-True (-not (Test-ADLockoutMonitorConfiguration -Configuration ([pscustomobject]@{ SchemaVersion=1; PollingIntervalSeconds=60; MonitoringRules=@([pscustomobject]@{ RuleId='null-scope'; ScopeIds=@($null); Recipients=@(); Enabled=$true }); NotificationProviders=$providers })).IsValid) 'Null scope degrades without throwing'
    Assert-True (-not (Test-ADLockoutMonitorConfiguration -Configuration ([pscustomobject]@{ SchemaVersion=1; PollingIntervalSeconds=60; BrowseRootIds=$null; MonitoringRules=@(); NotificationProviders=$providers })).IsValid) 'Null configured browse roots degrade without deferring failure to PDC resolution'

    $tempRoot = Join-Path ([io.path]::GetTempPath()) ('ADLockoutMonitorTests-' + [guid]::NewGuid().ToString('N'))
    [void][io.directory]::CreateDirectory($tempRoot)
    $consoleConfig = Initialize-ADLockoutConsoleConfiguration -RuntimeRoot $tempRoot -DefaultConfigPath (Join-Path $projectRoot 'Config\config.default.json')
    Assert-Equal $consoleConfig.SchemaVersion 1 'Console initializes versioned configuration'
    Assert-Equal $consoleConfig.ConfigurationRevision 1 'Console configuration revision initialized'
    Assert-Equal @($consoleConfig.BrowseRootIds).Count 1 'Default Console configuration contains an approved organizational browse root GUID'
    $blockedRuntimeRoot = Join-Path $tempRoot 'blocked-runtime-root'
    [io.file]::WriteAllText($blockedRuntimeRoot, 'not a directory', (New-Object text.UTF8Encoding($false)))
    $originalConsoleRevision = $consoleConfig.ConfigurationRevision
    Assert-Throws { Save-ADLockoutConsoleConfiguration -RuntimeRoot $blockedRuntimeRoot -Configuration $consoleConfig } 'Failed configuration persistence surfaces an error'
    Assert-Equal $consoleConfig.ConfigurationRevision $originalConsoleRevision 'Failed configuration persistence does not mutate the caller revision'
    Assert-Equal @($consoleConfig.MonitoringRules).Count 0 'Failed configuration persistence does not mutate the caller rules'
    $crudRule = [pscustomobject]@{ RuleId='crud-rule'; Name='CRUD Rule'; Enabled=$true; ScopeIds=@('11111111-1111-1111-1111-111111111111'); ScopeCache=@($scopeRiverside); Recipients=@('crud@example.com') }
    $crudConfig = $consoleConfig | ConvertTo-Json -Depth 20 | ConvertFrom-Json
    $crudConfig.MonitoringRules = @($crudRule)
    $savedCrudConfig = Save-ADLockoutConsoleConfiguration -RuntimeRoot $tempRoot -Configuration $crudConfig
    Assert-Equal (Get-ADLockoutConsoleRuleById -Configuration $savedCrudConfig -RuleId 'crud-rule').Name 'CRUD Rule' 'Rule lookup uses stable RuleId rather than a display value'
    $crudHistoryPath = Join-Path $tempRoot 'crud-history.json'
    Write-AtomicJsonDocument -Path $crudHistoryPath -InputObject ([pscustomobject]@{ SchemaVersion=1; Items=@([pscustomobject]@{ OccurrenceId='historical|1'; MatchedRuleIds=@('crud-rule') }) })
    $crudHistoryBeforeDelete = Get-Content -LiteralPath $crudHistoryPath -Raw
    $deletedCrudConfig = Remove-ADLockoutConsoleRuleConfiguration -RuntimeRoot $tempRoot -Configuration $savedCrudConfig -RuleId 'crud-rule'
    Assert-Equal @($deletedCrudConfig.MonitoringRules).Count 0 'Delete removes only the current configuration rule'
    Assert-Equal (Get-Content -LiteralPath $crudHistoryPath -Raw) $crudHistoryBeforeDelete 'Delete does not cascade into historical occurrence evidence'
    $failedDeleteRevision = $savedCrudConfig.ConfigurationRevision
    Assert-Throws { Remove-ADLockoutConsoleRuleConfiguration -RuntimeRoot $blockedRuntimeRoot -Configuration $savedCrudConfig -RuleId 'crud-rule' } 'Failed delete persistence surfaces an error'
    Assert-Equal @($savedCrudConfig.MonitoringRules).Count 1 'Failed delete persistence leaves the caller configuration unchanged'
    Assert-Equal $savedCrudConfig.ConfigurationRevision $failedDeleteRevision 'Failed delete persistence leaves the caller revision unchanged'
    $legacyConfig = Get-Content -LiteralPath (Join-Path $projectRoot 'Config\config.default.json') -Raw | ConvertFrom-Json
    $legacyConfig.PSObject.Properties.Remove('BrowseRootIds')
    Write-AtomicJsonDocument -Path (Join-Path $tempRoot 'config.json') -InputObject $legacyConfig
    $migratedConfig = Initialize-ADLockoutConsoleConfiguration -RuntimeRoot $tempRoot -DefaultConfigPath (Join-Path $projectRoot 'Config\config.default.json')
    Assert-Equal @($migratedConfig.BrowseRootIds).Count 1 'Legacy Console configuration receives the configured browse-root default without changing Agent-owned state'
    $staleDisplay = Get-ADLockoutConsoleHealthDisplay -Health ([pscustomobject]@{ Status='Healthy'; Message='Old'; LastHeartbeatUtc=[datetime]::UtcNow.AddMinutes(-10).ToString('o') }) -PollingIntervalSeconds 60
    Assert-Equal $staleDisplay.Status 'Stale' 'Old heartbeat becomes visible stale health'
    $cycleStart = [datetime]::SpecifyKind([datetime]'2026-01-01 12:00:00', [DateTimeKind]::Utc)
    $inFlight = [pscustomobject]@{
        Status='Healthy'; Message='Last completed cycle'; LastHeartbeatUtc=$cycleStart.AddSeconds(-60).ToString('o')
        CycleInProgress=[pscustomobject]@{ StartedUtc=$cycleStart.ToString('o'); Stage='Querying lockouts' }
    }
    $checking = Get-ADLockoutConsoleHealthDisplay -Health $inFlight -NowUtc $cycleStart.AddSeconds(119)
    Assert-Equal $checking.Status 'Healthy' 'An in-progress cycle retains the last healthy result even at a 179-second heartbeat gap'
    Assert-True (-not $checking.IsStale -and $checking.Message -match 'Last completed check: Healthy.*Querying lockouts') 'Banner distinguishes the last result from the ongoing stage'
    foreach ($failureStatus in @('Degraded', 'Critical')) {
        $inFlight.Status = $failureStatus
        $inFlight.Message = 'PDC query failed.'
        $retry = Get-ADLockoutConsoleHealthDisplay -Health $inFlight -NowUtc $cycleStart.AddSeconds(119)
        Assert-True ($retry.Status -eq $failureStatus -and $retry.Message -match 'PDC query failed.*Querying lockouts') 'A retry preserves the prior failure and its detail'
    }
    $inFlight.Status = 'Starting'
    Assert-Equal (Get-ADLockoutConsoleHealthDisplay -Health $inFlight -NowUtc $cycleStart.AddSeconds(119)).Status 'Checking' 'The first in-progress cycle has no completed result to display'
    $inFlight.Status = 'Healthy'
    $inFlight.CycleInProgress.Stage = 'Processing notifications'
    $expired = Get-ADLockoutConsoleHealthDisplay -Health $inFlight -NowUtc $cycleStart.AddSeconds(240)
    Assert-True ($expired.Status -eq 'Stale' -and $expired.IsStale) 'A stage change does not prevent stale at the cycle deadline'
    $inFlight.CycleInProgress.StartedUtc = $cycleStart.AddMinutes(10).ToString('o')
    Assert-True (Get-ADLockoutConsoleHealthDisplay -Health $inFlight -NowUtc $cycleStart).IsStale 'Future progress cannot suppress stale recovery'
    $inFlight.PSObject.Properties.Remove('CycleInProgress')
    $inFlight.LastHeartbeatUtc = $cycleStart.ToString('o')
    Assert-Equal (Get-ADLockoutConsoleHealthDisplay -Health $inFlight -NowUtc $cycleStart).Status 'Healthy' 'A fresh completed cycle returns to Healthy'
    $documentPath = Join-Path $tempRoot 'occurrences.json'
    Write-AtomicJsonDocument -Path $documentPath -InputObject ([pscustomobject]@{ SchemaVersion = 1; Items = @($occurrence) })
    $read = Read-RecoverableJsonDocument -Path $documentPath
    Assert-Equal $read.Source 'Primary' 'Primary JSON read'
    Assert-Equal $read.Document.SchemaVersion 1 'JSON schema preserved'
    [io.file]::WriteAllText($documentPath, '{bad json', (New-Object text.UTF8Encoding($false)))
    $recovered = Read-RecoverableJsonDocument -Path $documentPath
    Assert-True $recovered.Recovered 'Valid backup recovery'
    Assert-True (Test-Path -LiteralPath $recovered.QuarantinedPath) 'Corrupt primary quarantined'
    Assert-Equal (Read-RecoverableJsonDocument -Path $documentPath).Source 'Primary' 'Recovered primary restored'
    [io.file]::WriteAllText($documentPath, '{bad json', (New-Object text.UTF8Encoding($false)))
    Assert-Throws { Read-OnlyJsonDocument -Path $documentPath } 'Console read-only inspection does not recover Agent-owned corruption'
    Assert-True ((Get-Content -Raw $documentPath) -eq '{bad json') 'Read-only inspection leaves Agent-owned primary untouched'
    $null = Read-RecoverableJsonDocument -Path $documentPath
    [io.file]::WriteAllText($documentPath, '{"SchemaVersion": 99, "Items": []}', (New-Object text.UTF8Encoding($false)))
    $validatedRecovery = Read-RecoverableJsonDocument -Path $documentPath -Validator { param($document) $document.SchemaVersion -eq 1 -and $null -ne $document.PSObject.Properties['Items'] }
    Assert-True $validatedRecovery.Recovered 'Logically invalid primary recovers from valid backup'
    [io.file]::WriteAllText($documentPath, '{bad json', (New-Object text.UTF8Encoding($false)))
    [io.file]::WriteAllText("$documentPath.bak", '{bad json', (New-Object text.UTF8Encoding($false)))
    Assert-Throws { Read-RecoverableJsonDocument -Path $documentPath } 'Both corrupt documents are not reset'
    Assert-True (@(Get-ChildItem -LiteralPath (Join-Path $tempRoot 'quarantine') -File).Count -ge 3) 'Both corrupt documents are quarantined'
    [io.directory]::Delete($tempRoot, $true)

    $operatorNowUtc = [datetime]::Parse('2026-06-15T12:00:00Z').ToUniversalTime()
    $recurringGuid = [guid]::NewGuid()
    $riversideDn = 'CN=Silva,OU=RIVERSIDE,OU=CA,OU=AMERICAS,OU=T2,OU=EL,DC=elcorp,DC=group'
    $oldOccurrence = New-LockoutOccurrence -ObjectGuid $recurringGuid -RawLockoutTime ($operatorNowUtc.AddDays(-2).ToFileTimeUtc()) -SamAccountName 'rsilva' -DistinguishedName $riversideDn -ObservedUtc $operatorNowUtc.AddDays(-2) -Name 'Rita Silva'
    $todayOccurrence = New-LockoutOccurrence -ObjectGuid $recurringGuid -RawLockoutTime ($operatorNowUtc.AddMinutes(-10).ToFileTimeUtc()) -SamAccountName 'rsilva' -DistinguishedName $riversideDn -ObservedUtc $operatorNowUtc.AddMinutes(-9) -Name 'Rita Silva'
    $todayOccurrence.MatchedRuleIds = @('rule-1')
    $operatorHistoryItems = @($oldOccurrence, $todayOccurrence)
    $operatorRules = @([pscustomobject]@{ RuleId = 'rule-1'; Name = 'Riverside Pilot' })
    $operatorActiveIds = @{ ($todayOccurrence.OccurrenceId) = $true }
    $operatorSummaryIndex = Get-ADLockoutOccurrenceSummaryIndex -HistoryItems $operatorHistoryItems -NowUtc $operatorNowUtc

    Assert-Equal $operatorSummaryIndex[$recurringGuid.ToString().ToLowerInvariant()].TotalOccurrences 2 'Summary index counts every occurrence for a recurring objectGuid'
    Assert-Equal $operatorSummaryIndex[$recurringGuid.ToString().ToLowerInvariant()].OccurrencesToday 1 'Summary index counts only same-UTC-day occurrences as Today'

    $activeRow = Get-ADLockoutOperatorRow -Item $todayOccurrence -SummaryIndex $operatorSummaryIndex -ActiveIds $operatorActiveIds -MonitoringRules $operatorRules -Mode 'Active' -NowUtc $operatorNowUtc
    Assert-Equal $activeRow.Name 'Rita Silva' 'Operator row prefers the captured AD display name over SamAccountName'
    Assert-Equal $activeRow.Username 'rsilva' 'Operator row keeps SamAccountName as Username'
    Assert-Equal $activeRow.Status 'Locked' 'Active row without a reconciliation state shows plain Locked status'
    Assert-Equal $activeRow.Recurring 'Yes (2x)' 'Operator row flags recurring lockouts with the total occurrence count'
    Assert-Equal $activeRow.OccurrencesToday 1 'Operator row counts only same-UTC-day occurrences for Occurrences Today'
    Assert-Equal $activeRow.MonitoringScope 'Riverside Pilot' 'Operator row resolves matched rule GUIDs to configured rule names'
    Assert-Equal $activeRow.Location (Get-ADLockoutScopeDisplayPath -DistinguishedName $riversideDn) 'Operator row derives a readable location breadcrumb from the raw DN'
    Assert-Equal $activeRow.LockedFor '10m' 'Operator row renders elapsed lockout duration in minutes when under an hour'

    $recentlyUnlocked = @{ ($todayOccurrence.OccurrenceId) = $operatorNowUtc }
    $unlockPendingRow = Get-ADLockoutOperatorRow -Item $todayOccurrence -SummaryIndex $operatorSummaryIndex -ActiveIds $operatorActiveIds -MonitoringRules $operatorRules -Mode 'Active' -NowUtc $operatorNowUtc -RecentlyUnlockedOccurrenceIds $recentlyUnlocked
    Assert-Equal $unlockPendingRow.Status 'Unlocked (pending Agent sync)' 'A row whose OccurrenceId was just unlocked shows a pending-sync status instead of stale Locked, without waiting for the Agent-owned file to catch up'
    $unrelatedOccurrenceRow = Get-ADLockoutOperatorRow -Item $oldOccurrence -SummaryIndex $operatorSummaryIndex -ActiveIds $operatorActiveIds -MonitoringRules $operatorRules -Mode 'Active' -NowUtc $operatorNowUtc -RecentlyUnlockedOccurrenceIds $recentlyUnlocked
    Assert-Equal $unrelatedOccurrenceRow.Status 'Locked' 'The pending-sync override only applies to the specific OccurrenceId that was unlocked, not other occurrences of the same account'
    Assert-True ($activeRow.RawItem.OccurrenceId -eq $todayOccurrence.OccurrenceId) 'Operator row retains the raw occurrence object for the Details view'

    Assert-Equal (Format-ADLockoutOperatorDuration -Value $null -NowUtc $operatorNowUtc) '' 'Empty duration input formats as blank rather than throwing'
    Assert-Equal (Format-ADLockoutOperatorDuration -Value $operatorNowUtc.AddMinutes(-45) -NowUtc $operatorNowUtc) '45m' 'Duration under an hour renders as whole minutes'
    Assert-Equal (Format-ADLockoutOperatorDuration -Value $operatorNowUtc.AddHours(-5).AddMinutes(-20) -NowUtc $operatorNowUtc) '5h 20m' 'Duration under a day renders as hours and minutes'
    Assert-Equal (Format-ADLockoutOperatorDuration -Value $operatorNowUtc.AddDays(-3).AddHours(-2) -NowUtc $operatorNowUtc) '3d 2h' 'Duration of a day or more renders as days and hours'
    Assert-Equal (Format-ADLockoutOperatorDuration -Value $operatorNowUtc.AddMinutes(5) -NowUtc $operatorNowUtc) '' 'A future timestamp (clock skew) renders as blank rather than a negative duration'

    $unconfirmedItem = New-LockoutOccurrence -ObjectGuid ([guid]::NewGuid()) -RawLockoutTime ($operatorNowUtc.AddHours(-1).ToFileTimeUtc()) -SamAccountName 'jdoe' -DistinguishedName 'CN=Doe,OU=T3,OU=EL,DC=elcorp,DC=group' -ObservedUtc $operatorNowUtc.AddHours(-1)
    $unconfirmedItem | Add-Member -NotePropertyName ReconciliationState -NotePropertyValue 'Unconfirmed' -Force
    $unconfirmedSummaryIndex = Get-ADLockoutOccurrenceSummaryIndex -HistoryItems @($unconfirmedItem) -NowUtc $operatorNowUtc
    $unconfirmedRow = Get-ADLockoutOperatorRow -Item $unconfirmedItem -SummaryIndex $unconfirmedSummaryIndex -ActiveIds @{} -MonitoringRules @() -Mode 'Active'
    Assert-Equal $unconfirmedRow.Status 'Locked (unconfirmed)' 'Active row surfaces an unconfirmed PDC reconciliation state'
    Assert-Equal $unconfirmedRow.Name 'jdoe' 'Operator row falls back to SamAccountName when no AD display name was captured'
    Assert-Equal $unconfirmedRow.MonitoringScope '(unmatched rule)' 'Operator row flags occurrences that matched no configured monitoring rule'

    $malformedHistoryItem = [pscustomobject]@{ OccurrenceId = 'historical|1'; MatchedRuleIds = @('deleted-rule-fixture') }
    $malformedSummaryIndex = Get-ADLockoutOccurrenceSummaryIndex -HistoryItems @($malformedHistoryItem, $todayOccurrence) -NowUtc $operatorNowUtc
    $malformedRow = Get-ADLockoutOperatorRow -Item $malformedHistoryItem -SummaryIndex $malformedSummaryIndex -ActiveIds @{} -MonitoringRules @() -Mode 'History'
    Assert-Equal $malformedRow.Username '' 'Operator row does not throw on a legacy record missing SamAccountName/ObjectGuid'
    Assert-Equal $malformedRow.Recurring 'No' 'Operator row treats a record with no resolvable ObjectGuid as non-recurring'

    $historyRowActive = Get-ADLockoutOperatorRow -Item $todayOccurrence -SummaryIndex $operatorSummaryIndex -ActiveIds $operatorActiveIds -MonitoringRules $operatorRules -Mode 'History'
    Assert-Equal $historyRowActive.Status 'Active now' 'History row for a still-active occurrence shows Active now'
    $historyRowResolved = Get-ADLockoutOperatorRow -Item $oldOccurrence -SummaryIndex $operatorSummaryIndex -ActiveIds $operatorActiveIds -MonitoringRules $operatorRules -Mode 'History'
    Assert-Equal $historyRowResolved.Status 'Resolved' 'History row for an occurrence absent from current state shows Resolved'

    Assert-Equal (Format-ADLockoutOperatorTimestamp -Value $null) '' 'Empty timestamp formats as blank rather than throwing'
    Assert-Equal (Format-ADLockoutOperatorTimestamp -Value $todayOccurrence.LockoutUtc) (([datetime]$todayOccurrence.LockoutUtc).ToUniversalTime().ToString('yyyy-MM-dd HH:mm') + ' UTC') 'Timestamp formatting renders an explicit UTC label'

    $currentRule = [pscustomobject]@{ RuleId = 'current-rule'; Enabled = $true }
    $disabledRule = [pscustomobject]@{ RuleId = 'disabled-rule'; Enabled = $false }
    $enabledRuleIdSet = Get-ADLockoutEnabledRuleIdSet -MonitoringRules @($currentRule, $disabledRule)
    Assert-True $enabledRuleIdSet.ContainsKey('current-rule') 'Enabled rule id set includes an enabled rule'
    Assert-True (-not $enabledRuleIdSet.ContainsKey('disabled-rule')) 'Enabled rule id set excludes a disabled rule'

    $inScopeItem = [pscustomobject]@{ MatchedRuleIds = @('current-rule') }
    $formerRuleItem = [pscustomobject]@{ MatchedRuleIds = @('a-rule-that-no-longer-exists') }
    $noRuleItem = [pscustomobject]@{ MatchedRuleIds = @() }
    Assert-True (Test-ADLockoutItemInEnabledRuleScope -Item $inScopeItem -EnabledRuleIdSet $enabledRuleIdSet) 'An item matching a currently enabled rule is in scope'
    Assert-True (-not (Test-ADLockoutItemInEnabledRuleScope -Item $formerRuleItem -EnabledRuleIdSet $enabledRuleIdSet)) 'An item retained under a rule that no longer exists is out of scope'
    Assert-True (-not (Test-ADLockoutItemInEnabledRuleScope -Item $noRuleItem -EnabledRuleIdSet $enabledRuleIdSet)) 'An item matching no rule at all is out of scope'

    $missingTaskStatus = Get-ADLockoutAgentTaskStatus -TaskName 'NoSuchAgentTask-DeterministicTest' -TaskPath '\EssilorLuxotticaTools\'
    Assert-True (-not $missingTaskStatus.Found) 'A nonexistent scheduled task reports Found=false rather than throwing'
    Assert-True (-not $missingTaskStatus.CanStart) 'A nonexistent scheduled task is not offered as startable because the Console must not create a replacement task'

    $emailGuid = [guid]::NewGuid()
    $emailNowUtc = [datetime]::Parse('2026-06-15T09:01:00Z')
    $emailOccurrenceOld = New-LockoutOccurrence -ObjectGuid $emailGuid -RawLockoutTime ([datetime]::Parse('2026-06-10T09:00:00Z').ToFileTimeUtc()) -SamAccountName 'jdoe' -DistinguishedName 'CN=Doe,OU=T2,OU=EL,DC=elcorp,DC=group' -ObservedUtc ([datetime]::Parse('2026-06-10T09:01:00Z')) -Name 'John Doe'
    $emailOccurrenceTodayEarlier = New-LockoutOccurrence -ObjectGuid $emailGuid -RawLockoutTime ([datetime]::Parse('2026-06-15T08:00:00Z').ToFileTimeUtc()) -SamAccountName 'jdoe' -DistinguishedName 'CN=Doe,OU=T2,OU=EL,DC=elcorp,DC=group' -ObservedUtc ([datetime]::Parse('2026-06-15T08:01:00Z')) -Name 'John Doe'
    $emailOccurrence = New-LockoutOccurrence -ObjectGuid $emailGuid -RawLockoutTime ($emailNowUtc.ToFileTimeUtc()) -SamAccountName 'jdoe' -DistinguishedName 'CN=Doe,OU=T2,OU=EL,DC=elcorp,DC=group' -ObservedUtc $emailNowUtc -Name 'John Doe'
    $emailOccurrence.MatchedScopeIds = @('scope-1')
    $emailOccurrenceHistory = @($emailOccurrenceOld, $emailOccurrenceTodayEarlier, $emailOccurrence)
    $emailRule = [pscustomobject]@{ RuleId = 'rule-email'; Enabled = $true; ScopeIds = @('scope-1'); Recipients = @('Tech.One@example.com') }
    $emailProviderConfig = [pscustomobject]@{ ProviderId = 'email'; Type = 'Email'; Enabled = $true; SmtpServer = 'mail.example.com'; SmtpPort = 25; UseTls = $false; FromAddress = 'alerts@example.com' }
    $emailOutboxItems = @(New-ADLockoutNotificationOutboxItems -Occurrences @($emailOccurrence) -MonitoringRules @($emailRule) -EnabledProviders @($emailProviderConfig) -ExistingItems @() -OccurrenceHistory $emailOccurrenceHistory -CreatedUtc $emailNowUtc)
    Assert-Equal $emailOutboxItems.Count 1 'One outbox item is created per matched recipient'
    Assert-Equal $emailOutboxItems[0].NormalizedDestination 'tech.one@example.com' 'Outbox item normalizes the recipient destination'
    Assert-Equal $emailOutboxItems[0].AccountDisplayName 'John Doe' 'Outbox item captures the AD display name for the email body'
    Assert-Equal $emailOutboxItems[0].AccountSamAccountName 'jdoe' 'Outbox item captures the SamAccountName for the email body'
    Assert-Equal $emailOutboxItems[0].AccountTier 'T2' 'Outbox item captures the tier for the email body'
    Assert-Equal $emailOutboxItems[0].AccountTotalOccurrences 3 'Outbox item captures the total recurrence count across the full occurrence history'
    Assert-Equal $emailOutboxItems[0].AccountOccurrencesToday 2 'Outbox item counts only same-UTC-day occurrences as today, excluding the older one'

    $emailContent = Get-ADLockoutNotificationEmailContent -Item $emailOutboxItems[0]
    Assert-True ($emailContent.Subject -match 'John Doe') 'Email subject includes the account display name'
    Assert-True ($emailContent.Subject -match 'jdoe') 'Email subject includes the SamAccountName'
    Assert-True ($emailContent.Subject -match '\(recurring\)') 'Email subject flags a recurring lockout'
    Assert-True ($emailContent.Body -match 'T2') 'Email body includes the tier'
    Assert-True ($emailContent.Body -match 'Recurring: Yes \(3 total\)') 'Email body includes the total recurrence count'
    Assert-True ($emailContent.Body -match 'Occurrences today: 2') 'Email body includes the occurrences-today count'
    Assert-True ($emailContent.Body -match 'does not identify the source workstation or cause') 'Email body carries the no-root-cause disclaimer consistent with the V1 contract'

    $singleOccurrenceItem = [pscustomobject]@{ AccountSamAccountName = 'onetime'; AccountDisplayName = 'One Time'; AccountTier = 'T3'; AccountLockoutUtc = $null; AccountDistinguishedName = $null; AccountTotalOccurrences = 1; AccountOccurrencesToday = 1 }
    $singleOccurrenceContent = Get-ADLockoutNotificationEmailContent -Item $singleOccurrenceItem
    Assert-True ($singleOccurrenceContent.Subject -notmatch '\(recurring\)') 'Email subject does not flag a first-time lockout as recurring'
    Assert-True ($singleOccurrenceContent.Body -match 'Recurring: No') 'Email body shows No for a first-time lockout'

    $noNameOutboxItem = [pscustomobject]@{ AccountSamAccountName = 'svcacct'; AccountDisplayName = $null; AccountTier = 'T3'; AccountLockoutUtc = $null; AccountDistinguishedName = $null }
    $noNameContent = Get-ADLockoutNotificationEmailContent -Item $noNameOutboxItem
    Assert-True ($noNameContent.Subject -match 'svcacct') 'Email subject falls back to SamAccountName when no AD display name was captured'

    $validEmailProvider = [pscustomobject]@{ ProviderId = 'email'; Type = 'Email'; Enabled = $false; SmtpServer = 'mail.intranet.essilor.ca'; SmtpPort = 25; UseTls = $false; FromAddress = 'ad-lockout-monitor@essilorluxottica.ca' }
    $validEmailConfig = [pscustomobject]@{ SchemaVersion = 1; PollingIntervalSeconds = 60; MonitoringRules = @(); NotificationProviders = @($validEmailProvider) }
    Assert-True (Test-ADLockoutMonitorConfiguration -Configuration $validEmailConfig).IsValid 'A well-formed Email provider passes configuration validation'

    $disabledPlaceholderProvider = [pscustomobject]@{ ProviderId = 'email'; Type = 'Email'; Enabled = $false }
    $disabledPlaceholderConfig = [pscustomobject]@{ SchemaVersion = 1; PollingIntervalSeconds = 60; MonitoringRules = @(); NotificationProviders = @($disabledPlaceholderProvider) }
    Assert-True (Test-ADLockoutMonitorConfiguration -Configuration $disabledPlaceholderConfig).IsValid 'A disabled Email provider placeholder without connection details is still a valid configuration'

    $missingServerProvider = [pscustomobject]@{ ProviderId = 'email'; Type = 'Email'; Enabled = $true; FromAddress = 'ad-lockout-monitor@essilorluxottica.ca' }
    $missingServerConfig = [pscustomobject]@{ SchemaVersion = 1; PollingIntervalSeconds = 60; MonitoringRules = @(); NotificationProviders = @($missingServerProvider) }
    Assert-True (-not (Test-ADLockoutMonitorConfiguration -Configuration $missingServerConfig).IsValid) 'Enabling an Email provider without SmtpServer fails configuration validation'

    $badFromProvider = [pscustomobject]@{ ProviderId = 'email'; Type = 'Email'; Enabled = $true; SmtpServer = 'mail.intranet.essilor.ca'; FromAddress = 'not-an-email' }
    $badFromConfig = [pscustomobject]@{ SchemaVersion = 1; PollingIntervalSeconds = 60; MonitoringRules = @(); NotificationProviders = @($badFromProvider) }
    Assert-True (-not (Test-ADLockoutMonitorConfiguration -Configuration $badFromConfig).IsValid) 'An Email provider with a malformed FromAddress fails configuration validation even when disabled'

    $badPortProvider = [pscustomobject]@{ ProviderId = 'email'; Type = 'Email'; Enabled = $true; SmtpServer = 'mail.intranet.essilor.ca'; SmtpPort = 70000; FromAddress = 'ad-lockout-monitor@essilorluxottica.ca' }
    $badPortConfig = [pscustomobject]@{ SchemaVersion = 1; PollingIntervalSeconds = 60; MonitoringRules = @(); NotificationProviders = @($badPortProvider) }
    Assert-True (-not (Test-ADLockoutMonitorConfiguration -Configuration $badPortConfig).IsValid) 'An Email provider with an out-of-range SmtpPort fails configuration validation'

    $unlockDisabledConfig = [pscustomobject]@{ SchemaVersion = 1; PollingIntervalSeconds = 60; UnlockEnabled = $false; MonitoringRules = @(); NotificationProviders = @() }
    Assert-True (Test-ADLockoutMonitorConfiguration -Configuration $unlockDisabledConfig).IsValid 'UnlockEnabled=false is a valid configuration'
    $unlockEnabledConfig = [pscustomobject]@{ SchemaVersion = 1; PollingIntervalSeconds = 60; UnlockEnabled = $true; MonitoringRules = @(); NotificationProviders = @() }
    Assert-True (Test-ADLockoutMonitorConfiguration -Configuration $unlockEnabledConfig).IsValid 'UnlockEnabled=true is a valid configuration'
    $unlockAbsentConfig = [pscustomobject]@{ SchemaVersion = 1; PollingIntervalSeconds = 60; MonitoringRules = @(); NotificationProviders = @() }
    Assert-True (Test-ADLockoutMonitorConfiguration -Configuration $unlockAbsentConfig).IsValid 'A configuration predating UnlockEnabled (property absent) remains valid and is treated as disabled'
    $unlockBadTypeConfig = [pscustomobject]@{ SchemaVersion = 1; PollingIntervalSeconds = 60; UnlockEnabled = 'yes'; MonitoringRules = @(); NotificationProviders = @() }
    Assert-True (-not (Test-ADLockoutMonitorConfiguration -Configuration $unlockBadTypeConfig).IsValid) 'A non-Boolean UnlockEnabled value fails configuration validation'

    $auditTempRoot = Join-Path ([io.path]::GetTempPath()) ('ADLockoutUnlockAudit-' + [guid]::NewGuid().ToString('N'))
    Write-ADLockoutUnlockAuditEntry -RuntimeRoot $auditTempRoot -TargetSamAccountName 'jdoe' -TargetObjectGuid $emailGuid.ToString() -TargetDistinguishedName 'CN=Doe,OU=T2,OU=EL,DC=elcorp,DC=group' -PerformedByAccount 'ELCORP\AD2_tech' -ConsoleUser 'tech1' -Result 'Success' -ErrorMessage $null -PostUnlockConfirmedUnlocked $true
    $auditLogPath = Join-Path $auditTempRoot 'logs\unlock-audit.log'
    Assert-True (Test-Path -LiteralPath $auditLogPath -PathType Leaf) 'Unlock audit entry creates the log file'
    $auditRaw = Get-Content -LiteralPath $auditLogPath -Raw -Encoding UTF8
    $auditEntry = $auditRaw.Trim() | ConvertFrom-Json
    Assert-Equal $auditEntry.TargetSamAccountName 'jdoe' 'Unlock audit entry records the target SamAccountName'
    Assert-Equal $auditEntry.PerformedByAccount 'ELCORP\AD2_tech' 'Unlock audit entry records who performed the unlock (identifier, not a secret)'
    Assert-Equal $auditEntry.Result 'Success' 'Unlock audit entry records the outcome'
    Assert-True ([bool]$auditEntry.PostUnlockConfirmedUnlocked) 'Unlock audit entry records PDC re-verification result'
    $auditFields = @($auditEntry.PSObject.Properties.Name)
    Assert-True (-not ($auditFields -match 'Password|Credential|Secret')) 'Unlock audit entry schema has no field that could ever hold a credential'
    [io.directory]::Delete($auditTempRoot, $true)
}
catch {
    Write-Error $_
}
finally {
    Write-Host ("Passed: {0}; Failed: {1}" -f $script:Passed, $script:Failed)
}

if ($script:Failed -gt 0) { exit 1 }
