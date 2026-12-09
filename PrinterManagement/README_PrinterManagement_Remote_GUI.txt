EssilorLuxottica Support Tools - Printer Management
===========================================

Purpose
-------
PrinterManagement_Remote_GUI.ps1 manages printer inventory and printer actions on EssilorLuxottica Windows computers.

The tool supports:
- Printer catalog review.
- Remote printer inventory.
- Remote TCP/IP port update.
- Remote printer removal.
- Test-page printing with a selected signed-in user's preferences.
- Per-user output-bin preferences when supported by the installed driver.
- Remote Print Spooler restart and Windows printer-settings refresh.
- Add Printer from the approved printer/driver catalog.
- ConnectWise fallback commands when WinRM, SMB admin share, LAPS, or firewall policy blocks direct remote actions.

Main Files
----------
- PrinterManagement_Remote_GUI.ps1
- PrinterManagement.UserPrinting.ps1
- SupportTools.PrinterUserPrinting.psm1
- SupportTools.PrinterUserNative.cs
- Build-PrinterManagementData.py
- Build-RuntimeDriverPackages.ps1
- Build-DriverZips.ps1
- Data\PrinterCatalog.csv
- Data\DriverCatalog.draft.json
- Data\DriverCatalog.review.csv

Required Data Files
-------------------
The GUI requires these files at startup:
- Data\PrinterCatalog.csv
- Data\DriverCatalog.draft.json
- Data\DriverCatalog.review.csv

The GUI also stores the preferred Entra LAPS browser in:
- Data\EntraLapsBrowserChoice.txt

Other Data Files
----------------
These files are reports or build outputs. They are useful for review and troubleshooting, but they are not required for daily GUI operation:
- Data\DriverInventory.csv
- Data\DriverMatchReport.csv
- Data\DriverMatchSummary.txt
- Data\MissingDriverInvestigation.csv
- Data\PrinterCatalog_Validation.txt
- Data\RuntimeFiltered_Report.csv
- Data\RuntimeLean_Report.csv
- Data\DriverCleanupManifest-*.csv

These reports are historical build snapshots. They may mention source packages that were later replaced or removed.
The active runtime authority is always:
- Data\PrinterCatalog.csv
- Data\DriverCatalog.draft.json
- Data\DriverCatalog.review.csv

Driver Package Locations
------------------------
Authoritative lean driver packages:
- C:\APPS\EssilorLuxottica Support Tools\CorePackages\Printer Drivers

Prebuilt ConnectWise ZIP files:
- C:\APPS\EssilorLuxottica Support Tools\CorePackages\Printer Driver Zips

There is no separate Runtime or Runtime Filtered source and no source-folder fallback.
Each package under Printer Drivers must contain the complete runtime files required by its catalog INF.

The ZIP file name must match the driver package folder name:
- <PackageFolder>.zip

Example:
- Brother MFC-7360N.zip

ConnectWise Add Printer Workflow
--------------------------------
1. Open Printer Management as Administrator.
2. Go to ConnectWise Fallback.
3. Click SELECT PRINTER FROM CATALOG.
4. Select the printer.
5. Click COPY DRIVER ZIP PATH.
6. Send that ZIP to the endpoint through ScreenConnect / ConnectWise Files.
7. Click COPY CW ADD PRINTER COMMAND.
8. Paste and run the command in ConnectWise Run Command on the target endpoint.

The command runs locally on the endpoint. It does not require WinRM, SMB admin share, or LAPS during execution.

ScreenConnect Files Location
----------------------------
When a ZIP is sent through ScreenConnect Files, it usually lands here on the endpoint:
- C:\Users\<user>\Documents\ScreenConnect\Files

The generated ConnectWise Add Printer command searches these locations under every user profile:
- Documents\ScreenConnect\Files
- Downloads
- Desktop
- Documents

If the ZIP is not found, the command prints the expected file name and the paths it searched.

ConnectWise Add Printer Result
------------------------------
The command performs these steps:
1. Finds the driver ZIP.
2. Extracts it to:
   - C:\ProgramData\EssilorLuxotticaSupportTools\PrinterManagement\Drivers
