Set-StrictMode -Version Latest
# Dark theme for every EssilorLuxottica Support Tools window.
#
# The tools were written with light, hard-coded colors. Instead of editing thousands of color literals,
# this module (imported by SupportTools.Version, which every tool loads) registers one class handler: when
# any WPF Window loads, it receives a dark resource dictionary (default Button/TextBox/ComboBox/Tab/
# DataGrid-header/ScrollBar/ToolTip styles and dark system brushes) and its elements' light colors are
# remapped to the dark palette. Remapping is idempotent and repeated while the window is open, so colors
# the tools set later from code (status messages, dynamic rows) are converted too. Windows that are
# already dark (the dashboard) are left unchanged by the same rules.

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

$script:ColorCache = @{}

# One P/Invoke declaration, emitted in memory (System.Reflection.Emit): no C# compiler run, no temporary DLL on disk.
if (-not ('SupportToolsDwmNative' -as [type])) {
    $dynamicAssembly = [AppDomain]::CurrentDomain.DefineDynamicAssembly((New-Object Reflection.AssemblyName 'SupportToolsDwmNativeAssembly'), [Reflection.Emit.AssemblyBuilderAccess]::Run)
    $dynamicType = $dynamicAssembly.DefineDynamicModule('SupportToolsDwmNativeModule').DefineType('SupportToolsDwmNative', 'Public, Abstract, Sealed, AnsiClass, BeforeFieldInit')
    $dynamicMethod = $dynamicType.DefinePInvokeMethod('DwmSetWindowAttribute', 'dwmapi.dll', 'Public, Static, PinvokeImpl', [Reflection.CallingConventions]::Standard, [int], [Type[]]@([IntPtr], [int], [int].MakeByRefType(), [int]), [Runtime.InteropServices.CallingConvention]::Winapi, [Runtime.InteropServices.CharSet]::Ansi)
    $dynamicMethod.SetImplementationFlags($dynamicMethod.GetMethodImplementationFlags() -bor [Reflection.MethodImplAttributes]::PreserveSig)
    [void]$dynamicType.CreateType()
}

function Set-SupportToolsDarkTitleBar {
    param([IntPtr]$Handle)
    $on = 1
    try { if ([SupportToolsDwmNative]::DwmSetWindowAttribute($Handle, 20, [ref]$on, 4) -ne 0) { [void][SupportToolsDwmNative]::DwmSetWindowAttribute($Handle, 19, [ref]$on, 4) } } catch { }
}

$script:ThemeRegistered = $false
$script:DarkResources = $null

function ConvertTo-SupportToolsHsl {
    param([Windows.Media.Color]$Color)
    $r = $Color.R / 255.0; $g = $Color.G / 255.0; $b = $Color.B / 255.0
    $max = [Math]::Max($r, [Math]::Max($g, $b)); $min = [Math]::Min($r, [Math]::Min($g, $b))
    $l = ($max + $min) / 2.0; $h = 0.0; $s = 0.0
    if ($max -ne $min) {
        $d = $max - $min
        $s = if ($l -gt 0.5) { $d / (2.0 - $max - $min) } else { $d / ($max + $min) }
        if ($max -eq $r) { $h = ($g - $b) / $d + $(if ($g -lt $b) { 6 } else { 0 }) }
        elseif ($max -eq $g) { $h = ($b - $r) / $d + 2 }
        else { $h = ($r - $g) / $d + 4 }
        $h = $h / 6.0
    }
    return @($h, $s, $l)
}

function ConvertFrom-SupportToolsHsl {
    param([double]$H, [double]$S, [double]$L, [byte]$Alpha = 255)
    if ($S -le 0) { $v = [byte][Math]::Round($L * 255); return [Windows.Media.Color]::FromArgb($Alpha, $v, $v, $v) }
    $q = if ($L -lt 0.5) { $L * (1 + $S) } else { $L + $S - $L * $S }
    $p = 2 * $L - $q
    $channel = {
        param($t)
        if ($t -lt 0) { $t += 1 }; if ($t -gt 1) { $t -= 1 }
        if ($t -lt 1.0 / 6) { return $p + ($q - $p) * 6 * $t }
        if ($t -lt 0.5) { return $q }
        if ($t -lt 2.0 / 3) { return $p + ($q - $p) * (2.0 / 3 - $t) * 6 }
        return $p
    }
    $r = [byte][Math]::Round((& $channel ($H + 1.0 / 3)) * 255)
    $g = [byte][Math]::Round((& $channel $H) * 255)
    $b = [byte][Math]::Round((& $channel ($H - 1.0 / 3)) * 255)
    return [Windows.Media.Color]::FromArgb($Alpha, $r, $g, $b)
}

