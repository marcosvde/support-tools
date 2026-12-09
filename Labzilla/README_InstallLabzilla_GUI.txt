EssilorLuxottica Install Labzilla
Author: Jonathan Cunha
Last Updated: 2026-05-22
Status: Active - Remote Labzilla deployment for AD and Intune / Entra devices
---------------------------------------------

1. PURPOSE
----------

InstallLabzilla_GUI.ps1 is a graphical support tool used to remotely deploy
Labzilla / Tera Term files to a Windows computer.

The tool copies the Labzilla application folder and the correct desktop
shortcuts to the target device. It is designed for the current EssilorLuxottica
support model, where devices may exist in Active Directory, Intune / Entra,
or both.

The tool does not use AD2 / AD3 as the remote admin account. Remote copy is
performed with the target computer local administrator account:

- T2 / Intune: TARGETPC\LocalAdmin
- T3: TARGETPC\LocalAdminIndus

---------------------------------------------

2. SUPPORTED SCENARIOS
----------------------

ACTIVE DIRECTORY / HYBRID DEVICES
- Device exists in Active Directory ELCORP
- Supported T2 and T3 devices
- Device type is detected from AD attributes or OU path
- AD LAPS password is retrieved automatically from msLAPS-Password
- AD2 is used to read T2 LAPS
- AD3 is used to read T3 LAPS
- T2 remote install uses TARGETPC\LocalAdmin with the retrieved LAPS password
- T3 remote install uses TARGETPC\LocalAdminIndus with the retrieved LAPS password

INTUNE / ENTRA DEVICES
- Device may not exist in on-prem Active Directory
- Device exists in Intune / Entra
- Device information is read with Microsoft Graph
- Device type is detected from Entra group membership or Intune managed-device
  details when possible
- The technician must manually provide the Intune / Entra LAPS password
- The password prompt includes an OPEN ENTRA LAPS PAGE button for the selected device
- Remote install uses TARGETPC\LocalAdmin with the manually entered password

---------------------------------------------

3. HOW IT WORKS
---------------

1. The technician enters a computer name.

2. The technician clicks SEARCH or presses ENTER.

3. The tool searches Active Directory ELCORP first.

4. If the device is found in Active Directory:
   - The tool detects the tier, T2 or T3
   - The tool detects Laptop or Desktop
   - The tool checks basic network reachability
   - The tool prepares the correct local admin account name

5. If the device is not found in Active Directory:
   - The tool searches Intune / Entra through Microsoft Graph
   - The tool displays device information returned by Graph
   - The tool tries to detect Laptop or Desktop from group names, Intune
     device category, manufacturer, and model
   - The tool checks basic network reachability
   - The tool prepares the LocalAdmin account name

6. When INSTALL LABZILLA is clicked:
   - AD devices retrieve the AD LAPS password automatically
   - Intune / Entra devices open a LocalAdmin LAPS dialog where the technician
     can open the Entra LAPS page and paste the password
   - The tool connects to the target computer admin share
   - The tool copies the Labzilla files and shortcuts
   - If remote access is blocked, the tool provides copy-ready repair commands
     for TrustedHosts and endpoint remote administration preparation

---------------------------------------------

4. INSTALLATION ACTIONS
-----------------------

The tool first tries to install remotely through the target computer admin
share:

- \\TARGETPC\C$

If the admin share is blocked or returns Access is denied, the tool then
tries a PowerShell remoting fallback using the same target local admin
credential.

The tool performs these actions:

1. Create C:\APPS on the target computer if it does not exist.

2. Replace the target folder:
   - C:\APPS\teraterm

3. Copy the source folder:
   - Labzilla\teraterm

4. Copy shortcut files from:
   - Labzilla\APPS

5. Place shortcuts on:
   - C:\Users\Public\Desktop

---------------------------------------------

5. DEVICE TYPE AND SHORTCUT LOGIC
---------------------------------

The tool must know whether the target is a Laptop or Desktop so it can copy
the correct shortcuts.

ACTIVE DIRECTORY DETECTION
- extensionAttribute14 contains Laptop or Desktop
- Distinguished Name contains:
  - Office-Laptops
  - Industrial-Laptops
  - Office-Desktops
  - Industrial-Desktops

INTUNE / ENTRA DETECTION
- Entra group membership contains Laptop or Desktop
- Intune device category contains Laptop, Desktop, Notebook, Portable,
  Workstation, or Thin Client
- Intune manufacturer/model matches known laptop or desktop families
- Examples:
  - CA-LAPTOPS Devices
  - CA-DESKTOP Devices

SHORTCUT RULES
- Laptops receive External shortcuts and the Laval shortcut
- Desktops receive non-External shortcuts and the Laval shortcut
- Intune / Entra devices whose type cannot be detected can still continue
  with the standard fallback shortcut selection.

If an Active Directory device type cannot be detected, installation is still
disabled to avoid copying the wrong shortcut set.

---------------------------------------------

6. REQUIREMENTS
---------------

