# Changelog

All notable changes to the Windows Store Offline Environments toolkit.

---

## WinGet workflow · breaking changes

- The connected computer now uses WinGet for packages, dependencies and the requested offline license. No anonymous fallback or automatic acceptance of agreements.
- Keep the shared helper and manifest script with the toolkit. The publisher requires the download receipt, separately trusted manifest hash and an existing dedicated source directory.
- Read declared package dependencies, verify group order, block ambiguous applications and downgrades, and require explicit conversion of native deployment types.
- Retain previous downloads on failure and check file hashes during staging. No share creation or permission changes.
- Block bulk file removal and propagate inventory, verification and distribution errors.

## v2.4

### Offline Store licenses

- `Download-StoreApp.ps1 -WithLicense` also saves the app's offline Store license
  (`<ProductId>_License.xml`) with `winget download -s msstore`. Needs winget 1.8+
  and a Microsoft Entra account with Global, User or License Administrator. Without
  the switch the script prints a hint, since the anonymous download has no license.
- `Publish-MECMStoreApp.ps1`: when a `*_License.xml` is in the package folder, the
  main app gets the script deployment type (`Add-AppxProvisionedPackage
  -LicensePath`, "this version or newer" detection) instead of the native AppX
  type, and the license is staged to the content share. Rerunning on an existing
  app at the same version converts it. With no license the run warns, and the
  summary has a `StoreLicense` column.
- Fixes Microsoft Journal failing to launch offline with `0x803FB017`. Tested on a
  disconnected Windows 11 client through MECM. Devices that already have the
  unlicensed copy still detect it as installed: remove it there first.
- Only the primary app gets the license; the summary shows `NOT APPLIED` when a
  license was found but the app kept its old deployment type (version mismatch
  without `-UpdateExisting`).

### Fixes

- `-DistributeContent` no longer errors when content is already on the
  distribution point. Applications whose deployment type changed in the run get
  `Update-CMDistributionPoint` instead.

---

## v2.3

### Client-side removal scripts for MECM Run Scripts

No change to `Download-StoreApp.ps1`, `Publish-MECMStoreApp.ps1` or
`Remove-MECMStoreApp.ps1` in this release; the ownership marker stays
`[WindowsStoreOfflineToolkit:v2.2]`.

Two new scripts remove Store apps from a device. Both are written for MECM
**Run Scripts** (Local SYSTEM) and end their output with a line starting
`SUCCESS`, `REFUSED` or `FAILED`.

- `Remove-StoreApp.ps1 -Name <exact package name> [-ForceProtected Yes|No]`
  removes one app for all users and deprovisions it. It always refuses
  wildcards, framework packages, packages signed as part of Windows and
  packages another installed package depends on. Apps Windows flags
  NonRemovable are refused unless `-ForceProtected Yes` is passed.
- `Remove-AppInstaller.ps1` force-removes Microsoft.DesktopAppInstaller
  (winget). Windows 11 build 26200 and Server 2025 flag it NonRemovable and
  refuse the supported cmdlets with `0x80070032` / `0x80073CFA`.

The forced path writes temporary `EndOfLife` registry markers under
`HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Appx\AppxAllUserStore`, removes
the package and deletes the markers again. **This bypasses an OS protection and
is not supported by Microsoft.**

Notes:

- When adding `Remove-StoreApp.ps1` to Run Scripts, define the parameters
  `Name` (required) and `ForceProtected` (default `No`) in the console wizard.
- Exit codes are 0 (removed or not present), 1 (failed), 2 (refused). MECM Run
  Scripts shows 0 for success and a generic `-2147467259` (`0x80004005`) for
  any non-zero code, so read the last output line for the detail.
- A device still targeted by a Required deployment of the app gets it
  reinstalled at the next application evaluation.
- Tested on Windows 11 build 26200 only, with no user signed in.

---
## v2.2

### App Installer / winget can be downloaded by name

`Download-StoreApp.ps1`

App Installer (ProductId `9NBLGGH4NNS1`, the package that ships winget) is not
returned by Store search, so `-Id winget` and `-Id Microsoft.DesktopAppInstaller`
ended in "No Store matches". Name input is now resolved in this order: a small
alias table (`winget`, `App Installer`), then a DisplayCatalog lookup of a dotted
package name as `<Name>_8wekyb3d8bbwe`, then Store search as before.

### Framework applications detect "this version or newer"

`Publish-MECMStoreApp.ps1`

The native AppX deployment type detects the exact package version. A device
that already had a newer framework provisioned (for example UI.Xaml 2.8
8.2511.26001.0 when MECM publishes 8.2501.31001.0) was evaluated NotInstalled;
MECM then tried to provision the older package, Windows refused it with
`0x800700B7`, and the Application Group stopped at that member, so the main app
was never evaluated.