function Convert-SupportToolsColor {
    # Returns the dark-theme equivalent of a color for its role, or the same color when it already suits a dark UI.
    param([Parameter(Mandatory)][Windows.Media.Color]$Color, [Parameter(Mandatory)][ValidateSet('Background', 'Foreground', 'Border')][string]$Role)
    if ($Color.A -lt 20) { return $Color }
    # The same few colors repeat across hundreds of elements: convert each color/role pair once.
    $cacheKey = '{0}|{1}' -f $Color.ToString(), $Role
    if ($script:ColorCache.ContainsKey($cacheKey)) { return $script:ColorCache[$cacheKey] }
    $mappedColor = Convert-SupportToolsColorUncached -Color $Color -Role $Role
    $script:ColorCache[$cacheKey] = $mappedColor
    return $mappedColor
}

function Convert-SupportToolsColorUncached {
    param([Windows.Media.Color]$Color, [string]$Role)
    $hsl = ConvertTo-SupportToolsHsl $Color
    $h = $hsl[0]; $s = $hsl[1]; $l = $hsl[2]
    $neutral = $s -lt 0.2
    switch ($Role) {
        'Background' {
            if ($neutral -and $l -gt 0.5) { return (ConvertFrom-SupportToolsHsl $h 0 ([Math]::Min(0.40, 0.17 + (1 - $l) * 0.9)) $Color.A) }
            if (-not $neutral -and $l -gt 0.75) { return (ConvertFrom-SupportToolsHsl $h ([Math]::Min($s, 0.35)) 0.22 $Color.A) }
        }
        'Foreground' {
            if ($neutral -and $l -lt 0.42) { return (ConvertFrom-SupportToolsHsl $h 0 (0.92 - $l * 0.45) $Color.A) }
            if (-not $neutral -and $l -lt 0.45) { return (ConvertFrom-SupportToolsHsl $h $s ([Math]::Max(0.68, 1.05 - $l)) $Color.A) }
        }
        'Border' {
            if ($neutral -and $l -gt 0.55) { return (ConvertFrom-SupportToolsHsl $h 0 0.30 $Color.A) }
            if (-not $neutral -and $l -gt 0.7) { return (ConvertFrom-SupportToolsHsl $h ([Math]::Min($s, 0.3)) 0.35 $Color.A) }
        }
    }
    return $Color
}

function Set-SupportToolsElementBrush {
    param($Element, [Windows.DependencyProperty]$Property, [string]$Role)
    $brush = $Element.GetValue($Property) -as [Windows.Media.SolidColorBrush]
    if ($null -eq $brush) { return }
    $mapped = Convert-SupportToolsColor -Color $brush.Color -Role $Role
    if ($mapped -ne $brush.Color) {
        $new = New-Object Windows.Media.SolidColorBrush $mapped
        $new.Freeze()
        $Element.SetCurrentValue($Property, $new)
    }
}

