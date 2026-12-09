# Physical output discovery and technician-validated per-printer configuration.
function Get-PrinterOutputValue {
    param($Object,[string]$Name,$Default=$null)
    if($null -eq $Object){return $Default}
    if($Object -is [Collections.IDictionary]){if($Object.Contains($Name)){return $Object[$Name]};return $Default}
    if($Object.PSObject.Properties[$Name]){return $Object.$Name};return $Default
}
function Get-PrinterOutputHash {
    param([string]$Text)
    $hash=[Security.Cryptography.SHA256]::Create()
    try{return ([BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text)))).Replace('-','')}finally{$hash.Dispose()}
}
function Get-PrinterOutputOptionKey {
    param($Option)
    $values=@(foreach($name in @('FeatureNamespace','FeatureName','OptionNamespace','OptionName')){[string](Get-PrinterOutputValue $Option $name '')})
    return Get-PrinterOutputHash ($values | ConvertTo-Json -Compress)
}
function Test-PrinterOutputAutomatic {
    param($Option)
    $name=[string](Get-PrinterOutputValue $Option 'OptionName' '')
    return ($name -cin @('USEPRINTER','UsePrinterSetting','PrinterDefault','AutoSelect','Auto','Automatic','DeviceDefault') -or [string](Get-PrinterOutputValue $Option 'Display' '') -match '^(?i:use printer setting|printer default|automatically select|auto select|auto selection|automatic selection)$')
}
function ConvertTo-PrinterOutputToken {
    param([string]$Text)
    return ($Text.Normalize([Text.NormalizationForm]::FormKC).ToUpperInvariant() -replace '[^\p{L}\p{Nd}]','')
}
function Initialize-PrinterOutputNative {
    if(-not ('SupportTools.PrinterUser.OutputSnmp' -as [type])){
        $marker='// SupportTools output inventory implementation'
        $combined=if(Get-Variable NativeSource -Scope Script -ErrorAction SilentlyContinue){[string]$script:NativeSource}else{''}
        $source=if($combined.Contains($marker)){$combined.Substring($combined.IndexOf($marker)+$marker.Length)}else{[IO.File]::ReadAllText((Join-Path $PSScriptRoot 'SupportTools.PrinterOutputNative.cs'))}
        Add-Type -TypeDefinition $source -ErrorAction Stop
    }
}
function Get-PrinterOutputPort {param($Row) return Get-PrinterPort -Name ([WildcardPattern]::Escape([string]$Row.PortName)) -ErrorAction Stop | Where-Object {$_.Name -ceq $Row.PortName}}
function Invoke-PrinterOutputSnmp {param([string]$Address,[string]$Community,[int]$DeviceIndex) Initialize-PrinterOutputNative; return [SupportTools.PrinterUser.OutputSnmp]::Read($Address,$Community,$DeviceIndex,161,6000)}
function Get-PrinterOutputDiscovery {
    param($Row)
    $address=[string](Get-PrinterOutputValue $Row 'PortIPAddress' '')
    $unknown=[pscustomobject]@{State='Unknown';Reason='PortInformationUnavailable';Address=$address;Identity='';Connection='';DeviceIndex=0;Outputs=@()}
    $community=$null
    try {
        $ports=@(Get-PrinterOutputPort $Row)
        if($ports.Count -ne 1){return $unknown}
        $port=$ports[0];$hostAddress=[string](Get-PrinterOutputValue $port 'PrinterHostAddress' '')
        if($address -and $hostAddress -cne $address){$unknown.Reason='PortChanged';return $unknown}
        $unknown.Address=$hostAddress
        $connectionValues=@(foreach($name in @('Protocol','PortNumber','LprQueueName','SNMPIndex','SNMPDeviceIndex','SNMPDevIndex')){[string](Get-PrinterOutputValue $port $name '')})
        $unknown.Connection=Get-PrinterOutputHash ($connectionValues|ConvertTo-Json -Compress)
        if(-not [bool](Get-PrinterOutputValue $port 'SNMPEnabled' $false)){$unknown.Reason='SnmpNotEnabled';return $unknown}
        $parsed=$null
        if(-not [Net.IPAddress]::TryParse($hostAddress,[ref]$parsed) -or $parsed.IsIPv6Multicast -or $parsed.Equals([Net.IPAddress]::Any) -or $parsed.Equals([Net.IPAddress]::IPv6Any) -or $hostAddress -eq '255.255.255.255' -or ($parsed.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetwork -and $parsed.GetAddressBytes()[0] -ge 224)){$unknown.Reason='NoUnicastIpAddress';return $unknown}
        $community=[string](Get-PrinterOutputValue $port 'SNMPCommunity' '')
        if([string]::IsNullOrWhiteSpace($community)){$unknown.Reason='NoConfiguredSnmpCommunity';return $unknown}
        $index=0
        foreach($name in @('SNMPIndex','SNMPDeviceIndex','SNMPDevIndex')){$value=Get-PrinterOutputValue $port $name $null;if($null -ne $value -and [int]$value -gt 0){$index=[int]$value;break}}
        $result=Invoke-PrinterOutputSnmp -Address $hostAddress -Community $community -DeviceIndex $index
        return [pscustomobject]@{State=$result.State;Reason=$result.Reason;Address=$hostAddress;Identity=$result.Identity;Connection=$unknown.Connection;DeviceIndex=$result.DeviceIndex;Outputs=@($result.Outputs)}
    }catch{$unknown.Reason='DiscoveryUnavailable';return $unknown}finally{$community=$null}
}
function New-PrinterOutputBinding {
    param($Row,$Options,$Discovery)
    $keys=@($Options|ForEach-Object {Get-PrinterOutputOptionKey $_}|Sort-Object)
    $capabilities=Get-PrinterOutputHash ($keys -join '|')
    $address=[string](Get-PrinterOutputValue $Discovery 'Address' '')
    if([string]::IsNullOrWhiteSpace($address)){$address='queue:'+([string](Get-PrinterOutputValue $Row 'EndpointName' $env:COMPUTERNAME))+'|'+[string]$Row.PrinterName}
    $driver=[string]$Row.DriverName
    $connection=[string](Get-PrinterOutputValue $Discovery 'Connection' '')
    if(-not $connection){$connection=[string](Get-PrinterOutputValue $Row 'EndpointName' $env:COMPUTERNAME)+'|'+[string]$Row.PortName}
    $catalog=[string](Get-PrinterOutputValue $Row 'CatalogPrinter' '')
    $location=if($catalog){$catalog.ToUpperInvariant()}else{([string](Get-PrinterOutputValue $Row 'EndpointName' $env:COMPUTERNAME)).ToUpperInvariant()}
    [pscustomobject]@{Key=(Get-PrinterOutputHash (@($address.ToUpperInvariant(),$connection,$location,$driver,$capabilities)|ConvertTo-Json -Compress));Address=$address;DriverName=$driver;Capabilities=$capabilities;Identity=[string](Get-PrinterOutputValue $Discovery 'Identity' '')}
}
function Test-PrinterOutputProfile {
    param($Profile,$Binding,$Options)
    try {
        if(-not $Profile -or [int]$Profile.Version -ne 1 -or $Profile.Key -cne $Binding.Key -or $Profile.Capabilities -cne $Binding.Capabilities -or $Profile.Address -cne $Binding.Address -or $Profile.DriverName -cne $Binding.DriverName){return $false}
        $validated=[DateTimeOffset]::Parse([string]$Profile.ValidatedUtc,[Globalization.CultureInfo]::InvariantCulture)
        $expires=[DateTimeOffset]::Parse([string]$Profile.ExpiresUtc,[Globalization.CultureInfo]::InvariantCulture)
        $now=[DateTimeOffset]::UtcNow
        if($validated -gt $now.AddMinutes(5) -or $expires -le $now -or $expires -gt $validated.AddDays(31) -or $expires -le $validated){return $false}
        if($Profile.Identity -and $Binding.Identity -and $Profile.Identity -cne $Binding.Identity){return $false}
        $selected=@($Profile.OutputKeys);$available=@($Options|Where-Object {-not (Test-PrinterOutputAutomatic $_)}|ForEach-Object {Get-PrinterOutputOptionKey $_})
        if($selected.Count -lt 1 -or $selected.Count -gt 64 -or @($selected|Sort-Object -Unique).Count -ne $selected.Count){return $false}
        foreach($key in $selected){if($key -notmatch '^[A-F0-9]{64}$' -or $key -cnotin $available){return $false}}
        return $true
    }catch{return $false}
}
function Resolve-PrinterOutputOptions {
    param($Row,$Options,$Discovery,$Profile)
    $all=@($Options);$binding=New-PrinterOutputBinding $Row $all $Discovery
    $automatic=@($all|Where-Object {Test-PrinterOutputAutomatic $_});$physical=@($all|Where-Object {-not (Test-PrinterOutputAutomatic $_)})
    $state='Unconfirmed';$reason=[string](Get-PrinterOutputValue $Discovery 'Reason' 'Unavailable');$visible=$all;$count=$null
    $reported=@(Get-PrinterOutputValue $Discovery 'Outputs' @());$matched=@();$complete=$false
    if((Get-PrinterOutputValue $Discovery 'State' '') -eq 'Confirmed' -and $reported.Count -gt 0 -and $reported.Count -le 64){
        $used=@{};$complete=$true
        foreach($output in $reported){
            $token=ConvertTo-PrinterOutputToken ([string]$output.Name)
            $candidates=@($physical|Where-Object {
                $tokens=@((ConvertTo-PrinterOutputToken ([string]$_.Display)),(ConvertTo-PrinterOutputToken ([string]$_.OptionName)))
                if([string]$_.OptionNamespace -ceq 'http://schemas.lexmark.com/windows/2007/01/printing/printschemakeywords' -and [string]$_.OptionName -cmatch '^LxkOutputBin(\d+)$'){$tokens+=@(('BIN'+$Matches[1]),('OUTPUTBIN'+$Matches[1]))}
                $token -and $token -cin $tokens
            })
            if($candidates.Count -eq 0 -and $reported.Count -eq 1 -and $physical.Count -eq 1){$candidates=@($physical[0])}
            if($candidates.Count -ne 1){$complete=$false;break}
            $key=Get-PrinterOutputOptionKey $candidates[0]
            if($used.ContainsKey($key)){$complete=$false;break}
            $used[$key]=$true;$matched+=,$candidates[0]
        }
        if($complete){$state='Detected';$reason='CompletePrinterMibMapping';$visible=@($automatic)+@($matched);$count=$reported.Count}
        else{$reason='PhysicalOutputsCouldNotBeMapped'}
    }
    if($state -ne 'Detected' -and (Test-PrinterOutputProfile $Profile $binding $all)){
        $state='Configured';$reason='TechnicianValidated';$visible=@($automatic)+@($physical|Where-Object {(Get-PrinterOutputOptionKey $_) -cin @($Profile.OutputKeys)});$count=@($Profile.OutputKeys).Count
    }elseif($state -ne 'Detected' -and $Profile){$reason='SavedConfigurationExpiredOrChanged'}
    if($all.Count -eq 0){$state='DriverUnavailable';$reason='NoEditableOutputFeature';$visible=@();if((Get-PrinterOutputValue $Discovery 'State' '') -eq 'Confirmed' -and $reported.Count -gt 0){$count=$reported.Count}}
    $signature=Get-PrinterOutputHash ([ordered]@{State=$state;Keys=@($visible|ForEach-Object {Get-PrinterOutputOptionKey $_}|Sort-Object);Identity=$binding.Identity;Binding=$binding.Key}|ConvertTo-Json -Depth 4 -Compress)
    [pscustomobject]@{State=$state;Reason=$reason;Options=@($visible);PhysicalCount=$count;ReportedOutputs=$reported;Binding=$binding;Fingerprint=$signature}
}
function Get-PrinterResolvedOutputs {param($Row,$Options,$Profile) return Resolve-PrinterOutputOptions -Row $Row -Options $Options -Discovery (Get-PrinterOutputDiscovery $Row) -Profile $Profile}

