EssilorLuxottica AD Tools
Author: Jonathan Cunha
Last Updated: 2026-05-25
Status: Active - AD staging tool for MOVE and DELETE requests
---------------------------------------------

1. PURPOSE
----------

ADTools_GUI.ps1 is a graphical support tool used to stage MOVE or DELETE
requests for Active Directory users and computers.

The tool does not directly move or delete objects in Active Directory.
Instead, it writes the requested action to an AD attribute that is later
processed by backend automation.

Staging attribute:
- msExchMailboxMoveBatchName

The goal is to give support technicians a controlled interface for
requesting AD object lifecycle actions without performing direct
destructive changes from the GUI.

---------------------------------------------

2. SUPPORTED SCENARIOS
----------------------

COMPUTERS
- Supported in T2 and T3
- Device must exist in Active Directory ELCORP
- Device is searched by computer name
- MOVE can be staged within the same tier or between supported T2/T3 paths
- Supported actions:
  - MOVE
  - DELETE

USERS
- Supported when the user object is under a supported People OU path
- User is searched by ELCORP username / pre-Windows 2000 logon name
- MOVE can be staged within the same tier or between supported T2/T3 paths
- Supported actions:
  - MOVE
  - DELETE

SUPPORTED OU CONTEXTS
- T2
- T3

SPECIAL COMPUTER DESTINATION
- _AUTOPILOT
- Used as a fixed destination for supported computer move requests

---------------------------------------------

3. HOW IT WORKS
---------------

1. The technician enters a computer name or user sAMAccountName.

2. The technician clicks SEARCH.

3. The tool searches Active Directory ELCORP.

4. The tool first tries to find a computer object.

5. If no computer is found, the tool tries to find a user object.

6. When an object is found:
   - The object name is displayed
   - The account status is displayed as Enabled or Disabled
   - The distinguished name is displayed
   - The OU context is detected
   - MOVE and DELETE actions become available

7. For MOVE:
   - The technician selects the target OU path from dropdowns
   - The tool builds a target distinguished name
   - The tool shows a summary before APPLY is enabled

8. For DELETE:
   - The tool stages a DELETE request for the selected object
   - No target OU is required

9. When APPLY is clicked:
   - The tool writes the request to msExchMailboxMoveBatchName
   - Backend automation later consumes that value

10. The tool writes and confirms the request against a fixed domain
    controller used for EssilorLuxottica staging validation:
    - AZFRCES9004.ELCORP.GROUP
    - This avoids waiting for replication from another domain controller
      before the request is visible in ADUC or available to backend
      automation.

---------------------------------------------

4. REQUIREMENTS
---------------

ACTIVE DIRECTORY
- RSAT / ActiveDirectory PowerShell module
- Network access to ELCORP.GROUP
- Permission to search users and computers in the supported OUs
- Permission to write msExchMailboxMoveBatchName

ADMIN ACCOUNTS
- AD2 account for supported T2 actions
- AD3 account for supported T3 actions

OPERATING ENVIRONMENT
- Windows device with PowerShell
- Access to the EssilorLuxottica Support Tools folder
- GUI session available for WPF windows
- The tool can run from a local folder such as C:\APPS\EssilorLuxottica Support Tools or
  from an approved shared folder, as long as the workstation has the AD
  module and network/domain access

---------------------------------------------

5. CREDENTIALS AND SESSIONS
---------------------------

ENVIRONMENT SELECTOR (opens before the main window)
- Keeps a per-user list of environments in
  %LOCALAPPDATA%\EssilorLuxotticaSupportTools\JumpServers.json
  (name, jump server, domain controller, user name; never passwords)
- NEW / SAVE TO LIST / REMOVE manage the list
- CONNECT asks for the password, opens a PowerShell session on the jump
  server (blank jump server = run from this computer) and validates the
  account with a read of the selected domain controller
- All reads, staging writes and confirmations use the selected domain
  controller; the ActiveDirectory module must exist on the jump server
- A computer outside the domain needs the jump server in the WinRM
  TrustedHosts list; the tool reports this and does not change it
- CANCEL closes AD Tools

The tool reuses credentials while the GUI remains open.

AD2
- Used for T2 objects
- Requested only when needed
- Cached during the active GUI session
- Expires after 30 minutes of inactivity

AD3
- Used for T3 objects
- Requested only when needed
- Cached during the active GUI session
- Expires after 30 minutes of inactivity

CLEAR CREDS
- Clears cached AD2 and AD3 credentials
- Resets the credential indicators in the GUI

