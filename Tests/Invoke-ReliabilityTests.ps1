#requires -Version 5.1
[CmdletBinding()]
param()

# Execute extracted UI handlers and remote workers with synthetic inputs only.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
$root = Split-Path -Parent $PSScriptRoot
$script:assertions = 0
Add-Type -TypeDefinition @'
public static class ReliabilityTestMessageBox {
    public static string Answer = "Yes";
    public static string Show(params object[] values) { return Answer; }
}
'@
function Assert-Test {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
    $script:assertions++
}
function Read-TestAst {
    param([string]$RelativePath)
    $tokens=$null; $errors=$null
    $ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root $RelativePath),[ref]$tokens,[ref]$errors)
    Assert-Test ($errors.Count -eq 0) "$RelativePath must parse."
    return $ast
}
function Get-TestFunction {
    param($Ast,[string]$Name)
    $function=$Ast.Find({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $Name},$true)
    if (-not $function) { throw "Missing test subject: $Name" }
    return $function.Extent.Text.Replace('[System.Windows.MessageBox]::Show','[ReliabilityTestMessageBox]::Show')
}
function Get-TestHandler {
    param($Ast,[string]$Prefix)
    $statement=@($Ast.EndBlock.Statements | Where-Object {$_.Extent.Text.StartsWith($Prefix)})
    if ($statement.Count -ne 1) { throw "Expected one handler: $Prefix" }
    return $statement[0].Extent.Text.Replace('[System.Windows.MessageBox]::Show','[ReliabilityTestMessageBox]::Show')
}