3. Verifies the INF path from DriverCatalog.draft.json.
4. Runs pnputil /add-driver /install.
5. Adds the printer driver if needed.
6. Creates the TCP/IP printer port if needed.
7. Adds the printer.
8. Prints the final result: printer name, driver, and port.

Driver Approval Rules
---------------------
Driver approval is tracked in:
- Data\DriverCatalog.review.csv

Approval values:
- Approved: intended for normal installation.
- TestRequired: allowed only for test installation / validation.
- Deferred: validation is postponed because the model currently exists only on printers marked Off.

Do not mark a driver Approved until it has been successfully tested.

Catalog Display
---------------
The Catalog tab opens filtered to Working printers.

The Printers summary card counts the current operational inventory only:
- Working
- Off

Recycled printers remain searchable in the Catalog tab, but they are not included in the top Printers total.

Use the Status filter to select:
- Working: active printers used for daily support.
- Off: retained inventory for offline or decommissioning review.
- Recycled: historical devices that were removed from active service.
- All: the complete printer inventory, including Working, Off, and Recycled.

Printers marked Off or Recycled remain in PrinterCatalog.csv and are not deleted from the master inventory.

Restart Print Spooler
---------------------
Remote Inventory / Printer Management includes:
- RESTART SPOOLER

The button becomes available after printer inventory is loaded successfully. It:
1. Restarts the target Print Spooler service with Force.
2. Closes SystemSettings when it is open.
3. Waits a few seconds.
4. Records the final Spooler status in the activity log.

Restarting the Spooler can interrupt print jobs currently in progress.

ConnectWise Fallback includes:
- COPY CW SPOOLER RESTART

This button copies a command for ConnectWise Run Command. It does not execute the action directly from Printer Management.

Remote Inventory / Management Workflow
--------------------------------------
1. Search for the target computer.
2. The tool searches Active Directory first, then Intune / Entra when needed.
3. For Intune / Entra devices, device type is read from Entra groups or Intune managed-device details when available.
4. AD devices retrieve AD LAPS automatically through AD2 or AD3.
5. Intune / Entra devices require the technician to paste the LocalAdmin LAPS password manually.
6. Load inventory.
7. Select a printer to update IP/port, remove, or review details.

Signed-in User Printing / Output Bin
-----------------------------------
After loading inventory, select the endpoint printer and click USER PRINTING,
or right-click its row and choose User Printing / Output Bin. PRINT TEST PAGE
in the printer queue also opens this workflow. TEST PRINTER remains the
connection diagnostic; it does not print a physical page.

1. Select the signed-in Windows user/session. A single active session is
   selected automatically. With multiple active sessions, choose explicitly.
2. Review Current output bin. These are this user's stored printing preferences.
3. PRINT TEST PAGE asks for confirmation and submits one custom test document
   as the selected user, with their complete driver DEVMODE. The returned job
   ID confirms Windows accepted submission; verify the job owner, physical
   page and output mailbox separately.
4. To change the preference, choose an output bin and click APPLY OUTPUT BIN.
   Confirm the user and before/after values. Only that user's printer default
   is saved (PRINTER_INFO_9); computer-wide defaults are not changed. The
   requested bin and other exposed preferences are verified after saving.
5. Reopen Windows Printing Preferences to inspect the result. An already-open
   preferences dialog or application may cache its previous settings.

The output list distinguishes three sources:
- Detected: a complete Printer-MIB output table is safely matched to the
  installed driver's choices. Only matched physical outputs and separate
  automatic options are shown. The live CARP0003 MS811 read confirmed five
  outputs: Standard Bin and Bin 1-4. Its driver advertises 14 choices.
- Technician-configured: when automatic evidence is unavailable or ambiguous,
  CONFIGURE OUTPUTS lets a technician select physically verified outputs from
  this printer's driver choices. Use Windows driver preferences/accessory
  configuration to identify the exact choice; a repeated label alone does not
  prove an accessory mapping. Search by label or driver identifier. Repeated
  friendly labels include identifiers so global-driver choices can be told apart.
  Saving this list changes local support metadata, not anyone's preference.
