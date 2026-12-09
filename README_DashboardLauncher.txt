EssilorLuxottica Support Tools - Dashboard Launcher
Author: Jonathan Cunha
Last Updated: 2026-09-21
---------------------------------------------

===============================
Launch-Dashboard.vbs - Overview
===============================

This VBScript file is responsible for launching the main dashboard interface (Start-dashboard.ps1) silently from a central server environment.

FEATURES:
---------
- Launches the PowerShell dashboard script without displaying the PowerShell console window.
- Can be executed by double-clicking the EssilorLuxottica Support Tools shortcut placed on the user's Desktop.
- Ensures that execution is clean and unobtrusive.

PATH:
-----
- The VBScript must be located in the same folder as Start-dashboard.ps1:
  C:\APPS\EssilorLuxottica Support Tools\Launch-Dashboard.vbs

- It runs the following internally:
  %SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -STA -WindowStyle Hidden -File "C:\APPS\EssilorLuxottica Support Tools\Start-dashboard.ps1"

USAGE:
------
- Used by IT admins to launch the dashboard tool via shortcut or directly from the file system.

=================================
Start-dashboard.ps1 - Overview
=================================

This script is the main entry point for the WPF dashboard interface that centralizes access to all supported tools.

- AD Tools
- LAPS Lookup
- AD Lockout Monitor
- Remove Apps
- ScreenConnect
- GlobalProtect Portal
- Printer Management
- Labzilla
- Employee Portal
- Network Drives (saved mapping inventory and confirmed P:/T:/custom mapping actions)

FEATURES:
---------
- Presents a WPF-based GUI with clickable buttons.
- Provides a clean and consistent interface for launching each supported tool.
- Automatically closes all related windows when "EXIT" is clicked.
- Includes a read-only Diagnostics action for PowerShell, module, tool-file, scheduled-task, and Agent-health checks.
- The new GlobalProtect Portal Switcher allows switching the VPN portal remotely from gp.essilor.com to vpn-corp2.essilorluxottica.com, without RDP access.

SAFE TO USE:
------------
This tool does not perform any destructive operation directly. Each sub-tool contains its own safeguards and confirmations.
Opening the dashboard and tools does not request automatic administrator
elevation, matching the established production launch behavior. Directory
authentication, target LocalAdmin/LAPS credentials, and permissions for
privileged operations remain separate and are requested when needed.
Launch from a normal Windows session; children inherit the launcher's context.

SHARED ENTRA SIGN-IN (2026-12-01):
--------------------------------
All seven tools that use Microsoft Graph now use
Core\SupportTools.GraphAuthentication.psm1 for interactive sign-in:
LAPS Lookup, Remove Apps, ScreenConnect, GlobalProtect Portal, Printer
Management, Install Labzilla and Employee Portal. AD Tools, AD Lockout Monitor
and Network Drives do not use Azure/Graph authentication.

Sign-in runs outside the UI dispatcher. New enabled SDK-owned login popups
are brought forward automatically while the PowerShell host stays hidden.
The tool's original window stacking is restored after sign-in. There is no
extra sign-in dialog or SHOW SIGN-IN button. Existing broker/browser settings,
current-user SDK cache and lookup permissions are preserved. A sufficient
session is reused; missing permissions use the same focused sign-in flow.

While signing in, conflicting actions are disabled. Printer Management keeps
its existing action guards and EXIT cancellation. Escape or closing the tool
requests asynchronous sign-in cancellation; close completes after the worker
releases its resources. Failed/cancelled sign-in does not continue the device
lookup. A changed search input is rejected before the Entra query resumes.

Offline validation (no real Microsoft login, endpoint query or modification):

  powershell.exe -NoProfile -STA -File 'C:\APPS\EssilorLuxottica Support Tools\Tests\Invoke-DashboardAuthenticationTests.ps1'
  powershell.exe -NoProfile -STA -File 'C:\APPS\EssilorLuxottica Support Tools\Tests\Invoke-PrinterAuthenticationTests.ps1'

For live verification, reopen the tool from the dashboard and search for a
known Entra-only device. Confirm the native login appears in front and the
lookup resumes after authentication. Repeat the lookup to check session reuse.
Validate cancellation and closing during sign-in. Administrative write actions
are not needed to validate this change.

==============================
Shortcut: EssilorLuxottica Support Tools
==============================

DESCRIPTION:
------------
This shortcut file is intended to be copied to the Desktop of authorized IT admins. When double-clicked, it triggers the Launch-Dashboard.vbs script and starts the centralized dashboard tool.

USAGE:
------
- Location: %USERPROFILE%\Desktop
- Target: WScript.exe "C:\APPS\EssilorLuxottica Support Tools\Launch-Dashboard.vbs"

SAFE TO USE:
------------
The shortcut does not perform any operation by itself. It simply launches the VBS script which in turn opens the dashboard interface in the background.

VERSION:
--------
EssilorLuxottica Support Tools dashboard with integrated launcher, diagnostics, and support-tool access.
