#requires -Version 5.1
[CmdletBinding()]param()
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$module=Import-Module (Join-Path $root 'Core\SupportTools.EntraLookup.psm1') -Force -PassThru
$script:Count=0
function Assert-Test($Value,$Message){if(-not $Value){throw $Message};$script:Count++}
# Graph is mocked inside the module only; no tenant is contacted.
& $module {
 $script:Requests=New-Object System.Collections.Generic.List[string]
 $script:Devices=@(); $script:Users=@()
 function script:Invoke-MgGraphRequest {
  param($Method,$Uri,$Headers,$OutputType,$ErrorAction)
  if ($Method -ne 'GET') { throw 'Entra lookup must be read-only.' }
  $script:Requests.Add([Uri]::UnescapeDataString($Uri))
  if ($Uri -like '*/deviceManagement/managedDevices?*') {
   if ($script:IntuneFail) { throw 'Response status code does not indicate success: Forbidden (403).' }
   $u=[Uri]::UnescapeDataString($Uri)
   return @{ value = @($script:Managed | Where-Object { $u -match [regex]::Escape("'$($_.azureADDeviceId)'") -or $u -match [regex]::Escape("deviceName eq '$($_.deviceName)'") }) }
  }
  if ($Headers.ConsistencyLevel -ne 'eventual') { throw 'Advanced query header missing.' }
  if ($Uri -like '*/v1.0/devices?*') { return @{ value = $script:Devices } }
  return @{ value = $script:Users }
 }
}
function Set-Graph($Devices,$Users){& $module {param($d,$u) $script:Devices=$d;$script:Users=$u;$script:Requests.Clear()} $Devices $Users}
function Get-Requests{& $module {@($script:Requests)}}

Set-Graph @(
 @{id='old';displayName='BR8B56294';accountEnabled=$true;trustType='AzureAd';approximateLastSignInDateTime='2026-01-01T00:00:00Z'},
 @{id='new';displayName='BR8B56294';accountEnabled=$true;trustType='AzureAd';operatingSystem='Windows';operatingSystemVersion='10.0.26200';approximateLastSignInDateTime='2026-12-08T10:00:00Z';onPremisesSyncEnabled=$null}
) @()
$r=Find-SupportToolsEntraObject 'BR8B56294'
Assert-Test ($r.Kind -eq 'Device' -and $r.Id -eq 'new' -and $r.Count -eq 2) 'The most recently active device must be selected.'
Assert-Test ($r.Details['Join type'] -eq 'Entra joined' -and -not $r.SyncedFromAd) 'Cloud-only join type must be reported.'
Assert-Test (@(Get-Requests).Count -eq 1 -and @(Get-Requests)[0] -match "displayName eq 'BR8B56294'") 'A device match must not query users.'

Set-Graph @() @(@{id='u1';displayName='Test User';userPrincipalName='t.user@example.invalid';accountEnabled=$false;onPremisesSyncEnabled=$true})
$r=Find-SupportToolsEntraObject 'tuser'
Assert-Test ($r.Kind -eq 'User' -and $r.Enabled -eq $false -and $r.SyncedFromAd) 'User fallback must report status and sync origin.'
Assert-Test (@(Get-Requests)[1] -match "onPremisesSamAccountName eq 'tuser' or mailNickname eq 'tuser'") 'Names must search on-premises account and nickname.'

Set-Graph @() @()
Assert-Test ($null -eq (Find-SupportToolsEntraObject 't.user@example.invalid')) 'No match must return null.'
Assert-Test (@(Get-Requests).Count -eq 1 -and @(Get-Requests)[0] -match "userPrincipalName eq 't.user@example.invalid'") 'An UPN must skip the device query.'

Set-Graph @() @()
$null=Find-SupportToolsEntraObject "o'brien"
Assert-Test (@(Get-Requests)[0] -match "displayName eq 'o''brien'") 'OData quotes must be escaped.'
$threw=$false;try{Find-SupportToolsEntraObject '   '}catch{$threw=$true};Assert-Test $threw 'Blank names must be rejected.'

