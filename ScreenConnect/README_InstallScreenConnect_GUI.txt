EssilorLuxottica Support Tools - Install ScreenConnect
================================================

Purpose
-------
InstallScreenConnect_GUI.ps1 remotely deploys the EssilorLuxottica ScreenConnect / ConnectWise Control clients to Windows computers.

The tool supports:
- Hybrid Active Directory devices.
- Full Intune / Entra devices.
- AD LAPS password retrieval through AD2 or AD3.
- Manual Intune / Entra LAPS entry with a direct Entra LAPS page button.
- APP, WEB, or BOTH installation modes.
- C$ administrative-share copy with PowerShell Remoting fallback.
- TrustedHosts and endpoint remote-access preparation commands.

Files
-----
- InstallScreenConnect_GUI.ps1
- ScreenConnect.ClientSetup.APP.exe
- ScreenConnect.ClientSetup.WEB.exe
- EntraLapsBrowserChoice.txt, created after a browser preference is saved.

The two installers must remain in the same folder as the PowerShell script.
Both installers are checked for a valid Authenticode signature before deployment.

Startup
-------
The interface opens normally without automatic elevation, matching production.
Target LocalAdmin/LAPS credentials and remote permissions remain required.

Active Directory and Microsoft Graph modules are loaded only when they are needed. This keeps the initial window startup responsive.

Device Search
-------------
1. Enter the computer name.
2. Select APP, WEB, or BOTH.
3. Click SEARCH.
4. The tool searches Active Directory ELCORP first.
5. If the device is not found in AD, the tool searches Intune / Entra through Microsoft Graph.
6. For Intune / Entra devices, device type is read from Entra groups or Intune managed-device details when available.

Hybrid / AD Devices
-------------------
The tool:
1. Identifies the AD tier.
2. Uses the cached AD2 or AD3 session, or requests the appropriate credential.
3. Retrieves the LocalAdmin password from AD LAPS.
4. Uses <computer>\LocalAdmin for remote deployment.

Full Intune / Entra Devices
---------------------------
The tool:
1. Finds the device through Microsoft Graph.
2. Displays the device, Entra object IDs, and Intune managed-device details when available.
3. Opens the Entra LAPS recovery page when requested.
4. Asks the technician to paste the LocalAdmin LAPS password.
5. Uses <computer>\LocalAdmin for remote deployment.

Graph Permissions
-----------------
- Device.Read.All is required for Entra device lookup.
- DeviceManagementManagedDevices.Read.All is used as an optional fallback to read Intune device category, manufacturer, model, and serial number.
- Both permissions are requested together through the shared Graph helper.
  Existing context scopes and the SDK CurrentUser cache are reused.

Session Controls
----------------
- CLEAR AD CREDS clears AD credentials only, retaining the Azure session.
- AZURE LOGOUT explicitly disconnects Graph and clears its shared sign-in cache.
  Other tools may need to sign in again; already-open processes may retain context.
  Failures are logged and displayed. This does not sign out of Microsoft 365.
- MFA frequency and token renewal remain controlled by Microsoft Entra policy.

Installation Modes
------------------
- APP: deploys ScreenConnect.ClientSetup.APP.exe.
- WEB: deploys ScreenConnect.ClientSetup.WEB.exe.
- BOTH: deploys APP first and WEB second.

Remote Installation
-------------------
The normal workflow is:
1. Validate the LocalAdmin credential when possible.
2. Connect to the target C$ administrative share.
3. Copy the selected installer files to:
   C:\ProgramData\EssilorLuxotticaSupportTools\ScreenConnect
4. Execute the installers silently with /quiet through PowerShell Remoting.
5. Accept exit code 0 or 3010.
6. Wait for client registration.
7. Report detected ScreenConnect services and installation folders.

If administrative-share deployment fails, the tool tries a full PowerShell Remoting path that creates the staging directory and copies the payload through the PSSession.

Remote Access Commands
----------------------
COPY TRUSTEDHOSTS FIX:
- Runs on the administrator computer.
- Adds the selected target to the local WinRM TrustedHosts list.

COPY CW REPAIR:
- Runs on the target endpoint through ConnectWise.
- Enables LocalAccountTokenFilterPolicy.
- Starts LanmanServer and WinRM.
- Enables PowerShell Remoting and related firewall groups.
- Verifies C$, WinRM, and WSMan.

The repair command is not a ScreenConnect installation fallback. A computer without ScreenConnect requires another way to run that preparation command.

Validation
----------
Installation success is checked using:
- Installer exit codes.
- Services whose names identify ScreenConnect or ConnectWise Control clients.
- ScreenConnect Client folders under Program Files or Program Files (x86).

Troubleshooting
---------------
Access is denied:
- Windows Remote UAC filtering or administrative-share policy may be blocking LocalAdmin.
- Run COPY CW REPAIR on the target endpoint through ConnectWise, then retry.

TrustedHosts or error 0x8009030e:
- Run COPY TRUSTEDHOSTS FIX as Administrator on the computer running this tool.
- Retry the installation.

Device not found in AD:
- Sign in with ADM AZURE LOGIN and search again.

Installer missing or invalid signature:
- Replace the installer with the approved EssilorLuxottica deployment package.
- Do not bypass signature validation.

Backup
------
The pre-modernization script is retained as:
- InstallScreenConnect_GUI.ps1.bak-20260625-legacy
