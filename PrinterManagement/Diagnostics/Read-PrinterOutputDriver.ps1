#requires -Version 5.1
[CmdletBinding()]
param([ValidatePattern('^CARP\d{4}$')][string]$PrinterId='CARP0072',[string]$ExpectedAddress='')
$ErrorActionPreference='Stop'

function Get-OutputDriverCapabilitySummary {
    param([Xml.XmlDocument]$Xml,[string]$Context)
    $features=@($Xml.SelectNodes('/*/*[local-name()="Feature"]')|Where-Object {(Get-PrinterQName $_ $_.GetAttribute('name')).Name -in @('JobOutputBin','DocumentOutputBin','PageOutputBin','OutputBin')})
    if($features.Count -gt 4){throw 'The driver returned too many output features.'}
    $result=@(foreach($feature in $features){
        $featureName=Get-PrinterQName $feature $feature.GetAttribute('name')
        $options=@($feature.SelectNodes('./*[local-name()="Option"]'))
        if($options.Count -gt 256){throw 'The driver output list exceeds its diagnostic bound.'}
        $choices=@(foreach($option in $options){
            $name=Get-PrinterQName $option $option.GetAttribute('name')
            $display=$option.SelectSingleNode('./*[local-name()="Property" and contains(@name,"DisplayName")]/*[local-name()="Value"]')
            $label=if($display){[string]$display.InnerText}else{$name.Name}
            if($label.Length -gt 256 -or $name.Name.Length -gt 128 -or $name.Namespace.Length -gt 256){throw 'The driver returned oversized output metadata.'}
            $constraints=@(foreach($attribute in $option.Attributes){
                if($attribute.LocalName -eq 'constrained'){$q=Get-PrinterQName $option $attribute.Value;if($q.Name -notin @('None','PrintTicketSettings','AdminSettings','DeviceSettings')){throw 'The driver returned an unknown output constraint.'};$q.Name}
            })
            foreach($property in @($option.SelectNodes('./*[local-name()="Property" or local-name()="ScoredProperty"]'))){
                $q=Get-PrinterQName $property $property.GetAttribute('name')
                if($q.Name -eq 'Constrained'){
                    foreach($value in @($property.SelectNodes('./*[local-name()="Value"]'))){$v=Get-PrinterQName $value $value.InnerText;if($v.Name -notin @('None','PrintTicketSettings','AdminSettings','DeviceSettings')){throw 'The driver returned an unknown output constraint.'};$constraints+=,$v.Name}
                }
            }
            [pscustomobject]@{Name=$name.Name;Namespace=$name.Namespace;Display=$label;Constraints=@($constraints|Sort-Object -Unique)}
        })
        [pscustomobject]@{Feature=$featureName.Name;Namespace=$featureName.Namespace;OptionCount=$choices.Count;ConstraintCounts=@($choices|ForEach-Object {$_.Constraints}|Group-Object|Select-Object Name,Count);Options=$choices}
    })
    [pscustomobject]@{Context=$Context;Features=$result}
}

function Read-OutputDriverCapabilityXml {
    param($Queue,$Ticket)
    $stream=$null;$reader=$null
    try{
        $stream=$Queue.GetPrintCapabilitiesAsXml($Ticket)
        $settings=[Xml.XmlReaderSettings]::new();$settings.DtdProcessing=[Xml.DtdProcessing]::Prohibit;$settings.XmlResolver=$null;$settings.MaxCharactersInDocument=1048576
        $reader=[Xml.XmlReader]::Create($stream,$settings)
        $xml=[Xml.XmlDocument]::new();$xml.XmlResolver=$null;$xml.Load($reader)
        return ,$xml
    }finally{if($reader){$reader.Dispose()};if($stream){$stream.Dispose()}}
}

function Read-OutputDriverData {param([string]$Name) return [SupportTools.PrinterOutputDiagnostic.Reader]::Read($Name)}

function Invoke-OutputDriverDiagnostic {
    param($Row)
    Assert-PrinterUserRow $Row
    Initialize-PrinterUserNative
    Add-Type -AssemblyName System.Printing
    Add-Type -AssemblyName ReachFramework
    $converter=$null;$objects=$null
    try{
        $converter=New-PrinterUserConverter $Row.PrinterName
        # Complete native preferences stay in memory. No save, validation write or print API is used.
        $bytes=Read-PrinterUserDevMode $Row.PrinterName
        $ticket=$converter.ConvertDevModeToPrintTicket($bytes,[System.Printing.PrintTicketScope]::JobScope)
        $current=Get-PrinterTicketOutput (ConvertTo-PrinterTicketXml $ticket)
        $objects=New-PrinterUserQueue $Row.PrinterName
        $summaries=@(Get-OutputDriverCapabilitySummary (Read-OutputDriverCapabilityXml $objects.Queue $ticket) 'NativeCurrentUser')
        foreach($kind in @('UserPrintTicket','DefaultPrintTicket')){
            $other=$objects.Queue.$kind
            if($other){$summaries+=,(Get-OutputDriverCapabilitySummary (Read-OutputDriverCapabilityXml $objects.Queue $other) $kind)}
        }
        Assert-PrinterUserRow $Row
        [pscustomobject]@{Printer=$Row.PrinterName;Driver=$Row.DriverName;Port=$Row.PortName;Address=$Row.PortIPAddress;CurrentOutput=$current;Capabilities=$summaries;DriverData=(Read-OutputDriverData $Row.PrinterName);Saved=$false;Printed=$false;OperationalTaskCreated=$false;PrinterNetworkQueried=$false}
    }finally{if($objects){$objects.Queue.Dispose();$objects.Server.Dispose()};if($converter){$converter.Dispose()}}
}