function Get-PrinterOutputProfilePath { return Join-Path $env:LOCALAPPDATA 'EssilorLuxotticaSupportTools\PrinterManagement\OutputConfigurations.json' }
function ConvertTo-PrinterOutputProfilePayload {
    param($Profile)
    if(-not $Profile){return $null}
    $fields=@('Version','Key','Address','DriverName','Capabilities','Identity','ValidatedUtc','ExpiresUtc','OutputKeys')
    $present=if($Profile -is [Collections.IDictionary]){@($Profile.Keys)}else{@($Profile.PSObject.Properties.Name)}
    if($present.Count -ne $fields.Count -or @($present|Where-Object {$_ -cnotin $fields}).Count){throw 'The saved output configuration contains invalid fields.'}
    $result=[ordered]@{}
    foreach($field in $fields){$result[$field]=Get-PrinterOutputValue $Profile $field}
    if($result.Version -ne 1 -or $result.Key -notmatch '^[A-F0-9]{64}$' -or $result.Capabilities -notmatch '^[A-F0-9]{64}$' -or ($result.Identity -and $result.Identity -notmatch '^[A-F0-9]{64}$') -or ([string]$result.Address).Length -gt 500 -or ([string]$result.DriverName).Length -gt 300 -or @($result.OutputKeys).Count -lt 1 -or @($result.OutputKeys).Count -gt 64){throw 'Invalid saved output configuration metadata.'}
    foreach($key in @($result.OutputKeys)){if($key -notmatch '^[A-F0-9]{64}$'){throw 'Invalid output option key.'}}
    return [pscustomobject]$result
}
function Assert-PrinterOutputProfilePath {
    param([string]$Path)
    $absolute=[IO.Path]::GetFullPath($Path);$ancestor=$absolute
    while($ancestor){if(([IO.File]::Exists($ancestor) -or [IO.Directory]::Exists($ancestor)) -and ([IO.File]::GetAttributes($ancestor) -band [IO.FileAttributes]::ReparsePoint) -ne 0){throw 'Output configuration cannot use a reparse path.'};$next=[IO.Path]::GetDirectoryName($ancestor);if($next -eq $ancestor){break};$ancestor=$next}
    return $absolute
}
function Read-PrinterOutputProfiles {
    param([string]$Path=(Get-PrinterOutputProfilePath))
    $absolute=Assert-PrinterOutputProfilePath $Path
    if(-not [IO.File]::Exists($absolute)){return}
    if((Get-Item -LiteralPath $absolute -ErrorAction Stop).Length -gt 524288){throw 'The output configuration file exceeds its bound.'}
    $root=[IO.File]::ReadAllText($absolute)|ConvertFrom-Json -ErrorAction Stop
    if($root.Version -ne 1 -or -not $root.PSObject.Properties['Profiles'] -or @($root.PSObject.Properties.Name).Count -ne 2 -or @($root.Profiles).Count -gt 128){throw 'The output configuration file is invalid.'}
    foreach($profile in @($root.Profiles)){
        $fields=@('Version','Key','Address','DriverName','Capabilities','Identity','ValidatedUtc','ExpiresUtc','OutputKeys')
        if(@($profile.PSObject.Properties.Name|Where-Object {$_ -cnotin $fields}).Count -gt 0 -or @($profile.PSObject.Properties.Name).Count -ne $fields.Count){throw 'The output configuration record has invalid fields.'}
        if($profile.Version -ne 1 -or $profile.Key -notmatch '^[A-F0-9]{64}$' -or $profile.Capabilities -notmatch '^[A-F0-9]{64}$' -or ($profile.Identity -and $profile.Identity -notmatch '^[A-F0-9]{64}$') -or ([string]$profile.Address).Length -gt 500 -or ([string]$profile.DriverName).Length -gt 300 -or @($profile.OutputKeys).Count -lt 1 -or @($profile.OutputKeys).Count -gt 64){throw 'The output configuration file contains an invalid record.'}
        foreach($key in @($profile.OutputKeys)){if($key -notmatch '^[A-F0-9]{64}$'){throw 'Invalid output key in configuration.'}}
        $validated=[DateTimeOffset]::Parse([string]$profile.ValidatedUtc,[Globalization.CultureInfo]::InvariantCulture)
        $expires=[DateTimeOffset]::Parse([string]$profile.ExpiresUtc,[Globalization.CultureInfo]::InvariantCulture)
        if($expires -le $validated -or $expires -gt $validated.AddDays(31)){throw 'Invalid output configuration lifetime.'}
        $profile
    }
}
function Get-PrinterOutputProfile {
    param($Binding,[string]$Path=(Get-PrinterOutputProfilePath))
    $records=@(Read-PrinterOutputProfiles $Path|Where-Object {$_.Key -ceq $Binding.Key})
    if($records.Count -gt 1){throw 'Duplicate output configuration records require review.'}
    if($records.Count -eq 1){return $records[0]}
}
function Save-PrinterOutputProfile {
    param($Binding,$Options,$Selected,[string]$Path=(Get-PrinterOutputProfilePath),[switch]$Remove)
    if(-not $Binding -or $Binding.Key -notmatch '^[A-F0-9]{64}$' -or $Binding.Capabilities -notmatch '^[A-F0-9]{64}$'){throw 'Reload printer preferences before configuring outputs.'}
    $now=[DateTimeOffset]::UtcNow
    $profile=[pscustomobject]@{Version=1;Key=$Binding.Key;Address=$Binding.Address;DriverName=$Binding.DriverName;Capabilities=$Binding.Capabilities;Identity=$Binding.Identity;ValidatedUtc=$now.ToString('o');ExpiresUtc=$now.AddDays(30).ToString('o');OutputKeys=@($Selected|ForEach-Object {Get-PrinterOutputOptionKey $_}|Sort-Object -Unique)}
    if(-not $Remove -and -not (Test-PrinterOutputProfile $profile $Binding $Options)){throw 'Choose at least one installed physical output from the current driver options.'}
    $absolute=Assert-PrinterOutputProfilePath $Path;$directory=[IO.Path]::GetDirectoryName($absolute)
    $mutex=[Threading.Mutex]::new($false,('Local\ELPrinterOutputs-'+(Get-PrinterOutputHash $absolute.ToUpperInvariant())));$locked=$false;$temporary=$null
    try {
        try{$locked=$mutex.WaitOne(2000)}catch [Threading.AbandonedMutexException]{$locked=$true}
        if(-not $locked){throw 'Another output configuration save is running. Retry after it finishes.'}
        $records=@(Read-PrinterOutputProfiles $absolute|Where-Object {$_.Key -cne $Binding.Key})
        if(-not $Remove){$records+=,$profile};if($records.Count -gt 128){throw 'The output configuration store is full. Remove obsolete entries first.'}
        $json=@{Version=1;Profiles=$records}|ConvertTo-Json -Depth 6
        if([Text.Encoding]::UTF8.GetByteCount($json) -gt 524288){throw 'The output configuration file exceeds its bound.'}
        [IO.Directory]::CreateDirectory($directory)|Out-Null
        $null=Assert-PrinterOutputProfilePath $absolute
        $temporary=Join-Path $directory ('.outputs-'+[guid]::NewGuid().ToString('N')+'.tmp')
        [IO.File]::WriteAllText($temporary,$json,[Text.UTF8Encoding]::new($true))
        if([IO.File]::Exists($absolute)){[IO.File]::Replace($temporary,$absolute,[NullString]::Value)}else{[IO.File]::Move($temporary,$absolute)}
        $temporary=$null
    }finally{if($temporary -and [IO.File]::Exists($temporary)){[IO.File]::Delete($temporary)};if($locked){$mutex.ReleaseMutex()};$mutex.Dispose()}
    if(-not $Remove){return $profile}
}
