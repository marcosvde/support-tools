Set-StrictMode -Version 2.0

if($PSScriptRoot -and (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'SupportTools.PrinterOutputBins.ps1'))){. (Join-Path $PSScriptRoot 'SupportTools.PrinterOutputBins.ps1')}

function Initialize-PrinterUserNative {
    if (-not ('SupportTools.PrinterUser.Native' -as [type])) {
        $source = if ($script:NativeSource) { $script:NativeSource } else { [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'SupportTools.PrinterUserNative.cs')) }
        Add-Type -TypeDefinition $source -ErrorAction Stop
    }
}
$script:NativeSource = $null

function Test-PrinterUserAdministrator {
    return ([Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-PrinterUserSessions {
    Initialize-PrinterUserNative
    foreach ($entry in [SupportTools.PrinterUser.Native]::ActiveSessions()) {
        try { $sid = ([Security.Principal.NTAccount]::new($entry.Account)).Translate([Security.Principal.SecurityIdentifier]).Value }
        catch { throw 'A signed-in account could not be resolved to a Windows SID. User printing is unavailable for that session.' }
        [pscustomobject]@{ Account=[string]$entry.Account; Sid=[string]$sid; SessionId=[int]$entry.SessionId; LogonTime=[long]$entry.LogonTime; Display=('{0} — session {1}' -f $entry.Account,$entry.SessionId) }
    }
}

function Assert-PrinterUserSession {
    param($Session,[switch]$CurrentProcess)
    if (-not $Session -or [string]$Session.Sid -notmatch '^S-1-\d+(-\d+)+$' -or [int]$Session.SessionId -lt 1 -or [long]$Session.LogonTime -le 0) { throw 'Select a valid signed-in user session.' }
    $matches = @(Get-PrinterUserSessions | Where-Object { $_.SessionId -eq $Session.SessionId -and $_.Sid -eq $Session.Sid -and $_.LogonTime -eq $Session.LogonTime })
    if ($matches.Count -ne 1) { throw 'The selected user disconnected or signed in again. Reload users before retrying.' }
    if ($CurrentProcess -and ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value -ne $Session.Sid -or [Diagnostics.Process]::GetCurrentProcess().SessionId -ne $Session.SessionId -or (Test-PrinterUserAdministrator))) {
        throw 'The helper is not running in the selected unelevated user session. No administrative fallback is allowed.'
    }
}

function Assert-PrinterUserRow {
    param($Row)
    Import-Module PrintManagement -ErrorAction Stop
    $printers = @(Get-Printer -Name ([WildcardPattern]::Escape([string]$Row.PrinterName)) -ErrorAction Stop | Where-Object { $_.Name -ceq $Row.PrinterName })
    if ($printers.Count -ne 1 -or $printers[0].DriverName -cne $Row.DriverName -or $printers[0].PortName -cne $Row.PortName) { throw 'The captured printer, driver or port changed. Reload inventory.' }
    if (-not [string]::IsNullOrWhiteSpace([string]$Row.PortIPAddress)) {
        $ports = @(Get-PrinterPort -Name ([WildcardPattern]::Escape([string]$Row.PortName)) -ErrorAction Stop | Where-Object { $_.Name -ceq $Row.PortName })
        if ($ports.Count -ne 1 -or -not $ports[0].PSObject.Properties['PrinterHostAddress'] -or $ports[0].PrinterHostAddress -cne $Row.PortIPAddress) { throw 'The captured printer IP changed. Reload inventory.' }
    }
}

function Get-PrinterQName {
    param([Xml.XmlElement]$Node,[string]$Value)
    $parts=$Value.Split(':')
    if ($parts.Count -gt 2 -or [string]::IsNullOrWhiteSpace($parts[-1])) { throw 'The driver returned an invalid setting name.' }
    $prefix=if($parts.Count -eq 2){$parts[0]}else{''}
    $ns=$Node.GetNamespaceOfPrefix($prefix)
    if ([string]::IsNullOrWhiteSpace($ns)) { throw 'The driver returned an unresolved setting namespace.' }
    [pscustomobject]@{ Namespace=[string]$ns; Name=[string]$parts[-1]; Key=([string]$ns+'|'+$parts[-1]) }
}

function ConvertTo-PrinterTicketXml {
    param($Ticket)
    $stream=$Ticket.GetXmlStream()
    try {
        if($stream.Length -gt 1048576){throw 'The driver preferences exceed their supported bound.'}
        $settings=[Xml.XmlReaderSettings]::new(); $settings.DtdProcessing=[Xml.DtdProcessing]::Prohibit; $settings.XmlResolver=$null
        $reader=[Xml.XmlReader]::Create($stream,$settings)
        try {$xml=[Xml.XmlDocument]::new(); $xml.XmlResolver=$null; $xml.Load($reader); return ,$xml} finally {$reader.Dispose()}
    } finally {$stream.Dispose()}
}

function Get-PrinterTicketSignature {
    param([Xml.XmlDocument]$Xml,[string]$SkipFeature='',[switch]$IgnoreDevmodeSnapshot)
    function Get-NodeSignature {
        param([Xml.XmlElement]$Node)
        $attributes=@(foreach($attribute in $Node.Attributes){
            if($attribute.NamespaceURI -eq 'http://www.w3.org/2000/xmlns/'){continue}
            $value=[string]$attribute.Value
            if($attribute.LocalName -eq 'name'){$value=(Get-PrinterQName $Node $value).Key}
            [string]$attribute.NamespaceURI+'|'+$attribute.LocalName+'='+$value
        }) | Sort-Object
        $children=@(foreach($child in $Node.ChildNodes){if($child -is [Xml.XmlElement]){Get-NodeSignature $child}else{[string]$child.Value}})
        return (@($Node.NamespaceURI,$Node.LocalName,($attributes -join ';'),($children -join ';')) | ConvertTo-Json -Compress)
    }
    $parts=@(foreach($node in $Xml.DocumentElement.ChildNodes){
        if($node -isnot [Xml.XmlElement]){continue}
        # This parameter snapshots the entire DEVMODE, including the changed bin.
        # Retain it in stale fingerprints; compare independent preferences separately.
        if($IgnoreDevmodeSnapshot -and $node.LocalName -eq 'ParameterInit' -and $node.HasAttribute('name')){
            $parameter=Get-PrinterQName $node $node.GetAttribute('name')
            if($parameter.Name -ceq 'PageDevmodeSnapshot' -and $parameter.Namespace -cin @('http://schemas.microsoft.com/windows/2003/08/printing/printschemakeywords','http://schemas.lexmark.com/windows/2007/01/printing/printschemakeywords')){continue}
        }
        if($SkipFeature -and $node.LocalName -eq 'Feature' -and (Get-PrinterQName $node $node.GetAttribute('name')).Key -ceq $SkipFeature){continue}
        Get-NodeSignature $node
    }) | Sort-Object
    $hash=[Security.Cryptography.SHA256]::Create()
    try {return ([BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes(($parts -join "`n"))))).Replace('-','')}
    finally {$hash.Dispose()}
}

function Get-PrinterOutputOptions {
    param([Xml.XmlDocument]$Capabilities,[switch]$AllowUneditable)
    $features=@($Capabilities.SelectNodes('/*/*[local-name()="Feature"]') | Where-Object { (Get-PrinterQName $_ $_.GetAttribute('name')).Name -in @('JobOutputBin','DocumentOutputBin','PageOutputBin','OutputBin') })
    if($features.Count -eq 0){return}
    if($features.Count -ne 1){if($AllowUneditable){return};throw 'This driver exposes multiple output-bin scopes. Automatic selection is not supported.'}
    $feature=$features[0]; $featureName=Get-PrinterQName $feature $feature.GetAttribute('name')
    $options=@($feature.SelectNodes('./*[local-name()="Option"]'))
    if($options.Count -gt 256){throw 'The driver output-bin inventory exceeds its bound.'}
    foreach($option in $options){
        $name=Get-PrinterQName $option $option.GetAttribute('name'); $label=$name.Name
        $display=$option.SelectSingleNode('./*[local-name()="Property" and contains(@name,"DisplayName")]/*[local-name()="Value"]')
        if($display -and -not [string]::IsNullOrWhiteSpace($display.InnerText)){$label=$display.InnerText}
        elseif($label -match '^LxkOutputBin(\d+)$'){$label='Bin '+$Matches[1]}
        elseif($label -eq 'LxkStandardOut'){$label='Standard Bin'}
        elseif($label -eq 'USEPRINTER'){$label='Use printer setting'}
        if($featureName.Namespace.Length -gt 256 -or $featureName.Name.Length -gt 128 -or $name.Namespace.Length -gt 256 -or $name.Name.Length -gt 128 -or $label.Length -gt 256){throw 'The driver output-bin metadata exceeds its supported bound.'}
        [pscustomobject]@{FeatureNamespace=$featureName.Namespace; FeatureName=$featureName.Name; OptionNamespace=$name.Namespace; OptionName=$name.Name; Display=[string]$label}
    }
}

function Get-PrinterTicketOutput {
    param([Xml.XmlDocument]$Xml)
    $features=@($Xml.SelectNodes('/*/*[local-name()="Feature"]') | Where-Object {(Get-PrinterQName $_ $_.GetAttribute('name')).Name -in @('JobOutputBin','DocumentOutputBin','PageOutputBin','OutputBin')})
    if($features.Count -ne 1){return $null}
    $options=@($features[0].SelectNodes('./*[local-name()="Option"]'))
    if($options.Count -ne 1){return $null}
    $f=Get-PrinterQName $features[0] $features[0].GetAttribute('name'); $o=Get-PrinterQName $options[0] $options[0].GetAttribute('name')
    [pscustomobject]@{FeatureNamespace=$f.Namespace;FeatureName=$f.Name;OptionNamespace=$o.Namespace;OptionName=$o.Name}
}

function Test-PrinterOutputEqual {
    param($Left,$Right)
    if(-not $Left -or -not $Right){return $false}
    foreach($key in @('FeatureNamespace','FeatureName','OptionNamespace','OptionName')){if([string]$Left.$key -cne [string]$Right.$key){return $false}}
    return $true
}

function Test-PrinterTicketDevmodeSnapshot {
    param([Xml.XmlDocument]$Xml,[byte[]]$Bytes)
    $snapshots=@($Xml.SelectNodes('/*/*[local-name()="ParameterInit"]') | Where-Object {
        $q=Get-PrinterQName $_ $_.GetAttribute('name')
        $q.Name -ceq 'PageDevmodeSnapshot' -and $q.Namespace -cin @('http://schemas.microsoft.com/windows/2003/08/printing/printschemakeywords','http://schemas.lexmark.com/windows/2007/01/printing/printschemakeywords')
    })
    if($snapshots.Count -eq 0){return $true}
    if($snapshots.Count -ne 1){return $false}
    return ($snapshots[0].InnerText -ceq [Convert]::ToBase64String($Bytes))
}

function Read-PrinterUserDevMode {param([string]$Name) return ,[SupportTools.PrinterUser.Native]::ReadUserDevMode($Name)}
function Test-PrinterUserDevMode {param([string]$Name,[byte[]]$Bytes) return ,[SupportTools.PrinterUser.Native]::ValidateDevMode($Name,$Bytes)}
function Save-PrinterUserDevMode {param([string]$Name,[byte[]]$Bytes) [SupportTools.PrinterUser.Native]::SaveUserDevMode($Name,$Bytes)}
function Send-PrinterUserTestDocument {param([string]$Name,[byte[]]$Bytes,[string[]]$Lines) [SupportTools.PrinterUser.Native]::PrintTestDocument($Name,$Bytes,$Lines)}
function New-PrinterUserConverter {param([string]$Name) return [System.Printing.Interop.PrintTicketConverter]::new($Name,1)}
function New-PrinterUserQueue {
    param([string]$Name)
    $server=[System.Printing.LocalPrintServer]::new()
    try {return [pscustomobject]@{Server=$server;Queue=[System.Printing.PrintQueue]::new($server,$Name,[System.Printing.PrintSystemDesiredAccess]::UsePrinter)}}
    catch {$server.Dispose();throw}
}

function Invoke-PrinterUserCore {
    param([ValidateSet('ReadPreferences','PrintTestPage','SetOutputBin')][string]$Action,$Row,$Session,$Choice,[string]$Fingerprint,$OutputProfile,[string]$OutputFingerprint='')
    Initialize-PrinterUserNative
    Assert-PrinterUserSession $Session -CurrentProcess
    Assert-PrinterUserRow $Row
    Add-Type -AssemblyName System.Printing -ErrorAction Stop
    Add-Type -AssemblyName ReachFramework -ErrorAction Stop
    Add-Type -AssemblyName WindowsBase -ErrorAction Stop
    $converter=$null; $server=$null; $queue=$null; $stream=$null
    try {
        $converter=New-PrinterUserConverter $Row.PrinterName
        $bytes=Read-PrinterUserDevMode $Row.PrinterName
        $ticket=$converter.ConvertDevModeToPrintTicket($bytes,[System.Printing.PrintTicketScope]::JobScope)
        $xml=ConvertTo-PrinterTicketXml $ticket; $before=Get-PrinterTicketSignature $xml
        $objects=New-PrinterUserQueue $Row.PrinterName;$server=$objects.Server;$queue=$objects.Queue
        $stream=$queue.GetPrintCapabilitiesAsXml($ticket)
        try {
            $settings=[Xml.XmlReaderSettings]::new();$settings.DtdProcessing=[Xml.DtdProcessing]::Prohibit;$settings.XmlResolver=$null;$settings.MaxCharactersInDocument=1048576
            $reader=[Xml.XmlReader]::Create($stream,$settings)
            try {$caps=[Xml.XmlDocument]::new();$caps.XmlResolver=$null;$caps.Load($reader)}finally{$reader.Dispose()}
        }finally{$stream.Dispose();$stream=$null}
        $driverOptions=@(Get-PrinterOutputOptions $caps -AllowUneditable); $current=Get-PrinterTicketOutput $xml
        $outputs=Get-PrinterResolvedOutputs -Row $Row -Options $driverOptions -Profile $OutputProfile
        $options=@($outputs.Options)
        $label='Current driver preferences (output bin unavailable)'
        $match=@($driverOptions | Where-Object {Test-PrinterOutputEqual $_ $current})
        if($match.Count -eq 1){$label=$match[0].Display}
        $canPrintTest=([string]$Row.PortName -notmatch '(?i)^(FILE:|PORTPROMPT:)$' -and [string]$Row.DriverName -notmatch '(?i)Microsoft Print to PDF|Microsoft XPS Document Writer|OneNote|(^|\s)Fax($|\s)')
        if($Action -eq 'ReadPreferences'){
            Assert-PrinterUserSession $Session -CurrentProcess; Assert-PrinterUserRow $Row
            $outputState=[pscustomobject]@{State=$outputs.State;Reason=$outputs.Reason;PhysicalCount=$outputs.PhysicalCount;ReportedOutputs=$outputs.ReportedOutputs;Binding=$outputs.Binding;Fingerprint=$outputs.Fingerprint}
            return [pscustomobject]@{Status='Read';Options=$options;DriverOptions=$driverOptions;Current=$current;OutputBin=$label;Fingerprint=$before;CanPrintTest=$canPrintTest;OutputState=$outputState;OutputFingerprint=$outputs.Fingerprint}
        }
        if($OutputFingerprint -and ($OutputFingerprint -notmatch '^[A-Fa-f0-9]{64}$' -or $OutputFingerprint -cne $outputs.Fingerprint)){throw 'The installed outputs or validated configuration changed. Reload before confirming again.'}
        if($Action -eq 'PrintTestPage' -and -not $canPrintTest){throw 'Automated test pages are unavailable for virtual/file queues that may require an output dialog.'}
        if($Fingerprint -notmatch '^[A-Fa-f0-9]{64}$' -or $Fingerprint -cne $before){throw 'The user preferences changed. Reload them before confirming again.'}
        if($Action -eq 'SetOutputBin'){
            $selected=@($options | Where-Object {Test-PrinterOutputEqual $_ $Choice})
            if($selected.Count -ne 1){throw 'The selected output bin is not advertised by this driver.'}
            $featureKey=[string]$Choice.FeatureNamespace+'|'+$Choice.FeatureName
            $feature=@($xml.SelectNodes('/*/*[local-name()="Feature"]') | Where-Object {(Get-PrinterQName $_ $_.GetAttribute('name')).Key -ceq $featureKey})
            if($feature.Count -ne 1){throw 'This driver has no unambiguous per-user output-bin preference.'}
            $nodes=@($feature[0].SelectNodes('./*[local-name()="Option"]'))
            if($nodes.Count -ne 1){throw 'The output-bin preference cannot be updated safely.'}
            $framework='http://schemas.microsoft.com/windows/2003/08/printing/printschemaframework'
            $new=$xml.CreateElement($xml.DocumentElement.GetPrefixOfNamespace($framework),'Option',$framework)
            $prefix=$xml.DocumentElement.GetPrefixOfNamespace([string]$Choice.OptionNamespace)
            if([string]::IsNullOrWhiteSpace($prefix)){
                $prefix='userOutputChoice';$suffix=0
                while($xml.DocumentElement.GetNamespaceOfPrefix($prefix)){$suffix++;$prefix='userOutputChoice'+$suffix}
                $attribute=$xml.CreateAttribute('xmlns',$prefix,'http://www.w3.org/2000/xmlns/');$attribute.Value=[string]$Choice.OptionNamespace
                $null=$xml.DocumentElement.Attributes.Append($attribute)
            }
            $new.SetAttribute('name',($prefix+':'+ $Choice.OptionName))
            $null=$feature[0].ReplaceChild($new,$nodes[0])
            $memory=[IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($xml.OuterXml))
            try {$candidate=[System.Printing.PrintTicket]::new($memory)}finally{$memory.Dispose()}
            $merged=$queue.MergeAndValidatePrintTicket($ticket,$candidate)
            if($merged.ConflictStatus -ne [System.Printing.ConflictStatus]::NoConflict){throw 'The driver reports a conflict with the requested bin or installed accessories.'}
            $newBytes=$converter.ConvertPrintTicketToDevMode($merged.ValidatedPrintTicket,[System.Printing.Interop.BaseDevModeType]::UserDefault,[System.Printing.PrintTicketScope]::JobScope)
            $validated=Test-PrinterUserDevMode $Row.PrinterName $newBytes
            $validatedXml=ConvertTo-PrinterTicketXml ($converter.ConvertDevModeToPrintTicket($validated,[System.Printing.PrintTicketScope]::JobScope))
            $originalXml=ConvertTo-PrinterTicketXml $ticket
            if(-not (Test-PrinterTicketDevmodeSnapshot $originalXml $bytes) -or -not (Test-PrinterTicketDevmodeSnapshot $validatedXml $validated)){throw 'The driver snapshot does not match its complete DEVMODE. No preference was saved.'}
            if(-not (Test-PrinterOutputEqual (Get-PrinterTicketOutput $validatedXml) $Choice) -or (Get-PrinterTicketSignature $originalXml $featureKey -IgnoreDevmodeSnapshot) -cne (Get-PrinterTicketSignature $validatedXml $featureKey -IgnoreDevmodeSnapshot)){throw 'Driver validation changed the requested bin or another preference. Nothing was saved.'}
            Assert-PrinterUserSession $Session -CurrentProcess; Assert-PrinterUserRow $Row
            $fresh=$converter.ConvertDevModeToPrintTicket((Read-PrinterUserDevMode $Row.PrinterName),[System.Printing.PrintTicketScope]::JobScope)
            if((Get-PrinterTicketSignature (ConvertTo-PrinterTicketXml $fresh)) -cne $before){throw 'The user preferences changed during validation. Nothing was saved.'}
            Save-PrinterUserDevMode $Row.PrinterName $validated
            $afterBytes=Read-PrinterUserDevMode $Row.PrinterName
            $afterXml=ConvertTo-PrinterTicketXml ($converter.ConvertDevModeToPrintTicket($afterBytes,[System.Printing.PrintTicketScope]::JobScope))
            if(-not (Test-PrinterTicketDevmodeSnapshot $afterXml $afterBytes)){throw 'The saved driver snapshot could not be verified. Reload before retrying.'}
            if(-not (Test-PrinterOutputEqual (Get-PrinterTicketOutput $afterXml) $Choice) -or (Get-PrinterTicketSignature $originalXml $featureKey -IgnoreDevmodeSnapshot) -cne (Get-PrinterTicketSignature $afterXml $featureKey -IgnoreDevmodeSnapshot)){throw 'The saved preferences could not be fully verified. Reload before retrying; a change may already have occurred.'}
            Assert-PrinterUserSession $Session -CurrentProcess
            return [pscustomobject]@{Status='Completed';OutputBin=$selected[0].Display}
        }
        if([string](Get-Service Spooler -ErrorAction Stop).Status -ne 'Running'){throw 'Spooler is not running. No test page was sent.'}
        $fresh=$converter.ConvertDevModeToPrintTicket((Read-PrinterUserDevMode $Row.PrinterName),[System.Printing.PrintTicketScope]::JobScope)
        if((Get-PrinterTicketSignature (ConvertTo-PrinterTicketXml $fresh)) -cne $before){throw 'The user preferences changed before printing. Reload before retrying.'}
        Assert-PrinterUserSession $Session -CurrentProcess; Assert-PrinterUserRow $Row
        # Send the original complete user DEVMODE, including opaque driver fields.
        $job=Send-PrinterUserTestDocument $Row.PrinterName $bytes @('Support Tools - User Test Page',('Printer: '+$Row.PrinterName),('Computer: '+$env:COMPUTERNAME),('User: '+$Session.Account),('Output bin: '+$label),('Time: '+(Get-Date).ToString('yyyy-MM-dd HH:mm:ss')),'Verify the physical page and output bin.')
        if($job -lt 1){throw 'Windows did not confirm a print-job ID.'}
        return [pscustomobject]@{Status='Submitted';JobId=[int]$job;OutputBin=$label}
    } finally {if($stream){$stream.Dispose()};if($queue){$queue.Dispose()};if($server){$server.Dispose()};if($converter){$converter.Dispose()}}
}

function Invoke-PrinterUserHelper {
    param([string]$RequestPath)
    $request=$null
    try {
        if((Get-Item -LiteralPath $RequestPath -ErrorAction Stop).Length -gt 32768){throw 'The user-print request exceeds its bound.'}
        $request=([IO.File]::ReadAllText($RequestPath) | ConvertFrom-Json -ErrorAction Stop)
        if($request.Version -ne 1 -or $request.Id -notmatch '^[a-f0-9]{32}$' -or $request.Action -notin @('ReadPreferences','PrintTestPage','SetOutputBin')){throw 'Invalid user-print request.'}
        $result=Invoke-PrinterUserCore -Action $request.Action -Row $request.Row -Session $request.Session -Choice $request.Choice -Fingerprint $request.Fingerprint -OutputProfile (Get-PrinterOutputValue $request 'OutputProfile') -OutputFingerprint ([string](Get-PrinterOutputValue $request 'OutputFingerprint' ''))
        $reply=[pscustomobject]@{Id=$request.Id;Sid=$request.Session.Sid;SessionId=$request.Session.SessionId;LogonTime=$request.Session.LogonTime;Action=$request.Action;Success=$true;Result=$result;Error=''}
    } catch {
        if(-not $request){throw}
        $reply=[pscustomobject]@{Id=$request.Id;Sid=$request.Session.Sid;SessionId=$request.Session.SessionId;LogonTime=$request.Session.LogonTime;Action=$request.Action;Success=$false;Result=$null;Error=[string]$_.Exception.Message}
    }
    $folder=Join-Path (Split-Path -Parent $RequestPath) 'result'
    $path=Join-Path $folder 'reply.json'
    $bytes=[Text.Encoding]::UTF8.GetBytes(($reply | ConvertTo-Json -Depth 10 -Compress))
    if($bytes.Length -gt 1048576){throw 'The user-print result exceeds its supported bound.'}
    if(([IO.File]::GetAttributes($folder) -band [IO.FileAttributes]::ReparsePoint) -ne 0 -or ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint) -ne 0){throw 'The result location cannot be a reparse point.'}
    # The administrator precreates this file. The user cannot replace its directory.
    $writer=[IO.FileStream]::new($path,[IO.FileMode]::Open,[Security.AccessControl.FileSystemRights]::WriteData,[IO.FileShare]::None,4096,[IO.FileOptions]::None,$null)
    try{$writer.SetLength(0);$writer.Write($bytes,0,$bytes.Length);$writer.Flush()}finally{$writer.Dispose()}
}

