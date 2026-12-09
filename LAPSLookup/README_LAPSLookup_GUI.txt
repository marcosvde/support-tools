EssilorLuxottica Support Tools - LAPS Lookup
Author: Jonathan Cunha
Last Updated: 2026-05-21
Status: Active - AD LAPS enabled, Intune LAPS pending Graph approval
---------------------------------------------

1. PURPOSE
----------

LAPSLookup_GUI.ps1 is a graphical support tool used to look up Local
Administrator password information for EssilorLuxottica devices.

The tool is designed for two device scenarios:

- Hybrid / Domain Joined devices managed through Active Directory
- Full Entra / Intune-only devices managed through Microsoft Intune

The goal is to give support technicians one clear lookup interface while
keeping the password handling controlled and secure.

---------------------------------------------

2. SUPPORTED SCENARIOS
----------------------

HYBRID / DOMAIN JOINED
- Device exists in Active Directory ELCORP
- Windows LAPS password is stored in the AD attribute:
  msLAPS-Password
- The tool reads the password from Active Directory
- AD2 or AD3 credentials are used depending on the OU context

FULL ENTRA / INTUNE-ONLY
- Device does not exist in on-prem Active Directory
- Device exists in Intune / Entra
- The tool uses Microsoft Graph to find the device
- The tool currently displays device information only
- The tool can open the official Entra LAPS page for the device
- Intune LAPS password retrieval is disabled until Graph LAPS approval is
  granted

---------------------------------------------

3. HOW IT WORKS
---------------

1. The technician enters a computer name.

2. The technician clicks SEARCH or presses ENTER.

3. The tool searches Active Directory ELCORP first.

4. If the device is found in Active Directory:
   - The tool detects whether the device belongs to a supported T2 or T3
     path
   - T2 devices use AD2 credentials
   - T2 devices use the LocalAdmin local account
   - T3 devices use AD3 credentials
   - T3 devices use the LocalAdminIndus local account
   - The tool reads msLAPS-Password
   - If a password is found, it is displayed and copied to the clipboard

5. If the device is not found in Active Directory:
   - The tool searches Intune / Entra through Microsoft Graph
   - The tool displays available device information
   - The tool builds a direct link to the official Entra LAPS page
   - The technician can open that page using the selected browser
   - The tool does not request or extract the Intune LAPS password

6. If the device is not found in either source:
   - The tool clearly shows that the device was not found

7. For Intune / Entra devices:
   - OPEN ENTRA LAPS PAGE opens the Microsoft Entra local administrator
     password recovery page for the current device
   - The browser selection can be Default browser, Edge, or Chrome
   - The last browser selection is saved per Windows user under:
     %LOCALAPPDATA%\EssilorLuxotticaSupportTools\LAPSLookup.settings.json
   - This preference file does not contain passwords

---------------------------------------------

4. REQUIREMENTS
---------------

ACTIVE DIRECTORY LOOKUP
- RSAT / ActiveDirectory PowerShell module
- Network access to ELCORP.GROUP
- Valid AD2 or AD3 admin account
- Permission to read msLAPS-Password for the target OU

INTUNE / ENTRA DEVICE LOOKUP
- Microsoft Graph PowerShell modules:
  - Microsoft.Graph.Authentication
  - Microsoft.Graph.Identity.DirectoryManagement
- ADM Azure account
- Graph permission to read device information:
  - Device.Read.All

FUTURE INTUNE LAPS PASSWORD LOOKUP
- Approved Microsoft Graph permission or approved scoped equivalent for
  reading device local credentials
- Microsoft Graph permission normally required:
  - DeviceLocalCredential.Read.All

---------------------------------------------

5. CREDENTIALS AND SESSIONS
---------------------------

The tool reuses credentials and sessions while the GUI remains open.

AD2
- Used for supported T2 Active Directory devices
- Requested only when needed
- Cached during the active GUI session

AD3
- Used for supported T3 Active Directory devices
- Requested only when needed
- Cached during the active GUI session

ADM AZURE
- Used for Microsoft Graph / Intune / Entra lookup
- Requested only when Intune / Entra lookup is needed or when the
  technician clicks ADM AZURE LOGIN
- Uses the CurrentUser Microsoft Graph token cache so the same Windows user
  can reuse the ADM Azure account across EssilorLuxottica Support Tools while
  Microsoft Entra policy allows renewal. Only Device.Read.All is requested.
- Uses the same shared Graph helper as the other tools, without forcing a
  WAM/broker setting. Existing SDK configuration is left unchanged.

CLEAR AD CREDS
- Clears cached AD credentials only; the Azure session is retained

AZURE LOGOUT
- Explicitly disconnects Microsoft Graph and clears the SDK's shared sign-in cache
- Other tools may need to sign in again; already-open processes may retain context
- Failures are logged and displayed; this does not sign out of Microsoft 365
- MFA frequency remains controlled by Microsoft Entra, not a local timer

---------------------------------------------