- Installed outputs not confirmed: the driver list remains available and is
  explicitly unconfirmed. Offline/unsupported/ambiguous data never implies
  that the printer has only one output. A driver without an editable feature
  is identified separately, even when its physical output count is known.

Discovery is bounded to the selected queue's configured unicast IP. It uses
SNMPv1 GET/GETNEXT only when SNMP is already enabled and a community is
configured on that port. It does not enable SNMP, change network/security
settings, guess communities or scan devices. The community is never logged,
returned or saved. Maximum discovery budget: 6 seconds; 64 physical outputs.
Exact/normalized matching is generic across brands; ambiguous matches remain
unconfirmed. Global drivers may advertise up to 256 choices in this workflow.
The live HP Universal queue advertises 91 choices; HP and Ricoh local queues
currently have SNMP disabled and therefore remain unconfirmed.

Technician configurations are stored under
%LOCALAPPDATA%\EssilorLuxotticaSupportTools\PrinterManagement\OutputConfigurations.json
on the support workstation, bound to printer address/connection, catalog or
endpoint identity, driver and its option set. Validity is 30 days, with a
maximum of 128 records. A hashed printer serial is checked when available.
Use REMOVE SAVED CONFIG to remove the current binding. Revalidate after
replacement or accessory changes, especially if device identity is unavailable.
These records are not shared catalog-wide settings or proof of live hardware.
Expired/changed records require revalidation. Printing and preference changes
recheck the output fingerprint captured when preferences were loaded.

Output-bin editing requires an exposed, unambiguous feature and a validated
preference round trip. Automatic detection cannot be guaranteed for every
catalog device before live validation of its firmware, driver and connection.
Applications can override the user's default. Drivers with no exposed
output-bin feature can still print a test using their current preferences.
Known virtual/file printers are excluded from automatic test-page submission.

Local use in the same ordinary user/session does not require administrator
elevation just to print or edit that user's defaults. Execution in another
session requires an authorized endpoint administrator. Remote use requires
working WinRM and the existing endpoint credential. An administrative remoting
connection submits a temporary Task Scheduler InteractiveToken task bound to
the selected SID/session with LUA privilege; the task performs the action as
that user. No user password is requested or stored, no token is extracted, and
there is no SYSTEM/LocalAdmin fallback or execution-policy override for this
workflow. Endpoint task/PowerShell/printing policy must allow the operation.

Requests capture and recheck the computer, printer, driver, port, user SID,
session and logon time. A changed/disconnected session or changed preference
requires reloading. Confirmed printing/preference writes run in the background
and protect closing until completion; closing a submitted operation is not a
rollback. Reads can be cancelled. A timeout/connection loss can leave an
operation unconfirmed: reload before retrying to avoid duplicate pages.

The temporary helper uses an administrator-owned request directory under
%ProgramData%\EssilorLuxotticaPrinterUserRequests. The selected user can read
the request/helper and write only the precreated bounded reply file. Raw
DEVMODE/PrintTicket data stays in memory and is not saved to request files,
history or logs. Temporary tasks and known request files are removed on exit;
cleanup failures are reported and may require authorized manual cleanup.

Offline validation (no printer writes, physical pages or real remote tasks):

    powershell.exe -NoProfile -STA -File 'C:\APPS\EssilorLuxottica Support Tools\Tests\Invoke-PrinterUserPrintingTests.ps1'

Installed-output mapping, configuration, protocol and UI validation:

    powershell.exe -NoProfile -STA -File 'C:\APPS\EssilorLuxottica Support Tools\Tests\Invoke-PrinterOutputBinTests.ps1'

This second suite includes a local UDP loopback SNMP simulator, not printer
traffic. -SkipLoopback runs the remaining checks where loopback is restricted.

The suite exercises the production preference/native/task orchestration and
actual WPF dispatcher/controls with endpoint mutation boundaries replaced.
Live local read-only validation confirmed CARP0003's saved Bin 3 and a validated
Bin 4 conversion preserving other exposed settings. Physical output and real
remote interactive-task execution still require operator validation.

