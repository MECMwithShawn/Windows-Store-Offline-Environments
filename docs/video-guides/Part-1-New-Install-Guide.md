# Part 1 guide: deploy a new Store app without internet
**MECM with Shawn • companion guide for Part 1 (new deployment)**

The pilot has two acceptance tests. Did Software Center finish installing the group? Can the intended user actually open the app with the network block in place?

| Microsoft Journal 1.25336.1113.0 | Install | Launch offline |
|---|---|---|
| With its Store license (CLIENT4) | Installed | Opened |
| Without the license (CLIENT1, earlier test) | Installed | Failed with 0x803FB017 |

In this lab, a firewall rule blocked outbound internet access on the clients. They could still reach CM1. In production, follow your approved process for crossing the boundary between the connected and offline networks.

**Disclosure.** CLIENT4 already had Journal's license cached from earlier testing (Windows keeps it after the app is removed). On a clean client (CLIENT3), the same install method (`Add-AppxProvisionedPackage` with `-LicensePath`) made Journal launch offline in the lab. The "without the license" clip is from CLIENT1.

## 1. Get the tools

- The [Windows Store Offline Environments repository](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments) contains the download and publishing scripts. The video used **v2.4**, downloaded as a master ZIP. Record which release you use.
- The separate [PackageManifest.ps1](PackageManifest.ps1) helper comes with this guide. Save it as `C:\StoreApps\PackageManifest.ps1`.
- You need a connected **Windows 11** staging machine (in the lab, winget's sign-in for the license failed on Windows Server 2025), a Configuration Manager environment with Application Groups, access to the source share and distribution point, and a disposable pilot client with the intended network policy. Application Groups left pre-release in [Configuration Manager 2111](https://learn.microsoft.com/en-us/intune/configmgr/core/plan-design/changes/whats-new-in-version-2111).
- Check that each app permits your intended deployment. The toolkit's MIT license applies to the scripts. Each app has its own terms.
- **Client setting: PowerShell execution policy.** The generated detection scripts are unsigned and can fail under **All Signed** (`0x87d00327` in `AppDiscovery.log`). Keep **Default Client Settings** unchanged. Use detection that meets your organization's policy, such as signing the scripts with an approved certificate trusted by the target clients when **All Signed** applies. If an isolated lab requires an approved exception, use a custom client device setting deployed only to its pilot collection. Refresh machine policy and confirm the effective setting before testing. [Microsoft recommends against bypassing PowerShell execution policy](https://learn.microsoft.com/en-us/intune/configmgr/core/clients/deploy/plan/security-and-privacy-for-clients#dont-bypass-powershell-execution-policy).

Choose **Code → Download ZIP**, extract to a short path and inspect the downloaded scripts. In an elevated PowerShell session, work only in the reviewed toolkit directory. Follow your organization's script execution policy. On a default Windows 11 install the scripts are blocked ("running scripts is disabled on this system"); allow them for this session only with `Set-ExecutionPolicy -Scope Process RemoteSigned -Force`.

```powershell
Set-Location 'C:\StoreApps\Windows-Store-Offline-Environments-master'
# Only after reviewing and trusting this download
Get-ChildItem -Recurse -File | Unblock-File
Set-ExecutionPolicy -Scope Process RemoteSigned -Force
.\Download-StoreApp.ps1 -WithLicense
```

Enter a Store link, product ID or app name. For the recorded run I typed `Microsoft Journal`, submitted a blank line, and selected the matching result. Check the product identity before choosing a result. The download included the bundle, two VCLibs packages, .NET Native Runtime and Framework, and UI.Xaml. By default, the script keeps the highest version returned for each package and architecture (here x64 and neutral). It doesn't check every client's OS for compatibility.

**How the download works.** `Download-StoreApp.ps1` resolves the app in Microsoft's Store catalog (DisplayCatalog), then calls FE3, the Windows Update delivery service, with an anonymous ticket: `GetCookie` for a session cookie, `SyncUpdates` for the app's package and dependency list (Retail ring by default), and `GetExtendedUpdateInfo2` for direct download URLs, matched to each file by its SHA-256 digest. Nothing signs in, and the Store app isn't used. Because the request is anonymous, **no Store license comes with the packages**.

### The Store license (`-WithLicense`)

Many Store apps (Windows Terminal, for example) run offline without a license. Some, like Journal, install but won't launch offline without one: activation fails with `0x803FB017` (TWinUI event 5961). `-WithLicense` fixes that by also running `winget download --id <ProductId> -s msstore`, which saves the offline license as `<ProductId>_License.xml` next to the packages.

- **Which account.** winget needs your **organization's Microsoft Entra work account**, not a personal Microsoft account, with the **Global Administrator, User Administrator or License Administrator** role. A dedicated admin account is a good fit. If Windows is already signed in with a suitable account, winget uses it silently; otherwise it prompts.
- **Treat the license file as sensitive.** It's issued to your tenant. Keep it with the packages and don't publish it.
- **When to use it.** You can use it for every app, or only for apps that fail the offline launch test. If winget returns no license file, the publisher doesn't offer offline licensing for that app.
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
