#requires -Version 5.1
[CmdletBinding()]param()
# Offline UAC/installation boundaries; no driver, queue, task or security-policy changes.
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$modulePath=Join-Path $root 'PrinterManagement\SupportTools.PrinterLocalInstall.psm1'
$guiPath=Join-Path $root 'PrinterManagement\PrinterManagement_Remote_GUI.ps1'
$helperPath=Join-Path $root 'PrinterManagement\Invoke-PrinterLocalInstall.ps1'
$script:assertions=0
function Assert-Test {param([bool]$Condition,[string]$Message)if(-not $Condition){throw $Message};$script:assertions++}
function Assert-Fails {param([scriptblock]$Action,[string]$Message)$failed=$false;try{& $Action|Out-Null}catch{$failed=$true};Assert-Test $failed $Message}
Import-Module $modulePath -Force
$module=Get-Module SupportTools.PrinterLocalInstall
Initialize-PrinterInstallPipeIdentity
$definitions=@(Get-PrinterLocalInstallFunctionDefinitions $guiPath)
Assert-Test ($definitions.Count -eq 9) 'The helper must load only the fixed production installation functions.'

# Actual framing, bounds and local pipe process identities.
$stream=[IO.MemoryStream]::new()
try{
    Write-PrinterInstallPipeFrame $stream ([pscustomobject]@{Kind='Progress';Message='Unicode: ç';Id='fixture'})
    $stream.Position=0;$frame=Read-PrinterInstallPipeFrame $stream $null
    Assert-Test ($frame.Message -ceq 'Unicode: ç' -and $frame.Id -ceq 'fixture') 'Frames must round-trip UTF-8 and typed JSON.'
}finally{$stream.Dispose()}
$stalled=[pscustomobject]@{ReadTask=[Threading.Tasks.TaskCompletionSource[int]]::new().Task}
$stalled|Add-Member ScriptMethod ReadAsync {param($Buffer,$Offset,$Count)return $this.ReadTask}
Assert-Fails {Read-PrinterInstallPipeFrame $stalled $null -TimeoutMs 200} 'Incomplete responses must have a bounded read wait.'
foreach($size in @(-1,0,1,1048577)){
    $stream=[IO.MemoryStream]::new([BitConverter]::GetBytes([int]$size))
    try{Assert-Fails {Read-PrinterInstallPipeFrame $stream $null} 'Invalid sizes must fail before allocation.'}finally{$stream.Dispose()}
}
foreach($bytes in @([byte[]]@(2,0,0,0,255,255),[byte[]]@(2,0,0,0,123),[byte[]]@(2,0,0,0,120,120))){
    $stream=[IO.MemoryStream]::new($bytes)
    try{Assert-Fails {Read-PrinterInstallPipeFrame $stream $null} 'Malformed UTF-8, truncated and invalid JSON responses must fail.'}finally{$stream.Dispose()}
}
$stream=[IO.MemoryStream]::new()
try{
    Assert-Fails {Write-PrinterInstallPipeFrame $stream @{Message=('x'*1048576)}} 'Oversized messages must not be written.'
    Assert-Test ($stream.Length -eq 0) 'Oversized frame rejection must precede output.'
    Write-PrinterInstallPipeFrame $stream @{Message=('x'*32768)};$stream.Position=0
    Assert-Fails {Read-PrinterInstallPipeFrame $stream $null -MaxBytes 32768} 'The helper must enforce a smaller request bound.'
}finally{$stream.Dispose()}
$pipeName='ELPrinterInstall-'+[guid]::NewGuid().ToString('N')
$server=& $module {param($Name)New-PrinterInstallPipe $Name} $pipeName
$client=[IO.Pipes.NamedPipeClientStream]::new('.',$pipeName,[IO.Pipes.PipeDirection]::InOut,[IO.Pipes.PipeOptions]::Asynchronous)
$pending=$null
try{
    $pending=$server.BeginWaitForConnection($null,$null);$client.Connect(3000)
    Assert-Test ($pending.AsyncWaitHandle.WaitOne(3000)) 'The actual local pipe must connect.'
    $server.EndWaitForConnection($pending)
    Assert-Test ([SupportTools.PrinterInstallPipeIdentity]::Read($server.SafePipeHandle.DangerousGetHandle()) -eq $PID) 'Server must identify the exact client process.'
    Assert-Test ([SupportTools.PrinterInstallPipeIdentity]::ReadServer($client.SafePipeHandle.DangerousGetHandle()) -eq $PID) 'Client must identify the exact server process.'
    $acl=$server.GetAccessControl().GetAccessRules($true,$false,[Security.Principal.SecurityIdentifier])
    Assert-Test ($acl.Count -eq 2 -and $server.GetAccessControl().AreAccessRulesProtected) 'Only the current identity and administrators may access the protected pipe.'
    Assert-Test (@($acl|Where-Object {$_.IdentityReference.Value -eq 'S-1-5-32-544' -and $_.PipeAccessRights -band [IO.Pipes.PipeAccessRights]::CreateNewInstance}).Count -eq 0) 'The administrator pipe grant must not permit replacing the server.'
    Write-PrinterInstallPipeFrame $server @{Id='actual';Kind='Progress';Message='Local pipe'}
    Assert-Test ((Read-PrinterInstallPipeFrame $client $null).Id -ceq 'actual') 'Actual pipe frames must be readable.'
}finally{if($pending){$pending.AsyncWaitHandle.Close()};$client.Dispose();$server.Dispose()}
'PASS: actual local pipe identity, ACL ownership, UTF-8 framing, bounds and malformed response rejection.'