function Update-SupportToolsElementTheme {
    param([Windows.DependencyObject]$Element)
    if ($Element -is [Windows.Controls.Control]) {
        Set-SupportToolsElementBrush $Element ([Windows.Controls.Control]::BackgroundProperty) 'Background'
        Set-SupportToolsElementBrush $Element ([Windows.Controls.Control]::ForegroundProperty) 'Foreground'
        Set-SupportToolsElementBrush $Element ([Windows.Controls.Control]::BorderBrushProperty) 'Border'
        if ($Element -is [Windows.Controls.DataGrid]) {
            foreach ($name in 'RowBackground', 'AlternatingRowBackground') { Set-SupportToolsElementBrush $Element ([Windows.Controls.DataGrid]::($name + 'Property')) 'Background' }
            foreach ($name in 'HorizontalGridLinesBrush', 'VerticalGridLinesBrush') { Set-SupportToolsElementBrush $Element ([Windows.Controls.DataGrid]::($name + 'Property')) 'Border' }
        }
    }
    elseif ($Element -is [Windows.Controls.Border]) {
        Set-SupportToolsElementBrush $Element ([Windows.Controls.Border]::BackgroundProperty) 'Background'
        Set-SupportToolsElementBrush $Element ([Windows.Controls.Border]::BorderBrushProperty) 'Border'
    }
    elseif ($Element -is [Windows.Controls.TextBlock]) {
        Set-SupportToolsElementBrush $Element ([Windows.Controls.TextBlock]::ForegroundProperty) 'Foreground'
        Set-SupportToolsElementBrush $Element ([Windows.Controls.TextBlock]::BackgroundProperty) 'Background'
        foreach ($inline in $Element.Inlines) { if ($inline -is [Windows.Documents.TextElement]) { Set-SupportToolsElementBrush $inline ([Windows.Documents.TextElement]::ForegroundProperty) 'Foreground' } }
    }
    elseif ($Element -is [Windows.Controls.Panel]) {
        Set-SupportToolsElementBrush $Element ([Windows.Controls.Panel]::BackgroundProperty) 'Background'
    }
    elseif ($Element -is [Windows.Shapes.Shape]) {
        Set-SupportToolsElementBrush $Element ([Windows.Shapes.Shape]::FillProperty) 'Background'
        Set-SupportToolsElementBrush $Element ([Windows.Shapes.Shape]::StrokeProperty) 'Border'
    }
    foreach ($child in [Windows.LogicalTreeHelper]::GetChildren($Element)) {
        if ($child -is [Windows.DependencyObject]) { Update-SupportToolsElementTheme $child }
    }
}