VISUAL INDICATORS
- Green text means the credential is currently cached
- Gray N/A means the credential is not cached
- Tooltip shows session details such as username, last used time, and
  remaining time before expiration

---------------------------------------------

6. SECURITY NOTES
-----------------

This tool is designed as a staging tool, not a direct execution tool.

The tool does not:
- Directly move AD objects
- Directly delete AD objects
- Disable users or computers
- Remove objects from Active Directory
- Store admin passwords in files
- Export credentials
- Bypass AD permissions

The tool only writes an action request to:
- msExchMailboxMoveBatchName

The value written to the attribute follows this pattern:
- DELETE:
  adminUser;DELETE
- MOVE:
  adminUser;MOVE;targetDistinguishedName

If credentials are rejected, the affected cached credential is cleared
immediately. This helps prevent repeated failed authentication attempts
and reduces account lockout risk.

---------------------------------------------

7. OUTPUT AND LOGS
------------------

The tool displays all action details directly in the GUI.

RESULT AREA
- Object name
- Object status
- Account status, shown as Enabled or Disabled
- Distinguished name
- Selected action
- Target path for MOVE requests

SUMMARY AREA
- Shows the action being staged
- Shows which AD2 or AD3 account requested the action
- Shows the domain controller used to confirm the write
- Shows the source distinguished name
- Shows the target distinguished name for MOVE
- Shows the attribute where the request was saved
- Shows the confirmed value read back from Active Directory
- Uses a scrollable summary box so long distinguished names remain visible

The tool does not create report files.
The tool does not write credential data to disk.
Operational failures are recorded without credentials in:
- %LOCALAPPDATA%\EssilorLuxotticaSupportTools\Logs\SupportTools.log

---------------------------------------------

8. KNOWN LIMITATIONS
--------------------

DIRECT ACTIONS
- The tool does not perform the final MOVE or DELETE operation
- Backend automation must process msExchMailboxMoveBatchName

OU SUPPORT
- Objects outside supported T2/T3 paths may be blocked or shown as
  unsupported
- Users must be under a supported People OU path

SEARCH ORDER
- The tool tries computer lookup first
- If a computer and user share the same name, the computer result takes
  priority

CREDENTIAL SCOPE
- AD2 and AD3 permissions depend on the technician account and OU scope
- Missing write permission will prevent APPLY from completing

DOMAIN CONTROLLER CONTEXT
- The tool uses AZFRCES9004.ELCORP.GROUP as the preferred AD server
- This is intentional because EssilorLuxottica staging requests are validated
  against that domain controller
- If a technician checks the object in ADUC while connected to a different
  domain controller, the value may not appear until AD replication completes

---------------------------------------------

9. TROUBLESHOOTING
------------------

"Computer found in AD (OU unknown)"
- Confirm the computer is under a supported T2 or T3 path
- Confirm the distinguished name is correct

"User found but not in supported OU path"
- Confirm the user is under a supported People OU path
- Confirm whether this object should be managed by this tool

"Access is denied"
- Confirm the correct AD2 or AD3 account was used
- Confirm the account has permission to write msExchMailboxMoveBatchName
- Confirm the account is not locked

"The user name or password is incorrect"
- Re-enter the correct AD2 or AD3 credentials
- The cached credential is cleared automatically after this type of error

"APPLY is disabled"
- Confirm a valid object was found
- Confirm MOVE or DELETE is selected
- For MOVE, confirm all required target dropdowns are selected

"Request summary shows Saved to msExchMailboxMoveBatchName, but the value is not visible in ADUC"
- Refresh the object in Active Directory Users and Computers
- Confirm ADUC is connected to AZFRCES9004.ELCORP.GROUP
- If ADUC is connected to another domain controller, wait for AD replication
  or switch ADUC to AZFRCES9004.ELCORP.GROUP
- Confirm the tool is running the latest version
- Confirm the AD2/AD3 account has permission to write the staging attribute

---------------------------------------------

10. VERSION NOTES
-----------------

CURRENT RELEASE
- Professional WPF GUI for AD MOVE and DELETE staging
- Minimize button support
- Computer and user lookup
- Enabled / Disabled account status display
- T2 and T3 OU context detection
- MOVE staging within and between supported T2/T3 paths
- AD2 / AD3 credential reuse
- 30-minute credential inactivity timeout
- Credential status indicators
- Safe credential clearing after authentication errors
- MOVE target builder using dropdown selections
- DELETE request staging
- _AUTOPILOT computer destination support
- Writes requests to msExchMailboxMoveBatchName
- Uses AZFRCES9004.ELCORP.GROUP for consistent staging writes and validation
- Confirms the saved staging value after APPLY
