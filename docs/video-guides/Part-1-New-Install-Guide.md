# Part 1 guide: deploy a new Store app without internet
**MECM with Shawn • companion guide for Part 1 (new deployment)**

The pilot has two acceptance tests. Did Software Center finish installing the group? Can the intended user actually open the app with the network block in place?

| Microsoft Journal 1.25336.1113.0 | Install | Launch offline |
|---|---|---|
| With its Store license (CLIENT4) | Installed | Opened |
| Without the license (CLIENT1, earlier test) | Installed | Failed with 0x803FB017 |

In this lab, a firewall rule blocked outbound internet access on the clients. They could still reach CM1. In production, follow your approved process for crossing the boundary between the connected and offline networks.

**Disclosure.** CLIENT4 already had Journal's license cached from earlier testing (Windows keeps it after the app is removed). On a clean client (CLIENT3), the same install method (`Add-AppxProvisionedPackage` with `-LicensePath`) made Journal launch offline in the lab. The "without the license" clip is from CLIENT1.

## Deployment architecture

![The connected PC finds Journal in the Store, requests package links from Windows Update, downloads six packages and retrieves a license. The offline team verifies the files, publishes them through MECM and tests launch.](../images/store-offline/Journal-Download-and-Deployment.svg)

[Full size](../images/store-offline/Journal-Download-and-Deployment.svg) · [4K PNG](../images/store-offline/Journal-Download-and-Deployment.png) · [Visio](../images/store-offline/Journal-Download-and-Deployment.vsdx) · [Draw.io](../images/store-offline/Journal-Download-and-Deployment.drawio)

### Inside the Store catalog and FE3

**The top row shows four jobs on the connected PC.** The Store catalog identifies Journal. FE3, a Windows Update service, tells PowerShell which packages are available and where to find them. Microsoft's delivery servers supply the files. WinGet uses your organization's account to get the license.

If you're following the video, [start the lab below](#1-get-the-tools). For a closer look, [see what PowerShell sends and what each reply means](How-the-Download-Works.md#deployment-architecture).

### What crosses the air gap

The lab started with **one app bundle, five framework packages and one license**. The frameworks supply shared libraries Journal uses. Treat these counts as an example for this release.

