# EssilorLuxottica Support Tools

Windows PowerShell 5.1 administrative-support tools and WPF dashboard for EssilorLuxottica IT operations.

Versioned releases include a visible version strip and COPY VERSION on every main window. Use UPDATES on the dashboard for company-folder updates. Printer and vendor payloads are downloaded separately when needed. See [release and recovery instructions](README_Updates.md).

## Scope and safety

This folder is the production installation of the EssilorLuxottica Support Tools. Do not change production tasks, AD, endpoints, Graph configuration, or email settings without an explicitly approved operational gate.

The tools may access Active Directory, Microsoft Graph, LAPS, WinRM, printers, and endpoint-management services. Never commit passwords, tokens, private keys, logs, exports, runtime state, or real user/device data.

## Requirements

- 64-bit Windows PowerShell 5.1
- WPF and Windows Forms assemblies
- ActiveDirectory PowerShell module for AD operations
- Microsoft Graph PowerShell modules for Entra/Intune lookups
- Appropriate operator permissions for the selected tool
- Network access to the required corporate services

Use the dashboard **DIAGNOSTICS** button for read-only checks of PowerShell, module availability, tool files, the AD Lockout Monitor task, and Agent health.

## Dashboard

Launch `Launch-Dashboard.vbs` or run:

```powershell
.\Start-dashboard.ps1
```

The dashboard is a WPF launcher for:

- AD Tools
- LAPS Lookup
- AD Lockout Monitor
- Remove Apps
- ScreenConnect
- GlobalProtect Portal
- Printer Management
- Network Drives (ScreenConnect command generator for listing and selected P:/T:/custom mapping actions)
- Labzilla
- Employee Portal

The launcher starts child tools in separate PowerShell processes. Each tool keeps its own confirmations and operational safeguards.

## Azure / Microsoft Graph sessions

The seven Graph-enabled tools use the same authentication helper and the Microsoft Graph SDK's `CurrentUser` token cache. A sufficient context is reused without reconnecting. The SDK can reuse its cached sign-in across tool processes for the same Windows user, subject to Microsoft Entra policy.

- Deployment tools and Printer Management request `Device.Read.All` and `DeviceManagementManagedDevices.Read.All` together, including the permission used for their Intune fallback, rather than starting a second authentication step during the lookup.
- LAPS Lookup requests only `Device.Read.All`; it does not need the managed-device permission.
- Adding required permissions retains existing context scopes, avoiding alternating permission requests between tools.
- **CLEAR AD CREDS** clears only the in-memory AD credentials. It does not disconnect Azure.
- **AZURE LOGOUT** explicitly disconnects Microsoft Graph and clears its shared current-user sign-in cache. Other tools may need to sign in again; processes already open can retain their own active context. This is not a tenant-wide session revocation or a sign-out from Microsoft 365.
- Tools do not force a WAM/broker setting, a login timer, or a five-day exemption. Existing SDK options are left unchanged. Microsoft Entra Conditional Access, MFA, consent, revocation, and token renewal rules still apply. The tools do not write their own token files; token caching is managed by the SDK.

Offline regression tests (no real authentication or Graph requests):

```powershell
powershell.exe -NoProfile -STA -File .\Tests\Invoke-GraphSessionTests.ps1
powershell.exe -NoProfile -STA -File .\Tests\Invoke-ToolStartupTests.ps1
```

## Repository structure