$adAst=Read-TestAst 'ADTools\ADTools_GUI.ps1'
function Invoke-AdCase {
    param([string]$Type='Computer',[string]$Tier='T2',[string]$Action='DELETE',[string]$Behavior='Normal')
    $xamlStatement=@($adAst.EndBlock.Statements | Where-Object {$_.Extent.Text.StartsWith('[xml]$xaml =')})[0]
    . ([scriptblock]::Create($xamlStatement.Extent.Text))
    $reader=New-Object System.Xml.XmlNodeReader $xaml
    $window=[Windows.Markup.XamlReader]::Load($reader)
    try {
        foreach ($name in @('ComputerNameBox','SearchButton','NameBlock','StatusBlock','EnabledBlock','DNBlock','ActionDropdown','OUDropdown','RegionDropdown','CountryDropdown','EntityDropdown','SiteDropdown','WorkstationDropdown','SummaryBox','ApplyButton','FooterStatusBlock')) {
            Set-Variable -Name $name -Value $window.FindName($name)
        }
        $dropdowns=@($ActionDropdown,$OUDropdown,$RegionDropdown,$CountryDropdown,$EntityDropdown,$SiteDropdown,$WorkstationDropdown)
        foreach ($name in @('Set-AppStatus','Clear-Summary','Add-SummaryLine','Test-ADToolsValidatedTarget','Reset-ADToolsValidatedTarget','Update-ApplyButtonAndSummary','Show-ADToolsEntraResult')) {
            . ([scriptblock]::Create((Get-TestFunction $adAst $name)))
        }
        $ADServer='example.invalid'
        $people=if($Type -eq 'User'){'OU=People,'}else{''}
        $fixture=[pscustomobject]@{Name='TEST-A';DistinguishedName="CN=TEST-A,$($people)OU=$Tier,DC=example,DC=invalid";Enabled=$true;ObjectGUID=[guid]'11111111-1111-1111-1111-111111111111'}
        $state=@{Stage='Search';Writes=0;Reads=New-Object 'System.Collections.Generic.List[object]';CredentialTypes=New-Object 'System.Collections.Generic.List[string]';SavedValue=$null;WrittenIdentity=$null}
        function Ensure-ActiveDirectoryModule { return $true }
        function Invoke-ADToolsCommand {
            param($Command,$Parameters,$Credential)
            Assert-Test ($Command -in @('Set-ADObject','Get-ADObject')) 'Only the staging write and its verification may use the admin credential.'
            & $Command @Parameters -Credential $Credential -ErrorAction Stop
        }
        function Invoke-ADToolsRead {
            param($Command,$Parameters)
            $state.Reads.Add([pscustomobject]@{Command=$Command;Identity=$Parameters.Identity})
            if ($state.Stage -eq 'Search' -and $Type -eq 'User' -and $Command -eq 'Get-ADComputer') { return $null }
            if ($state.Stage -eq 'Search' -and $Type -in @('Entra','Nowhere','EntraError')) { return $null }
            if ($state.Stage -eq 'Apply') {
                Assert-Test ([string]$Parameters.Identity -eq $fixture.ObjectGUID.ToString()) 'APPLY must read by the selected GUID.'
                if ($Behavior -eq 'Missing') { throw 'Synthetic selected object not found.' }
                if ($Behavior -eq 'Moved') { return [pscustomobject]@{DistinguishedName='CN=TEST-A,OU=Changed,OU=T2,DC=example,DC=invalid'} }
            }
            return $fixture
        }
        function Get-AdminCredential {
            param($Type)
            $state.CredentialTypes.Add($Type)
            if ($Behavior -eq 'CancelCredential') { return $null }
            if ($Behavior -eq 'EditedDuringCredential') { $ComputerNameBox.Text='TEST-B' }
            return [pscredential]::new('EXAMPLE\operator',(New-Object Security.SecureString))
        }
        function Set-ADObject {
            param($Server,$Identity,$Replace,$Credential,$ErrorAction)
            $state.Writes++
            $state.WrittenIdentity=$Identity
            $state.SavedValue=$Replace.msExchMailboxMoveBatchName
        }
        function Get-ADObject {
            param($Server,$Identity,$Properties,$Credential,$ErrorAction)
            Assert-Test ($Identity -eq $fixture.ObjectGUID.ToString()) 'Verification must use the selected GUID.'
            return [pscustomobject]@{msExchMailboxMoveBatchName=if($Behavior -eq 'VerifyMismatch'){'different'}else{$state.SavedValue}}
        }
        function Write-SupportToolsLog { param($Level,$Message) $state.LastLog=$Message }
        function Write-ADToolsError { param($ErrorRecord,$Operation) $ErrorRecord.Exception.Message }
        Reset-ADToolsValidatedTarget
        foreach ($prefix in @('$ComputerNameBox.Add_TextChanged(', '$SearchButton.Add_Click(', '$ApplyButton.Add_Click(')) {
            . ([scriptblock]::Create((Get-TestHandler $adAst $prefix)))
        }
        function Find-ADToolsEntraObject {
            param($Name)
            $state.EntraSearches++
            if ($Type -eq 'EntraError') { throw 'Synthetic Graph failure.' }
            if ($Type -eq 'Nowhere') { return $null }
            [pscustomobject]@{Kind='Device';Id='22222222-2222-2222-2222-222222222222';Name=$Name;Enabled=$true;SyncedFromAd=$false;Count=2;Details=[ordered]@{'Join type'='Entra joined'}
                Intune=[pscustomobject]@{Id='i1';Count=1;Details=[ordered]@{'Primary user'='Fixture User (fixture@example.invalid)';'Compliance'='compliant';'Serial number'='FIXTURE-SN'}};IntuneError=$null}
        }
        $state.EntraSearches=0
        $ComputerNameBox.Text='TEST-A'
        $SearchButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        if ($Type -in @('Entra','Nowhere','EntraError')) {
            Assert-Test ($state.EntraSearches -eq 1) 'An object missing from AD must be searched once in Entra ID.'
            Assert-Test (-not (Test-ADToolsValidatedTarget) -and -not $ApplyButton.IsEnabled -and -not $ActionDropdown.IsEnabled) 'Entra-only results must never enable AD actions.'
            $expected=@{Entra='Entra ID only';Nowhere='not found in AD or Entra ID';EntraError='Entra ID search failed'}[$Type]
            Assert-Test ($StatusBlock.Text -like "*$expected*") "Unexpected status for ${Type}: $($StatusBlock.Text)"
            if ($Type -eq 'Entra') {
                Assert-Test ($NameBlock.Text -eq 'TEST-A' -and $DNBlock.Text -like '*22222222*') 'The Entra object must be displayed.'
                $summary=([Windows.Documents.TextRange]::new($SummaryBox.Document.ContentStart,$SummaryBox.Document.ContentEnd)).Text
                Assert-Test ($summary -match 'Source: Intune' -and $summary -match 'Primary user: Fixture User' -and $summary -match 'Serial number: FIXTURE-SN') 'Intune data must fill the summary.'
                $user=[pscustomobject]@{Kind='User';Id='u1';Name='Fixture User';Enabled=$true;SyncedFromAd=$false;Count=1;Details=[ordered]@{'User principal name'='fixture@example.invalid'};IntuneError=$null
                    IntuneDevices=@([pscustomobject]@{DeviceName='FIX-PC';Compliance='compliant';LastCheckIn='2026-12-08 09:00';OperatingSystem='Windows 10.0.26200';Model='Dell Latitude';SerialNumber='SN2';LastLoggedOnUser='Other Person (o@example.invalid) at 2026-12-08 08:30';Total=1})}
                Show-ADToolsEntraResult -Result $user
                $summary=([Windows.Documents.TextRange]::new($SummaryBox.Document.ContentStart,$SummaryBox.Document.ContentEnd)).Text
                Assert-Test ($summary -match 'Intune - 1 device' -and $summary -match 'FIX-PC - compliant - last check-in 2026-12-08 09:00' -and $summary -match 'Last logged-on user: Other Person') 'A user''s Intune devices must list compliance, check-in and last logged-on user.'
            }
            $ApplyButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
            Assert-Test ($state.Writes -eq 0) 'Entra-only results must never stage an AD request.'
            return
        }
        Assert-Test ($state.EntraSearches -eq 0) 'Objects found in AD must not trigger an Entra ID search.'
        if ($Behavior -eq 'Unsupported') {
            Assert-Test (-not (Test-ADToolsValidatedTarget) -and -not $ApplyButton.IsEnabled) 'Unsupported scope must not validate a target.'
            $ApplyButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
            Assert-Test ($state.Writes -eq 0) 'Unsupported scope must never stage a request.'
            return
        }
        Assert-Test (Test-ADToolsValidatedTarget) 'A supported search must create a validated target.'
        Assert-Test ($global:CurrentObjectGuid -eq $fixture.ObjectGUID.ToString()) 'Search must retain the object GUID.'
        $ActionDropdown.SelectedItem=$Action
        if ($Action -eq 'MOVE') {
            foreach ($control in @($OUDropdown,$RegionDropdown,$CountryDropdown,$EntityDropdown,$SiteDropdown,$WorkstationDropdown)) {
                [void]$control.Items.Add('Destination')
                $control.SelectedItem='Destination'
            }
            if ($Behavior -eq 'Autopilot') { [void]$RegionDropdown.Items.Add('_AUTOPILOT');$RegionDropdown.SelectedItem='_AUTOPILOT' }
        }
        Update-ApplyButtonAndSummary
        Assert-Test $ApplyButton.IsEnabled 'Valid action must enable APPLY.'
        if ($Behavior -eq 'Edited') {
            $ComputerNameBox.Text='TEST-B'
            Assert-Test (-not $ApplyButton.IsEnabled -and -not $ActionDropdown.IsEnabled) 'Editing search must disable APPLY and action selection.'
            Assert-Test (-not $global:CurrentObjectGuid -and -not $global:CurrentIdentity) 'Editing search must discard the old identity.'
            Assert-Test ($DNBlock.Text -eq '' -and $NameBlock.Text -eq '') 'Editing search must clear the displayed old target.'
        }
        if ($Behavior -eq 'Formatting') { $ComputerNameBox.Text=' test-a ';Assert-Test (Test-ADToolsValidatedTarget) 'Case/edge whitespace must retain the same target.' }
        $state.Stage='Apply'
        $ApplyButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        if ($Behavior -in @('Edited','EditedDuringCredential','Moved','Missing','CancelCredential')) {
            Assert-Test ($state.Writes -eq 0) "No AD write is permitted for $Behavior."
        } else {
            Assert-Test ($state.Writes -eq 1) 'Valid APPLY must stage exactly one request.'
            Assert-Test ($state.WrittenIdentity -eq $fixture.ObjectGUID.ToString()) 'Write must bind to GUID.'
            Assert-Test ($state.CredentialTypes[0] -eq $(if($Tier -eq 'T3'){'AD3'}else{'AD2'})) 'Original tier credential selection must be preserved.'
            Assert-Test ($state.SavedValue.StartsWith("EXAMPLE\operator;$Action")) 'Staged requester/action contract must be preserved.'
            if ($Action -eq 'MOVE') { Assert-Test ($state.SavedValue -match ';MOVE;OU=') 'MOVE must preserve the destination contract.' }
            if ($Behavior -eq 'Autopilot') { Assert-Test ($state.SavedValue.EndsWith('OU=_AUTOPILOT,OU=EL,DC=ELCORP,DC=GROUP')) 'Autopilot destination must be preserved.' }
            if ($Behavior -eq 'VerifyMismatch') { Assert-Test ($state.LastLog -match 'not confirmed') 'Verification failure must not report confirmed staging.' }
        }
    } finally {$window.Close();$reader.Close()}
}
Invoke-AdCase
Invoke-AdCase -Type User -Tier T3 -Action MOVE
Invoke-AdCase -Action MOVE -Behavior Autopilot
foreach ($behavior in @('Edited','EditedDuringCredential','Formatting','Moved','Missing','CancelCredential','VerifyMismatch')) {Invoke-AdCase -Behavior $behavior}
Invoke-AdCase -Tier T9 -Behavior Unsupported
foreach ($type in @('Entra','Nowhere','EntraError')) {Invoke-AdCase -Type $type}
'PASS: AD target binding, edited input, staging contracts and failure paths.'

