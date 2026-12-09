#requires -Version 5.1
[CmdletBinding()]param()
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
Add-Type -Path (Join-Path $root 'PrinterManagement\Diagnostics\PrinterOutputDriverData.cs')
$script:Count=0
function Assert-Diagnostic {param([bool]$Value,[string]$Message)if(-not $Value){throw $Message};$script:Count++}
$modulePath=Join-Path $root 'PrinterManagement\SupportTools.PrinterUserPrinting.psm1'
Import-Module $modulePath -Force
$module=Get-Module SupportTools.PrinterUserPrinting
$tokens=$null;$errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'PrinterManagement\Diagnostics\Read-PrinterOutputDriver.ps1'),[ref]$tokens,[ref]$errors)
Assert-Diagnostic ($errors.Count -eq 0) 'The diagnostic must parse in PowerShell 5.1.'
$definitions=@($ast.EndBlock.Statements|Where-Object {$_ -is [Management.Automation.Language.FunctionDefinitionAst]}|ForEach-Object {$_.Extent.Text -replace '^function ','function script:'})
& $module {param($Definitions). ([scriptblock]::Create($Definitions -join "`r`n"))} $definitions

# Construct one real-format PRINTER_ENUM_VALUES record inside a bounded buffer.
foreach($mode in @('KnownSetting','OpaqueValue','UnknownSettingValue','OutsideName','OutsideData','HugeName','MissingTerminator','ControlName','TooMany','Truncated')){
    $buffer=[Runtime.InteropServices.Marshal]::AllocHGlobal(1024)
    try{
        for($i=0;$i -lt 1024;$i++){[Runtime.InteropServices.Marshal]::WriteByte($buffer,$i,0)}
        $name=if($mode -eq 'OpaqueValue'){'PrinterData'}else{'PCOptionalOutputBin'}
        if($mode -eq 'ControlName'){$name="Invalid`nName"}
        $data=if($mode -eq 'UnknownSettingValue'){'fixture-private-content'}else{'HPMailbox5Bin'}
        $nameBytes=[Text.Encoding]::Unicode.GetBytes($name+[char]0);$dataBytes=[Text.Encoding]::Unicode.GetBytes($data+[char]0)
        $namePointer=[IntPtr]::Add($buffer,128);$dataPointer=[IntPtr]::Add($buffer,640)
        [Runtime.InteropServices.Marshal]::Copy($nameBytes,0,$namePointer,$nameBytes.Length);[Runtime.InteropServices.Marshal]::Copy($dataBytes,0,$dataPointer,$dataBytes.Length)
        if($mode -eq 'OutsideName'){$namePointer=[IntPtr]::Add($buffer,1024)}
        if($mode -eq 'OutsideData'){$dataPointer=[IntPtr]::Add($buffer,1024)}
        if($mode -eq 'MissingTerminator'){[Runtime.InteropServices.Marshal]::WriteInt16($buffer,128+$nameBytes.Length-2,65)}
        [Runtime.InteropServices.Marshal]::WriteIntPtr($buffer,0,$namePointer)
        [Runtime.InteropServices.Marshal]::WriteInt32($buffer,8,$(if($mode -eq 'HugeName'){514}else{$nameBytes.Length}))
        [Runtime.InteropServices.Marshal]::WriteInt32($buffer,12,$(if($mode -eq 'OpaqueValue'){3}else{1}))
        [Runtime.InteropServices.Marshal]::WriteIntPtr($buffer,16,$dataPointer)
        [Runtime.InteropServices.Marshal]::WriteInt32($buffer,24,$dataBytes.Length)
        $failed=$false;$result=$null
        try{$result=[SupportTools.PrinterOutputDiagnostic.Reader]::Parse($buffer,$(if($mode -eq 'Truncated'){16}else{1024}),$(if($mode -eq 'TooMany'){257}else{1}))}catch{$failed=$true}
        Assert-Diagnostic ($failed -eq ($mode -notin @('KnownSetting','OpaqueValue','UnknownSettingValue'))) ('Native metadata outcome failed: '+$mode)
        if(-not $failed){
            Assert-Diagnostic ($result.Count -eq 1 -and $result[0].Name -eq $name) 'Native metadata must retain only the bounded driver value name/type/length.'
            Assert-Diagnostic ($result[0].KnownSetting -eq $(if($mode -eq 'KnownSetting'){'HPMailbox5Bin'}else{$null})) 'Opaque and unrecognized values must not leave the native diagnostic.'
            Assert-Diagnostic (-not ($result|ConvertTo-Json -Depth 3).Contains('fixture-private-content')) 'Private driver bytes must not appear in diagnostic output.'
        }
    }finally{[Runtime.InteropServices.Marshal]::FreeHGlobal($buffer)}
}
'PASS: actual native driver metadata parser, bounded pointers/names/counts and private-value suppression.'

