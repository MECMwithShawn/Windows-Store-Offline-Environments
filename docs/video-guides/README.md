# MECM with Shawn video companions

Guides and helper files for the two-part YouTube series on deploying Microsoft Store apps to disconnected clients with MECM.

| Video | Guide | Commands |
|---|---|---|
| Part 1: New install (Microsoft Journal) | [Part-1-New-Install-Guide.md](Part-1-New-Install-Guide.md) | [Part-1-Commands.txt](Part-1-Commands.txt) |
| Part 2: Upgrade (Windows Terminal 1.24 → 1.25) and logs | [Part-2-Upgrade-Guide.md](Part-2-Upgrade-Guide.md) | [Part-2-Commands.txt](Part-2-Commands.txt) |

[PackageManifest.ps1](PackageManifest.ps1) is the SHA-256 hash helper used in both videos. Save it as `C:\StoreApps\PackageManifest.ps1`. It records every file name and hash in a package folder on the connected computer (`-Mode Create`) and checks them on the disconnected side (`-Mode Verify`).
