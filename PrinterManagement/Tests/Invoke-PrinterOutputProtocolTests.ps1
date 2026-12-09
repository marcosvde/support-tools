#requires -Version 5.1
[CmdletBinding()]param()
$ErrorActionPreference='Stop'
$script:ProtocolCount=0
function Assert-Protocol {param([bool]$Value,[string]$Message)if(-not $Value){throw $Message};$script:ProtocolCount++}
function Read-FixtureOid {param([byte[]]$Data)$values=@();$value=0L;foreach($b in $Data){$value=($value-shl 7)+($b-band 127);if(-not ($b-band 128)){$values+=,$value;$value=0L}};return (@(1,3)+@($values|Select-Object -Skip 1)) -join '.'}
$helperText=@('Join-FixtureBytes','New-FixtureTlv','Read-FixtureTlv','New-FixtureOid','New-FixtureResponse','Read-FixtureOid')|ForEach-Object {'function '+$_+' {'+(Get-Item -LiteralPath ('Function:\'+$_)).ScriptBlock.ToString()+'}'}
$worker=@'
param($Socket,$Probe)
try {
 while(-not $Probe.Stop){
  $peer=[Net.IPEndPoint]::new([Net.IPAddress]::Any,0)
  try{$packet=$Socket.Receive([ref]$peer)}catch [Net.Sockets.SocketException]{continue}
  $offset=0;$envelope=Read-FixtureTlv $packet ([ref]$offset)
  $offset=0;$version=Read-FixtureTlv $envelope.Data ([ref]$offset);$community=Read-FixtureTlv $envelope.Data ([ref]$offset);$pdu=Read-FixtureTlv $envelope.Data ([ref]$offset)
  $offset=0;$id=Read-FixtureTlv $pdu.Data ([ref]$offset);$status=Read-FixtureTlv $pdu.Data ([ref]$offset);$errorIndex=Read-FixtureTlv $pdu.Data ([ref]$offset);$list=Read-FixtureTlv $pdu.Data ([ref]$offset)
  $offset=0;$binding=Read-FixtureTlv $list.Data ([ref]$offset);$offset=0;$oid=Read-FixtureTlv $binding.Data ([ref]$offset)
  $requested=Read-FixtureOid $oid.Data;$Probe.Requests++;$Probe.Types+=,[int]$pdu.Tag
  if($Probe.Mode -eq 'NoReply'){continue}
  $replyOid='1.3.6.1.2.1.43.9.2.1.8.1.1';$text=''
  if($pdu.Tag -eq 160){$replyOid=$requested;$text='Fixture printer serial'}
  elseif($requested -eq '1.3.6.1.2.1.43.9.2.1.7'){if($Probe.Table.Count){$replyOid=$Probe.Table[0].Oid;$text=$Probe.Table[0].Name}}
  else{for($i=0;$i -lt $Probe.Table.Count-1;$i++){if($Probe.Table[$i].Oid -eq $requested){$replyOid=$Probe.Table[$i+1].Oid;$text=$Probe.Table[$i+1].Name;break}}}
  if($Probe.Mode -eq 'RepeatOid'){$replyOid=$requested;$text='Standard Bin'}
  $idBytes=New-FixtureTlv 2 $id.Data
  if($Probe.Mode -eq 'WrongId'){$id.Data[$id.Data.Length-1]=$id.Data[$id.Data.Length-1]-bxor 1;$idBytes=New-FixtureTlv 2 $id.Data}
  $reply=New-FixtureResponse $idBytes $replyOid $text
  if($Probe.Mode -eq 'Truncated'){$reply=[byte[]]$reply[0..($reply.Length-2)]}
  $null=$Socket.Send($reply,$reply.Length,$peer)
 }
}catch{$Probe.Error=$_.Exception.Message}finally{$Probe.Cleaned=$true}
'@
foreach($mode in @('Success','Empty','RepeatOid','WrongId','Truncated','NoReply','Ambiguous','ConfiguredIndex','TooMany')){
    $table=@([pscustomobject]@{Oid='1.3.6.1.2.1.43.9.2.1.7.1.1';Name='Standard Bin'},[pscustomobject]@{Oid='1.3.6.1.2.1.43.9.2.1.7.1.2';Name='Bin 1'},[pscustomobject]@{Oid='1.3.6.1.2.1.43.9.2.1.7.1.3';Name='Bin 2'})
    if($mode -eq 'Empty'){$table=@()}
    if($mode -in @('Ambiguous','ConfiguredIndex')){$table+=,[pscustomobject]@{Oid='1.3.6.1.2.1.43.9.2.1.7.2.1';Name='Another device output'}}
    if($mode -eq 'TooMany'){$table=@(1..65|ForEach-Object {[pscustomobject]@{Oid=('1.3.6.1.2.1.43.9.2.1.7.1.'+$_);Name=('Output '+$_)}})}
    $socket=[Net.Sockets.UdpClient]::new([Net.IPEndPoint]::new([Net.IPAddress]::Loopback,0));$socket.Client.ReceiveTimeout=100
    $port=$socket.Client.LocalEndPoint.Port;$probe=[hashtable]::Synchronized(@{Table=$table;Mode=$mode;Stop=$false;Requests=0;Types=@();Cleaned=$false;Error=''})
    $runspace=[RunspaceFactory]::CreateRunspace();$runspace.Open();$shell=[PowerShell]::Create();$shell.Runspace=$runspace
    $null=$shell.AddScript(($helperText -join "`r`n")).AddScript($worker).AddArgument($socket).AddArgument($probe);$operation=$shell.BeginInvoke()
    try {
        $index=if($mode -eq 'ConfiguredIndex'){2}else{0}
        $result=[SupportTools.PrinterUser.OutputSnmp]::Read('127.0.0.1','fixture-only',$index,$port,6000)
        Assert-Protocol (($result.State -eq 'Confirmed') -eq ($mode -in @('Success','ConfiguredIndex'))) ('Actual UDP/BER output inventory outcome failed: {0}; State={1}; Reason={2}; Requests={3}; ServerError={4}' -f $mode,$result.State,$result.Reason,$probe.Requests,$probe.Error)
        if($mode -eq 'Success'){Assert-Protocol ($result.Outputs.Count -eq 3 -and $result.Outputs[0].Name -eq 'Standard Bin' -and $result.Identity -match '^[A-F0-9]{64}$') 'Actual SNMP walk must retrieve all names and only a hash of optional device identity.'}
        if($mode -eq 'ConfiguredIndex'){Assert-Protocol ($result.Outputs.Count -eq 1 -and $result.DeviceIndex -eq 2) 'Configured hrDeviceIndex must select its device instead of combining outputs from multiple devices.'}
        Assert-Protocol ($probe.Requests -gt 0 -and @($probe.Types|Where-Object {$_ -notin @(160,161)}).Count -eq 0) 'Every packet must be GET or GETNEXT; never SNMP SET or a print request.'
    }finally{
        $probe.Stop=$true
        $null=$shell.EndInvoke($operation);$shell.Dispose();$runspace.Dispose();$socket.Dispose()
    }
    Assert-Protocol ($probe.Cleaned -and -not $probe.Error) 'Loopback responder and native UDP resources must close cleanly.'
}
"PASS: $script:ProtocolCount actual loopback SNMP assertions: read-only packets, complete/empty/bounded walks, device identity/index and malformed/timeout handling."