6. SECURITY NOTES
-----------------

This tool is designed as a read-only lookup tool.

The tool does not:
- Save passwords to files
- Save passwords to reports
- Save passwords to logs
- Cache passwords after the result is cleared
- Save browser cookies or its own token files (Graph SDK manages its token cache)
- Modify Active Directory objects
- Modify Intune or Entra devices
- Reset, rotate, or expire LAPS passwords
- Bypass AD, Intune, Entra, Graph, or PIM permissions

When an AD LAPS password is found:
- The local admin account name is displayed
- The password is displayed only in the active GUI session
- The password is copied to the clipboard
- COPY PASSWORD can re-copy the same password during the session

When the result is cleared or a new lookup starts:
- The password field is cleared
- The saved in-memory password value is cleared
- COPY PASSWORD is disabled until another password is found

For Intune / Entra devices:
- The tool opens the official Microsoft Entra portal page only
- The technician must use the approved portal experience to reveal or copy
  the password
- The tool does not scrape, read, or copy the password from the browser

---------------------------------------------

7. OUTPUT AND LOGS
------------------

The tool displays results directly in the GUI.

RESULT PANEL
- Name
- Source
- Status
- OU / Device ID
- Local admin account
- Password, only for AD LAPS when available
- OPEN ENTRA LAPS PAGE, only when an Entra Object ID is available

ACTIVITY LOG
- Shows lookup progress
- Shows source used
- Shows device location or device details
- Shows errors and warnings

The activity log does not write to disk.
The activity log does not store passwords.

Operational failures are recorded without password values in:
- %LOCALAPPDATA%\EssilorLuxotticaSupportTools\Logs\SupportTools.log

---------------------------------------------

8. KNOWN LIMITATIONS
--------------------

INTUNE LAPS PASSWORD LOOKUP
- Currently disabled
- Microsoft Graph requires additional approval to read device local
  credentials
- Without that approval, Graph returns 403 Forbidden when requesting:
  /directory/deviceLocalCredentials/{deviceId}?$select=credentials

INTUNE / ENTRA DEVICE DETAILS
- Device information depends on what Microsoft Graph returns for the
  signed-in ADM Azure account
- Some fields may be blank if Graph does not return them
- OPEN ENTRA LAPS PAGE depends on the technician's portal access, active
  ADM Azure session, and PIM role status

AD LAPS READ FAILURES
- If the AD object is found but LAPS cannot be read, the tool does not
  fall back to Intune
- This is intentional because T2 and T3 devices must use AD LAPS
- Common causes include invalid credentials, locked AD2/AD3 account, or
  missing permission to read msLAPS-Password

WINDOWS ADMIN PROMPT / UAC LIMITATION
- If a Windows admin credential prompt is already open, Windows may block
  normal clipboard or window switching behavior
- This is a Windows security behavior, not a LAPSLookup issue
- If the password cannot be copied while the admin prompt is open, cancel
  the prompt, copy the password from LAPSLookup, and start the admin action
  again
- Best practice for physical support is to run LAPSLookup and copy the
  password before opening the installer or action that requires admin
  credentials

---------------------------------------------

9. TROUBLESHOOTING
------------------

"Device was not found in Active Directory or Intune / Entra."
- Confirm the computer name
- Confirm whether the device is AD joined or Intune-only

"Active Directory object was found, but LAPS password retrieval failed."
- Check whether the correct AD2 or AD3 account was used
- Check whether the admin account is locked
- Check whether the account has permission to read msLAPS-Password

"Intune / Entra device lookup succeeded. Password was not requested."
- Expected behavior in the current release
- Intune LAPS password lookup is waiting for Graph LAPS approval

"Missing Microsoft Graph PowerShell module"
- Install or update the required Microsoft Graph PowerShell modules

"Graph login failed"
- Confirm ADM Azure credentials
- Confirm network access
- Confirm Graph access for device lookup

"Password cannot be copied while an admin prompt is open"
- Some Windows credential prompts run in a secure UI context
- Cancel the admin prompt
- Copy the password from LAPSLookup
- Reopen the installer or action that requires local administrator
  credentials

---------------------------------------------

10. VERSION NOTES
-----------------

CURRENT RELEASE
- Professional WPF GUI
- Active Directory ELCORP lookup
- AD LAPS password retrieval from msLAPS-Password
- Local admin account display:
  - T2 / Intune: LocalAdmin
  - T3: LocalAdminIndus
- AD2 / AD3 session reuse
- ADM Azure Graph login support
- Intune / Entra device-only fallback
- Direct OPEN ENTRA LAPS PAGE button for Intune / Entra devices
- Browser selector for Entra portal links: Default browser, Edge, Chrome
- Per-user browser preference saved without storing passwords
- ENTER key triggers SEARCH
- COPY PASSWORD support for AD LAPS results
- Clear handling when an AD object exists but LAPS cannot be read
- Intune LAPS password lookup disabled pending Graph approval
