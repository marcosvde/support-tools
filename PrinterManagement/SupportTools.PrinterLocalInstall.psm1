Set-StrictMode -Version 2.0

function Initialize-PrinterInstallPipeIdentity {
    if(-not ('SupportTools.PrinterInstallPipeIdentity' -as [type])){
        Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
namespace SupportTools {
    public static class PrinterInstallPipeIdentity {
        [DllImport("kernel32.dll",SetLastError=true)] static extern bool GetNamedPipeClientProcessId(IntPtr pipe,out uint process);
        [DllImport("kernel32.dll",SetLastError=true)] static extern bool GetNamedPipeServerProcessId(IntPtr pipe,out uint process);
        public static uint Read(IntPtr pipe) { uint id;if(!GetNamedPipeClientProcessId(pipe,out id))throw new Win32Exception();return id; }
        public static uint ReadServer(IntPtr pipe) { uint id;if(!GetNamedPipeServerProcessId(pipe,out id))throw new Win32Exception();return id; }
    }
}
'@ -ErrorAction Stop
    }
}

function Write-PrinterInstallPipeFrame {
    param($Pipe,$Frame)
    $data=[Text.Encoding]::UTF8.GetBytes(($Frame|ConvertTo-Json -Depth 8 -Compress))
    if($data.Length -gt 1048576){throw 'The local installer response exceeds its bound.'}
    $header=[BitConverter]::GetBytes([int]$data.Length)
    $Pipe.Write($header,0,4);$Pipe.Write($data,0,$data.Length);$Pipe.Flush()
}

function Read-PrinterInstallPipeBytes {
    param($Pipe,[int]$Count,$Process,[int]$TimeoutMs=1800000)
    if($Count -lt 1 -or $Count -gt 1048576){throw 'Invalid local installer frame size.'}
    $buffer=[byte[]]::new($Count);$offset=0;$watch=[Diagnostics.Stopwatch]::StartNew()
    while($offset -lt $Count){
        $read=$Pipe.ReadAsync($buffer,$offset,$Count-$offset)
        while(-not $read.Wait(200)){
            if($Process -and $Process.HasExited){throw 'The local installer exited without a complete response.'}
            if($watch.ElapsedMilliseconds -ge $TimeoutMs){throw 'The local installer response timed out.'}
        }
        $received=$read.GetAwaiter().GetResult()
        if($received -lt 1){throw 'The local installer closed its response channel.'}
        $offset+=$received
    }
    return ,$buffer
}

function Read-PrinterInstallPipeFrame {
    param($Pipe,$Process,[int]$MaxBytes=1048576,[int]$TimeoutMs=1800000)
    $header=Read-PrinterInstallPipeBytes $Pipe 4 $Process $TimeoutMs
    $size=[BitConverter]::ToInt32($header,0)
    if($size -lt 2 -or $size -gt $MaxBytes -or $size -gt 1048576){throw 'The local installer returned an invalid frame length.'}
    $data=Read-PrinterInstallPipeBytes $Pipe $size $Process $TimeoutMs
    return ([Text.UTF8Encoding]::new($false,$true).GetString($data)|ConvertFrom-Json -ErrorAction Stop)
}

function Start-PrinterInstallElevatedProcess {
    param([string]$HelperPath,[string]$PipeName)
    if($HelperPath.Contains('"') -or $PipeName -notmatch '^ELPrinterInstall-[A-Fa-f0-9]{32}$'){throw 'Invalid local installer launch input.'}
    $hostPath=Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    return Start-Process -FilePath $hostPath -Verb RunAs -WindowStyle Hidden -PassThru -ErrorAction Stop -ArgumentList @('-NoProfile','-NonInteractive','-STA','-WindowStyle','Hidden','-File',('"'+$HelperPath+'"'),'-PipeName',$PipeName,'-ServerProcessId',$PID)
}

