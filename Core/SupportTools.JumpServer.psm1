#requires -Version 5.1
Set-StrictMode -Version 2.0

# Jump server environments for Active Directory tools.
# The list is stored per user, outside the installation folder, and never contains passwords.
# Credentials live only in memory for the lifetime of the tool window.

$script:AllowedAdCommands = @('Get-ADComputer', 'Get-ADUser', 'Get-ADObject', 'Get-ADDomain', 'Get-ADOrganizationalUnit', 'Set-ADObject', 'Unlock-ADAccount')

function Get-SupportToolsJumpServerStorePath {
    param([string]$Path)
    if ($Path) { return $Path }
    Join-Path $env:LOCALAPPDATA 'EssilorLuxotticaSupportTools\JumpServers.json'
}

function Test-SupportToolsHostName {
    param([string]$Name)
    return ($Name -match '^(?=.{1,253}$)[A-Za-z0-9]([A-Za-z0-9-]{0,62})(\.[A-Za-z0-9]([A-Za-z0-9-]{0,62}))*$')
}

function New-SupportToolsJumpServerProfile {
    # Secret: optional remembered password, already protected with DPAPI for the current Windows user.
    param([string]$Name, [string]$JumpServer, [string]$DomainController, [string]$UserName, [string]$Secret)
    $Name = ([string]$Name).Trim(); $JumpServer = ([string]$JumpServer).Trim(); $DomainController = ([string]$DomainController).Trim(); $UserName = ([string]$UserName).Trim(); $Secret = ([string]$Secret).Trim()
    if (-not $Name -or $Name.Length -gt 64) { throw 'Enter an environment name (up to 64 characters).' }
    if ($JumpServer -and -not (Test-SupportToolsHostName $JumpServer)) { throw "Invalid jump server name: $JumpServer" }
    if (-not (Test-SupportToolsHostName $DomainController)) { throw 'Enter a valid domain controller name, for example BRES9001.ELCORP.GROUP.' }
    if ($UserName.Length -gt 256 -or $UserName -match '[\r\n;]') { throw 'Invalid user name.' }
    if ($Secret -and $Secret -notmatch '^[0-9a-fA-F]+$') { $Secret = '' }
    [pscustomobject]@{ Name = $Name; JumpServer = $JumpServer; DomainController = $DomainController; UserName = $UserName; Secret = $Secret }
}

function ConvertTo-SupportToolsRememberedSecret {
    param([Parameter(Mandatory)][Security.SecureString]$Password)
    # DPAPI (current user): only this Windows account on this computer can read it back.
    ConvertFrom-SecureString -SecureString $Password
}

function ConvertFrom-SupportToolsRememberedSecret {
    param([string]$Secret)
    if (-not $Secret) { return $null }
    try { return (ConvertTo-SecureString -String $Secret -ErrorAction Stop) } catch { return $null }
}

function Get-SupportToolsJumpServerList {
    param([string]$Path)
    $file = Get-SupportToolsJumpServerStorePath $Path
    $result = [pscustomobject]@{ LastUsed = ''; Profiles = @() }
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return $result }
    $data = Get-Content -LiteralPath $file -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    $profiles = New-Object System.Collections.Generic.List[object]
    if ($data.PSObject.Properties['Profiles']) {
        foreach ($entry in @($data.Profiles)) {
            # Skip damaged entries instead of blocking the tool.
            try {
                $userName = if ($entry.PSObject.Properties['UserName']) { $entry.UserName } else { '' }
                $secret = if ($entry.PSObject.Properties['Secret']) { $entry.Secret } else { '' }
                $profiles.Add((New-SupportToolsJumpServerProfile $entry.Name $entry.JumpServer $entry.DomainController $userName $secret))
            } catch { }
        }
    }
    $result.Profiles = [object[]]$profiles.ToArray()
    if ($data.PSObject.Properties['LastUsed']) { $result.LastUsed = [string]$data.LastUsed }
    return $result
}

function Save-SupportToolsJumpServerList {
    param([object[]]$Profiles, [string]$LastUsed = '', [string]$Path)
    $file = Get-SupportToolsJumpServerStorePath $Path
    $seen = @{}; $clean = @()
    foreach ($profile in @($Profiles)) {
        if (-not $profile) { continue }
        $secret = if ($profile.PSObject.Properties['Secret']) { $profile.Secret } else { '' }
        $valid = New-SupportToolsJumpServerProfile $profile.Name $profile.JumpServer $profile.DomainController $profile.UserName $secret
        if ($seen.ContainsKey($valid.Name.ToLowerInvariant())) { throw "Duplicate environment name: $($valid.Name)" }
        $seen[$valid.Name.ToLowerInvariant()] = $true; $clean += $valid
    }
    $null = New-Item -ItemType Directory -Path (Split-Path $file) -Force
    $json = [pscustomobject]@{ Schema = 1; LastUsed = $LastUsed; Profiles = @($clean) } | ConvertTo-Json -Depth 4
    $temp = $file + '.tmp'
    [IO.File]::WriteAllText($temp, $json, [Text.Encoding]::UTF8)
    Move-Item -LiteralPath $temp -Destination $file -Force
}

function Set-SupportToolsJumpServerProfile {
    # Adds or replaces (by name, case-insensitive) a profile in a list and returns the new list.
    param([object[]]$Profiles, [Parameter(Mandatory)]$Profile)
    $list = @(@($Profiles) | Where-Object { $_ -and $_.Name -ine $Profile.Name })
    @($list + $Profile | Sort-Object Name)
}