LOCAL MACHINE
- Windows device with PowerShell
- GUI session available for WPF windows
- Access to the EssilorLuxottica Support Tools folder
- Normal interactive launch; no automatic administrator elevation
- Access to the Labzilla source folders:
  - Labzilla\teraterm
  - Labzilla\APPS

ACTIVE DIRECTORY LOOKUP
- RSAT / ActiveDirectory PowerShell module
- Network access to ELCORP.GROUP
- AD2 or AD3 account with permission to read msLAPS-Password

INTUNE / ENTRA LOOKUP
- Microsoft Graph PowerShell modules:
  - Microsoft.Graph.Authentication
  - Microsoft.Graph.Identity.DirectoryManagement
- ADM Azure account
- Graph permission to read device information:
  - Device.Read.All
  - DeviceManagementManagedDevices.Read.All, optional fallback for Intune
    managed-device details

REMOTE TARGET
- Device must be powered on and reachable by name
- DNS should resolve the computer name
- The admin share \\TARGETPC\C$ should be reachable, or PowerShell remoting
  must be available as fallback
- Local admin credentials must be valid for that target computer
- Firewall and network rules must allow remote file copy or PowerShell
  remoting
- Remote local administrator access may require the target device policy to
  allow full remote admin tokens for local accounts

---------------------------------------------

6A. MAIN BUTTONS
----------------

- SEARCH: Finds the target device in Active Directory first, then Intune / Entra.
- AD2 LOGIN: Caches the technician AD2 credential for T2 AD LAPS lookup.
- AD3 LOGIN: Caches the technician AD3 credential for T3 AD LAPS lookup.
- ADM AZURE LOGIN: Connects to Microsoft Graph for Intune / Entra lookup.
- COPY TRUSTEDHOSTS FIX: Copies a local admin-computer command that adds the
  target to WSMan TrustedHosts.
- COPY CW REPAIR: Copies a ConnectWise command that prepares the endpoint for
  remote administration.
- INSTALL LABZILLA: Copies teraterm and the correct shortcuts to the target.

---------------------------------------------

7. CREDENTIALS AND SESSIONS
---------------------------

The tool reuses credentials and sessions while the GUI remains open.

ADMINISTRATOR ELEVATION
- The interface opens normally without automatic elevation, matching production
- Remote deployment uses authorized target LocalAdmin/LAPS credentials
- Local privileged maintenance still requires separately authorized elevation;
  opening the interface does not grant those permissions

AD2
- Used only to read AD LAPS for supported T2 devices
- Requested only when needed
- Cached during the active GUI session

AD3
- Used only to read AD LAPS for supported T3 devices
- Requested only when needed
- Cached during the active GUI session

ADM AZURE
- Used for Intune / Entra device lookup
- Requested only when Intune / Entra lookup is needed or when the
  technician clicks ADM AZURE LOGIN
- Uses the CurrentUser Microsoft Graph token cache so the same Windows user
  can reuse the ADM Azure account across EssilorLuxottica tools while Microsoft
  Entra policy allows renewal
- Requests Device.Read.All and DeviceManagementManagedDevices.Read.All together
  using the shared helper, avoiding a second scope request during lookup

LOCALADMIN
- Used for the actual remote installation
- Account format:
  - T2 / Intune: TARGETPC\LocalAdmin
  - T3: TARGETPC\LocalAdminIndus
- AD devices get the password automatically from AD LAPS
- Intune / Entra devices require the technician to paste the password

CLEAR AD CREDS
- Clears cached AD credentials only; the Azure session is retained

AZURE LOGOUT
- Explicitly disconnects Graph and clears the SDK's shared sign-in cache
- Other tools may need to sign in again; already-open processes may retain context
- Failures are logged and displayed; this does not sign out of Microsoft 365
- MFA frequency remains controlled by Microsoft Entra, not a local timer

---------------------------------------------

8. SECURITY NOTES
-----------------

The tool does not:
- Store passwords in files
- Save passwords in logs
- Export credentials
- Modify Active Directory objects
- Modify Intune or Entra devices
- Reset, rotate, or expire LAPS passwords
- Bypass LAPS, AD, Intune, Entra, Graph, or PIM permissions

AD2 and AD3 are only used to read the AD LAPS password.

Remote installation is performed with the local administrator credential for
the target device. This keeps the remote copy model aligned with the current
support process.

---------------------------------------------

9. OUTPUT AND LOGS
------------------

The GUI displays:
- Device name
- Source, Active Directory or Intune / Entra
- Tier when applicable
- Device type, Laptop or Desktop
- Network reachability result
- Local admin account name
- Installation progress

The activity log is displayed only inside the GUI.
The tool does not create report files.

---------------------------------------------

10. KNOWN LIMITATIONS
---------------------

INTUNE / ENTRA LAPS PASSWORD
- The tool does not retrieve Intune / Entra LAPS passwords automatically
- The technician must use the approved LAPS lookup process and paste the
  password when prompted
- The password prompt includes browser choices and an OPEN ENTRA LAPS PAGE
  button when the Entra device object ID is available
- Browser preference is saved in:
  - Labzilla\EntraLapsBrowserChoice.txt

