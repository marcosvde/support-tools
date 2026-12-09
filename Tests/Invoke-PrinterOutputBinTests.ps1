#requires -Version 5.1
[CmdletBinding()]param([switch]$SkipLoopback)
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'PrinterManagement\SupportTools.PrinterUserPrinting.psm1') -Force
$module=Get-Module SupportTools.PrinterUserPrinting
Add-Type -Path (Join-Path $root 'PrinterManagement\SupportTools.PrinterOutputNative.cs') -ErrorAction Stop
Add-Type -AssemblyName PresentationFramework
$script:Count=0
function Assert-Test {param([bool]$Value,[string]$Message)if(-not $Value){throw $Message};$script:Count++}
function New-OutputChoice {param($Name,$Display,$Namespace='http://schemas.lexmark.com/windows/2007/01/printing/printschemakeywords')[pscustomobject]@{FeatureNamespace='http://schemas.microsoft.com/windows/2003/08/printing/printschemakeywords';FeatureName='JobOutputBin';OptionNamespace=$Namespace;OptionName=$Name;Display=$Display}}
function Resolve-Test {param($Row,$Options,$Discovery,$Profile) & $module {param($R,$O,$D,$P)Resolve-PrinterOutputOptions $R $O $D $P} $Row $Options $Discovery $Profile}
$row=[pscustomobject]@{PrinterName='Fixture printer';DriverName='Lexmark MS810 Series XL';PortName='fixture-port';PortIPAddress='192.0.2.20';EndpointName='fixture.invalid'}
$options=@((New-OutputChoice USEPRINTER 'Use printer setting'),(New-OutputChoice LxkStandardOut 'Standard Bin'))+@(1..12|ForEach-Object {New-OutputChoice ('LxkOutputBin'+$_) ('Bin '+$_)})
$discovery=[pscustomobject]@{State='Confirmed';Reason='CompletePrinterMibTable';Address=$row.PortIPAddress;Identity=('A'*64);DeviceIndex=1;Outputs=@([pscustomobject]@{Index=1;Name='Standard Bin'})+@(1..4|ForEach-Object {[pscustomobject]@{Index=($_+1);Name=('Output Bin '+$_)}})}
$resolved=Resolve-Test $row $options $discovery
Assert-Test ($resolved.State -eq 'Detected' -and $resolved.PhysicalCount -eq 5 -and $resolved.Options.Count -eq 6) 'A complete Lexmark five-output table must remove uninstalled family bins and keep the automatic choice separately.'
Assert-Test (($resolved.Options.OptionName -join ',') -eq 'USEPRINTER,LxkStandardOut,LxkOutputBin1,LxkOutputBin2,LxkOutputBin3,LxkOutputBin4') 'Exact name mapping must not use SNMP row indexes as driver bin numbers.'
$unknown=[pscustomobject]@{State='Unknown';Reason='CommunicationUnavailable';Address=$row.PortIPAddress;Identity='';Outputs=@()}
$notConfirmed=Resolve-Test $row $options $unknown
Assert-Test ($notConfirmed.State -eq 'Unconfirmed' -and $null -eq $notConfirmed.PhysicalCount -and $notConfirmed.Options.Count -eq 14) 'Unavailable discovery must retain explicitly unconfirmed driver choices instead of declaring bins absent.'
$different=$discovery.PSObject.Copy();$different.Outputs=@([pscustomobject]@{Index=77;Name='Standard Bin'})
$single=Resolve-Test $row $options $different
Assert-Test ($single.State -eq 'Detected' -and $single.PhysicalCount -eq 1 -and $single.Options.Count -eq 2) 'A confirmed single output retains only that physical option plus automatic selection.'
$different.Outputs=@([pscustomobject]@{Index=1;Name='Unmapped accessory'})
$unmapped=Resolve-Test $row $options $different
Assert-Test ($unmapped.State -eq 'Unconfirmed' -and $unmapped.Reason -eq 'PhysicalOutputsCouldNotBeMapped') 'Unmapped hardware names must not be guessed from model, row index or generic driver.'
$different.Outputs=@([pscustomobject]@{Index=1;Name='Bin 3'},[pscustomobject]@{Index=2;Name='Output Bin 3'})
Assert-Test ((Resolve-Test $row $options $different).State -eq 'Unconfirmed') 'Two physical outputs must not collapse silently into one driver option.'
$duplicate=@($options)+@((New-OutputChoice LxkDuplicate 'Output Bin 3'))
Assert-Test ((Resolve-Test $row $duplicate $discovery).State -eq 'Unconfirmed') 'Ambiguous driver labels must not produce a verified mapping.'
Assert-Test ((Resolve-Test $row @() $discovery).State -eq 'DriverUnavailable') 'A missing editable driver feature must not imply a single physical output.'
foreach($case in @(@('HP','HP Universal Printing PCL 6','Upper Output Bin'),@('Xerox','Xerox Global Print Driver PCL6','Left Tray'),@('Ricoh','RICOH PCL6','Finisher Shift Tray'),@('Canon','Canon Generic Plus PCL6','Tray A'),@('Brother','Brother family driver','Face Down'),@('Zebra','Zebra fixture driver','Card Output'))){
    $r=$row.PSObject.Copy();$r.DriverName=$case[1]
    $o=@((New-OutputChoice PrinterDefault 'Printer default' 'urn:fixture:vendor'),(New-OutputChoice PhysicalA $case[2] 'urn:fixture:vendor'),(New-OutputChoice PhysicalB 'Another accessory' 'urn:fixture:vendor'))
    $d=$discovery.PSObject.Copy();$d.Outputs=@([pscustomobject]@{Index=31;Name=$case[2].ToUpperInvariant()})
    $value=Resolve-Test $r $o $d
    Assert-Test ($value.State -eq 'Detected' -and $value.PhysicalCount -eq 1 -and $value.Options.Count -eq 2) ('Generic matching failed for synthetic '+$case[0]+' data; this fixture does not claim live vendor validation.')
}
$second=$row.PSObject.Copy();$second.PortIPAddress='192.0.2.21';$other=$discovery.PSObject.Copy();$other.Address=$second.PortIPAddress;$other.Outputs=@([pscustomobject]@{Index=1;Name='Standard Bin'},[pscustomobject]@{Index=88;Name='Bin 1'})
$otherResult=Resolve-Test $second $options $other
Assert-Test ($otherResult.PhysicalCount -eq 2 -and $otherResult.Binding.Key -cne $resolved.Binding.Key) 'Two devices using the same global driver must keep independent physical output configurations.'
Assert-Test ((Resolve-Test $row @($options|Sort-Object Display -Descending) $discovery).Fingerprint -ceq $resolved.Fingerprint) 'Output signatures must remain stable when driver enumeration order changes.'
'PASS: actual physical-output mapping, global-driver isolation, single/multiple/unknown states, automatic options and ambiguity handling.'

