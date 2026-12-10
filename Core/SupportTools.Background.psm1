#requires -Version 5.1
Set-StrictMode -Version 2.0

# Only native code runs on the cleanup thread. PowerShell callbacks belong to
# the owning WPF dispatcher, never to a ThreadPool thread without a runspace.
# Compiled on the first read, not when the module is imported: the compile costs several hundred
# milliseconds, and a window should not wait for it before it is on screen.
function Initialize-SupportToolsBackgroundLease {
  if (-not ('SupportTools.BackgroundReadLease' -as [type])) {
    Add-Type -ErrorAction Stop -ReferencedAssemblies @([System.Management.Automation.PowerShell].Assembly.Location, 'System.dll', 'System.Core.dll') -TypeDefinition @'
using System;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Threading;

namespace SupportTools {
    public sealed class BackgroundReadLease {
        private PowerShell shell;
        private Runspace runspace;
        private IAsyncResult invocation;
        private int claimed;
        private int released;
        public bool IsCompleted { get { return invocation != null && invocation.IsCompleted; } }
        public bool IsReleased { get { return Interlocked.CompareExchange(ref released, 0, 0) == 1; } }

        public BackgroundReadLease(string script, object[] arguments) {
            try {
                runspace = RunspaceFactory.CreateRunspace();
                runspace.ApartmentState = ApartmentState.STA;
                runspace.ThreadOptions = PSThreadOptions.ReuseThread;
                runspace.Open();
                shell = PowerShell.Create();
                shell.Runspace = runspace;
                shell.AddScript(script);
                foreach (object argument in arguments) shell.AddArgument(argument);
                invocation = shell.BeginInvoke();
            } catch { Release(); throw; }
        }

        public PSDataCollection<PSObject> Complete() {
            if (!IsCompleted) throw new InvalidOperationException("The read is still running.");
            if (Interlocked.CompareExchange(ref claimed, 1, 0) != 0)
                throw new InvalidOperationException("The read was already completed or cancelled.");
            try { return shell.EndInvoke(invocation); }
            finally { Release(); }
        }

        public void Cancel() {
            if (Interlocked.CompareExchange(ref claimed, 1, 0) != 0) return;
            ThreadPool.QueueUserWorkItem(delegate(object unused) {
                // Stop can wait for native I/O. Never wait for it on the UI thread.
                try { shell.Stop(); } catch { }
                try { shell.EndInvoke(invocation); } catch { }
                finally { Release(); }
            });
        }

        private void Release() {
            try { if (shell != null) shell.Dispose(); }
            finally {
                try { if (runspace != null) runspace.Dispose(); }
                finally {
                    shell = null;
                    runspace = null;
                    invocation = null;
                    Interlocked.Exchange(ref released, 1);
                }
            }
        }
    }
}
'@
  }
}

function Start-SupportToolsBackgroundRead {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Windows.Threading.Dispatcher]$Dispatcher,
        [Parameter(Mandatory)][hashtable]$State,
        [Parameter(Mandatory)][scriptblock]$Worker,
        [object[]]$Arguments = @(),
        [AllowNull()][object]$Context,
        [Parameter(Mandatory)][scriptblock]$OnSuccess,
        [Parameter(Mandatory)][scriptblock]$OnError,
        [scriptblock]$OnProgress,
        [scriptblock]$OnFinished
    )
    if (-not $Dispatcher.CheckAccess()) { throw 'Start the read on the owning UI dispatcher.' }
    if ($State.Operation) { throw 'A read is already running.' }

    Initialize-SupportToolsBackgroundLease
    $queue = New-Object 'System.Collections.Concurrent.ConcurrentQueue[object]'
    # Preserve the empty queue as one argument; PowerShell enumerates collections.
    $lease = [SupportTools.BackgroundReadLease]::new($Worker.ToString(), [object[]](@($Arguments) + ,$queue))
    $operation = [pscustomobject]@{
        Lease = $lease; Queue = $queue; Context = $Context; Cancelled = $false
        OnSuccess = $OnSuccess; OnError = $OnError; OnProgress = $OnProgress; OnFinished = $OnFinished
        Timer = $null; Tick = $null; Dispatcher = $Dispatcher
    }
    try {
        $timer = New-Object System.Windows.Threading.DispatcherTimer -ArgumentList @([System.Windows.Threading.DispatcherPriority]::Background, $Dispatcher)
        $timer.Interval = [TimeSpan]::FromMilliseconds(75)
        $operation.Timer = $timer
        $tick = [EventHandler]{
            if ($operation.Cancelled) { return }
            try {
                # Limit each tick so a verbose worker cannot monopolize the dispatcher.
                $entry = $null
                for ($i = 0; $i -lt 100 -and $operation.Queue.TryDequeue([ref]$entry); $i++) {
                    if ($operation.OnProgress) { & $operation.OnProgress $entry $operation.Context | Out-Null }
                    if ($operation.Cancelled) { return }
                }
                if (-not $operation.Lease.IsCompleted -or -not $operation.Queue.IsEmpty) { return }
                $timer.Stop()
                $timer.Remove_Tick($operation.Tick)
                try {
                    $results = @($operation.Lease.Complete())
                    & $operation.OnSuccess $results $operation.Context | Out-Null
                }
                catch {
                    if (-not $operation.Cancelled -and $operation.OnError) { & $operation.OnError $_ $operation.Context | Out-Null }
                }
                finally {
                    if ($State.Operation -eq $operation) { $State.Operation = $null }
                    if (-not $operation.Cancelled -and $operation.OnFinished) { & $operation.OnFinished $operation.Context | Out-Null }
                    $operation.Context = $null
                    $operation.OnSuccess = $null; $operation.OnError = $null
                    $operation.OnProgress = $null; $operation.OnFinished = $null
                }
            }
            catch {
                # A progress/UI callback failure also releases the worker.
                $finished = $operation.OnFinished
                $context = $operation.Context
                try { if ($operation.OnError) { & $operation.OnError $_ $operation.Context | Out-Null } }
                finally {
                    $wasCancelled = $operation.Cancelled
                    Stop-SupportToolsBackgroundRead -State $State
                    if ($finished -and -not $wasCancelled) { & $finished $context | Out-Null }
                }
            }
        }.GetNewClosure()
        $operation.Tick = $tick
        $timer.Add_Tick($tick)
        $State.Operation = $operation
        $timer.Start()
        return $operation
    }
    catch {
        $lease.Cancel()
        if ($operation.Timer) { $operation.Timer.Stop() }
        if ($State.Operation -eq $operation) { $State.Operation = $null }
        throw
    }
}

function Stop-SupportToolsBackgroundRead {
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$State)
    $operation = $State.Operation
    if (-not $operation) { return }
    if (-not $operation.Dispatcher.CheckAccess()) { throw 'Cancel the read on the owning UI dispatcher.' }
    $operation.Cancelled = $true
    $operation.Timer.Stop()
    $operation.Timer.Remove_Tick($operation.Tick)
    $State.Operation = $null
    $operation.Context = $null
    $operation.OnSuccess = $null; $operation.OnError = $null
    $operation.OnProgress = $null; $operation.OnFinished = $null
    $operation.Lease.Cancel()
}

Export-ModuleMember -Function Start-SupportToolsBackgroundRead, Stop-SupportToolsBackgroundRead