| Stage | What to check |
|---|---|
| Connected PC | Check the package signatures and publishers. Confirm the license file is present. Create a manifest, a CSV inventory of the seven filenames and their SHA-256 hashes. |
| Approved transfer | Move the seven files **plus the CSV**. Keep the CSV's own hash separately through a trusted channel. The download links, Windows Update session cookie and sign-in credentials stay on the connected side. |
| Receiving PC | Check the CSV against its trusted hash. Then verify the seven files against the CSV before publishing. If you reuse content on a network share, check it too. The [publisher](../../Publish-MECMStoreApp.ps1#L1330-L1375) can skip a file based on size alone. |

[Verification commands](#2-verify-the-source-and-the-transfer) · [Application Group order](#how-the-publisher-chooses-the-installation-order) · [How MECM delivers Journal](#how-mecm-delivers-journal) · [Troubleshooting logs](#where-to-troubleshoot-a-stalled-deployment)

## 1. Get the tools

- The [Windows Store Offline Environments repository](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments) contains the download and publishing scripts. The video used **v2.4**, downloaded as a master ZIP. Record which release you use.
- The separate [PackageManifest.ps1](PackageManifest.ps1) helper comes with this guide. Save it as `C:\StoreApps\PackageManifest.ps1`.
- You need a connected **Windows 11** staging machine (in the lab, winget's sign-in for the license failed on Windows Server 2025), a Configuration Manager environment with Application Groups, access to the source share and distribution point, and a disposable pilot client with the intended network policy. Application Groups left pre-release in [Configuration Manager 2111](https://learn.microsoft.com/en-us/intune/configmgr/core/plan-design/changes/whats-new-in-version-2111).
- Check that each app permits your intended deployment. The toolkit's MIT license applies to the scripts. Each app has its own terms.
- **Client setting: PowerShell execution policy.** The deployment types use unsigned PowerShell detection scripts. A new site's **Default Client Settings → Computer Agent → PowerShell execution policy** is **All Signed**, which makes detection fail with `0x87d00327` (AppDiscovery.log) and leaves Software Center showing *No items found*. Set it to **Bypass** in a client setting that applies to the pilot, then refresh machine policy. From the site drive, for the default settings: `Set-CMClientSettingComputerAgent -DefaultSetting -PowerShellExecutionPolicy Bypass`

Choose **Code → Download ZIP**, extract to a short path and inspect the downloaded scripts. In an elevated PowerShell session, work only in the reviewed toolkit directory. Follow your organization's script execution policy. On a default Windows 11 install the scripts are blocked ("running scripts is disabled on this system"); allow them for this session only with `Set-ExecutionPolicy -Scope Process RemoteSigned -Force`.

```powershell
Set-Location 'C:\StoreApps\Windows-Store-Offline-Environments-master'
# Only after reviewing and trusting this download
Get-ChildItem -Recurse -File | Unblock-File
Set-ExecutionPolicy -Scope Process RemoteSigned -Force
.\Download-StoreApp.ps1 -WithLicense
```

Enter `Microsoft Journal`, press Enter, then submit a blank line. Pick the result with product ID `9N318R854RHH`. You can also enter the Store link or product ID directly.

### How the download works

[At 2:12](https://www.youtube.com/watch?v=EG1Fp7MQ0Zw&t=132s), watch the PowerShell output. Each message tells you where the script is in the diagram.

| Console output | What it means |
|---|---|
| `Matches for 'Microsoft Journal'` | PowerShell sent the search words in a web request called **POST**. Choose the listing. PowerShell then uses **GET** to read the product details at the address for that ID. |
| `ProductId` and `CategoryId` | The Store returned the listing ID and the Windows Update category that connects the listing to the available packages. |
| `Getting FE3 cookie ...` | PowerShell is asking for a temporary session value. You don't need to open the Store app or sign in for this step. |
| `Syncing updates (ring: Retail) ...` | PowerShell is asking for the packages available in the normal release channel. This query doesn't install updates. |
| `Found 6 package(s)` | The script has selected the files. Watch for `Downloading` or `Already present` for each package. |
| `Store license saved` | Confirm `9N318R854RHH_License.xml` is in the same folder as the packages. A final `Done` line alone doesn't confirm the license arrived. |

[See the exact search text and the catalog address](How-the-Download-Works.md#what-do-post-and-get-mean-here) or [troubleshoot the last successful request](How-the-Download-Works.md#network-paths-behind-the-arrows).

### The Store license (`-WithLicense`)

Many Store apps (Windows Terminal, for example) run offline without a license. Some, like Journal, install but won't launch offline without one: activation fails with `0x803FB017` (TWinUI event 5961). `-WithLicense` also runs `winget download` against the `msstore` source. When WinGet returns a license, the script saves `<ProductId>_License.xml` next to the packages.

- **Which account.** winget needs your **organization's Microsoft Entra work account**, not a personal Microsoft account, with the **Global Administrator, User Administrator or License Administrator** role. A dedicated admin account is a good fit. If Windows is already signed in with a suitable account, winget uses it silently; otherwise it prompts.
- **Treat the license file as sensitive.** It's issued to your tenant. Keep it with the packages and don't publish it.
- **When to use it.** You can use it for every app, or only for apps that fail the offline launch test. Look for `Store license saved` and confirm the XML is present. If it's missing, check WinGet's output, sign-in and account role. The publisher may also restrict offline licensing.
- **Needs winget 1.8 or later.** Check with `winget --version`. A fresh Windows 11 can ship 1.6, where `-WithLicense` fails with `0x8a15005e` ("The server certificate did not match any of the expected values") and the script's warning suggests a publisher or sign-in problem instead. Installing the latest App Installer from `aka.ms/getwinget` on its own can fail with `0x80073CF3` because it needs Windows App Runtime 1.8. What worked: download App Installer with the toolkit, install each framework on its own, then App Installer by itself (passing the frameworks together with `-DependencyPath` also failed with `0x80073CF3`):

  ```powershell
  .\Download-StoreApp.ps1 -Id 9NBLGGH4NNS1 -OutDir C:\StoreApps\AppInstallerUpdate
  $f = Get-ChildItem C:\StoreApps\AppInstallerUpdate -Recurse -File
  $f | Where-Object { $_.Name -notlike 'Microsoft.DesktopAppInstaller*' -and $_.Extension -in '.appx','.msix' } |
    ForEach-Object { Add-AppxPackage $_.FullName }
  Add-AppxPackage ($f | Where-Object Name -like 'Microsoft.DesktopAppInstaller*').FullName -ForceApplicationShutdown
  winget --version
  ```

  See [Store licenses](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments#store-licenses-offline-launch) in the README.

## 2. Verify the source and the transfer

Set the version path to the one you actually downloaded. **Optional:** the signature check is a quick extra for the packages (the license is an XML file, so it has no Authenticode signature). The SHA-256 manifest that follows covers all the files, the license included, and is what confirms the files you transfer match what you downloaded. Inspect the [signature and publisher](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.security/get-authenticodesignature) for every package. Investigate missing, unexpected or invalid signatures before continuing.

```powershell
$dir = '.\StoreDownloads\Microsoft Journal\1.25336.1113.0'
Get-ChildItem "$dir\*" -File -Include *.appx,*.msix,*.appxbundle,*.msixbundle |
  Get-AuthenticodeSignature |
  Format-Table Status, @{n='File';e={Split-Path $_.Path -Leaf}},
    @{n='Signer';e={$_.SignerCertificate.Subject}} -AutoSize -Wrap

# Trusted staging computer only
& 'C:\StoreApps\PackageManifest.ps1' -Mode Create -Directory $dir
```

Create writes `manifest-sha256.csv` in the flat version folder. In the recorded run it recorded seven files: six packages and the license. A rerun replaces that file. The helper expects no subfolders or symbolic links. Keep the script outside this directory.

**Protect the manifest separately.** For example, record the following digest through an independently authenticated channel before transfer.

```powershell
(Get-FileHash -LiteralPath (Join-Path $dir 'manifest-sha256.csv') -Algorithm SHA256).Hash
```

Transfer the version directory and CSV through the approved process. On the receiving computer, set `$dir` to the received directory. Recompute the CSV digest and compare it to the trusted value. Stop if the digest differs or you cannot authenticate it. Then run Verify from the toolkit folder.

```powershell
& 'C:\StoreApps\PackageManifest.ps1' -Mode Verify -Directory $dir
```

Verify reads the CSV in the folder and compares filename and hash pairs in both directions. Recreating the manifest at the destination would hide changes. The helper checks consistency and cannot authenticate its own CSV.

**What the video demonstrates.** I copied the Journal folder to a scratch directory, ran Create and Verify there, then renamed one VCLibs package in the copy. Verify reported both the unexpected and missing names. The hash stayed the same. **If Verify fails in production**, don't publish the transferred files: something changed after you recorded the hashes (a bad copy, a failing USB drive, or tampering). Delete the copy, redownload on the connected computer and verify again. In production, publish from the verified received copy.

## 3. Publish and check the result

Use PowerShell with the Configuration Manager console module available. Make sure `$dir` still points to your verified package folder. Preview the plan and check the destination share before running the second command. The publisher changes location to the site drive and doesn't change back, so use full paths if you rerun anything.

```powershell
.\Publish-MECMStoreApp.ps1 -PackagePath $dir -WhatIf
# After reviewing the proposed changes
.\Publish-MECMStoreApp.ps1 -PackagePath $dir
```

- **Content share.** The script suggests a default from the shares on the site server; press Enter to accept it or type another UNC path. It can create the share, and adds **Everyone: Read** and **BUILTIN\Administrators: Change** at the share level if missing. Review the share's access rules with its owner before publishing, and stop if the grants exceed policy. NTFS permissions still apply. The script skips an existing staged file when its length matches, which isn't a hash check, so compare reused staged files against your authenticated hashes.
- **Preview caveat.** WhatIf can print Success and say it would create apps the real run reuses. Confirm the actual results in the console.
- **Journal's licensed deployment type.** Because `9N318R854RHH_License.xml` was in the folder, the publisher gave Journal (the primary app only) a script deployment type, **Microsoft.MicrosoftJournal - Script (version or newer)**, instead of the native AppX one. It runs as System:

  ```
  powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Add-AppxProvisionedPackage -Online -PackagePath '.\<bundle>.msixbundle' -LicensePath '.\9N318R854RHH_License.xml' | Out-Null"
  ```

  Its detection script checks that this version or newer is provisioned for all users. The license is staged to the content share with the packages, and the summary's **StoreLicense** column shows **Yes**. If there's no license file, the column shows **No**; **NOT APPLIED** means a license was found but couldn't be applied, so check the output above it.
- **Frameworks.** Framework apps the current toolkit creates get a script deployment type that installs with `Add-AppxProvisionedPackage -SkipLicense` and accepts that version or newer. **Reused** framework apps keep their existing detection. In this run, both VCLibs apps (`Microsoft.VCLibs.140.00` and `Microsoft.VCLibs.140.00.UWPDesktop`) came from an older toolkit run and still had exact-version detection, so the output printed a NOTE: devices with a newer version provisioned will fail with 0x800700B7. Rerunning with `-UpdateExisting` at the same version **won't** convert them. See [Replace an exact-version framework deployment type](#replace-an-exact-version-framework-deployment-type) below.
- **Application Groups.** Open the group's properties and check the sequence on the **Application Group** tab. In the lab, five frameworks preceded Journal.

### How the publisher chooses the installation order

The download gives you the files. [Publish-MECMStoreApp.ps1](../../Publish-MECMStoreApp.ps1) decides how to order them in the MECM Application Group. The order in which the files finished downloading has no effect.

1. **Read the package names.** Point `-PackagePath` at one verified app version folder. The publisher searches its subfolders for AppX and MSIX files and bundles, parses their filenames, and filters by architecture. Keep the original filenames.
2. **Assign a tier.** [Get-PackageTier](../../Publish-MECMStoreApp.ps1#L204-L216) checks each package name against the patterns below. The first match wins. The publisher [sorts by ascending tier, then by package name](../../Publish-MECMStoreApp.ps1#L1257-L1309).
3. **Stage the files.** The publisher copies frameworks to shared `_Frameworks` folders by name, version and architecture. It stages the main app in its own version folder and copies the license XML there when present. The XML travels with the app and takes no separate installation step.
4. **Build the group.** The publisher creates or reuses an MECM Application for each package. It passes the ordered application names to [New-CMApplicationGroup](../../Publish-MECMStoreApp.ps1#L1609-L1645) for a new group.

| Tier | Package name contains | Position in the Journal example |
|---|---|---|
| 1 | `VCLibs` or `CRT` | 1. VCLibs 140.00, then 2. VCLibs 140.00 UWPDesktop |
| 2 | `NET.Native.Runtime` | 3. .NET Native Runtime |
| 3 | `NET.Native.Framework` | 4. .NET Native Framework |
| 4 | `UI.Xaml` | 5. UI.Xaml |
| 5 | `WindowsAppRuntime` or `WinAppRuntime` | Absent |
| 6 | `PlayReady`, `DirectX` or `SecOps` | Absent |
| 10 | Any other name | 6. Microsoft Journal |

**Check the proposed order before deploying.** Run the `-WhatIf` command above and review **Discovered Packages (Ordered for Deployment)**. The script uses naming rules and does not build a dependency graph from package manifests. An unfamiliar framework can land in tier 10 alongside the app. The first tier 10 entry becomes the primary app, so check the group name and license target too. If a prerequisite is missing or misclassified, resolve it before publishing.

For an existing group, the script calls `Set-CMApplicationGroup -AddApplication`. Existing members can retain their previous order. Open the group's **Application Group** tab, confirm that prerequisites precede the app, and correct the sequence if needed. Test installation and launch on a clean pilot so preinstalled frameworks cannot mask missing dependencies.

### Replace an exact-version framework deployment type

Do this in the console for each framework app the NOTE names, then test on a client with newer libraries:

1. Open a framework app the current toolkit created (for example **Microsoft.UI.Xaml.2.8 (x64)**) and look at its script deployment type: the **Programs** tab (install command) and **Detection Method** (custom PowerShell script). Use it as the pattern.
2. On the VCLibs app, add a **Script Installer** deployment type with the same content location as the existing one. Install program: `powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Add-AppxProvisionedPackage -Online -PackagePath '.\<the .appx file>' -SkipLicense | Out-Null"`. On **User Experience**, choose **Install for system** and **Whether or not a user is logged on**.
3. For detection, copy the pattern's PowerShell script and change the package name, architecture and minimum version to the VCLibs package's.
4. Delete the old native AppX deployment type (or move the new one to priority 1), then distribute content.

## 4. Pilot deployment

Run the collection commands from your Configuration Manager site drive. Replace the sample name, device and limiting collection as appropriate. Use an isolated pilot and confirm its membership before deploying.

```powershell
New-CMDeviceCollection -Name 'Microsoft Journal - Pilot' -LimitingCollectionName 'All Systems'
Add-CMDeviceCollectionDirectMembershipRule -CollectionName 'Microsoft Journal - Pilot' `
  -ResourceId (Get-CMDevice -Name CLIENT4).ResourceID
Get-CMDeviceCollectionDirectMembershipRule -CollectionName 'Microsoft Journal - Pilot' |
  Select-Object RuleName, ResourceID
```

Right-click the Application Group, choose **Deploy**, select the pilot, add the distribution point on **Content**, then choose **Install** and **Available**. Before starting the pilot, check each member under **Monitoring → Distribution Status → Content Status**. The wizard's success banner confirms only that the deployment was created. (`Publish-MECMStoreApp.ps1 -DistributeContent -DPGroupName '<group>'` can also distribute the content for you.)

## 5. Test installation and launch separately

The site server used port 80 in this lab. Use the endpoint and port appropriate for your environment. These probes test only those connections. The firewall policy establishes the broader restriction. In a lab where the site systems are on 10.0.0.0/24, this outbound rule on the pilot blocks everything else (adjust the ranges to your subnet):

```powershell
New-NetFirewallRule -DisplayName 'Lab - block internet' -Direction Outbound -Action Block `
  -RemoteAddress 0.0.0.0-9.255.255.255,10.0.1.0-255.255.255.255
Test-NetConnection www.microsoft.com -Port 443 -InformationLevel Quiet
Test-NetConnection CM1 -Port 80 -InformationLevel Quiet
(Get-AppxPackage -Name *Journal*).Count
```

Refresh machine policy if necessary. In Software Center, select the pilot group and choose Install. Check the current user's registration and dependencies, then launch the app from Start.

```powershell
Get-AppxPackage -Name *Journal* | Select-Object Name, Version, SignatureKind
(Get-AppxPackage -Name *Journal*).Dependencies | Select-Object Name, Version
```

Journal opened with the firewall block still in place.

**If an app installs but won't open offline**, check the latest activation event right after the attempt (on a busy machine, inspect several):

```powershell
Get-WinEvent -LogName Microsoft-Windows-TWinUI/Operational -MaxEvents 20 |
  Where-Object Message -Match 'MicrosoftJournal' |
  Format-List TimeCreated, Id, Message
```

`0x803FB017` (TWinUI event 5961) is the Store license check. Download the license with `-WithLicense` and republish. Devices that already have the unlicensed copy still detect it as installed: remove it first (for example with `Remove-StoreApp.ps1`), then let the deployment reinstall it.

**About the `[WindowsStoreOfflineToolkit:v2.2]` text** in the application and group descriptions: it's a fixed ownership marker that `Remove-MECMStoreApp.ps1` looks for, not the toolkit version.

Validate each app and version with the actual user profile, network restrictions and required features before wider deployment.

## MECM delivery and diagnostics

### How MECM delivers Journal

The publisher stages the files on the source share. The site reads them and distributes them to the **distribution point (DP)**. After you deploy the group to the pilot collection, the client requests policy from the **management point**. When the user chooses Install in Software Center, the client asks for content locations, downloads missing files and checks each group member in order.

**Publishing creates the applications. Distribution copies their content. Deployment makes the group available to a collection.** The publisher [loads the Configuration Manager module and connects to a CMSite drive](../../Publish-MECMStoreApp.ps1#L1158-L1215). It creates or reuses applications and builds the group. The [optional distribution step](../../Publish-MECMStoreApp.ps1#L1664-L1705) targets `-DPGroupName` when supplied, otherwise it uses the site server name as the DP. Confirm that server actually hosts the DP role. The pilot collection still needs a deployment.

**The client requests content when needed.** The management point returns eligible sources based in part on boundary groups and deployment settings. In this example, the client retrieves the files from the DP. A cached package or another eligible source can change the observed traffic. See [Microsoft's content location guidance](https://learn.microsoft.com/en-us/intune/configmgr/core/plan-design/hierarchy/fundamental-concepts-for-content-management).

**Windows provisions the app locally.** For licensed Journal, the [generated deployment type](../../Publish-MECMStoreApp.ps1#L744-L780) runs as SYSTEM and supplies the XML to `Add-AppxProvisionedPackage -Online -LicensePath`. Here `-Online` selects the running Windows installation. The detection script checks the provisioned package name, architecture and minimum version. A successful detection can coexist with an activation failure, so test the intended user's first launch on a clean pilot.

### Where to troubleshoot a stalled deployment

| Last successful step | Check next |
|---|---|
| MECM created the group | Under **Monitoring → Distribution Status → Content Status**, verify every member on the pilot DP. Check `distmgr.log` on the site server for processing errors. |
| Content reached the DP but Software Center shows nothing | Check collection membership, deployment availability and machine policy. On the client, inspect `PolicyAgent.log` and `AppIntentEval.log`. |
| The user started the install but the download stalled | Check `LocationServices.log` for source selection, then `ContentTransferManager.log` and `DataTransferService.log` for the transfer. |
| Content arrived but a group member failed | Use `AppGroupHandler.log` to identify the member. Compare `AppEnforce.log` for the install result with `AppDiscovery.log` for detection. |
| Software Center reports Installed but Journal won't open | Reproduce the failure as the pilot user. In the unlicensed lab run, TWinUI event 5961 reported `0x803FB017`. Confirm the licensed deployment type used the correct XML. |

Use the [Configuration Manager log reference](https://learn.microsoft.com/en-us/intune/configmgr/core/plan-design/hierarchy/log-files) to locate logs by role. Match timestamps and application or content IDs across logs, especially when a shared framework already exists on the pilot.