Framework applications (VCLibs, .NET Native, UI.Xaml, WindowsAppRuntime) are now
created with a single PowerShell deployment type,
`<App> - Script (version or newer)`, instead of the native AppX one:

- Detection: compliant only when that package name and architecture is
  provisioned for all users (`Get-AppxProvisionedPackage -Online`) at the staged
  version or newer. Per-user or SYSTEM-staged copies do not count.
- Install: `Add-AppxProvisionedPackage -Online -PackagePath .\<file> -SkipLicense`,
  as System, from the package's content folder.

Framework applications are script-only on purpose. MECM treats an application as
present when any of its deployment types detects it, and the native AppX type
detects the exact version registered for any single user. Kept next to the
script type it reported the framework Installed (application `NotUpdated`,
requirement `CompliancePartial`) on a device with nothing provisioned, and MECM
never ran the install.

The script deployment type is created with a new application and when an
application has no deployment type. `-UpdateExisting` re-points it (or adds it)
and removes a native AppX deployment type from that framework application. An
existing, unchanged application is left as it is and the run prints a notice.
`-FrameworkExactVersionOnly` restores the v2.1 behaviour (native AppX,
exact-version detection). `-WhatIf` prints each generated deployment type,
including its detection script. Main applications are unchanged.

---

## v2.1

Two defects, both of the same kind: an operation that reported success while
leaving the environment in a state nobody was told about.

### Version upgrades no longer publish silently

`Publish-MECMStoreApp.ps1`

Applications are named by package identity with **no version**
(`Microsoft.WindowsTerminal`, not `Microsoft.WindowsTerminal 1.24.x`), so a newly
downloaded build matches the application created from the older one.

Before this release, re-running the publisher after downloading a new version:

1. copied the new package to the content share under `v.<newversion>`
2. found the existing application and its deployment type
3. printed **`already exists in MECM with deployment type. Reusing.`** in green
4. changed nothing - no content-location update, no `SoftwareVersion` update

The deployment type still pointed at the previous package, so **devices kept
receiving the old version**, while the operator saw a green success line and
fresh content sitting on the share. The manual console fix was documented in the
deployment guide, but nothing in the run indicated it was now required.

The publisher now compares the staged version against the application's
published `SoftwareVersion`:

- **`-UpdateExisting`** (new switch) updates the deployment type's content
  location via `Set-CMWindowsAppxDeploymentType` and the application's
  `SoftwareVersion` via `Set-CMApplication`, then reminds you to redistribute
  content so distribution points serve the new package.
- **Without it**, the version difference is reported at the point it is found
  *and* repeated in an **ACTION REQUIRED** block at the end of the run, naming
  every affected application as `published X -> staged Y`. A warning printed
  mid-run scrolls away on a multi-application publish; the summary is what stops
  someone walking away believing the new build shipped.
- The closing line is now conditional - `Completed with actions outstanding`
  rather than an unconditional "All applications processed and provisioned
  successfully."

Matching versions still report `Reusing` in green, because there the message is
true.

### Toolkit ownership marker accepts dotted versions

`Remove-MECMStoreApp.ps1`

The remover proves ownership from the `[WindowsStoreOfflineToolkit:vN]`
description marker and **never** from an object's name. Its pattern was
`^\[WindowsStoreOfflineToolkit:v\d+\]\s+`, which matches `v2` but **not** `v2.1`.

Stamping this release's marker without widening that pattern would have made the
remover stop recognising every object the publisher creates - a silent refusal to
clean anything, on a script whose entire safety model rests on that marker. The
pattern is now `v[\d.]+`, which matches both, so objects created by earlier
releases stay removable.

### Documentation

- `README.md` - release badge, an upgrade example, and a warning explaining why
  upgrades need `-UpdateExisting`
- `MECM-Store-App-Deployment-Guide.md` - *Updating to a new version* rewritten
  around the scripted path, with the manual console options kept
- `IA-REVIEW.md` - marker description updated to the dotted form
- Release notes added to each script's comment-based help

### Unchanged by design

- **Detection remains native AppX identity** (`Add-CMAppxDeploymentType`), which
  exposes no version literal and is therefore structurally immune to the
  bundle-versus-inner-version mismatch that produces `0x87D00324` ("installed but
  not detected"). Script-based detection with a version literal would reintroduce
  it.
- **"Provision this application for all users on the device"** stays enabled on
  every deployment type.
- **No application deployment is created.** The publisher creates applications,
  deployment types and Application Groups and distributes content; deploying to a
  collection stays a deliberate console decision.
- `Download-StoreApp.ps1` is functionally unchanged in this release.

---

## v2.0

- Toolkit ownership marker (`[WindowsStoreOfflineToolkit:v2]`) written into
  application and Application Group descriptions, so cleanup can prove ownership
  rather than inferring it from names
- Content-share permission preflight before staging
- Application icons extracted from package payloads
- Console folder hierarchies for Applications and Application Groups