$dashboardAst=Read-TestAst 'Start-dashboard.ps1'
& {
    $global:ChildPids=New-Object 'System.Collections.Generic.List[int]'
    $stopped=New-Object 'System.Collections.Generic.List[int]'
    $closed=@{Count=0}
    function Stop-Process {param($Id,$ErrorAction) $stopped.Add($Id);if($Id -eq 222222){throw 'Synthetic missing child.'}}
    $window=[pscustomobject]@{Counter=$closed}
    $window | Add-Member -MemberType ScriptMethod -Name Close -Value {$this.Counter.Count++}
    foreach ($prefix in @('$ExitButton.Add_Click(', '$window.Add_Closed(')) {
        $statementText=Get-TestHandler $dashboardAst $prefix
        $tokens=$null;$errors=$null
        $statementAst=[Management.Automation.Language.Parser]::ParseInput($statementText,[ref]$tokens,[ref]$errors)
        $body=$statementAst.EndBlock.Statements[0].PipelineElements[0].Expression.Arguments[0].ScriptBlock.Extent.Text
        $handler=[scriptblock]::Create($body.Substring(1,$body.Length-2))
        $global:ChildPids.Add(111111);$global:ChildPids.Add(222222)
        $before=$stopped.Count
        & $handler
        Assert-Test ($stopped.Count -eq $before) 'Dashboard closure must leave independent tools and submitted writes running.'
        Assert-Test ($global:ChildPids.Count -eq 0) 'Closed child list must be drained.'
        & $handler
        Assert-Test ($stopped.Count -eq $before) 'Repeated closure must not reuse old PIDs.'
    }
    Assert-Test ($closed.Count -eq 2) 'EXIT must close the window even if a child is missing.'
    $independent=Get-TestFunction $dashboardAst 'Invoke-IndependentConsole'
    Assert-Test ($independent -notmatch 'ChildPids') 'Lockout Console must remain independent.'
}
'PASS: dashboard EXIT/window closure, empty list and independent Console.'

