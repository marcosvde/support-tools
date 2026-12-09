RemoveApps GUI - EssilorLuxottica
Author: Jonathan Cunha
Last Updated: 2026-06-23

Overview
--------
RemoveApps_GUI.ps1 is a remote cleanup tool for removing selected default Windows apps from target computers.

The tool supports:
- Hybrid / Active Directory ELCORP devices.
- Intune / Entra-only devices.
- AD LAPS for hybrid devices.
- Manual Entra LocalAdmin LAPS entry for Intune / Entra-only devices.
- TrustedHosts and ConnectWise repair helper commands for WinRM/local-account blockers.

Launch Behavior
---------------
The interface opens normally without automatic elevation, matching production.
Target LocalAdmin/LAPS credentials and remote permissions remain required.

Discovery Model
---------------
1. Search Active Directory ELCORP first.
2. If not found, search Intune / Entra via Microsoft Graph.
3. For Intune / Entra devices, detect device type from Entra groups or Intune managed-device details when available.
4. Show device source, tier, type, DNS, ping, WinRM, and LocalAdmin account.

Credential Model
----------------
Azure / Microsoft Graph:
- Requests Device.Read.All and DeviceManagementManagedDevices.Read.All together
  through the shared helper, retaining existing context scopes and reusing the
  SDK CurrentUser cache.
- CLEAR AD CREDS clears AD credentials only, retaining the Azure session.
- AZURE LOGOUT explicitly disconnects Graph and clears its shared sign-in cache.
  Other tools may need to sign in again; already-open processes may retain context.
  Failures are logged and displayed. This does not sign out of Microsoft 365.
- MFA frequency and token renewal remain controlled by Microsoft Entra policy.

Hybrid / AD devices:
- T2 uses AD2 credentials to read AD LAPS.
- T3 uses AD3 credentials to read AD LAPS.
- T2 local admin account: COMPUTER\LocalAdmin
- T3 local admin account: COMPUTER\LocalAdminIndus

Intune / Entra-only devices:
- The technician must paste the current Entra LocalAdmin LAPS password.
- The dialog can open the Entra LAPS page directly.
- DeviceManagementManagedDevices.Read.All is used as an optional fallback to read Intune device category, manufacturer, model, and serial number.
- Browser preference is saved in:
  EntraLapsBrowserChoice.txt

Remote Access Helpers
---------------------
COPY TRUSTEDHOSTS FIX:
- Copies a local admin-computer command.
- Adds the target computer to WSMan TrustedHosts.
- Useful for local-account WinRM errors such as 0x8009030e.

COPY CW REPAIR:
- Copies an endpoint command intended to run through ConnectWise.
- Enables WinRM and related firewall rules.
- Sets LocalAccountTokenFilterPolicy = 1.
- Useful when remote local-admin elevation is blocked by Remote UAC filtering.

Cleanup Behavior
----------------
The tool creates a PowerShell remoting session to the target and processes the app list remotely.

For each app:
- Removes installed Appx packages for all users when found.
- Removes provisioned packages from the online Windows image when found.
- Logs Removed, Skipped, or Error lines in the Activity Log.

Default App List
----------------
- Microsoft.Xbox.TCUI
- Microsoft.XboxGamingOverlay
- Microsoft.XboxIdentityProvider
- Microsoft.XboxSpeechToTextOverlay
- Microsoft.XboxApp
- Microsoft.GamingApp
- Microsoft.XboxLive
- Microsoft.MicrosoftSolitaireCollection
- Microsoft.WindowsMaps
- Microsoft.People
- Microsoft.ZuneMusic
- Microsoft.ZuneVideo
- Microsoft.BingNews
- Microsoft.549981C3F5F10
- Microsoft.WindowsFeedbackHub
- Microsoft.WindowsCommunicationsApps
- Microsoft.Bing
- Microsoft.BingSearch
- MicrosoftTeams

Notes
-----
- No files are copied to the endpoint.
- The cleanup still depends on WinRM remoting.
- If WinRM reaches the endpoint but local-account authentication fails, use COPY TRUSTEDHOSTS FIX.
- If access is denied because of Remote UAC filtering, use COPY CW REPAIR on the endpoint through ConnectWise.

Safety and diagnostics
----------------------
- REMOVE APPS requires an explicit confirmation after a target is selected.
- Each remote package result is shown individually as Removed, Skipped, or Error.
- Operational diagnostics are written without credentials or LAPS passwords to:
  %LOCALAPPDATA%\EssilorLuxotticaSupportTools\Logs\SupportTools.log
