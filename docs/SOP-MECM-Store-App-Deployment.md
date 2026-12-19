# SOP: Offline Microsoft Store App Deployment with MECM

> **Historical v2 reference.** This document describes the earlier implementation. Use the [current WinGet instructions](../README.md) for acquisition, transfer, publishing and cleanup. Reassess the current scripts before approval.

| Field | Value |
|---|---|
| **Document** | SOP - Offline Microsoft Store App Deployment with MECM |
| **Applies to** | Windows Store Offline Environments toolkit v2.3 |
| **Document version** | 1.0 |
| **Effective date** | ________ |
| **Owner** | ________ |
| **Approved by** | ________ |
| **Next review** | ________ |

---

## 1. Purpose

This SOP defines the standard method for taking a Microsoft Store app from the Microsoft delivery service to an approved MECM deployment in a connected or disconnected environment. It covers acquisition, validation, transfer, publication, deployment, verification, updates and removal.

The procedure uses the scripts in this repository. Every step is shown with screenshots from a real run that deployed **Windows Calculator** in a lab site.

## 2. Scope

**In scope**

- Free Microsoft Store apps delivered through the Store update service (FE3), including their framework dependencies
- Device-targeted deployment as native MECM *Windows app package* applications, sequenced in an Application Group
- Pilot and production deployments, version updates and removal of toolkit-created MECM objects

**Out of scope**

- Paid or licensed Store listings and Win32 apps listed in the Store (not delivered through FE3)
- Intune-only deployments
- Changes to client OS policy that allow or block sideloading

## 3. Roles and responsibilities

| Role | Responsibility |
|---|---|
| **Requester** | Submits the app request with the business need and target devices. |
| **Packager** | Runs acquisition and validation, transfers packages, runs publication. |
| **MECM administrator** | Reviews `-WhatIf` output, creates collections and deployments, monitors distribution and compliance. |
| **Peer reviewer** | Confirms the hash manifest, publication preview and deployment settings before production. |
| **ISSO / change authority** | Approves production deployment and any destructive cleanup according to local policy. |

One person may hold several roles where local policy allows, but the peer reviewer must not be the packager.

## 4. References

| Document | Use |
|---|---|
| [README](../README.md) | Script parameters, usage examples and troubleshooting |
| [MECM Store App Deployment Guide](../MECM-Store-App-Deployment-Guide.md) | Manual console method, install-order rules, update and uninstall behavior |
| [IA Review Package](../IA-REVIEW.md) | Security findings, required controls and the IA checklist |
| [Lessons Learned](../Lessons-Learned.md) | Known quirks with icons, bundles and the CM PowerShell provider |
| [CHANGELOG](../CHANGELOG.md) | Release history |

## 5. Definitions

| Term | Meaning |
|---|---|
| **FE3** | The Microsoft Store delivery service (`fe3.delivery.mp.microsoft.com`) that the download script queries. |
| **Framework** | A dependency package such as VCLibs, .NET Native or UI.Xaml that an app needs installed first. |
| **Application Group** | An MECM object (MECM 2107 or later) that installs its member applications in a fixed order. |
| **Provisioning** | Installing an AppX/MSIX package at the device level so it is available to every user profile. |
| **Toolkit marker** | The `[WindowsStoreOfflineToolkit:vN]` text the publisher writes into object descriptions. The removal script only touches objects that carry it. |

## 6. Prerequisites

Confirm all of these before starting.

**Connected staging workstation**

- [ ] Windows PowerShell 5.1 or PowerShell 7+
- [ ] Outbound HTTPS to `displaycatalog.mp.microsoft.com`, `fe3.delivery.mp.microsoft.com`, `storeedgefd.dsx.mp.microsoft.com` and the `*.delivery.mp.microsoft.com` content hosts
- [ ] A verified copy of this repository from an approved source

**MECM environment**

- [ ] MECM current branch 2107 or later, with clients on a matching version
- [ ] A workstation with the ConfigMgr Admin Console installed (the publisher loads the ConfigurationManager module)
- [ ] MECM RBAC rights to create applications, deployment types, folders, Application Groups, collections and deployments
- [ ] A dedicated content-source share referenced by UNC path, with share rights of at least `Everyone: Read` and `BUILTIN\Administrators: Change` (or the organization-approved equivalents). The publisher checks these and offers to add missing entries.
- [ ] A distribution point or distribution point group for the content
- [ ] A pilot device collection with at least one representative test device

**Approvals**

- [ ] Approved request or change record for the app
- [ ] Approval for device-wide provisioning where local policy requires it

