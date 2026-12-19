# How the Microsoft Store download worked in the video

> **Recorded v2 workflow.** This article explains the original FE3 client shown on screen. For a current deployment use the [WinGet workflow](../../README.md#get-the-app-on-a-connected-windows-11-pc). The current downloader no longer calls FE3 directly.

[Watch Part 1 at 2:12](https://www.youtube.com/watch?v=EG1Fp7MQ0Zw&t=132s) · [Open Download-StoreApp.ps1](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments/blob/56547c047229dc6ae459d9525486f8d0fa972bf2/Download-StoreApp.ps1) · [Return to the installation guide](Part-1-New-Install-Guide.md)

You type **Microsoft Journal** in PowerShell. How does the script turn those two words into **six packages and a license** that you can take offline?

The Store tells PowerShell **which app** you selected. Windows Update tells it **which files** belong to that app and **where to get them**. PowerShell downloads the files. For Journal, WinGet also uses your organization's account to get the license Windows checks when the user opens the app.

## Deployment architecture

Read the four boxes across the top from left to right. The staging PC starts each conversation. The arrows point both ways because Microsoft sends a reply. The dashed lines mark the air gap. You move the verified folder across it using your approved transfer process.

![The connected PC finds Journal in the Store, requests package links from Windows Update, downloads six packages and retrieves a license. The offline team verifies the files, publishes them through MECM and tests launch.](../images/store-offline/Journal-Download-and-Deployment.svg)

[Full size](../images/store-offline/Journal-Download-and-Deployment.svg) · [4K PNG](../images/store-offline/Journal-Download-and-Deployment.png) · [Visio](../images/store-offline/Journal-Download-and-Deployment.vsdx) · [Draw.io](../images/store-offline/Journal-Download-and-Deployment.drawio)

## 1. Store catalog · Which app did I select?

In the video, we ran `Download-StoreApp.ps1` with `-WithLicense` on a connected Windows PC. You can start either way from the toolkit folder.

| If you know… | Run this in PowerShell | What happens first |
|---|---|---|
| The app name | `.\Download-StoreApp.ps1 -WithLicense` | Type `Microsoft Journal`, press Enter, then submit a blank line. Choose the matching result. |
| The Store product ID | `.\Download-StoreApp.ps1 -Id 9N318R854RHH -WithLicense` | PowerShell skips the name search and looks up that exact listing. |

### What do POST and GET mean here?

Read `POST /v9.0/manifestSearch` as **“Send my search terms to the Store's search service.”** You only type the app name. PowerShell handles the rest.

A web **request** has an address, an instruction such as POST or GET, and sometimes a message. The service's answer is its **response**. Here's the exchange in plain English.

| What PowerShell asks | What Microsoft returns |
|---|---|
| **POST** · “Which apps match the words Microsoft Journal?” | A list of titles and product IDs. You pick Microsoft Journal (`9N318R854RHH`). |
| **GET** · “Show me the catalog entry for `9N318R854RHH`.” | Details for one product, including the category Windows Update uses to find Journal's files. |

**Why POST for a search?** The Store's search service expects your words in the body of the request, much like submitting a filled-in search form. `POST` tells the service to process that message. The address ends in `/v9.0/manifestSearch`, which selects the search operation. The search only returns matches. It doesn't publish or install anything.

**Why GET next?** PowerShell now has a precise address for the listing. The product ID goes in the address itself, like `/v7.0/products/9N318R854RHH`. PowerShell asks Microsoft's catalog service, **DisplayCatalog**, to return that entry. This is where both starting commands meet.

The catalog gives PowerShell a second identifier. The script prints both.

| Console label | Meaning | Who uses it next? |
|---|---|---|
| `ProductId` | `9N318R854RHH` identifies the Store listing for Journal. | WinGet uses this ID later to request the license. |
| `CategoryId` | The catalog calls this `WuCategoryId`. It connects the Store listing to Journal's Windows Update records. | PowerShell sends this value to Windows Update to ask for the package list. |

<details>
<summary>See the actual search message and the catalog address</summary>

An **endpoint** is the address a program contacts for a particular task. The [search function](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments/blob/56547c047229dc6ae459d9525486f8d0fa972bf2/Download-StoreApp.ps1#L341-L352) sends a POST to the following endpoint.

```text
https://storeedgefd.dsx.mp.microsoft.com/v9.0/manifestSearch
```

The message body uses **JSON**, a text format that pairs field names with values. This is the body for our example. You don't have to type it.

```json
{
  "Query": {
    "KeyWord": "Microsoft Journal",
    "MatchType": "Substring"
  }
}
```

`KeyWord` holds the text you typed. `Substring` asks the service to find matches that contain that text. PowerShell reads each result's `PackageName` and `PackageIdentifier` and [presents a numbered list](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments/blob/56547c047229dc6ae459d9525486f8d0fa972bf2/Download-StoreApp.ps1#L647-L664).

After you select Journal, [Resolve-CategoryId](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments/blob/56547c047229dc6ae459d9525486f8d0fa972bf2/Download-StoreApp.ps1#L192-L237) uses GET with this address.

```text
https://displaycatalog.mp.microsoft.com/v7.0/products/9N318R854RHH?market=US&languages=en-US&fieldsTemplate=details
```

The part after `?` requests US market data, English text and product details. The script looks for `WuCategoryId` in the first product option's fulfillment data, then in the product properties. If neither supplies it, the script stops before contacting Windows Update.

For the formal definitions, see [HTTP GET](https://www.rfc-editor.org/rfc/rfc9110.html#section-9.3.1) and [HTTP POST](https://www.rfc-editor.org/rfc/rfc9110.html#section-9.3.3). Other services can use these methods for different tasks.

</details>

## 2. Windows Update FE3 · Which files do I need?

### What are FE3 and SOAP?

**FE3** is the Windows Update service the script contacts to find Store packages. Its network name starts with `fe3`. The script asks for information about Journal. It doesn't run a general Windows update scan or install patches on the staging PC.

**SOAP** (originally [Simple Object Access Protocol](https://www.w3.org/TR/soap11/)) defines the structure of the messages PowerShell sends to FE3. Those messages use **XML**, a text format with named tags such as `<GetCookie>`. The script sends each message by POST over **HTTPS**, which encrypts the connection. The Store search and FE3 both use POST, but they receive different messages and do different jobs.

### How PowerShell communicates with FE3

| What PowerShell asks | Operation in the code | What the answer is for |
|---|---|---|
| “Can I start a session?” | [GetCookie](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments/blob/56547c047229dc6ae459d9525486f8d0fa972bf2/Download-StoreApp.ps1#L239-L251) | FE3 returns an encrypted value called a **cookie**. PowerShell includes it in the next message so FE3 can recognize the session. |
| “Which packages are available for Journal?” | [SyncUpdates](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments/blob/56547c047229dc6ae459d9525486f8d0fa972bf2/Download-StoreApp.ps1#L253-L304) | PowerShell sends the cookie, category ID and release channel (`Retail` by default). FE3 replies with file names, sizes and version details. This information about files is called **metadata**. |
| “Where can I download this revision?” | [GetExtendedUpdateInfo2](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments/blob/56547c047229dc6ae459d9525486f8d0fa972bf2/Download-StoreApp.ps1#L306-L338) | PowerShell sends an update ID and revision number. FE3 returns file links. The script repeats this for each distinct update ID. |

### What makes the request anonymous?

The [SOAP header](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments/blob/56547c047229dc6ae459d9525486f8d0fa972bf2/Download-StoreApp.ps1#L102-L145) contains an empty ticket labeled `AAD`. It carries no user's sign-in token. FE3 issues the session cookie directly to PowerShell. This step needs no browser, sign-in or Store app. **That cookie cannot activate Journal.** The license comes from a separate request in step 4.

<details>
<summary>See how the XML message and reply fit together</summary>

All three operations go to the same address.

```text
https://fe3.delivery.mp.microsoft.com/ClientWebService/client.asmx
```

The **envelope** holds the message. The **header** tells FE3 which operation to perform. The **body** supplies its inputs. Here is a shortened illustration of the first call. It omits the full action address, XML namespaces and ticket fields.

```xml
<Envelope>
  <Header>
    <Action>GetCookie</Action>
  </Header>
  <Body>
    <GetCookie>
      <currentTime>...current UTC time...</currentTime>
      <protocolVersion>1.81</protocolVersion>
    </GetCookie>
  </Body>
</Envelope>
```

PowerShell reads `GetCookieResult.EncryptedData` from the reply and includes that value in `SyncUpdates`. The [sync request](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments/blob/56547c047229dc6ae459d9525486f8d0fa972bf2/Download-StoreApp.ps1#L277-L304) describes a Windows desktop running build `10.0.22631.0` with US English settings. These values are fixed in the script. The script applies `-Arch` later, locally. Test compatibility on your target Windows build.

See the [SOAP 1.2 specification](https://www.w3.org/TR/soap12-part1/) and Microsoft's [GetCookie definition](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-wusp/36a5d99a-a3ca-439d-bcc5-7325ff6b91e2).

</details>

### Follow one file through FE3

How does PowerShell save a Visual C++ library under the right name when the download link contains no filename? FE3 supplies a **digest**, a short value calculated from a file's contents. The script uses the matching values in two replies to pair the filename with its link.

<details>
<summary>Work through the two matches for one Visual C++ library</summary>

These sample IDs are shortened to illustrate the [matching code](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments/blob/56547c047229dc6ae459d9525486f8d0fa972bf2/Download-StoreApp.ps1#L397-L484).

1. One part of the package list says record `42` describes update `U`, revision `7`. Another part says record `42` includes a VCLibs file with digest `D`. The matching **record number** connects the file to its update.
2. PowerShell requests locations for update `U`, revision `7`. The reply contains several links. PowerShell selects the one marked `FileDigest = D`. The matching **digest** connects the filename to its link.

The script can now save the package under its Windows package name even if FE3 returns links in a different order. The separate SHA-256 check in the transfer procedure reads the actual saved files.

[Microsoft's definition of the file-location response](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-wusp/2f66a682-164f-47ec-968e-e43c0a85dc21)

</details>

## 3. Content delivery · When do the files download?

**`Found 6 package(s)` means PowerShell has selected six files.** Watch for `Downloading` or `Already present` next. Only at this point does [the download loop](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments/blob/56547c047229dc6ae459d9525486f8d0fa972bf2/Download-StoreApp.ps1#L535-L573) fetch each missing file from its delivery address. This is another GET. Earlier, GET retrieved a catalog entry. Here, GET retrieves the file itself.

### Why Journal produced six packages

[At 2:34 in the video](https://www.youtube.com/watch?v=EG1Fp7MQ0Zw&t=154s), we got one Journal bundle and five **frameworks**, the shared libraries the app uses.

| Files | What they provide |
|---|---|
| 1 Journal bundle | The application itself |
| 2 Visual C++ libraries | `Microsoft.VCLibs.140.00` and `Microsoft.VCLibs.140.00.UWPDesktop` are separate packages. Windows can require both. |
| 2 .NET Native packages | The runtime and framework used by the app |
| 1 UI.Xaml package | Windows user interface controls |

The [default filters](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments/blob/56547c047229dc6ae459d9525486f8d0fa972bf2/Download-StoreApp.ps1#L469-L520) keep `x64` and `neutral` packages, skip encrypted copies and keep the highest returned version for each package name, architecture and publisher ID. A neutral bundle can contain files for several processor types. Your release may return a different count.

## 4. WinGet and Entra ID · Why does a free app need a sign-in?

Journal was free to download in the lab. Windows still checked for a Store license when the user opened it offline. [At 2:51](https://www.youtube.com/watch?v=EG1Fp7MQ0Zw&t=171s), the video explains why we added `-WithLicense`.

### Where the seventh file comes from

[Save-StoreLicense](https://github.com/MECMwithShawn/Windows-Store-Offline-Environments/blob/56547c047229dc6ae459d9525486f8d0fa972bf2/Download-StoreApp.ps1#L575-L612) starts **WinGet**, the Windows package manager. It selects the Microsoft Store source (`msstore`) and requests Journal by product ID. **Microsoft Entra ID** authenticates your organization's work account. [Microsoft lists the required roles](https://learn.microsoft.com/en-us/windows/package-manager/winget/download) as License Administrator, User Administrator or Global Administrator.

You may see a second download. WinGet uses a temporary folder. The script copies only **`9N318R854RHH_License.xml`** into Journal's version folder and removes the temporary files. Keep this license within your organization.

Look for **`Store license saved`** and check the folder. The script can print `Done` after a WinGet warning. If the XML is missing, check the WinGet output, account and role. Some publishers restrict offline licensing.

## Verify the transfer and test the launch

In the recording, `.\StoreDownloads\Microsoft Journal\1.25336.1113.0\` held seven files before verification. Use the folder for the release you actually downloaded.

1. **On the connected PC**, check package signatures and publishers. The downloader can reuse an existing file based on size alone. Run [PackageManifest.ps1](PackageManifest.ps1) in Create mode to make a spreadsheet-friendly text file (CSV) listing each file and its SHA-256 hash, a value calculated from the bytes in that file. The CSV becomes the eighth file.
2. **Across the air gap**, move the folder through your approved process. Record the CSV's own hash separately through a trusted channel. On the receiving PC, check that hash first, then run Verify against the original CSV. [Follow the exact verification commands](Part-1-New-Install-Guide.md#2-verify-the-source-and-the-transfer).
3. **On the pilot**, install the group from Software Center and open Journal as the intended user. A cached license can hide a problem. In the [unlicensed test at 11:12](https://www.youtube.com/watch?v=EG1Fp7MQ0Zw&t=672s), installation succeeded and launch failed with `0x803FB017`.

## Network paths behind the arrows

If a step fails, start with the last message PowerShell printed. The service that answered the previous request may be different from the one failing now.

| Symptom | What to check |
|---|---|
| Name search fails, but the product ID works | Check access to `storeedgefd.dsx.mp.microsoft.com`. Using the ID skips this call only. |
| `No WuCategoryId found` | Check the product and market returned by `displaycatalog.mp.microsoft.com`. PowerShell needs the category before it can query FE3. |
| Failure at `Getting FE3 cookie` or `Syncing updates` | Check the proxy or connection to `fe3.delivery.mp.microsoft.com`. For `Joined 0 packages`, inspect `SyncUpdates-dump.xml` in the current directory locally before sharing any details. |
| `Skipped` followed by an update ID | A location request failed. The script continues. Check the list for missing packages before publishing. |
| `Resolved 0 downloadable packages` | Check previous warnings and architecture filters. A diagnostic run with `-Arch all` broadens the selection. |
| Package names appear, then the transfer times out | Check the exact delivery host in your proxy logs. The script looks for links under `delivery.mp.microsoft.com` or `windowsupdate.com`. It makes up to three attempts per file, with a 60-second timeout and two seconds between attempts. |
| Packages arrive without the expected XML | Check WinGet and the work account used for licensing. FE3 can succeed independently. |

For internal traffic, the publisher writes to a Windows network share using SMB, typically TCP 445. The client requests policy and content locations from the management point, then retrieves files from an eligible source such as the distribution point. Many sites use TCP 80 for HTTP or 443 for HTTPS. Check [your site's port configuration](https://learn.microsoft.com/en-us/intune/configmgr/core/plan-design/hierarchy/ports) and [see how MECM delivers Journal](Part-1-New-Install-Guide.md#how-mecm-delivers-journal).
