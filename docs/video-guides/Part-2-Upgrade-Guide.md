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

Keep the current toolkit folder together. On the connected Windows 11 computer, confirm Store eligibility and licensing as in [Part 1](Part-1-New-Install-Guide.md#1-get-the-tools). Check the stable Terminal ID in WinGet before downloading.

```powershell
winget search "Windows Terminal" --source msstore
$result = .\Download-StoreApp.ps1 -Id 9N0DX20HK701 -Arch x64
$result | Format-List Directory, ManifestHash
```

## 2. Verify before transfer

Check the package identity and bundle version. Transfer the whole release and send the trusted hash separately. Older video folders lack the acquisition receipt. Use a new WinGet download for the current publisher.

## 3. Publish the upgrade

Review every existing deployment before changing an application in place. An already deployed group can deliver the upgraded member to its existing collection. Use isolated pilot objects for the first test.

```powershell
$dir = Read-Host 'Received version folder'
$trusted = Read-Host 'Trusted SHA-256 from the staging PC'
$share = Read-Host 'Existing dedicated UNC subfolder'
$publish = @{ PackagePath=$dir; ManifestHash=$trusted; ContentShare=$share; Arch='x64' }
.\Publish-MECMStoreApp.ps1 @publish -WhatIf
# After reviewing the plan and all current deployments
.\Publish-MECMStoreApp.ps1 @publish -UpdateExisting
```

The publisher refuses downgrades and unmarked applications. Converting an existing native type to a licensed script requires a separate `-ConvertDeploymentType` decision. Review each affected type first. Verify version, source path, application group members and the installation command before distributing.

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