## 7. Procedure

The worked example deploys **Windows Calculator** (ProductId `9WZDNCRFHVN5`, version `2021.2607.0.0`, 8 packages) on site `CHQ`.

### 7.1 Identify the app

1. Find the app's 12-character Store ProductId. It is the last part of the Store web URL (for example `apps.microsoft.com/detail/9WZDNCRFHVN5`).
2. If you only know the name, run `Download-StoreApp.ps1` with no `-Id` to search interactively. See [Interactive search](../README.md#interactive-search).
3. Record the app name and ProductId in the change record.

### 7.2 Acquire the packages (connected staging workstation)

1. Open PowerShell in the repository folder.
2. Run:

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\Download-StoreApp.ps1 -Id 9WZDNCRFHVN5
   ```

   Add `-Arch all` only if the target fleet includes ARM64 or x86 devices.

3. Confirm the run ends with `Done. Saved to:` and that every package listed under `Found N package(s)` was downloaded.

![Download-StoreApp output for Windows Calculator](images/calculator-demo/01-download.png)

**Result:** packages are in `StoreDownloads\<App Name>\<Version>\`. In the example, `StoreDownloads\Windows Calculator\2021.2607.0.0` holds the Calculator bundle and 7 framework packages.

> `-Force` was used for this capture to re-download files that were already cached. Leave it off in normal use.

### 7.3 Validate and record the packages

The download script does not verify package signatures or record hashes (IA Review finding **IA-01**). Do it here, before the packages leave the staging workstation.

1. Check that every package carries a valid Microsoft signature:

   ```powershell
   $dir = '.\StoreDownloads\Windows Calculator\2021.2607.0.0'
   Get-ChildItem $dir -File | ForEach-Object {
       $sig = Get-AuthenticodeSignature $_.FullName
       [pscustomobject]@{ File = $_.Name; Status = $sig.Status; Signer = $sig.SignerCertificate.Subject }
   } | Format-Table -AutoSize
   ```

   **Stop** if any file shows a status other than `Valid` or a signer other than Microsoft Corporation.

2. Create a SHA-256 manifest:

   ```powershell
   Get-ChildItem $dir -File | Get-FileHash -Algorithm SHA256 |
       Select-Object @{n='File';e={Split-Path $_.Path -Leaf}}, Hash |
       Export-Csv "$dir\manifest-sha256.csv" -NoTypeInformation
   ```

3. Have the peer reviewer confirm the file list matches the download output.
4. Attach the manifest to the change record.

### 7.4 Transfer to the disconnected environment

Skip this section when the staging workstation can reach MECM directly.

1. Copy the whole version folder, including `manifest-sha256.csv`, using the approved transfer process or removable media.
2. Scan the media on both sides according to local policy.
3. On the disconnected side, re-run the `Get-FileHash` command and compare against the manifest:

   ```powershell
   $m = Import-Csv "$dir\manifest-sha256.csv"
   Get-ChildItem $dir -File -Exclude manifest-sha256.csv | Get-FileHash -Algorithm SHA256 | ForEach-Object {
       $f = Split-Path $_.Path -Leaf
       if (($m | Where-Object File -eq $f).Hash -ne $_.Hash) { Write-Warning "MISMATCH: $f" }
   }
   ```

   **Stop** on any mismatch or missing file.

4. Place the packages under `StoreDownloads\` in the repository copy on the publishing workstation.

### 7.5 Preview the publication

1. On the workstation with the ConfigMgr console, preview what will be created:

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\Publish-MECMStoreApp.ps1 -PackagePath ".\StoreDownloads\Windows Calculator\2021.2607.0.0" -WhatIf
   ```

2. Have the peer reviewer check the application names, versions, architecture, content share path and the dependency order of the Application Group.
3. Save the preview output with the change record.

### 7.6 Publish to MECM

1. Run the same command without `-WhatIf`:

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\Publish-MECMStoreApp.ps1 -PackagePath ".\StoreDownloads\Windows Calculator\2021.2607.0.0"
   ```

2. At the **MECM UNC Content Share** prompt, press **Enter** to accept the discovered default or type the approved share path. Pass `-ContentShare` to skip the prompt.
3. If the share permission preflight reports missing entries, accept the repair only if it matches the approved share ACL.
4. Confirm the run ends with `All applications processed and provisioned successfully.` and that the execution summary shows the expected package count.

![Publish-MECMStoreApp output with execution summary](images/calculator-demo/02-publish.png)

**Result:** one application per package (frameworks under `_Frameworks`), all with device-wide provisioning, plus an Application Group named `<PackageName> <Version> - Application Group`. Nothing is deployed or distributed yet.

> If the run reports an **ACTION REQUIRED** block, the app already exists in MECM at a different version. Follow [8. Updating to a new version](#8-updating-to-a-new-version) instead.

### 7.7 Verify the MECM objects

1. In the console, go to **Software Library > Application Management > Applications > Windows Store Applications > `<PackageName>` > `v.<Version>`** and confirm the application exists with status **Active**.

   ![Calculator application in the console](images/calculator-demo/03-application.png)

2. Open the **Deployment Types** tab, double-click the deployment type and select **User Experience**. Confirm **Provision this application for all users on the device** is ticked. Click **Cancel**.

   ![Provision this application for all users on the device](images/calculator-demo/04-provision-all-users.png)

3. Go to **Application Groups > Windows Store Applications > `<PackageName>` > `v.<Version>`**, open the group's properties and select **Application Group**. Confirm frameworks come first and the app is last. Click **Cancel**.

   ![Application Group install order](images/calculator-demo/05-application-group-order.png)

### 7.8 Prepare the pilot collection

Use an existing pilot collection if one is approved. Otherwise create one:

1. **Assets and Compliance > Device Collections > Create Device Collection.**
2. **Name:** `<App Name> - Pilot`. **Limiting collection:** the approved workstation collection (the example uses `All Desktop and Server Clients`).
3. Add membership rules for the pilot devices, then finish the wizard.

![Create Device Collection Wizard](images/calculator-demo/06-create-collection.png)

> The lab example (`Windows Calculator - Store Demo`) was created with no membership rules to show the steps, so the console warned that it would have no members. A real pilot collection needs members.

### 7.9 Deploy the Application Group to the pilot

Always deploy the **Application Group**, not the individual applications, so frameworks install first.

1. Select the group under **Application Groups** and click **Deploy**.
2. **General:** select the pilot collection.

   ![Deploy Software Wizard - General](images/calculator-demo/07-deploy-general.png)

3. **Content:** click **Add > Distribution Point** (or **Distribution Point Group**) and select the approved targets. The wizard distributes the content for the group's applications.

   ![Deploy Software Wizard - Content](images/calculator-demo/08-deploy-content.png)

4. **Deployment Settings:** Action **Install**. Purpose **Available** for the pilot. Use **Required** only where the change record approves automatic installation.

   ![Deploy Software Wizard - Deployment Settings](images/calculator-demo/09-deploy-settings.png)

5. **Scheduling, User Experience, Alerts:** leave the defaults unless the change record says otherwise.
6. **Summary:** check the software, collection, action and purpose, then click **Next**.

   ![Deploy Software Wizard - Summary](images/calculator-demo/10-deploy-summary.png)

7. **Completion:** confirm the wizard reports success, then click **Close**.

   ![Deploy Software Wizard - Completion](images/calculator-demo/11-deploy-complete.png)

### 7.10 Verify distribution and deployment

1. Select the Application Group and open the **Deployments** tab. Confirm the deployment to the pilot collection with the expected purpose.

   ![Application Group deployment](images/calculator-demo/12-deployment-created.png)

2. Go to **Monitoring > Distribution Status > Content Status**, search for the app and confirm **Compliance %** reaches 100 for the app and each framework.

   ![Content Status at 100%](images/calculator-demo/13-content-status.png)

3. On a pilot device, run **Machine Policy Retrieval & Evaluation Cycle** from the Configuration Manager control panel, then install the app from Software Center.
4. Confirm the install from an elevated PowerShell on the device:

   ```powershell
   Get-AppxProvisionedPackage -Online | Where-Object DisplayName -like '*Calculator*'
   Get-AppxPackage -AllUsers -Name Microsoft.WindowsCalculator | Select-Object Name, Version, Status
   ```

5. Sign in as a second user and confirm the app is present.
6. If the install fails, check `AppEnforce.log`, `AppDiscovery.log` and `AppIntentEval.log` in `%WINDIR%\CCM\Logs` and see [10. Troubleshooting](#10-troubleshooting).

### 7.11 Promote to production

1. Record pilot results in the change record and get production approval.
2. Deploy the same Application Group to the production collection, repeating 7.9 with the approved purpose and schedule.
3. Monitor **Monitoring > Deployments** until compliance meets the target in the change record.

## 8. Updating to a new version

Applications are named by package identity without a version, so a newer build matches the existing application. The publisher does **not** change MECM for a newer build unless told to.

1. Re-run 7.2 to 7.4 for the app. The new build lands in a new version folder. Existing folders are untouched.
2. Preview, then publish with `-UpdateExisting`:

   ```powershell
   .\Publish-MECMStoreApp.ps1 -PackagePath ".\StoreDownloads\<App Name>\<New Version>" -UpdateExisting -WhatIf
   .\Publish-MECMStoreApp.ps1 -PackagePath ".\StoreDownloads\<App Name>\<New Version>" -UpdateExisting
   ```

   This updates each deployment type's content location and the application's `SoftwareVersion` in place.

3. **Redistribute content** for every application the run lists, or devices keep receiving the old package.
4. Re-check the Application Group order if the dependency set changed.
5. Pilot the update (7.10) before production.

Where a cleaner audit trail is required, create a new application version and use **Supersedence** instead. See [Updating to a new version](../MECM-Store-App-Deployment-Guide.md#updating-to-a-new-version) in the deployment guide.

## 9. Removal and rollback

### 9.1 Remove the app from devices

Deploy the Application Group with Action **Uninstall** to the affected collection, or remove the app from a single device with [`Remove-StoreApp.ps1`](../Remove-StoreApp.ps1) through **MECM Run Scripts**. Frameworks shared with other apps are not removed.

### 9.2 Remove toolkit-created MECM objects

1. Export the target applications and Application Group from the console.
2. Preview the removal and save the target list:

   ```powershell
   .\Remove-MECMStoreApp.ps1 -AppName Microsoft.WindowsCalculator -WhatIf
   ```

3. Have the peer reviewer approve the exact objects.
4. Run it without `-WhatIf`. Review the framework list (**EXCLUSIVE** or **SHARED**) and type `REMOVE` to confirm. Shared frameworks are kept unless `-RemoveSharedFrameworks` is passed with separate approval.
5. Delete any pilot collection created only for this app.
6. Confirm unrelated applications, groups and content are intact.

The script only touches objects carrying the toolkit marker and removes their deployments first. Do not combine `-Force`, `-All` and `-RemoveStagedContent` in production without an approved destructive-change procedure.

## 10. Troubleshooting

| Symptom | Likely cause | Action |
|---|---|---|
| `... is not digitally signed` when running a script | Downloaded scripts are blocked | `Get-ChildItem -Recurse \| Unblock-File`, or launch with `-ExecutionPolicy Bypass` |
| `Resolved 0 downloadable packages for arch 'x64'` | App ships only neutral or other architectures | Re-run with `-Arch all` |
| `No WuCategoryId found` | Product is not delivered through FE3 | Out of scope (see 2) |
| Publisher stops at the share preflight | Missing share entry, declined repair or explicit Deny | Fix the share ACL, then re-run |
| `ACTION REQUIRED` at the end of a publish | App exists at a different version | Follow section 8 |
| `0x80073CF3` on the client | A framework was not installed first | Check the group order, architecture match and framework content status |
| `0x800B0109` or trust errors | Signing chain not trusted on the image | Fix the device certificate store per policy |
| App installed but missing for a signed-in user | Device-level provisioning applies at next sign-in | Sign the user out and back in |

More detail: [README troubleshooting](../README.md#troubleshooting) and [Verification and troubleshooting](../MECM-Store-App-Deployment-Guide.md#verification-and-troubleshooting).

## 11. Records

Keep these with the change record:

- App name, ProductId, version and architecture
- Signature check output and `manifest-sha256.csv`
- Transfer and scan evidence (disconnected environments)
- `Publish-MECMStoreApp.ps1 -WhatIf` output and the final execution summary
- Pilot collection, deployment settings and pilot results
- Production approval and final compliance figures
- For removals: the `-WhatIf` target list and approval

## Appendix A: Quick checklist

- [ ] ProductId identified and recorded
- [ ] Packages downloaded (`Done. Saved to:`)
- [ ] All signatures `Valid` and signed by Microsoft
- [ ] SHA-256 manifest created and reviewed
- [ ] Transfer completed and hashes match (disconnected only)
- [ ] Publish `-WhatIf` reviewed by a peer
- [ ] Publish completed successfully
- [ ] Application, provisioning setting and group order verified
- [ ] Pilot collection ready with members
- [ ] Application Group deployed to pilot (Install / Available)
- [ ] Content Status at 100% for all applications
- [ ] Pilot install verified for two users
- [ ] Production approval recorded
- [ ] Production deployment monitored to target

## Revision history

| Version | Date | Author | Change |
|---|---|---|---|
| 1.0 | ________ | ________ | Initial release |
