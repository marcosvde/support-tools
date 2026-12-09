[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [string]$SourcePath,
    [string]$DeploymentPath,
    [string]$PilotUser = 'ELCORP\983586'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Test-Administrator {
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-ADLockoutMonitorSha256 {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "File not found for SHA-256: $Path" }
    $stream = [System.IO.File]::OpenRead($Path)
    $algorithm = [System.Security.Cryptography.SHA256]::Create()
    try {
        return (([System.BitConverter]::ToString($algorithm.ComputeHash($stream))) -replace '-', '')
    }
    finally {
        $algorithm.Dispose()
        $stream.Dispose()
    }
}

function Add-PilotRuntimeAccessRules {
    param([Parameter(Mandatory)]$Acl, [Parameter(Mandatory)][bool]$IsDirectory, [Parameter(Mandatory)]$PilotSid, [Parameter(Mandatory)]$AdministratorsSid)
    $Acl.SetAccessRuleProtection($true, $false)
    $Acl.SetOwner($AdministratorsSid)
    foreach ($rule in @($Acl.Access)) { [void]$Acl.RemoveAccessRuleAll($rule) }
    $inheritance = if ($IsDirectory) { [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [System.Security.AccessControl.InheritanceFlags]::ObjectInherit } else { [System.Security.AccessControl.InheritanceFlags]::None }
    $propagation = [System.Security.AccessControl.PropagationFlags]::None
    $allow = [System.Security.AccessControl.AccessControlType]::Allow
    $systemSid = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-18')
    $Acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($systemSid, [System.Security.AccessControl.FileSystemRights]::FullControl, $inheritance, $propagation, $allow)))
    $Acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($administratorsSid, [System.Security.AccessControl.FileSystemRights]::FullControl, $inheritance, $propagation, $allow)))
    $Acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($PilotSid, [System.Security.AccessControl.FileSystemRights]::ReadAndExecute, $inheritance, $propagation, $allow)))
}

function Set-PilotRuntimeAcl {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$PilotSid, [Parameter(Mandatory)]$AdministratorsSid)
    $items = @((Get-Item -LiteralPath $Path)) + @(Get-ChildItem -LiteralPath $Path -Force -Recurse)
    foreach ($item in $items) {
        $acl = Get-Acl -LiteralPath $item.FullName
        Add-PilotRuntimeAccessRules -Acl $acl -IsDirectory $item.PSIsContainer -PilotSid $PilotSid -AdministratorsSid $AdministratorsSid
        Set-Acl -LiteralPath $item.FullName -AclObject $acl
    }
}

function Test-PilotRuntimeAcl {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$PilotSid, [Parameter(Mandatory)]$AdministratorsSid)
    $items = @((Get-Item -LiteralPath $Path)) + @(Get-ChildItem -LiteralPath $Path -Force -Recurse)
    foreach ($item in $items) {
        $acl = Get-Acl -LiteralPath $item.FullName
        if (-not $acl.AreAccessRulesProtected) { throw "Deployment ACL inheritance remains enabled: $($item.FullName)" }
        $ownerSid = $acl.GetOwner([System.Security.Principal.SecurityIdentifier]).Value
        if ($ownerSid -ne $AdministratorsSid.Value) { throw "Deployment item owner is not BUILTIN\\Administrators: $($item.FullName)" }
        $normalizedRules = @($acl.Access | ForEach-Object {
            $sidValue = $null
            try { $sidValue = $_.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value }
            catch { $sidValue = $_.IdentityReference.Value }
            [pscustomobject]@{ SidValue=$sidValue; Rule=$_ }
        })
        $broadWrite = @($normalizedRules | Where-Object {
            $_.Rule.AccessControlType -eq [System.Security.AccessControl.AccessControlType]::Allow -and
            $_.SidValue -notin @('S-1-5-18', 'S-1-5-32-544') -and
            $_.Rule.FileSystemRights.ToString() -match 'Modify|Write|FullControl|Delete'
        })
        if ($broadWrite.Count -gt 0) { throw "Broad write access remains on deployment item: $($item.FullName)" }
        $pilotRead = @($normalizedRules | Where-Object { $_.SidValue -eq $PilotSid.Value -and $_.Rule.AccessControlType -eq [System.Security.AccessControl.AccessControlType]::Allow -and $_.Rule.FileSystemRights.ToString() -match 'ReadAndExecute' })
        if ($pilotRead.Count -eq 0) { throw "Pilot user ReadAndExecute access is missing: $($item.FullName)" }
        $pilotWrite = @($normalizedRules | Where-Object { $_.SidValue -eq $PilotSid.Value -and $_.Rule.AccessControlType -eq [System.Security.AccessControl.AccessControlType]::Allow -and $_.Rule.FileSystemRights.ToString() -match 'Modify|Write|FullControl|Delete|ChangePermissions|TakeOwnership' })
        if ($pilotWrite.Count -gt 0) { throw "Pilot user has prohibited runtime write access: $($item.FullName)" }
    }
}