Graph Permissions
-----------------
- Device.Read.All is required for Entra device lookup.
- DeviceManagementManagedDevices.Read.All is used as an optional fallback to read Intune device category, manufacturer, model, and serial number.
- Both permissions are requested together through the shared Graph helper.
  Existing context scopes and the SDK CurrentUser cache are reused.

Session Controls
----------------
- ADM AZURE LOGIN connects on demand; opening the tool does not sign in.
- CLEAR AD CREDS clears AD credentials only, retaining the Azure session.
- AZURE LOGOUT explicitly disconnects Graph and clears its shared sign-in cache.
  Other tools may need to sign in again; already-open processes may retain context.
  Failures are logged and displayed. This does not sign out of Microsoft 365.
- MFA frequency and token renewal remain controlled by Microsoft Entra policy.

Remote Access Notes
-------------------
Direct remote actions may use:
- Local mode, when the target is the local computer.
- WinRM / PowerShell Remoting.
- CIM / DCOM.
- Scheduled task / SYSTEM fallback for some remove actions.

If direct remote actions fail, use ConnectWise fallback commands.

TrustedHosts Fix
----------------
If WinRM reaches the endpoint but local-account authentication fails with a TrustedHosts or 0x8009030e message, use:
- COPY TRUSTEDHOSTS FIX

Run the copied command as Administrator on the admin computer where Printer Management is running.

ConnectWise Repair
------------------
If C$ admin share or remote write fails with Access is denied, use:
- COPY CW REPAIR

Run the copied command on the target endpoint through ConnectWise.

The repair command enables or verifies:
- LocalAccountTokenFilterPolicy = 1
- LanmanServer = Running
- WinRM = Running
- C$ share availability
- File and Printer Sharing firewall rules
- Windows Remote Management firewall rules
- Windows Management Instrumentation firewall rules

Maintenance Commands
--------------------
Validate the unified driver source against the active catalog:

    .\PrinterManagement\Build-RuntimeDriverPackages.ps1

Build or update prebuilt driver ZIP files:

    .\PrinterManagement\Build-DriverZips.ps1

Force rebuild all driver ZIP files:

    .\PrinterManagement\Build-DriverZips.ps1 -Force

Regenerate printer and driver catalog data:

    python .\PrinterManagement\Build-PrinterManagementData.py

Important Notes
---------------
- C$ diagnostics verify a bounded root directory read, including empty roots.
  They do not test write permissions or printer-change permissions. Failures
  report the connection/read stage, available native error code and error ID
  in Logs. A denied read does not identify its responsible ACL or policy.
- To compare the former root metadata check with the directory read using the
  same target credential, run this read-only command:

    .\PrinterManagement\Invoke-AdminShareDiagnostic.ps1 -ComputerName TARGET

  It prompts for the target account used by Printer Management. The optional
  -UseCurrentIdentity switch instead uses the caller's current identity.
  Credentials and directory entries are not included in its JSON output.
- FIND DEVICE, TEST REMOTE ACCESS, LOAD INVENTORY and REFRESH INVENTORY run
  directory/network queries in a separate Windows PowerShell runspace. The same
  activity indicator remains visible until the query completes. Credential
  acquisition and interactive sign-in remain on the interface.
- Discovery preserves AD-to-Entra fallback only after confirmed AD absence.
  A failed directory authentication can request one credential retry on the
  interface. Entra workers reuse the existing Graph account/tenant/read scopes
  after UI sign-in; they never open an interactive Graph login themselves.
- Target search, session changes, and printer changes are unavailable while
  a query is running. EXIT and the window close button cancel the pending
  read; cancelled or stale results are never applied to the interface. Native
  network calls may finish their timeout before background cleanup completes.
- REMOVE PRINTER and UPDATE IP / PORT run their confirmed changes in a separate
  Windows PowerShell runspace. The interface remains responsive; credentials
  and confirmation dialogs stay on the interface. The confirmed computer and
  printer inputs are captured before the dialogs and checked again before
  submission. Existing WinRM, removal-task and CIM fallback order is retained.