function Invoke-SupportToolsAdCommand {
    param(
        [Parameter(Mandatory)]$Context,
        [Parameter(Mandatory)][string]$Command,
        [hashtable]$Parameters = @{},
        [pscredential]$Credential
    )
    if ($Command -notin $script:AllowedAdCommands) { throw "Unsupported Active Directory command: $Command" }
    $query = @{} + $Parameters
    $query.Server = $Context.Server
    # Always pass the credential explicitly: from a jump server this avoids the Kerberos second hop.
    $effective = if ($Credential) { $Credential } else { $Context.Credential }
    if ($effective) { $query.Credential = $effective } else { $query.Remove('Credential') }
    $query.ErrorAction = 'Stop'
    if ($Context.Session) {
        return Invoke-Command -Session $Context.Session -ErrorAction Stop -ArgumentList $Command, $query -ScriptBlock {
            param($RemoteCommand, $RemoteQuery)
            $ErrorActionPreference = 'Stop'
            if (-not (Get-Module -Name ActiveDirectory)) { $env:ADPS_LoadDefaultDrive = 0; Import-Module ActiveDirectory -ErrorAction Stop }
            & $RemoteCommand @RemoteQuery
        }
    }
    if (-not (Get-Module -Name ActiveDirectory)) { $env:ADPS_LoadDefaultDrive = 0; Import-Module ActiveDirectory -ErrorAction Stop }
    & $Command @query
}

function Invoke-SupportToolsAdCommandBatch {
    # Runs several read-only requests with ONE round trip to the jump server (a remote call costs a network round trip each).
    # Returns one array per request, in order. Any failing request throws, like a single Invoke-SupportToolsAdCommand would.
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)][object[]]$Requests)
    $prepared = @()
    foreach ($request in $Requests) {
        $command = [string]$request.Command
        if ($command -notin $script:AllowedAdCommands) { throw "Unsupported Active Directory command: $command" }
        if ($command -notlike 'Get-*') { throw "The batch is read-only; refused: $command" }
        $query = @{} + $(if ($request.Parameters) { [hashtable]$request.Parameters } else { @{} })
        $query.Server = $Context.Server
        $effective = if ($request.PSObject.Properties['Credential'] -and $request.Credential) { $request.Credential } else { $Context.Credential }
        if ($effective) { $query.Credential = $effective } else { $query.Remove('Credential') }
        $query.ErrorAction = 'Stop'
        $tolerate = [bool]($request.PSObject.Properties['TolerateNotFound'] -and $request.TolerateNotFound)
        $prepared += [pscustomobject]@{ Command = $command; Query = $query; Tolerate = $tolerate }
    }
    if ($Context.Session) {
        $remote = @(Invoke-Command -Session $Context.Session -ErrorAction Stop -ArgumentList (,$prepared) -ScriptBlock {
            param($Items)
            $ErrorActionPreference = 'Stop'
            if (-not (Get-Module -Name ActiveDirectory)) { $env:ADPS_LoadDefaultDrive = 0; Import-Module ActiveDirectory -ErrorAction Stop }
            foreach ($item in $Items) {
                $query = $item.Query
                try { , @(& $item.Command @query) }
                catch {
                    # An identity that does not exist is an empty answer when the caller tolerates it; anything else fails the batch.
                    if ($item.Tolerate -and $_.FullyQualifiedErrorId -match 'ADIdentityNotFoundException') { , @() } else { throw }
                }
            }
        })
        return , $remote
    }
    if (-not (Get-Module -Name ActiveDirectory)) { $env:ADPS_LoadDefaultDrive = 0; Import-Module ActiveDirectory -ErrorAction Stop }
    $local = @()
    foreach ($item in $prepared) {
        $query = $item.Query
        try { $local += , @(& $item.Command @query) }
        catch { if ($item.Tolerate -and $_.FullyQualifiedErrorId -match 'ADIdentityNotFoundException') { $local += , @() } else { throw } }
    }
    return , $local
}

# --- Reusable directory context -------------------------------------------------------------------------------------------
# Opening a context costs a jump-server session (and the remote ActiveDirectory module load) plus a Get-ADDomain read. Searches and
# unlocks run in short-lived background runspaces, so a validated context is kept for the process (AppDomain data) and reused while
# its session is healthy. One user at a time: a context in use is never shared (the second caller opens a private one, as before).
# Idle contexts are closed after $script:AdContextIdleMinutes. The credential stays in this process's memory only, as before.
$script:AdContextIdleMinutes = 15

function Get-SupportToolsAdContextStore {
    $store = [AppDomain]::CurrentDomain.GetData('SupportToolsAdContextStore')
    if (-not $store) {
        $created = [hashtable]::Synchronized(@{})
        # Two runspaces racing to create it: the first SetData wins, the other re-reads.
        [AppDomain]::CurrentDomain.SetData('SupportToolsAdContextStore', $created)
        $store = [AppDomain]::CurrentDomain.GetData('SupportToolsAdContextStore')
    }
    return $store
}

function Get-SupportToolsAdContextKey {
    param($Profile, [pscredential]$Credential)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $fingerprint = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes(($Credential.UserName + "`n" + $Credential.GetNetworkCredential().Password)))).Replace('-', '') }
    finally { $sha.Dispose() }
    return ('{0}|{1}|{2}' -f ([string]$Profile.Name).ToLowerInvariant(), ([string]$Profile.JumpServer).ToLowerInvariant(), $fingerprint)
}