if ([string]::IsNullOrWhiteSpace($SourcePath)) { $SourcePath = $PSScriptRoot }
if ([string]::IsNullOrWhiteSpace($DeploymentPath)) { $DeploymentPath = Join-Path $env:ProgramFiles 'EssilorLuxotticaSupportTools\ADLockoutMonitor' }
$TaskPath = '\EssilorLuxotticaTools\'
$TaskName = 'ADLockoutMonitor-Agent'
$SourcePath = [System.IO.Path]::GetFullPath($SourcePath)
$DeploymentPath = [System.IO.Path]::GetFullPath($DeploymentPath)
$expectedDeploymentPath = [System.IO.Path]::GetFullPath((Join-Path $env:ProgramFiles 'EssilorLuxotticaSupportTools\ADLockoutMonitor'))
if ($DeploymentPath -ne $expectedDeploymentPath) { throw "DeploymentPath must be the approved protected runtime location: $expectedDeploymentPath" }
if (-not (Test-Path -LiteralPath $SourcePath -PathType Container)) { throw "Source path not found: $SourcePath" }
if (-not $WhatIfPreference -and -not (Test-Administrator)) { throw 'Run this deployment script from an elevated local Administrator PowerShell session.' }

$pilotSid = (New-Object System.Security.Principal.NTAccount($PilotUser)).Translate([System.Security.Principal.SecurityIdentifier])
$administratorsSid = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544')
$certifiedSourceHashes = @{
    'ADLockoutMonitor_Agent.ps1' = 'D3BFCF8E5DA90DB930ADF095B68BDCDD805EB2EC073FFE3CBDA5263C772461DC'
    'Modules\ADLockoutMonitor.Core.psm1' = '75308A6149FD7920ABE327903824646E6AD6905806BF67BB6A7953456989DD69'
    'Modules\ADLockoutMonitor.Persistence.psm1' = '91EEAC3E31D7CA5E9FDD098CC4D6A7FB2AE9D6317E61EC3A2A812FECF08B1204'
    'Modules\ADLockoutMonitor.Ad.psm1' = '4216A494D79A5B82A53FC57DCD9B6342B8B94CF383A97114280DFC0C0FC7827C'
    'Modules\ADLockoutMonitor.Notifications.psm1' = '4B6DC3091290B7CBE2667D312BC99BA80C452869145ACC231236C86BF9879D79'
}
$runtimeFiles = @(
    'ADLockoutMonitor_Agent.ps1',
    'Modules\ADLockoutMonitor.Core.psm1',
    'Modules\ADLockoutMonitor.Persistence.psm1',
    'Modules\ADLockoutMonitor.Ad.psm1',
    'Modules\ADLockoutMonitor.Notifications.psm1'
)
$sourceManifest = @()
foreach ($relativePath in $runtimeFiles) {
    $sourceFile = Join-Path $SourcePath $relativePath
    if (-not (Test-Path -LiteralPath $sourceFile -PathType Leaf)) { throw "Required runtime file is missing from source: $sourceFile" }
    $sourceHash = Get-ADLockoutMonitorSha256 -Path $sourceFile
    if ($sourceHash -ne $certifiedSourceHashes[$relativePath]) { throw "Source hash does not match the certified deployment snapshot: $relativePath" }
    $sourceManifest += [pscustomobject]@{ RelativePath=$relativePath; SHA256=$sourceHash }
}

$task = Get-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction Stop
if ($task.State -ne 'Disabled' -or $task.Settings.Enabled -ne $false) { throw 'The existing task must remain disabled/stopped before protected deployment.' }
if ($task.Principal.LogonType -ne 'Interactive' -or $task.Principal.RunLevel -ne 'Limited') { throw 'The existing task principal is not the approved Interactive/Limited pilot principal.' }
if ($task.Settings.MultipleInstances -ne 'IgnoreNew') { throw 'The existing task does not use the required IgnoreNew duplicate policy.' }
if ($task.Triggers.Count -ne 1 -or $task.Triggers[0].CimClass.CimClassName -ne 'MSFT_TaskLogonTrigger') { throw 'The existing task is not limited to one at-logon trigger.' }
$taskXml = [xml](Export-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction Stop)
$namespaceManager = New-Object System.Xml.XmlNamespaceManager($taskXml.NameTable)
$namespaceManager.AddNamespace('task', 'http://schemas.microsoft.com/windows/2004/02/mit/task')
$taskPrincipalSid = $taskXml.SelectSingleNode('/task:Task/task:Principals/task:Principal/task:UserId', $namespaceManager).InnerText
$taskLogonUser = $taskXml.SelectSingleNode('/task:Task/task:Triggers/task:LogonTrigger/task:UserId', $namespaceManager).InnerText
if ($taskPrincipalSid -ne $pilotSid.Value -or $taskLogonUser -ine $PilotUser) { throw 'The existing task does not run under the approved pilot user identity.' }
if (-not $PSCmdlet.ShouldProcess($DeploymentPath, 'Deploy protected AD Lockout Monitor runtime snapshot and update the exact Scheduled Task action')) { return }

