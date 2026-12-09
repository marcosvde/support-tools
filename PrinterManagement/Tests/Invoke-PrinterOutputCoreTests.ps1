#requires -Version 5.1
[CmdletBinding()]param([switch]$NativeWarm)
$ErrorActionPreference='Stop'
$root=Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$modulePath=Join-Path $root 'PrinterManagement\SupportTools.PrinterUserPrinting.psm1'
Import-Module $modulePath -Force
$module=Get-Module SupportTools.PrinterUserPrinting
$native=[IO.File]::ReadAllText((Join-Path $root 'PrinterManagement\SupportTools.PrinterUserNative.cs'))
$outputNative=[IO.File]::ReadAllText((Join-Path $root 'PrinterManagement\SupportTools.PrinterOutputNative.cs'))
$combined=$native+"`r`n// SupportTools output inventory implementation`r`n"+$outputNative
if($NativeWarm){
    Add-Type -TypeDefinition $native -ErrorAction Stop
    & $module {param($Text)$script:NativeSource=$Text;Initialize-PrinterOutputNative} $combined
    if(-not ('SupportTools.PrinterUser.OutputSnmp' -as [type])){throw 'Warm native loading did not compile the output implementation.'}
    'PASS: actual warm native loading extracts the staged output implementation without duplicate types.'
    exit 0
}
& $module {param($Text)$script:NativeSource=$Text;Initialize-PrinterUserNative;Initialize-PrinterOutputNative} $combined
if(-not ('SupportTools.PrinterUser.Native' -as [type]) -or -not ('SupportTools.PrinterUser.OutputSnmp' -as [type])){throw 'Concatenated staged native source did not compile.'}
Add-Type -AssemblyName System.Printing
Add-Type -AssemblyName ReachFramework
# Reuse only the established native/driver boundary fixtures; production core remains real.
$tokens=$null;$errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'Tests\Invoke-PrinterUserPrintingTests.ps1'),[ref]$tokens,[ref]$errors)
$setup=@($ast.FindAll({param($Node)$Node -is [Management.Automation.Language.CommandAst] -and $Node.Extent.Text.StartsWith('& $module {') -and $Node.Extent.Text.Contains('function script:Initialize-PrinterUserNative')},$true))
if($setup.Count -ne 1){throw 'The existing operational-boundary fixture is ambiguous.'}
& $module ([scriptblock]::Create($setup[0].CommandElements[1].ScriptBlock.Extent.Text.TrimStart('{').TrimEnd('}')))
& $module {function script:Get-PrinterOutputDiscovery {param($Row)$script:F.Discovery}}
$script:CoreCount=0
function Assert-OutputCore {param([bool]$Value,[string]$Message)if(-not $Value){throw $Message};$script:CoreCount++}
$framework='http://schemas.microsoft.com/windows/2003/08/printing/printschemaframework'
$standard='http://schemas.microsoft.com/windows/2003/08/printing/printschemakeywords'
$vendor='http://schemas.lexmark.com/windows/2007/01/printing/printschemakeywords'
$session=[pscustomobject]@{Account='EXAMPLE\Fixture';Sid='S-1-5-21-1-2-3-1001';SessionId=1;LogonTime=12345}
$row=[pscustomobject]@{PrinterName='Fixture printer';DriverName='Fixture driver';PortName='fixture-port';PortIPAddress='192.0.2.20';EndpointName='fixture.invalid'}
$ticket='<psf:PrintTicket xmlns:psf="'+$framework+'" xmlns:psk="'+$standard+'" xmlns:l="'+$vendor+'" version="1"><psf:Feature name="psk:JobOutputBin"><psf:Option name="l:LxkOutputBin3"/></psf:Feature><psf:Feature name="psk:PageOrientation"><psf:Option name="psk:Portrait"/></psf:Feature></psf:PrintTicket>'
function New-CoreFixture {
    param([int]$ChoiceCount=14,[switch]$MultipleScopes)
    $names=@('USEPRINTER','LxkStandardOut')+@(1..($ChoiceCount-2)|ForEach-Object {'LxkOutputBin'+$_})
    $caps='<psf:PrintCapabilities xmlns:psf="'+$framework+'" xmlns:psk="'+$standard+'" xmlns:l="'+$vendor+'" version="1"><psf:Feature name="psk:JobOutputBin">'+(($names|ForEach-Object {'<psf:Option name="l:'+$_+'"/>'}) -join '')+'</psf:Feature>'
    if($MultipleScopes){$caps+='<psf:Feature name="psk:PageOutputBin"><psf:Option name="l:LxkStandardOut"/></psf:Feature>'}
    $caps+='</psf:PrintCapabilities>'
    $f=@{Mode='Success';TicketText=$ticket;CapsText=$caps;Reads=0;SessionChecks=0;RowChecks=0;Saves=0;Pages=0;Saved=$false;Candidate=$null;ConverterDisposed=0;QueueDisposed=0;ServerDisposed=0;Lines=@();PrintBytes=$null;BaseBytes=$null;Discovery=[pscustomobject]@{State='Confirmed';Reason='Fixture';Address=$row.PortIPAddress;Identity='';Outputs=@([pscustomobject]@{Index=1;Name='Standard Bin'})+@(1..4|ForEach-Object {[pscustomobject]@{Index=($_+1);Name=('Output Bin '+$_)}})}}
    & $module {param($Fixture)$script:F=$Fixture} $f
    return $f
}
function Invoke-CoreRead {param($Profile)& $module {param($R,$S,$P)Invoke-PrinterUserCore ReadPreferences $R $S -OutputProfile $P} $row $session $Profile}
$f=New-CoreFixture;$read=Invoke-CoreRead
Assert-OutputCore ($read.Options.Count -eq 6 -and $read.DriverOptions.Count -eq 14 -and $read.OutputBin -eq 'Bin 3' -and $read.OutputState.State -eq 'Detected') 'Production read must filter installed outputs and retain raw driver choices/current user preference.'
foreach($mode in @('Uninstalled','StaleSave','StalePrint')){
    $f=New-CoreFixture;$read=Invoke-CoreRead
    $choice=$read.DriverOptions|Where-Object {$_.OptionName -eq $(if($mode -eq 'Uninstalled'){'LxkOutputBin8'}else{'LxkOutputBin4'})}
    $fingerprint=if($mode -eq 'Uninstalled'){$read.OutputFingerprint}else{'0'*64}
    $failed=$false
    try{& $module {param($A,$R,$S,$C,$P,$H)Invoke-PrinterUserCore $A $R $S $C $P -OutputFingerprint $H} $(if($mode -eq 'StalePrint'){'PrintTestPage'}else{'SetOutputBin'}) $row $session $choice $read.Fingerprint $fingerprint}catch{$failed=$true}
    Assert-OutputCore ($failed -and $f.Saves -eq 0 -and $f.Pages -eq 0) ('Production preflight must reject '+$mode+' before a printer change.')
    Assert-OutputCore ($f.ConverterDisposed -eq 2 -and $f.QueueDisposed -eq 2 -and $f.ServerDisposed -eq 2) 'Native provider resources must close on output-preflight failure.'
}
$f=New-CoreFixture 91;$read=Invoke-CoreRead
Assert-OutputCore ($read.DriverOptions.Count -eq 91 -and $read.Options.Count -eq 6) 'A large universal-driver inventory must read successfully without exposing uninstalled outputs.'
$f=New-CoreFixture 257;$failed=$false;try{Invoke-CoreRead}catch{$failed=$true}
Assert-OutputCore ($failed -and $f.Saves -eq 0 -and $f.Pages -eq 0 -and $f.ConverterDisposed -eq 1) 'Driver inventories over the supported bound must fail and release resources.'
$f=New-CoreFixture -MultipleScopes;$read=Invoke-CoreRead
Assert-OutputCore ($read.Options.Count -eq 0 -and $read.CanPrintTest -and $read.OutputState.State -eq 'DriverUnavailable') 'Multiple output scopes must remain uneditable while current-user testing is available.'
$result=& $module {param($R,$S,$P,$H)Invoke-PrinterUserCore PrintTestPage $R $S -Fingerprint $P -OutputFingerprint $H} $row $session $read.Fingerprint $read.OutputFingerprint
Assert-OutputCore ($result.Status -eq 'Submitted' -and $f.Pages -eq 1 -and $f.PrintBytes[0] -eq 1) 'Uneditable output scopes must still print using the original complete user preferences at the mocked print boundary.'
$f=New-CoreFixture;$f.Discovery.State='Unknown';$f.Discovery.Outputs=@();$read=Invoke-CoreRead
$profilePath=Join-Path $root ('tmp\output-bin-tests\'+[guid]::NewGuid().ToString('N')+'\CoreOutputs.json')
$profile=Save-PrinterOutputProfile -Binding $read.OutputState.Binding -Options $read.DriverOptions -Selected @($read.DriverOptions[1..5]) -Path $profilePath
$configured=Invoke-CoreRead $profile
Assert-OutputCore ($configured.OutputState.State -eq 'Configured' -and $configured.Options.Count -eq 6) 'Production core must apply a valid technician profile only as a labeled fallback.'
$expired=$profile.PSObject.Copy();$expired.ExpiresUtc=[DateTimeOffset]::UtcNow.AddDays(-1).ToString('o')
$expiredRead=Invoke-CoreRead $expired
Assert-OutputCore ($expiredRead.OutputState.State -eq 'Unconfirmed' -and $expiredRead.Options.Count -eq 14 -and $expiredRead.OutputFingerprint -cne $configured.OutputFingerprint) 'Expired validation must restore unknown driver choices and invalidate the output fingerprint.'
foreach($action in @('SetOutputBin','PrintTestPage')){
    $failed=$false
    try{& $module {param($A,$R,$S,$P,$H,$O,$C)Invoke-PrinterUserCore $A $R $S -Fingerprint $P -OutputFingerprint $H -OutputProfile $O -Choice $C} $action $row $session $configured.Fingerprint $configured.OutputFingerprint $expired $configured.Options[5]}catch{$failed=$true}
    Assert-OutputCore ($failed -and $f.Saves -eq 0 -and $f.Pages -eq 0) 'Expired profiles must block a write/print captured before expiry.'
}
$invalid=$profile.PSObject.Copy();$invalid|Add-Member NoteProperty Credential 'fixture-not-a-secret'
$failed=$false;try{Invoke-PrinterUserOperation ReadPreferences -Device ([pscustomobject]@{Name='fixture.invalid';IsLocal=$true}) -Row $row -Session $session -OutputProfile $invalid}catch{$failed=$true}
Assert-OutputCore ($failed -and $f.Saves -eq 0 -and $f.Pages -eq 0) 'Public transport must reject extra profile fields before loading sources or staging any helper.'
"PASS: $script:CoreCount actual installed-output core assertions: native source loading, global driver bounds, filtered reads, preflight, preference preservation, profiles and transport payload rejection."