function Get-SupportToolsDarkResources {
    if ($script:DarkResources) { return $script:DarkResources }
    $xaml = @'
<ResourceDictionary xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
                    xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
                    xmlns:sys="clr-namespace:System;assembly=mscorlib">
    <SolidColorBrush x:Key="{x:Static SystemColors.WindowBrushKey}" Color="#2F2F2F"/>
    <SolidColorBrush x:Key="{x:Static SystemColors.WindowTextBrushKey}" Color="#E6E6E6"/>
    <SolidColorBrush x:Key="{x:Static SystemColors.ControlBrushKey}" Color="#343434"/>
    <SolidColorBrush x:Key="{x:Static SystemColors.ControlLightBrushKey}" Color="#3A3A3A"/>
    <SolidColorBrush x:Key="{x:Static SystemColors.ControlLightLightBrushKey}" Color="#454545"/>
    <SolidColorBrush x:Key="{x:Static SystemColors.ControlDarkBrushKey}" Color="#4E4E4E"/>
    <SolidColorBrush x:Key="{x:Static SystemColors.ControlDarkDarkBrushKey}" Color="#5A5A5A"/>
    <SolidColorBrush x:Key="{x:Static SystemColors.ControlTextBrushKey}" Color="#E6E6E6"/>
    <SolidColorBrush x:Key="{x:Static SystemColors.GrayTextBrushKey}" Color="#8A8A8A"/>
    <SolidColorBrush x:Key="{x:Static SystemColors.HighlightBrushKey}" Color="#3C5A82"/>
    <SolidColorBrush x:Key="{x:Static SystemColors.HighlightTextBrushKey}" Color="#FFFFFF"/>
    <SolidColorBrush x:Key="{x:Static SystemColors.MenuBrushKey}" Color="#343434"/>
    <SolidColorBrush x:Key="{x:Static SystemColors.MenuTextBrushKey}" Color="#E6E6E6"/>

    <Style TargetType="Button">
        <Setter Property="Background" Value="#454545"/>
        <Setter Property="Foreground" Value="#E6E6E6"/>
        <Setter Property="BorderBrush" Value="#5A5A5A"/>
        <Setter Property="BorderThickness" Value="1"/>
        <Setter Property="Padding" Value="10,4"/>
        <Setter Property="MinHeight" Value="24"/>
        <Setter Property="Template">
            <Setter.Value>
                <ControlTemplate TargetType="Button">
                    <Border Name="Back" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                            BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="6" SnapsToDevicePixels="True">
                        <ContentPresenter HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"
                                          Margin="{TemplateBinding Padding}" RecognizesAccessKey="True"/>
                    </Border>
                    <ControlTemplate.Triggers>
                        <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Back" Property="Opacity" Value="0.86"/><Setter TargetName="Back" Property="BorderBrush" Value="#7FB8F5"/></Trigger>
                        <Trigger Property="IsPressed" Value="True"><Setter TargetName="Back" Property="Opacity" Value="0.7"/></Trigger>
                        <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Back" Property="BorderBrush" Value="#7FB8F5"/></Trigger>
                        <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.45"/></Trigger>
                    </ControlTemplate.Triggers>
                </ControlTemplate>
            </Setter.Value>
        </Setter>
    </Style>

    <Style TargetType="TextBox">
        <Setter Property="Background" Value="#383838"/>
        <Setter Property="Foreground" Value="#E6E6E6"/>
        <Setter Property="BorderBrush" Value="#5A5A5A"/>
        <Setter Property="CaretBrush" Value="#FFFFFF"/>
        <Setter Property="SelectionBrush" Value="#3C5A82"/>
        <Setter Property="Padding" Value="4,3"/>
        <Setter Property="BorderThickness" Value="1"/>
        <Setter Property="VerticalContentAlignment" Value="Center"/>
        <Setter Property="Template">
            <Setter.Value>
                <ControlTemplate TargetType="TextBox">
                    <Border Name="Back" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                            BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="4" SnapsToDevicePixels="True">
                        <ScrollViewer x:Name="PART_ContentHost" Focusable="False" Margin="{TemplateBinding Padding}"/>
                    </Border>
                    <ControlTemplate.Triggers>
                        <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Back" Property="BorderBrush" Value="#7FB8F5"/></Trigger>
                        <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.55"/></Trigger>
                    </ControlTemplate.Triggers>
                </ControlTemplate>
            </Setter.Value>
        </Setter>
    </Style>
    <Style TargetType="PasswordBox">
        <Setter Property="Background" Value="#383838"/>
        <Setter Property="Foreground" Value="#E6E6E6"/>
        <Setter Property="BorderBrush" Value="#5A5A5A"/>
        <Setter Property="CaretBrush" Value="#FFFFFF"/>
        <Setter Property="SelectionBrush" Value="#3C5A82"/>
        <Setter Property="Padding" Value="4,3"/>
        <Setter Property="BorderThickness" Value="1"/>
        <Setter Property="VerticalContentAlignment" Value="Center"/>
        <Setter Property="Template">
            <Setter.Value>
                <ControlTemplate TargetType="PasswordBox">
                    <Border Name="Back" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                            BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="4" SnapsToDevicePixels="True">
                        <ScrollViewer x:Name="PART_ContentHost" Focusable="False" Margin="{TemplateBinding Padding}"/>
                    </Border>
                    <ControlTemplate.Triggers>
                        <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Back" Property="BorderBrush" Value="#7FB8F5"/></Trigger>
                        <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.55"/></Trigger>
                    </ControlTemplate.Triggers>
                </ControlTemplate>
            </Setter.Value>
        </Setter>
    </Style>

    <Style TargetType="ComboBoxItem">
        <Setter Property="Background" Value="Transparent"/>
        <Setter Property="Foreground" Value="#E6E6E6"/>
        <Setter Property="Padding" Value="8,4"/>
        <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
        <Setter Property="Template">
            <Setter.Value>
                <ControlTemplate TargetType="ComboBoxItem">
                    <Border Name="Back" Background="{TemplateBinding Background}" Padding="{TemplateBinding Padding}" SnapsToDevicePixels="True">
                        <ContentPresenter/>
                    </Border>
                    <ControlTemplate.Triggers>
                        <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="Back" Property="Background" Value="#454545"/></Trigger>
                        <Trigger Property="IsSelected" Value="True"><Setter TargetName="Back" Property="Background" Value="#3C5A82"/><Setter Property="Foreground" Value="#FFFFFF"/></Trigger>
                        <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
                    </ControlTemplate.Triggers>
                </ControlTemplate>
            </Setter.Value>
        </Setter>
    </Style>
    <Style TargetType="ComboBox">
        <Setter Property="Background" Value="#383838"/>
        <Setter Property="Foreground" Value="#E6E6E6"/>
        <Setter Property="BorderBrush" Value="#5A5A5A"/>
        <Setter Property="BorderThickness" Value="1"/>
        <Setter Property="Padding" Value="6,3"/>
        <Setter Property="MinHeight" Value="24"/>
        <Setter Property="ScrollViewer.HorizontalScrollBarVisibility" Value="Auto"/>
        <Setter Property="ScrollViewer.VerticalScrollBarVisibility" Value="Auto"/>
        <Setter Property="Template">
            <Setter.Value>
                <ControlTemplate TargetType="ComboBox">
                    <Grid>
                        <ToggleButton Name="Toggle" Focusable="False" ClickMode="Press" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                                      IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}">
                            <ToggleButton.Template>
                                <ControlTemplate TargetType="ToggleButton">
                                    <Border Name="Back" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="4">
                                        <Path HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,8,0" Data="M 0 0 L 4 4 L 8 0" Stroke="#C8C8C8" StrokeThickness="1.6"/>
                                    </Border>
                                    <ControlTemplate.Triggers>
                                        <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Back" Property="BorderBrush" Value="#7FB8F5"/></Trigger>
                                    </ControlTemplate.Triggers>
                                </ControlTemplate>
                            </ToggleButton.Template>
                        </ToggleButton>
                        <ContentPresenter Name="ContentSite" IsHitTestVisible="False" Margin="{TemplateBinding Padding}" Content="{TemplateBinding SelectionBoxItem}"
                                          ContentTemplate="{TemplateBinding SelectionBoxItemTemplate}" ContentTemplateSelector="{TemplateBinding ItemTemplateSelector}"
                                          HorizontalAlignment="Left" VerticalAlignment="Center"/>
                        <TextBox x:Name="PART_EditableTextBox" Visibility="Hidden" Margin="1,1,22,1" Background="Transparent" BorderThickness="0" Focusable="True"
                                 IsReadOnly="{TemplateBinding IsReadOnly}" VerticalContentAlignment="Center"/>
                        <Popup Name="PART_Popup" Placement="Bottom" IsOpen="{TemplateBinding IsDropDownOpen}" AllowsTransparency="True" Focusable="False" PopupAnimation="Slide">
                            <Grid MinWidth="{TemplateBinding ActualWidth}" MaxHeight="{TemplateBinding MaxDropDownHeight}" SnapsToDevicePixels="True">
                                <Border Background="#2F2F2F" BorderBrush="#5A5A5A" BorderThickness="1" CornerRadius="4" Margin="0,2,0,0"/>
                                <ScrollViewer Margin="1,3,1,1" SnapsToDevicePixels="True"><StackPanel IsItemsHost="True" KeyboardNavigation.DirectionalNavigation="Contained"/></ScrollViewer>
                            </Grid>
                        </Popup>
                    </Grid>
                    <ControlTemplate.Triggers>
                        <Trigger Property="IsEditable" Value="True">
                            <Setter TargetName="PART_EditableTextBox" Property="Visibility" Value="Visible"/>
                            <Setter TargetName="ContentSite" Property="Visibility" Value="Hidden"/>
                        </Trigger>
                        <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.55"/></Trigger>
                    </ControlTemplate.Triggers>
                </ControlTemplate>
            </Setter.Value>
        </Setter>
    </Style>

    <Style TargetType="TabControl">
        <Setter Property="Background" Value="#2B2B2B"/>
        <Setter Property="BorderBrush" Value="#4E4E4E"/>
        <Setter Property="Foreground" Value="#E6E6E6"/>
    </Style>
    <Style TargetType="TabItem">
        <Setter Property="Foreground" Value="#B8B8B8"/>
        <Setter Property="Padding" Value="14,7"/>
        <Setter Property="Template">
            <Setter.Value>
                <ControlTemplate TargetType="TabItem">
                    <Border Name="Back" Background="Transparent" BorderBrush="Transparent" BorderThickness="0,0,0,2" Padding="{TemplateBinding Padding}" Margin="0,0,2,0">
                        <ContentPresenter ContentSource="Header" HorizontalAlignment="Center" VerticalAlignment="Center" RecognizesAccessKey="True"/>
                    </Border>
                    <ControlTemplate.Triggers>
                        <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Back" Property="Background" Value="#383838"/></Trigger>
                        <Trigger Property="IsSelected" Value="True"><Setter TargetName="Back" Property="BorderBrush" Value="#7FB8F5"/><Setter Property="Foreground" Value="#FFFFFF"/></Trigger>
                        <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
                    </ControlTemplate.Triggers>
                </ControlTemplate>
            </Setter.Value>
        </Setter>
    </Style>

    <Style TargetType="DataGridColumnHeader">
        <Setter Property="Background" Value="#3A3A3A"/>
        <Setter Property="Foreground" Value="#E6E6E6"/>
        <Setter Property="BorderBrush" Value="#4E4E4E"/>
        <Setter Property="BorderThickness" Value="0,0,1,1"/>
        <Setter Property="Padding" Value="8,5"/>
        <Setter Property="FontWeight" Value="SemiBold"/>
    </Style>
    <Style TargetType="DataGridRowHeader"><Setter Property="Background" Value="#3A3A3A"/></Style>
    <Style TargetType="GridViewColumnHeader">
        <Setter Property="Background" Value="#3A3A3A"/>
        <Setter Property="Foreground" Value="#E6E6E6"/>
        <Setter Property="BorderBrush" Value="#4E4E4E"/>
    </Style>

    <Style TargetType="GroupBox">
        <Setter Property="Foreground" Value="#E6E6E6"/>
        <Setter Property="BorderBrush" Value="#4E4E4E"/>
        <Setter Property="Padding" Value="8"/>
        <Setter Property="Template">
            <Setter.Value>
                <ControlTemplate TargetType="GroupBox">
                    <Grid>
                        <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
                        <ContentPresenter ContentSource="Header" Margin="4,0,4,6" TextElement.FontWeight="SemiBold" TextElement.Foreground="#FFFFFF"/>
                        <Border Grid.Row="1" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="8" Background="{TemplateBinding Background}">
                            <ContentPresenter Margin="{TemplateBinding Padding}"/>
                        </Border>
                    </Grid>
                </ControlTemplate>
            </Setter.Value>
        </Setter>
    </Style>

    <Style TargetType="ToolTip">
        <Setter Property="Background" Value="#3A3A3A"/>
        <Setter Property="Foreground" Value="#E6E6E6"/>
        <Setter Property="BorderBrush" Value="#5A5A5A"/>
        <Setter Property="Padding" Value="8,5"/>
    </Style>

    <Style TargetType="ScrollBar">
        <Setter Property="Background" Value="Transparent"/>
        <Setter Property="Width" Value="12"/>
        <Setter Property="MinWidth" Value="12"/>
        <Setter Property="Template">
            <Setter.Value>
                <ControlTemplate TargetType="ScrollBar">
                    <Grid Background="{TemplateBinding Background}">
                        <Track Name="PART_Track" IsDirectionReversed="True">
                            <Track.DecreaseRepeatButton><RepeatButton Command="ScrollBar.PageUpCommand" Focusable="False"><RepeatButton.Template><ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate></RepeatButton.Template></RepeatButton></Track.DecreaseRepeatButton>
                            <Track.IncreaseRepeatButton><RepeatButton Command="ScrollBar.PageDownCommand" Focusable="False"><RepeatButton.Template><ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate></RepeatButton.Template></RepeatButton></Track.IncreaseRepeatButton>
                            <Track.Thumb><Thumb><Thumb.Template><ControlTemplate TargetType="Thumb"><Border Name="T" Background="#5A5A5A" CornerRadius="5" Margin="2"/><ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="T" Property="Background" Value="#7A7A7A"/></Trigger><Trigger Property="IsDragging" Value="True"><Setter TargetName="T" Property="Background" Value="#8A8A8A"/></Trigger></ControlTemplate.Triggers></ControlTemplate></Thumb.Template></Thumb></Track.Thumb>
                        </Track>
                    </Grid>
                </ControlTemplate>
            </Setter.Value>
        </Setter>
        <Style.Triggers>
            <Trigger Property="Orientation" Value="Horizontal">
                <Setter Property="Width" Value="Auto"/>
                <Setter Property="MinWidth" Value="0"/>
                <Setter Property="Height" Value="12"/>
                <Setter Property="MinHeight" Value="12"/>
                <Setter Property="Template">
                    <Setter.Value>
                        <ControlTemplate TargetType="ScrollBar">
                            <Grid Background="{TemplateBinding Background}">
                                <Track Name="PART_Track">
                                    <Track.DecreaseRepeatButton><RepeatButton Command="ScrollBar.PageLeftCommand" Focusable="False"><RepeatButton.Template><ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate></RepeatButton.Template></RepeatButton></Track.DecreaseRepeatButton>
                                    <Track.IncreaseRepeatButton><RepeatButton Command="ScrollBar.PageRightCommand" Focusable="False"><RepeatButton.Template><ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate></RepeatButton.Template></RepeatButton></Track.IncreaseRepeatButton>
                                    <Track.Thumb><Thumb><Thumb.Template><ControlTemplate TargetType="Thumb"><Border Name="T" Background="#5A5A5A" CornerRadius="5" Margin="2"/><ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="T" Property="Background" Value="#7A7A7A"/></Trigger><Trigger Property="IsDragging" Value="True"><Setter TargetName="T" Property="Background" Value="#8A8A8A"/></Trigger></ControlTemplate.Triggers></ControlTemplate></Thumb.Template></Thumb></Track.Thumb>
                                </Track>
                            </Grid>
                        </ControlTemplate>
                    </Setter.Value>
                </Setter>
            </Trigger>
        </Style.Triggers>
    </Style>
