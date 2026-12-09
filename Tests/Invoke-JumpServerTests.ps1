#requires -Version 5.1
[CmdletBinding()]param()
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$module=Import-Module (Join-Path $root 'Core\SupportTools.JumpServer.psm1') -Force -PassThru
$fixture=Join-Path $root ('tmp\jumpserver-'+[guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory -Path $fixture
$store=Join-Path $fixture 'JumpServers.json'
$script:Count=0
function Assert-Test($Value,$Message){if(-not $Value){throw $Message};$script:Count++}
function Assert-Throws([scriptblock]$Action,$Message){$threw=$false;try{& $Action|Out-Null}catch{$threw=$true;$script:LastFailure=$_};Assert-Test $threw $Message}
$credential=[pscredential]::new('EXAMPLE\login',(ConvertTo-SecureString 'synthetic' -AsPlainText -Force))
$admin=[pscredential]::new('EXAMPLE\ad2',(ConvertTo-SecureString 'synthetic' -AsPlainText -Force))
try {
 # Profile validation
 $p=New-SupportToolsJumpServerProfile ' Rio ' 'jump01.example.invalid' 'dc01.example.invalid' 'EXAMPLE\login'
 Assert-Test ($p.Name -eq 'Rio' -and $p.JumpServer -eq 'jump01.example.invalid') 'Profile fields must be trimmed and kept.'
 Assert-Test ((New-SupportToolsJumpServerProfile 'Direct' '' 'dc01.example.invalid' '').JumpServer -eq '') 'A blank jump server means a direct connection.'
 Assert-Throws {New-SupportToolsJumpServerProfile '' '' 'dc01.example.invalid' ''} 'A name is required.'
 Assert-Throws {New-SupportToolsJumpServerProfile 'x' '' '' ''} 'A domain controller is required.'
 Assert-Throws {New-SupportToolsJumpServerProfile 'x' 'bad host;rm' 'dc01.example.invalid' ''} 'Invalid jump server names are rejected.'
 Assert-Throws {New-SupportToolsJumpServerProfile 'x' '' 'dc01.example.invalid' "a`nb"} 'Multi-line user names are rejected.'

 # Store round trip, no secrets, upsert and duplicates
 Assert-Test (@((Get-SupportToolsJumpServerList -Path $store).Profiles).Count -eq 0) 'A missing store means an empty list.'
 $list=Set-SupportToolsJumpServerProfile -Profiles @() -Profile $p
 $list=Set-SupportToolsJumpServerProfile -Profiles $list -Profile (New-SupportToolsJumpServerProfile 'Paris' 'jump02.example.invalid' 'dc02.example.invalid' '')
 $list=Set-SupportToolsJumpServerProfile -Profiles $list -Profile (New-SupportToolsJumpServerProfile 'RIO' 'jump03.example.invalid' 'dc01.example.invalid' 'EXAMPLE\login')
 Assert-Test (@($list).Count -eq 2) 'Saving an existing name (any case) must replace it.'
 Save-SupportToolsJumpServerList -Profiles $list -LastUsed 'Paris' -Path $store
 $loaded=Get-SupportToolsJumpServerList -Path $store
 Assert-Test (@($loaded.Profiles).Count -eq 2 -and $loaded.LastUsed -eq 'Paris') 'The list and last used environment must round-trip.'
 Assert-Test ((Get-Content $store -Raw) -notmatch '(?i)password|synthetic') 'The store must never contain passwords.'
$plain=ConvertTo-SecureString 'Synthetic-Remembered-1' -AsPlainText -Force
$secret=ConvertTo-SupportToolsRememberedSecret -Password $plain
$remembered=New-SupportToolsJumpServerProfile 'Remembered' '' 'dc03.example.invalid' 'EXAMPLE\login' $secret
Save-SupportToolsJumpServerList -Profiles @($remembered) -LastUsed 'Remembered' -Path $store
$raw=Get-Content $store -Raw
Assert-Test ($raw -notmatch '(?i)synthetic-remembered') 'A remembered password must be stored only encrypted (DPAPI).'
$back=ConvertFrom-SupportToolsRememberedSecret -Secret (@((Get-SupportToolsJumpServerList -Path $store).Profiles)[0].Secret)
Assert-Test (([Net.NetworkCredential]::new('',$back)).Password -eq 'Synthetic-Remembered-1') 'A remembered password must round-trip for the same Windows user.'
Assert-Test ($null -eq (ConvertFrom-SupportToolsRememberedSecret -Secret 'abcd')) 'A damaged secret must be ignored, not thrown.'
Assert-Test ((New-SupportToolsJumpServerProfile 'x' '' 'dc.example.invalid' '' 'not hex!').Secret -eq '') 'A malformed secret must be dropped.'
 Assert-Throws {Save-SupportToolsJumpServerList -Profiles @($p,$p) -Path $store} 'Duplicate names must not be saved.'
 [IO.File]::WriteAllText($store,'{"Schema":1,"LastUsed":"x","Profiles":[{"Name":"ok","JumpServer":"","DomainController":"dc.example.invalid","UserName":""},{"Name":"","DomainController":"bad host"}]}')
 Assert-Test (@((Get-SupportToolsJumpServerList -Path $store).Profiles).Count -eq 1) 'Damaged entries are skipped without blocking the tool.'

 # Command routing (direct mode), mocked inside the module only
 & $module {
  $script:Calls=New-Object System.Collections.Generic.List[object]
  function script:Get-ADDomain { param($Server,$Credential,$ErrorAction) $script:Calls.Add([pscustomobject]@{Command='Get-ADDomain';Server=$Server;User=$Credential.UserName}); [pscustomobject]@{DNSRoot='example.invalid'} }
  function script:Set-ADObject { param($Server,$Identity,$Replace,$Credential,$ErrorAction) $script:Calls.Add([pscustomobject]@{Command='Set-ADObject';Server=$Server;User=$Credential.UserName}) }
  function script:New-PSSession { param($ComputerName,$Credential,$ErrorAction) throw 'WinRM cannot process the request. ... add the destination computer to the TrustedHosts configuration setting.' }
 }
 $direct=New-SupportToolsJumpServerProfile 'Direct' '' 'dc01.example.invalid' 'EXAMPLE\login'
 $context=Connect-SupportToolsAdEnvironment -Profile $direct -Credential $credential
 Assert-Test ($context.Domain -eq 'example.invalid' -and -not $context.Session) 'A direct environment validates with a domain read.'
 Invoke-SupportToolsAdCommand -Context $context -Command Set-ADObject -Parameters @{Server='other.invalid';Identity='x';Replace=@{a=1}} -Credential $admin
 $calls=& $module {$script:Calls}
 Assert-Test ($calls[0].Server -eq 'dc01.example.invalid' -and $calls[0].User -eq 'EXAMPLE\login') 'Reads use the selected DC and the login credential.'
 Assert-Test ($calls[1].Server -eq 'dc01.example.invalid' -and $calls[1].User -eq 'EXAMPLE\ad2') 'Writes are pinned to the selected DC and use the supplied admin credential.'
 Assert-Throws {Invoke-SupportToolsAdCommand -Context $context -Command 'Remove-ADObject'} 'Commands outside the allow-list are rejected.'
 $jump=New-SupportToolsJumpServerProfile 'Jump' 'jump01.example.invalid' 'dc01.example.invalid' 'EXAMPLE\login'
 Assert-Throws {Connect-SupportToolsAdEnvironment -Profile $jump -Credential $credential} 'Jump server failures must be reported.'
 Assert-Test ($script:LastFailure.Exception.Message -match 'TrustedHosts' -and $script:LastFailure.Exception.Message -match 'jump01') 'A workgroup TrustedHosts failure must be explained.'
 # Domain controller lookup for the first registration (read-only, offline with a stand-in cmdlet).
 function global:Get-ADDomainController { param($Filter,$Server,$Credential,$ErrorAction)
  [pscustomobject]@{HostName='zz1.example.test';Name='ZZ1';Site='Site-B';IsGlobalCatalog=$true;IsReadOnly=$false;OperatingSystem='Windows Server'}
  [pscustomobject]@{HostName='aa1.example.test';Name='AA1';Site='Site-A';IsGlobalCatalog=$false;IsReadOnly=$false;OperatingSystem='Windows Server'}
  [pscustomobject]@{HostName='ro1.example.test';Name='RO1';Site='Site-A';IsGlobalCatalog=$false;IsReadOnly=$true;OperatingSystem='Windows Server'} }
 try {
  $dcs=@(Find-SupportToolsDomainControllers -Seed 'example.test')
  Assert-Test ($dcs.Count -eq 2) 'Read-only domain controllers must not be offered.'
  Assert-Test ($dcs[0].Site -eq 'Site-A' -and $dcs[1].Site -eq 'Site-B') 'Domain controllers must be listed by site and name.'
  Assert-Test ($dcs[0].HostName -eq 'aa1.example.test' -and $dcs[1].GlobalCatalog -eq 'GC') 'Host name and global catalog flag must be reported.'
 } finally { Remove-Item Function:\Get-ADDomainController -ErrorAction SilentlyContinue }
 "PASS: $script:Count jump server assertions; validation, secret-free store, routing, connection failures and domain controller lookup."
} finally { Remove-Item -LiteralPath $fixture -Recurse -Force -ErrorAction SilentlyContinue }