function Test-SupportToolsAdContextHealthy {
    param($Context)
    if (-not $Context) { return $false }
    if ($Context.PSObject.Properties['Broken'] -and $Context.Broken) { return $false }
    if (-not $Context.Session) { return $true }
    try { return ($Context.Session.State -eq 'Opened' -and $Context.Session.Availability -eq 'Available') } catch { return $false }
}

function Remove-SupportToolsAdContextEntry {
    param($Store, [string]$Key)
    $entry = $Store[$Key]
    $Store.Remove($Key)
    if ($entry -and $entry.Context) { Disconnect-SupportToolsAdEnvironment $entry.Context }
}

function Enter-SupportToolsAdContext {
    # Returns a connected context: the cached one when it is idle and healthy, otherwise a new one (cached when the slot is free).
    param([Parameter(Mandatory)]$Profile, [Parameter(Mandatory)][pscredential]$Credential)
    $store = Get-SupportToolsAdContextStore
    $key = Get-SupportToolsAdContextKey -Profile $Profile -Credential $Credential
    $now = [datetime]::UtcNow
    $reuse = $null; $slotFree = $false
    [Threading.Monitor]::Enter($store.SyncRoot)
    try {
        foreach ($staleKey in @($store.Keys | Where-Object { $store[$_].LastUsedUtc.AddMinutes($script:AdContextIdleMinutes) -lt $now -and -not $store[$_].Busy })) { Remove-SupportToolsAdContextEntry -Store $store -Key $staleKey }
        $entry = $store[$key]
        if ($entry) {
            if ($entry.Busy) { $slotFree = $false }
            elseif (Test-SupportToolsAdContextHealthy $entry.Context) { $entry.Busy = $true; $entry.LastUsedUtc = $now; $reuse = $entry.Context }
            else { Remove-SupportToolsAdContextEntry -Store $store -Key $key; $slotFree = $true }
        }
        else { $slotFree = $true }
        if ($slotFree) { $store[$key] = @{ Context = $null; Busy = $true; LastUsedUtc = $now } }   # reserve the slot while connecting
    }
    finally { [Threading.Monitor]::Exit($store.SyncRoot) }
    if ($reuse) { return $reuse }
    try { $context = Connect-SupportToolsAdEnvironment -Profile $Profile -Credential $Credential }
    catch {
        if ($slotFree) { [Threading.Monitor]::Enter($store.SyncRoot); try { $store.Remove($key) } finally { [Threading.Monitor]::Exit($store.SyncRoot) } }
        throw
    }
    $cached = $false
    if ($slotFree) {
        [Threading.Monitor]::Enter($store.SyncRoot)
        try { if ($store.ContainsKey($key)) { $store[$key].Context = $context; $cached = $true } }   # the slot is gone when the cache was cleared meanwhile
        finally { [Threading.Monitor]::Exit($store.SyncRoot) }
    }
    $context | Add-Member -NotePropertyName CacheKey -NotePropertyValue $(if ($cached) { $key } else { $null }) -Force
    return $context
}

function Exit-SupportToolsAdContext {
    # Gives a context back: a cached one stays open for the next caller, a private one is closed.
    param($Context)
    if (-not $Context) { return }
    $key = if ($Context.PSObject.Properties['CacheKey']) { $Context.CacheKey } else { $null }
    if (-not $key) { Disconnect-SupportToolsAdEnvironment $Context; return }
    $store = Get-SupportToolsAdContextStore
    [Threading.Monitor]::Enter($store.SyncRoot)
    try {
        $entry = $store[$key]
        if ($entry -and [object]::ReferenceEquals($entry.Context, $Context)) {
            if (Test-SupportToolsAdContextHealthy $Context) { $entry.Busy = $false; $entry.LastUsedUtc = [datetime]::UtcNow }
            else { Remove-SupportToolsAdContextEntry -Store $store -Key $key }
        }
        else { Disconnect-SupportToolsAdEnvironment $Context }
    }
    finally { [Threading.Monitor]::Exit($store.SyncRoot) }
}

function Register-SupportToolsAdContext {
    # Keeps a context that was just opened and validated (the environment sign-in) as the idle cached one.
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)][pscredential]$Credential)
    $store = Get-SupportToolsAdContextStore
    $key = Get-SupportToolsAdContextKey -Profile $Context.Profile -Credential $Credential
    [Threading.Monitor]::Enter($store.SyncRoot)
    try {
        $existing = $store[$key]
        if ($existing -and $existing.Context -and -not [object]::ReferenceEquals($existing.Context, $Context)) {
            if ($existing.Busy) { return $false }
            Remove-SupportToolsAdContextEntry -Store $store -Key $key
        }
        $Context | Add-Member -NotePropertyName CacheKey -NotePropertyValue $key -Force
        $store[$key] = @{ Context = $Context; Busy = $false; LastUsedUtc = [datetime]::UtcNow }
        return $true
    }
    finally { [Threading.Monitor]::Exit($store.SyncRoot) }
}

