# Part 2 guide: upgrade a Store app without internet
**MECM with Shawn • companion guide for Part 2 (upgrade and logs)**

Most offline Store work is keeping apps current. This guide follows the recorded run. Windows Terminal 1.24 (the stable app, not the Terminal Preview from Part 1) was already deployed from MECM to a disconnected Windows 11 client. I downloaded 1.25, verified it, updated the existing MECM application, and traced the upgrade in the client and server logs.

| Recorded result on CLIENT1 | Before | After |
|---|---|---|
| Windows Terminal (`Microsoft.WindowsTerminal`) | 1.24.11911.0 | 1.25.3131.0 |
| Store bundle published in MECM | 3001.24.11911.0 | 3001.25.3131.0 |
| `Test-NetConnection www.microsoft.com -Port 443` | False | Not shown after upgrade |
| `Test-NetConnection CM1 -Port 80` | True | Not shown after upgrade |

The bundle version (3001.25.3131.0) and the installed package version (1.25.3131.0) differ for Terminal. Check both rather than assuming a fixed prefix.

In this lab, a firewall rule blocked outbound internet access, but CLIENT1 could still reach the site server, CM1. One server played both the connected and the receiving roles. In production, follow your approved process for crossing that boundary.

## 1. Get the tools

- The [Windows Store Offline Environments repository](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments) contains the download and publishing scripts. The video used v2.3 ([commit cd477be](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments/tree/cd477be)). Record which release you use.
- [PackageManifest.ps1](PackageManifest.ps1) comes with this guide. Save it as `C:\StoreApps\PackageManifest.ps1`.
- Check that each app permits your intended deployment. The toolkit's MIT license covers the scripts, but each app has its own terms. Windows Terminal is open source under the MIT license.

```powershell
Set-Location 'C:\StoreApps\Windows-Store-Offline-Environments-master'
# Only after reviewing and trusting this download
Get-ChildItem -Recurse -File | Unblock-File
.\Download-StoreApp.ps1
```

Type `Windows Terminal`, press Enter on a blank line, and pick **[1] Windows Terminal (9N0DX20HK701)**. By default, the script keeps the highest version returned for each package and architecture (x64 and neutral). It doesn't check every client's OS for compatibility. In the recorded run it found three packages:

- `Microsoft.WindowsTerminal_3001.25.3131.0_neutral_~_8wekyb3d8bbwe.msixbundle`
- `Microsoft.UI.Xaml.2.8_8.2501.31001.0_x64__8wekyb3d8bbwe.appx`
- `Microsoft.VCLibs.140.00.UWPDesktop_14.0.33728.0_x64__8wekyb3d8bbwe.appx`

They were saved to `StoreDownloads\Windows Terminal\3001.25.3131.0`.

## 2. Verify before transfer

On the connected staging computer. **Optional:** check each package's signature and publisher first (the first command below). The SHA-256 manifest is what confirms the transferred files match what you downloaded.

```powershell
$dir = '.\StoreDownloads\Windows Terminal\3001.25.3131.0'
Get-ChildItem "$dir\*" -Include *.appx,*.msix,*.appxbundle,*.msixbundle |
  Get-AuthenticodeSignature |
  Format-Table Status, @{n='File';e={Split-Path $_.Path -Leaf}},
    @{n='Signer';e={$_.SignerCertificate.Subject -replace ',.*'}} -AutoSize

& 'C:\StoreApps\PackageManifest.ps1' -Mode Create -Directory $dir
(Get-FileHash (Join-Path $dir 'manifest-sha256.csv') -Algorithm SHA256).Hash   # record through a separate, authenticated channel
```

All three packages showed **Valid** and **CN=Microsoft Corporation**. Create writes `manifest-sha256.csv` into the version folder. Never recreate the manifest on the receiving side, because that would hide changes.

In the video, Verify passed. Then, on a scratch copy, I renamed one framework file without changing its contents and ran Verify again. It reported a **Found** name and an **Expected** name, then threw an error. I published from the untouched original folder. In production, publish from the verified received copy, as in step 3.

## 3. Publish the upgrade

Run this on the publishing machine. It needs the reviewed toolkit, PackageManifest.ps1, the Configuration Manager console module and the SDK. Use a fresh, flat folder for the received files.

