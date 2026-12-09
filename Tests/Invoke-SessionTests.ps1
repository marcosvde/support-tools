#requires -Version 5.1
[CmdletBinding()]param()
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$script:Count=0
function Assert-Test($Value,$Message){if(-not $Value){throw $Message};$script:Count++}
$variable='SUPPORTTOOLS_SESSION'
$original=[Environment]::GetEnvironmentVariable($variable,'Process')
try {
 [Environment]::SetEnvironmentVariable($variable,$null,'Process')
 Import-Module (Join-Path $root 'Core\SupportTools.Session.psm1') -Force
 Assert-Test ($null -eq (Get-SupportToolsSession)) 'No session must be reported when nothing was published.'
 Assert-Test ((Get-SupportToolsSessionServer -Default 'ELCORP.GROUP') -eq 'ELCORP.GROUP') 'The default server must be kept without a session.'

 $secret=ConvertTo-SecureString 'synthetic-value' -AsPlainText -Force
 $context=[pscustomobject]@{Profile=[pscustomobject]@{Name='Rio';JumpServer='';DomainController='dc01.example.invalid';UserName='EXAMPLE\login'};Credential=[pscredential]::new('EXAMPLE\login',$secret)}
 Publish-SupportToolsSession -Context $context
 $raw=[Environment]::GetEnvironmentVariable($variable,'Process')
 Assert-Test ($raw -and $raw -notmatch 'synthetic-value') 'The published session must not contain the clear-text password.'
 $session=Get-SupportToolsSession
 Assert-Test ($session.Profile.DomainController -eq 'dc01.example.invalid' -and $session.Credential.UserName -eq 'EXAMPLE\login') 'The session must round-trip profile and user.'
 Assert-Test ($session.Credential.GetNetworkCredential().Password -eq 'synthetic-value') 'The password must round-trip through DPAPI.'

 # A child process inherits the session and the AD session module uses it without prompting.
 $probe=Join-Path $env:TEMP ('session-probe-'+[guid]::NewGuid().ToString('N')+'.ps1')
 [IO.File]::WriteAllText($probe,"Import-Module '$root\Core\SupportTools.AdSession.psm1' -Force; `$c=Get-RiversideADReadCredential; '{0}|{1}' -f `$c.UserName,(Get-SupportToolsDirectoryServer -Default 'ELCORP.GROUP')")
 try { $child=& "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File $probe } finally { Remove-Item $probe -Force -ErrorAction SilentlyContinue }
 Assert-Test ($child -eq 'EXAMPLE\login|dc01.example.invalid') "A child tool must inherit the sign-in and domain controller. Got: $child"

 [Environment]::SetEnvironmentVariable($variable,'{"Schema":1,"UserName":"x","DomainController":"dc","Secret":"not-dpapi"}','Process')
 Assert-Test ($null -eq (Get-SupportToolsSession)) 'An unreadable secret must be ignored, not thrown.'
 Clear-SupportToolsSession
 Assert-Test ($null -eq [Environment]::GetEnvironmentVariable($variable,'Process')) 'Sign out must remove the session.'

 # AD2 / AD3 accounts signed in once in the dashboard.
 Clear-SupportToolsAdminCredential
 Assert-Test ($null -eq (Get-SupportToolsAdminCredential -Type AD2)) 'No AD2 account must be reported before sign-in.'
 Publish-SupportToolsAdminCredential -Type AD2 -Credential ([pscredential]::new('EXAMPLE\ad2-login',(ConvertTo-SecureString 'synthetic-ad2' -AsPlainText -Force)))
 Assert-Test ([Environment]::GetEnvironmentVariable('SUPPORTTOOLS_ADMIN_AD2','Process') -notmatch 'synthetic-ad2') 'The shared AD2 password must be DPAPI protected.'
 $ad2=Get-SupportToolsAdminCredential -Type AD2
 Assert-Test ($ad2.UserName -eq 'EXAMPLE\ad2-login' -and $ad2.GetNetworkCredential().Password -eq 'synthetic-ad2') 'The AD2 account must round-trip.'
 Assert-Test ($null -eq (Get-SupportToolsAdminCredential -Type AD3)) 'AD3 must stay separate from AD2.'
 $probe=Join-Path $env:TEMP ('admin-probe-'+[guid]::NewGuid().ToString('N')+'.ps1')
 [IO.File]::WriteAllText($probe,"Import-Module '$root\Core\SupportTools.Credentials.psm1' -Force; `$c=Read-SupportToolsCredential -Message 'Enter AD2 credentials'; `$c.UserName")
 try { $child=& "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File $probe } finally { Remove-Item $probe -Force -ErrorAction SilentlyContinue }
 Assert-Test ($child -eq 'EXAMPLE\ad2-login') "A tool's AD2 prompt must reuse the dashboard account without asking. Got: $child"
 Import-Module (Join-Path $root 'Core\SupportTools.Credentials.psm1') -Force
 Assert-Test ($null -eq (Get-SupportToolsSharedAdminCredential -Message 'Enter AD3 credentials')) 'An AD3 prompt must not receive the AD2 account.'
 Assert-Test ($null -eq (Get-SupportToolsSharedAdminCredential -Message 'Enter printer credentials')) 'Other prompts must never receive an admin account.'
 [Environment]::SetEnvironmentVariable('SUPPORTTOOLS_ADMIN_AD3','{"Schema":1,"UserName":"x","Secret":"not-dpapi"}','Process')
 Assert-Test ($null -eq (Get-SupportToolsAdminCredential -Type AD3)) 'A damaged admin secret must be ignored.'
 Clear-SupportToolsAdminCredential
 Assert-Test ($null -eq (Get-SupportToolsAdminCredential -Type AD2) -and $null -eq [Environment]::GetEnvironmentVariable('SUPPORTTOOLS_ADMIN_AD3','Process')) 'Admin sign out must remove both accounts.'
 # Remembered AD2 / AD3 accounts (opt-in, DPAPI), using a temporary store path.
 $store=Join-Path $env:TEMP ('admin-store-'+[guid]::NewGuid().ToString('N')+'.json')
 try {
  Assert-Test ($null -eq (Get-SupportToolsSavedAdminCredential -Type AD2 -Path $store)) 'Nothing must be remembered before saving.'
  Save-SupportToolsSavedAdminCredential -Type AD2 -Credential ([pscredential]::new('EXAMPLE\ad2-saved',(ConvertTo-SecureString 'synthetic-saved-2' -AsPlainText -Force))) -Path $store
  Save-SupportToolsSavedAdminCredential -Type AD3 -Credential ([pscredential]::new('EXAMPLE\ad3-saved',(ConvertTo-SecureString 'synthetic-saved-3' -AsPlainText -Force))) -Path $store
  Assert-Test ((Get-Content $store -Raw) -notmatch 'synthetic-saved') 'The remembered passwords must be stored encrypted only.'
  $a2=Get-SupportToolsSavedAdminCredential -Type AD2 -Path $store; $a3=Get-SupportToolsSavedAdminCredential -Type AD3 -Path $store
  Assert-Test ($a2.UserName -eq 'EXAMPLE\ad2-saved' -and $a2.GetNetworkCredential().Password -eq 'synthetic-saved-2' -and $a3.GetNetworkCredential().Password -eq 'synthetic-saved-3') 'Both remembered accounts must round-trip separately.'
  Remove-SupportToolsSavedAdminCredential -Type AD2 -Path $store
  Assert-Test ($null -eq (Get-SupportToolsSavedAdminCredential -Type AD2 -Path $store) -and $null -ne (Get-SupportToolsSavedAdminCredential -Type AD3 -Path $store)) 'Forgetting AD2 must keep AD3.'
  [IO.File]::WriteAllText($store,'{"Schema":1,"AD3":{"UserName":"x","Secret":"zz-not-hex"}}')
  Assert-Test ($null -eq (Get-SupportToolsSavedAdminCredential -Type AD3 -Path $store)) 'A malformed remembered secret must be ignored.'
  [IO.File]::WriteAllText($store,'{broken')
  Assert-Test ($null -eq (Get-SupportToolsSavedAdminCredential -Type AD2 -Path $store)) 'A damaged store must be ignored, not thrown.'
  Save-SupportToolsSavedAdminCredential -Type AD2 -Credential ([pscredential]::new('EXAMPLE\ad2-again',(ConvertTo-SecureString 'synthetic-saved-2b' -AsPlainText -Force))) -Path $store
  Remove-SupportToolsSavedAdminCredential -Path $store
  Assert-Test (-not (Test-Path $store)) 'Forgetting everything must remove the store file.'
 } finally { Remove-Item $store,($store+'.tmp') -Force -ErrorAction SilentlyContinue }
 "PASS: $script:Count session assertions; DPAPI round-trip, inheritance by tools, AD2/AD3 sharing and remembering, damaged values and sign out."
} finally {
 [Environment]::SetEnvironmentVariable($variable,$original,'Process')
 foreach($name in 'SUPPORTTOOLS_ADMIN_AD2','SUPPORTTOOLS_ADMIN_AD3'){[Environment]::SetEnvironmentVariable($name,$null,'Process')}
}