function Clear-SupportToolsAdContextCache {
    # Sign-out or exit: closes every idle cached context. A context still in use is closed when its caller gives it back.
    $store = Get-SupportToolsAdContextStore
    [Threading.Monitor]::Enter($store.SyncRoot)
    try {
        foreach ($key in @($store.Keys)) {
            if ($store[$key].Busy) { if ($store[$key].Context) { $store[$key].Context.CacheKey = $null }; $store.Remove($key) }
            else { Remove-SupportToolsAdContextEntry -Store $store -Key $key }
        }
    }
    finally { [Threading.Monitor]::Exit($store.SyncRoot) }
}

function Disconnect-SupportToolsAdEnvironment {
    param($Context)
    if ($Context -and $Context.Session) {
        try { Remove-PSSession -Session $Context.Session -ErrorAction Stop } catch { }
        $Context.Session = $null
    }
}

function Connect-SupportToolsAdEnvironment {
    param([Parameter(Mandatory)]$Profile, [Parameter(Mandatory)][pscredential]$Credential)
    $context = [pscustomobject]@{ Profile = $Profile; Credential = $Credential; Session = $null; Server = $Profile.DomainController; Domain = '' }
    if ($Profile.JumpServer) {
        try {
            $context.Session = New-PSSession -ComputerName $Profile.JumpServer -Credential $Credential -ErrorAction Stop
        } catch {
            $detail = $_.Exception.Message
            if ($detail -match 'TrustedHosts') {
                $detail = "This computer is not in the domain, so Windows requires $($Profile.JumpServer) in the WinRM TrustedHosts list (an administrator decision). Original error: $detail"
            }
            throw "Could not open a PowerShell session on jump server $($Profile.JumpServer). $detail"
        }
    }
    try {
        $domain = Invoke-SupportToolsAdCommand -Context $context -Command 'Get-ADDomain' -Parameters @{}
        $context.Domain = [string]$domain.DNSRoot
        # A short name (BRES9002) costs ~5 s of DNS suffix search in every tool on a computer
        # outside the domain; the full name resolves at once. The caller saves the profile,
        # so the next starts and the tools use the full name.
        $short = [string]$Profile.DomainController
        $ip = $null
        if ($context.Domain -and $short -and $short -notmatch '\.' -and -not [Net.IPAddress]::TryParse($short, [ref]$ip)) {
            $fqdn = '{0}.{1}' -f $short, $context.Domain
            $context.Server = $fqdn
            try { $Profile.DomainController = $fqdn } catch { }
        }
    } catch {
        $where = if ($Profile.JumpServer) { "from $($Profile.JumpServer)" } else { 'from this computer' }
        Disconnect-SupportToolsAdEnvironment $context
        throw "Connected, but domain controller $($Profile.DomainController) could not be read $where. $($_.Exception.Message)"
    }
    return $context
}

function Find-SupportToolsDomainControllers {
    # Lists the writable domain controllers of the domain behind $Seed (a domain or a DC name),
    # nearest site first. Read-only. Runs from this computer (direct route).
    param([Parameter(Mandatory)][string]$Seed, [System.Management.Automation.PSCredential]$Credential)
    $previous = $env:ADPS_LoadDefaultDrive
    try { $env:ADPS_LoadDefaultDrive = '0'; Import-Module ActiveDirectory -ErrorAction Stop }
    catch { throw "The ActiveDirectory PowerShell module is required to list domain controllers: $($_.Exception.Message)" }
    finally { $env:ADPS_LoadDefaultDrive = $previous }
    $query = @{ Filter = '*'; Server = $Seed.Trim(); ErrorAction = 'Stop' }
    if ($Credential) { $query.Credential = $Credential }
    $localSite = ''
    try { $localSite = [System.DirectoryServices.ActiveDirectory.ActiveDirectorySite]::GetComputerSite().Name } catch { }
    $found = New-Object System.Collections.Generic.List[object]
    foreach ($dc in @(Get-ADDomainController @query)) {
        if ($dc.IsReadOnly) { continue }
        $found.Add([pscustomobject]@{
            HostName = [string]$dc.HostName
            Name = [string]$dc.Name
            Site = [string]$dc.Site
            GlobalCatalog = $(if ($dc.IsGlobalCatalog) { 'GC' } else { '' })
            OperatingSystem = [string]$dc.OperatingSystem
            NearThisComputer = [bool]($localSite -and $dc.Site -ieq $localSite)
        })
    }
    $sorted = foreach ($item in ($found | Sort-Object @{ Expression = 'NearThisComputer'; Descending = $true }, Site, Name)) { $item }
    return @($sorted)
}

