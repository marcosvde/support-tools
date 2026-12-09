#requires -Version 5.1
[CmdletBinding()]param()
$ErrorActionPreference='Stop'
if([IntPtr]::Size -ne 8 -or [Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA'){throw 'Run with 64-bit Windows PowerShell -STA.'}
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName System.Windows.Forms
Import-Module CimCmdlets -ErrorAction Stop
Add-Type -TypeDefinition 'public static class PrinterInventoryPortsFixture { public static System.Collections.Hashtable State; }'
$root=Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'Core\SupportTools.Background.psm1') -Force
$script:assertions=0
function Assert-Test {param([bool]$Condition,[string]$Message)if(-not $Condition){throw $Message};$script:assertions++}
function New-FixtureCimPort {
    param([string]$Name,[string]$Address)
    $port=[Microsoft.Management.Infrastructure.CimInstance]::new('MSFT_PrinterPort','root/StandardCimv2')
    $port.CimInstanceProperties.Add([Microsoft.Management.Infrastructure.CimProperty]::Create('Name',$Name,[Microsoft.Management.Infrastructure.CimType]::String,[Microsoft.Management.Infrastructure.CimFlags]::None))
    if($PSBoundParameters.ContainsKey('Address')){$port.CimInstanceProperties.Add([Microsoft.Management.Infrastructure.CimProperty]::Create('PrinterHostAddress',$Address,[Microsoft.Management.Infrastructure.CimType]::String,[Microsoft.Management.Infrastructure.CimFlags]::None))}
    return $port
}
function Reset-Fixture {
    param([string]$Mode='Mixed')
    $ports=@((New-FixtureCimPort 'USB001'),(New-FixtureCimPort 'IP-fixture' '192.0.2.10'),[pscustomobject]@{Name='WSD-fixture'},[pscustomobject]@{Name='FILE:'},[pscustomobject]@{Name='virtual-fixture'},[pscustomobject]@{Name='shared-fixture'},[pscustomobject]@{Name='IP-v6';PrinterHostAddress='2001:db8::10'},[pscustomobject]@{Name='null-address';PrinterHostAddress=$null})
    $deserialized=[Management.Automation.PSSerializer]::Deserialize([Management.Automation.PSSerializer]::Serialize([pscustomobject]@{Name='deserialized-fixture'}))
    $ports+=,$deserialized
    $printers=@($ports|ForEach-Object{[pscustomobject]@{Name=('Fixture '+$_.Name);DriverName='Fixture driver';PortName=$_.Name;Shared=$false;PrinterStatus='Normal'}})
    $printers+=,[pscustomobject]@{Name='Fixture missing port';DriverName='Fixture driver';PortName='missing-port';Shared=$true;PrinterStatus='Offline'}
    if($Mode -eq 'Empty'){$printers=@()}
    if($Mode -eq 'Single'){$printers=@($printers|Where-Object{$_.PortName -eq 'USB001'})}
    $state=[hashtable]::Synchronized(@{Mode=$Mode;Ports=$ports;Printers=$printers;PortReads=0;PrinterReads=0;SessionStarts=0;SessionRemoved=0;CimStarts=0;CimRemoved=0;DefaultCimReads=0;Release=($Mode -ne 'Delay');Started=$false})
    [PrinterInventoryPortsFixture]::State=$state
    return $state
}
$fixtureRoot=Join-Path $root ('tmp\printer-inventory-port-tests\'+[guid]::NewGuid().ToString('N'))
$null=New-Item -Path (Join-Path $fixtureRoot 'Core') -ItemType Directory -Force
$modulePath=Join-Path $fixtureRoot 'Core\SupportTools.PrinterRemoteInventory.psm1'
$boundaryMocks=@'
function Import-Module {param($Name,$ErrorAction)}
function Get-PrinterPort {
    [CmdletBinding()]param($CimSession)
    $state=[PrinterInventoryPortsFixture]::State;$state.PortReads++;$state.Started=$true
    while(-not $state.Release){Start-Sleep -Milliseconds 10}
    if($state.Mode -eq 'PortFailure'){throw 'Synthetic printer-port read failure.'}
    $state.Ports
}
function Get-Printer {
    [CmdletBinding()]param($CimSession)
    $state=[PrinterInventoryPortsFixture]::State;$state.PrinterReads++
    if($state.Mode -eq 'PrinterFailure'){throw 'Synthetic printer read failure.'}
    $state.Printers
}
function Get-CimInstance {
    [CmdletBinding()]param($ClassName,$CimSession)
    $state=[PrinterInventoryPortsFixture]::State
    if($CimSession){$state.DefaultCimReads++}
    if($state.Mode -eq 'DefaultFailure'){Write-Error 'Synthetic default-printer read failure.';return}
    [pscustomobject]@{Name='Fixture USB001';Default=$true}
}
function New-PrinterPSSession {param($Device,$Credential)([PrinterInventoryPortsFixture]::State).SessionStarts++;[pscustomobject]@{Fixture='WinRM'}}
function Invoke-Command {[CmdletBinding()]param($Session,$ScriptBlock)& $ScriptBlock}
function Remove-PSSession {[CmdletBinding()]param($Session)([PrinterInventoryPortsFixture]::State).SessionRemoved++}
function New-PrinterCimSession {param($Device,$Credential)([PrinterInventoryPortsFixture]::State).CimStarts++;[pscustomobject]@{Fixture='CIM'}}
function Remove-CimSession {[CmdletBinding()]param($CimSession)([PrinterInventoryPortsFixture]::State).CimRemoved++}
'@
((Get-Content -LiteralPath (Join-Path $root 'Core\SupportTools.PrinterRemoteInventory.psm1') -Raw)+"`r`n"+$boundaryMocks)|Set-Content -LiteralPath $modulePath -Encoding UTF8
$module=Import-Module $modulePath -Force -PassThru
$device=[pscustomobject]@{Name='fixture.example.invalid';IsLocal=$true}
$tokens=$null;$errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'PrinterManagement\PrinterManagement_Remote_GUI.ps1'),[ref]$tokens,[ref]$errors)
Assert-Test ($errors.Count -eq 0) 'GUI must parse.'
function Get-TestFunction {param([string]$Name)$nodes=@($ast.EndBlock.Statements|Where-Object{$_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -eq $Name});if($nodes.Count -ne 1){throw ('Missing function: '+$Name)};$nodes[0].Extent.Text}
function Get-TestStatement {param([string]$Prefix)$nodes=@($ast.EndBlock.Statements|Where-Object{$_.Extent.Text.StartsWith($Prefix)});if($nodes.Count -ne 1){throw ('Missing statement: '+$Prefix)};$nodes[0].Extent.Text}
try {
    foreach($channel in @('Local','WinRM','CIM')){
        foreach($mode in @('Mixed','Single','Empty','DefaultFailure','PortFailure','PrinterFailure')){
            $state=Reset-Fixture $mode;$result=$null;$failure=$null
            try{
                $result=switch($channel){
                    'Local'{Get-LocalPrinterInventory -Device $device}
                    'WinRM'{Get-PrinterInventoryViaPSSession -Device $device -Credential ([pscredential]::Empty)}
                    'CIM'{Get-PrinterInventoryViaCim -Device $device -Credential ([pscredential]::Empty)}
                }
            }catch{$failure=$_}
            $expectedFailure=$mode -in @('PortFailure','PrinterFailure')
            Assert-Test (($null -ne $failure) -eq $expectedFailure) ($channel+'/'+$mode+': optional port metadata must not fail inventory; actual read failures must still fail. '+$(if($failure){$failure.Exception.Message}))
            Assert-Test ($state.SessionStarts -eq $(if($channel -eq 'WinRM'){1}else{0}) -and $state.SessionRemoved -eq $state.SessionStarts) 'Actual WinRM script must always release its session.'
            Assert-Test ($state.CimStarts -eq $(if($channel -eq 'CIM'){1}else{0}) -and $state.CimRemoved -eq $state.CimStarts) 'Actual CIM read must always release its session.'
            if($expectedFailure){continue}
            Assert-Test (@($result.Items).Count -eq $state.Printers.Count) 'Missing host/port metadata must not remove printers, including a single non-IP printer.'
            $expectedMethod=switch($channel){'Local'{'Local Mode / Get-Printer'};'WinRM'{'WinRM / PowerShell Remoting'};'CIM'{'CIM / DCOM'}}
            Assert-Test ($result.Method -eq $expectedMethod) 'Connection-method reporting must be preserved.'
            foreach($row in @($result.Items)){
                $address=switch($row.PortName){'IP-fixture'{'192.0.2.10'};'IP-v6'{'2001:db8::10'};default{''}}
                Assert-Test ($row.PortIPAddress -ceq $address) ('IP must be preserved only when provided by the port: '+$row.PortName)
                Assert-Test ($row.DriverName -eq 'Fixture driver' -and $row.PrinterName -like 'Fixture *') 'Printer name/driver fields must be preserved.'
                Assert-Test ($row.Default -eq [string]($row.PortName -eq 'USB001' -and $mode -ne 'DefaultFailure')) 'Default-printer metadata remains independent of optional port properties.'
            }
        }
    }
    'PASS: actual local/WinRM/CIM readers with mixed CIM/deserialized ports, TCP IPv4/IPv6, USB/WSD/virtual/file/shared/null/missing ports, empty/single inventory, read failures and session cleanup.'

    $state=Reset-Fixture 'Delay'
    . ([scriptblock]::Create((Get-TestStatement '[xml]$xaml =')))
    $reader=New-Object Xml.XmlNodeReader $xaml;$window=[Windows.Markup.XamlReader]::Load($reader)
    foreach($node in $xaml.SelectNodes('//*[@Name]')){Set-Variable -Name $node.Name -Value $window.FindName($node.Name)}
    $ToolRoot=$fixtureRoot;$script:PrinterReadState=@{Operation=$null};$script:PrinterWindowClosed=$false;$script:PrinterHistoryEnabled=$false
    $global:CurrentDevice=$device;$global:IsBusy=$false;$global:IsRunningAsAdmin=$false;$global:RemoteWriteActionsAvailable=$false;$global:RemoteInventory=@();$global:LastInventoryMethod=''
    $uiThread=[Threading.Thread]::CurrentThread.ManagedThreadId;$probe=@{Prompts=0;Ticks=0;Logs=(New-Object 'System.Collections.Generic.List[string]')}
    function Get-CurrentDeviceCredential {$probe.Prompts++;throw 'Local inventory must not request credentials.'}
    function Write-Log {param($Message,$Level)if([Threading.Thread]::CurrentThread.ManagedThreadId -ne $uiThread){throw 'Log left UI dispatcher.'};$probe.Logs.Add($Message)}
    function Add-CatalogMatchToInventory {param($Items)if([Threading.Thread]::CurrentThread.ManagedThreadId -ne $uiThread){throw 'Catalog matching left UI dispatcher.'};$Items}
    function Set-RemoteAccessSummary {param($BaseText,$InventoryStatus)$RemoteAccessText.Text=$InventoryStatus}
    function Update-SelectedPrinterDetails {Update-ActionButtons}
    function Test-PrinterRowIsTcpIp {param($Row)return $false}
    foreach($name in @('Set-FooterStatus','ConvertTo-ObjectCollection','Set-DataGridItemsSource','Update-ActionButtons','Set-Busy','Invoke-PrinterInventoryRead','Test-PrinterInventoryTarget','Set-PrinterInventoryFailure','Complete-PrinterInventoryRead','Start-InventoryLoad')){. ([scriptblock]::Create((Get-TestFunction $name)))}
    $pulse=New-Object Windows.Threading.DispatcherTimer;$pulse.Interval=[TimeSpan]::FromMilliseconds(15)
    $tick=[EventHandler]{
        $probe.Ticks++
        if($state.Started -and $probe.Ticks -ge 5){$state.Release=$true}
    }.GetNewClosure()
    $pulse.Add_Tick($tick);$pulse.Start()
    try{
        Start-InventoryLoad;$operation=$script:PrinterReadState.Operation
        $watch=[Diagnostics.Stopwatch]::StartNew()
        while($script:PrinterReadState.Operation){
            if($watch.ElapsedMilliseconds -gt 8000){throw 'Timed out waiting for mixed local inventory.'}
            [Windows.Forms.Application]::DoEvents();Start-Sleep -Milliseconds 10
        }
        Assert-Test ($FooterStatusText.Text -eq 'Printer inventory loaded.' -and $global:RemoteInventory.Count -eq $state.Printers.Count) 'Actual GUI worker and callbacks must bind every mixed-port local printer.'
        Assert-Test ($InventoryGrid.Items.Count -eq $state.Printers.Count) 'Actual WPF DataGrid must display all printers including non-IP ports.'
        Assert-Test ($probe.Prompts -eq 0 -and $state.SessionStarts -eq 0 -and $state.CimStarts -eq 0 -and $state.DefaultCimReads -eq 0) 'Local Mode must avoid LAPS, WinRM and remote CIM.'
        Assert-Test ($probe.Ticks -ge 5 -and $operation.Lease.IsReleased -and $InventoryProgress.Visibility -eq 'Collapsed') 'Dispatcher must respond and progress/runspace ownership must end after inventory loads.'
        Assert-Test (-not $global:RemoteWriteActionsAvailable -and $global:DirectRemoteWriteStatus -eq 'Requires elevation') 'Read-only local inventory must not grant unelevated printer-write access.'
        Assert-Test (-not $CopyTrustedHostsButton.IsEnabled -and -not $CopyConnectWiseRepairButton.IsEnabled) 'Remote repair helpers must remain disabled for a local target.'
        Assert-Test ([Windows.Controls.ToolTipService]::GetShowOnDisabled($CopyTrustedHostsButton) -and [Windows.Controls.ToolTipService]::GetShowOnDisabled($CopyConnectWiseRepairButton)) 'Disabled helper buttons must still expose their explanation.'
        Assert-Test ([string]$CopyTrustedHostsButton.ToolTip -match 'Local Mode' -and [string]$CopyConnectWiseRepairButton.ToolTip -match 'Local Mode') 'Helper tooltips must explain why they do not apply to the current local inventory.'
        $global:CurrentDevice=[pscustomobject]@{Name='remote.example.invalid';IsLocal=$false};Set-Busy $false
        Assert-Test ($CopyTrustedHostsButton.IsEnabled -and $CopyConnectWiseRepairButton.IsEnabled) 'Validated remote targets must retain their copy-helper actions.'
        Set-Busy $true
        Assert-Test (-not $CopyTrustedHostsButton.IsEnabled -and -not $CopyConnectWiseRepairButton.IsEnabled) 'Busy guards for repair-copy buttons must remain intact.'
    }
    finally{$state.Release=$true;Stop-SupportToolsBackgroundRead -State $script:PrinterReadState;$pulse.Stop();$pulse.Remove_Tick($tick);$window.Close();$reader.Close()}
    'PASS: actual background inventory/WPF binding, responsive dispatcher, local credential/remote-channel skips, elevation guards, remote-only button states and disabled explanations.'
    "PASS: $script:assertions offline printer inventory-port assertions in PowerShell $($PSVersionTable.PSVersion)."
}
finally{
    Remove-Module $module -Force
    $resolved=[IO.Path]::GetFullPath($fixtureRoot);$allowed=[IO.Path]::GetFullPath((Join-Path $root 'tmp\printer-inventory-port-tests'))+[IO.Path]::DirectorySeparatorChar
    if(-not $resolved.StartsWith($allowed,[StringComparison]::OrdinalIgnoreCase)){throw 'Unsafe fixture cleanup path.'}
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