- Printer changes block conflicting actions and normal window closure from
  confirmation/sign-in until completion. EXIT is unavailable and attempting
  to close the window displays a waiting message in the footer. These writes
  are not cancelled by closing; a submitted change cannot be undone this way.
  Process termination or connection loss may leave the remote result unknown.
- Change progress disappears before the success/error dialog. A verified
  success refreshes the same computer's inventory after the dialog closes.
  A stale target never receives another computer's result or refresh. Failed
  responses after submission may represent partial changes: reload inventory
  before retrying or using a ConnectWise fallback. Cancelled confirmations and
  sign-in failures before submission do not send a printer change.
- Offline printer-change tests (no endpoint changes):

    powershell.exe -NoProfile -STA -File 'C:\APPS\EssilorLuxottica Support Tools\Tests\Invoke-PrinterWriteTests.ps1'

- ADD PRINTER FROM CATALOG prepares the selected driver package in a background
  runspace before the installation confirmation. Missing/incomplete packages
  and paths outside the selected package are blocked. Package metadata is
  rechecked in the installation worker after confirmation/sign-in; a changed
  package requires a new confirmation. This metadata signature is a staging
  cache key, not a certificate or proof of driver authenticity.
- INSTALL remains limited to Approved catalog entries. TEST INSTALL retains
  the existing test-only rules for TestRequired or missing review entries.
  Deferred/blocked entries cannot be installed through this workflow. Catalog
  approval is never updated automatically. Confirmation and credentials stay
  on the interface. Local installation requests normal Windows UAC approval
  after confirmation when the dashboard is not already elevated. Only the
  installer helper is elevated; the dashboard keeps the original user identity.
  Cancelling/denying approval sends no installation request. The helper checks
  the current local catalog, approval mode and package metadata again, and
  sends progress/results through a bounded pipe restricted to the current user
  and administrators, with both process identities verified. No administrator
  password is stored or passed by the dashboard. Execution policy is respected;
  a blocked helper requires the organization's approved script launch path.
- Installation runs in the background with stage text and the activity bar.
  Existing driver and valid staging-marker reuse are preserved. Cleanup is
  limited to the selected staging package; unsafe/reparse paths are rejected.
  The final printer name, driver and port are verified before success is shown.
  Progress disappears before the result dialog, and OK triggers an inventory
  refresh for the original computer. A refresh failure does not invalidate a
  verified installation; reload the inventory manually in that case.
- Catalog selection, preparation, confirmation/sign-in and installation retain
  pending-change ownership: duplicates/conflicting actions and normal closure
  are blocked until the workflow finishes. An installation failure can leave
  driver files, a driver or a port behind; closing is not rollback. Reload
  inventory before retrying. Explicit Entra sign-in rejection clears only the
  captured cached credential, without replacing or clearing a newer credential.
- Offline installation tests (all endpoint mutation commands are fixtures):

    powershell.exe -NoProfile -STA -File 'C:\APPS\EssilorLuxottica Support Tools\Tests\Invoke-PrinterInstallTests.ps1'

    powershell.exe -NoProfile -STA -File 'C:\APPS\EssilorLuxottica Support Tools\Tests\Invoke-PrinterLocalInstallTests.ps1'

- Open normally for discovery and inventory. AD lookup can request a domain read
  account. Local driver installation can request Windows UAC approval. Other
  privileged local printer changes still require an authorized elevated session;
  remote target credentials remain separate.
- Keep CorePackages driver folders outside PrinterManagement.
- Keep Data\DriverCatalog.review.csv under technician review control.
- Keep only package folders referenced by Data\DriverCatalog.draft.json in Printer Drivers and Printer Driver Zips.
- Do not delete Data report files unless you are intentionally cleaning historical build outputs.
- DriverCleanupManifest files record previous cleanup operations; the GUI does not load them.
- Review generated catalog changes before replacing manually validated driver mappings.
- If a ConnectWise command fails, copy the full output before retrying. The pnputil and INF messages are usually enough to identify the issue.
