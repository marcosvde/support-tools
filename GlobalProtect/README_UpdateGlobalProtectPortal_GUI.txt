EssilorLuxottica Support Tools - GlobalProtect Portal
===============================================

Purpose
-------
UpdateGlobalProtectPortal_GUI.ps1 remotely changes the GlobalProtect portal:

- Old portal: gp.essilor.com
- New portal: vpn-corp2.essilorluxottica.com

The tool updates the GlobalProtect registry configuration, closes the client UI, restarts the GlobalProtect service, and verifies the final result.

Supported Devices
-----------------
- Hybrid Active Directory devices.
- Full Intune / Entra devices.
- Laptops, desktops, and devices whose type cannot be identified.

Startup
-------
The interface opens normally without automatic elevation, matching production.
Target LocalAdmin/LAPS credentials and remote permissions remain required.

Active Directory and Microsoft Graph modules are loaded only when required. This keeps the initial interface startup responsive.

Device Search
-------------
1. Enter the computer name.
2. Click SEARCH.
3. The tool searches Active Directory ELCORP first.
4. If the device is not found in AD, the tool searches Intune / Entra through Microsoft Graph.
5. For Intune / Entra devices, device type is read from Entra groups or Intune managed-device details when available.

Hybrid / AD Credentials
-----------------------
The tool:
1. Identifies the AD tier.
2. Uses the cached AD2 or AD3 session, or requests the appropriate credential.
3. Retrieves the LocalAdmin password from AD LAPS.
4. Uses <computer>\LocalAdmin for the remote update.

Full Intune / Entra Credentials
-------------------------------
The tool:
1. Finds the device through Microsoft Graph.
2. Displays the device, Entra object IDs, and Intune managed-device details when available.
3. Provides a button to open the Entra LAPS recovery page.
4. Asks the technician to paste the LocalAdmin LAPS password.
5. Uses <computer>\LocalAdmin for the remote update.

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

Registry Changes
----------------
Supported machine roots:
- HKLM\SOFTWARE\Palo Alto Networks\GlobalProtect
- HKLM\SOFTWARE\WOW6432Node\Palo Alto Networks\GlobalProtect

Supported loaded-user roots:
- HKEY_USERS\<SID>\Software\Palo Alto Networks\GlobalProtect
- HKEY_USERS\<SID>\Software\WOW6432Node\Palo Alto Networks\GlobalProtect

The update:
- Sets Settings\LastUrl to the new portal.
- Sets RecentConnectManualGateway for loaded user profiles.
- Sets RecentConnectManualGatewayAddress for loaded user profiles.
- Updates PreferredGatewayAddress when that value already exists.
- Removes the old portal key under Settings.
- Creates the new portal key under Settings.
- Removes the old portal key under PanGPS\Portal.

Only user profiles currently loaded under HKEY_USERS are updated. Profiles that are not loaded are not mounted or changed.

GlobalProtect Restart
---------------------
After the registry update, the tool:
1. Closes PanGPA, GlobalProtect, and GlobalProtectUI processes when present.
2. Detects PanGPS or another GlobalProtect service.
3. Restarts the service with Force.
4. Waits up to 20 seconds for Running status.

Validation
----------
The update is considered successful only when:
- At least one supported GlobalProtect machine registry root exists.
- A GlobalProtect service is found.
- Every updated machine Settings\LastUrl value matches the new portal.
- The GlobalProtect service returns to Running.

The activity log reports:
- Old and new portal.
- Number of machine registry roots updated.
- Number of loaded-user registry roots updated.
- Verified machine registry values.
- Final service name and status.

Remote Access
-------------
The configuration update runs through PowerShell Remoting using the LocalAdmin credential.

COPY TRUSTEDHOSTS FIX:
- Run as Administrator on the computer where this tool is running.
- Adds the selected target to the local WinRM TrustedHosts list.

COPY CW REPAIR:
- Run on the target endpoint through ConnectWise.
- Enables LocalAccountTokenFilterPolicy.
- Starts LanmanServer and WinRM.
- Enables PowerShell Remoting and related firewall groups.
- Verifies C$, WinRM, and WSMan.

Troubleshooting
---------------
TrustedHosts or error 0x8009030e:
- Run COPY TRUSTEDHOSTS FIX as Administrator.
- Retry the portal update.

Access is denied:
- Run COPY CW REPAIR on the endpoint through ConnectWise.
- Retry after remote administration is prepared.

GlobalProtect was not detected:
- Confirm that the GlobalProtect client is installed.
- Confirm that PanGPS exists and that at least one supported registry root is present.

No loaded user registry roots updated:
- The machine-wide portal is still updated.
- User-specific values are updated only for profiles currently loaded on the endpoint.

Safety
------
- No files or installers are copied.
- No GlobalProtect software is installed or removed.
- The tool changes only the documented GlobalProtect registry values and restarts its client components.
- Active VPN connectivity may be briefly interrupted while PanGPS restarts.

Backup
------
The pre-modernization script is retained as:
- UpdateGlobalProtectPortal_GUI.ps1.bak-20260625-legacy