</ResourceDictionary>
'@
    $script:DarkResources = [Windows.Markup.XamlReader]::Parse($xaml)
    return $script:DarkResources
}

function Set-SupportToolsDarkTheme {
    # Applies the dark theme to one window and keeps it applied while the window is open.
    param([Parameter(Mandatory)][Windows.Window]$Window)
    if ($Window.Resources.Contains('SupportToolsDarkThemeApplied')) { return }
    $Window.Resources['SupportToolsDarkThemeApplied'] = $true
    # Merged dictionaries sit below the window's own resources: a tool's explicit styles still win.
    $Window.Resources.MergedDictionaries.Insert(0, (Get-SupportToolsDarkResources))
    $bg = $Window.Background -as [Windows.Media.SolidColorBrush]
    # Window backgrounds are always neutral dark (pale blue/gray page colors would otherwise keep a tint).
    if ($null -eq $bg -or $bg.Color.A -eq 0 -or (Convert-SupportToolsColor -Color $bg.Color -Role Background) -ne $bg.Color) { $Window.Background = New-Object Windows.Media.SolidColorBrush ([Windows.Media.Color]::FromRgb(0x2B, 0x2B, 0x2B)) }
    $Window.Foreground = New-Object Windows.Media.SolidColorBrush ([Windows.Media.Color]::FromRgb(0xE6, 0xE6, 0xE6))
    try { Set-SupportToolsDarkTitleBar -Handle (New-Object Windows.Interop.WindowInteropHelper $Window).EnsureHandle() } catch { }
    Update-SupportToolsElementTheme $Window
    # Re-apply while the window is open (dynamic rows, status colors set from code).
    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(500)
    $state = @{ Dirty = $false }
    $Window.Add_LayoutUpdated({ $state.Dirty = $true }.GetNewClosure())
    $timer.Add_Tick({
        if (-not $Window.IsVisible -or -not $state.Dirty) { return }
        $state.Dirty = $false
        try { Update-SupportToolsElementTheme $Window } catch { }
    }.GetNewClosure())
    $Window.Add_Closed({ $timer.Stop() }.GetNewClosure())
    $timer.Start()
}

function Enable-SupportToolsDarkTheme {
    # Registers the process-wide handler once: every Window that loads afterwards is themed.
    if ($script:ThemeRegistered -or $env:SUPPORTTOOLS_THEME -eq 'light') { return }
    $script:ThemeRegistered = $true
    $handler = [Windows.RoutedEventHandler] { param($sender, $eventArgs) if ($sender -is [Windows.Window]) { try { Set-SupportToolsDarkTheme -Window $sender } catch { } } }
    [Windows.EventManager]::RegisterClassHandler([Windows.Window], [Windows.FrameworkElement]::LoadedEvent, $handler)
}

Export-ModuleMember -Function Convert-SupportToolsColor, Update-SupportToolsElementTheme, Get-SupportToolsDarkResources, Set-SupportToolsDarkTheme, Enable-SupportToolsDarkTheme, Set-SupportToolsDarkTitleBar
