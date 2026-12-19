# Windows Store Offline Environments

[![PowerShell](https://img.shields.io/badge/PowerShell-5.1%20%7C%207%2B-blue.svg)](https://github.com/PowerShell/PowerShell)
[![Platform](https://img.shields.io/badge/Platform-Windows%2010%20%7C%20Windows%2011-0078D6.svg)](https://www.microsoft.com/windows)
[![MECM / SCCM](https://img.shields.io/badge/Deployment-MECM%20%2F%20SCCM%20%7C%20Intune-238636.svg)](https://learn.microsoft.com/mem/configmgr/)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Release](https://img.shields.io/badge/Release-v2.4-blueviolet.svg)](CHANGELOG.md)

Use this PowerShell toolkit to download Microsoft Store apps and their supporting libraries on a connected Windows PC. Deploy the files to offline clients with Microsoft Configuration Manager (MECM). The [Part 1 guide](docs/video-guides/Part-1-New-Install-Guide.md) walks through Microsoft Journal from download to first launch.

You can download packages without opening the Store app or signing in. For apps that need an [offline Store license](#store-licenses-offline-launch), `-WithLicense` uses WinGet and an organizational Microsoft Entra account.

## Deployment architecture

![The connected PC finds Journal in the Store, requests package links from Windows Update, downloads six packages and retrieves a license. The offline team verifies the files, publishes them through MECM and tests launch.](docs/images/store-offline/Journal-Download-and-Deployment.svg)

[Full size](docs/images/store-offline/Journal-Download-and-Deployment.svg) · [4K PNG](docs/images/store-offline/Journal-Download-and-Deployment.png) · [Visio](docs/images/store-offline/Journal-Download-and-Deployment.vsdx) · [Draw.io](docs/images/store-offline/Journal-Download-and-Deployment.drawio)

### Inside the Store catalog and FE3

Read the top row from left to right. In [Part 1](https://www.youtube.com/watch?v=EG1Fp7MQ0Zw&t=132s), we typed **Microsoft Journal** and ended up with seven files.

| Box in the diagram | What happens on the connected PC |
|---|---|
| **Store catalog** | PowerShell sends the words you typed. You choose Journal from the results. Its product ID, `9N318R854RHH`, lets PowerShell look up the category that Windows Update uses to find Journal. |
| **Windows Update FE3** | FE3 is the Microsoft service that lists available packages and supplies their download links. The script sends structured messages called SOAP requests. Each asks FE3 to start a session, list packages or return file locations. |
| **Content delivery** | PowerShell follows the links. The recorded run saved one Journal bundle and five framework packages containing libraries the app needs. |
| **WinGet + Entra ID** | The optional license step uses a work account to retrieve the seventh file, `9N318R854RHH_License.xml`. The pilot uses that license when offline. |

[Journal download walkthrough](docs/video-guides/How-the-Download-Works.md#deployment-architecture) · [What do POST and GET mean?](docs/video-guides/How-the-Download-Works.md#what-do-post-and-get-mean-here) · [Follow the files across the air gap](docs/video-guides/Part-1-New-Install-Guide.md#what-crosses-the-air-gap) · [Check the install order](docs/video-guides/Part-1-New-Install-Guide.md#how-the-publisher-chooses-the-installation-order) · [Troubleshoot by log](docs/video-guides/Part-1-New-Install-Guide.md#where-to-troubleshoot-a-stalled-deployment)

---

### Highlights & Key Features

- **Direct & Anonymous**: Fetches official packages straight from Microsoft delivery CDNs using anonymous Windows Update tickets.
- **Dependency Resolution**: Automatically resolves and downloads matching framework dependencies (`Microsoft.UI.Xaml`, `Microsoft.VCLibs`, `Microsoft.WindowsAppRuntime`, `Microsoft.NET.Native.Framework`, `Microsoft.NET.Native.Runtime`).
- **x64 Enterprise Default**: Intelligently filters for `x64` and `neutral` architecture packages to minimize download bloat and prevent DISM architecture mismatch errors.
- **MECM Application Group Architecture**: Includes complete guides and scripts for staging native *Windows app package* applications and sequencing them in Application Groups (dependencies first, consuming apps last).
- **Network Resilience**: Built-in 3x retry with backoff for CDN connection dropouts, file size caching, and input redirection safety for automation pipelines.

---

## Tools in this Repository

| Tool / Guide | Description |
|---|---|
| [`Download-StoreApp.ps1`](Download-StoreApp.ps1) | Downloads Store app packages and required framework dependencies directly from Microsoft delivery servers (defaults to `x64`). |
| [`Publish-MECMStoreApp.ps1`](Publish-MECMStoreApp.ps1) | Automates creating native MECM applications with "Provision for all users", stages content to UNC, and builds sequenced **Application Groups**. |
| [`Remove-MECMStoreApp.ps1`](Remove-MECMStoreApp.ps1) | Cleanup utility for testing: removes toolkit-owned Application Groups, Applications, Console Folders, and optional staged UNC content. |
| [`Remove-StoreApp.ps1`](Remove-StoreApp.ps1) | Client-side removal for **MECM Run Scripts**: removes one Store app (exact package name) for all users and deprovisions it. Refuses frameworks, Windows system packages, packages other apps depend on, and apps Windows flags NonRemovable unless `-ForceProtected Yes` is passed. |
| [`Remove-AppInstaller.ps1`](Remove-AppInstaller.ps1) | Client-side forced removal of App Installer (winget) for **MECM Run Scripts**, for Windows builds that flag it NonRemovable. Uses an unsupported method - read the script header first. |
| [`MECM-Store-App-Deployment-Guide.md`](MECM-Store-App-Deployment-Guide.md) | Comprehensive step-by-step guide for creating native MECM applications and sequencing them in an **Application Group**. |
| [`docs/SOP-MECM-Store-App-Deployment.md`](docs/SOP-MECM-Store-App-Deployment.md) | Standard operating procedure from Store download through validation, transfer, MECM publication, pilot and production deployment, updates and removal, with screenshots from a real run. |

---

## Table of Contents

- [Deployment architecture](#deployment-architecture)
- [How it works](#how-it-works)
- [Requirements](#requirements)
- [Quick start](#quick-start)
- [Parameters (Download-StoreApp)](#parameters-Download-StoreApp)
- [Usage examples](#usage-examples)
- [Interactive search](#interactive-search)
- [Understanding the output](#understanding-the-output)
- [Disconnected MECM / Intune workflow](#disconnected-mecm--intune-workflow)
- [Troubleshooting](#troubleshooting)
- [Notes and limitations](#notes-and-limitations)
- [Video companion guides](#video-companion-guides)

---

## How it works

Follow [Journal from the search box to the offline pilot](docs/video-guides/How-the-Download-Works.md) for a worked example with the PowerShell messages, service addresses and an illustrated download sequence.

1. **Find the listing.** Enter a name, Store link, product ID or package family name. A product ID skips name search. PowerShell still looks up the catalog entry to get the Windows Update category.
2. **Find the files.** The script starts a session with Windows Update (`GetCookie`), requests the package list (`SyncUpdates`) and asks where to download each update (`GetExtendedUpdateInfo2`). It pairs filenames with links by matching the file identifiers returned by the service.
3. **Download the packages.** By default the script selects `x64` and `neutral`, skips encrypted copies and keeps the newest returned version per package name, architecture and publisher ID. It can reuse a local file based on size alone.
4. **Verify and transfer.** Check signatures and publishers, then [record the filenames and SHA-256 hashes](docs/video-guides/Part-1-New-Install-Guide.md#2-verify-the-source-and-the-transfer). Verify the received files before publishing.
5. **Deploy and test.** [Publish the ordered group and distribute its content](docs/video-guides/Part-1-New-Install-Guide.md#how-mecm-delivers-journal). Install from Software Center on a clean pilot and open the app with internet access blocked.

---

## Requirements

- Windows with **Windows PowerShell 5.1** or **PowerShell 7+**.
- Outbound internet access to `displaycatalog.mp.microsoft.com`, `fe3.delivery.mp.microsoft.com`, `storeedgefd.dsx.mp.microsoft.com`, and the `*.delivery.mp.microsoft.com` content hosts.
- No admin rights needed to download. (Installing/provisioning the packages later in the offline environment uses admin/SYSTEM rights).

---

## Quick start

Launch with a per-process execution policy bypass:

```powershell
# Download by Store ProductId (defaults to x64 + neutral dependencies)
powershell -ExecutionPolicy Bypass -File .\Download-StoreApp.ps1 -Id 9WZDNCRFJBMP
```

Or run with no `-Id` to interactively search the Microsoft Store by name:

```powershell
powershell -ExecutionPolicy Bypass -File .\Download-StoreApp.ps1
```

---

## Parameters (Download-StoreApp)

| Parameter | Type | Default | Description |
|---|---|---|---|
| `-Id` | string[] | *(prompt)* | One or more Store URLs, ProductIds, PackageFamilyNames, or search terms. If omitted, the script prompts interactively. |
| `-Ring` | string | `Retail` | Release ring: `Retail`, `RP`, `WIS`, `WIF`. |
| `-Arch` | string | `x64` | Architecture filter: `x64` (default), `all`, `x86`, `arm`, `arm64`, `neutral`. |
| `-OutDir` | string | `.\StoreDownloads` | Root output folder. Saved to `OutDir\<App Name>\<version>\`. |
| `-AllVersions` | switch | off | Keep every version returned instead of just the newest build per family. |
| `-IncludeEncrypted` | switch | off | Include encrypted `.eappx*` / `.emsix*` packages (not directly installable). |
| `-MainPackageOnly` | switch | off | Download only the main app package, skipping framework dependencies. Use when targets already have the frameworks. |
| `-LatestFrameworkOnly` | switch | off | Collapse each framework *line* to its newest major (e.g. `.NET.Native.Framework` 1.7 + 2.2 → 2.2 only). |
| `-Force` | switch | off | Re-download even if a matching file is already present. By default, existing files matching expected size are skipped. |
| `-WithLicense` | switch | off | Also save the app's offline Store license (`<ProductId>_License.xml`) next to the packages, using `winget download -s msstore`. Needs winget 1.8+ and a Microsoft Entra account with Global, User or License Administrator. See [Store licenses](#store-licenses-offline-launch). |

A ProductId is the 12-character code in a Store link, e.g. `https://apps.microsoft.com/detail/9WZDNCRFJBMP` → `9WZDNCRFJBMP`.

---

## Usage examples

Search by name and pick from an interactive list:

```powershell
powershell -ExecutionPolicy Bypass -File .\Download-StoreApp.ps1 -LatestFrameworkOnly
```

Download an app and its dependencies (x64 default):

```powershell
powershell -ExecutionPolicy Bypass -File .\Download-StoreApp.ps1 -Id 9WZDNCRFJBMP
```

Fetch all architectures (`x86`, `x64`, `arm`, `arm64`):

```powershell
powershell -ExecutionPolicy Bypass -File .\Download-StoreApp.ps1 -Id 9WZDNCRFJBMP -Arch all
```

Queue several apps at once into a custom root folder:

```powershell
powershell -ExecutionPolicy Bypass -File .\Download-StoreApp.ps1 -Id 9WZDNCRFJBMP, 9N0DX20HK701 -OutDir D:\StorePkgs
```

Download only the main bundle (targets already have dependencies):

```powershell
powershell -ExecutionPolicy Bypass -File .\Download-StoreApp.ps1 -Id 9WZDNCRFJBMP -MainPackageOnly
```

---

## Interactive search

Run with no `-Id` and the script searches the Store and displays numbered choices:

```text
Enter a Store URL, ProductId, or PackageFamilyName for each app.
Press Enter on a blank line when finished.

App: Windows Terminal
App: 

Matches for 'Windows Terminal':
  [1] Windows Terminal           (9N0DX20HK701)
  [2] Windows Terminal Preview   (9N8G5RFZ9XK3)
Pick a number (blank to skip): 1
```

> [!TIP]
> **Which result to pick?**
> - Results are sorted by relevance and popularity - **`[1]` is almost always the official primary app**.
> - Look at the 12-character **ProductId** in parentheses (e.g. `9N0DX20HK701`). You can verify this against the Microsoft Store URL: `https://apps.microsoft.com/detail/9N0DX20HK701`.
> - **Skip search entirely**: If you already have the ProductId or Store URL, pass it directly with `-Id` to bypass interactive prompts:
>   ```powershell
>   .\Download-StoreApp.ps1 -Id 9N0DX20HK701
>   ```

---

## Automate MECM Application Groups (Publish-MECMStoreApp)

To automatically stage packages to your UNC source, create native MECM Applications for each package with **"Provision this application for all users on the device"** enabled, organize console folders (`Application\<App>\v.<Ver>` & `Application Groups\<App>\v.<Ver>`), and bundle them into sequenced **Application Groups**:

```powershell
# Interactive mode (prompts to pick an app, all apps [A], or custom folder):
powershell -ExecutionPolicy Bypass -File .\Publish-MECMStoreApp.ps1

# Batch process ALL downloaded apps in StoreDownloads in one command:
powershell -ExecutionPolicy Bypass -File .\Publish-MECMStoreApp.ps1 -All

# Target a specific app package folder and custom UNC share:
powershell -ExecutionPolicy Bypass -File .\Publish-MECMStoreApp.ps1 `
    -PackagePath ".\StoreDownloads\Windows Terminal\3001.24.11911.0" `
    -ContentShare "\\CM1\Software\Microsoft\Windows Store Apps" `
    -DistributeContent -DPGroupName "All DPs"


# Publish a NEWER build of an app that already exists in MECM:
powershell -ExecutionPolicy Bypass -File .\Publish-MECMStoreApp.ps1 `
    -PackagePath ".\StoreDownloads\Windows Terminal\<new version>" `
    -ContentShare "\\CM1\Software\Microsoft\Windows Store Apps" -UpdateExisting
```

> [!WARNING]
> **Upgrades are not automatic without `-UpdateExisting`.** Applications are named by package identity with no version (`Microsoft.WindowsTerminal`, not `Microsoft.WindowsTerminal 1.24.x`), so a newer build matches the application created from the older one. The publisher stages the new content to the share, but **MECM keeps pointing at the previous package**, so devices continue to receive the OLD version.
>
> The publisher compares the staged version against the application's published `SoftwareVersion` and:
> - with `-UpdateExisting`, updates the deployment type's content location and the `SoftwareVersion` in place, then reminds you to redistribute content;
> - without it, reports the difference and lists every affected application again in an **ACTION REQUIRED** block at the end of the run, because a warning printed mid-run scrolls away on a multi-application publish.
>
> Releases before v2.1 printed `Reusing` in green here and changed nothing, with no indication that a manual console step was outstanding.

```powershell
# Preview actions without making changes (Dry Run):
powershell -ExecutionPolicy Bypass -File .\Publish-MECMStoreApp.ps1 -All -WhatIf
```

> [!TIP]
> **Device-Wide Provisioning**: `Publish-MECMStoreApp.ps1` automatically configures **[X] Provision this application for all users on the device** on every deployment type via the official Configuration Manager AppManagement SDK (`Microsoft.ConfigurationManagement.ApplicationManagement.Win8Installer.dll` and `SccmSerializer`).

> [!IMPORTANT]
> **Content-share permission preflight**: Before writing package content, the publisher checks the SMB share identified by `-ContentShare`. `Everyone` must have at least **Read** and `BUILTIN\Administrators` must have at least **Change**. If either entry is missing, the script shows the missing rights and prompts before granting only those entries with `Grant-SmbShareAccess`. `-WhatIf` previews the grants without changing the share. Explicit Deny entries are never removed automatically, and staging stops if the required permissions remain unavailable. This validates the SMB share ACL only; configure NTFS permissions separately according to organizational policy.

---

## Understanding the output

Files are organized under `OutDir\<App Name>\<version>\` with their full package identity names:

```text
StoreDownloads\
└─ Windows Terminal\
   └─ 3001.24.11911.0\
      ├─ Microsoft.WindowsTerminal_3001.24.11911.0_neutral_~_8wekyb3d8bbwe.msixbundle
      ├─ Microsoft.VCLibs.140.00.UWPDesktop_14.0.33728.0_x64__8wekyb3d8bbwe.appx
      └─ Microsoft.UI.Xaml.2.8_8.2501.31001.0_x64__8wekyb3d8bbwe.appx
```

- Framework packages (`Microsoft.VCLibs.*`, `Microsoft.UI.Xaml.*`, `Microsoft.WindowsAppRuntime.*`, `Microsoft.NET.Native.*`) are **dependencies** required by the main application.
- `.msixbundle` / `.appxbundle` and the dependency `.appx` files are what you import or sideload.
- Re-runs are cached: files matching expected size are skipped automatically. Partial files are cleaned and retried.

---

## Disconnected MECM / Intune workflow

1. **Download**: On an internet-connected staging PC, run `Download-StoreApp.ps1` for each app you need (fetches main package + required dependencies).
2. **Transfer**: Copy the resulting package folders into your disconnected environment.
3. **Deploy via MECM**:
   - **Recommended (Automated)**: Run [`Publish-MECMStoreApp.ps1`](Publish-MECMStoreApp.ps1) to stage UNC content, create applications with device-wide provisioning, and build the sequenced **Application Group**.
   - **Testing Cleanup**: Use [`Remove-MECMStoreApp.ps1`](Remove-MECMStoreApp.ps1) during testing to delete toolkit-owned Application Groups, Applications, Console Folders, and staged packages. Current objects carry a `[WindowsStoreOfflineToolkit:v2.2]` description marker (the remover matches any dotted version, so objects from earlier releases are still recognised); the remover also recognizes the exact legacy descriptions created by earlier releases. Names alone are never treated as proof of ownership.

> [!CAUTION]
> **Removal confirmation and shared frameworks**: When an application or Application Group is selected, the remover discovers its associated frameworks, labels each one **EXCLUSIVE** or **SHARED**, lists any non-selected consumers, and asks whether eligible frameworks should also be deleted. The final plan separates groups, applications, and frameworks and requires the operator to type `REMOVE` exactly unless `-WhatIf` or the explicit unattended `-Force` switch is used. Target applications with `-AppName`; target frameworks with `-FrameworkName` or interactive `FW1`, `FW2`, and similar selectors. Shared frameworks are excluded by default; `-RemoveSharedFrameworks` is the explicit high-risk override.
   - **Manual Console Setup**: Follow the [MECM Store App Deployment Guide](MECM-Store-App-Deployment-Guide.md) to create native *Windows app package* applications and sequence them in an **Application Group**.

### Mental Model: MSI vs. APPX/MSIX (Device-Targeted Deployments)

| Deployment Model | Traditional MSI / EXE | APPX / MSIX - Provisioned (Recommended) | APPX / MSIX - Not Provisioned |
|---|---|---|---|
| **Scope** | Machine / system | Device-wide provisioning | Per-user registration |
| **MECM Concept** | `Install for system` + `Whether or not a user is logged on` | **"Provision this application for all users on the device"** | Provision option is not selected |
| **User Logged On?** | Not required for a system-context deployment | **Not required**. Package is staged/provisioned at the device level so it is available to all users (existing & new) | **Required**. Registration is associated with user context; fails or skips without active user session |
| **Best Mental Model** | Machine install | **Device-wide app provisioning** | Per-user app registration |

> [!IMPORTANT]
> **Recommended Configuration**: For device-targeted offline APPX/MSIX deployments, always enable **"Provision this application for all users on the device"** on the applicable deployment types. This aligns the Store app deployment with a machine-oriented deployment instead of relying on per-user registration.
>
> **Policy / Content Note**: Changing the provisioning setting updates application/CI policy metadata. If the package files on disk did not change, you do **not** need to redistribute content. Simply trigger a **Machine Policy Retrieval & Evaluation Cycle** on target clients.

---

## Store licenses (offline launch)

The anonymous download gets the packages only, with **no Store license**. Many apps don't need one. Apps that check for a Store license install fine without it but **fail to launch offline** with `0x803FB017` (TWinUI event 5961, AppModel-Runtime event 8002). Microsoft Journal is one of them. There is no list of which apps check, so test each app on a disconnected pilot device.

**Get the license** on the connected staging PC (Windows 11; winget sign-in failed on Server 2025 in testing):

```powershell
.\Download-StoreApp.ps1 -Id 9N318R854RHH -WithLicense
```

winget asks you to sign in with a **Microsoft Entra work account** that has the Global Administrator, User Administrator or License Administrator role. The license (`<ProductId>_License.xml`) is saved next to the packages. Without `-WithLicense` you can run `winget download --id <ProductId> -s msstore` yourself and copy the `*_License.xml` into the version folder. If the XML is missing, check WinGet's output, sign-in and account role. The publisher may also restrict offline licensing.

**Publish with the license.** When a `*_License.xml` is in the folder, `Publish-MECMStoreApp.ps1` gives the main app a script deployment type that runs `Add-AppxProvisionedPackage -LicensePath`, with "this version or newer, provisioned for all users" detection, and removes the native AppX deployment type (which can't carry a license). The license is copied to the content share with the package. Only the primary app gets the license; dependencies are unchanged. With no license file, publish works as before and prints a warning.

Detection only checks that the version is provisioned, not that it is licensed. A device that already received the app **without** a license keeps reporting it as installed, so remove the app there first and let the deployment reinstall it.

> [!IMPORTANT]
> The license file is issued to your tenant. Move it and verify it with the packages, and don't publish it or share it outside your organization.

---

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `… is not digitally signed` | Run `Get-ChildItem -Recurse \| Unblock-File` or launch with `powershell -ExecutionPolicy Bypass -File …`. |
| `Could not resolve a ProductId from '<name>'` | The input was treated as a literal id. Run with no `-Id` and search by name, or pass the 12-char ProductId directly. |
| `No Store matches for 'winget'` (or another Microsoft package name) | Some products, such as App Installer (which ships winget), are hidden from Store search. The script maps `winget` / `App Installer` to ProductId `9NBLGGH4NNS1` and tries dotted package names such as `Microsoft.DesktopAppInstaller` as a Microsoft PackageFamilyName before searching. For other hidden apps, pass the ProductId or full PackageFamilyName (`Name_publisherId`). |
| `Resolved 0 downloadable packages for arch 'x64'` | The app may only ship a 32-bit or neutral package. Try `-Arch all`. |
| `Connection timed out / failed to respond` | Transient CDN issue. `Download-StoreApp.ps1` will retry automatically up to 3 times with backoff. |
| `No WuCategoryId found …` | The product is not delivered through Store update services (e.g. paid Win32 listings). |
| App installs but won't open offline; TWinUI 5961 / `0x803FB017` | No Store license. Download it with `-WithLicense` and republish (see [Store licenses](#store-licenses-offline-launch)). Devices that already have the unlicensed copy still detect it as installed: remove it first (for example with `Remove-StoreApp.ps1`), then let the deployment reinstall it. |
| Raw `SyncUpdates-dump.xml` written | Response shape was unexpected; check the saved dump for details. |

---

## Notes and limitations

- Downloads **free** Store packages only. It does not bypass licensing for paid apps. Offline licenses come only from your own tenant through winget.
- Uses Microsoft delivery endpoints.
- Results can be **region-filtered**; some apps only appear for certain markets.

---

## Video companion guides

Step-by-step guides, copy-paste commands and the `PackageManifest.ps1` hash helper for the MECM with Shawn video series live in [docs/video-guides](docs/video-guides/README.md).

## License

MIT - see [LICENSE](LICENSE).
