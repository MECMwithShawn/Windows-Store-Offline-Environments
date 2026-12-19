# Shared by the connected downloader and the disconnected publisher.
# The outer bundle identity is used for provisioning detection. Dependencies
# come from the inner application for the selected desktop architecture.
Add-Type -AssemblyName System.IO.Compression.FileSystem
Add-Type -AssemblyName System.IO.Compression

function Read-StoreXml {
    param($Archive, [string]$EntryName)
    $entry = $Archive.GetEntry($EntryName)
    if (!$entry) { throw "Missing $EntryName" }
    $stream = $entry.Open()
    try {
        $doc = New-Object System.Xml.XmlDocument
        $doc.XmlResolver = $null
        $doc.Load($stream)
        return $doc
    } finally { $stream.Dispose() }
}

function Read-StorePackage {
    param([IO.FileInfo]$File, [string]$Arch)
    $zip = [IO.Compression.ZipFile]::OpenRead($File.FullName)
    try {
        if ($File.Extension -like '*bundle') {
            $bundle = (Read-StoreXml $zip 'AppxMetadata/AppxBundleManifest.xml').Bundle
            $id = $bundle.Identity
            $architecture = 'neutral'
            $members = @($bundle.Packages.Package | Where-Object { $_.Type -eq 'application' -and $_.IsStub -ne 'true' })
            $matchesForArch = @($members | Where-Object { $_.Architecture -eq $Arch })
            if (!$matchesForArch.Count) {
                $matchesForArch = @($members | Where-Object { $_.Architecture -eq 'neutral' })
            }
            if ($matchesForArch.Count -ne 1) { throw "Expected one $Arch application inside $File" }
            $member = $matchesForArch[0]
            $inputStream = $zip.GetEntry($member.FileName).Open()
            $buffer = [IO.MemoryStream]::new()
            try {
                $inputStream.CopyTo($buffer)
                $buffer.Position = 0
                $inner = [IO.Compression.ZipArchive]::new($buffer,[IO.Compression.ZipArchiveMode]::Read)
                try { $manifest = (Read-StoreXml $inner 'AppxManifest.xml').Package }
                finally { $inner.Dispose() }
            } finally { $buffer.Dispose(); $inputStream.Dispose() }
            if ($manifest.Identity.Name -ne $id.Name -or $manifest.Identity.Publisher -ne $id.Publisher) {
                throw "Bundle and application identity mismatch in $File"
            }
        } else {
            $manifest = (Read-StoreXml $zip 'AppxManifest.xml').Package
            $id = $manifest.Identity
            $architecture = [string]$id.ProcessorArchitecture
            if (!$architecture) { $architecture = 'neutral' }
        }
        if ($architecture -notin @($Arch,'neutral') -or $manifest.Properties.ResourcePackage -eq 'true') {
            throw "Unexpected architecture or standalone resource in $File"
        }
        if ($id.Name -notmatch '^[A-Za-z0-9][A-Za-z0-9.-]{2,49}$' -or !$id.Publisher -or
            $id.Version -notmatch '^\d+\.\d+\.\d+\.\d+$' -or [version]$id.Version -le [version]'0.0.0.0') {
            throw "Invalid package identity in $File"
        }
        $deps = @($manifest.SelectNodes("./*[local-name()='Dependencies']/*[local-name()='PackageDependency']"))
        [pscustomobject]@{
            File = $File
            Name = $File.Name
            Identity = [pscustomobject]@{
                PackageName = [string]$id.Name
                Version = [string]$id.Version
                Architecture = $architecture
                Publisher = [string]$id.Publisher
            }
            IsFramework = ($manifest.Properties.Framework -eq 'true')
            Dependencies = $deps
            Hash = (Get-FileHash -LiteralPath $File.FullName -Algorithm SHA256).Hash
        }
    } finally { $zip.Dispose() }
}

