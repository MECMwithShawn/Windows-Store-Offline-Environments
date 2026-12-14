# Part 1 guide: deploy a new Store app without internet
**MECM with Shawn • companion guide for Part 1 (new deployment)**

The pilot has two acceptance tests. Did Software Center finish installing the group? Can the intended user actually open the app with the network block in place?

| App tested on CLIENT1 | Install | Launch |
|---|---|---|
| Microsoft Journal 1.25336.1113.0 | Installed | Failed with 0x803FB017 |
| Windows Terminal Preview 3001.26.3133.0 | Installed | Opened |

In this lab, a firewall rule blocked outbound internet access. CLIENT1 could still reach CM1. The video uses one server for the connected and receiving steps. In production, follow your approved process for crossing that boundary.

## 1. Get the tools

- The [Windows Store Offline Environments repository](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments) contains the download and publishing scripts. The video used v2.3 ([commit cd477be](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments/tree/cd477be)), downloaded as a master ZIP. Record which release you use.
- The separate [PackageManifest.ps1](PackageManifest.ps1) helper comes with this guide. Save it as `C:\StoreApps\PackageManifest.ps1`. The helper is code for this episode and may be absent from the toolkit repository.
- You need a connected Windows staging machine, a Configuration Manager environment with Application Groups, access to the source share and distribution point, and a disposable pilot client with the intended network policy. Application Groups left pre-release in [Configuration Manager 2111](https://learn.microsoft.com/en-us/intune/configmgr/core/plan-design/changes/whats-new-in-version-2111).
- Check that each app permits your intended deployment. The toolkit’s MIT license applies to the scripts. Each app has its own terms.

Choose **Code → Download ZIP**, extract to a short path and inspect the downloaded scripts. In an elevated PowerShell session, work only in the reviewed toolkit directory. Follow your organization’s script execution policy.

```powershell
Set-Location 'C:\StoreApps\Windows-Store-Offline-Environments-master'
# Only after reviewing and trusting this download
Get-ChildItem -Recurse -File | Unblock-File
.\Download-StoreApp.ps1
```

Enter a Store link, product ID or app name. For the recorded run I typed `Microsoft Journal`, submitted a blank line, and selected the matching result. Check the product identity before choosing a result. The default download in this run included the bundle, two VCLibs packages, .NET Native Runtime and Framework, and UI.Xaml. By default, the script keeps the highest version returned for each package and architecture (here x64 and neutral). It doesn't check every client's OS for compatibility.

**How the download works.** `Download-StoreApp.ps1` resolves the app in Microsoft's Store catalog (DisplayCatalog), then calls FE3, the Windows Update delivery service, with an anonymous ticket: `GetCookie` for a session cookie, `SyncUpdates` for the app's package and dependency list (Retail ring by default), and `GetExtendedUpdateInfo2` for direct download URLs, matched to each file by its SHA-256 digest. Nothing signs in: no Microsoft account, no work account, and the Store app isn't used, only PowerShell web requests. Because the request is anonymous, you get the packages only. No Store license is downloaded for the app.

## 2. Verify the source and the transfer

Set the version path to the one you actually downloaded. The recorded Journal folder contained APPX and MSIXBUNDLE files. The following check includes two additional common package extensions. **Optional:** the signature check is a quick extra; the SHA-256 manifest that follows is what confirms the files you transfer match what you downloaded. Inspect the [signature and publisher](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.security/get-authenticodesignature) for every package. Investigate missing, unexpected or invalid signatures before continuing.

```powershell
$dir = '.\StoreDownloads\Microsoft Journal\1.25336.1113.0'
Get-ChildItem "$dir\*" -File -Include *.appx,*.msix,*.appxbundle,*.msixbundle |
  Get-AuthenticodeSignature |
  Format-Table Status, @{n='File';e={Split-Path $_.Path -Leaf}},
    @{n='Signer';e={$_.SignerCertificate.Subject}} -AutoSize -Wrap

# Trusted staging computer only
& 'C:\StoreApps\PackageManifest.ps1' -Mode Create -Directory $dir
```

Create writes `manifest-sha256.csv` in the flat version folder. A rerun replaces that file. The helper expects no subfolders or symbolic links. Keep the script outside this directory.

**Protect the manifest separately.** For example, record the following digest through an independently authenticated channel before transfer.

```powershell
(Get-FileHash -LiteralPath (Join-Path $dir 'manifest-sha256.csv') -Algorithm SHA256).Hash
```

Transfer the version directory and CSV through the approved process. On the receiving computer, set `$dir` to the received directory. Recompute the CSV digest and compare it to the trusted value. Stop if the digest differs or you cannot authenticate it. Then run Verify from the toolkit folder.

```powershell
& 'C:\StoreApps\PackageManifest.ps1' -Mode Verify -Directory $dir
```

Verify reads the CSV in the folder and compares filename and hash pairs in both directions. Recreating the manifest at the destination would hide changes. The helper checks consistency and cannot authenticate its own CSV.

**What the video demonstrates.** On CM1 I copied the Journal folder to a disposable directory, ran Create and Verify there, then renamed one VCLibs package in the copy. Verify reported both the unexpected and missing names. The hash stayed the same. This local demonstration did not cross a network boundary. I discarded the scratch copy and published from the untouched original folder. In production, publish from the verified received copy.

## 3. Publish and check the result

Use PowerShell with the Configuration Manager console module available. Make sure `$dir` still points to your verified package folder. Preview the order and check the destination share before running the second command. The publisher changes location to the site drive and doesn't change back, so use full paths if you rerun anything.

```powershell
.\Publish-MECMStoreApp.ps1 -PackagePath $dir -WhatIf
# After reviewing the proposed changes
.\Publish-MECMStoreApp.ps1 -PackagePath $dir
```

- **Content share.** Use an approved source share. The script can create the share, or add **Everyone: Read** and **BUILTIN\Administrators: Change** at the share level. Review the whole share's access rules with its owner before publishing, and stop if the grants exceed policy. NTFS permissions still apply. The script skips an existing staged file when its length matches, which isn't a hash check, so compare reused staged files against your authenticated hashes.
- **Preview caveat.** This toolkit version can print Success on a dry run and say it would create apps it later reuses. Confirm the actual results in the console.
- **Applications.** Under Software Library → Application Management → Applications → Windows Store Applications, inspect the app and version. Journal used a native Windows app package deployment type. The publisher turned on **Provision this application for all users on the device**, so Journal deploys per machine, for every user who signs in. Confirm the checkbox on the User Experience tab: the SDK call that sets it can fail without stopping the run. `Get-AppxPackage` later checks only the signed-in user. To verify provisioning separately, run `Get-AppxProvisionedPackage -Online | Where-Object DisplayName -eq 'Microsoft.MicrosoftJournal'` elevated. See [provisioning Windows app packages](https://learn.microsoft.com/en-us/intune/configmgr/apps/get-started/creating-windows-applications#provision-windows-app-packages-for-all-users-on-a-device).
- **Frameworks.** For new framework apps, v2.3 normally creates a script deployment type that checks the provisioned version and architecture, and accepts that version or newer. Its install script uses `Add-AppxProvisionedPackage -SkipLicense`. **Reused** framework apps keep their existing detection. In this run, the output warned that both VCLibs apps (`Microsoft.VCLibs.140.00` and `Microsoft.VCLibs.140.00.UWPDesktop`) have exact-version detection, and that devices with a newer version provisioned will fail with 0x800700B7. Inspect each framework's deployment types, and test a client with newer libraries. Rerunning with `-UpdateExisting` at the same version won't convert it. SkipLicense doesn't apply to Journal's native AppX deployment type. See the [publisher implementation](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments/blob/cd477be/Publish-MECMStoreApp.ps1#L741-L799) and the [reuse branch](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments/blob/cd477be/Publish-MECMStoreApp.ps1#L1375-L1433).
- **Application Groups.** Open the group’s properties and check the sequence. In the lab, five frameworks preceded Journal.

## 4. Pilot deployment

Run the collection commands from your Configuration Manager site drive. Replace the sample name and limiting collection as appropriate. Use an isolated pilot and confirm its membership before deploying.

```powershell
New-CMDeviceCollection -Name 'Microsoft Journal - Pilot' -LimitingCollectionName 'All Systems'
Add-CMDeviceCollectionDirectMembershipRule -CollectionName 'Microsoft Journal - Pilot' `
  -ResourceId (Get-CMDevice -Name CLIENT1).ResourceID
Get-CMDeviceCollectionDirectMembershipRule -CollectionName 'Microsoft Journal - Pilot' |
  Select-Object RuleName, ResourceID
```

Right-click the Application Group, choose **Deploy**, select the pilot, add the distribution point on **Content**, then choose **Install** and **Available**. Before starting the pilot, check each member under **Monitoring → Distribution Status → Content Status**. The wizard's success banner confirms only that the deployment was created.

The script’s `-DistributeContent` option failed on `ApplicationGroupName` in this lab. The wizard worked with CM1 selected directly. If retrying, check the individual applications first because some distribution requests may already have run. See [Start-CMContentDistribution syntax](https://learn.microsoft.com/en-us/powershell/module/configurationmanager/start-cmcontentdistribution?view=sccm-ps).

## 5. Test installation and launch separately

The site server used port 80 in this lab. Use the endpoint and port appropriate for your environment. These probes test only those connections. The firewall policy establishes the broader restriction.

```powershell
Test-NetConnection www.microsoft.com -Port 443 -InformationLevel Quiet
Test-NetConnection CM1 -Port 80 -InformationLevel Quiet
(Get-AppxPackage -Name *Journal*).Count
```

Refresh machine policy if necessary. In Software Center, select the pilot group and choose Install. Check the current user’s registration and dependencies, then launch the app from Start.

```powershell
Get-AppxPackage -Name *Journal* | Select-Object Name, Version, SignatureKind
(Get-AppxPackage -Name *Journal*).Dependencies | Select-Object Name, Version
```

If nothing opens, use the event time and package identity to identify the relevant failure. The video shows the latest event immediately after the attempt. On a busy machine, inspect several.

```powershell
Get-WinEvent -LogName Microsoft-Windows-TWinUI/Operational -MaxEvents 20 |
  Where-Object Message -Match 'MicrosoftJournal' |
  Format-List TimeCreated, Id, Message
```

The video shows the TWinUI message: Journal, the failed activation phase, and 0x803FB017. Lab notes (not shown in the video) record it as TWinUI event 5961, plus an AppModel-Runtime/Admin event 8002 with the same code from the Store license manager. Before drawing conclusions, correlate AppModel-Runtime/Admin with the launch time and HRESULT. Licensing is a lead. The exact cause and the client's prior license state remain unconfirmed.

**Journal's icon.** Software Center showed a generic icon for Journal, because toolkit v2.3 read the icon from the JournalStub package inside the bundle. A fix is being tested and isn't in v2.3. Until it ships, you can set the icon by hand on the application and group.

Windows Terminal Preview (Store ID `9N8G5RFZ9XK3`) used a two-component group. It opened on the same client while the connection test still failed. Validate each target version with the actual user profile, network restrictions and required features before wider deployment.
