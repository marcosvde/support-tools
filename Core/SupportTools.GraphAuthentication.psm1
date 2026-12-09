# Keep the SDK's standard broker/browser flow and current-user cache.
Set-StrictMode -Version 2.0
Import-Module (Join-Path $PSScriptRoot 'SupportTools.Background.psm1') -ErrorAction Stop
$script:SupportToolsGraphAuthenticationContext=$null

function Initialize-SupportToolsGraphAuthenticationFocus {
    if ('SupportTools.GraphAuthenticationFocus' -as [type]) { return }
    Add-Type -ErrorAction Stop -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
namespace SupportTools {
    public static class GraphAuthenticationFocus {
        private delegate bool EnumWindowCallback(IntPtr window, IntPtr parameter);
        [DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
        [DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr window, uint flags);
        [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr window);
        [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr window);
        [DllImport("user32.dll")] public static extern bool IsWindowEnabled(IntPtr window);
        [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr window);
        [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr window, int command);
        [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr window);
        [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] private static extern bool EnumWindows(EnumWindowCallback callback, IntPtr parameter);
        [DllImport("user32.dll")] private static extern bool SetWindowPos(IntPtr window, IntPtr order, int x, int y, int cx, int cy, uint flags);
        [DllImport("user32.dll", EntryPoint="GetWindowLongPtrW")] private static extern IntPtr GetWindowLongPtr(IntPtr window, int index);

        public static IntPtr[] OwnedVisiblePopups(IntPtr host) {
            var windows = new List<IntPtr>();
            EnumWindows(delegate(IntPtr window, IntPtr unused) {
                if (window != host && IsWindowVisible(window) && GetAncestor(window, 3) == host)
                    windows.Add(window);
                return true;
            }, IntPtr.Zero);
            return windows.ToArray();
        }

        public static IntPtr FindPopup(IntPtr host, IntPtr[] existing) {
            var ignored = new HashSet<IntPtr>(existing ?? new IntPtr[0]);
            foreach (var window in OwnedVisiblePopups(host))
                if (!ignored.Contains(window) && IsWindowEnabled(window)) return window;
            return IntPtr.Zero;
        }

        public static bool IsTopmost(IntPtr window) { return (GetWindowLongPtr(window, -20).ToInt64() & 8) != 0; }

        public static bool FocusPopup(IntPtr host, IntPtr window) {
            if (window == IntPtr.Zero || window == host || !IsWindow(window) || !IsWindowVisible(window)
                || !IsWindowEnabled(window) || GetAncestor(window, 3) != host) return false;
            if (IsIconic(window)) ShowWindow(window, 9);
            if (GetForegroundWindow() == window) return true;
            bool wasTopmost = IsTopmost(window);
            try {
                // Briefly raise only this owned popup; never leave it pinned above other apps.
                if (!wasTopmost) SetWindowPos(window, new IntPtr(-1), 0, 0, 0, 0, 0x13);
                return SetForegroundWindow(window);
            }
            finally {
                if (!wasTopmost && IsWindow(window)) SetWindowPos(window, new IntPtr(-2), 0, 0, 0, 0, 0x13);
            }
        }
    }
}
'@
}

function Get-SupportToolsGraphAuthenticationHostState {
    Initialize-SupportToolsGraphAuthenticationFocus
    $console=[SupportTools.GraphAuthenticationFocus]::GetConsoleWindow()
    if($console -eq [IntPtr]::Zero){return $null}
    # Match the SDK's root owner without ever changing the host's visibility.
    $handle=[SupportTools.GraphAuthenticationFocus]::GetAncestor($console,3)
    if($handle -eq [IntPtr]::Zero){$handle=$console}
    if(-not [SupportTools.GraphAuthenticationFocus]::IsWindow($handle)){return $null}
    return @{Handle=$handle; Existing=[SupportTools.GraphAuthenticationFocus]::OwnedVisiblePopups($handle); LastPopup=[IntPtr]::Zero; Attempts=0}
}

function Find-SupportToolsGraphAuthenticationPopup {
    param([hashtable]$State)
    if(-not $State -or -not [SupportTools.GraphAuthenticationFocus]::IsWindow($State.Handle)){return [IntPtr]::Zero}
    return [SupportTools.GraphAuthenticationFocus]::FindPopup($State.Handle,[IntPtr[]]$State.Existing)
}

function Focus-SupportToolsGraphAuthenticationPopup {
    param([hashtable]$State,[IntPtr]$Popup)
    return [SupportTools.GraphAuthenticationFocus]::FocusPopup($State.Handle,$Popup)
}

function Update-SupportToolsGraphAuthenticationFocus {
    param([hashtable]$Context)
    if($Context.Done -or $Context.CancelRequested -or -not $Context.HostState){return}
    $state=$Context.HostState
    $popup=Find-SupportToolsGraphAuthenticationPopup -State $state
    if($popup -ne $state.LastPopup){$state.LastPopup=$popup; $state.Attempts=0}
    if($popup -eq [IntPtr]::Zero){$Context.RefocusRequested=$false; return}
    if($Context.RefocusRequested){$state.Attempts=0; $Context.RefocusRequested=$false}
    if($state.Attempts -ge 3){return}
    $state.Attempts++
    if(Focus-SupportToolsGraphAuthenticationPopup -State $state -Popup $popup){$state.Attempts=3}
}

function Invoke-SupportToolsGraphAuthenticationWorker {
    param($Request,$Progress)
    $ErrorActionPreference='Stop'
    Import-Module $Request.GraphModulePath -Force -ErrorAction Stop
    # The sign-in runspace only needs Connect-MgGraph.
    Import-SupportToolsGraphModules -AuthenticationOnly
    $graph=Connect-SupportToolsGraphSession -Scopes $Request.Scopes
    # Return only session metadata; tokens and authentication records stay in the SDK.
    [pscustomobject]@{Account=[string]$graph.Account; TenantId=[string]$graph.TenantId; Scopes=@($graph.Scopes)}
}

function Test-SupportToolsGraphAuthenticationCancellation {
    param([Management.Automation.ErrorRecord]$Failure)
    $exception=$Failure.Exception
    for($i=0;$i -lt 16 -and $exception;$i++){
        if($exception -is [OperationCanceledException]){return $true}
        if($exception.GetType().FullName -eq 'Microsoft.Identity.Client.MsalClientException' -and
            $exception.ErrorCode -in @('authentication_canceled','user_canceled')){return $true}
        $next=$exception.InnerException
        if(-not $next -and $exception -is [Management.Automation.RuntimeException] -and $exception.ErrorRecord -and
            -not [object]::ReferenceEquals($exception,$exception.ErrorRecord.Exception)){$next=$exception.ErrorRecord.Exception}
        if([object]::ReferenceEquals($next,$exception)){break}
        $exception=$next
    }
    return $false
}

function Request-SupportToolsGraphAuthenticationCancellation {
    param([hashtable]$Context,[switch]$CloseOwner)
    if($Context.Done){return}
    if($CloseOwner){$Context.CloseRequested=$true}
    if($Context.CancelRequested){return}
    $Context.CancelRequested=$true
    if($Context.State.Operation){
        $Context.Lease=$Context.State.Operation.Lease
        Stop-SupportToolsBackgroundRead -State $Context.State
    }
    else{$Context.Done=$true; $Context.Frame.Continue=$false}
}

function Request-SupportToolsGraphSignInClose {
    [CmdletBinding()]param([Parameter(Mandatory)][object]$Owner)
    $context=$script:SupportToolsGraphAuthenticationContext
    if(-not $context -or $context.Done -or -not [object]::ReferenceEquals($Owner,$context.Owner)){return $false}
    if(-not $Owner.Dispatcher.CheckAccess()){throw 'Cancel Microsoft sign-in on the owning UI dispatcher.'}
    Request-SupportToolsGraphAuthenticationCancellation -Context $context -CloseOwner
    return $true
}

function Test-SupportToolsGraphSignInActive {
    [CmdletBinding()]param([Parameter(Mandatory)][object]$Owner)
    $context=$script:SupportToolsGraphAuthenticationContext
    return [bool]($context -and -not $context.Done -and [object]::ReferenceEquals($Owner,$context.Owner))
}

function Invoke-SupportToolsGraphSignIn {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Owner,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string[]]$Scopes,
        [Parameter(Mandatory)][string]$GraphModulePath,
        [switch]$PreserveOwnerContent,
        # Skip the cached-session check on the UI thread: it loads the Graph module there
        # (~3-5 s frozen window). The background worker reuses a cached session by itself.
        [switch]$BackgroundOnly)
    if(-not $Owner.Dispatcher.CheckAccess()){throw 'Start Microsoft sign-in on the owning UI dispatcher.'}
    if(-not $Owner.IsVisible){throw [OperationCanceledException]::new('The tool was closed before Microsoft sign-in.')}
    if($script:SupportToolsGraphAuthenticationContext){throw 'A Microsoft sign-in is already in progress.'}
    if(-not $BackgroundOnly){
        $graph=Get-SupportToolsGraphContext
        if($graph -and $graph.Account -and @($Scopes|Where-Object{@($graph.Scopes) -inotcontains $_}).Count -eq 0){return $graph}
    }

    $context=@{Owner=$Owner; Frame=(New-Object Windows.Threading.DispatcherFrame); State=@{Operation=$null}; Lease=$null; HostState=$null;
        Result=$null; Failure=$null; Done=$false; CancelRequested=$false; CloseRequested=$false; RefocusRequested=$false; Scopes=@($Scopes)}
    $script:SupportToolsGraphAuthenticationContext=$context
    $wasTopmost=$Owner.Topmost
    $content=$Owner.Content
    $contentWasEnabled=if(-not $PreserveOwnerContent -and $content -is [Windows.UIElement]){$content.IsEnabled}else{$null}
    $update=${function:Update-SupportToolsGraphAuthenticationFocus}; $cancel=${function:Request-SupportToolsGraphAuthenticationCancellation}
    $closing=[ComponentModel.CancelEventHandler]({
        param($sender,$event)
        if(-not $context.Done){$event.Cancel=$true; & $cancel -Context $context -CloseOwner}
    }.GetNewClosure())
    $activated=[EventHandler]({param($sender,$event) if(-not $context.Done){$context.RefocusRequested=$true}}.GetNewClosure())
    $escape=[Windows.Input.KeyEventHandler]({param($sender,$event) if(-not $context.Done -and $event.Key -eq [Windows.Input.Key]::Escape){& $cancel -Context $context; $event.Handled=$true}}.GetNewClosure())
    $timer=New-Object Windows.Threading.DispatcherTimer
    $timer.Interval=[TimeSpan]::FromMilliseconds(75)
    $tick=[EventHandler]({
        if($context.Done){return}
        try {
            & $update -Context $context
            if($context.CancelRequested -and $context.Lease -and $context.Lease.IsReleased){$context.Done=$true; $context.Frame.Continue=$false}
        }
        catch{$context.Failure=$_.Exception; & $cancel -Context $context}
    }.GetNewClosure())
    $timer.Add_Tick($tick)
    $Owner.Add_Activated($activated); $Owner.Add_PreviewKeyDown($escape); $Owner.Add_Closing($closing)
    try {
        $Owner.Topmost=$false
        if($null -ne $contentWasEnabled){$content.IsEnabled=$false}
        $context.HostState=Get-SupportToolsGraphAuthenticationHostState
        $request=@{Scopes=@($Scopes); GraphModulePath=$GraphModulePath}
        $operation=Start-SupportToolsBackgroundRead -Dispatcher $Owner.Dispatcher -State $context.State -Worker ${function:Invoke-SupportToolsGraphAuthenticationWorker} -Arguments @($request) -Context $context `
            -OnSuccess {
                param($Results,$Context)
                if($Results.Count -ne 1 -or -not $Results[0].Account -or @($Context.Scopes|Where-Object{@($Results[0].Scopes) -inotcontains $_}).Count -gt 0){throw 'Microsoft sign-in did not return an account with all required permissions.'}
                $Context.Result=$Results[0]
            } `
            -OnError {param($Failure,$Context) if(Test-SupportToolsGraphAuthenticationCancellation -Failure $Failure){$Context.CancelRequested=$true}else{$Context.Failure=$Failure.Exception}} `
            -OnFinished {param($Context) $Context.Done=$true; $Context.Frame.Continue=$false}
        $context.Lease=$operation.Lease
        $timer.Start()
        [Windows.Threading.Dispatcher]::PushFrame($context.Frame)
        if($context.Failure){throw $context.Failure}
        if($context.CancelRequested){throw [OperationCanceledException]::new('Microsoft sign-in cancelled. No device search was continued.')}
        if(-not $context.Result){throw 'Microsoft sign-in completed without a usable context.'}
        return $context.Result
    }
    finally {
        $timer.Stop(); $timer.Remove_Tick($tick)
        $Owner.Remove_Activated($activated); $Owner.Remove_PreviewKeyDown($escape); $Owner.Remove_Closing($closing)
        $script:SupportToolsGraphAuthenticationContext=$null
        $Owner.Topmost=$wasTopmost
        if($null -ne $contentWasEnabled){$content.IsEnabled=$contentWasEnabled}
        if($context.CloseRequested){
            $close={[void]$Owner.Close()}.GetNewClosure()
            $null=$Owner.Dispatcher.BeginInvoke([Action]$close,[Windows.Threading.DispatcherPriority]::Background)
        }
        elseif($Owner.IsVisible){$null=$Owner.Activate()}
    }
}

Export-ModuleMember -Function Invoke-SupportToolsGraphSignIn,Request-SupportToolsGraphSignInClose,Test-SupportToolsGraphSignInActive
