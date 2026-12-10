#requires -Version 5.1
[CmdletBinding()]param()
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
Add-Type -AssemblyName PresentationFramework
Import-Module (Join-Path $root 'Core\SupportTools.Distribution.psm1') -Force
Import-Module (Join-Path $root 'Core\SupportTools.Version.psm1') -Force
Import-Module (Join-Path $root 'Core\SupportTools.Background.psm1') -Force
Import-Module (Join-Path $root 'Core\SupportTools.Logging.psm1') -Force
$state = @{ Operation = $null }; $script:AvailableRelease = $null; $script:UpdateSubmitted = $false
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Title="Support Tools Updates" Width="830" Height="410" MinWidth="700" MinHeight="360" WindowStartupLocation="CenterScreen" Background="#F4F7FB">
<Grid Margin="22"><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
<StackPanel><TextBlock Text="Support Tools Updates" FontSize="24" FontWeight="SemiBold"/><TextBlock Text="Close all tools before updating. Printer drivers are downloaded only when selected." Margin="0,8,0,15" TextWrapping="Wrap"/></StackPanel>
<TextBlock Grid.Row="1" Text="Update source (shared folder or https:// release address)" FontWeight="SemiBold"/>
<TextBox Grid.Row="2" Name="SourceBox" Margin="0,6,0,12" Padding="6"/>
<StackPanel Grid.Row="3" Orientation="Horizontal"><Button Name="SaveButton" Content="SAVE SOURCE" Padding="12,6" Margin="0,0,8,0"/><Button Name="CheckButton" Content="CHECK FOR UPDATES" Padding="12,6" Margin="0,0,8,0"/><Button Name="InstallButton" Content="INSTALL UPDATE" Padding="12,6" Margin="0,0,8,0" IsEnabled="False"/><Button Name="OpenButton" Content="OPEN DASHBOARD" Padding="12,6"/></StackPanel>
<StackPanel Grid.Row="4" Margin="0,14,0,0"><ProgressBar Name="Progress" Height="6" IsIndeterminate="True" Visibility="Collapsed"/><TextBlock Name="Status" Text="Ready. This installation keeps its downloaded drivers and personal settings." TextWrapping="Wrap" Margin="0,12,0,0"/></StackPanel>
</Grid></Window>
'@
$window = [Windows.Markup.XamlReader]::Parse($xaml.OuterXml)
$null = Add-SupportToolsVersionBar $window $root 'Updater' -NoLease
$sourceBox=$window.FindName('SourceBox');$save=$window.FindName('SaveButton');$check=$window.FindName('CheckButton');$install=$window.FindName('InstallButton');$openDashboard=$window.FindName('OpenButton');$status=$window.FindName('Status');$progress=$window.FindName('Progress')
$sourceBox.Text=Get-SupportToolsSource $root
function Invoke-UpdateWorker {
    param($Request,$Progress)
    Import-Module $Request.Module -Force -ErrorAction Stop
    if($Request.Kind -eq 'Check') {
        # An https source (GitHub Releases) is mirrored into a local cache first; the same checks then run on it.
        $local=$Request.Source
        if($local -match '^https://' -and $Request.Installed){
            # Light check first: only latest.json is read. The package is downloaded only when something newer exists.
            $light=Get-SupportToolsAvailableVersion -Source $local
            if([version]$light.Version -le [version]$Request.Installed){ return [pscustomobject]@{Version=$light.Version;Build=$light.Build;Source=$local} }
        }
        if($local -match '^https://'){$local=Sync-SupportToolsRemoteFeed -Url $local}
        $release=Get-SupportToolsLatestRelease $local
        return [pscustomobject]@{Version=$release.Descriptor.Version;Build=$release.Descriptor.Build;Source=$local}
    }
    $result = Invoke-SupportToolsApplicationUpdate $Request.Root $Request.Source $Request.Build
    # After the transfer, make sure LocalMachine allows the installed scripts to run.
    $policy = Set-SupportToolsRemoteSignedPolicy
    return ([string]$result + ' ' + $policy)
}
function Open-Dashboard {
    # Starts the dashboard through its launcher (new files, new functions) and closes this window.
    try {
        Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\wscript.exe') -ArgumentList ('"' + (Join-Path $root 'Launch-Dashboard.vbs') + '"')
        $script:UpdateSubmitted = $false
        $window.Close()
    } catch { $status.Text = 'Could not open the dashboard: ' + $_.Exception.Message }
}
function Start-DashboardCountdown {
    $script:CountdownLeft = 4
    $openDashboard.Content = 'OPEN DASHBOARD NOW'
    $script:CountdownTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:CountdownTimer.Interval = [TimeSpan]::FromSeconds(1)
    $script:CountdownTimer.Add_Tick({
        $script:CountdownLeft--
        if ($script:CountdownLeft -le 0) { $script:CountdownTimer.Stop(); Open-Dashboard; return }
        $status.Text = $script:UpdatedText + ' Reopening the dashboard in ' + $script:CountdownLeft + ' s...'
    })
    $script:CountdownTimer.Start()
}
function Start-UpdateOperation($Kind) {
    if($state.Operation){return}
    $request=@{Kind=$Kind;Module=(Join-Path $root 'Core\SupportTools.Distribution.psm1');Root=$root;Source=$sourceBox.Text;Build='';Installed=$(try{[string](Get-SupportToolsVersionInfo $root 'Updater').Suite}catch{$null})}
    if($Kind -eq 'Install'){$request.Build=$script:AvailableRelease.Build;$request.Source=$script:AvailableRelease.Source;$script:UpdateSubmitted=$true}
    $save.IsEnabled=$false;$check.IsEnabled=$false;$install.IsEnabled=$false;$sourceBox.IsEnabled=$false;$progress.Visibility='Visible';$status.Text=if($Kind -eq 'Check'){'Checking for updates...'}else{'Verifying, backing up and updating application files...'}
    try {
        $null=Start-SupportToolsBackgroundRead -Dispatcher $window.Dispatcher -State $state -Worker ${function:Invoke-UpdateWorker} -Arguments @($request) -OnSuccess {
            param($Result,$Context)
            # The background runner delivers the result inside an array: unwrap it, otherwise an install result is mistaken for a release.
            $Result=@($Result | Where-Object { $null -ne $_ } | Select-Object -Last 1)[0]
            if($Result -is [string]){$script:UpdatedText=[string]$Result;$status.Text=$Result + ' Reopening the dashboard in 4 s...';$script:AvailableRelease=$null;$script:Relaunch=$true}
            else {
                $script:AvailableRelease=$Result
                $current=Get-SupportToolsVersionInfo $root 'Updater'
                $status.Text='Available: '+$Result.Version+' | Build: '+$Result.Build+' | Installed: '+$current.Suite
                if(-not $current.Modified -and [version]$Result.Version -gt [version]$current.Suite){$install.IsEnabled=$true}
                elseif($current.Modified){$status.Text+=' | Local changes or incomplete release: review the installation first.'}
                else{$status.Text+=' | This installation is current.'}
            }
        } -OnError {
            param($Failure,$Context)
            $message=$Failure.Exception.Message
            # The background runner wraps the real reason in 'Exception calling "Complete"...': show the real reason.
            if($message -match '^Exception calling' -and $Failure.Exception.InnerException){ $inner=$Failure.Exception.InnerException; while($inner.InnerException){$inner=$inner.InnerException}; $message=$inner.Message }
            if($message -match 'Another PowerShell process is using this installation'){$message+=' If it is the monitor Agent or a hidden tool, run Instalar.cmd from the downloaded SupportTools zip: it closes them, updates and keeps your settings.'}
            if($message -match 'unmanaged data'){$message+=' This installation is too old to update itself to this release. Download the latest SupportTools zip from the GitHub release page and run Instalar.cmd once; it keeps your settings, and updates work normally afterwards.'}
            try{ Write-SupportToolsLog -Level Error -Message ('Updater failed: '+$Failure.Exception.Message) }catch{}
            $status.Text=$message;$script:AvailableRelease=$null
        } -OnFinished {
            param($Context)
            $script:UpdateSubmitted=$false;$save.IsEnabled=$true;$check.IsEnabled=$true;$sourceBox.IsEnabled=$true;$progress.Visibility='Collapsed'
            if($script:Relaunch){ $script:Relaunch=$false; Start-DashboardCountdown }
        }
    } catch {$script:UpdateSubmitted=$false;$save.IsEnabled=$true;$check.IsEnabled=$true;$sourceBox.IsEnabled=$true;$progress.Visibility='Collapsed';$status.Text=$_.Exception.Message}
}
$save.Add_Click({
    try {
        if(-not ([IO.Path]::IsPathRooted($sourceBox.Text) -or $sourceBox.Text -match '^https://[^\s]+$')){throw 'Enter an absolute shared-folder path or an https:// address (for example a GitHub Releases download address).'}
        [IO.File]::WriteAllText((Join-Path $root 'update-source.settings.json'),(@{Source=$sourceBox.Text}|ConvertTo-Json),[Text.Encoding]::UTF8)
        $status.Text='Update source saved.';$script:AvailableRelease=$null;$install.IsEnabled=$false
    }catch{$status.Text=$_.Exception.Message}
})
$check.Add_Click({Start-UpdateOperation 'Check'})
$openDashboard.Add_Click({ if($script:CountdownTimer){$script:CountdownTimer.Stop()}; if($script:UpdateSubmitted){return}; Open-Dashboard })
$sourceBox.Add_TextChanged({$script:AvailableRelease=$null;$install.IsEnabled=$false})
$install.Add_Click({
    if(-not $script:AvailableRelease){return}
    if([Windows.MessageBox]::Show($window,('Install Support Tools '+$script:AvailableRelease.Version+'? Close all other tools first.'),'Confirm Update','YesNo','Question') -eq 'Yes'){Start-UpdateOperation 'Install'}
})
$window.Add_Closing({param($sender,$eventArgs)if($script:UpdateSubmitted){$eventArgs.Cancel=$true;[Windows.MessageBox]::Show($window,'Wait for the update or rollback to finish.','Update In Progress')|Out-Null}else{Stop-SupportToolsBackgroundRead -State $state}})
$window.Add_ContentRendered({ $null=$window.Dispatcher.BeginInvoke([Action]{ if($check.IsEnabled){ Start-UpdateOperation 'Check' } },[Windows.Threading.DispatcherPriority]::ApplicationIdle) })
$null=$window.ShowDialog()
