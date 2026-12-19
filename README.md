# Windows Store Offline Environments

[![PowerShell](https://img.shields.io/badge/PowerShell-5.1%20%7C%207%2B-blue.svg)](https://github.com/PowerShell/PowerShell)
[![Platform](https://img.shields.io/badge/Platform-Windows%2010%20%7C%20Windows%2011-0078D6.svg)](https://www.microsoft.com/windows)
[![MECM / SCCM](https://img.shields.io/badge/Deployment-MECM%20%2F%20SCCM%20%7C%20Intune-238636.svg)](https://learn.microsoft.com/mem/configmgr/)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
[![Release](https://img.shields.io/badge/Workflow-WinGet-blueviolet.svg)](CHANGELOG.md)

Use this PowerShell toolkit to download Microsoft Store apps and their supporting libraries on a connected Windows PC. Deploy the files to offline clients with Microsoft Configuration Manager (MECM). The [Part 1 guide](docs/video-guides/Part-1-New-Install-Guide.md) walks through Microsoft Journal from download to first launch.

## Get the app on a connected Windows 11 PC

Use [WinGet 1.8 or later](https://learn.microsoft.com/en-us/windows/package-manager/winget/download) from App Installer. [Microsoft's offline distribution guidance](https://techcommunity.microsoft.com/blog/intunecustomersuccess/downloading-microsoft-store-apps-using-windows-package-manager/4208020) explains that the publisher must allow organizational offline distribution of the packaged app. Check your agreement and device scope before distributing it. Free pricing alone does not establish permission.

The following is the standalone Microsoft command for the Journal example. It illustrates what WinGet does. **For the MECM workflow below, run the wrapper once instead.** The wrapper adds the receipt and verification files the publisher needs.

```powershell
winget --version
winget search "Microsoft Journal" --source msstore
winget download --id 9N318R854RHH --exact --source msstore --architecture x64 --platform Windows.Desktop --download-directory .\Journal
```

Review the agreements and sign in when prompted. To generate the offline license, Microsoft lists the Entra **License Administrator**, **User Administrator** or **Global Administrator** role. If the publisher disallows offline distribution, stop and ask about an enterprise installer. The toolkit does not retry through anonymous Windows Update requests.

## Prepare a verified release

Keep the repository together, including [StorePackage.ps1](StorePackage.ps1) and [PackageManifest.ps1](docs/video-guides/PackageManifest.ps1). Run from the toolkit directory.

```powershell
$result = .\Download-StoreApp.ps1 -Id 9N318R854RHH -Arch x64
$result | Format-List Directory, ManifestHash
```

The downloader passes one exact product ID to WinGet. A search term runs WinGet search and prompts for an ID. Use an ID in automation. WinGet retrieves the app, dependencies and offline license in one operation. The script checks signatures, reads the package manifests and checks the XML filename against the requested product. Check the displayed identity, publisher and app terms yourself. These technical checks cannot establish a license entitlement.

- **Defaults** include the offline license. The old `-WithLicense` switch still works. Use `-SkipLicense` only if your rights and the app permit deployment without the XML. It omits the license request and cannot grant distribution rights.
- **Output** goes to `StoreDownloads\<ProductID>-<arch>\<version>`. Each flat release contains the package files, requested license, `StoreRelease.json` and `manifest-sha256.csv`. Supported desktop targets are x64, x86 and arm64, one per download.
- **Refresh** with `-Force` only after reviewing a changed release. A failed download leaves the verified folder in place. A successful replacement retains the previous version under a separate backup path. Protect offline license files and keep backups out of source control.

## Publish on the disconnected side

Transfer the entire version folder by your approved process. Send the **manifest hash separately through a trusted channel**. Never recreate the manifest from the received copy. Provision a dedicated UNC folder for the site and publishing account. The publisher cannot create shares or grant access.

```powershell
$dir = Read-Host 'Full path to the received version folder'
$trusted = Read-Host 'Trusted SHA-256 from the connected computer'
$share = Read-Host 'Existing dedicated UNC subfolder'
$publish = @{ PackagePath = $dir; ManifestHash = $trusted; ContentShare = $share; Arch = 'x64' }
.\Publish-MECMStoreApp.ps1 @publish -WhatIf
# Review the proposed order, license and paths before running the next command.
.\Publish-MECMStoreApp.ps1 @publish
```

The preview checks the input and prints the local plan. It does not query the site. A real run requires the Configuration Manager console and the trusted hash for each release. The publisher checks the existing application and group identities, versions and deployment types before staging. It compares file hashes even for same-size files and stops on a conflicting version folder. Read back the group in the console before deploying.

- `-UpdateExisting` allows upgrades of toolkit-owned applications. Downgrades and unmarked name collisions stop the run. `-ConvertDeploymentType` separately authorizes conversion of a single native deployment type to the script type. Review affected deployments first.
- `-All` processes the discovered version folders. Supply approved hashes as an array to `-ManifestHash`. Prefer an explicit version folder when several releases of the same product exist.
- `-DistributeContent -DPGroupName 'Pilot DPs'` requests distribution. Verify **Monitoring → Distribution Status → Content Status** before deploying to a pilot collection. Confirm installation and launch using a clean offline profile.
- `Remove-MECMStoreApp.ps1 -All -RemoveStagedContent` is blocked. Targeted file cleanup requires a single exact main app, its verified release, the original share and confirmed removal. Shared frameworks and other release folders stay in place. Preview with `-WhatIf` first.

## Migration from the recorded version

The v2 video used a custom Store catalog and Windows Update FE3 client. The current downloader uses WinGet for the entire acquisition. The previous ring, encrypted, all-version and partial-package switches no longer apply. Reacquire legacy folders using WinGet before publishing with the new scripts. A CSV made from an old folder cannot replace the acquisition receipt.

## Deployment architecture

**Recorded v2 workflow.** The diagram matches the video. In the current scripts, WinGet handles the entire connected download. The application group, distribution and pilot stages remain relevant. [Follow the original PowerShell and FE3 exchange](docs/video-guides/How-the-Download-Works.md).

![The connected PC finds Journal in the Store, requests package links from Windows Update, downloads six packages and retrieves a license. The offline team verifies the files, publishes them through MECM and tests launch.](docs/images/store-offline/Journal-Download-and-Deployment.svg)

[Full size](docs/images/store-offline/Journal-Download-and-Deployment.svg) · [4K PNG](docs/images/store-offline/Journal-Download-and-Deployment.png) · [Visio](docs/images/store-offline/Journal-Download-and-Deployment.vsdx) · [Draw.io](docs/images/store-offline/Journal-Download-and-Deployment.drawio)

## Tools in this Repository

| Tool / Guide | Description |
|---|---|
| [`Download-StoreApp.ps1`](Download-StoreApp.ps1) | Collects a signed release, dependencies and requested license using WinGet. |
| [`Publish-MECMStoreApp.ps1`](Publish-MECMStoreApp.ps1) | Automates creating native MECM applications with "Provision for all users", stages content to UNC, and builds sequenced **Application Groups**. |
| [`Remove-MECMStoreApp.ps1`](Remove-MECMStoreApp.ps1) | Cleanup utility for testing: removes toolkit-owned Application Groups, Applications, Console Folders, and optional staged UNC content. |
| [`Remove-StoreApp.ps1`](Remove-StoreApp.ps1) | Client-side removal for **MECM Run Scripts**: removes one Store app (exact package name) for all users and deprovisions it. Refuses frameworks, Windows system packages, packages other apps depend on, and apps Windows flags NonRemovable unless `-ForceProtected Yes` is passed. |
| [`Remove-AppInstaller.ps1`](Remove-AppInstaller.ps1) | Client-side forced removal of App Installer (winget) for **MECM Run Scripts**, for Windows builds that flag it NonRemovable. Uses an unsupported method - read the script header first. |
| [`MECM-Store-App-Deployment-Guide.md`](MECM-Store-App-Deployment-Guide.md) | Historical step-by-step guide for creating native MECM applications and sequencing them in an **Application Group**. |
| [`docs/SOP-MECM-Store-App-Deployment.md`](docs/SOP-MECM-Store-App-Deployment.md) | Historical operating procedure from Store download through validation, transfer, MECM publication, pilot and production deployment, updates and removal, with screenshots from a real run. |

---

## Offline tests

Run `pwsh -NoProfile -File ./tests/Offline.Tests.ps1` with PowerShell 7. The tests use synthetic packages and mock WinGet. On Linux they also simulate an existing MECM group and a distribution error. No live site is needed.

## Video companion guides

Step-by-step guides, copy-paste commands and the `PackageManifest.ps1` hash helper for the MECM with Shawn video series live in [docs/video-guides](docs/video-guides/README.md).

## License

MIT - see [LICENSE](LICENSE).
