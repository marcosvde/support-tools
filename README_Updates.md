# Support Tools releases and updates

The first identified release is 1.0.0. The version strip on every main window shows the tool, suite version and build. COPY VERSION copies these details and whether the relevant sources still match the release. A modified or incomplete installation must be reviewed before updating. Earlier distributions are Legacy / unversioned.

## Technician workflow

1. Extract `SupportTools-1.0.0.zip` from the release folder into a writable local installation folder, normally `C:\APPS\EssilorLuxottica Support Tools`. Extract into a new folder when adopting versioning from an older installation; preserve old local catalogs/preferences for review.
2. Open `Launch-Dashboard.vbs`. Scripts run with normal Windows execution policy on x64 Windows PowerShell 5.1. If company policy requires signing, obtain approved signatures; do not override policy.
3. Choose UPDATES on the dashboard. This closes the dashboard while leaving independent tools running. Close the remaining tools after their operations finish. The updater never terminates them.
4. CHECK FOR UPDATES reads the feed, then INSTALL UPDATE verifies the package, backs up managed files, applies it and verifies the result. Reopen the dashboard after success.
5. In Printer Management, select an approved printer and install as before. The preparation worker obtains the selected driver if absent. DOWNLOAD / COPY ZIP obtains only the selected ZIP for ScreenConnect Files. The ZIP retains its package-folder wrapper for the generated endpoint command.

A fresh installation follows the GitHub release channel (`https://github.com/marcosvde/support-tools/releases/latest/download`). SAVE SOURCE in the updater changes it for this installation (for example back to the company share `\\ca.essilor.pvt\dep\it_operations\w11\SupportTools`). The application does not write to the company share. Printer drivers and vendor installers are never part of the GitHub release: they are copied from the update source when it is a folder, otherwise from the company share, or from `PayloadSource` in `update-source.settings.json`.

Downloaded drivers remain under the existing fixed `CorePackages\Printer Drivers` and `CorePackages\Printer Driver Zips` paths. This preserves independent catalog and path validation by the elevated local installer. A verified extracted driver works offline. Each driver archive and every extracted file are bound to hashes in the application's payload manifest. A changed driver cache is refused; preserve/review that folder before replacing it. A recorded previous official cache can be upgraded automatically to a newer pinned driver, preserving the old folder under `CorePackages\Driver Cache History`. Drivers are not downloaded by the elevated helper.

ScreenConnect and Labzilla vendor payloads are separate packages too, fetched when their installation action needs them. Existing matching local payloads remain usable. APP ScreenConnect is limited to the exact owner-attested artifact documented in `ScreenConnect\InstallerProvenance.json`; this is not Windows certificate-chain trust. A different untrusted artifact is refused. No certificates or security policy are installed or changed.

## Publisher workflow

Build locally from the reviewed complete source installation in x64 Windows PowerShell 5.1:

```powershell
& .\Tools\Build-SupportToolsRelease.ps1 -Version 1.0.0 -Output .\output\release-2026-12-03\feed
```

For a later release, increase the version and provide the last published manifest:

```powershell
& .\Tools\Build-SupportToolsRelease.ps1 -Version 1.0.1 -Output .\output\next-feed -BaselineManifest .\output\release-2026-12-03\feed\releases\<previous-build>\files.json
```

The builder snapshots suite/tool metadata and SHA-256 file inventories into the source installation. It creates:

- `releases/<build>/SupportTools-<version>.zip`: initial application installation, including its installed file manifest.
- `application.zip` and `files.json`: the complete small application update and file inventory.
- `delta.zip`, when given a baseline: changed application files only. The updater uses it only when the installed manifest and all baseline files match; otherwise it uses the complete application archive.
- `payloads/driver-<content-id>.zip`: independent packages for the 10 catalog-referenced driver folders. The three unreferenced legacy packages are preserved locally and excluded from the feed.
- Separate immutable ScreenConnect and Labzilla archives. Vendor code and printer drivers are excluded from the application archive.
- `latest.json`: feed pointer written last, after all packages are ready.

After reviewing/testing the local feed, the publisher copies release folders and missing payload files into the company feed, then replaces `latest.json` **last**. Keep previous release folders and immutable payloads so older technicians can still fetch their pinned drivers. Do not rename/reuse a published build or change a package in place. Technicians need read access; publishing access follows the company's existing permissions. SHA-256 checks detect corruption and mismatches; feed ownership remains the authenticity boundary. The tool does not modify share ACLs.

Driver release identities are hashes of their filenames, sizes and contents. A script-only change does not require redistributing drivers. Catalog/review changes are intentional managed release data, while personal settings, logs, runtime state, backups, test data and local export files are preserved. Review local catalog edits before publishing or applying an update.

## Recovery and validation limits