function Get-StorePlan {
    param([string]$Directory, [string]$Arch, [switch]$CheckSignatures)
    $files = @(Get-ChildItem -LiteralPath $Directory -Force)
    $packages = @{}
    foreach ($file in $files) {
        if ($file.PSIsContainer -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Supply one flat release folder without links or nested releases.'
        }
        if ($file.Extension -notin '.appx','.msix','.appxbundle','.msixbundle') { continue }
        if ($file.Name -match '[^a-zA-Z0-9_.~()+ -]') { throw "Unsupported package filename $file" }
        if ($CheckSignatures) {
            $sig = Get-AuthenticodeSignature -LiteralPath $file.FullName -ErrorAction Stop
            if ($sig.Status -ne 'Valid' -or !$sig.SignerCertificate) { throw "Unverified signature on $file" }
        }
        $item = Read-StorePackage $file $Arch
        $key = $item.Identity.PackageName
        if ($packages.ContainsKey($key)) { throw "Multiple packages for $key. Select a single version and architecture." }
        $packages[$key] = $item
    }
    $main = @($packages.Values | Where-Object { !$_.IsFramework })
    if ($main.Count -ne 1) { throw "Expected one main application, found $($main.Count)." }
    # A dependency edge takes priority over the traditional tie-break order.
    $done = @{}
    while ($done.Count -lt $packages.Count) {
        $ready = foreach ($pkg in $packages.Values) {
            if ($done.ContainsKey($pkg.Identity.PackageName)) { continue }
            if (!$pkg.IsFramework -and $done.Count -lt ($packages.Count - 1)) { continue }
            $blocked = $false
            foreach ($dep in $pkg.Dependencies) {
                $candidate = $packages[[string]$dep.Name]
                if (!$candidate -or !$candidate.IsFramework -or
                    ($dep.Publisher -and $dep.Publisher -ne $candidate.Identity.Publisher) -or
                    ($dep.MinVersion -and [version]$candidate.Identity.Version -lt [version]$dep.MinVersion)) {
                    throw "Missing or incompatible dependency $($dep.Name) for $($pkg.Identity.PackageName)"
                }
                if (!$done.ContainsKey([string]$dep.Name)) { $blocked = $true }
            }
            if (!$blocked) { $pkg }
        }
        if (!$ready) { throw 'Circular package dependencies.' }
        $next = $ready | Sort-Object { switch -Regex ($_.Identity.PackageName) {
            'VCLibs|CRT' { 1; break }
            'NET\.Native\.Runtime' { 2; break }
            'NET\.Native\.Framework' { 3; break }
            'UI\.Xaml' { 4; break }
            default { 5 }
        } }, { $_.Identity.PackageName } | Select-Object -First 1
        $done[$next.Identity.PackageName] = $true
        $next
    }
}

function Get-StoreHash {
    param([string]$Path)
    $stream = [IO.File]::OpenRead($Path)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-','') }
    finally { $sha.Dispose(); $stream.Dispose() }
}

function Test-StoreRelease {
    param([string]$Directory,[string]$Arch,[string]$ExpectedHash)
    $csv = Join-Path $Directory manifest-sha256.csv
    if (!$ExpectedHash -or (Get-StoreHash $csv) -ne $ExpectedHash) { throw 'Manifest differs from the trusted SHA-256.' }
    $null = & "$PSScriptRoot/docs/video-guides/PackageManifest.ps1" -Mode Verify -Directory $Directory
    $receipt = Get-Content -LiteralPath (Join-Path $Directory 'StoreRelease.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $plan = @(Get-StorePlan $Directory $Arch)
    $inventory = @{}
    foreach ($row in (Import-Csv -LiteralPath $csv -Encoding UTF8)) { $inventory[$row.File] = $row.Hash }
    if ((Get-StoreHash $csv) -ne $ExpectedHash) { throw 'Manifest changed during verification.' }
    foreach ($entry in $plan) {
        if ($inventory[$entry.Name] -ne $entry.Hash) { throw "Package changed during verification: $($entry.Name)" }
    }
    $main = $plan[-1].Identity
    if ($receipt.ProductId -notmatch '^[a-z0-9]{12,14}$' -or $receipt.Arch -ne $Arch -or
        $receipt.Package -ne $main.PackageName -or $receipt.Version -ne $main.Version -or $receipt.Publisher -ne $main.Publisher) {
        throw 'Download receipt does not match the application or target architecture.'
    }
    $xml = @(Get-ChildItem -LiteralPath $Directory -File -Force -Filter '*.xml')
    if ($receipt.LicenseRequested -isnot [bool]) { throw 'Missing license mode in receipt.' }
    if (!$receipt.LicenseRequested) {
        if ($xml.Count -or $receipt.LicenseHash) { throw 'Unexpected license in unlicensed release.' }
        return [pscustomobject]@{ Packages=$plan; License=$null; Receipt=$receipt }
    }
    if ($xml.Count -ne 1 -or $xml[0].Name -ne "$($receipt.ProductId)_License.xml" -or
        $inventory[$xml[0].Name] -ne $receipt.LicenseHash -or (Get-StoreHash $xml[0].FullName) -ne $receipt.LicenseHash) { throw 'Expected one matching offline license.' }
    [pscustomobject]@{ Packages=$plan; License=$xml[0]; Receipt=$receipt }
}
