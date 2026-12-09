EssilorLuxottica AD Lockout Monitor V1
Authentication update: the Console opens normally and can request an AD read
account for interactive PDC/account/OU lookup. The background Agent does not
inherit that credential and never opens password prompts. Its Windows session
must have domain read access.
Author: Jonathan Cunha
Last Updated: 2026-08-24
Status: Active - per-user Active Directory lockout monitoring pilot
---------------------------------------------

1. PURPOSE
----------

ADLockoutMonitor is a PowerShell-native EssilorLuxottica Support Tools module that detects
Active Directory user-account lockouts in approved Organizational Unit (OU)
scopes.

It gives support staff one Operator Console to:

- View current active lockouts
- Review the lockout occurrence history
- See whether the monitor is healthy, degraded, stale, or not started
- Configure approved OU monitoring rules and notification recipients
- Review notification delivery state
- Optionally unlock a selected account when the approved unlock feature is
  enabled

The monitoring Agent is read-only. It does not need an elevated AD account to
monitor lockouts.

On an Entra-only device, if default domain discovery fails, PDC discovery
retries against the session's USERDNSDOMAIN. The PDC is still discovered
dynamically; no DC hostname or credentials are stored. Corporate DNS/network
access and an identity permitted to read AD are still required. If that
environment variable is missing, discovery fails visibly rather than guessing
a domain from the cloud sign-in UPN.