$framework='http://schemas.microsoft.com/windows/2003/08/printing/printschemaframework'
$standard='http://schemas.microsoft.com/windows/2003/08/printing/printschemakeywords'
$caps='<psf:PrintCapabilities xmlns:psf="'+$framework+'" xmlns:psk="'+$standard+'" xmlns:hp="urn:fixture:hp"><psf:Feature name="psk:JobOutputBin"><psf:Option name="hp:Main" constrained="psk:None"><psf:Property name="psf:DisplayName"><psf:Value>Main bin</psf:Value></psf:Property></psf:Option><psf:Option name="hp:Bin1" constrained="psk:DeviceSettings"/></psf:Feature><psf:ParameterInit name="hp:PrivateSnapshot"><psf:Value>fixture-private-content</psf:Value></psf:ParameterInit></psf:PrintCapabilities>'
foreach($mode in @('Valid','TooMany','LongDisplay','UnknownConstraint')){
    $text=$caps
    switch($mode){'TooMany'{$text=$text.Replace('<psf:Option name="hp:Bin1" constrained="psk:DeviceSettings"/>',((1..256|ForEach-Object {'<psf:Option name="hp:Bin'+$_+'"/>'}) -join ''))};'LongDisplay'{$text=$text.Replace('Main bin',('X'*257))};'UnknownConstraint'{$text=$text.Replace('psk:DeviceSettings','psk:Unknown')}}
    $xml=[Xml.XmlDocument]::new();$xml.LoadXml($text);$failed=$false;$summary=$null
    try{$summary=& $module {param($Xml)Get-OutputDriverCapabilitySummary $Xml 'Fixture'} $xml}catch{$failed=$true}
    Assert-Diagnostic ($failed -eq ($mode -ne 'Valid')) ('Capability summary bound failed: '+$mode)
    if(-not $failed){Assert-Diagnostic ($summary.Features[0].Options[1].Constraints[0] -eq 'DeviceSettings' -and $summary.Features[0].OptionCount -eq 2) 'Driver output constraints must be captured as evidence, not treated as a physical count.';Assert-Diagnostic (-not ($summary|ConvertTo-Json -Depth 7).Contains('fixture-private-content')) 'Ticket snapshots must not be included in diagnostic metadata.'}
}
foreach($mode in @('Valid','Dtd','Oversized')){
    $text=$caps
    if($mode -eq 'Dtd'){$text='<!DOCTYPE psf:PrintCapabilities [<!ENTITY fixture "unexpected">]>'+$text}
    if($mode -eq 'Oversized'){$text=$text.Replace('fixture-private-content',('X'*1048577))}
    $queue=[pscustomobject]@{Text=$text;Stream=$null}
    $queue|Add-Member ScriptMethod GetPrintCapabilitiesAsXml {param($Ticket)$this.Stream=[IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($this.Text));return $this.Stream}
    $failed=$false;try{& $module {param($Queue)Read-OutputDriverCapabilityXml $Queue $null} $queue|Out-Null}catch{$failed=$true}
    Assert-Diagnostic ($failed -eq ($mode -ne 'Valid') -and -not $queue.Stream.CanRead) 'Capability readers must reject DTD/oversized input and dispose the stream on every outcome.'
}
'PASS: actual output capability summaries, constraints, snapshot exclusion, secure XML bounds and stream cleanup.'

# Reuse the existing user-printing suite's operational boundary fixtures only.
$fixtureAst=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'Tests\Invoke-PrinterUserPrintingTests.ps1'),[ref]$tokens,[ref]$errors)
$setup=@($fixtureAst.FindAll({param($Node)$Node -is [Management.Automation.Language.CommandAst] -and $Node.Extent.Text.StartsWith('& $module {') -and $Node.Extent.Text.Contains('function script:Initialize-PrinterUserNative')},$true))
& $module ([scriptblock]::Create($setup[0].CommandElements[1].ScriptBlock.Extent.Text.TrimStart('{').TrimEnd('}')))
& $module {function script:Read-OutputDriverData {param($Name)[pscustomobject]@{State='Read';Values=@()}};function script:New-PrinterUserQueue {param($Name)if($script:F.Mode -eq 'QueueDenied'){throw 'Fixture denial.'};$q=[pscustomobject]@{UserPrintTicket=$null;DefaultPrintTicket=$null};$s=[pscustomobject]@{};$q|Add-Member ScriptMethod GetPrintCapabilitiesAsXml {param($Ticket)return [IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($script:F.CapsText))};$q|Add-Member ScriptMethod Dispose {$script:F.QueueDisposed++};$s|Add-Member ScriptMethod Dispose {$script:F.ServerDisposed++};return @{Queue=$q;Server=$s}}}
foreach($mode in @('Valid','QueueDenied','StaleRow')){
    $fixtureTicket='<psf:PrintTicket xmlns:psf="'+$framework+'" xmlns:psk="'+$standard+'" xmlns:hp="urn:fixture:hp" version="1"><psf:Feature name="psk:JobOutputBin"><psf:Option name="hp:Main"/></psf:Feature></psf:PrintTicket>'
    $f=@{Mode=$mode;TicketText=$fixtureTicket;CapsText=$caps;Reads=0;Saved=$false;Saves=0;Pages=0;RowChecks=0;ConverterDisposed=0;QueueDisposed=0;ServerDisposed=0}
    $row=[pscustomobject]@{PrinterName='Fixture';DriverName='Fixture HP';PortName='Fixture';PortIPAddress='192.0.2.20'}
    & $module {param($F)$script:F=$F} $f
    $failed=$false;$result=$null;$failure='';try{$result=& $module {param($R)Invoke-OutputDriverDiagnostic $R} $row}catch{$failed=$true;$failure=$_.Exception.Message}
    Assert-Diagnostic ($failed -eq ($mode -ne 'Valid') -and $f.Saves -eq 0 -and $f.Pages -eq 0) ('The actual diagnostic must never submit preference or print mutations. Mode={0}; Failure={1}' -f $mode,$failure)
    Assert-Diagnostic ($f.ConverterDisposed -eq $(if($mode -eq 'StaleRow'){0}else{1})) 'Converter must close on read success and failure.'
    if($mode -eq 'Valid'){Assert-Diagnostic ($f.QueueDisposed -eq 1 -and $f.ServerDisposed -eq 1 -and -not $result.Saved -and -not $result.Printed -and -not $result.PrinterNetworkQueried) 'Read-only diagnostic must close provider resources and report its operation boundary.'}
}
"PASS: $script:Count offline driver diagnostic assertions in PowerShell $($PSVersionTable.PSVersion)."