# Intune managed-device data.
$entraId='3f2504e0-4f89-11d3-9a0c-0305e82c3301'
function Set-Intune($Managed,[switch]$Fail){& $module {param($m,$f) $script:Managed=$m;$script:IntuneFail=$f;$script:Requests.Clear()} $Managed ([bool]$Fail)}
Set-Intune @(
 @{id='m-old';azureADDeviceId=$entraId;deviceName='BR8B56294';lastSyncDateTime='2026-01-01T00:00:00Z';complianceState='noncompliant'},
 @{id='m-new';azureADDeviceId=$entraId;deviceName='BR8B56294';lastSyncDateTime='2026-12-08T09:00:00Z';complianceState='compliant';userDisplayName='Test User';userPrincipalName='t.user@example.invalid';serialNumber='SN-FIXTURE';manufacturer='Dell Inc.';model='Latitude';operatingSystem='Windows';osVersion='10.0.26200';freeStorageSpaceInBytes=107374182400;totalStorageSpaceInBytes=274877906944;isEncrypted=$true}
)
$i=Get-SupportToolsIntuneDevice -AzureAdDeviceId $entraId -Name 'BR8B56294'
Assert-Test ($i.Id -eq 'm-new' -and $i.Count -eq 2) 'The most recent Intune check-in must be selected.'
Assert-Test ($i.Details['Primary user'] -eq 'Test User (t.user@example.invalid)' -and $i.Details['Compliance'] -eq 'compliant' -and $i.Details['Serial number'] -eq 'SN-FIXTURE') 'Primary user, compliance and serial must be filled.'
Assert-Test ($i.Details['Storage free'] -eq '100 GB of 256 GB' -and $i.Details['OS version'] -eq 'Windows 10.0.26200') 'Storage and OS must be formatted.'
Assert-Test (@(Get-Requests).Count -eq 1 -and @(Get-Requests)[0] -match "azureADDeviceId eq '$entraId'") 'The Entra device ID must be matched first.'
Set-Intune @(@{id='m-name';azureADDeviceId='';deviceName="o'brien-pc";lastSyncDateTime='2026-12-08T09:00:00Z'})
$i=Get-SupportToolsIntuneDevice -AzureAdDeviceId $entraId -Name "o'brien-pc"
Assert-Test ($i.Id -eq 'm-name' -and @(Get-Requests)[1] -match "deviceName eq 'o''brien-pc'") 'The device name must be the escaped fallback.'
Set-Intune @()
Assert-Test ($null -eq (Get-SupportToolsIntuneDevice -AzureAdDeviceId $entraId -Name 'NOT-ENROLLED')) 'A device not enrolled in Intune must return null.'
Assert-Test ($null -eq (Get-SupportToolsIntuneDevice -AzureAdDeviceId "x' or 1 eq 1" -Name '') ) 'A malformed device ID must never reach the filter.'
Set-Intune @() -Fail
$threw=$false;try{Get-SupportToolsIntuneDevice -AzureAdDeviceId $entraId}catch{$threw=$_.Exception.Message -match '403'};Assert-Test $threw 'Permission failures must be reported to the caller.'

# Intune devices of a user, with the last logged-on user (beta usersLoggedOn).
$userId='11111111-1111-1111-1111-111111111111'; $otherId='22222222-2222-2222-2222-222222222222'
$md1='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'; $md2='bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'
& $module {
 param($u,$o,$m1,$m2)
 $script:UserCalls=0; $script:Ids=@{u=$u;o=$o;m1=$m1;m2=$m2}
 function script:Invoke-MgGraphRequest {
  param($Method,$Uri,$Headers,$OutputType,$ErrorAction)
  if ($Method -ne 'GET') { throw 'Intune lookup must be read-only.' }
  $u=$script:Ids.u; $o=$script:Ids.o; $m1=$script:Ids.m1; $m2=$script:Ids.m2
  $x=[Uri]::UnescapeDataString($Uri)
  if ($x -like "*/v1.0/users/$u/managedDevices*") { return @{ value=@(
   @{id=$m1;deviceName='OLD-PC';complianceState='noncompliant';lastSyncDateTime='2026-01-01T10:00:00Z';operatingSystem='Windows';osVersion='10.0.19045';manufacturer='HP';model='EliteBook';serialNumber='SN1'},
   @{id=$m2;deviceName='NEW-PC';complianceState='compliant';lastSyncDateTime='2026-12-08T09:00:00Z';operatingSystem='Windows';osVersion='10.0.26200';manufacturer='Dell';model='Latitude';serialNumber='SN2'}) } }
  if ($x -like "*/beta/deviceManagement/managedDevices/$m2*usersLoggedOn*") { return @{ id=$m2; usersLoggedOn=@(@{userId=$u;lastLogOnDateTime='2026-12-01T08:00:00Z'},@{userId=$o;lastLogOnDateTime='2026-12-08T08:30:00Z'}) } }
  if ($x -like "*/beta/deviceManagement/managedDevices/$m1*") { throw 'Synthetic beta failure.' }
  if ($x -like "*/v1.0/users/$o*") { $script:UserCalls++; return @{ displayName='Other Person'; userPrincipalName='o.person@example.invalid' } }
  throw "Unexpected request: $x"
 }
} $userId $otherId $md1 $md2
$list=@(Get-SupportToolsIntuneUserDevices -UserId $userId)
Assert-Test ($list.Count -eq 2 -and $list[0].DeviceName -eq 'NEW-PC' -and $list[0].Total -eq 2) 'User devices must be listed newest check-in first.'
Assert-Test ($list[0].Compliance -eq 'compliant' -and $list[0].LastCheckIn -match '^2026-12-0[78] ' -and $list[0].Model -eq 'Dell Latitude' -and $list[0].SerialNumber -eq 'SN2') 'Compliance, check-in, model and serial must be filled.'
Assert-Test ($list[0].LastLoggedOnUser -match '^Other Person \(o\.person@example\.invalid\) at 2026-12-0[78] ') "The most recent logged-on user must be resolved by name. Got: $($list[0].LastLoggedOnUser)"
Assert-Test ($null -eq $list[1].LastLoggedOnUser -and $list[1].DeviceName -eq 'OLD-PC') 'A failed last-user lookup must not hide the device.'
$threw=$false;try{Get-SupportToolsIntuneUserDevices -UserId "x' or 1 eq 1"}catch{$threw=$true};Assert-Test $threw 'A malformed user ID must be rejected.'

