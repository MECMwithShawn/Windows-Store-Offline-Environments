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

> The diagram and Store catalog explanation show the **recorded v2 release**. [Current commands start below](#1-get-the-tools). WinGet now downloads both the packages and the license.

![The connected PC finds Journal in the Store, requests package links from Windows Update, downloads six packages and retrieves a license. The offline team verifies the files, publishes them through MECM and tests launch.](../images/store-offline/Journal-Download-and-Deployment.svg)

[Full size](../images/store-offline/Journal-Download-and-Deployment.svg) · [4K PNG](../images/store-offline/Journal-Download-and-Deployment.png) · [Visio](../images/store-offline/Journal-Download-and-Deployment.vsdx) · [Draw.io](../images/store-offline/Journal-Download-and-Deployment.drawio)

### Inside the Store catalog and FE3

**The top row shows four jobs on the connected PC.** The Store catalog identifies Journal. FE3, a Windows Update service, tells PowerShell which packages are available and where to find them. Microsoft's delivery servers supply the files. WinGet uses your organization's account to get the license.

If you're following the video, [start the lab below](#1-get-the-tools). For a closer look, [see what PowerShell sends and what each reply means](How-the-Download-Works.md#deployment-architecture).

### What crosses the air gap

The recorded example had a Journal bundle, five frameworks and a license. The current workflow adds `StoreRelease.json` and `manifest-sha256.csv`. Keep the release together and record the manifest hash separately. Treat the license as organizational content.

## 1. Get the tools

Use a connected Windows 11 PC with WinGet 1.8 or later. Keep the entire toolkit together on both sides. [Check publisher eligibility and Entra requirements](../../README.md#get-the-app-on-a-connected-windows-11-pc). Run PowerShell from the reviewed toolkit folder.

```powershell
winget --version
$result = .\Download-StoreApp.ps1 -Id 9N318R854RHH -Arch x64
$result | Format-List Directory, ManifestHash
```

### How the download works

WinGet handles the Store session, package retrieval and offline licensing. Review the agreements and sign in when prompted. The wrapper checks the package signatures, finds the full application in the bundle and verifies that each declared dependency has a compatible package. It stops if the requested license is missing. [The original FE3 walkthrough](How-the-Download-Works.md) explains the earlier video.

## 2. Verify the source and the transfer

Review the publisher and package identities. Move the complete version folder using the approved process. On the receiving side, enter the **separately recorded** hash. The preview checks that hash and verifies every filename and file hash. A newly computed hash of the received CSV cannot establish that the CSV arrived unchanged.

```powershell
$dir = Read-Host 'Received version folder'
$trusted = Read-Host 'Trusted SHA-256 from the staging PC'
$share = Read-Host 'Existing dedicated UNC subfolder'
$publish = @{ PackagePath=$dir; ManifestHash=$trusted; ContentShare=$share; Arch='x64' }
.\Publish-MECMStoreApp.ps1 @publish -WhatIf
```

## 3. Publish and check the result

Review the local preview. On the computer with the Configuration Manager console, use an account authorized for the site and source folder.

```powershell
.\Publish-MECMStoreApp.ps1 @publish
```

A licensed Journal deployment uses a system script deployment type with `Add-AppxProvisionedPackage -Online -LicensePath`. A license belongs beside the app in its version folder. Frameworks use their own content locations. Existing unmarked objects or mismatched content stop publication. After a partial failure review the reported object and source before retrying.

### How the publisher chooses the installation order

[StorePackage.ps1](../../StorePackage.ps1) reads the outer bundle's identity for version detection. For dependencies, it selects the full application matching the architecture and ignores stub entries. It reads each package's framework flag and dependency declarations, checks required names, minimum versions and publishers, then schedules packages whose prerequisites are satisfied. Frameworks precede the main app. Familiar runtime names break ties among ready frameworks. Missing dependencies, cycles and ambiguous main packages stop the run.

| Position in the Journal lab | Package | Version |
|---|---|---|
| 1 | VCLibs 140.00 | 14.0.33519.0 |
| 2 | VCLibs 140.00 UWPDesktop | 14.0.33728.0 |
| 3 | .NET Native Runtime 2.2 | 2.2.28604.0 |
| 4 | .NET Native Framework 2.2 | 2.2.29512.0 |
| 5 | UI.Xaml 2.8 | 8.2501.31001.0 |
| 6 | Microsoft Journal | 1.25336.1113.0 |

The publisher compares the ordered MECM group IDs to the planned applications. An existing group with different members or sequence requires review. For an older native deployment type, review dependencies and all existing deployments before explicitly choosing `-ConvertDeploymentType`. Use `-UpdateExisting` separately for version increases.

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

`0x803FB017` (TWinUI event 5961) is the Store license check. Reacquire a licensed release and review any required deployment type conversion. Devices that already have the unlicensed copy still detect it as installed: remove it first (for example with `Remove-StoreApp.ps1`), then let the deployment reinstall it.

The recorded objects carry a `[WindowsStoreOfflineToolkit:v2.2]` ownership marker. New objects use a v3 marker.

Validate each app and version with the actual user profile, network restrictions and required features before wider deployment.

## MECM delivery and diagnostics

### How MECM delivers Journal

The publisher stages the files on the source share. The site reads them and distributes them to the **distribution point (DP)**. After you deploy the group to the pilot collection, the client requests policy from the **management point**. When the user chooses Install in Software Center, the client asks for content locations, downloads missing files and checks each group member in order.

**Publishing creates the applications. Distribution copies their content. Deployment makes the group available to a collection.** The publisher [loads the Configuration Manager module and connects to a CMSite drive](../../Publish-MECMStoreApp.ps1). It creates or reuses applications and builds the group. The [optional distribution step](../../Publish-MECMStoreApp.ps1) targets `-DPGroupName` when supplied, otherwise it uses the site server name as the DP. Confirm that server actually hosts the DP role. The pilot collection still needs a deployment.

**The client requests content when needed.** The management point returns eligible sources based in part on boundary groups and deployment settings. In this example, the client retrieves the files from the DP. A cached package or another eligible source can change the observed traffic. See [Microsoft's content location guidance](https://learn.microsoft.com/en-us/intune/configmgr/core/plan-design/hierarchy/fundamental-concepts-for-content-management).

**Windows provisions the app locally.** For licensed Journal, the [generated deployment type](../../Publish-MECMStoreApp.ps1) runs as SYSTEM and supplies the XML to `Add-AppxProvisionedPackage -Online -LicensePath`. Here `-Online` selects the running Windows installation. The detection script checks the provisioned package name, architecture and minimum version. A successful detection can coexist with an activation failure, so test the intended user's first launch on a clean pilot.

### Where to troubleshoot a stalled deployment

| Last successful step | Check next |
|---|---|
| MECM created the group | Under **Monitoring → Distribution Status → Content Status**, verify every member on the pilot DP. Check `distmgr.log` on the site server for processing errors. |
| Content reached the DP but Software Center shows nothing | Check collection membership, deployment availability and machine policy. On the client, inspect `PolicyAgent.log` and `AppIntentEval.log`. |
| The user started the install but the download stalled | Check `LocationServices.log` for source selection, then `ContentTransferManager.log` and `DataTransferService.log` for the transfer. |
| Content arrived but a group member failed | Use `AppGroupHandler.log` to identify the member. Compare `AppEnforce.log` for the install result with `AppDiscovery.log` for detection. |
| Software Center reports Installed but Journal won't open | Reproduce the failure as the pilot user. In the unlicensed lab run, TWinUI event 5961 reported `0x803FB017`. Confirm the licensed deployment type used the correct XML. |

Use the [Configuration Manager log reference](https://learn.microsoft.com/en-us/intune/configmgr/core/plan-design/hierarchy/log-files) to locate logs by role. Match timestamps and application or content IDs across logs, especially when a shared framework already exists on the pilot.
