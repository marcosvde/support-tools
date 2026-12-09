Support Tools startup diagnostic

1. Extract both files together. Place them beside Start-dashboard.ps1 for automatic folder selection, or keep them elsewhere and enter the installation folder when asked.
2. Open Diagnose-Startup.cmd from a normal Windows session.
3. Record the visible error and execution-policy details. If Windows blocks the diagnostic script itself, the PowerShell window remains open with the policy error.

The launcher uses x64 Windows PowerShell 5.1 and keeps the console open. The script reads local runtime/policy/signature/download-zone information and opens the existing dashboard. It does not change execution policy, unblock files, install modules, request elevation, authenticate to corporate services, or execute administrative module actions. Startup may create the dashboard's existing local installation lock file.

If the dashboard opens successfully, close it to see the completed diagnostic. Type exit to close the remaining PowerShell window.
