NETWORK DRIVES - V1.3 (SCREENCONNECT COMMAND GENERATOR)
=========================================================

WHAT IT DOES
- Generates commands to COPY and PASTE manually into ScreenConnect:
  Commands > Run Command. The dashboard itself never executes remote commands.
- Supports standard drives and multiple custom UNC mappings in one command.
  P Drive - PUBLIC  > \\caes1233.ca.essilor.pvt\PUBLIC
  T Drive - DEP     > \\ca.essilor.pvt\dep
- If a selected drive is already mapped, the command attempts to remove and
  re-create it. If absent, it creates it. Non-selected drives are not targeted.
- Includes a separate LIST DRIVES COMMAND for the logged-on user's mappings.

WHAT CHANGED IN V1.3
- Display labels: P Drive - PUBLIC and T Drive - DEP (not Department).
- LIST DRIVES prints Computer and User once each, merges network drive letters
  across SMB mappings, PowerShell FileSystem drives and remembered HKCU entries,
  and reports one entry per letter with path, saved status and reported status.
- LIST DRIVES clearly identifies only matching known P=PUBLIC / T=DEP paths;
  it does not guess custom drive purposes from their letters.
- The MAP/REMAP result now shows CREATED vs REMAPPED, FAILED or SKIPPED for each
  selected drive, followed by a short summary. The full `net use` dump is no
  longer printed after a mapping operation.
- No change to the tested mapping/remapping actions, task-launch workflow,
  local drive collision checks, custom drive inputs, or dashboard launch logic.

INSTALL / UPDATE
1. Close Network Drives and the dashboard.
2. Extract this ZIP into:
     C:\APPS\EssilorLuxottica Support Tools\
   Keep the NetworkDrives subfolder and replace the existing files.
3. Reopen the dashboard and select Network Drives.
   The dashboard (Start-dashboard.ps1) is not included or modified in this
   update. Its existing Network Drives card should already point to
   NetworkDrives\NetworkDrives_GUI.ps1.

MAP OR REMAP
1. Check P Drive / T Drive, or add one or more custom letter + UNC entries.
2. Click GENERATE COMMAND, preview and COPY COMMAND.
3. Open the *intended* computer in ScreenConnect > Commands > Run Command.
4. Paste the generated text starting with #!ps; run it manually.
5. Read the per-drive SUCCESS - CREATED / SUCCESS - REMAPPED / FAILED / SKIPPED
   entries and the result summary. Record any failure before retrying.
6. A successful `net use` return is NOT an independent test that the remote
   share is reachable. Use Explorer or an authorized access test to confirm.

LIST DRIVES (READ ONLY)
1. Click LIST DRIVES COMMAND. No drive selection is needed.
2. Copy the command and run it in ScreenConnect on the intended computer.
3. The report consolidates visible SMB connections, network FileSystem drives
   and HKCU:\Network remembered entries by drive letter (e.g., A:, T:, W:, Z:).
4. Saved=YES means a RemotePath is saved in the current user's profile;
   Saved=NOT FOUND means no saved RemotePath was found there. This does not
   necessarily imply that the network mapping cannot persist another way.
5. Connection=REPORTED <status> reflects the SMB provider's report;
   NOT VERIFIED means this report did not determine status. Neither status
   is a live accessibility check. Warnings show when an inventory source
   cannot be read, and a mismatch shows both current vs saved paths.
6. No connection is created, deleted, modified or tested by this listing.

NOTES / LIMITATIONS
- Commands act in the logged-on user's context via the already owner-tested
  ScreenConnect manual workflow. No LocalAdmin, Entra search or WinRM in GUI.
- An existing share in use can prevent removal. If an operation fails after
  removal, the original mapping is not restored automatically.
- PowerShell / SMB inventory may not expose every non-SMB provider; the list
  is a best-effort view of connections and persistent mappings.
- No passwords or share credentials are stored by the GUI.
- V1.3 report formatting has been inspected statically. The V1.2 map/remap
  was verified by the owner in ScreenConnect. Validate V1.3 display output in
  ScreenConnect before treating it as a completed operational regression test.

FILES
- NetworkDrives/NetworkDrives_GUI.ps1 : GUI and command generators.
- NetworkDrives/README.txt : this document.