if(-not [Environment]::Is64BitProcess -or [Threading.Thread]::CurrentThread.GetApartmentState() -ne [Threading.ApartmentState]::STA){throw 'Run this diagnostic in 64-bit Windows PowerShell with -STA.'}
$root=Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module PrintManagement -ErrorAction Stop
Import-Module (Join-Path $root 'PrinterManagement\SupportTools.PrinterUserPrinting.psm1') -Force -ErrorAction Stop
$module=Get-Module SupportTools.PrinterUserPrinting
Add-Type -Path (Join-Path $PSScriptRoot 'PrinterOutputDriverData.cs') -ErrorAction Stop
$catalog=@(Import-Csv -LiteralPath (Join-Path $root 'PrinterManagement\Data\PrinterCatalog.csv')|Where-Object {$_.PRINTER -ceq $PrinterId})
if($catalog.Count -ne 1){throw 'The printer ID must identify exactly one catalog entry.'}
if(-not $ExpectedAddress){$ExpectedAddress=[string]$catalog[0].IP}
if($ExpectedAddress -cne [string]$catalog[0].IP){throw 'The expected address does not match this catalog printer.'}
$printers=@(Get-Printer -ErrorAction Stop|Where-Object {$_.Name -match ('^'+[regex]::Escape($PrinterId)+'(?:\s|$)')})
if($printers.Count -ne 1){throw ('Exactly one local queue for {0} is required. Run on the workstation where that queue is installed.' -f $PrinterId)}
$printer=$printers[0]
$ports=@(Get-PrinterPort -Name ([WildcardPattern]::Escape($printer.PortName)) -ErrorAction Stop|Where-Object {$_.Name -ceq $printer.PortName})
if($ports.Count -ne 1 -or -not $ports[0].PSObject.Properties['PrinterHostAddress'] -or [string]$ports[0].PrinterHostAddress -cne $ExpectedAddress){throw 'The local queue address does not match the selected catalog device.'}
$port=$ports[0]
$row=[pscustomobject]@{PrinterName=$printer.Name;DriverName=$printer.DriverName;PortName=$printer.PortName;PortIPAddress=$ExpectedAddress}
$definitions=@('Get-OutputDriverCapabilitySummary','Read-OutputDriverCapabilityXml','Read-OutputDriverData','Invoke-OutputDriverDiagnostic')|ForEach-Object {'function '+$_+' {'+(Get-Item -LiteralPath ('Function:\'+$_)).ScriptBlock.ToString()+'}'}
$report=& $module {param($Definitions,$Row). ([scriptblock]::Create($Definitions -join "`r`n"));Invoke-OutputDriverDiagnostic $Row} $definitions $row
$report|Add-Member NoteProperty Computer $env:COMPUTERNAME
$report|Add-Member NoteProperty PortSnmpStatusEnabled ([bool]$(if($port.PSObject.Properties['SNMPEnabled']){$port.SNMPEnabled}else{$false}))
Write-Output ('READ_ONLY_OUTPUT_DRIVER_SUMMARY '+([pscustomobject]@{Computer=$report.Computer;Printer=$report.Printer;Driver=$report.Driver;Address=$report.Address;CurrentOutput=$report.CurrentOutput.OptionName;PortSnmpStatusEnabled=$report.PortSnmpStatusEnabled;Capabilities=@($report.Capabilities|ForEach-Object {$c=$_;foreach($feature in $c.Features){[pscustomobject]@{Context=$c.Context;Feature=$feature.Feature;Options=$feature.OptionCount;Constraints=$feature.ConstraintCounts}}});DriverData=$report.DriverData;Saved=$false;Printed=$false;OperationalTaskCreated=$false;PrinterNetworkQueried=$false}|ConvertTo-Json -Depth 7 -Compress))
foreach($feature in $report.Capabilities[0].Features){Write-Output ('OUTPUT_OPTION_IDS '+$feature.Feature+': '+(@($feature.Options|ForEach-Object {$_.Name+'='+($_.Constraints -join '/')}) -join ', '))}