REMOTE COPY
- Installation first tries \\TARGETPC\C$
- If that fails, the tool tries PowerShell remoting as fallback
- A device can exist in AD or Intune but still be unreachable on the network
- DNS, firewall, VPN, Wi-Fi, or local admin restrictions may block the copy
- Opening without elevation does not remove target-side permission checks;
  investigate the specific access error before changing permissions or policies
- If the local admin password works locally but \\TARGETPC\C$ returns Access
  is denied, do not assume the password is wrong. The target may be blocking
  remote administration through Windows Remote UAC filtering.
- When this happens, use COPY CW REPAIR and run the copied command on the
  target endpoint through ConnectWise before running this tool again.
- Remote access preparation enables or verifies:
  - LocalAccountTokenFilterPolicy = 1
  - LanmanServer = Running
  - C$ share available
  - WinRM available when policy allows it
  - File and Printer Sharing firewall rules
  - Windows Remote Management firewall rules
  - Windows Management Instrumentation firewall rules
- If PowerShell remoting fails with 0x8009030e, "specified logon session does
  not exist", "server identity could not be verified", or TrustedHosts text,
  use COPY TRUSTEDHOSTS FIX and run the copied command locally as Administrator
  on the technician computer.
- If the target still blocks access after preparation, check:
  - Deny access to this computer from the network
  - Firewall, SMB, WMI, WinRM, or endpoint security policy
  - Remote local administrator restrictions

DEVICE TYPE
- For Active Directory devices, installation is disabled if Laptop or Desktop
  cannot be detected.
- For Intune / Entra devices, the tool keeps the displayed type as Unknown
  but still allows installation with the standard fallback shortcut selection.

INTUNE / ENTRA DEVICE TYPE
- Device type detection for Intune / Entra devices first checks Entra group
  membership.
- If group membership does not identify the type, the tool tries Intune
  managed-device details such as device category, manufacturer, and model.
- If the Intune managed-device permission is unavailable, the tool logs a
  warning and continues with the older group-based detection.
- If the Intune / Entra device still cannot be identified as Laptop or Desktop,
  the tool keeps the displayed type as Unknown and enables installation with
  the standard fallback shortcut selection.

---------------------------------------------

11. TROUBLESHOOTING
-------------------

"Device was not found in Active Directory or Intune / Entra."
- Confirm the computer name
- Confirm whether the device is AD joined, hybrid, or Intune-only

"Device found, but Laptop/Desktop could not be detected."
- Confirm the AD OU or extensionAttribute14
- For Intune / Entra, confirm the device is in a group containing Laptop or
  Desktop, or that its Intune category/model identifies the chassis type
- If the device is Intune / Entra-only, the install can continue with Laptop
  shortcuts even when no type field is available

"Device found, but DNS could not resolve the computer name."
- Confirm the device is online
- Confirm the computer is connected to the corporate network or VPN
- Confirm DNS can resolve the device name from the technician computer

"Access is denied" or "The user name or password is incorrect"
- Confirm the local admin password is correct
- Confirm the password belongs to the same target computer
- Confirm the account format is correct:
  - T2 / Intune: TARGETPC\LocalAdmin
  - T3: TARGETPC\LocalAdminIndus
- Confirm the device allows remote admin share access or PowerShell remoting
- If both remote methods fail with the same credential, the issue is likely
  target-side policy, firewall, or remote local administrator restrictions
- If local use of the same LAPS password works but remote access fails, verify
  whether LocalAccountTokenFilterPolicy is missing or set to 0 on the target
  device. This value should only be changed through an approved security
  policy.
- In the GUI, use COPY CW REPAIR and run the copied command on the endpoint
  through ConnectWise. Then run INSTALL LABZILLA again.

"0x8009030e", "specified logon session does not exist", or TrustedHosts errors
- WinRM reached the endpoint, but local-account authentication needs the
  target in TrustedHosts on the technician computer.
- Use COPY TRUSTEDHOSTS FIX.
- Run the copied command locally as Administrator.
- Then run INSTALL LABZILLA again.
- If admin share still returns Access is denied after that, use COPY CW REPAIR
  on the endpoint through ConnectWise.

"Source folder not found"
- Confirm the script is being run from the EssilorLuxottica Support Tools\Labzilla folder
- Confirm the Labzilla source folders exist:
  - teraterm
  - APPS

---------------------------------------------

12. VERSION NOTES
-----------------

CURRENT RELEASE
- Professional WPF GUI
- Minimize button support
- Normal startup without automatic elevation
- Active Directory first lookup
- Intune / Entra fallback lookup through Microsoft Graph
- Automatic AD LAPS retrieval for AD T2/T3 devices
- Manual Intune / Entra LAPS password prompt
- Target local admin remote install model
- Admin share install with PowerShell remoting fallback
- Laptop/Desktop detection from AD attributes, AD OU, Entra groups, or Intune
  managed-device details
- Remote copy to C:\APPS\teraterm
- Shortcut deployment to Public Desktop
- Activity log inside the GUI
