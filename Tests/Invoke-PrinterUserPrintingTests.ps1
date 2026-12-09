#requires -Version 5.1
[CmdletBinding()]param()
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName System.Printing
Add-Type -AssemblyName ReachFramework
$root=Split-Path -Parent $PSScriptRoot
$path=Join-Path $root 'PrinterManagement\SupportTools.PrinterUserPrinting.psm1'
Import-Module $path -Force
$module=Get-Module SupportTools.PrinterUserPrinting
$realSessionAssertion=& $module {${function:Assert-PrinterUserSession}}
$script:Count=0
function Assert-Test {param([bool]$Condition,[string]$Message)if(-not $Condition){throw $Message};$script:Count++}
$fixtureRoot=Join-Path $root ('tmp\printer-user-tests\'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $fixtureRoot -Force|Out-Null
$ticketText=@'
<psf:PrintTicket xmlns:psf="http://schemas.microsoft.com/windows/2003/08/printing/printschemaframework" xmlns:psk="http://schemas.microsoft.com/windows/2003/08/printing/printschemakeywords" xmlns:l="urn:fixture:lexmark" version="1"><psf:Feature name="psk:JobOutputBin"><psf:Option name="l:LxkOutputBin3"/></psf:Feature><psf:Feature name="psk:PageOrientation"><psf:Option name="psk:Portrait"/></psf:Feature><psf:Feature name="psk:JobDuplexAllDocumentsContiguously"><psf:Option name="psk:TwoSidedLongEdge"/></psf:Feature></psf:PrintTicket>
'@
$capsText=@'
<psf:PrintCapabilities xmlns:psf="http://schemas.microsoft.com/windows/2003/08/printing/printschemaframework" xmlns:psk="http://schemas.microsoft.com/windows/2003/08/printing/printschemakeywords" xmlns:l="urn:fixture:lexmark" version="1"><psf:Feature name="psk:JobOutputBin"><psf:Option name="l:LxkStandardOut"/><psf:Option name="l:LxkOutputBin3"/><psf:Option name="l:LxkOutputBin4"/></psf:Feature></psf:PrintCapabilities>
'@
$session=[pscustomobject]@{Account='EXAMPLE\Fixture';Sid='S-1-5-21-1-2-3-1001';SessionId=1;LogonTime=12345}
$row=[pscustomobject]@{PrinterName='Fixture printer';DriverName='Fixture driver';PortName='fixture-port';PortIPAddress=''}
$choice=[pscustomobject]@{FeatureNamespace='http://schemas.microsoft.com/windows/2003/08/printing/printschemakeywords';FeatureName='JobOutputBin';OptionNamespace='urn:fixture:lexmark';OptionName='LxkOutputBin4';Display='Bin 4'}

& $module {
    function script:Initialize-PrinterUserNative {}
    function script:Assert-PrinterUserSession {param($Session,[switch]$CurrentProcess)$script:F.SessionChecks++;if($script:F.Mode -eq 'Logoff' -and $script:F.SessionChecks -ge 2){throw 'Fixture logoff.'}}
    function script:Assert-PrinterUserRow {param($Row)$script:F.RowChecks++;if($script:F.Mode -eq 'StaleRow'){throw 'Fixture changed printer.'}}
    function script:Get-PrinterOutputDiscovery {param($Row)[pscustomobject]@{State='Unknown';Reason='FixtureUnavailable';Address=$Row.PortIPAddress;Identity='';Outputs=@()}}
    function script:New-FixtureTicket {param([string]$Text)$s=[IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($Text));try{return [System.Printing.PrintTicket]::new($s)}finally{$s.Dispose()}}
    function script:Read-PrinterUserDevMode {
        param($Name)$script:F.Reads++
        if($script:F.Saved){if($script:F.Mode -eq 'AfterSaveMismatch'){return ,([byte[]]@(1))};return ,([byte[]]@(2))}
        if($script:F.Mode -eq 'StalePreferences' -and $script:F.Reads -ge 2){return ,([byte[]]@(3))}
        return ,([byte[]]@(1))
    }
    function script:Test-PrinterUserDevMode {param($Name,$Bytes)if($script:F.Mode -eq 'DriverReject'){throw 'Fixture validation rejected.'};if($script:F.Mode -eq 'OtherPreference'){return ,([byte[]]@(3))};if($script:F.Mode -eq 'WrongBin'){return ,([byte[]]@(1))};return ,$Bytes}
    function script:Save-PrinterUserDevMode {param($Name,$Bytes)$script:F.Saves++;if($script:F.Mode -eq 'WriteDenied'){throw 'Fixture denied.'};$script:F.Saved=$true}
    function script:Send-PrinterUserTestDocument {param($Name,$Bytes,$Lines)$script:F.Pages++;$script:F.Lines=$Lines;$script:F.PrintBytes=$Bytes;if($script:F.Mode -eq 'PrintFailure'){throw 'Fixture print failure.'};if($script:F.Mode -eq 'NoJob'){return 0};return 7}
    function script:Get-Service {param($Name,$ErrorAction)[pscustomobject]@{Status=$(if($script:F.Mode -eq 'Stopped'){'Stopped'}else{'Running'})}}
    function script:New-PrinterUserConverter {
        param($Name)$c=[pscustomobject]@{}
        $c|Add-Member ScriptMethod ConvertDevModeToPrintTicket {
            param($Bytes,$Scope)
            if($Bytes[0] -eq 2){return $script:F.Candidate.Clone()}
            if($Bytes[0] -eq 3){return New-FixtureTicket ($script:F.TicketText.Replace('psk:Portrait','psk:Landscape'))}
            return New-FixtureTicket $script:F.TicketText
        }
        $c|Add-Member ScriptMethod ConvertPrintTicketToDevMode {param([System.Printing.PrintTicket]$Ticket,[System.Printing.Interop.BaseDevModeType]$Base,[System.Printing.PrintTicketScope]$Scope)$script:F.BaseBytes=$Base;$script:F.Candidate=$Ticket.Clone();return ,([byte[]]@(2))}
        $c|Add-Member ScriptMethod Dispose {$script:F.ConverterDisposed++}
        return $c
    }
    function script:New-PrinterUserQueue {
        param($Name)if($script:F.Mode -eq 'QueueDenied'){throw 'Fixture queue read denied.'}
        $q=[pscustomobject]@{};$s=[pscustomobject]@{}
        $q|Add-Member ScriptMethod GetPrintCapabilitiesAsXml {param($Ticket)return [IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($script:F.CapsText))}
        $q|Add-Member ScriptMethod MergeAndValidatePrintTicket {param($Base,$Delta)[pscustomobject]@{ConflictStatus=$(if($script:F.Mode -eq 'Conflict'){[System.Printing.ConflictStatus]::ConflictResolved}else{[System.Printing.ConflictStatus]::NoConflict});ValidatedPrintTicket=$Delta}}
        $q|Add-Member ScriptMethod Dispose {$script:F.QueueDisposed++};$s|Add-Member ScriptMethod Dispose {$script:F.ServerDisposed++}
        return [pscustomobject]@{Queue=$q;Server=$s}
    }
}

function Test-Core {
    param([string]$Action,[string]$Mode,[bool]$Fail)
    $f=@{Mode='Read';TicketText=$ticketText;CapsText=$capsText;Reads=0;SessionChecks=0;RowChecks=0;Saves=0;Pages=0;Saved=$false;Candidate=$null;ConverterDisposed=0;QueueDisposed=0;ServerDisposed=0;Lines=@();PrintBytes=$null;BaseBytes=$null}
    if($Mode -eq 'SnapshotMismatch'){$f.TicketText=$f.TicketText.Replace('</psf:PrintTicket>','<psf:ParameterInit name="psk:PageDevmodeSnapshot"><psf:Value>AA==</psf:Value></psf:ParameterInit></psf:PrintTicket>')}
    $testRow=$row.PSObject.Copy();if($Mode -eq 'VirtualQueue'){$testRow.DriverName='Microsoft Print to PDF'}
    & $module {param($Fixture)$script:F=$Fixture} $f
    $seed=& $module {param($R,$S)Invoke-PrinterUserCore ReadPreferences $R $S} $testRow $session
    Assert-Test ($seed.OutputBin -eq 'Bin 3' -and $seed.Options.Count -eq 3 -and $seed.Fingerprint.Length -eq 64) 'Real ticket parsing must recognize the saved user Bin 3 and capability choices.'
    $f.Mode=$Mode;$f.Reads=0;$f.SessionChecks=0;$f.RowChecks=0;$f.ConverterDisposed=0;$f.QueueDisposed=0;$f.ServerDisposed=0
    $fingerprint=if($Mode -eq 'StaleFingerprint'){'B'*64}else{$seed.Fingerprint}
    $failed=$false;$result=$null
    try{$result=& $module {param($A,$R,$S,$C,$H)Invoke-PrinterUserCore $A $R $S $C $H} $Action $testRow $session $choice $fingerprint}catch{$failed=$true}
    Assert-Test ($failed -eq $Fail) "Core outcome mismatch: $Action/$Mode."
    if($Mode -ne 'StaleRow'){Assert-Test ($f.ConverterDisposed -eq 1) 'Converter must be disposed on every completed or failed read/write.'}
    if($Mode -notin @('StaleRow','QueueDenied')){Assert-Test ($f.QueueDisposed -eq 1 -and $f.ServerDisposed -eq 1) 'Queue and server handles must be released.'}
    if(-not $Fail -and $Action -eq 'SetOutputBin'){Assert-Test ($result.Status -eq 'Completed' -and $result.OutputBin -eq 'Bin 4' -and $f.Saves -eq 1 -and $f.BaseBytes -eq [System.Printing.Interop.BaseDevModeType]::UserDefault) 'Setting a bin must merge against user defaults through the supported provider API and verify the saved preference.'}
    if(-not $Fail -and $Action -eq 'PrintTestPage'){Assert-Test ($result.Status -eq 'Submitted' -and $result.JobId -eq 7 -and $f.Pages -eq 1 -and $f.PrintBytes[0] -eq 1 -and ($f.Lines -join '|') -like '*EXAMPLE\Fixture*Bin 3*') 'Actual test-document orchestration must use the user DEVMODE and confirmed job ID.'}
    if($Fail -and $Mode -notin @('WriteDenied','AfterSaveMismatch','PrintFailure','NoJob')){Assert-Test ($f.Saves -eq 0 -and $f.Pages -eq 0) 'Preflight, stale and driver failures must submit no preference/print change.'}
}
Test-Core ReadPreferences Success $false
Test-Core SetOutputBin Success $false
Test-Core PrintTestPage Success $false
foreach($mode in @('StaleFingerprint','DriverReject','OtherPreference','WrongBin','Conflict','StalePreferences','Logoff','WriteDenied','AfterSaveMismatch','StaleRow','QueueDenied')){Test-Core SetOutputBin $mode $true}
Test-Core SetOutputBin SnapshotMismatch $true
foreach($mode in @('StaleFingerprint','StalePreferences','Stopped','Logoff','PrintFailure','NoJob','QueueDenied')){Test-Core PrintTestPage $mode $true}
Test-Core PrintTestPage VirtualQueue $true
'PASS: actual user DEVMODE/ticket orchestration, output-bin mapping, preserved preferences, stale guards, driver conflicts, denied writes, print submission and resource cleanup.'

$snapshotText=$ticketText.Replace('xmlns:l="urn:fixture:lexmark"','xmlns:l="urn:fixture:lexmark" xmlns:ls="http://schemas.lexmark.com/windows/2007/01/printing/printschemakeywords"').Replace('</psf:PrintTicket>','<psf:ParameterInit name="ls:PageDevmodeSnapshot"><psf:Value>AAECAw==</psf:Value></psf:ParameterInit></psf:PrintTicket>')
$changedSnapshot=$snapshotText.Replace('AAECAw==','AQIDBA==').Replace('l:LxkOutputBin3','l:LxkOutputBin4')
$snapshotChecks=& $module {
 param($Before,$After)
 $a=[Xml.XmlDocument]::new();$a.LoadXml($Before);$b=[Xml.XmlDocument]::new();$b.LoadXml($After)
 $key='http://schemas.microsoft.com/windows/2003/08/printing/printschemakeywords|JobOutputBin'
 [pscustomobject]@{StaleChanged=((Get-PrinterTicketSignature $a) -cne (Get-PrinterTicketSignature $b));IndependentSame=((Get-PrinterTicketSignature $a $key -IgnoreDevmodeSnapshot) -ceq (Get-PrinterTicketSignature $b $key -IgnoreDevmodeSnapshot));Valid=(Test-PrinterTicketDevmodeSnapshot $a ([byte[]]@(0,1,2,3)));Mismatch=(Test-PrinterTicketDevmodeSnapshot $a ([byte[]]@(1,2,3,4)))}
} $snapshotText $changedSnapshot
Assert-Test ($snapshotChecks.StaleChanged -and $snapshotChecks.IndependentSame) 'A derived DEVMODE snapshot must change stale fingerprints while preserving independent-preference comparison.'
Assert-Test ($snapshotChecks.Valid -and -not $snapshotChecks.Mismatch) 'Known snapshots must encode the complete DEVMODE before they can be treated as derived data.'
$unknownSnapshot=$snapshotText.Replace('http://schemas.lexmark.com/windows/2007/01/printing/printschemakeywords','urn:unrecognized:driver')
$unknownChanged=$changedSnapshot.Replace('http://schemas.lexmark.com/windows/2007/01/printing/printschemakeywords','urn:unrecognized:driver')
$unknownDifferent=& $module {param($Before,$After)$a=[Xml.XmlDocument]::new();$a.LoadXml($Before);$b=[Xml.XmlDocument]::new();$b.LoadXml($After);$key='http://schemas.microsoft.com/windows/2003/08/printing/printschemakeywords|JobOutputBin';(Get-PrinterTicketSignature $a $key -IgnoreDevmodeSnapshot) -cne (Get-PrinterTicketSignature $b $key -IgnoreDevmodeSnapshot)} $unknownSnapshot $unknownChanged
Assert-Test $unknownDifferent 'Unknown driver parameters must not be excluded by a matching local snapshot name.'

$rights=& $module {Get-PrinterUserUnsafeWriteRights}
Assert-Test (($rights -band [Security.AccessControl.FileSystemRights]::ReadAndExecute) -eq 0) 'Read/traverse permission must not be mistaken for staging write access.'
foreach($permission in @('WriteData','AppendData','WriteAttributes','Delete','DeleteSubdirectoriesAndFiles','ChangePermissions','TakeOwnership')){Assert-Test (($rights -band [Security.AccessControl.FileSystemRights]$permission) -ne 0) 'Staging must reject every untrusted write/delete/ownership permission.'}
$resultRights=& $module {Get-PrinterUserResultRights}
Assert-Test (($resultRights -band [Security.AccessControl.FileSystemRights]::WriteData) -ne 0 -and ($resultRights -band [Security.AccessControl.FileSystemRights]'Delete,WriteAttributes,WriteExtendedAttributes,ChangePermissions,TakeOwnership') -eq 0) 'Only the precreated result file may be written; it must not grant replacement, reparse or ownership rights.'
& $module {
 function script:Get-PrinterUserSessions {$script:SessionInventory}
 function script:Test-PrinterUserAdministrator {return $script:SessionAdmin}
}
$ownSession=[pscustomobject]@{Sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value;SessionId=[Diagnostics.Process]::GetCurrentProcess().SessionId;LogonTime=12345}
foreach($mode in @('Valid','Disconnected','ReusedSession','Ambiguous','DifferentUser','Elevated')){
 $selected=$ownSession.PSObject.Copy();$inventory=@($selected.PSObject.Copy());$elevated=$false
 switch($mode){'Disconnected'{$inventory=@()};'ReusedSession'{$inventory[0].LogonTime=222};'Ambiguous'{$inventory=@($selected,$selected)};'DifferentUser'{$selected=$session;$inventory=@($session)};'Elevated'{$elevated=$true}}
 & $module {param($Users,$Admin)$script:SessionInventory=$Users;$script:SessionAdmin=$Admin} $inventory $elevated
 $failed=$false;try{& $module {param($Body,$Selected)& $Body $Selected -CurrentProcess} $realSessionAssertion $selected}catch{$failed=$true}
 Assert-Test ($failed -eq ($mode -ne 'Valid')) "Actual SID/session/logon/privilege guard mismatch: $mode."
}
Add-Type -Path (Join-Path $root 'PrinterManagement\SupportTools.PrinterUserNative.cs') -ErrorAction Stop
foreach($operation in @('Validate','Save','Print')){
 $failed=$false
 try{switch($operation){'Validate'{[SupportTools.PrinterUser.Native]::ValidateDevMode('Never contact a printer',[byte[]]@())};'Save'{[SupportTools.PrinterUser.Native]::SaveUserDevMode('Never contact a printer',[byte[]]@())};'Print'{[SupportTools.PrinterUser.Native]::PrintTestDocument('Never contact a printer',[byte[]]@(),[string[]]@())}}}catch{$failed=$true}
 Assert-Test $failed 'Invalid native buffers must fail before calling any printer API.'
}
'PASS: actual session identity/logon/elevation guards, staging permission mask, PS5.1 native compilation and pre-API buffer rejection.'

& $module {param($User)$script:SessionInventory=@($User);$script:SessionAdmin=$false} $session
$localDevice=[pscustomobject]@{Name='local.example.invalid';IsLocal=$true}
$localReply=Invoke-PrinterUserOperation -Action ListUsers -Device $localDevice -Row $row
Assert-Test ($localReply.TargetName -eq $localDevice.Name -and $localReply.Result.Users.Count -eq 1) 'The actual public local entry must load its source assets and return captured target metadata.'
& $module {
 function script:New-PrinterPSSession {param($Device,$Credential)$script:P.New++;$script:P.Credential=$Credential.UserName;if($script:P.Mode -eq 'SessionFailure'){throw 'Fixture session denied.'};[pscustomobject]@{Fixture=$true}}
 function script:Remove-PSSession {param($Session,$ErrorAction)$script:P.Removed++}
 function script:Invoke-Command {param($Session,$ScriptBlock,$ArgumentList,$ErrorAction)$script:P.Request=$ArgumentList[0];if($script:P.Mode -eq 'TransportFailure'){throw 'Fixture transport failed.'};if($script:P.Mode -eq 'ExtraResult'){[pscustomobject]@{Status='Read'}};[pscustomobject]@{Status='Read';Users=@()}}
}
$remoteDevice=[pscustomobject]@{Name='remote.example.invalid';IsLocal=$false}
foreach($mode in @('Success','NoCredential','SessionFailure','TransportFailure','ExtraResult')){
 $p=@{Mode=$mode;New=0;Removed=0;Credential='';Request=$null};& $module {param($Fixture)$script:P=$Fixture} $p
 $credential=if($mode -eq 'NoCredential'){$null}else{[pscredential]::new('example.invalid\fixture',[Security.SecureString]::new())}
 $failed=$false;try{$r=Invoke-PrinterUserOperation -Action ListUsers -Device $remoteDevice -Credential $credential -Row $row}catch{$failed=$true}
 Assert-Test ($failed -eq ($mode -ne 'Success')) "Public transport outcome mismatch: $mode."
 Assert-Test ($p.Removed -eq $(if($mode -in @('NoCredential','SessionFailure')){0}else{1})) 'Every opened user-print remoting session must be removed after success or failure.'
 if($p.Request){Assert-Test (-not $p.Request.PSObject.Properties['Credential']) 'Administrative credentials must never enter the staged endpoint/user payload.'}
}
'PASS: actual public local/remote entry, source loading, explicit credentials, protected payload, invalid responses and remoting session cleanup.'

$rightsConstructor=[IO.FileStream].GetConstructor([type[]]@([string],[IO.FileMode],[Security.AccessControl.FileSystemRights],[IO.FileShare],[int],[IO.FileOptions],[Security.AccessControl.FileSecurity]))
Assert-Test ([bool]$rightsConstructor) 'PS5.1 must expose the FileStream constructor that requests only result-file WriteData rights.'
& $module {function script:Invoke-PrinterUserCore {param($Action,$Row,$Session,$Choice,$Fingerprint)[pscustomobject]@{Status='Read';Options=@();Fingerprint=('A'*64)}}}
$helperRoot=Join-Path $fixtureRoot 'helper';New-Item -ItemType Directory -Path (Join-Path $helperRoot 'result') -Force|Out-Null
$helperPath=Join-Path $helperRoot 'request.json';$replyPath=Join-Path $helperRoot 'result\reply.json'
[IO.File]::WriteAllText($replyPath,'')
$helperRequest=@{Version=1;Id=[guid]::NewGuid().ToString('N');Action='ReadPreferences';Row=$row;Session=$session;Choice=$null;Fingerprint=''}
[IO.File]::WriteAllText($helperPath,($helperRequest|ConvertTo-Json -Depth 7))
Invoke-PrinterUserHelper -RequestPath $helperPath
$helperReply=[IO.File]::ReadAllText($replyPath)|ConvertFrom-Json
Assert-Test ($helperReply.Success -and $helperReply.Id -eq $helperRequest.Id -and $helperReply.Sid -eq $session.Sid) 'Actual helper must exclusively write the precreated result with bound request/session metadata.'
Assert-Test (-not (Test-Path -LiteralPath (Join-Path $helperRoot 'result\reply.tmp'))) 'The helper must not create or rename files in a user-writable directory.'
'PASS: actual helper request parsing and exclusive bounded result-file protocol without directory replacement rights.'

# Exercise the actual task runner with only Task Scheduler replaced; no task is registered.
& $module {
    function script:Assert-PrinterUserSession {param($Session,[switch]$CurrentProcess)$script:T.Checks++;if($script:T.Mode -eq 'Logoff' -and $script:T.Checks -gt 1){throw 'Fixture user logged off.'}}
    function script:New-PrinterUserTaskService {
        $service=[pscustomobject]@{}
        $service|Add-Member ScriptMethod Connect {$script:T.Connects++}
        $service|Add-Member ScriptMethod NewTask {
            param($Flags)
            $actions=[pscustomobject]@{};$actions|Add-Member ScriptMethod Create {param($Type)$script:T.Exec=[pscustomobject]@{Path='';Arguments='';WorkingDirectory=''};return $script:T.Exec}
            $script:T.Definition=[pscustomobject]@{RegistrationInfo=[pscustomobject]@{Description=''};Principal=[pscustomobject]@{UserId='';LogonType=0;RunLevel=-1};Settings=[pscustomobject]@{Hidden=$false;Enabled=$false;AllowDemandStart=$false;DisallowStartIfOnBatteries=$true;StopIfGoingOnBatteries=$true;ExecutionTimeLimit=''};Actions=$actions};return $script:T.Definition
        }
        $service|Add-Member ScriptMethod GetFolder {
            param($Path)$folder=[pscustomobject]@{}
            $folder|Add-Member ScriptMethod RegisterTaskDefinition {
                param($Name,$Definition,$Flags,$User,$Password,$Logon,$Sddl)
                $script:T.Registers++;$script:T.Password=$Password;$script:T.Logon=$Logon;$script:T.User=$User;$script:T.Flags=$Flags;$script:T.Sddl=$Sddl
                if($script:T.Mode -eq 'RegisterDenied'){throw 'Fixture register denied.'}
                $task=[pscustomobject]@{State=3;LastRunTime=[datetime]'2000-01-01';LastTaskResult=0}
                $task|Add-Member ScriptMethod RunEx {
                    param($Parameters,$Flags,$SessionId,$User)
                    $script:T.RunFlags=$Flags;$script:T.RunSession=$SessionId
                    if($script:T.Mode -eq 'RunDenied'){throw 'Fixture run denied.'}
                    $this.LastRunTime=[datetime]::Now
                    if($script:T.Mode -eq 'NoReply'){$this.LastTaskResult=1}
                    elseif($script:T.Mode -eq 'Timeout'){$this.State=4}
                    elseif($script:T.Mode -eq 'PendingStatus'){$this.LastTaskResult=0x41301}
                    else {
                        $p=$script:T.Payload
                        $reply=@{Id=$p.Id;Sid=$p.Session.Sid;SessionId=$p.Session.SessionId;LogonTime=$p.Session.LogonTime;Action=$p.Action;Success=$true;Result=@{Status='Read'};Error=''}
                        switch($script:T.Mode){'WrongId'{$reply.Id='0'*32};'WrongSid'{$reply.Sid='S-1-5-18'};'WrongSession'{$reply.SessionId=99};'WrongLogon'{$reply.LogonTime=99};'WrongAction'{$reply.Action='PrintTestPage'};'CoreFailure'{$reply.Success=$false;$reply.Error='Fixture core failed.'};'FailureAndCleanup'{$reply.Success=$false;$reply.Error='Fixture core failed.'};'NoStatus'{$reply.Result=@{}}}
                        $text=$reply|ConvertTo-Json -Depth 7 -Compress
                        if($script:T.Mode -eq 'Oversized'){$text='x'*1048577}
                        if($script:T.Mode -eq 'Corrupt'){$text='invalid json'}
                        [IO.File]::WriteAllText((Join-Path $script:T.Root 'result\reply.json'),$text)
                    }
                    $running=[pscustomobject]@{};$running|Add-Member ScriptMethod Stop {$script:T.Stops++};return $running
                };return $task
            }
            $folder|Add-Member ScriptMethod DeleteTask {param($Name,$Flags)$script:T.Deletes++;if($script:T.Mode -in @('CleanupFailure','FailureAndCleanup')){throw 'Fixture cleanup denied.'}}
            return $folder
        };return $service
    }
}
foreach($mode in @('Success','RegisterDenied','RunDenied','NoReply','Timeout','PendingStatus','WrongId','WrongSid','WrongSession','WrongLogon','WrongAction','CoreFailure','NoStatus','Oversized','Corrupt','Logoff','CleanupFailure','FailureAndCleanup')){
    $folder=Join-Path $fixtureRoot $mode;New-Item -ItemType Directory -Path (Join-Path $folder 'result') -Force|Out-Null
    $payload=[pscustomobject]@{Id=[guid]::NewGuid().ToString('N');Session=$session;Action='ReadPreferences'}
    $t=@{Mode=$mode;Root=$folder;Payload=$payload;Checks=0;Connects=0;Registers=0;Deletes=0;Stops=0;Password='uninitialized';Logon=0;User='';Flags=0;Sddl='';Definition=$null;Exec=$null;RunFlags=0;RunSession=0}
    & $module {param($Fixture)$script:T=$Fixture} $t
    $failed=$false;$failureMessage='';try{$result=& $module {param($R,$P)$WarningPreference='SilentlyContinue';Invoke-PrinterUserScheduledTask $R 'FixtureTask' $P 0.1} $folder $payload}catch{$failed=$true;$failureMessage=$_.Exception.Message}
    Assert-Test ($failed -eq ($mode -notin @('Success','CleanupFailure'))) "Task outcome mismatch: $mode."
    Assert-Test ($t.Password -eq $null -and $t.Logon -eq 3 -and $t.Definition.Principal.RunLevel -eq 0 -and $t.Definition.Principal.UserId -eq $session.Sid) 'Tasks must use an explicit interactive SID, no password and least privilege.'
    Assert-Test ($t.Exec.Arguments -like '*-STA -WindowStyle Hidden*' -and $t.Exec.Arguments -notmatch '(?i)ExecutionPolicy|Bypass' -and $t.Definition.Settings.ExecutionTimeLimit -eq 'PT2M') 'Helper must use hidden STA PowerShell and respect execution policy with bounded lifetime.'
    Assert-Test ($t.Deletes -eq $(if($mode -eq 'RegisterDenied'){0}else{1})) 'Every registered task must attempt cleanup after success, timeout, stale session or failure.'
    if($mode -notin @('RegisterDenied','RunDenied')){Assert-Test ($t.RunFlags -eq 4 -and $t.RunSession -eq $session.SessionId) 'RunEx must bind the selected interactive session.'}
    if($mode -in @('Timeout','PendingStatus')){Assert-Test ($t.Stops -eq 1) 'Running/pending informational status must not be mistaken for completion; timeout must stop the owned helper.'}
    if($mode -eq 'CleanupFailure'){Assert-Test ($result.CleanupWarning -like '*could not be removed*') 'Task cleanup failure must be returned to the UI without changing a verified operation result.'}
    if($mode -eq 'FailureAndCleanup'){Assert-Test ($failureMessage -like '*Fixture core failed*could not be removed*') 'Failure feedback must retain the operation error and temporary-task cleanup warning.'}
}
'PASS: actual interactive-task orchestration, SID/session binding, least privilege, hidden host, no password, bounded replies, startup/timeouts/failures and task cleanup.'

# Actual WPF button/state and callback tests; native printing remains replaced.
. (Join-Path $root 'PrinterManagement\PrinterManagement.UserPrinting.ps1')
$window=[Windows.Window]::new();$window.WindowStartupLocation='Manual';$window.Left=-10000;$window.Top=-10000;$window.ShowInTaskbar=$false;$window.ShowActivated=$false;$window.Show()
$dialog=[Windows.Markup.XamlReader]::Parse((Get-PrinterUserXaml));$dialog.Owner=$window
$v=@{Window=$dialog;Closed=$false;Busy=$false;AutoPrint=$false;Preferences=$null}
foreach($pair in @{Session='UserSession';Bin='UserOutputBin';Status='UserPreferenceStatus';Footer='UserFooter';Progress='UserProgress';Reload='UserReload';Print='UserPrintPage';Apply='UserApply';Close='UserClose'}.GetEnumerator()){$v[$pair.Key]=$dialog.FindName($pair.Value)}
$script:PrinterUserView=$v;$script:PrinterWritePending=$false;$script:PrinterReadState=@{Operation=$null};$script:PrinterWriteState=@{Operation=$null};$script:PrinterWindowClosed=$false;$global:IsBusy=$false
Update-PrinterUserButtons
Assert-Test (-not $v.Print.IsEnabled -and -not $v.Apply.IsEnabled) 'No user/preferences must disable printing and changes.'
$v.Session.Items.Add($session)|Out-Null;$v.Session.SelectedItem=$session
$v.Preferences=@{Fingerprint='A'*64;Options=@($choice);Current=$null};$v.Bin.Items.Add($choice)|Out-Null;$v.Bin.SelectedItem=$choice
Update-PrinterUserButtons
Assert-Test ($v.Print.IsEnabled -and $v.Apply.IsEnabled) 'User printing must be independent of administrative printer-write availability.'
$v.Preferences.Current=$choice;Update-PrinterUserButtons
Assert-Test (-not $v.Apply.IsEnabled -and $v.Print.IsEnabled) 'An unchanged bin must not be applied again.'
$v.Busy=$true;$script:PrinterWritePending=$true;Update-PrinterUserButtons
Assert-Test (-not $v.Print.IsEnabled -and -not $v.Close.IsEnabled -and -not $v.Session.IsEnabled) 'Submitted writes must block duplicate requests, session changes and close.'
$event=[pscustomobject]@{Cancel=$false};Close-PrinterUserView $event
Assert-Test ($event.Cancel -and -not $v.Closed) 'A confirmed user write must protect window closure.'
$script:PrinterWritePending=$false;$v.Busy=$true
function Stop-SupportToolsBackgroundRead {param($State)$State.Operation=$null}
function Set-Busy {param($Value)$global:IsBusy=$Value}
$script:PrinterReadState.Operation=[pscustomobject]@{Fixture=$true};$event=[pscustomobject]@{Cancel=$false};Close-PrinterUserView $event
Assert-Test (-not $event.Cancel -and $v.Closed -and -not $script:PrinterReadState.Operation) 'Closing a user-preference read must detach its read operation.'
$dialog.Close();$window.Close()
'PASS: actual WPF user controls, permission independence, unchanged preferences, duplicate/session guards, protected write closure and cancellable reads.'

# Exercise the actual modal construction and event bindings without any endpoint action.
$tokens=$null;$errors=$null;$guiAst=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'PrinterManagement\PrinterManagement_Remote_GUI.ps1'),[ref]$tokens,[ref]$errors)
foreach($name in @('Get-ObjectValue','Test-PrinterInventoryTarget')){. ([scriptblock]::Create(($guiAst.EndBlock.Statements|Where-Object {$_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -eq $name}).Extent.Text))}
$realUserXaml=Get-PrinterUserXaml
function Get-PrinterUserXaml {$realUserXaml.Replace('WindowStartupLocation="CenterOwner"','WindowStartupLocation="Manual" Left="-10000" Top="-10000" ShowActivated="False" ShowInTaskbar="False"')}
$script:PrinterUserView=$null;$script:PrinterWindowClosed=$false;$script:PrinterWritePending=$false;$global:IsBusy=$false
$global:CurrentDevice=[pscustomobject]@{Name='target.example.invalid';IsLocal=$true}
$InventoryGrid=[Windows.Controls.DataGrid]::new();$rows=[Collections.ObjectModel.ObservableCollection[object]]::new();$rows.Add($row);$InventoryGrid.ItemsSource=$rows;$InventoryGrid.SelectedItem=$row
$window=[Windows.Window]::new();$window.WindowStartupLocation='Manual';$window.Left=-10000;$window.Top=-10000;$window.ShowInTaskbar=$false;$window.ShowActivated=$false;$window.Show()
$modal=@{Actions=@();Wired=$false;TimedOut=$false;Configured=0}
function Open-PrinterOutputConfiguration {$modal.Configured++}
function Start-PrinterUserOperation {
 param($Action)$modal.Actions+=$Action
 if($modal.Wired){return};$modal.Wired=$true;$actual=$script:PrinterUserView
 Assert-Test ($actual.Window.Owner -eq $window -and $actual.Context.Row.PrinterName -eq $row.PrinterName) 'Actual user dialog must own its parent and capture the selected printer.'
 $actual.Busy=$true;$users=[Collections.ObjectModel.ObservableCollection[object]]::new();$users.Add($session);$actual.Session.ItemsSource=$users;$actual.Busy=$false;$actual.Session.SelectedIndex=0
 $actual.Preferences=[pscustomobject]@{Fingerprint='A'*64;Options=@($choice);Current=$null;CanPrintTest=$true}
 $bins=[Collections.ObjectModel.ObservableCollection[object]]::new();$bins.Add($choice);$actual.Bin.ItemsSource=$bins;$actual.Bin.SelectedIndex=0
 Update-PrinterUserButtons
 foreach($button in @($actual.Reload,$actual.Print,$actual.Apply)){$button.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))}
 $actual.Window.FindName('UserConfigureOutputs').IsEnabled=$true
 $actual.Window.FindName('UserConfigureOutputs').RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
 Assert-Test ($modal.Configured -eq 1) 'Actual user dialog must wire the installed-output configuration button.'
 $actual.Close.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
}
$watchdog=[Windows.Threading.DispatcherTimer]::new();$watchdog.Interval=[timespan]::FromSeconds(5);$watchdog.Add_Tick([EventHandler]{$modal.TimedOut=$true;$window.Close()});$watchdog.Start()
try{Open-PrinterUserPrinting;Assert-Test (-not $modal.TimedOut -and ($modal.Actions -join ',') -eq 'ListUsers,ReadPreferences,ListUsers,PrintTestPage,SetOutputBin' -and -not $script:PrinterUserView) 'Actual user dialog must wire session selection, reload, test page, output-bin apply and close.'}finally{$watchdog.Stop();$window.Close()}
'PASS: actual offscreen user modal, parent ownership, selected printer and all button/selection bindings.'
& (Join-Path $root 'PrinterManagement\Tests\Invoke-PrinterUserBackgroundTests.ps1')
"PASS: $script:Count offline user-printing assertions in PowerShell $($PSVersionTable.PSVersion)."
