EssilorLuxottica Support Tools - Employee Portal
========================================

Purpose
-------
EmployeePortal_GUI.ps1 installs the local Employee Services portal on a target Windows computer.

The tool creates or updates:
- C:\APPS\Employee Portal.html
- C:\Users\Public\Desktop\Employee Portal.lnk

How It Works
------------
1. The technician enters a computer name and clicks SEARCH.
2. The tool searches Active Directory ELCORP first.
3. If the computer is not found in Active Directory, the tool searches Intune / Entra through Microsoft Graph.
   The Intune / Entra lookup shows device type from Entra groups or Intune managed-device details when available.
4. For T2 Active Directory devices, the tool retrieves the AD LAPS password using the AD2 credential.
5. For T3 Active Directory devices, the tool retrieves the AD LAPS password using the AD3 credential and uses the LocalAdminIndus account.
6. For Intune / Entra-only devices, the technician must paste the LocalAdmin password manually from the official Entra LAPS page.
   The password prompt includes an OPEN ENTRA LAPS PAGE button for the selected device.
7. The tool connects to the target computer admin share and copies the portal files.
8. If admin share access fails, the tool tries a PowerShell remoting fallback.
9. If remote access is blocked, the tool provides copy-ready repair commands for TrustedHosts and ConnectWise.

Credential Notes
----------------
- T2 devices use TARGETPC\LocalAdmin.
- T3 devices use TARGETPC\LocalAdminIndus.
- Intune / Entra devices currently use TARGETPC\LocalAdmin and require the password to be pasted manually.
- The Intune / Entra password dialog includes browser choices and an OPEN ENTRA LAPS PAGE button when the Entra device object ID is available.
- Browser preference is saved in EmployeePortal\EntraLapsBrowserChoice.txt.
- Passwords are not saved to files.
- Cached AD2 and AD3 credentials are reused only while the tool is open.
- ADM Azure / Microsoft Graph sign-in uses the CurrentUser Graph token cache,
  so the same Windows user can reuse the account across EssilorLuxottica tools
  while Microsoft Entra policy allows renewal.
- The shared helper requests Device.Read.All and
  DeviceManagementManagedDevices.Read.All together to avoid a second scope
  request during the lookup; existing context scopes are retained.
- CLEAR AD CREDS clears AD credentials only, retaining the Azure session.
- AZURE LOGOUT explicitly disconnects Graph and clears its shared sign-in cache.
  Other tools may need to sign in again; already-open processes may retain context.
  Failures are logged and displayed. This does not sign out of Microsoft 365.
- MFA frequency remains controlled by Microsoft Entra, not a local timer.

Requirements
------------
- Open normally; startup does not request elevation. Target credentials and
  privileged operations remain subject to their own permissions.
- The target computer must be online and reachable by name.
- The target computer must allow remote administration through SMB admin share or PowerShell remoting.
- The technician account must be authorized to read AD LAPS for the target tier.
- Microsoft Graph modules are required only for Intune / Entra lookup.
- Device.Read.All is required for Entra device lookup.
- DeviceManagementManagedDevices.Read.All is used as an optional fallback to read Intune device category, manufacturer, model, and serial number.

Main Buttons
------------
- SEARCH: Finds the target device in Active Directory first, then Intune / Entra.
- AD2 LOGIN: Caches the technician AD2 credential for T2 AD LAPS lookup.
- AD3 LOGIN: Caches the technician AD3 credential for T3 AD LAPS lookup.
- ADM AZURE LOGIN: Connects to Microsoft Graph for Intune / Entra lookup.
- COPY TRUSTEDHOSTS FIX: Copies a local admin-computer command that adds the target to WSMan TrustedHosts.
- COPY CW REPAIR: Copies a ConnectWise command that prepares the endpoint for remote administration.
- COPY CW INSTALL PORTAL: Copies a self-contained ConnectWise command that creates the portal HTML and shortcuts directly on the endpoint.
- INSTALL REMOTELY: Installs or updates the Employee Portal files through the administrative share or PowerShell remoting.

ConnectWise Direct Install
--------------------------
COPY CW INSTALL PORTAL is the preferred option when the technician is remote, connected through VPN, or cannot copy files to the target through SMB or WinRM.

The copied command:
1. Contains the current Employee Portal HTML as compressed Base64 data.
2. Recreates C:\APPS\Employee Portal.html locally on the endpoint.
3. Removes legacy Employee Portal shortcuts from C:\APPS and user desktops when they point to this portal.
4. Creates or replaces the single Public Desktop shortcut.

Run it through ConnectWise Run Command on the target endpoint. ConnectWise runs the command locally as SYSTEM, so no file transfer, admin share, WinRM, LAPS credential, or remote desktop session is required for this installation path.

The command is generated from the current Employee Portal.html file each time the button is clicked.

Known Remote Access Blockers
----------------------------
Remote installation can still be blocked by company policy even when the LocalAdmin password is correct.

Common blockers include:
- SMB / admin share blocked.
- WinRM blocked or not configured.
- Public network profile.
- TrustedHosts / Kerberos limitations for local accounts.
- LocalAccountTokenFilterPolicy missing or set to 0.
- Firewall or endpoint security policy.

Remote Access Preparation
-------------------------
If admin share access returns "Access is denied", do not assume the LAPS password is wrong.

The target computer may be blocking remote administration with Windows Remote UAC filtering. In that case, the target computer must be prepared locally through ConnectWise, running as SYSTEM or as an administrator.

Use COPY CW REPAIR and run the copied command on the target endpoint through ConnectWise.

The ConnectWise repair command enables or verifies:
- LocalAccountTokenFilterPolicy = 1
- LanmanServer = Running
- C$ share available
- WinRM available when policy allows it
- File and Printer Sharing firewall rules
- Windows Remote Management firewall rules
- Windows Management Instrumentation firewall rules

After the target is prepared, run this tool again.

TrustedHosts / Local Account WinRM
----------------------------------
If PowerShell remoting fails with an error like 0x8009030e, "specified logon session does not exist", "server identity could not be verified", or a TrustedHosts message, run the TrustedHosts fix on the admin computer.

Use COPY TRUSTEDHOSTS FIX, then run the copied command locally as Administrator on the computer where this tool is running.

This adds the selected target computer to:
- WSMan:\localhost\Client\TrustedHosts

Then run INSTALL REMOTELY again.

Some devices need both steps:
1. COPY TRUSTEDHOSTS FIX on the admin computer.
2. COPY CW REPAIR on the endpoint through ConnectWise.
3. Run INSTALL REMOTELY again.

If remote installation is still blocked after both steps, use ConnectWise or another approved local execution method.

Files
-----
- EmployeePortal_GUI.ps1
- Employee Portal.html