The updater requires a writable installation and refuses reparse-point paths. It holds an exclusive installation lease and checks other local PowerShell processes. Read-only process discovery failures stop the update. After installing this release, windows retain a read lease for their process lifetime, including pending background cleanup.

Each transaction is stored under `.supporttools-updates/<transaction-id>` with `backup/`, `stage/`, and a durable `pending.json` journal. Ordinary failures restore the backup automatically. If Windows or the updater terminates during commit, a transaction without `complete.txt` blocks further updates and tool startup. Close every tool and run:

```powershell
& .\Tools\Restore-SupportToolsUpdate.ps1 -TransactionId '<transaction-id>'
```

Recovery restores only the journal's managed files, verifies the backup hashes, and records completion. It does not restore the deployed AD Agent outside this installation. AD Agent certification remains separately guarded; application updates do not activate tasks, deploy the protected runtime or send email.

Backups and staged archives are kept for review/recovery. They may be removed manually after verification when no transaction is pending. The original installation and legacy drivers have not been destructively cleaned up.

## GitHub Releases channel (optional)

The update source can also be an `https://` address instead of a shared folder, for example `https://github.com/<account>/<repo>/releases/latest/download`. Enter it in the updater (UPDATES > SAVE SOURCE).

- The updater mirrors `latest.json`, the manifest and the package into `%LOCALAPPDATA%\EssilorLuxotticaSupportTools\feed-cache` and then runs the same checks as for a folder: SHA-256 of manifest, archive and every file, managed paths only, increasing versions, transaction with automatic rollback.
- Plain `http://` is refused. Nothing is installed without the user choosing INSTALL UPDATE.
- The dashboard checks the source in the background when it opens and every 30 minutes (only `latest.json` is read) and shows an **UPDATE x.y.z** button when a newer version is published. A failed check stays silent.
- The release carries the application files only (about 0.4 MB). Printer drivers and vendor installers keep coming from the company feed.
- Publish with the **Publish release** workflow (`.github/workflows/publish.yml`): it checks script syntax, runs the offline tests, builds with `Tools\Build-SupportToolsRelease.ps1 -ApplicationOnly` (plus a delta package against the previous release) and creates the GitHub Release.
- Anonymous download needs a **public** repository. A private repository would require every technician computer to hold a token, which this tool does not do. Before making a repository public, review it for internal host names, domains and paths.

## Installing on a technician computer

1. Download `SupportTools-x.y.z.zip` from the latest GitHub release and extract it to any folder (for example Downloads).
2. Double-click `Instalar.cmd`. No administrator rights are needed.
3. The installer verifies every file (SHA-256), copies the application to `%LOCALAPPDATA%\Programs\EssilorLuxotticaSupportTools`, creates Desktop and Start Menu shortcuts, registers the app in Apps & features and opens the dashboard.
4. Updates arrive through the **UPDATE** button of the dashboard. Running a newer `Instalar.cmd` over an existing installation also updates it and keeps its settings.
5. Uninstall from Apps & features (or run `Desinstalar.ps1` in the install folder). Settings and logs under `%LOCALAPPDATA%\EssilorLuxotticaSupportTools` are kept.

Options: `Instalar.ps1 -Target <folder>`, `-NoShortcuts`, `-NoUninstallEntry`, `-NoLaunch`.

## Installations older than 1.2.6

Releases up to 1.2.5 cannot update themselves to newer ones (their update rules reject files added later). Run this once in Windows PowerShell on the computer; it downloads the latest package and runs the installer, keeping the settings:

```powershell
$z = Join-Path $env:TEMP 'SupportTools-latest.zip'; $d = Join-Path $env:TEMP 'SupportTools-latest'; Invoke-WebRequest 'https://github.com/marcosvde/support-tools/releases/latest/download/SupportTools-latest.zip' -OutFile $z -UseBasicParsing; Remove-Item $d -Recurse -Force -ErrorAction SilentlyContinue; Expand-Archive $z $d -Force; & (Join-Path $d 'Instalar.cmd')
```r

From 1.2.7 on, new files in a release are accepted by every installation, so UPDATE works normally.

## Update blocked by "Another PowerShell process is using this installation"

The AD Lockout Monitor Agent runs hidden in the background from the install folder. Installations up to 1.2.20 treated it like an open tool and refused to update while it ran. From 1.2.21 the updater stops the Agent of that installation before updating (other tools and other installations are never touched) and the dashboard starts it again when it reopens.

On an installation up to 1.2.20, run the command above ("Installations older than 1.2.6"): the installer closes the Agent and the open tools, updates and keeps the settings. Or stop only the Agent of the installation, then update normally:

```powershell
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -match 'EssilorLuxotticaSupportTools.*ADLockoutMonitor_Agent\.ps1' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
```