# Direct REST replacements for Get-MgDevice / Get-MgDeviceMemberOf used by the tools.
$graph=Import-Module (Join-Path $root 'Core\SupportTools.Graph.psm1') -Force -PassThru
& $graph {
 $script:Calls=New-Object System.Collections.Generic.List[object]; $script:Fail=$false
 function script:Invoke-MgGraphRequest {
  param($Method,$Uri,$Headers,$OutputType,$ErrorAction)
  if ($Method -ne 'GET') { throw 'Device reads must be read-only.' }
  $script:Calls.Add(@{Uri=[Uri]::UnescapeDataString($Uri);Headers=$Headers})
  if ($script:Fail) { throw 'Synthetic Graph failure (403).' }
  if ($Uri -like '*memberOf*' -and $Uri -notlike '*page2*') { return @{ value=@(@{id='g1';displayName='Laptops';'@odata.type'='#microsoft.graph.group'}); '@odata.nextLink'='https://graph.microsoft.com/v1.0/page2/memberOf' } }
  if ($Uri -like '*page2*') { return @{ value=@(@{id='g2';displayName='Brazil'}) } }
  return @{ value=@(@{id='d1';deviceId='e1';displayName='BR8B56294';accountEnabled=$true}) }
 }
}
function Get-GraphCalls{& $graph {foreach($c in $script:Calls){$c}}}
$d=@(Get-SupportToolsGraphDevice -Filter "displayName eq 'BR8B56294'" -Property @('id','displayName') -ConsistencyLevel eventual -ErrorAction Stop)
$call=@(Get-GraphCalls)[0]
Assert-Test ($d.Count -eq 1 -and $d[0].DisplayName -eq 'BR8B56294' -and $d[0].Id -eq 'd1' -and $d[0].AccountEnabled) 'Devices must expose the same properties the SDK cmdlet returned.'
Assert-Test ($call.Uri -match "/devices\?\`$filter=displayName eq 'BR8B56294'&\`$select=id,displayName&\`$count=true" -and $call.Headers.ConsistencyLevel -eq 'eventual') 'Filter, select and advanced query header must be sent.'
$null=@(Get-SupportToolsGraphDevice -Search '"displayName:BR8B"' -Property 'id' -ConsistencyLevel eventual)
Assert-Test (@(Get-GraphCalls)[1].Uri -match '\$search="displayName:BR8B"') 'Search must be sent as $search.'
$g=@(Get-SupportToolsGraphDeviceMemberOf -DeviceId '3f2504e0-4f89-11d3-9a0c-0305e82c3301' -All -ErrorAction Stop)
Assert-Test ($g.Count -eq 2 -and $g[0].AdditionalProperties.ContainsKey('displayName') -and $g[0].AdditionalProperties['displayName'] -eq 'Laptops' -and $g[1].DisplayName -eq 'Brazil') 'Group membership must follow paging and keep the SDK shape.'
$threw=$false;try{Get-SupportToolsGraphDeviceMemberOf -DeviceId "x' or 1 eq 1" -All}catch{$threw=$true};Assert-Test $threw 'A malformed device ID must be rejected.'
& $graph {$script:Fail=$true}
Assert-Test (@(Get-SupportToolsGraphDevice -Search '"displayName:X"' -ErrorAction SilentlyContinue).Count -eq 0) 'SilentlyContinue must return nothing on failure, like the SDK call.'
$threw=$false;try{Get-SupportToolsGraphDevice -Filter "displayName eq 'X'" -ErrorAction Stop}catch{$threw=$_.Exception.Message -match '403'};Assert-Test $threw 'Stop must report Graph failures.'
"PASS: $script:Count Entra lookup assertions; device/user fallback, Intune data, direct device/group reads, duplicates, escaping and read-only requests."