- `Core\` - shared paths, logging, errors, AD/LAPS, Graph, credentials, and diagnostics helpers.
- `ADLockoutMonitor\` - WPF console, read-only monitoring Agent, persistence, notifications, and tests.
- `ADTools\`, `LAPSLookup\`, `RemoveApps\`, `GlobalProtect\`, `ScreenConnect\`, `Labzilla\`, `EmployeePortal\` - focused support tools.
- `PrinterManagement\` - printer inventory, driver catalog, remoting, and management UI.
- `NetworkDrives\` - standalone ScreenConnect command generator for the console user's saved network drive inventory and confirmed, selected mapping actions. The dashboard never executes the generated remote commands; operators paste them manually into ScreenConnect.
- `.agents\skills\` - repeatable project workflows.

Generated output, local runtime state, driver packages, third-party binaries, backups, CSV exports, logs, and shortcuts are excluded by `.gitignore`.

## Development workflow

1. Start from an up-to-date `main`.
2. Create a focused branch such as `modernize/<scope>`.
3. Make the smallest bounded change.
4. Run the PowerShell parser and relevant deterministic/failure-path tests.
5. Open a Pull Request to `main`.
6. Do not merge changes that have not been reviewed and validated.

Useful validation commands:

```powershell
$root = 'C:\APPS\EssilorLuxottica Support Tools'
$files = Get-ChildItem $root -Recurse -File -Include *.ps1,*.psm1
foreach ($file in $files) {
    $tokens = $null
    $errors = $null
    [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors) | Out-Null
    $errors
}