function New-PrinterInstallPipe {
    param([string]$Name)
    $security=[IO.Pipes.PipeSecurity]::new()
    $owner=[Security.Principal.WindowsIdentity]::GetCurrent().User
    $administrators=[Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
    $security.SetAccessRuleProtection($true,$false)
    $security.AddAccessRule([IO.Pipes.PipeAccessRule]::new($owner,[IO.Pipes.PipeAccessRights]::FullControl,[Security.AccessControl.AccessControlType]::Allow))
    $security.AddAccessRule([IO.Pipes.PipeAccessRule]::new($administrators,[IO.Pipes.PipeAccessRights]::ReadWrite,[Security.AccessControl.AccessControlType]::Allow))
    return [IO.Pipes.NamedPipeServerStream]::new($Name,[IO.Pipes.PipeDirection]::InOut,1,[IO.Pipes.PipeTransmissionMode]::Byte,[IO.Pipes.PipeOptions]::Asynchronous,4096,4096,$security)
}

function Get-PrinterInstallPipeClientId {
    param($Pipe)
    return [SupportTools.PrinterInstallPipeIdentity]::Read($Pipe.SafePipeHandle.DangerousGetHandle())
}

function Invoke-PrinterLocalInstallElevation {
    param($Request,[scriptblock]$LogAction,[scriptblock]$ProgressAction)
    if(-not $Request.Device.IsLocal -or $Request.Device.Name -ine $env:COMPUTERNAME){throw 'Local elevation must target this computer only.'}
    if($Request.Credential){throw 'Local elevation accepts Windows UAC approval, not a stored credential.'}
    $id=[guid]::NewGuid().ToString('N');$pipeName='ELPrinterInstall-'+$id
    $pipe=$null;$process=$null;$started=$false;$sent=$false;$connection=$null
    try{
        Initialize-PrinterInstallPipeIdentity
        $pipe=New-PrinterInstallPipe $pipeName
        $connection=$pipe.BeginWaitForConnection($null,$null)
        if($ProgressAction){& $ProgressAction 'Waiting for Windows administrator approval for this local installation...'|Out-Null}
        try{$process=Start-PrinterInstallElevatedProcess -HelperPath (Join-Path $PSScriptRoot 'Invoke-PrinterLocalInstall.ps1') -PipeName $pipeName}
        catch{
            $exception=$_.Exception
            while($exception.InnerException){$exception=$exception.InnerException}
            if($exception -is [ComponentModel.Win32Exception] -and $exception.NativeErrorCode -eq 1223){throw [OperationCanceledException]::new('Windows administrator approval was cancelled. No installation was submitted.')}
            throw
        }
        if(-not $connection.AsyncWaitHandle.WaitOne(60000)){throw 'The approved local installer did not open its response channel. No installation request was sent.'}
        $pipe.EndWaitForConnection($connection)
        if((Get-PrinterInstallPipeClientId $pipe) -ne [uint32]$process.Id){throw 'The local installer connection belongs to a different process. No installation request was sent.'}
        $payload=[pscustomobject]@{Version=1;Id=$id;Computer=$Request.Device.Name;PrinterId=[string]$Request.CatalogRow.PRINTER;IsTestInstall=[bool]$Request.IsTestInstall;ExpectedInfo=$Request.Info}
        $json=$payload|ConvertTo-Json -Depth 6 -Compress
        if([Text.Encoding]::UTF8.GetByteCount($json) -gt 32768){throw 'The local installation request exceeds its bound.'}
        $sent=$true
        Write-PrinterInstallPipeFrame $pipe $payload
        for($n=0;$n -lt 1024;$n++){
            $frame=Read-PrinterInstallPipeFrame $pipe $process
            if(-not $frame -or $frame.Id -cne $id){throw 'The local installer response does not match this request.'}
            switch([string]$frame.Kind){
                'Started' {$started=$true}
                'Log' {if($frame.Message.Length -gt 20000 -or $frame.Level -notin @('INFO','OK','WARNING','ERROR')){throw 'Invalid local installer log.'};if($LogAction){& $LogAction $frame.Message $frame.Level|Out-Null}}
                'Progress' {if($frame.Message.Length -gt 1000){throw 'Invalid local installer progress.'};if($ProgressAction){& $ProgressAction $frame.Message|Out-Null}}
                'Result' {
                    $result=$frame.Result
                    if(-not $started -or -not $result -or $result.Status -cne 'Installed' -or $result.PrinterName -cne $Request.Info.PrinterName -or $result.DriverName -ine $Request.Info.DriverName -or $result.PortName -cne $Request.Info.IP -or $result.Method -cne 'Local Mode / Windows UAC / PrintManagement'){throw 'The local installer did not verify the confirmed printer, driver and port.'}
                    return $result
                }
                'Error' {
                    if($frame.MayHaveChanged -isnot [bool] -or $frame.Message -isnot [string] -or $frame.Message.Length -gt 20000){throw 'Invalid local installer error.'}
                    $started=($started -or $frame.MayHaveChanged)
                    # A validated preflight error confirms no mutation was submitted.
                    if(-not $started){$sent=$false}
                    throw [InvalidOperationException]::new($frame.Message)
                }
                default {throw 'Unknown local installer response.'}
            }
        }
        throw 'The local installer returned too many messages.'
    }catch{
        $_.Exception.Data['PrinterLocalInstallMayHaveChanged']=($started -or $sent)
        throw
    }finally{
        # Closing the channel stops further callbacks; never terminate a privileged install.
        if($pipe){$pipe.Dispose()}
        if($connection){$connection.AsyncWaitHandle.Close()}
        if($process){
            try{
                if($started -or $sent){$null=$process.WaitForExit()}
                else{$null=$process.WaitForExit(30000)}
            }finally{$process.Dispose()}
        }
    }
}

function Get-PrinterLocalInstallFunctionDefinitions {
    param([string]$GuiPath)
    $tokens=$null;$errors=$null
    $ast=[Management.Automation.Language.Parser]::ParseFile($GuiPath,[ref]$tokens,[ref]$errors)
    if($errors.Count){throw 'Printer Management source does not parse.'}
    foreach($name in @('Get-AddPrinterValidationResult','Test-IPv4Address','Get-PrinterInstallPreparation','Get-InfPackageMissingSourceFiles','Get-DriverPackageSignature','Invoke-PrinterInstallTransport','Invoke-PrinterDriverPackageTool','Test-PnPUtilDriverPackageSuccess','Test-RunningAsAdministrator')){
        $nodes=@($ast.EndBlock.Statements|Where-Object {$_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -ceq $name})
        if($nodes.Count -ne 1){throw 'The local installation function source is missing or ambiguous.'}
        $nodes[0].Extent.Text
    }
}

function Invoke-PrinterLocalInstallRequest {
    param($Request,[string]$ToolRoot,[scriptblock]$Send,[string]$ExpectedId)
    $started=$false
    try{
        $fields=@('Version','Id','Computer','PrinterId','IsTestInstall','ExpectedInfo')
        if(-not $Request -or @($Request.PSObject.Properties.Name).Count -ne $fields.Count){throw 'Invalid local installation request.'}
        foreach($field in $fields){if(-not $Request.PSObject.Properties[$field]){throw 'Invalid local installation request field.'}}
        if($Request.Version -isnot [int] -or $Request.Version -ne 1 -or $Request.Id -isnot [string] -or $Request.Id -notmatch '^[A-Fa-f0-9]{32}$' -or $Request.Id -cne $ExpectedId -or $Request.Computer -isnot [string] -or $Request.Computer -ine $env:COMPUTERNAME -or $Request.PrinterId -isnot [string] -or $Request.PrinterId -notmatch '^CARP\d{4}$' -or $Request.IsTestInstall -isnot [bool]){throw 'Invalid local installation request.'}
        $infoFields=@('PrinterName','IP','DriverName','PackageFolder','InfPath','LocalSourceFolder','LocalInfFull','PackageSignature')
        if(-not $Request.ExpectedInfo -or @($Request.ExpectedInfo.PSObject.Properties.Name).Count -ne $infoFields.Count){throw 'Invalid confirmed package metadata.'}
        foreach($field in $infoFields){if(-not $Request.ExpectedInfo.PSObject.Properties[$field] -or $Request.ExpectedInfo.$field -isnot [string] -or $Request.ExpectedInfo.$field.Length -gt 4096){throw 'Invalid confirmed package metadata field.'}}
        if(-not (Test-RunningAsAdministrator)){throw 'Windows administrator approval is required for the local installer.'}
        $catalog=@(Import-Csv -LiteralPath (Join-Path $ToolRoot 'PrinterManagement\Data\PrinterCatalog.csv')|Where-Object {$_.PRINTER -ceq $Request.PrinterId})
        if($catalog.Count -ne 1){throw 'The local catalog printer is missing or ambiguous.'}
        $draft=Get-Content -LiteralPath (Join-Path $ToolRoot 'PrinterManagement\Data\DriverCatalog.draft.json') -Raw -Encoding UTF8 -ErrorAction Stop|ConvertFrom-Json -ErrorAction Stop
        $reviews=Import-Csv -LiteralPath (Join-Path $ToolRoot 'PrinterManagement\Data\DriverCatalog.review.csv')
        $key='{0}|{1}' -f $catalog[0].BRAND,$catalog[0].MODEL
        $driverProperty=$draft.PSObject.Properties[$key]
        $driver=if($driverProperty){$driverProperty.Value}else{$null}
        $reviewMatches=@($reviews|Where-Object {$_.BRAND -eq $catalog[0].BRAND -and $_.MODEL -eq $catalog[0].MODEL})
        if($reviewMatches.Count -gt 1){throw 'The driver review is ambiguous.'}
        $review=if($reviewMatches.Count){$reviewMatches[0]}else{$null}
        $validation=Get-AddPrinterValidationResult $catalog[0] $driver $review
        if($validation.IsBlocked -or (-not $Request.IsTestInstall -and -not $validation.IsInstallAllowed) -or ($Request.IsTestInstall -and -not $validation.IsTestInstallAllowed)){throw 'The local driver catalog does not permit this installation mode.'}
        if (Test-Path -LiteralPath (Join-Path $ToolRoot 'payload-manifest.json')) {
            Import-Module (Join-Path $ToolRoot 'Core\SupportTools.Distribution.psm1') -ErrorAction Stop
            $null = Get-SupportToolsPayload -Root $ToolRoot -Name ([string]$driver.PackageFolder) -VerifyOnly
        }
        $prepared=Get-PrinterInstallPreparation -Request @{CatalogRow=$catalog[0];DriverEntry=$driver;DriverRoot=(Join-Path $ToolRoot 'CorePackages\Printer Drivers')}
        foreach($field in @('PrinterName','IP','DriverName','PackageFolder','InfPath','LocalSourceFolder','LocalInfFull','PackageSignature')){if([string]$prepared.$field -cne [string]$Request.ExpectedInfo.$field){throw 'The local package or catalog changed after confirmation. Select and confirm it again.'}}
        $device=[pscustomobject]@{Name=$env:COMPUTERNAME;IsLocal=$true;IsIntuneOnly=$false}
        & $Send ([pscustomobject]@{Id=$Request.Id;Kind='Started'})|Out-Null;$started=$true
        $log={param($Message,$Level)& $Send ([pscustomobject]@{Id=$Request.Id;Kind='Log';Message=[string]$Message;Level=[string]$Level})|Out-Null}
        $progress={param($Message)& $Send ([pscustomobject]@{Id=$Request.Id;Kind='Progress';Message=[string]$Message})|Out-Null}
        $result=Invoke-PrinterInstallTransport -Device $device -Credential $null -Info $prepared -LogAction $log -ProgressAction $progress
        if($result.Status -ne 'Installed' -or $result.PrinterName -cne $prepared.PrinterName -or $result.DriverName -ine $prepared.DriverName -or $result.PortName -ne $prepared.IP){throw 'The elevated local installation was not verified.'}
        $result.Method='Local Mode / Windows UAC / PrintManagement'
        & $Send ([pscustomobject]@{Id=$Request.Id;Kind='Result';Result=$result})|Out-Null
    }catch{& $Send ([pscustomobject]@{Id=$ExpectedId;Kind='Error';Message=$_.Exception.Message;MayHaveChanged=$started})|Out-Null}
}

Export-ModuleMember -Function Initialize-PrinterInstallPipeIdentity,Invoke-PrinterLocalInstallElevation,Read-PrinterInstallPipeFrame,Write-PrinterInstallPipeFrame,Get-PrinterLocalInstallFunctionDefinitions,Invoke-PrinterLocalInstallRequest