```powershell
$ErrorActionPreference = 'Stop'
$tools     = 'C:\StoreApps\Windows-Store-Offline-Environments-master'
$dir       = 'C:\Transfer\Terminal'          # the received, flat version folder
$publisher = Join-Path $tools 'Publish-MECMStoreApp.ps1'

$trusted = (Read-Host 'Manifest SHA-256 from the authenticated staging record').Trim()
$actual  = (Get-FileHash -LiteralPath (Join-Path $dir 'manifest-sha256.csv') -Algorithm SHA256).Hash
if ($actual -ne $trusted) { throw 'Stop. Manifest authentication failed.' }
& 'C:\StoreApps\PackageManifest.ps1' -Mode Verify -Directory $dir

& $publisher -PackagePath $dir -WhatIf
```

Stop on any error. The publisher changes location to the site drive and doesn't change back. That's why the commands above use full paths.

- **Content share.** Use an approved source share. The script can create the share, or add **Everyone: Read** and **BUILTIN\Administrators: Change** at the share level. Review the whole share's access rules with its owner before publishing, and stop if the grants exceed policy. NTFS permissions still apply.
- **Already staged.** The script skips an existing staged file when its length matches. That isn't a hash check. Before reusing staged content, compare it against the authenticated hashes.
- **WhatIf caveat.** The preview said it *would create* `Microsoft.WindowsTerminal` and printed Success, even though Terminal already existed in MECM. WhatIf doesn't connect to the site, so confirm what the real run does.
- **Real run without `-UpdateExisting`.** The frameworks were reused. The run created `Microsoft.WindowsTerminal 3001.25.3131.0 - Application Group`, containing the existing UWPDesktop, XAML and Terminal applications. It staged the new bundle, but Terminal's deployment type still pointed at 3001.24.11911.0. It ended with "ACTION REQUIRED – NEWER PACKAGES STAGED BUT NOT PUBLISHED".
- **Frameworks.** For a *new* framework app, v2.3 creates a script deployment type that checks the provisioned version and architecture and accepts that version or newer. A *reused* framework app keeps whatever detection it already has. In Part 1, the run warned that both VCLibs apps kept exact-version detection. Inspect each reused framework's deployment types, and test a client with newer libraries. Rerunning with `-UpdateExisting` at the same version won't convert it.

**Before you change the existing app,** list every deployment of Terminal and of its group, and every version of the app and its frameworks. `-UpdateExisting` matches by name and acts on any version difference, newer or older. It can repoint a shared app or framework to an older build, and it can replace a framework's native AppX deployment type with a script type (publisher [lines 785–794](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments/blob/master/Publish-MECMStoreApp.ps1) and [1378–1390](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments/blob/master/Publish-MECMStoreApp.ps1)). Every deployment that references a changed app picks up the change.

Pick one option:

1. **Update in place** (what the video does, in a lab where the group is Required for All Systems):

   ```powershell
   & $publisher -PackagePath $dir -UpdateExisting
   ```

   The script reported `Version change detected ... 3001.24.11911.0 -> 3001.25.3131.0`, updated the deployment type's content location and software version, and reminded me to redistribute content.

