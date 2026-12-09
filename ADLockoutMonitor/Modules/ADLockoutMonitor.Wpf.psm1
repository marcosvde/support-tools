Set-StrictMode -Version Latest

function Get-ADLockoutRequiredWpfControls {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Window,
        [Parameter(Mandatory)][string[]]$Names
    )

    $controls = @{}
    foreach ($name in $Names) {
        if ([string]::IsNullOrWhiteSpace($name)) { throw 'A required WPF control name cannot be empty.' }
        $control = $Window.FindName($name)
        if ($null -eq $control) { throw "Required WPF control '$name' was not found in the dialog XAML." }
        $controls[$name] = $control
    }
    return $controls
}

function Get-ADLockoutOperatorUiErrorMessage {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Operation)

    return "$Operation encountered an unexpected error. No changes were applied."
}

Export-ModuleMember -Function Get-ADLockoutRequiredWpfControls, Get-ADLockoutOperatorUiErrorMessage