The task installer defaults to `\EssilorLuxotticaTools\` and binds the interactive
principal and logon trigger to a SID. It defaults to the current Windows user's
account name; an authorized administrator running under a different identity
can pass `-TaskUser 'AzureAD\user@tenant.example'` for the intended Entra user.
Keep the task at `RunLevel Limited`.
Do not change ACLs or enable elevated monitoring to work around access errors.

The Console refreshes health every 10 seconds. During a routine verification,
the banner keeps the last completed result, and its text identifies both that
result and the current stage. Before the first result, it shows **Checking**.
Progress does not advance the last completed heartbeat or make earlier
lockout data current. A cycle that has not
finished 240 seconds after PDC discovery began is **Stale**; changing stages
does not extend the deadline. Without a recorded in-progress cycle, the stale
limit is the greater of 150 seconds or twice the polling interval plus 30 seconds.
The polling delay after each cycle is unchanged. A confirmed Ready task is not
running, so **Start Monitoring Agent** is available immediately, even if the
last heartbeat is fresh or an interrupted cycle left progress on disk. A stale
Running task offers **Restart Monitoring Agent** after confirmation. If task
inspection fails, the Console offers a start attempt only when stale and never
creates a replacement task. With a fresh heartbeat and denied inspection,
the task access diagnostic remains available in Agent Health without cluttering
the healthy-status banner. If the ordinary start/restart request
returns Access Denied, the Console invokes the native Windows UAC prompt for
that task operation only. Windows handles the admin credentials; the Console
does not collect or store them. The Agent itself remains at RunLevel Limited.
After updating Console files, reopen the Console to load these changes.

---------------------------------------------

2. HOW IT WORKS
---------------

1. The per-user background Agent starts from the Scheduled Task at user logon.

2. The Agent dynamically discovers the current PDC Emulator, which is the
   authoritative source for lockout state.

3. The Agent resolves the OU scopes configured in enabled Monitoring Rules.
   Each rule can include one or more OU scopes and optional notification
   recipients. Overlapping rules are supported.

4. For each resolved scope, the Agent queries the PDC for locked user
   accounts. A lockout occurrence is identified by the account objectGUID and
   the raw AD lockoutTime value.

5. The Agent updates local health, active-lockout, occurrence-history,
   notification, and log records using atomic local JSON persistence.

6. The WPF Operator Console reads that local state and displays Active
   Lockouts, History, Monitoring Rules, Notifications, and Agent Health.

7. When an enabled notification provider is configured, the Agent creates and
   delivers deduplicated notifications. A DryRun provider is available for
   safe local validation without sending messages.

The Console never treats an empty result as proof that no lockouts exist when
the Agent is degraded, stale, stopped, or unable to query the PDC.

---------------------------------------------

3. COMPONENTS AND FOLDER STRUCTURE
----------------------------------

ADLockoutMonitor_Console.ps1
- Starts the WPF Operator Console.
- Lets operators view monitoring data and manage configuration.

ADLockoutMonitor_Agent.ps1
- Runs the background monitoring loop.
- Discovers the PDC, queries configured scopes, persists state, and processes
  notifications.

Modules\ADLockoutMonitor.Ad.psm1
- Contains PDC discovery, OU resolution, lockout queries, and the optional
  PDC-verified unlock operation.

Modules\ADLockoutMonitor.Core.psm1
- Contains shared models, rule/scope helpers, validation, and occurrence
  identity logic.

Modules\ADLockoutMonitor.Persistence.psm1
- Handles durable JSON reads/writes, backups, recovery, and corrupt-document
  quarantine.

Modules\ADLockoutMonitor.Notifications.psm1
- Contains notification provider, deduplication, retry, DryRun, and email
  delivery logic.

Modules\ADLockoutMonitor.Console.psm1 and ADLockoutMonitor.Wpf.psm1
- Support Console data shaping, UI behavior, and WPF control validation.

Config\config.default.json
- Safe default configuration template. It ships with DryRun enabled, email
  disabled, and UnlockEnabled set to false.

Docs\Runbook.md
- Operational, deployment, data-boundary, and troubleshooting guidance.

Docs\Master-Plan.md and Docs\Master-Goal.md
- V1 scope, milestone record, acceptance evidence, and remaining known risks.

Tests\
- Deterministic core, Agent lifecycle, notification, Console, WPF, and unlock
  dialog test scripts.

---------------------------------------------

4. RUNTIME AND DATA LOCATIONS
-----------------------------

SOURCE TREE
- C:\APPS\EssilorLuxottica Support Tools\ADLockoutMonitor
- Editable development source only.

PROTECTED AGENT RUNTIME
- C:\Program Files\EssilorLuxotticaSupportTools\ADLockoutMonitor
- The Scheduled Task runs the protected Agent snapshot from this location.
- Source changes do not change the active Agent until an approved protected
  deployment is performed.

MUTABLE USER DATA
- %LOCALAPPDATA%\EssilorLuxotticaSupportTools\ADLockoutMonitor
- Holds config.json, health, lockout state, occurrence history, notification
  state, and logs for the logged-on user.

SCHEDULED TASK
- \EssilorLuxotticaTools\ADLockoutMonitor-Agent
- Runs as the interactive user with limited privileges.
- Uses Windows PowerShell 5.1, -NoProfile, and an at-logon trigger.
- Uses IgnoreNew so duplicate start requests do not create parallel Agents.

---------------------------------------------

5. REQUIREMENTS
---------------

ACTIVE DIRECTORY
- RSAT ActiveDirectory PowerShell module
- Network, DNS, Kerberos, LDAP, and AD Web Services connectivity to ELCORP
  domain controllers
- Read permission for the configured OU scopes

OPERATING ENVIRONMENT
- 64-bit Windows PowerShell 5.1
- Windows session with WPF support for the Operator Console
- Logged-on user session for the per-user Scheduled Task

CONFIGURATION
- At least one enabled Monitoring Rule with one or more valid OU objectGUID
  scopes is required to monitor accounts.
- Notification recipients are optional.

---------------------------------------------

6. SECURITY AND PRIVILEGE BOUNDARIES
------------------------------------

MONITORING
- Reads Active Directory through the current Windows user context.
- Does not save privileged credentials.
- Does not read Security logs or investigate workstations, source IPs, or the
  cause of a lockout.
- Does not reset passwords, enable/disable accounts, modify OUs, or change AD
  state while monitoring.

OPTIONAL UNLOCK
- Disabled by default through UnlockEnabled.
- Available only from the Console, never from the background Agent.
- Prompts for an operator-supplied AD2 or AD3 credential; the credential is
  never persisted.
- Calls Unlock-ADAccount and then verifies the resulting account state
  directly against the PDC.
- Writes an audit entry with the operator username and result, never a
  password.

PROTECTED DEPLOYMENT
- The source tree must never be elevated directly.
- Deployment to Program Files requires an approved elevated administrator
  workflow, hash verification, and protected ACLs.

---------------------------------------------

7. OUTPUT AND LOGS
------------------

LOCAL STATE
- agent-health.json: current Agent status, heartbeat, PDC, and failure state
- current-lockouts.json: PDC-observed lockouts currently active
- occurrences.json: historical lockout occurrences
- notifications.json: notification delivery and retry state
- config.json: Console-managed local configuration

LOGS
- logs\agent-lifecycle.log: Agent startup, PDC, state-transition, exceptional,
  and final-path evidence. The log rotates at 512 KiB and retains up to three
  local archives.
- logs\unlock-audit.log: optional unlock attempts, target identity, operator
  username, result, and PDC verification outcome. Passwords are never logged.

The occurrence history and current active state are separate by design. A
resolved account remains in history while disappearing from the active list
only after authoritative PDC evidence confirms it is no longer locked.

---------------------------------------------

8. HEALTH STATUS AND LIMITATIONS
--------------------------------

HEALTHY
- The latest PDC monitoring cycle completed successfully.

DEGRADED OR STALE
- The Agent could not complete a recent cycle, for example because of a PDC,
  DNS, Kerberos, LDAP, or network failure.
- Do not interpret an empty Active Lockouts list as proof that no accounts are
  locked while this status is present.

NOT STARTED
- The Agent has not produced health data yet.

KNOWN BOUNDARIES
- This is a per-user, per-workstation monitor, not a centralized or highly
  available monitoring service.
- Monitoring cannot cover periods when the user is logged off, the computer is
  shut down, the Agent is stopped, or domain connectivity is unavailable.
- It can identify an account lockout, but it does not attribute a lockout to a
  device, source IP, user action, or root cause.
- It depends on healthy client DNS and domain connectivity. Authentication or
  DNS failures can prevent PDC discovery even when the application itself is
  functioning correctly.

---------------------------------------------

9. OPERATING THE MONITOR
------------------------

1. Start ADLockoutMonitor_Console.ps1.

2. Configure the required Monitoring Rules and save them. Select only
   approved OU scopes.

3. Confirm Agent Health becomes Healthy and shows a current heartbeat and
   PDC before relying on the Active Lockouts list.

4. Review Active Lockouts and History in the Console. Use the approved manual
   administrative workflow if unlock is not enabled.

5. When email is approved and configured, review Notifications for delivery
   results. Do not enable or change a transport without approval.

6. Use the optional unlock action only for a selected active lockout, with the
   required AD2 or AD3 operator credential and approved operational process.

---------------------------------------------

10. TROUBLESHOOTING
-------------------

An Agent terminal window is open but shows no monitoring details
- The Agent prints local time, status, PDC (when available), and a health
  message whenever it updates agent-health.json, matching RiversideTools.
- Starting is cyan, Healthy is green, and other states are yellow.
- The scheduled action still requests a hidden window; this output makes
  status visible if the terminal host displays it or the Agent is run manually.
- Source edits do not change code already loaded by a running Agent. An
  authorized restart is needed; protected Program Files copies also require
  an approved deployment. Do not start a second monitoring instance.

"Error initializing default drive" or PDC discovery timeout
- Confirm DNS can resolve ELCORP domain controller records.
- Confirm the workstation has healthy network/VPN connectivity to the domain.
- Confirm Kerberos, LDAP, and AD Web Services connectivity is available.
- Review agent-health.json and logs\agent-lifecycle.log for the most recent
  failure.
- `CycleTiming` entries in the lifecycle log record milliseconds per stage
  for diagnosing PDC, OU, lockout, notification, and persistence delays.
  The latest cycle timing is also available in the Agent Health details.
- After the first successful discovery, each cycle queries Active Directory
  through the last known domain controller and reads its current PDC role
  holder. If that server is unavailable, discovery falls back to the explicit
  DNS domain name. This avoids repeating a slow implicit DC-locator request
  while still detecting a PDC role change.
- Do not change the monitor configuration or credentials until the domain
  connectivity issue is understood.

Agent Health is Degraded or Stale
- Treat displayed active-lockout data as the last known state.
- Confirm the Scheduled Task is enabled and the Agent process is running.
- Review the PDC and error text in Agent Health.
- Resolve the underlying domain connectivity issue, then observe a successful
  PDC cycle before relying on the data.

No lockouts are shown
- Confirm at least one Monitoring Rule is enabled and its OU scopes resolve.
- Confirm Agent Health is Healthy.
- Confirm the locked account is under one of the configured scopes.

Email was not sent
- Check whether the email provider is enabled in config.json.
- Review notification state and Agent Health for delivery failures.
- Confirm the approved relay and recipient configuration are available.

Unlock is not available
- Expected when UnlockEnabled is false or missing from config.json.
- Use the approved manual process, or obtain authorization before enabling the
  optional unlock capability.

---------------------------------------------

11. VERSION NOTES
-----------------

CURRENT V1 RELEASE
- Read-only PDC-based lockout monitoring for approved OU scopes
- Local durable occurrence history and current-state reconciliation
- WPF Operator Console with health, Active Lockouts, History, Rules, and
  Notifications views
- DryRun and email notification providers with deduplication and retry
- Per-user protected Agent runtime and limited-privilege Scheduled Task
- Optional Console-only, audited, PDC-verified account unlock
- Lifecycle logging for Agent startup, health transitions, and unexpected
  termination evidence