2. **New application with supersedence** (to pilot first). Create a separate application, and on its Supersedence tab, map the old deployment type to the new one. For this same-app upgrade, normally leave Uninstall clear. Include the frameworks, deploy only to the pilot, and review any overlapping Required deployments. A new group that references the old app gives you no isolation. See [Revise and supersede applications](https://learn.microsoft.com/en-us/intune/configmgr/apps/deploy-use/revise-and-supersede-applications).

## 4. Deliver it to the client

Redistribute first. Microsoft's [app group guidance](https://learn.microsoft.com/en-us/intune/configmgr/apps/deploy-use/create-app-groups#deploy) calls for redistributing content after you change a member. Then, in **Monitoring → Distribution Status → Content Status**, find Terminal's content package (here `CHQ00015`, source version 2), open the target distribution point, and wait for Success. If you changed files in place rather than the content location, review **Update Content**.

In this lab, the existing group (`Microsoft.WindowsTerminal 3001.24.11911.0 - Application Group`) was deployed as **Required** to **All Systems**. That's a lab setup, not a recommendation. After the in-place update, refresh policy on the client:

1. Open **Control Panel → Configuration Manager → Actions** (or run `control smscfgrc`).
2. Run **Machine Policy Retrieval & Evaluation Cycle**.
3. When policy arrives, run **Application Deployment Evaluation Cycle**.

CLIENT1 received policy, downloaded the bundle and installed it without a user click, at 18:17:37 client local time. Software Center still showed the deployed group's name and version (3001.24.11911.0, Installed), because its Terminal member was updated in place. The new 3001.25 group references the same application, but it wasn't deployed. Check both groups' members and the original group's **Deployments** tab, then check the device:

```powershell
Get-AppxPackage -Name Microsoft.WindowsTerminal | Select-Object Name, Version
```

The deployment provisions the new version for the machine. A user who is already signed in keeps their old registration until they next start the app (closing it isn't enough); new users get it at sign-in. Right after the install, the command above can still show the old version for the current user. Check the machine with:

```powershell
Get-AppxPackage -AllUsers -Name Microsoft.WindowsTerminal | Select-Object Name, Version
Get-AppxProvisionedPackage -Online | Where-Object DisplayName -eq 'Microsoft.WindowsTerminal' | Select-Object DisplayName, Version
```

## 5. Logs

Open the client logs with CMTrace (`C:\Windows\CCM\CMTrace.exe`) from `C:\Windows\CCM\Logs`.

| Log | What I found in the recorded run |
|---|---|
| `AppDiscovery.log` | `Not Discovered (Microsoft.WindowsTerminal_3001.25.3131.0...)`. Detection didn't find the target. Because the deployment is Required, the client installs it. `AppIntentEval.log` shows why it's required. Then: `ActionType - Install will use Content Id: Content_8a303615...` |
| `ContentTransferManager.log` | Content location `http://CM1.corp.contoso.com/SMS_DP_SMSPKG$/...`, then `No OldFile specified. Need to create a full delta file.` The delta job had no old file, so the whole bundle was downloaded (two chunks, no reuse of 1.24 bytes). It ended with `Created merged file C:\Windows\ccmcache\p\Microsoft.WindowsTerminal_3001.25.3131.0_neutral_~_8wekyb3d8bbwe.msixbundle`. |
| `AppEnforce.log` | `Install package uri: C:\Windows\ccmcache\p\...msixbundle`, `App Microsoft.WindowsTerminal_8wekyb3d8bbwe is installed successfully`, `Enforce completed ... Revision 4 ... Returning: 0` |
| AppXDeploymentServer event log | Event 400 at 18:17:36: `Deployment Register operation ... on Package Microsoft.WindowsTerminal_3001.25.3131.0... finished successfully`. This confirms the package registration. |

Filter by event ID, identity and time, so a busy log doesn't push the record out of view. Some events, such as 821, include user SIDs.

```powershell
$since = (Get-Date).AddHours(-2)
Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-AppXDeploymentServer/Operational'; Id = 400; StartTime = $since } |
  Where-Object Message -like '*WindowsTerminal_3001.25*' |
  Select-Object TimeCreated, Id, Message | Format-List
```

On the site server, `distmgr.log` is in the `Logs` folder under the Configuration Manager install directory. In this lab that's `C:\Program Files\Microsoft Configuration Manager\Logs`. `CHQ00015` is Terminal's content package; I confirmed this with `SMS_ContentPackage`. After `-UpdateExisting`, the log showed:

- `Copying content signatures for package CHQ00015`
- `All DP threads have completed for package CHQ00015 processing thread.`
- `Package CHQ00015 is new or has changed, replicating to all applicable sites.`
- `CDistributionSrcSQL::UpdateAvailableVersion PackageID=CHQ00015, Version=2`

That's the server processing the package, at package source version 2. It's separate from the client's content version, and it doesn't prove the client install. I didn't redistribute by hand, but Microsoft's [app group guidance](https://learn.microsoft.com/en-us/intune/configmgr/apps/deploy-use/create-app-groups#deploy) calls for redistribution after you change a member. Always check distribution status. If a client can't locate content, start with `LocationServices.log` and `CAS.log`.

Other client logs worth knowing:

- `DataTransferService.log`: transfer details.
- `AppGroupHandler.log`: group processing.

For what each log covers, see [Microsoft's log file reference](https://learn.microsoft.com/en-us/intune/configmgr/core/plan-design/hierarchy/log-files).