function New-PrinterUserTaskService { return New-Object -ComObject Schedule.Service }
function Get-PrinterUserUnsafeWriteRights {
    return [Security.AccessControl.FileSystemRights]'WriteData,AppendData,WriteExtendedAttributes,WriteAttributes,Delete,DeleteSubdirectoriesAndFiles,ChangePermissions,TakeOwnership'
}
function Get-PrinterUserResultRights {
    return [Security.AccessControl.FileSystemRights]'ReadData,WriteData,ReadAttributes,ReadPermissions,Synchronize'
}

function Invoke-PrinterUserScheduledTask {
    param([string]$Root,[string]$Name,$Payload,[double]$TimeoutSeconds=110)
    $service=$null;$folder=$null;$task=$null;$running=$null;$registered=$false;$finished=$false;$result=$null;$cleanupNote='';$operationFailure=$null
    try {
        $service=New-PrinterUserTaskService;$service.Connect();$folder=$service.GetFolder('\')
        $definition=$service.NewTask(0);$definition.RegistrationInfo.Description='Support Tools: one confirmed printer operation in a selected signed-in user session.'
        $definition.Principal.UserId=[string]$Payload.Session.Sid;$definition.Principal.LogonType=3;$definition.Principal.RunLevel=0
        $definition.Settings.Hidden=$true;$definition.Settings.Enabled=$true;$definition.Settings.AllowDemandStart=$true;$definition.Settings.DisallowStartIfOnBatteries=$false;$definition.Settings.StopIfGoingOnBatteries=$false;$definition.Settings.ExecutionTimeLimit='PT2M'
        $action=$definition.Actions.Create(0);$action.Path=Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $action.Arguments='-NoProfile -NonInteractive -STA -WindowStyle Hidden -File "'+(Join-Path $Root 'helper.ps1')+'" -RequestPath "'+(Join-Path $Root 'request.json')+'"'
        $action.WorkingDirectory=$Root
        Assert-PrinterUserSession $Payload.Session
        $task=$folder.RegisterTaskDefinition($Name,$definition,2,[string]$Payload.Session.Sid,$null,3,'D:P(A;;FA;;;SY)(A;;FA;;;BA)');$registered=$true
        $baseline=$task.LastRunTime
        $running=$task.RunEx($null,4,[int]$Payload.Session.SessionId,$null)
        $watch=[Diagnostics.Stopwatch]::StartNew();$resultFolder=Join-Path $Root 'result';$replyPath=Join-Path $resultFolder 'reply.json'
        while($watch.Elapsed.TotalSeconds -lt $TimeoutSeconds){
            Start-Sleep -Milliseconds 200
            if($task.State -notin @(2,4)){
                $lastResult=[int]$task.LastTaskResult
                $failedExit=($lastResult -ne 0 -and ($lastResult -lt 0x41300 -or $lastResult -gt 0x413FF))
                $hasReply=([IO.File]::Exists($replyPath) -and (Get-Item -LiteralPath $replyPath -ErrorAction Stop).Length -gt 0)
                if($hasReply -or ($task.LastRunTime -gt $baseline -and $failedExit)){$finished=$true;break}
            }
        }
        if(-not $finished){throw 'The user helper timed out. Reload before retrying; a confirmed operation may already have occurred.'}
        Assert-PrinterUserSession $Payload.Session
        if(-not [IO.File]::Exists($replyPath)){throw 'The user helper returned no result. Check task/PowerShell policy and reload before retrying.'}
        if(([IO.File]::GetAttributes($resultFolder) -band [IO.FileAttributes]::ReparsePoint) -ne 0 -or ([IO.File]::GetAttributes($replyPath) -band [IO.FileAttributes]::ReparsePoint) -ne 0 -or (Get-Item -LiteralPath $replyPath).Length -gt 1048576){throw 'The user helper result is outside its supported boundary.'}
        $reply=[IO.File]::ReadAllText($replyPath)|ConvertFrom-Json -ErrorAction Stop
        if($reply.Id -cne $Payload.Id -or $reply.Sid -cne $Payload.Session.Sid -or $reply.SessionId -ne $Payload.Session.SessionId -or $reply.LogonTime -ne $Payload.Session.LogonTime -or $reply.Action -cne $Payload.Action){throw 'The user helper returned a mismatched session or request.'}
        if(-not $reply.Success){throw [string]$reply.Error}
        if(-not $reply.Result -or -not $reply.Result.PSObject.Properties['Status']){throw 'The user helper returned no operation status.'}
        $result=$reply.Result
    } catch {$operationFailure=$_} finally {
        if($running -and -not $finished){try{$running.Stop()}catch{$cleanupNote='The temporary user-print helper could not be stopped. Reload before retrying.';Write-Warning $cleanupNote}}
        if($registered -and $folder){try{$folder.DeleteTask($Name,0)}catch{$cleanupNote+=' The temporary user-print task could not be removed. Its bounded task may remain on the endpoint.';Write-Warning $cleanupNote}}
        foreach($com in @($running,$task,$folder,$service)){if($com -and [Runtime.InteropServices.Marshal]::IsComObject($com)){[Runtime.InteropServices.Marshal]::FinalReleaseComObject($com)|Out-Null}}
    }
    if($operationFailure){
        if($cleanupNote){throw ($operationFailure.Exception.Message+"`r`n"+$cleanupNote)}
        throw $operationFailure
    }
    if($result){$result|Add-Member -NotePropertyName CleanupWarning -NotePropertyValue $cleanupNote -Force}
    return $result
}

function Invoke-PrinterUserEndpoint {
    param($Request,[string]$ModuleText,[string]$NativeText)
    $script:NativeSource=$NativeText
    if($Request.Action -eq 'ListUsers'){return [pscustomobject]@{Status='Read';Users=@(Get-PrinterUserSessions)}}
    Assert-PrinterUserSession $Request.Session
    $current=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    if($current -eq $Request.Session.Sid -and [Diagnostics.Process]::GetCurrentProcess().SessionId -eq $Request.Session.SessionId -and -not (Test-PrinterUserAdministrator)){
        return Invoke-PrinterUserCore -Action $Request.Action -Row $Request.Row -Session $Request.Session -Choice $Request.Choice -Fingerprint $Request.Fingerprint -OutputProfile (Get-PrinterOutputValue $Request 'OutputProfile') -OutputFingerprint ([string](Get-PrinterOutputValue $Request 'OutputFingerprint' ''))
    }
    if(-not (Test-PrinterUserAdministrator)){throw 'An authorized endpoint administrator is required to start a helper in another user session.'}
    Assert-PrinterUserRow $Request.Row
    $parent=Join-Path $env:ProgramData 'EssilorLuxotticaPrinterUserRequests'
    $id=[guid]::NewGuid().ToString('N');$root=Join-Path $parent $id;$name='EssilorLuxottica-PrinterUser-'+$id
    $cleanup=$true;$result=$null;$operationFailure=$null
    try {
        $security=[Security.AccessControl.DirectorySecurity]::new();$security.SetAccessRuleProtection($true,$false)
        $inherit=[Security.AccessControl.InheritanceFlags]'ContainerInherit,ObjectInherit'
        foreach($sid in @('S-1-5-18','S-1-5-32-544')){$security.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new([Security.Principal.SecurityIdentifier]::new($sid),[Security.AccessControl.FileSystemRights]::FullControl,$inherit,[Security.AccessControl.PropagationFlags]::None,[Security.AccessControl.AccessControlType]::Allow))}
        $security.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new([Security.Principal.SecurityIdentifier]::new([string]$Request.Session.Sid),[Security.AccessControl.FileSystemRights]::ReadAndExecute,$inherit,[Security.AccessControl.PropagationFlags]::None,[Security.AccessControl.AccessControlType]::Allow))
        # Each request gets a fresh private directory; existing directories are never resecured.
        $ancestor=[IO.Path]::GetFullPath($parent)
        while($ancestor){
            if([IO.Directory]::Exists($ancestor) -and ([IO.File]::GetAttributes($ancestor) -band [IO.FileAttributes]::ReparsePoint) -ne 0){throw 'Request staging cannot traverse a reparse point.'}
            $next=[IO.Path]::GetDirectoryName($ancestor);if($next -eq $ancestor){break};$ancestor=$next
        }
        $parentSecurity=[Security.AccessControl.DirectorySecurity]::new();$parentSecurity.SetAccessRuleProtection($true,$false)
        $parentSecurity.SetOwner([Security.Principal.SecurityIdentifier]::new('S-1-5-32-544'))
        foreach($sid in @('S-1-5-18','S-1-5-32-544')){$parentSecurity.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new([Security.Principal.SecurityIdentifier]::new($sid),[Security.AccessControl.FileSystemRights]::FullControl,$inherit,[Security.AccessControl.PropagationFlags]::None,[Security.AccessControl.AccessControlType]::Allow))}
        $parentSecurity.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new([Security.Principal.SecurityIdentifier]::new('S-1-5-11'),[Security.AccessControl.FileSystemRights]::ReadAndExecute,$inherit,[Security.AccessControl.PropagationFlags]::None,[Security.AccessControl.AccessControlType]::Allow))
        if(-not [IO.Directory]::Exists($parent)){[IO.Directory]::CreateDirectory($parent,$parentSecurity)|Out-Null}
        $existingSecurity=[IO.Directory]::GetAccessControl($parent)
        if($existingSecurity.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin @('S-1-5-18','S-1-5-32-544')){throw 'The existing request parent has an untrusted owner.'}
        $writeRights=Get-PrinterUserUnsafeWriteRights
        foreach($rule in $existingSecurity.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])){
            if($rule.AccessControlType -eq [Security.AccessControl.AccessControlType]::Allow -and $rule.IdentityReference.Value -notin @('S-1-5-18','S-1-5-32-544') -and ($rule.FileSystemRights -band $writeRights) -ne 0){throw 'The existing request parent permits untrusted changes.'}
        }
        if(([IO.File]::GetAttributes($parent) -band [IO.FileAttributes]::ReparsePoint) -ne 0){throw 'The request parent cannot be a reparse point.'}
        if([IO.Directory]::Exists($root)){throw 'The request directory already exists.'}
        $security.SetOwner([Security.Principal.SecurityIdentifier]::new('S-1-5-32-544'))
        [IO.Directory]::CreateDirectory($root,$security)|Out-Null
        $resultFolder=Join-Path $root 'result';[IO.Directory]::CreateDirectory($resultFolder,$security)|Out-Null
        $resultSecurity=[Security.AccessControl.FileSecurity]::new();$resultSecurity.SetAccessRuleProtection($true,$false)
        $resultSecurity.SetOwner([Security.Principal.SecurityIdentifier]::new('S-1-5-32-544'))
        foreach($sid in @('S-1-5-18','S-1-5-32-544')){$resultSecurity.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new([Security.Principal.SecurityIdentifier]::new($sid),[Security.AccessControl.FileSystemRights]::FullControl,[Security.AccessControl.AccessControlType]::Allow))}
        $resultSecurity.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new([Security.Principal.SecurityIdentifier]::new([string]$Request.Session.Sid),(Get-PrinterUserResultRights),[Security.AccessControl.AccessControlType]::Allow))
        $initial=[IO.File]::Create((Join-Path $resultFolder 'reply.json'),4096,[IO.FileOptions]::None,$resultSecurity);$initial.Dispose()
        [IO.File]::WriteAllText((Join-Path $root 'SupportTools.PrinterUserPrinting.psm1'),$ModuleText,[Text.UTF8Encoding]::new($true))
        [IO.File]::WriteAllText((Join-Path $root 'SupportTools.PrinterUserNative.cs'),$NativeText,[Text.UTF8Encoding]::new($true))
        $helper='param([string]$RequestPath)' + "`r`n" + 'Import-Module (Join-Path $PSScriptRoot ''SupportTools.PrinterUserPrinting.psm1'') -Force -ErrorAction Stop' + "`r`n" + 'Invoke-PrinterUserHelper -RequestPath $RequestPath'
        [IO.File]::WriteAllText((Join-Path $root 'helper.ps1'),$helper,[Text.UTF8Encoding]::new($true))
        $payload=[pscustomobject]@{Version=1;Id=$id;Action=$Request.Action;Row=$Request.Row;Session=$Request.Session;Choice=$Request.Choice;Fingerprint=$Request.Fingerprint;OutputProfile=(ConvertTo-PrinterOutputProfilePayload (Get-PrinterOutputValue $Request 'OutputProfile'));OutputFingerprint=[string](Get-PrinterOutputValue $Request 'OutputFingerprint' '')}
        $json=$payload|ConvertTo-Json -Depth 8 -Compress
        if($json.Length -gt 32768){throw 'The user request exceeds its supported bound.'}
        [IO.File]::WriteAllText((Join-Path $root 'request.json'),$json,[Text.UTF8Encoding]::new($false))
        $result=Invoke-PrinterUserScheduledTask -Root $root -Name $name -Payload $payload
    } catch {$operationFailure=$_} finally {
        # Delete only known leaves and empty directories; never traverse user-created trees.
        if([IO.Directory]::Exists($root)){
            try {
                if(([IO.File]::GetAttributes($root) -band [IO.FileAttributes]::ReparsePoint) -ne 0 -or -not [IO.Path]::GetFullPath($root).StartsWith([IO.Path]::GetFullPath($parent)+'\',[StringComparison]::OrdinalIgnoreCase)){throw 'Unsafe cleanup boundary.'}
                if([IO.Directory]::Exists((Join-Path $root 'result'))){
                    if(([IO.File]::GetAttributes((Join-Path $root 'result')) -band [IO.FileAttributes]::ReparsePoint) -ne 0){throw 'Unsafe result cleanup boundary.'}
                    [IO.File]::Delete((Join-Path (Join-Path $root 'result') 'reply.json'))
                    [IO.Directory]::Delete((Join-Path $root 'result'),$false)
                }
                foreach($leaf in @('request.json','helper.ps1','SupportTools.PrinterUserPrinting.psm1','SupportTools.PrinterUserNative.cs')){[IO.File]::Delete((Join-Path $root $leaf))}
                [IO.Directory]::Delete($root,$false)
            }catch{$cleanup=$false}
        }
        if(-not $cleanup){Write-Warning 'The temporary user-print helper could not be fully cleaned up. Its bounded task/request may remain on the endpoint.'}
    }
    if($operationFailure){
        if(-not $cleanup){throw ($operationFailure.Exception.Message+"`r`n"+'The temporary user-print request files could not be fully removed.')}
        throw $operationFailure
    }
    if(-not $cleanup -and $result){$existing=if($result.PSObject.Properties['CleanupWarning']){[string]$result.CleanupWarning}else{''};$result|Add-Member -NotePropertyName CleanupWarning -NotePropertyValue ($existing+' The temporary user-print request files could not be fully removed.') -Force}
    return $result
}

function Get-PrinterUserEndpointScript {
    return {
        param($Request,[string]$ModuleText,[string]$NativeText)
        $ErrorActionPreference='Stop'
        $module=New-Module -Name SupportToolsPrinterUserEndpoint -ScriptBlock ([scriptblock]::Create($ModuleText))
        try { & $module {param($R,$M,$N) Invoke-PrinterUserEndpoint $R $M $N} $Request $ModuleText $NativeText }
        finally {Remove-Module $module -Force -ErrorAction SilentlyContinue}
    }
}

function Invoke-PrinterUserOperation {
    param([ValidateSet('ListUsers','ReadPreferences','PrintTestPage','SetOutputBin')][string]$Action,$Device,[pscredential]$Credential,$Row,$Session,$Choice,[string]$Fingerprint,$OutputProfile,[string]$OutputFingerprint='')
    if(-not $Device -or [string]::IsNullOrWhiteSpace([string]$Device.Name) -or -not $Row -or [string]::IsNullOrWhiteSpace([string]$Row.PrinterName)){throw 'A captured target and printer are required.'}
    $request=[pscustomobject]@{Action=$Action;Row=$Row;Session=$Session;Choice=$Choice;Fingerprint=$Fingerprint;OutputProfile=(ConvertTo-PrinterOutputProfilePayload $OutputProfile);OutputFingerprint=$OutputFingerprint}
    $text=[IO.File]::ReadAllText((Join-Path $PSScriptRoot 'SupportTools.PrinterOutputBins.ps1'))+"`r`n"+[IO.File]::ReadAllText($PSCommandPath)
    $native=[IO.File]::ReadAllText((Join-Path $PSScriptRoot 'SupportTools.PrinterUserNative.cs'))+"`r`n// SupportTools output inventory implementation`r`n"+[IO.File]::ReadAllText((Join-Path $PSScriptRoot 'SupportTools.PrinterOutputNative.cs'))
    $connection=$null
    try {
        if($Device.IsLocal){$result=Invoke-PrinterUserEndpoint $request $text $native}
        else {
            if(-not $Credential){throw 'An authorized credential for this endpoint is required.'}
            $connection=New-PrinterPSSession -Device $Device -Credential $Credential
            $results=@(Invoke-Command -Session $connection -ScriptBlock (Get-PrinterUserEndpointScript) -ArgumentList @($request,$text,$native) -ErrorAction Stop)
            if($results.Count -ne 1){throw 'The user-print endpoint returned an invalid response.'};$result=$results[0]
        }
        if(-not $result -or -not $result.PSObject.Properties['Status']){throw 'The user-print endpoint returned no status.'}
        [pscustomobject]@{Action=$Action;TargetName=[string]$Device.Name;PrinterName=[string]$Row.PrinterName;Session=$Session;Result=$result}
    } finally {if($connection){Remove-PSSession $connection -ErrorAction SilentlyContinue}}
}

Export-ModuleMember -Function Invoke-PrinterUserOperation,Get-PrinterUserEndpointScript,Invoke-PrinterUserHelper,Get-PrinterUserSessions,Get-PrinterOutputProfile,Save-PrinterOutputProfile,Get-PrinterOutputProfilePath,Get-PrinterOutputOptionKey,Test-PrinterOutputAutomatic