$fixtureRoot=Join-Path $root ('tmp\output-bin-tests\'+[guid]::NewGuid().ToString('N'));[IO.Directory]::CreateDirectory($fixtureRoot)|Out-Null
$profilePath=Join-Path $fixtureRoot 'OutputConfigurations.json'
$profile=Save-PrinterOutputProfile -Binding $notConfirmed.Binding -Options $options -Selected @($options[1..5]) -Path $profilePath
$configured=Resolve-Test $row $options $unknown $profile
Assert-Test ($configured.State -eq 'Configured' -and $configured.PhysicalCount -eq 5 -and $configured.Options.Count -eq 6) 'A technician-verified list must provide a labeled fallback when discovery is unavailable.'
Assert-Test ((Get-PrinterOutputProfile -Binding $notConfirmed.Binding -Path $profilePath).Key -ceq $profile.Key) 'The actual bounded store must read back the selected physical-printer binding.'
Assert-Test (-not [IO.File]::ReadAllText($profilePath).Contains('SNMPCommunity') -and -not [IO.File]::ReadAllText($profilePath).Contains('Fingerprint')) 'The configuration store must contain only physical-option metadata, not credentials or user preference blobs.'
foreach($mode in @('Expired','OtherDevice','OtherDriver','OtherIdentity','WrongOption','ExtendedLifetime','AlteredAddress','AlteredDriver')){
    $p=$profile.PSObject.Copy();$r=$row.PSObject.Copy();$d=$unknown.PSObject.Copy()
    switch($mode){'Expired'{$p.ExpiresUtc=[DateTimeOffset]::UtcNow.AddDays(-1).ToString('o')};'OtherDevice'{$d.Address='192.0.2.99'};'OtherDriver'{$r.DriverName='Another global driver'};'OtherIdentity'{$p.Identity='B'*64;$d.Identity='C'*64};'WrongOption'{$p.OutputKeys=@('0'*64)};'ExtendedLifetime'{$p.ExpiresUtc=[DateTimeOffset]::UtcNow.AddYears(1).ToString('o')};'AlteredAddress'{$p.Address='192.0.2.99'};'AlteredDriver'{$p.DriverName='Another driver'}}
    Assert-Test ((Resolve-Test $r $options $d $p).State -eq 'Unconfirmed') ('Invalid or stale technician configuration must not be applied: '+$mode)
}
Assert-Test ((Resolve-Test $row $options $discovery $profile).State -eq 'Detected') 'Current complete hardware evidence must take precedence over a saved configuration.'
$failed=$false;try{Save-PrinterOutputProfile -Binding $notConfirmed.Binding -Options $options -Selected @($options[0]) -Path $profilePath}catch{$failed=$true}
Assert-Test $failed 'Automatic selection is not a physical output and cannot be saved as the only installed bin.'
$before=[IO.File]::ReadAllText($profilePath);[IO.File]::WriteAllText($profilePath,'invalid json')
$failed=$false;try{Save-PrinterOutputProfile -Binding $notConfirmed.Binding -Options $options -Selected @($options[1]) -Path $profilePath}catch{$failed=$true}
Assert-Test ($failed -and [IO.File]::ReadAllText($profilePath) -eq 'invalid json') 'A corrupt configuration store must not be overwritten silently.'
[IO.File]::WriteAllText($profilePath,$before)
Save-PrinterOutputProfile -Binding $notConfirmed.Binding -Options $options -Selected @() -Path $profilePath -Remove
Assert-Test ($null -eq (Get-PrinterOutputProfile -Binding $notConfirmed.Binding -Path $profilePath)) 'Removing the saved configuration must leave user printer preferences untouched.'
Assert-Test (@(Get-ChildItem -LiteralPath $fixtureRoot -Filter '*.tmp').Count -eq 0) 'Atomic store updates must clean up only their temporary file.'
'PASS: actual bounded atomic output-configuration store, expiry, printer/driver/identity isolation, corrupt-data preservation and explicit removal.'

# Boundary mocks exercise production port/discovery code without any printer access.
& $module {
    function script:Get-PrinterOutputPort {param($Row)if($script:PortMode -eq 'Failure'){throw 'Fixture port read denied.'};$script:Port}
    function script:Invoke-PrinterOutputSnmp {param($Address,$Community,$DeviceIndex)$script:SnmpCalls++;$script:SnmpIndex=$DeviceIndex;$script:Evidence}
}
foreach($mode in @('Success','Disabled','NoCommunity','ChangedAddress','HostName','Multicast','Failure')){
    $port=[pscustomobject]@{Name=$row.PortName;PrinterHostAddress=$row.PortIPAddress;SNMPEnabled=$true;SNMPCommunity='fixture-only';SNMPIndex=7}
    switch($mode){'Disabled'{$port.SNMPEnabled=$false};'NoCommunity'{$port.SNMPCommunity=''};'ChangedAddress'{$port.PrinterHostAddress='192.0.2.99'};'HostName'{$port.PrinterHostAddress='fixture.invalid'};'Multicast'{$port.PrinterHostAddress='239.1.1.1'}}
    $testRow=$row.PSObject.Copy();if($mode -in @('HostName','Multicast')){$testRow.PortIPAddress=$port.PrinterHostAddress}
    & $module {param($P,$M,$D)$script:Port=$P;$script:PortMode=$M;$script:Evidence=$D;$script:SnmpCalls=0;$script:SnmpIndex=0} $port $mode $discovery
    $actual=& $module {param($R)Get-PrinterOutputDiscovery $R} $testRow
    $calls=& $module {$script:SnmpCalls}
    Assert-Test (($mode -eq 'Success' -and $actual.State -eq 'Confirmed' -and $calls -eq 1) -or ($mode -ne 'Success' -and $actual.State -eq 'Unknown' -and $calls -eq 0)) ('Port configuration boundary failed: '+$mode)
    Assert-Test (-not ($actual|ConvertTo-Json -Depth 5).Contains('fixture-only')) 'Configured SNMP credentials must not appear in any returned metadata.'
    if($mode -eq 'Success'){Assert-Test ((& $module {$script:SnmpIndex}) -eq 7) 'The configured printer device index must be honored.'}
}
'PASS: actual queue-port binding, existing SNMP configuration, credential non-disclosure and no network request on unsupported/changed ports.'

# Native protocol parser checks use synthetic responses only.
function Join-FixtureBytes {param([object[]]$Items)$list=[Collections.Generic.List[byte]]::new();foreach($item in $Items){$list.AddRange([byte[]]$item)};return ,$list.ToArray()}
function New-FixtureTlv {param([byte]$Tag,[byte[]]$Data)$length=if($Data.Length -lt 128){[byte[]]@($Data.Length)}elseif($Data.Length -lt 256){[byte[]]@(129,$Data.Length)}else{[byte[]]@(130,($Data.Length -shr 8),($Data.Length -band 255))};return ,(Join-FixtureBytes @([byte[]]@($Tag),$length,$Data))}
function Read-FixtureTlv {param([byte[]]$Data,[ref]$Offset)$tag=$Data[$Offset.Value++];$length=[int]$Data[$Offset.Value++];if($length -band 128){$count=$length-band 127;$length=0;for($i=0;$i -lt $count;$i++){$length=($length-shl 8)+$Data[$Offset.Value++]}};$value=[byte[]]::new($length);[Array]::Copy($Data,$Offset.Value,$value,0,$length);$Offset.Value+=$length;[pscustomobject]@{Tag=$tag;Data=$value}}
function New-FixtureOid {param([string]$Text)$numbers=@($Text.Split('.')|ForEach-Object {[long]$_});$list=[Collections.Generic.List[byte]]::new();$list.Add([byte]($numbers[0]*40+$numbers[1]));foreach($number in $numbers[2..($numbers.Count-1)]){$parts=@();do{$parts=@([byte]($number-band 127))+$parts;$number=$number-shr 7}while($number -gt 0);for($i=0;$i -lt $parts.Count;$i++){$list.Add([byte]($parts[$i]-bor $(if($i -lt $parts.Count-1){128}else{0})))}};return ,(New-FixtureTlv 6 $list.ToArray())}
function New-FixtureResponse {param([byte[]]$Id,[string]$Oid,[string]$Text,[string]$Community='fixture-only',[byte]$Tag=4)
    $binding=New-FixtureTlv 48 (Join-FixtureBytes @((New-FixtureOid $Oid),(New-FixtureTlv $Tag ([Text.Encoding]::UTF8.GetBytes($Text)))))
    $pdu=New-FixtureTlv 162 (Join-FixtureBytes @($Id,[byte[]]@(2,1,0),[byte[]]@(2,1,0),(New-FixtureTlv 48 $binding)))
    return ,(New-FixtureTlv 48 (Join-FixtureBytes @([byte[]]@(2,1,0),(New-FixtureTlv 4 ([Text.Encoding]::UTF8.GetBytes($Community))),$pdu)))
}
$packet=New-FixtureResponse ([byte[]]@(2,1,7)) '1.3.6.1.2.1.43.9.2.1.7.1.5' 'Bin 4'
$parsed=[SupportTools.PrinterUser.OutputSnmp]::Response($packet,7,'fixture-only')
Assert-Test (($parsed.Oid -join '.') -eq '1.3.6.1.2.1.43.9.2.1.7.1.5' -and [Text.Encoding]::UTF8.GetString($parsed.Data) -eq 'Bin 4') 'Native BER parser must read a complete real-format synthetic Printer-MIB response.'
foreach($mode in @('WrongId','WrongCommunity','Truncated','Trailing','WrongType')){
    $data=$packet.Clone();$id=7;$community='fixture-only'
    switch($mode){'WrongId'{$id=8};'WrongCommunity'{$community='other-fixture'};'Truncated'{$data=[byte[]]$data[0..($data.Length-2)]};'Trailing'{$data=[byte[]](@($data)+@(0))};'WrongType'{$data[0]=49}}
    $failed=$false;try{$null=[SupportTools.PrinterUser.OutputSnmp]::Response($data,$id,$community)}catch{$failed=$true};Assert-Test $failed ('Native protocol must reject '+$mode+' data before trusting output inventory.')
}
foreach($mode in @('Hostname','EmptyCommunity','MulticastInvalidIndex','InvalidPort','InvalidTimeout')){
    $address='192.0.2.20';$community='fixture-only';$index=0;$port=161;$timeout=1000
    switch($mode){'Hostname'{$address='fixture.invalid'};'EmptyCommunity'{$community=''};'MulticastInvalidIndex'{$index=-1};'InvalidPort'{$port=0};'InvalidTimeout'{$timeout=0}}
    Assert-Test ([SupportTools.PrinterUser.OutputSnmp]::Read($address,$community,$index,$port,$timeout).State -eq 'Unknown') 'Invalid native inputs must produce no network operation.'
}
'PASS: actual native SNMP request/response code, request identity, bounded BER parsing and malformed input rejection.'
foreach($address in @('239.1.1.1','255.255.255.255','::ffff:239.1.1.1','::ffff:0.0.0.0','ff02::1')){
    Assert-Test ([SupportTools.PrinterUser.OutputSnmp]::Read($address,'fixture-only',0,161,1000).Reason -eq 'InvalidConfiguration') 'Native discovery must refuse non-unicast destinations, including mapped IPv4 addresses, before any packet.'
}

if(-not $SkipLoopback){& (Join-Path $root 'PrinterManagement\Tests\Invoke-PrinterOutputProtocolTests.ps1')}
$testHost=Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
& $testHost -NoProfile -STA -File (Join-Path $root 'PrinterManagement\Tests\Invoke-PrinterOutputCoreTests.ps1')
if($LASTEXITCODE -ne 0){throw 'Installed-output core checks failed.'}
& $testHost -NoProfile -STA -File (Join-Path $root 'PrinterManagement\Tests\Invoke-PrinterOutputCoreTests.ps1') -NativeWarm
if($LASTEXITCODE -ne 0){throw 'Warm native source loading failed.'}
& (Join-Path $root 'PrinterManagement\Tests\Invoke-PrinterOutputUiTests.ps1')
"PASS: $script:Count offline installed-output assertions in PowerShell $($PSVersionTable.PSVersion)."