[void](New-Item -ItemType Directory -Path $DeploymentPath -Force)
foreach ($entry in $sourceManifest) {
    $destinationFile = Join-Path $DeploymentPath $entry.RelativePath
    [void](New-Item -ItemType Directory -Path (Split-Path -Parent $destinationFile) -Force)
    Copy-Item -LiteralPath (Join-Path $SourcePath $entry.RelativePath) -Destination $destinationFile -Force
}
Set-PilotRuntimeAcl -Path $DeploymentPath -PilotSid $pilotSid -AdministratorsSid $administratorsSid
Test-PilotRuntimeAcl -Path $DeploymentPath -PilotSid $pilotSid -AdministratorsSid $administratorsSid

$deployedManifest = @()
foreach ($entry in $sourceManifest) {
    $destinationFile = Join-Path $DeploymentPath $entry.RelativePath
    $deployedHash = Get-ADLockoutMonitorSha256 -Path $destinationFile
    if ($deployedHash -ne $entry.SHA256) { throw "Deployed hash mismatch: $($entry.RelativePath)" }
    $deployedManifest += [pscustomobject]@{ RelativePath=$entry.RelativePath; SHA256=$deployedHash }
}
$manifest = [pscustomobject]@{ SchemaVersion=1; DeployedUtc=[datetime]::UtcNow.ToString('o'); SourcePath=$SourcePath; DeploymentPath=$DeploymentPath; Files=@($deployedManifest) }
[System.IO.File]::WriteAllText((Join-Path $DeploymentPath 'deployment-manifest.json'), ($manifest | ConvertTo-Json -Depth 10), (New-Object System.Text.UTF8Encoding($false)))
Set-PilotRuntimeAcl -Path $DeploymentPath -PilotSid $pilotSid -AdministratorsSid $administratorsSid
Test-PilotRuntimeAcl -Path $DeploymentPath -PilotSid $pilotSid -AdministratorsSid $administratorsSid

$powershellPath = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
if (-not (Test-Path -LiteralPath $powershellPath -PathType Leaf)) { throw "Windows PowerShell 5.1 was not found: $powershellPath" }
$agentPath = Join-Path $DeploymentPath 'ADLockoutMonitor_Agent.ps1'
  $action = New-ScheduledTaskAction -Execute $powershellPath -Argument ('-NoProfile -WindowStyle Hidden -File "{0}" -AgentExecutionContext ScheduledTask' -f $agentPath)
Set-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -Action $action -ErrorAction Stop | Out-Null
$updatedTask = Get-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction Stop
  if ($updatedTask.State -ne 'Disabled' -or $updatedTask.Settings.Enabled -ne $false -or $updatedTask.Principal.LogonType -ne 'Interactive' -or $updatedTask.Principal.RunLevel -ne 'Limited' -or $updatedTask.Settings.MultipleInstances -ne 'IgnoreNew' -or $updatedTask.Triggers.Count -ne 1 -or $updatedTask.Triggers[0].CimClass.CimClassName -ne 'MSFT_TaskLogonTrigger' -or $updatedTask.Actions.Count -ne 1 -or $updatedTask.Actions[0].Execute -ne $powershellPath -or $updatedTask.Actions[0].Arguments -notmatch '-NoProfile' -or $updatedTask.Actions[0].Arguments -notmatch '-WindowStyle Hidden' -or $updatedTask.Actions[0].Arguments -notmatch [regex]::Escape($agentPath) -or $updatedTask.Actions[0].Arguments -notmatch '-AgentExecutionContext ScheduledTask') { throw 'The Scheduled Task did not retain the approved lifecycle settings or deployed Agent action.' }
$updatedTaskXml = [xml](Export-ScheduledTask -TaskPath $TaskPath -TaskName $TaskName -ErrorAction Stop)
$updatedNamespaceManager = New-Object System.Xml.XmlNamespaceManager($updatedTaskXml.NameTable)
$updatedNamespaceManager.AddNamespace('task', 'http://schemas.microsoft.com/windows/2004/02/mit/task')
$updatedPrincipalSid = $updatedTaskXml.SelectSingleNode('/task:Task/task:Principals/task:Principal/task:UserId', $updatedNamespaceManager).InnerText
$updatedLogonUser = $updatedTaskXml.SelectSingleNode('/task:Task/task:Triggers/task:LogonTrigger/task:UserId', $updatedNamespaceManager).InnerText
if ($updatedPrincipalSid -ne $pilotSid.Value -or $updatedLogonUser -ine $PilotUser) { throw 'The Scheduled Task did not retain the approved pilot identity and logon trigger.' }

[pscustomobject]@{ DeploymentPath=$DeploymentPath; Files=@($deployedManifest); TaskPath=$TaskPath; TaskName=$TaskName; TaskAction=$updatedTask.Actions[0].Execute; TaskArguments=$updatedTask.Actions[0].Arguments; TaskState=$updatedTask.State } | Format-List
