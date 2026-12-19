<#
.SYNOPSIS
    Collect a Windows desktop Store release for disconnected deployment using WinGet.
.DESCRIPTION
    Review source and publisher terms in WinGet. The default requires a matching
    license. Use -SkipLicense only when separate authorization covers deployment
    without an XML file. No other download service is tried on failure.
.PARAMETER WithLicense
    Compatibility switch. The license is requested by default.
.PARAMETER Force
    Replace the local release only after a fresh download passes validation.
.EXAMPLE
    .\Download-StoreApp.ps1 -Id 9N318R854RHH -Arch x64
#>
[CmdletBinding()]
param(
    [string[]]$Id,
    [ValidateSet('x64','x86','arm64')][string]$Arch='x64',
    [string]$OutDir=(Join-Path $PWD 'StoreDownloads'),
    [switch]$Force,
    [switch]$WithLicense,
    [switch]$SkipLicense
)
$ErrorActionPreference='Stop'
. "$PSScriptRoot/StorePackage.ps1"
if ($WithLicense -and $SkipLicense) { throw 'Choose one licensing mode.' }
$null = Get-Command winget -ErrorAction Stop
$root = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutDir)
$null = [IO.Directory]::CreateDirectory($root)

function Resolve-StoreProduct {
    param([string]$Query)
    $Query = $Query.Trim()
    if (!$Query) { throw 'Enter an app name or product ID.' }
    if ($Query -match '^(winget|app ?installer|winget-cli|Microsoft\.DesktopAppInstaller)$') { return '9NBLGGH4NNS1' }
    if ($Query -match '^https://(?:apps|www)\.microsoft\.com/(?:[^/?#]+/)*([A-Za-z0-9]{12,14})(?:[/?#]|$)') { $Query=$Matches[1] }
    if ($Query -notmatch '^[A-Za-z0-9]{12,14}$') {
        & winget search --query $Query --source msstore | Out-Host
        if ($LASTEXITCODE -ne 0) { throw "WinGet search failed ($LASTEXITCODE)." }
        if ([Console]::IsInputRedirected) { throw 'Supply the exact Store product ID for unattended use.' }
        $Query = (Read-Host 'Enter the Store product ID from the results').Trim()
    }
    if ($Query -notmatch '^[A-Za-z0-9]{12,14}$') { throw 'Invalid Store product ID.' }
    $Query.ToUpperInvariant()
}

function Save-StoreRelease {
    param([string]$ProductId)
    $token = [guid]::NewGuid().ToString('N')
    $work = Join-Path $root ".pending-$token"
    $raw = Join-Path $work 'winget'
    $flat = Join-Path $work 'release'
    $null = [IO.Directory]::CreateDirectory($flat)
    try {
        $options = @('download','--id',$ProductId,'--exact','--source','msstore',
            '--architecture',$Arch,'--platform','Windows.Desktop','--download-directory',$raw)
        if ($SkipLicense) { $options += '--skip-license' }
        & winget @options | Out-Host
        if ($LASTEXITCODE -ne 0) { throw "WinGet download failed ($LASTEXITCODE)." }

        $items = @(Get-ChildItem -LiteralPath $raw -Recurse -File -Force)
        $licenses = @($items | Where-Object Name -like '*_License.xml')
        $licenseHash = $null
        if (!$SkipLicense) {
            if ($licenses.Count -ne 1 -or $licenses[0].Name -ne "$($ProductId)_License.xml" -or !$licenses[0].Length) {
                throw "Expected one $($ProductId)_License.xml from WinGet."
            }
            $doc = New-Object System.Xml.XmlDocument
            $doc.XmlResolver = $null
            $doc.Load($licenses[0].FullName)
            $licenseHash = Get-StoreHash $licenses[0].FullName
            [IO.File]::Move($licenses[0].FullName,(Join-Path $flat $licenses[0].Name))
        } elseif ($licenses.Count) { throw 'Unexpected license in a package-only download.' }

        foreach ($item in $items) {
            if ($item.Extension -in '.appx','.msix','.appxbundle','.msixbundle') {
                [IO.File]::Move($item.FullName,(Join-Path $flat $item.Name))
            }
        }
        $plan = @(Get-StorePlan $flat $Arch -CheckSignatures)
        $main = $plan[-1].Identity
        [ordered]@{
            ProductId=$ProductId; Package=$main.PackageName; Version=$main.Version
            Publisher=$main.Publisher; Arch=$Arch; LicenseHash=$licenseHash
            LicenseRequested=(!$SkipLicense)
        } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $flat 'StoreRelease.json') -Encoding UTF8
        $null = & "$PSScriptRoot/docs/video-guides/PackageManifest.ps1" -Mode Create -Directory $flat
        $hash = Get-StoreHash (Join-Path $flat 'manifest-sha256.csv')
        $null = Test-StoreRelease $flat $Arch $hash

        $parent = Join-Path $root "$ProductId-$Arch"
        $null = [IO.Directory]::CreateDirectory($parent)
        $dest = Join-Path $parent $main.Version
        $backup = Join-Path $root ".previous-$token"
        if ([IO.Directory]::Exists($dest)) {
            if (!$Force) {
                $null = Test-StoreRelease $dest $Arch $hash
                Write-Host "Verified existing release at $dest"
                return [pscustomobject]@{Directory=$dest; ManifestHash=$hash}
            }
            [IO.Directory]::Move($dest,$backup)
        }
        try { [IO.Directory]::Move($flat,$dest) }
        catch {
            if ([IO.Directory]::Exists($backup)) { [IO.Directory]::Move($backup,$dest) }
            throw
        }
        if ([IO.Directory]::Exists($backup)) { Write-Warning "Previous release retained for manual review at $backup" }
        Write-Host "Verified $($main.PackageName) $($main.Version) from $ProductId. Protect the manifest hash separately."
        [pscustomobject]@{Directory=$dest; ManifestHash=$hash}
    } finally {
        if ([IO.Directory]::Exists($work)) { [IO.Directory]::Delete($work,$true) }
    }
}

if (!$Id) {
    if ([Console]::IsInputRedirected) { throw 'Supply -Id.' }
    $Id = @()
    do {
        $entry = Read-Host 'Store product ID, link or search term (blank to finish)'
        if ($entry.Trim()) { $Id += $entry.Trim() }
    } while ($entry.Trim())
    if (!$Id) { throw 'No app selected.' }
}
$failed = @()
foreach ($query in $Id) {
    try { Save-StoreRelease (Resolve-StoreProduct $query) }
    catch { $failed += "$query - $($_.Exception.Message)" }
}
if ($failed.Count) { throw ($failed -join [Environment]::NewLine) }