& "$root\ADLockoutMonitor\Tests\Invoke-ADLockoutMonitorTests.ps1"
```

## Printer Management connection diagnostics

**ADM AZURE LOGIN** and automatic Intune/Entra discovery run authentication in the background and bring the new Microsoft sign-in popup forward automatically. The PowerShell console retains its existing visibility, and no additional sign-in dialog/button is shown. Focus is limited to new visible popups owned by the SDK's console/terminal host; returning to Printer Management recovers its active sign-in popup without continually taking focus from other apps. Cancel in the Microsoft form, or press Escape in Printer Management. Closing the module requests cancellation and waits for cleanup before closing. A sufficient cached session is reused without another prompt. The existing broker configuration, lookup scopes and current-user SDK cache are preserved.

If Microsoft requests full sign-in again, the activity log now brackets the sign-in/cache check and each Entra device, group and Intune read. Record the last stage visible when the second prompt opens; these messages contain no account, token or authentication-record data. A repeated provider prompt is still under investigation; offline session tests do not establish its cause or confirm a real-provider fix.

**AZURE LOGOUT** ignores requests while another action/sign-in is busy and verifies that an active Graph context was removed. Clicking again, or clicking in a window with no active Graph context, gives a neutral footer without an error dialog. In that case, saved Microsoft sign-in may still be reused: an absent process session does not prove SDK cache removal. Real logout/cache errors remain errors, and the displayed connection state is refreshed when possible. Validate offline with `powershell.exe -NoProfile -STA -File 'C:\APPS\EssilorLuxottica Support Tools\Tests\Invoke-PrinterLogoutTests.ps1'`.

Printer inventory preserves USB, WSD, virtual, file and other non-IP printers. Ports without `PrinterHostAddress`, or printers whose port is not returned, display an empty IP instead of failing the whole inventory. Local Mode reads the computer running Printer Management directly; LAPS, WinRM and remote CIM are skipped. **COPY TRUSTEDHOSTS FIX** and **COPY CW REPAIR** apply to remote access and remain disabled for local targets, with explanatory tooltips available while disabled. They do not repair missing printer-port metadata. Validate offline with `powershell.exe -NoProfile -STA -File 'C:\APPS\EssilorLuxottica Support Tools\Tests\Invoke-PrinterInventoryPortsTests.ps1'`.

After loading a remote inventory, **RESTART SPOOLER** confirms the target and possible interruption of active jobs. The restart and existing Windows Settings closure run in the background through WinRM. Success requires the final Spooler state to be Running. Conflicting actions and normal window closure remain blocked until result handling completes. A failed response can leave the restart outcome unconfirmed; check the target service before retrying.

Select a TCP/IP printer and use **TEST PRINTER** beside the inventory actions. This read-only test runs from the target computer through WinRM, or directly in Local Mode. It rereads the selected printer/port/IP and uses the configured RAW port number or LPR TCP 515. Unsupported metadata is reported without guessing a port. It also reports Spooler state, printer status and job count independently. No job document or user information is returned. TCP success confirms a connection only; it does not prove physical printing. Closing during this read cancels the diagnostic and releases its session.

Right-click an installed-printer row to select that printer and open **Open Queue**, **Print Test Page**, **Test Printer**, **Update IP / Port**, **Remove Printer** and **Details**. The menu reuses the same handlers and confirmations as the buttons. TCP/IP and write-privilege guards still apply. Empty grid/header space does not act on a previous selection; busy operations prevent changing the menu target. Keyboard context-menu access uses the selected printer.

**OPEN QUEUE**, beside the inventory actions, opens the selected printer's queue in a modal window. Queue reads run in the background through WinRM or Local Mode. The window shows job IDs, status, submission time, pages and size; document/user names are not returned. Up to 500 jobs are displayed, with truncation disclosed. **CANCEL SELECTED JOBS** confirms only the captured selected IDs and rechecks an opaque stable fingerprint before each cancellation, protecting against reused job IDs. Missing jobs, partial changes, unconfirmed cancellation and unattempted jobs are distinguished. **PRINT TEST PAGE** asks before submitting a real Windows test page; accepted submission does not verify physical printing. These write actions use the current authorized write channel and require local elevation in Local Mode. Closing a queue read cancels it; closing a submitted queue change stays blocked until its result is handled. Successful changes refresh the queue.

The **Logs** tab includes filtered operation history saved for the current Windows user under `%LOCALAPPDATA%\EssilorLuxotticaSupportTools\PrinterManagement\OperationHistory.json`. It retains the latest 1,000 operations, with a 1 MiB file limit, and stores only timestamp, operation, target, printer and outcome. It does not store credentials, job content, raw logs or exceptions. Corrupt/oversized files are preserved and reported; history failure does not undo a verified operation. **CLEAR LOG** clears current activity only. **EXPORT HISTORY** exports the currently filtered history; **EXPORT LOGS** saves current activity as text with explicit secret assignments redacted. **EXPORT INVENTORY** is in the Installed Printers header. Each export asks where to save and confirms overwrites; CSV fields are protected against spreadsheet formulas.

Offline regression tests (all endpoint/service commands are fixtures; the only real TCP connection is loopback and sends no print data):

```powershell
powershell.exe -NoProfile -STA -File 'C:\APPS\EssilorLuxottica Support Tools\Tests\Invoke-PrinterDiagnosticsTests.ps1'
powershell.exe -NoProfile -STA -File 'C:\APPS\EssilorLuxottica Support Tools\Tests\Invoke-PrinterContextMenuTests.ps1'
powershell.exe -NoProfile -STA -File 'C:\APPS\EssilorLuxottica Support Tools\Tests\Invoke-PrinterCompletionTests.ps1'
powershell.exe -NoProfile -STA -File 'C:\APPS\EssilorLuxottica Support Tools\Tests\Invoke-PrinterAuthenticationTests.ps1'
```

## AD Lockout Monitor

The Agent is a per-user scheduled task and writes mutable state under the operator's local application data. The Console reads health, active lockouts, history, rules, and notification state.

The Agent does not investigate endpoints or claim a lockout source. Optional account unlock is opt-in, operator-initiated, and independently re-verified against the PDC.

Read the [Lockout Monitor README](./ADLockoutMonitor/README.md) and [runbook](./ADLockoutMonitor/Docs/Runbook.md) before operating this component.

## GitHub

The private repository is [EMU-Riverside-Opticalab/EssilorLuxottica-Support-Tools](https://github.com/EMU-Riverside-Opticalab/EssilorLuxottica-Support-Tools).

The modernization backlog is tracked in the [Support Tools Modernization project](https://github.com/orgs/EMU-Riverside-Opticalab/projects/1).