# Match the helper's actual module invocation scope. Mock only privilege and mutation commands.
$fixture=Join-Path $root ('tmp\printer-local-install-tests\'+[guid]::NewGuid().ToString('N'))
$dataPath=Join-Path $fixture 'PrinterManagement\Data'
$package=Join-Path $fixture 'CorePackages\Printer Drivers\Fixture Driver'
$null=New-Item -ItemType Directory -Path $dataPath,$package -Force
@'
[Version]
Signature="$Windows NT$"
[SourceDisksFiles.amd64]
payload.dll=1
'@|Set-Content -LiteralPath (Join-Path $package 'driver.inf') -Encoding UTF8
'Offline payload'|Set-Content -LiteralPath (Join-Path $package 'payload.dll') -Encoding ASCII
$row=[pscustomobject]@{PRINTER='CARP0072';BRAND='HP';MODEL='Fixture';IP='192.0.2.20'}
$driver=[pscustomobject]@{PackageFolder='Fixture Driver';InfPath='Fixture Driver\driver.inf';DriverName='Fixture Driver';InstallReady='Yes';Status='CandidateMatched';Confidence='High'}
$row|Export-Csv -LiteralPath (Join-Path $dataPath 'PrinterCatalog.csv') -NoTypeInformation
@{'HP|Fixture'=$driver}|ConvertTo-Json|Set-Content -LiteralPath (Join-Path $dataPath 'DriverCatalog.draft.json') -Encoding UTF8
$id=[guid]::NewGuid().ToString('N')
$info=& $module {param($Sources,$Row,$Driver,$Root). ([scriptblock]::Create($Sources -join "`r`n"));Get-PrinterInstallPreparation @{CatalogRow=$Row;DriverEntry=$Driver;DriverRoot=$Root}} $definitions $row $driver (Join-Path $fixture 'CorePackages\Printer Drivers')
try{
    foreach($mode in @('Success','TestRequired','MissingReview','Denied','TestAsProduction','ApprovedAsTest','Deferred','WrongComputer','WrongId','ExtraField','MissingField','ExtraInfo','InvalidInfo','StalePackage','DuplicatePrinter','DuplicateReview','DriverNotReady','WrongResult','PartialFailure')){
        $request=[pscustomobject]@{Version=1;Id=$id;Computer=$env:COMPUTERNAME;PrinterId='CARP0072';IsTestInstall=($mode -in @('TestRequired','MissingReview','ApprovedAsTest'));ExpectedInfo=$info}
        $request=$request|ConvertTo-Json -Depth 5|ConvertFrom-Json
        $approval=if($mode -in @('TestRequired','TestAsProduction')){'TestRequired'}elseif($mode -eq 'Deferred'){'Deferred'}else{'Approved'}
        $reviewRows=@([pscustomobject]@{BRAND='HP';MODEL='Fixture';Approval=$approval})
        if($mode -eq 'DuplicateReview'){$reviewRows+=$reviewRows[0]}
        $reviewRows|Export-Csv -LiteralPath (Join-Path $dataPath 'DriverCatalog.review.csv') -NoTypeInformation
        if($mode -eq 'MissingReview'){'BRAND,MODEL,Approval'|Set-Content -LiteralPath (Join-Path $dataPath 'DriverCatalog.review.csv')}
        if($mode -eq 'DriverNotReady'){$driver.InstallReady='No'}else{$driver.InstallReady='Yes'}
        @{'HP|Fixture'=$driver}|ConvertTo-Json|Set-Content -LiteralPath (Join-Path $dataPath 'DriverCatalog.draft.json') -Encoding UTF8
        $rows=@($row);if($mode -eq 'DuplicatePrinter'){$rows+=$row}
        $rows|Export-Csv -LiteralPath (Join-Path $dataPath 'PrinterCatalog.csv') -NoTypeInformation
        switch($mode){
            WrongComputer{$request.Computer='other.example.invalid'}
            WrongId{$request.Id=[guid]::NewGuid().ToString('N')}
            ExtraField{$request|Add-Member Extra 'untrusted'}
            MissingField{$request.PSObject.Properties.Remove('Version');$request|Add-Member Extra 1}
            ExtraInfo{$request.ExpectedInfo|Add-Member Extra 'untrusted'}
            InvalidInfo{$request.ExpectedInfo.IP=@('192.0.2.20')}
            StalePackage{$request.ExpectedInfo.PackageSignature='changed'}
        }
        $probe=@{Frames=@();Writes=0;Device=$null;Credential=$null}
        $send={param($Frame)$probe.Frames+=,$Frame}
        & $module {
            param($Sources,$Request,$Root,$Send,$Id,$Probe,$Mode)
            . ([scriptblock]::Create($Sources -join "`r`n"))
            function Test-RunningAsAdministrator {$Mode -ne 'Denied'}
            function Invoke-PrinterInstallTransport {
                param($Device,$Credential,$Info,$LogAction,$ProgressAction)
                $Probe.Writes++;$Probe.Device=$Device;$Probe.Credential=$Credential
                & $LogAction 'Offline local installation.' 'INFO'
                & $ProgressAction 'Offline progress'
                if($Mode -eq 'PartialFailure'){throw 'Offline partial failure'}
                [pscustomobject]@{Method='Local Mode / PrintManagement';PrinterName=$Info.PrinterName;DriverName=$Info.DriverName;PortName=$(if($Mode -eq 'WrongResult'){'wrong'}else{$Info.IP});Status='Installed'}
            }
            Invoke-PrinterLocalInstallRequest $Request $Root $Send -ExpectedId $Id
        } $definitions $request $fixture $send $id $probe $mode
        $last=$probe.Frames[-1]
        if($mode -in @('Success','TestRequired','MissingReview')){
            Assert-Test ($last.Kind -ceq 'Result' -and $probe.Writes -eq 1 -and $probe.Frames[0].Kind -ceq 'Started') "Valid local installation must succeed: $mode. $($last.Message)"
            Assert-Test ($probe.Device.IsLocal -and $probe.Device.Name -ceq $env:COMPUTERNAME -and $null -eq $probe.Credential) 'Elevated installation must use only this computer and process identity.'
            Assert-Test ($last.Result.Method -ceq 'Local Mode / Windows UAC / PrintManagement' -and $probe.Frames.Count -eq 4) 'Production callbacks must share helper scope and return the verified result.'
        }elseif($mode -in @('WrongResult','PartialFailure')){
            Assert-Test ($last.Kind -ceq 'Error' -and $last.MayHaveChanged -and $probe.Writes -eq 1) 'Submitted failures must preserve partial-change evidence.'
        }else{
            Assert-Test ($last.Kind -ceq 'Error' -and -not $last.MayHaveChanged -and $probe.Writes -eq 0 -and $probe.Frames.Count -eq 1) "Preflight rejection must precede mutation: $mode."
        }
        Assert-Test ($last.Id -ceq $id) 'Replies must use the bound channel identity, including rejected requests.'
    }
}finally{
    $full=[IO.Path]::GetFullPath($fixture);$parent=[IO.Path]::GetFullPath((Join-Path $root 'tmp\printer-local-install-tests'))+'\'
    if(-not $full.StartsWith($parent,[StringComparison]::OrdinalIgnoreCase)){throw 'Unsafe fixture cleanup path.'}
    Remove-Item -LiteralPath $full -Recurse -Force
}
'PASS: actual elevated handler, fixed source scope, local identity, catalog approval, stale packages, verified result and partial failures with mocked writes.'

# Actual separate helper process and CLI arguments, launched without elevation.
# An invalid printer identifier is rejected before privilege or transport checks.
Import-Module $modulePath -Force;$module=Get-Module SupportTools.PrinterLocalInstall
$request=@{Device=[pscustomobject]@{Name=$env:COMPUTERNAME;IsLocal=$true};Credential=$null;CatalogRow=[pscustomobject]@{PRINTER='INVALID'};Info=$info;IsTestInstall=$false}
$failure=$null
try{
    & $module {
        param($Request)
        function Start-PrinterInstallElevatedProcess {
            param($HelperPath,$PipeName)
            Start-Process -FilePath (Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe') -WindowStyle Hidden -PassThru -ErrorAction Stop -ArgumentList @('-NoProfile','-NonInteractive','-STA','-WindowStyle','Hidden','-File',('"'+$HelperPath+'"'),'-PipeName',$PipeName,'-ServerProcessId',$PID)
        }
        Invoke-PrinterLocalInstallElevation $Request
    } $request|Out-Null
}catch{$failure=$_}
Assert-Test ($failure.Exception.Message -like '*Invalid local installation request*' -and -not $failure.Exception.Data['PrinterLocalInstallMayHaveChanged']) 'The actual separate helper must bind both process identities and reject invalid requests before any privileged operation.'
'PASS: actual separate hidden helper, CLI parsing, mutual pipe PID validation and request rejection without UAC or printer changes.'

# Parent broker: no real UAC process. Preserve production framing/PID tests above.
foreach($mode in @('Success','Cancelled','StartupFailure','WrongProcess','WrongId','WrongResult','PreflightError','PartialError','LostReply','RemoteTarget','StoredCredential')){
    Import-Module $modulePath -Force;$module=Get-Module SupportTools.PrinterLocalInstall
    $probe=@{Launches=0;Sent=0;Disposed=0;Waits=@();Frames=@();Progress=@();Logs=@()}
    $request=@{Device=[pscustomobject]@{Name=$env:COMPUTERNAME;IsLocal=$true};Credential=$null;CatalogRow=$row;Info=$info;IsTestInstall=$false}
    if($mode -eq 'RemoteTarget'){$request.Device.Name='other.example.invalid';$request.Device.IsLocal=$false}
    if($mode -eq 'StoredCredential'){$request.Credential=[pscredential]::new('fixture',[Security.SecureString]::new())}
    $result=$null;$failure=$null
    try{
        $result=& $module {
            param($Request,$Probe,$Mode)
            $script:probe=$Probe;$script:mode=$Mode
            function Initialize-PrinterInstallPipeIdentity {}
            function New-PrinterInstallPipe {
                param($Name)
                $script:probe.Id=$Name.Substring('ELPrinterInstall-'.Length)
                $pipe=[pscustomobject]@{}
                $pipe|Add-Member ScriptMethod BeginWaitForConnection {param($Callback,$State)[pscustomobject]@{AsyncWaitHandle=[Threading.ManualResetEvent]::new($true)}}
                $pipe|Add-Member ScriptMethod EndWaitForConnection {param($Pending)}
                $pipe|Add-Member ScriptMethod Dispose {$script:probe.Disposed++}
                $pipe
            }
            function Start-PrinterInstallElevatedProcess {
                param($HelperPath,$PipeName)
                $script:probe.Launches++
                if($script:mode -eq 'Cancelled'){throw [ComponentModel.Win32Exception]::new(1223)}
                if($script:mode -eq 'StartupFailure'){throw 'Offline policy rejection'}
                $process=[pscustomobject]@{Id=42;HasExited=$true}
                $process|Add-Member ScriptMethod WaitForExit {param($Timeout)$script:probe.Waits+=,$Timeout;return $true}
                $process|Add-Member ScriptMethod Dispose {$script:probe.Disposed++}
                return $process
            }
            function Get-PrinterInstallPipeClientId {param($Pipe)if($script:mode -eq 'WrongProcess'){43}else{42}}
            function Write-PrinterInstallPipeFrame {param($Pipe,$Frame)$script:probe.Sent++;$script:probe.Payload=$Frame}
            function Read-PrinterInstallPipeFrame {
                param($Pipe,$Process)
                $kind=if($script:mode -eq 'Success'){@('Started','Progress','Log','Result')[$script:probe.Frames.Count]}elseif($script:probe.Frames.Count -eq 0){'Started'}else{'Result'}
                if($script:mode -eq 'PreflightError'){$kind='Error'}
                if($script:mode -eq 'PartialError' -and $kind -eq 'Result'){$kind='Error'}
                if($script:mode -eq 'LostReply'){throw 'Offline closed response channel'}
                $frame=[pscustomobject]@{Id=$(if($script:mode -eq 'WrongId'){'mismatch'}else{$script:probe.Id});Kind=$kind;Level='INFO';Message='Offline error';MayHaveChanged=($script:mode -eq 'PartialError');Result=[pscustomobject]@{Status='Installed';Method='Local Mode / Windows UAC / PrintManagement';PrinterName=$Request.Info.PrinterName;DriverName=$Request.Info.DriverName;PortName=$(if($script:mode -eq 'WrongResult'){'wrong'}else{$Request.Info.IP})}}
                $script:probe.Frames+=,$frame;return $frame
            }
            Invoke-PrinterLocalInstallElevation $Request -LogAction {param($Message,$Level)$Probe.Logs+=$Message} -ProgressAction {param($Message)$Probe.Progress+=$Message}
        } $request $probe $mode
    }catch{$failure=$_}
    if($mode -eq 'Success'){
        Assert-Test ($result.Status -ceq 'Installed' -and -not $failure -and $probe.Sent -eq 1) 'The parent must return only a verified result.'
        Assert-Test ($probe.Payload.IsTestInstall -is [bool] -and @($probe.Payload.PSObject.Properties).Count -eq 6) 'Only bounded catalog metadata must cross the pipe.'
        Assert-Test ($probe.Logs.Count -eq 1 -and $probe.Progress.Count -eq 2) 'Broker must relay installation logs and progress without consuming the result.'
    }else{
        Assert-Test ([bool]$failure -and $null -eq $result) "Broker rejection must not claim success: $mode."
        $changed=$mode -in @('WrongId','WrongResult','PartialError','LostReply')
        Assert-Test ([bool]$failure.Exception.Data['PrinterLocalInstallMayHaveChanged'] -eq $changed) "Partial-change ownership must match request submission: $mode."
        if($mode -in @('Cancelled','StartupFailure','WrongProcess','RemoteTarget','StoredCredential')){Assert-Test ($probe.Sent -eq 0) 'Rejected launch, identity and credentials must never send an installation request.'}
    }
    if($mode -notin @('RemoteTarget','StoredCredential')){Assert-Test ($probe.Disposed -ge 1) 'Pipe and process resources must be disposed on every launch outcome.'}
    if($mode -eq 'WrongProcess'){Assert-Test ($probe.Waits[0] -eq 30000) 'Unsubmitted startup cleanup must be bounded.'}
    if($mode -in @('Success','PartialError','LostReply')){Assert-Test ($null -eq $probe.Waits[0]) 'Submitted privileged installation must finish without process termination.'}
}
Import-Module $modulePath -Force;$module=Get-Module SupportTools.PrinterLocalInstall
$launch=& $module {
    function Start-Process {param($FilePath,$Verb,$WindowStyle,[switch]$PassThru,$ErrorAction,$ArgumentList)[pscustomobject]@{File=$FilePath;Verb=$Verb;Style=$WindowStyle;Args=$ArgumentList}}
    Start-PrinterInstallElevatedProcess -HelperPath 'C:\Fixture Tools\Invoke-PrinterLocalInstall.ps1' -PipeName ('ELPrinterInstall-'+[guid]::NewGuid().ToString('N'))
}
Assert-Test ($launch.Verb -ceq 'RunAs' -and $launch.Style -ceq 'Hidden' -and $launch.Args -contains '-STA' -and $launch.Args -contains '-NonInteractive' -and $launch.Args -contains '-ServerProcessId') 'Launch must use normal UAC and a hidden PS5.1 STA helper bound to the parent PID.'
Assert-Test (($launch.Args -join ' ') -notmatch '(?i)ExecutionPolicy|EncodedCommand|password|credential|token|SYSTEM' -and $launch.File -like '*System32\WindowsPowerShell\v1.0\powershell.exe') 'Launch must use x64 Windows PowerShell without policy override or privileged credentials.'
$helper=Get-Content -LiteralPath $helperPath -Raw
Assert-Test ($helper -match 'ReadServer' -and $helper -match 'MaxBytes 32768' -and $helper -match 'ExpectedId' -and $helper -notmatch 'Start-Process|Register-ScheduledTask|ExecutionPolicy') 'The helper must verify its channel and bounded request without spawning another privilege mechanism.'
'PASS: actual parent broker and UAC arguments, cancellation/startup/identity guards, response validation, cleanup and protected submitted writes.'
"PASS: $script:assertions offline local-install assertions in PowerShell $($PSVersionTable.PSVersion)."