$diagnostics=Import-Module (Join-Path $root 'Core\SupportTools.Diagnostics.psm1') -Force -PassThru
try {
    $state=@{TaskState='Running';Legacy=$false;Missing=$false}
    & $diagnostics {
        param($State)
        $script:testState=$State
        function script:Get-Module {param([switch]$ListAvailable,$Name) return $true}
        function script:Test-Path {param($LiteralPath,$PathType) return $false}
        function script:Get-ScheduledTask {
            param($TaskName,$TaskPath,$ErrorAction)
            if($script:testState.Missing -or ($script:testState.Legacy -and $TaskPath -ne '\RiversideTools\')) {throw 'Synthetic task unavailable.'}
            [pscustomobject]@{State=$script:testState.TaskState}
        }
        function script:Get-ScheduledTaskInfo {throw 'Task diagnostics must not read State from task info.'}
    } $state
    foreach($taskState in @('Running','Ready','Disabled')) {
        $state.TaskState=$taskState
        $result=Get-SupportToolsDiagnosticReport -Root $root -Tools @([pscustomobject]@{Path='Start-dashboard.ps1';Label='Fixture'}) | Where-Object {$_.Name -eq 'AD Lockout Monitor Agent'}
        Assert-Test ($result.Details.EndsWith("state: $taskState")) 'Diagnostics must report the real task state.'
        Assert-Test ($result.Status -eq $(if($taskState -eq 'Disabled'){'Warning'}else{'Pass'})) 'Task-state severity must be preserved.'
    }
    $state.Legacy=$true
    $result=Get-SupportToolsDiagnosticReport -Root $root -Tools @([pscustomobject]@{Path='Start-dashboard.ps1';Label='Fixture'}) | Where-Object {$_.Name -eq 'AD Lockout Monitor Agent'}
    Assert-Test ($result.Details -match 'RiversideTools') 'Legacy task lookup must still work.'
    $state.Missing=$true
    $result=Get-SupportToolsDiagnosticReport -Root $root -Tools @([pscustomobject]@{Path='Start-dashboard.ps1';Label='Fixture'}) | Where-Object {$_.Name -eq 'AD Lockout Monitor Agent'}
    Assert-Test ($result.Status -eq 'Warning' -and $result.Details -match 'not available') 'Missing/inaccessible task must be visible.'
} finally {Remove-Module $diagnostics -Force}
'PASS: task state, legacy task path and inaccessible task diagnostics.'

$removeAst=Read-TestAst 'RemoveApps\RemoveApps_GUI.ps1'
function Invoke-RemoveCase {
    param([string]$Mode,[string]$Expected,[string]$ExpectedColor)
    foreach($name in @('Invoke-RemoveDefaultApps','Start-RemoveAppsCleanup')) {. ([scriptblock]::Create((Get-TestFunction $removeAst $name)))}
    $AppsToRemove=@('Fixture.App')
    if ($Mode -eq 'Mixed') { $AppsToRemove=@('Fixture.App','Fixture.Other') }
    $global:CurrentDevice=[pscustomobject]@{Name='TEST-A';Source='Fixture';IsIntuneOnly=$true}
    $RemoveButton=[pscustomobject]@{IsEnabled=$true}
    $state=@{Status=$null;SessionClosed=0;SessionStarts=0;Logs=New-Object 'System.Collections.Generic.List[object]';Messages=New-Object 'System.Collections.Generic.List[string]';Removals=0}
    function Get-ManualLocalAdminCredential {param($Device) [pscredential]::Empty}
    function New-PSSession {param($ComputerName,$Credential,$Authentication,$ErrorAction) $state.SessionStarts++;if($Mode -eq 'SessionFailure'){throw 'Synthetic connection failure.'};[pscustomobject]@{Fixture=$true}}
    function Invoke-Command {
        param($Session,$ArgumentList,$ScriptBlock,$ErrorAction)
        if($Mode -eq 'MissingResult'){return}
        if($Mode -eq 'UnknownResult'){return [pscustomobject]@{AppName='Fixture.App';Outcome='Unknown';RemovedPackageCount=0;Messages=@()}}
        if($Mode -eq 'Serialized') {
            $workerResult=@(& $ScriptBlock -AppNames $AppsToRemove)
            return [Management.Automation.PSSerializer]::Deserialize([Management.Automation.PSSerializer]::Serialize($workerResult,8))
        }
        & $ScriptBlock -AppNames $AppsToRemove
    }
    function Get-AppxPackage {
        param([switch]$AllUsers,$Name,$ErrorAction)
        if($Mode -eq 'DiscoveryFailure'){throw 'Synthetic package enumeration failure.'}
        if($Mode -ne 'Skipped'){[pscustomobject]@{PackageFullName="$Name-installed"}}
    }
    function Remove-AppxPackage {param($Package,[switch]$AllUsers,$ErrorAction) if($Mode -eq 'Failed' -or ($Mode -eq 'Mixed' -and $Package -like 'Fixture.Other*')){throw 'Synthetic installed package denial.'};$state.Removals++}
    function Get-AppxProvisionedPackage {param([switch]$Online,$ErrorAction) if($Mode -in @('Partial','Failed')){[pscustomobject]@{DisplayName='Fixture.App';PackageName='fixture-provisioned'}}}
    function Remove-AppxProvisionedPackage {param([switch]$Online,$PackageName,$ErrorAction) throw 'Synthetic provisioned package denial.'}
    function Remove-PSSession {param($Session,$ErrorAction) $state.SessionClosed++}
    function Write-OutputLine {param($Text,$Color) $state.Messages.Add([string]$Text)}
    function Write-SupportToolsLog {param($Level,$Message) $state.Logs.Add([pscustomobject]@{Level=$Level;Message=$Message})}
    function Set-Status {param($Text,$Color) $state.Status=[pscustomobject]@{Text=$Text;Color=$Color}}
    function Get-RemoteAccessErrorCategory {param($Message) 'Other'}
    [ReliabilityTestMessageBox]::Answer=if($Mode -eq 'Cancel'){'No'}else{'Yes'}
    Start-RemoveAppsCleanup
    Assert-Test ($state.Status.Color -eq $ExpectedColor -and $state.Status.Text -like $Expected) "Cleanup result must match $Mode."
    Assert-Test $RemoveButton.IsEnabled 'Cleanup must restore its action button.'
    if($Mode -ne 'Cancel' -and $Mode -ne 'SessionFailure'){Assert-Test ($state.SessionClosed -eq 1) 'Created session must be closed on every outcome.'}
    if($Mode -eq 'Cancel'){Assert-Test ($state.SessionStarts -eq 0 -and $state.Removals -eq 0) 'Cancellation must not connect or remove packages.'}
    if($Mode -in @('Partial','Failed','DiscoveryFailure')) {
        Assert-Test (@($state.Logs | Where-Object {$_.Level -eq 'Error' -and $_.Message.Contains('[ERROR]')}).Count -gt 0) 'Remote errors must be logged as Error.'
        Assert-Test (@($state.Messages | Where-Object {$_ -like '*Already removed*'}).Count -eq 0) 'Failures must not be shown as already removed.'
    }
    if($Mode -eq 'Partial'){Assert-Test (@($state.Logs | Where-Object {$_.Level -eq 'Warning'}).Count -eq 1) 'Partial cleanup warning must retain warning severity.'}
    if($Mode -eq 'Mixed'){Assert-Test (@($state.Messages | Where-Object {$_ -match 'removed=1; skipped=0; failed=1; partial=0'}).Count -eq 1) 'Mixed app results must be aggregated accurately.'}
}
Invoke-RemoveCase 'Succeeded' 'Cleanup completed.' 'Green'
Invoke-RemoveCase 'Serialized' 'Cleanup completed.' 'Green'
Invoke-RemoveCase 'Skipped' 'Cleanup completed.' 'Green'
Invoke-RemoveCase 'Partial' 'Cleanup partially completed.*' 'Orange'
Invoke-RemoveCase 'Mixed' 'Cleanup partially completed.*' 'Orange'
foreach($mode in @('Failed','DiscoveryFailure','SessionFailure','MissingResult','UnknownResult')) {Invoke-RemoveCase $mode 'Cleanup failed.*' 'Red'}
Invoke-RemoveCase 'Cancel' 'Cleanup canceled.' 'Gray'
'PASS: actual extracted cleanup worker, success/skip/partial/failure/cancellation and session cleanup.'
"PASS: $script:assertions offline reliability assertions in PowerShell $($PSVersionTable.PSVersion)."