function Show-SupportToolsDomainControllerPicker {
    # Lets the technician pick one domain controller from the list. Returns it, or $null.
    param([Parameter(Mandatory)][object[]]$Items, $Owner)
    Add-Type -AssemblyName PresentationFramework
    [xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Choose domain controller" Width="640" Height="420" MinWidth="520" MinHeight="300" WindowStartupLocation="CenterScreen" Background="#F3F5F7">
  <Grid Margin="14">
    <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
    <StackPanel Margin="0,0,0,8">
      <TextBlock Text="Domain controllers found" FontSize="18" FontWeight="SemiBold" Foreground="#152238"/>
      <TextBlock Name="HintText" Foreground="#5A6673" Margin="0,3,0,0" TextWrapping="Wrap"/>
    </StackPanel>
    <ListView Name="DcList" Grid.Row="1">
      <ListView.View>
        <GridView>
          <GridViewColumn Header="Name" DisplayMemberBinding="{Binding Name}" Width="150"/>
          <GridViewColumn Header="Site" DisplayMemberBinding="{Binding Site}" Width="150"/>
          <GridViewColumn Header="GC" DisplayMemberBinding="{Binding GlobalCatalog}" Width="40"/>
          <GridViewColumn Header="Operating system" DisplayMemberBinding="{Binding OperatingSystem}" Width="220"/>
        </GridView>
      </ListView.View>
    </ListView>
    <StackPanel Grid.Row="2" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,10,0,0">
      <Button Name="OkButton" Content="USE SELECTED" Width="120" Height="30" IsDefault="True"/>
      <Button Name="CancelButton" Content="CANCEL" Width="96" Height="30" Margin="8,0,0,0" IsCancel="True"/>
    </StackPanel>
  </Grid>
</Window>
'@
    $dialog = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
    $list = $dialog.FindName('DcList'); $ok = $dialog.FindName('OkButton'); $hint = $dialog.FindName('HintText')
    if ($Owner -and $Owner.IsVisible) { $dialog.Owner = $Owner; $dialog.WindowStartupLocation = 'CenterOwner' }
    foreach ($item in $Items) { [void]$list.Items.Add($item) }
    $near = @($Items | Where-Object { $_.NearThisComputer })
    $hint.Text = if ($near.Count) { "$($Items.Count) found. The first $($near.Count) are in this computer's site." } else { "$($Items.Count) found. Pick the one closest to you (same region = faster)." }
    $list.SelectedIndex = 0
    $state = @{ Result = $null }
    $ok.Add_Click({ if ($list.SelectedItem) { $state.Result = $list.SelectedItem; $dialog.DialogResult = $true } }.GetNewClosure())
    $list.Add_MouseDoubleClick({ if ($list.SelectedItem) { $state.Result = $list.SelectedItem; $dialog.DialogResult = $true } }.GetNewClosure())
    $null = $dialog.ShowDialog()
    return $state.Result
}

function Show-SupportToolsJumpServerDialog {
    # Shows the environment selector. Returns a connected context, or $null when cancelled.
    param([string]$ToolName = 'AD Tools', [string]$Path)
    Add-Type -AssemblyName PresentationFramework
    [xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Select environment" Width="760" Height="560" MinWidth="680" MinHeight="540" WindowStartupLocation="CenterScreen" ResizeMode="CanResize" Background="#F3F5F7">
  <Grid Margin="16">
    <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
    <StackPanel Margin="0,0,0,10">
      <TextBlock Name="HeaderText" FontSize="22" FontWeight="SemiBold" Foreground="#152238"/>
      <TextBlock Text="Choose the jump server environment and sign in. A remembered password is encrypted for your Windows user." Foreground="#5A6673" Margin="0,4,0,0"/>
    </StackPanel>
    <Grid Grid.Row="1">
      <Grid.ColumnDefinitions><ColumnDefinition Width="230"/><ColumnDefinition Width="14"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
      <Border Background="White" BorderBrush="#D9E0E7" BorderThickness="1" CornerRadius="6" Padding="10">
        <Grid>
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
          <TextBlock Text="Jump servers" FontWeight="SemiBold" Foreground="#243447" Margin="0,0,0,6"/>
          <ListBox Grid.Row="1" Name="ProfileList" DisplayMemberPath="Name"/>
          <Grid Grid.Row="2" Margin="0,8,0,0">
            <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="8"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
            <Button Name="NewButton" Content="NEW" Height="28"/>
            <Button Grid.Column="2" Name="RemoveButton" Content="REMOVE" Height="28"/>
          </Grid>
        </Grid>
      </Border>
      <Border Grid.Column="2" Background="White" BorderBrush="#D9E0E7" BorderThickness="1" CornerRadius="6" Padding="12">
        <StackPanel>
          <TextBlock Text="Environment name" Foreground="#5A6673"/>
          <TextBox Name="NameBox" Height="26" Margin="0,2,0,8"/>
          <TextBlock Text="Jump server (blank = connect directly from this computer)" Foreground="#5A6673"/>
          <TextBox Name="JumpBox" Height="26" Margin="0,2,0,8"/>
          <TextBlock Text="Domain controller" Foreground="#5A6673"/>
          <Grid Margin="0,2,0,8"><Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions><TextBox Name="DcBox" Height="26"/><Button Grid.Column="1" Name="FindDcButton" Content="FIND DOMAIN CONTROLLERS" Height="26" Margin="8,0,0,0" Padding="10,0" ToolTip="Looks up the domain controllers of this domain and lets you pick one"/></Grid>
          <TextBlock Text="User name (DOMAIN\user)" Foreground="#5A6673"/>
          <TextBox Name="UserBox" Height="26" Margin="0,2,0,8"/>
          <TextBlock Text="Password" Foreground="#5A6673"/>
          <PasswordBox Name="PasswordBox" Height="26" Margin="0,2,0,6"/>
          <CheckBox Name="RememberBox" IsChecked="True" Margin="0,0,0,10" Foreground="#243447"
                    Content="Remember password on this computer (encrypted for your Windows user)"/>
          <Button Name="SaveButton" Content="SAVE TO LIST" Height="28" HorizontalAlignment="Left" Padding="14,0"/>
        </StackPanel>
      </Border>
    </Grid>
    <Grid Grid.Row="2" Margin="0,12,0,0">
      <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
      <TextBlock Name="StatusText" TextWrapping="Wrap" VerticalAlignment="Center" Foreground="#5A6673" Margin="0,0,12,0"/>
      <StackPanel Grid.Column="1" Orientation="Horizontal">
        <Button Name="ConnectButton" Content="CONNECT" Width="110" Height="32" Margin="0,0,8,0" IsDefault="True" Background="#1F6FB2" Foreground="White"/>
        <Button Name="CancelButton" Content="CANCEL" Width="96" Height="32" IsCancel="True"/>
      </StackPanel>
    </Grid>
  </Grid>
</Window>
'@
    $dialog = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
    $ui = @{}
    foreach ($name in 'HeaderText', 'ProfileList', 'NewButton', 'RemoveButton', 'NameBox', 'JumpBox', 'DcBox', 'FindDcButton', 'UserBox', 'PasswordBox', 'RememberBox', 'SaveButton', 'StatusText', 'ConnectButton', 'CancelButton') { $ui[$name] = $dialog.FindName($name) }
    $ui.HeaderText.Text = "$ToolName - environment"
    $dialog.Title = "$ToolName - select environment"
    $state = @{ Profiles = @(); LastUsed = ''; Result = $null }

    $setStatus = { param($Text, $Color) $ui.StatusText.Text = $Text; $ui.StatusText.Foreground = $Color }
    $refreshList = {
        param([string]$SelectName)
        $ui.ProfileList.Items.Clear()
        foreach ($profile in $state.Profiles) { [void]$ui.ProfileList.Items.Add($profile) }
        $match = @($state.Profiles | Where-Object { $_.Name -ieq $SelectName })
        if ($match.Count) { $ui.ProfileList.SelectedItem = $match[0] }
    }
    $readFields = {
        # The password is remembered only while the box is ticked; unticking forgets it on save/connect.
        $secret = ''
        if ($ui.RememberBox.IsChecked) {
            if ($ui.PasswordBox.SecurePassword.Length -gt 0) { $secret = ConvertTo-SupportToolsRememberedSecret -Password $ui.PasswordBox.SecurePassword }
            else {
                $existing = @($state.Profiles | Where-Object { $_.Name -ieq $ui.NameBox.Text.Trim() })
                if ($existing.Count) { $secret = $existing[0].Secret }
            }
        }
        New-SupportToolsJumpServerProfile $ui.NameBox.Text $ui.JumpBox.Text $ui.DcBox.Text $ui.UserBox.Text $secret
    }

    try {
        $stored = Get-SupportToolsJumpServerList -Path $Path
        $state.Profiles = @($stored.Profiles); $state.LastUsed = $stored.LastUsed
    } catch { & $setStatus "The saved jump server list could not be read: $($_.Exception.Message)" 'Red' }

    $ui.ProfileList.Add_SelectionChanged({
        $selected = $ui.ProfileList.SelectedItem
        if (-not $selected) { return }
        $ui.NameBox.Text = $selected.Name; $ui.JumpBox.Text = $selected.JumpServer; $ui.DcBox.Text = $selected.DomainController; $ui.UserBox.Text = $selected.UserName
        $ui.PasswordBox.Clear()
        $remembered = ConvertFrom-SupportToolsRememberedSecret -Secret $selected.Secret
        if ($remembered) {
            $ui.PasswordBox.Password = ([Net.NetworkCredential]::new('', $remembered)).Password
            $ui.RememberBox.IsChecked = $true
            & $setStatus "Password remembered for '$($selected.Name)'. Press CONNECT." '#5A6673'
            $ui.ConnectButton.Focus() | Out-Null
        }
        elseif ($selected.UserName) { $ui.PasswordBox.Focus() | Out-Null } else { $ui.UserBox.Focus() | Out-Null }
    })
    $ui.NewButton.Add_Click({
        $ui.ProfileList.SelectedIndex = -1
        foreach ($box in $ui.NameBox, $ui.JumpBox, $ui.DcBox, $ui.UserBox) { $box.Text = '' }
        $ui.PasswordBox.Clear(); $ui.NameBox.Focus() | Out-Null
        & $setStatus 'Fill in the new environment and click SAVE TO LIST.' '#5A6673'
    })
    # Finds the domain controllers for the typed domain / DC / user and fills the field. One
    # result is used directly; several open a list to choose from. Direct route only.
    $findDcs = {
        if ($ui.JumpBox.Text.Trim()) { & $setStatus 'Finding domain controllers works from this computer (direct route). With a jump server, type the domain controller name.' 'Orange'; return $false }
        $seeds = New-Object System.Collections.Generic.List[string]
        $typed = $ui.DcBox.Text.Trim()
        if ($typed) { $seeds.Add($typed) }
        $user = $ui.UserBox.Text.Trim()
        if ($user -match '@(.+)$') { $seeds.Add($Matches[1]) }
        if ($env:USERDNSDOMAIN) { $seeds.Add($env:USERDNSDOMAIN) }
        if ($user -match '^([^\\]+)\\') { $seeds.Add($Matches[1]) }
        if ($seeds.Count -eq 0) { & $setStatus 'Type the domain (for example ELCORP.GROUP), a domain controller or DOMAIN\user first.' 'Orange'; return $false }
        $credential = $null
        if ($user -and $ui.PasswordBox.SecurePassword.Length -gt 0) { $credential = New-Object System.Management.Automation.PSCredential($user, $ui.PasswordBox.SecurePassword.Copy()) }
        $dialog.Cursor = [Windows.Input.Cursors]::Wait
        $dcList = @(); $lastError = ''
        try {
            foreach ($seed in @($seeds | Select-Object -Unique)) {
                & $setStatus "Looking for domain controllers on $seed..." '#1F6FB2'
                $dialog.Dispatcher.Invoke([Action] {}, [Windows.Threading.DispatcherPriority]::Background)
                try { $dcList = @(Find-SupportToolsDomainControllers -Seed $seed -Credential $credential); if ($dcList.Count) { break } }
                catch { $lastError = $_.Exception.Message }
            }
        } finally { $dialog.Cursor = $null }
        if ($dcList.Count -eq 0) { & $setStatus "No domain controller found. $lastError" 'Red'; return $false }
        $pick = if ($dcList.Count -eq 1) { $dcList[0] } else { Show-SupportToolsDomainControllerPicker -Items $dcList -Owner $dialog }
        if (-not $pick) { & $setStatus 'No domain controller chosen.' 'Orange'; return $false }
        $ui.DcBox.Text = $pick.HostName
        if (-not $ui.NameBox.Text.Trim() -and $pick.Site) { $ui.NameBox.Text = "$($pick.Site) - direct" }
        & $setStatus "Domain controller $($pick.Name) ($($pick.Site)) selected." 'Green'
        return $true
    }
    $ui.FindDcButton.Add_Click({ $null = & $findDcs })
    $ui.SaveButton.Add_Click({
        try {
            if (-not $ui.DcBox.Text.Trim()) { if (-not (& $findDcs)) { return } }
            $profile = & $readFields
            $state.Profiles = Set-SupportToolsJumpServerProfile -Profiles $state.Profiles -Profile $profile
            Save-SupportToolsJumpServerList -Profiles $state.Profiles -LastUsed $state.LastUsed -Path $Path
            & $refreshList $profile.Name
            & $setStatus "Saved '$($profile.Name)'." 'Green'
        } catch { & $setStatus $_.Exception.Message 'Red' }
    })
    $ui.RemoveButton.Add_Click({
        $selected = $ui.ProfileList.SelectedItem
        if (-not $selected) { & $setStatus 'Select an environment to remove.' 'Orange'; return }
        if ([Windows.MessageBox]::Show($dialog, "Remove '$($selected.Name)' from the list?", 'Remove environment', 'YesNo', 'Question') -ne 'Yes') { return }
        try {
            $state.Profiles = @($state.Profiles | Where-Object { $_.Name -ine $selected.Name })
            Save-SupportToolsJumpServerList -Profiles $state.Profiles -LastUsed $state.LastUsed -Path $Path
            & $refreshList ''
            foreach ($box in $ui.NameBox, $ui.JumpBox, $ui.DcBox, $ui.UserBox) { $box.Text = '' }
            & $setStatus "Removed '$($selected.Name)'." '#5A6673'
        } catch { & $setStatus $_.Exception.Message 'Red' }
    })
    $ui.ConnectButton.Add_Click({
        if (-not $ui.DcBox.Text.Trim()) { if (-not (& $findDcs)) { return } }
        try { $profile = & $readFields } catch { & $setStatus $_.Exception.Message 'Red'; return }
        if (-not $profile.UserName) { & $setStatus 'Enter the user name.' 'Red'; $ui.UserBox.Focus() | Out-Null; return }
        if ($ui.PasswordBox.SecurePassword.Length -eq 0) { & $setStatus 'Enter the password.' 'Red'; $ui.PasswordBox.Focus() | Out-Null; return }
        $credential = New-Object System.Management.Automation.PSCredential($profile.UserName, $ui.PasswordBox.SecurePassword.Copy())
        $target = if ($profile.JumpServer) { $profile.JumpServer } else { $profile.DomainController }
        & $setStatus "Connecting to $target..." '#1F6FB2'
        $ui.ConnectButton.IsEnabled = $false; $dialog.Cursor = [Windows.Input.Cursors]::Wait
        $dialog.Dispatcher.Invoke([Action] {}, [Windows.Threading.DispatcherPriority]::Background)
        try {
            $state.Result = Connect-SupportToolsAdEnvironment -Profile $profile -Credential $credential
            # Remember the environment for the next start (the password only when ticked).
            try {
                $state.Profiles = Set-SupportToolsJumpServerProfile -Profiles $state.Profiles -Profile $profile
                Save-SupportToolsJumpServerList -Profiles $state.Profiles -LastUsed $profile.Name -Path $Path
            } catch { }
            $dialog.DialogResult = $true
        } catch {
            $ui.PasswordBox.Clear()
            $message = $_.Exception.Message
            # Forget a remembered password the server rejected, so it cannot lock the account out
            # (network failures such as VPN off keep it).
            $stale = @($state.Profiles | Where-Object { $_.Name -ieq $profile.Name -and $_.Secret })
            if ($stale.Count -and $message -match '(?i)password|credential|logon|authenticat|access is denied|rejected') {
                try {
                    $stale[0].Secret = ''
                    Save-SupportToolsJumpServerList -Profiles $state.Profiles -LastUsed $state.LastUsed -Path $Path
                    $message += ' The remembered password was removed; type it again.'
                } catch { }
            }
            & $setStatus $message 'Red'
        } finally {
            $ui.ConnectButton.IsEnabled = $true; $dialog.Cursor = $null
        }
    })

    & $refreshList $state.LastUsed
    if (-not $ui.ProfileList.SelectedItem) {
        if ($state.Profiles.Count) { $ui.ProfileList.SelectedIndex = 0 }
        else { & $setStatus 'No environment saved yet. Fill in the fields, then SAVE TO LIST or CONNECT.' '#5A6673' }
    }
    $null = $dialog.ShowDialog()
    $ui.PasswordBox.Clear()
    return $state.Result
}

function Show-SupportToolsAdminCredentialDialog {
    # Asks for the AD2 / AD3 administrative account. A remembered account is prefilled.
    # Returns @{ Credential; Remember } or $null when cancelled.
    param(
        [Parameter(Mandatory)][ValidateSet('AD2', 'AD3')][string]$Type,
        [System.Management.Automation.PSCredential]$Saved,
        $Owner,
        [string]$Hint = 'Used by LAPS, AD Tools and the other tools opened from the dashboard.'
    )
    Add-Type -AssemblyName PresentationFramework
    [xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Sign in" Width="470" SizeToContent="Height" ResizeMode="NoResize" WindowStartupLocation="CenterScreen" Background="#F3F5F7">
  <StackPanel Margin="18">
    <TextBlock Name="HeaderText" FontSize="20" FontWeight="SemiBold" Foreground="#152238"/>
    <TextBlock Name="HintText" Foreground="#5A6673" TextWrapping="Wrap" Margin="0,4,0,12"/>
    <TextBlock Text="User name" FontWeight="SemiBold"/>
    <TextBox Name="UserBox" Height="26" Margin="0,2,0,0" ToolTip="DOMAIN\user or user@domain"/>
    <TextBlock Text="Format: DOMAIN\user or user@domain (the same you typed before)" Foreground="#5A6673" FontSize="11" Margin="0,2,0,8"/>
    <TextBlock Text="Password" FontWeight="SemiBold"/>
    <PasswordBox Name="PasswordBox" Height="26" Margin="0,2,0,6"/>
    <CheckBox Name="RememberBox" IsChecked="True" Foreground="#243447" Margin="0,0,0,8"
              Content="Remember on this computer (encrypted for your Windows user)"/>
    <TextBlock Name="StatusText" Foreground="Red" TextWrapping="Wrap" MinHeight="18"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,8,0,0">
      <Button Name="OkButton" Content="SIGN IN" Width="96" Height="30" IsDefault="True"/>
      <Button Name="CancelButton" Content="CANCEL" Width="96" Height="30" Margin="8,0,0,0" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
'@
    $dialog = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
    $ui = @{}
    foreach ($name in 'HeaderText', 'HintText', 'UserBox', 'PasswordBox', 'RememberBox', 'StatusText', 'OkButton', 'CancelButton') { $ui[$name] = $dialog.FindName($name) }
    $dialog.Title = "$Type sign in"
    $ui.HeaderText.Text = "$Type account"
    $ui.HintText.Text = $Hint
    $state = @{ Result = $null }
    if ($Saved) {
        $ui.UserBox.Text = $Saved.UserName
        $ui.PasswordBox.Password = $Saved.GetNetworkCredential().Password
        $ui.HintText.Text = "$Hint A remembered account was loaded."
    }
    # No prefilled prefix: a typed name must never be appended to it. Same format as before.
    if ($Owner -and $Owner.IsVisible) { $dialog.Owner = $Owner; $dialog.WindowStartupLocation = 'CenterOwner' }
    $ui.OkButton.Add_Click({
        $user = $ui.UserBox.Text.Trim()
        if (-not $user) { $ui.StatusText.Text = 'Enter the user name.'; $ui.UserBox.Focus() | Out-Null; return }
        if ($ui.PasswordBox.SecurePassword.Length -eq 0) { $ui.StatusText.Text = 'Enter the password.'; $ui.PasswordBox.Focus() | Out-Null; return }
        $state.Result = [pscustomobject]@{
            Credential = New-Object System.Management.Automation.PSCredential($user, $ui.PasswordBox.SecurePassword.Copy())
            Remember   = [bool]$ui.RememberBox.IsChecked
        }
        $dialog.DialogResult = $true
    })
    $dialog.Add_ContentRendered({ if ($ui.UserBox.Text.Length -eq 0) { $ui.UserBox.Focus() | Out-Null } elseif ($ui.PasswordBox.SecurePassword.Length -eq 0) { $ui.PasswordBox.Focus() | Out-Null } else { $ui.OkButton.Focus() | Out-Null } })
    $null = $dialog.ShowDialog()
    $ui.PasswordBox.Clear()
    return $state.Result
}

Export-ModuleMember -Function Find-SupportToolsDomainControllers, Show-SupportToolsDomainControllerPicker, Show-SupportToolsAdminCredentialDialog, Get-SupportToolsJumpServerStorePath, New-SupportToolsJumpServerProfile, Get-SupportToolsJumpServerList, Save-SupportToolsJumpServerList, Set-SupportToolsJumpServerProfile, ConvertTo-SupportToolsRememberedSecret, ConvertFrom-SupportToolsRememberedSecret, Invoke-SupportToolsAdCommand, Invoke-SupportToolsAdCommandBatch, Connect-SupportToolsAdEnvironment, Disconnect-SupportToolsAdEnvironment, Enter-SupportToolsAdContext, Exit-SupportToolsAdContext, Register-SupportToolsAdContext, Clear-SupportToolsAdContextCache, Show-SupportToolsJumpServerDialog
