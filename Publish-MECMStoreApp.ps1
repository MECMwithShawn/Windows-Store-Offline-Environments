<#
.SYNOPSIS
    Automates the creation of MECM/SCCM Applications for Microsoft Store app
    packages and their dependencies, configures device-wide provisioning, and
    builds an ordered Application Group.

.DESCRIPTION
    This script inspects downloaded Store packages (.appx, .msix, .appxbundle,
    .msixbundle), organizes content into standard MECM UNC shares, creates native
    Windows app package applications with "Provision this application for all
    users on the device" enabled, and bundles them into an MECM Application Group
    sequenced in the correct install order (frameworks first, main apps last).
    Supports processing single or multiple downloaded applications in batch.


    Keep StorePackage.ps1 and docs/video-guides/PackageManifest.ps1 with this script.
    Use one verified release per folder. No shares or permissions are created.
.PARAMETER ManifestHash
    Trusted SHA-256 of manifest-sha256.csv from the connected PC. Required for
    publication. For -All supply an array of approved hashes.
.PARAMETER ConvertDeploymentType
    Explicitly convert a single toolkit-owned native type to script detection.
    This does not authorize a version change. Use -UpdateExisting for upgrades.
.EXAMPLE
    .\Publish-MECMStoreApp.ps1 -PackagePath $release -WhatIf
.EXAMPLE
    .\Publish-MECMStoreApp.ps1 -PackagePath $release -ContentShare $share -ManifestHash $trusted
#>
[CmdletBinding(SupportsShouldProcess=$true)]
param(
    [ValidatePattern('^[a-fA-F0-9]{64}$')][string[]]$ManifestHash,
    [switch]$ConvertDeploymentType,
    [Parameter(Position = 0)]
    [string]$PackagePath,

    [switch]$All,

    [Parameter(Position = 1)]
    [string]$ContentShare,

    [string]$SiteCode,

    [string]$SiteServer = 'localhost',

    [string]$AdminConsolePath,

    [string]$AppGroupName,

    [ValidateSet('x64', 'x86', 'arm64')]
    [string]$Arch = 'x64',

    [switch]$DistributeContent,
    [switch]$UpdateExisting,

    [string]$DPGroupName,

    [string]$ConsoleRootFolder = 'Windows Store Applications',

    # Framework applications (VCLibs, UI.Xaml, WindowsAppRuntime, .NET Native)
    # get ONE PowerShell deployment type whose detection accepts the staged
    # version OR NEWER, provisioned for all users, and no native AppX deployment
    # type (MECM treats an application as present when ANY deployment type
    # detects it, so a native one would override that detection). Use this switch
    # to create the native AppX deployment type instead (exact-version
    # detection), as in v2.1.
    [switch]$FrameworkExactVersionOnly
)

$ErrorActionPreference = 'Stop'

# A previous run leaves the session on the site drive (e.g. CHQ:\). From there, Test-Path and
# other file cmdlets resolve UNC and relative paths against the ConfigMgr provider: every share
# check returns False, so the content-share discovery below falls back to \\<server>\Software
# and the permission step creates that share. Start from the file system instead.
if ((Get-Location).Provider.Name -ne 'FileSystem') {
    $fsStart = if ($PSScriptRoot) { $PSScriptRoot } else { "$env:SystemDrive\" }
    Write-Host "Current location is '$((Get-Location).Path)' (not a file system drive); switching to '$fsStart'." -ForegroundColor Yellow
    Set-Location -LiteralPath $fsStart
}

. "$PSScriptRoot/StorePackage.ps1"
# ------------------------------------------------------------------------------
# 4. Helper: Ensure MECM Console Folder & Move Object (PowerShell + WMI MoveMembers)
# ------------------------------------------------------------------------------
function Set-MECMConsoleFolder {
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('Application', 'ApplicationGroup', 'Application Groups', 'Applications')]
        [string]$RootType,

        [Parameter(Mandatory = $true)]
        [string[]]$FolderHierarchy,

        [Parameter(Mandatory = $true)]
        $InputObject,

        [string]$SiteCode,

        [string]$SiteServer = 'localhost'
    )

    try {
        if ([string]::IsNullOrWhiteSpace($SiteCode)) {
            $cmDrives = Get-PSDrive -PSProvider CMSite -ErrorAction SilentlyContinue
            if ($cmDrives) { $SiteCode = $cmDrives[0].Name }
        }

        $isGroup = ($RootType -match 'Group')
        $targetObjectType = if ($isGroup) { [uint32]224 } else { [uint32]6000 }
        $actualHierarchy = [System.Collections.Generic.List[string]]::new($FolderHierarchy)

        # Discover or normalize top-level root folder name in MECM
        if ($SiteCode) {
            try {
                $ns = "root\sms\site_$SiteCode"
                if ($isGroup) {
                    # Search for any existing container node under Application Groups (ObjectType = 224)
                    $existingGroupNode = Get-CimInstance -Namespace $ns -ClassName SMS_ObjectContainerNode -Filter "ObjectType = 224 and ParentContainerNodeID = 0 and (Name = '$($FolderHierarchy[0])' or Name = 'Windows Store Apps' or Name = 'Windows Store Applications')" -ErrorAction SilentlyContinue | Select-Object -First 1
                    
                    if ($existingGroupNode) {
                        $actualHierarchy[0] = $existingGroupNode.Name
                    }
                }
            } catch { }
        }

        # Method A: Try native Move-CMObject first (for Applications)
        $moved = $false
        if (-not $isGroup) {
            $currentParent = 'Application'
            foreach ($seg in $actualHierarchy) {
                if ([string]::IsNullOrWhiteSpace($seg)) { continue }
                $targetPath = "$currentParent\$seg"
                $existing = Get-CMFolder -FolderPath $targetPath -ErrorAction SilentlyContinue
                if (-not $existing) {
                    try { $null = New-CMFolder -ParentFolderPath $currentParent -Name $seg -ErrorAction SilentlyContinue } catch { }
                }
                $currentParent = $targetPath
            }
            try {
                $null = Move-CMObject -FolderPath $currentParent -InputObject $InputObject -ErrorAction SilentlyContinue
                $moved = $true
            } catch { }
        }

        # Method B: WMI / CIM MoveMembers (for Application Groups and nested hierarchies)
        if ($SiteCode -and (-not $moved -or $isGroup)) {
            $ns = "root\sms\site_$SiteCode"
            $parentContainerID = [uint32]0
            foreach ($seg in $actualHierarchy) {
                if ([string]::IsNullOrWhiteSpace($seg)) { continue }
                $node = Get-CimInstance -Namespace $ns -ClassName SMS_ObjectContainerNode -Filter "ObjectType = $targetObjectType and ParentContainerNodeID = $parentContainerID and Name = '$seg'" -ErrorAction SilentlyContinue
                if (-not $node) {
                    $node = New-CimInstance -Namespace $ns -ClassName SMS_ObjectContainerNode -Property @{
                        Name                  = $seg
                        ObjectType            = [uint32]$targetObjectType
                        ParentContainerNodeID = [uint32]$parentContainerID
                    } -ErrorAction SilentlyContinue
                }
                if ($node) {
                    $parentContainerID = [uint32]$node.ContainerNodeID
                }
            }

            if ($parentContainerID -gt 0) {
                $candidateKeys = @($InputObject.ModelName, $InputObject.CI_ID, $InputObject.CI_UniqueID, $InputObject.AppGroupUniqueID) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }

                foreach ($key in $candidateKeys) {
                    try {
                        $moveParams = @{
                            ContainerNodeID       = [uint32]0
                            InstanceKeys          = [string[]]@([string]$key)
                            ObjectType            = [uint32]$targetObjectType
                            TargetContainerNodeID = [uint32]$parentContainerID
                        }
                        $null = Invoke-CimMethod -Namespace $ns -ClassName "SMS_ObjectContainerItem" -MethodName "MoveMembers" -Arguments $moveParams -ErrorAction Stop
                        $moved = $true
                        break
                    } catch {
                        try {
                            $server = if ($SiteServer -and $SiteServer -ne 'localhost') { $SiteServer } else { $env:COMPUTERNAME }
                            $wmiItemClass = [WMIClass]"\\$server\${ns}:SMS_ObjectContainerItem"
                            $inParams = $wmiItemClass.psbase.GetMethodParameters("MoveMembers")
                            $inParams.ContainerNodeID = [uint32]0
                            $inParams.InstanceKeys = [string[]]@([string]$key)
                            $inParams.ObjectType = [uint32]$targetObjectType
                            $inParams.TargetContainerNodeID = [uint32]$parentContainerID
                            $null = $wmiItemClass.psbase.InvokeMethod("MoveMembers", $inParams, $null)
                            $moved = $true
                            break
                        } catch { }
                    }
                }
            }
        }
    } catch { }
}

# ------------------------------------------------------------------------------
# 5. Helper: Locate the installed Admin Console SDK assemblies
# ------------------------------------------------------------------------------
function Resolve-ConfigMgrAdminConsoleBin {
    param(
        [string]$ExplicitPath,
        [ref]$CheckedLocations
    )

    $requiredAssemblies = @(
        'Microsoft.ConfigurationManagement.ApplicationManagement.dll',
        'Microsoft.ConfigurationManagement.ApplicationManagement.Win8Installer.dll'
    )
    $excludedPathPattern = '(?i)[\\/](CD\.Latest|CMUStaging|EasySetupPayload|backup(?:s)?|SMSSETUP)([\\/]|$)'
    $candidates = [System.Collections.Generic.List[string]]::new()

    function Add-AdminConsoleCandidate {
        param([string]$Path)

        if ([string]::IsNullOrWhiteSpace($Path)) { return }
        $candidate = [Environment]::ExpandEnvironmentVariables($Path.Trim().Trim('"'))
        if ([System.IO.Path]::HasExtension($candidate)) { $candidate = Split-Path $candidate -Parent }

        foreach ($possiblePath in @(
            $candidate,
            ([System.IO.Path]::Combine($candidate, 'bin')),
            ([System.IO.Path]::Combine($candidate, 'AdminConsole\bin'))
        )) {
            if (-not [string]::IsNullOrWhiteSpace($possiblePath) -and -not $candidates.Contains($possiblePath)) {
                $candidates.Add($possiblePath)
            }
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($ExplicitPath)) {
        Add-AdminConsoleCandidate -Path $ExplicitPath
    } else {
        Add-AdminConsoleCandidate -Path $env:SMS_ADMIN_UI_PATH

        $registryLocations = @(
            'HKLM:\SOFTWARE\Microsoft\ConfigMgr10\AdminUI',
            'HKLM:\SOFTWARE\WOW6432Node\Microsoft\ConfigMgr10\AdminUI',
            'HKLM:\SOFTWARE\Microsoft\SMS\Setup',
            'HKLM:\SOFTWARE\WOW6432Node\Microsoft\SMS\Setup'
        )
        $registryValueNames = @(
            'InstallationDirectory', 'InstallDir', 'AdminConsolePath',
            'AdminConsole', 'UI Installation Directory'
        )
        foreach ($registryLocation in $registryLocations) {
            $registryData = Get-ItemProperty -LiteralPath $registryLocation -ErrorAction SilentlyContinue
            if (-not $registryData) { continue }
            foreach ($valueName in $registryValueNames) {
                $property = $registryData.PSObject.Properties[$valueName]
                if ($property -and $property.Value -is [string]) {
                    Add-AdminConsoleCandidate -Path $property.Value
                }
            }
        }

        $fixedDriveRoots = @()
        try {
            $fixedDriveRoots = @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType = 3' -ErrorAction Stop |
                ForEach-Object { "$($_.DeviceID)\" })
        } catch {
            $fixedDriveRoots = @([System.IO.DriveInfo]::GetDrives() |
                Where-Object { $_.DriveType -eq [System.IO.DriveType]::Fixed } |
                ForEach-Object { $_.RootDirectory.FullName })
        }

        foreach ($driveRoot in $fixedDriveRoots) {
            Add-AdminConsoleCandidate -Path ([System.IO.Path]::Combine($driveRoot, 'Program Files\Microsoft Configuration Manager\AdminConsole\bin'))
            Add-AdminConsoleCandidate -Path ([System.IO.Path]::Combine($driveRoot, 'Program Files (x86)\Microsoft Configuration Manager\AdminConsole\bin'))
            Add-AdminConsoleCandidate -Path ([System.IO.Path]::Combine($driveRoot, 'Program Files (x86)\Microsoft Endpoint Manager\AdminConsole\bin'))
        }
    }

    $checked = [System.Collections.Generic.List[string]]::new()
    foreach ($candidate in $candidates) {
        if ($candidate -match $excludedPathPattern) { continue }
        if (-not $checked.Contains($candidate)) { $checked.Add($candidate) }
        if (-not (Test-Path -LiteralPath $candidate -PathType Container)) { continue }

        $hasAllAssemblies = $true
        foreach ($assembly in $requiredAssemblies) {
            if (-not (Test-Path -LiteralPath ([System.IO.Path]::Combine($candidate, $assembly)) -PathType Leaf)) {
                $hasAllAssemblies = $false
                break
            }
        }
        if ($hasAllAssemblies) {
            $CheckedLocations.Value = @($checked)
            return $candidate
        }
    }

    $CheckedLocations.Value = @($checked)
    return $null
}

# ------------------------------------------------------------------------------
# 6. Helper: Enable "Provision this application for all users on the device" (SDK)
# ------------------------------------------------------------------------------
function Set-CMAppxProvisionForAllUsers {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true, ValueFromPipeline = $true, ValueFromPipelineByPropertyName = $true)]
        [string]$ApplicationName
    )

    # 1. Locate and load required ConfigMgr Admin Console SDK assemblies
    $checkedSdkLocations = @()
    $binDir = Resolve-ConfigMgrAdminConsoleBin -ExplicitPath $AdminConsolePath -CheckedLocations ([ref]$checkedSdkLocations)

    if (-not $binDir) {
        $checkedText = if ($checkedSdkLocations.Count) { $checkedSdkLocations -join "`n  - " } else { '(none)' }
        Write-Warning @"
Could not locate the installed ConfigMgr Admin Console SDK assemblies.
Required assemblies:
  - Microsoft.ConfigurationManagement.ApplicationManagement.dll
  - Microsoft.ConfigurationManagement.ApplicationManagement.Win8Installer.dll
Locations checked:
  - $checkedText
Specify the installed Admin Console bin directory explicitly, for example:
  -AdminConsolePath "D:\Program Files\Microsoft Configuration Manager\AdminConsole\bin"
Setup, staging, payload, backup, CD.Latest, and SMSSETUP directories are intentionally not accepted.
"@
        return $false
    }

    try {
        [System.Reflection.Assembly]::LoadFrom((Join-Path $binDir 'Microsoft.ConfigurationManagement.ApplicationManagement.dll')) | Out-Null
        [System.Reflection.Assembly]::LoadFrom((Join-Path $binDir 'Microsoft.ConfigurationManagement.ApplicationManagement.Win8Installer.dll')) | Out-Null
    } catch {
        Write-Warning "Failed to load ConfigMgr SDK assemblies: $($_.Exception.Message)"
        return $false
    }

    # 2. Retrieve Application WMI / SDK ResultObject
    $fullApp = Get-CMApplication -Name $ApplicationName -ErrorAction SilentlyContinue
    if (-not $fullApp) { return $false }

    $xml = $fullApp.SDMPackageXML
    if ([string]::IsNullOrWhiteSpace($xml)) {
        Write-Warning "SDMPackageXML is empty on Application '$ApplicationName'."
        return $false
    }

    # 3. Deserialize via official SccmSerializer
    try {
        $appObj = [Microsoft.ConfigurationManagement.ApplicationManagement.Serialization.SccmSerializer]::DeserializeFromString($xml, $true)
    } catch {
        Write-Warning "SccmSerializer deserialization failed on '$ApplicationName': $($_.Exception.Message)"
        return $false
    }

    $modified = $false
    foreach ($dt in $appObj.DeploymentTypes) {
        if ($dt.Installer -is [Microsoft.ConfigurationManagement.ApplicationManagement.Windows8AppInstaller] -or
            $dt.Installer -is [Microsoft.ConfigurationManagement.ApplicationManagement.Installer]) {
            if ($dt.Installer.ExecutionContext -ne [Microsoft.ConfigurationManagement.ApplicationManagement.ExecutionContext]::System) {
                $dt.Installer.ExecutionContext = [Microsoft.ConfigurationManagement.ApplicationManagement.ExecutionContext]::System
                $modified = $true
            }
        }
    }

    # 4. Re-serialize and persist back via SMS Provider
    if ($modified) {
        if ($PSCmdlet.ShouldProcess($ApplicationName, "Enable device-wide provisioning (ExecutionContext = System)")) {
            $newXml = [Microsoft.ConfigurationManagement.ApplicationManagement.Serialization.SccmSerializer]::SerializeToString($appObj, $true)
            $fullApp.SDMPackageXML = $newXml
            $null = $fullApp.Put()
            Write-Host "  Provision for all users successfully ENABLED on '$ApplicationName' (ExecutionContext = System)." -ForegroundColor Green
        }
        return $true
    } else {
        Write-Host "  Provision for all users is already enabled on '$ApplicationName'." -ForegroundColor DarkGray
        return $true
    }
}

# ------------------------------------------------------------------------------
# 6b. Helper: framework "version or newer" deployment type
# ------------------------------------------------------------------------------
# The native AppX deployment type detects the EXACT package version. A device
# that already has a NEWER framework provisioned (for example from Windows
# Update or another app) is reported NotInstalled, MECM tries to provision the
# older package, Windows refuses with 0x800700B7, and the whole Application
# Group stops at that member. Frameworks are backward compatible, so for them
# "installed" must mean "this version or newer is provisioned for all users".
#
# Detection deliberately looks only at Get-AppxProvisionedPackage. A per-user
# registration or a SYSTEM-staged copy (Get-AppxPackage -AllUsers) is not what
# the install command produces and does not prove new profiles are covered.
#
# The framework application carries ONLY this deployment type. MECM treats an
# application as present when ANY of its deployment types detects it, and the
# native AppX type detects the exact version registered for any single user.
# Kept alongside, it reports the framework Installed (application NotUpdated,
# requirement CompliancePartial) on a device where nothing is provisioned, so
# the install below never runs; after -UpdateExisting it would also keep
# detecting the OLD version.
#
# v2.4: the same script deployment type is also used for a MAIN application
# when its folder holds an offline Store license (<ProductId>_License.xml, from
# 'winget download -s msstore' or Download-StoreApp.ps1 -WithLicense). The
# native AppX deployment type cannot supply a license, and apps that check for
# one install without it but fail to launch offline with 0x803FB017.
function Get-FrameworkMinVersionDeploymentTypeSpec {
    param(
        [Parameter(Mandatory = $true)][string]$AppName,
        [Parameter(Mandatory = $true)][string]$PackageName,
        [Parameter(Mandatory = $true)][string]$Version,
        [Parameter(Mandatory = $true)][string]$Architecture,
        [Parameter(Mandatory = $true)][string]$PackageFileName,
        [Parameter(Mandatory = $true)][string]$ContentFolder,
        # Offline Store license (<ProductId>_License.xml) staged next to the package.
        # When given, the install command uses -LicensePath instead of -SkipLicense.
        [string]$LicenseFileName
    )
    $null = [version]$Version   # throws on a non-numeric version: never emit a broken detection script
    foreach ($v in @($PackageName, $Architecture, $PackageFileName, $LicenseFileName) | Where-Object { $_ }) {
        if ($v -match "['`"]") { throw "Unsupported quote character in '$v'." }
    }

    $detection = @"
# Generated by Publish-MECMStoreApp.ps1. Compliant only when an $Architecture
# $PackageName at or above $Version is provisioned for all users (what the
# install command produces). Per-user or SYSTEM-staged copies do not count.
`$min = [version]'$Version'
`$hit = @(Get-AppxProvisionedPackage -Online -ErrorAction Stop | Where-Object { `$_.PackageName -like '$($PackageName)_*_$($Architecture)_*' -and [version]`$_.Version -ge `$min })
if (`$hit) { Write-Output 'Installed' }
"@

    [pscustomobject]@{
        DeploymentTypeName = "$AppName - Script (version or newer)"
        ContentLocation    = $ContentFolder
        InstallCommand     = if ($LicenseFileName) {
            "powershell.exe -NoProfile -ExecutionPolicy Bypass -Command `"Add-AppxProvisionedPackage -Online -ErrorAction Stop -PackagePath '.\$PackageFileName' -LicensePath '.\$LicenseFileName' | Out-Null`""
        } else {
            "powershell.exe -NoProfile -ExecutionPolicy Bypass -Command `"Add-AppxProvisionedPackage -Online -ErrorAction Stop -PackagePath '.\$PackageFileName' -SkipLicense | Out-Null`""
        }
        DetectionScript    = $detection
    }
}

function Set-FrameworkMinVersionDeploymentType {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$ApplicationName,
        [Parameter(Mandatory = $true)]$Spec
    )

    $existing = Get-CMDeploymentType -ApplicationName $ApplicationName -DeploymentTypeName $Spec.DeploymentTypeName -ErrorAction Stop
    if ($existing) {
        if ($PSCmdlet.ShouldProcess($ApplicationName, "Update '$($Spec.DeploymentTypeName)' (content, install command, minimum-version detection)")) {
            Set-CMScriptDeploymentType -ApplicationName $ApplicationName -DeploymentTypeName $Spec.DeploymentTypeName `
                -ContentLocation $Spec.ContentLocation -InstallCommand $Spec.InstallCommand `
                -ScriptLanguage PowerShell -ScriptText $Spec.DetectionScript -ErrorAction Stop
            Write-Host "  [UPDATED] '$($Spec.DeploymentTypeName)'" -ForegroundColor Green
        }
    } else {
        if ($PSCmdlet.ShouldProcess($ApplicationName, "Add '$($Spec.DeploymentTypeName)'")) {
            $null = Add-CMScriptDeploymentType -ApplicationName $ApplicationName -DeploymentTypeName $Spec.DeploymentTypeName `
                -ContentLocation $Spec.ContentLocation -InstallCommand $Spec.InstallCommand `
                -ScriptLanguage PowerShell -ScriptText $Spec.DetectionScript `
                -InstallationBehaviorType InstallForSystem -LogonRequirementType WhetherOrNotUserLoggedOn `
                -UserInteractionMode Hidden -MaximumRuntimeMins 15 -EstimatedRuntimeMins 2 -ErrorAction Stop
            Write-Host "  Added '$($Spec.DeploymentTypeName)' (detects this version or newer)." -ForegroundColor Green
        }
    }

    # Script-only: remove any native AppX deployment type (see the note above).
    # Done after the script deployment type exists, so the application is never
    # left without one.
    $nativeDTs = @(Get-CMDeploymentType -ApplicationName $ApplicationName -ErrorAction Stop |
                   Where-Object { $_.Technology -eq 'Windows8App' })
    if ($nativeDTs.Count -and (!$ConvertDeploymentType -or $nativeDTs.Count -ne 1)) {
        throw "Unexpected native deployment type on $ApplicationName"
    }
    foreach ($dt in $nativeDTs) {
        $nativeName = [string]$dt.LocalizedDisplayName
        if ($PSCmdlet.ShouldProcess($ApplicationName, "Remove native AppX deployment type '$nativeName' (its exact-version detection would override the minimum-version detection)")) {
            Remove-CMDeploymentType -ApplicationName $ApplicationName -DeploymentTypeName $nativeName -Force -ErrorAction Stop
            Write-Host "  Removed '$nativeName' (this application is script-only)." -ForegroundColor Yellow
        }
    }
}

# ------------------------------------------------------------------------------
# 7. Helper: Extract icon PNG from an MSIX/AppX package
# ------------------------------------------------------------------------------
function Get-AppxPackageIcon {
    <#
    .SYNOPSIS
        Extracts the highest-resolution logo image from an MSIX/AppX package.
    .OUTPUTS
        Absolute path to a temporary PNG file, or $null on failure.
    #>
    param([Parameter(Mandatory)][string]$PackagePath)

    # --- Bundle Support ---
    if ($PackagePath -match '\.(msixbundle|appxbundle)$') {
        try {
            Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
            $zip = [System.IO.Compression.ZipFile]::OpenRead($PackagePath)
            $innerEntry = $zip.Entries | Where-Object { $_.FullName -like "*x64.msix" -or $_.FullName -like "*x64.appx" } | Select-Object -First 1
            if (-not $innerEntry) {
                $innerEntry = $zip.Entries | Where-Object { $_.FullName -like "*neutral.msix" -or $_.FullName -like "*neutral.appx" } | Select-Object -First 1
            }
            if (-not $innerEntry) {
                $innerEntry = $zip.Entries | Where-Object { $_.FullName -like "*.msix" -or $_.FullName -like "*.appx" } | Select-Object -First 1
            }

            if ($innerEntry) {
                $tempInner = Join-Path $env:TEMP $innerEntry.FullName
                $null = [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($tempInner))
                [System.IO.Compression.ZipFileExtensions]::ExtractToFile($innerEntry, $tempInner, $true)
                $zip.Dispose()

                $iconPath = Get-AppxPackageIcon -PackagePath $tempInner
                try { Remove-Item -LiteralPath $tempInner -Force -ErrorAction SilentlyContinue } catch {}
                return $iconPath
            }
            $zip.Dispose()
            return $null
        } catch {
            Write-Verbose "Bundle extraction failed for '$PackagePath': $($_.Exception.Message)"
            if ($zip) { try { $zip.Dispose() } catch {} }
            return $null
        }
    }

    # --- Standard AppX / MSIX Support ---
    try {
        Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
        $zip = [System.IO.Compression.ZipFile]::OpenRead($PackagePath)

        $manifestEntry = $zip.Entries | Where-Object { $_.FullName -match 'AppxManifest\.xml$' } | Select-Object -First 1
        if (-not $manifestEntry) { $zip.Dispose(); return $null }

        $reader = New-Object System.IO.StreamReader($manifestEntry.Open())
        [xml]$manifest = $reader.ReadToEnd()
        $reader.Dispose()

        # --- PREFERRED: Extract EXE Icon for premium 3D look ---
        # Traditional EXEs usually contain beautiful 3D icons, whereas UWP PNGs are often flat.
        $exeName = $manifest.Package.Applications.Application.Executable | Select-Object -First 1
        if (-not [string]::IsNullOrWhiteSpace($exeName)) {
            $exeBase = [System.IO.Path]::GetFileName($exeName)
            $targetExe = $null
            $tempExe = $null

            # 1. Prefer System32 if the EXE exists there (e.g., Windows 11 Notepad 3D execution alias)
            $sys32Path = Join-Path $env:windir "System32\$exeBase"
            if (Test-Path -LiteralPath $sys32Path -ErrorAction SilentlyContinue) {
                $targetExe = $sys32Path
            } else {
                # 2. Fall back to extracting the EXE directly from the MSIX package (e.g., Windows Terminal)
                $exeEntry = $zip.Entries | Where-Object { ($_.FullName -replace '\\','/') -like "*$exeBase" } | Select-Object -First 1
                if ($exeEntry) {
                    $tempExe = Join-Path $env:TEMP "MECM_$exeBase"
                    [System.IO.Compression.ZipFileExtensions]::ExtractToFile($exeEntry, $tempExe, $true)
                    $targetExe = $tempExe
                }
            }

            if ($targetExe) {
                try {
                    Add-Type -AssemblyName System.Drawing -ErrorAction SilentlyContinue
                    $icon = [System.Drawing.Icon]::ExtractAssociatedIcon($targetExe)
                    
                    $iconDir  = Join-Path $env:TEMP 'MECMIcons'
                    $null     = [System.IO.Directory]::CreateDirectory($iconDir)
                    $safeBase = [System.IO.Path]::GetFileNameWithoutExtension($PackagePath) -replace '[^A-Za-z0-9_\-]', '_'
                    $iconPath = Join-Path $iconDir "${safeBase}_exe.png"
                    
                    $icon.ToBitmap().Save($iconPath, [System.Drawing.Imaging.ImageFormat]::Png)
                    $icon.Dispose()
                    if ($tempExe) { Remove-Item -LiteralPath $tempExe -Force -ErrorAction SilentlyContinue }
                    
                    $zip.Dispose()
                    return $iconPath
                } catch {
                    # Silent fallback to flat PNGs if EXE extraction fails
                    if ($tempExe) { try { Remove-Item -LiteralPath $tempExe -Force -ErrorAction SilentlyContinue } catch {} }
                }
            }
        }

        # --- FALLBACK: Extract flat UWP PNG from MSIX ---
        try { $candidateLogoPaths += (Select-Xml -Xml $manifest -XPath '//@Square150x150Logo').Node.Value | Select-Object -First 1 } catch {}
        try { $candidateLogoPaths += (Select-Xml -Xml $manifest -XPath '//*[local-name()="Properties"]/*[local-name()="Logo"]').Node.InnerText.Trim() | Select-Object -First 1 } catch {}
        try { $candidateLogoPaths += (Select-Xml -Xml $manifest -XPath '//@Square44x44Logo').Node.Value | Select-Object -First 1 } catch {}

        $candidateLogoPaths = @($candidateLogoPaths | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })

        $iconPath = $null

        $allMatches = @()
        foreach ($rawLogoPath in $candidateLogoPaths) {
            $rawLogoPath = $rawLogoPath -replace '\\', '/'
            $logoDir  = ([System.IO.Path]::GetDirectoryName($rawLogoPath) -replace '\\', '/')
            $logoBase = [System.IO.Path]::GetFileNameWithoutExtension($rawLogoPath)
            $logoExt  = [System.IO.Path]::GetExtension($rawLogoPath)

            $pattern = if ([string]::IsNullOrEmpty($logoDir)) { "$logoBase*$logoExt" } else { "$logoDir/$logoBase*$logoExt" }
            $allMatches += @($zip.Entries | Where-Object { ($_.FullName -replace '\\','/') -like $pattern })
        }

        $bestEntry = $allMatches | Sort-Object {
            $score = 0
            if ($_.Name -match 'targetsize-(\d+)') {
                $score = [int]$Matches[1] + 1000
                if ($_.Name -match 'unplated') { $score += 500 }
            }
            elseif ($_.Name -match '\.scale-?(\d+)\.') { $score = [int]$Matches[1] }
            elseif ($_.Name -match '_scale(\d+)')  { $score = [int]$Matches[1] }
            else { $score = 100 }
            $score
        } -Descending | Where-Object {
            # Prevent exceeding MECM's 512x512 limit
            if ($_.Name -match '150x150' -and $_.Name -match 'scale-?(\d+)') {
                [int]$Matches[1] -le 200
            } elseif ($_.Name -match 'targetsize-(\d+)') {
                [int]$Matches[1] -le 512
            } else { $true }
        } | Select-Object -First 1

        if ($bestEntry) {
            $iconDir  = Join-Path $env:TEMP 'MECMIcons'
            $null     = [System.IO.Directory]::CreateDirectory($iconDir)
            $safeBase = [System.IO.Path]::GetFileNameWithoutExtension($PackagePath) -replace '[^A-Za-z0-9_\-]', '_'
            $logoExt  = [System.IO.Path]::GetExtension($bestEntry.Name)
            $iconPath = Join-Path $iconDir "$safeBase$logoExt"

            $es = $bestEntry.Open()
            $fs = [System.IO.File]::Create($iconPath)
            $es.CopyTo($fs)
            $fs.Dispose(); $es.Dispose()
        }

        $zip.Dispose()
        return $iconPath
    } catch {
        Write-Verbose "Get-AppxPackageIcon failed for '$PackagePath': $($_.Exception.Message)"
        if ($zip) { try { $zip.Dispose() } catch {} }
        return $null
    }
}
# 8. Connect to MECM / Configuration Manager
# ------------------------------------------------------------------------------
$mecmConnected = $false

function Connect-MECM {
    param([string]$SiteCode, [string]$SiteServer)

    if (-not (Get-Module -Name ConfigurationManager)) {
        $modulePath = $null
        if ($env:SMS_ADMIN_UI_PATH) {
            $modulePath = Join-Path (Split-Path $env:SMS_ADMIN_UI_PATH -Parent) 'ConfigurationManager.psd1'
        }
        if (-not $modulePath -or -not (Test-Path $modulePath)) {
            $candidates = @(
                "C:\Program Files (x86)\Microsoft Endpoint Manager\AdminConsole\bin\ConfigurationManager.psd1",
                "C:\Program Files (x86)\Microsoft Configuration Manager\AdminConsole\bin\ConfigurationManager.psd1"
            )
            foreach ($c in $candidates) {
                if (Test-Path $c) { $modulePath = $c; break }
            }
        }

        if ($modulePath -and (Test-Path $modulePath)) {
            Write-Host "Importing ConfigurationManager module from: $modulePath" -ForegroundColor Cyan
            Import-Module $modulePath -Force
        } else {
            throw "ConfigurationManager PowerShell module not found. Run on a machine with MECM Admin Console installed, or specify -WhatIf to preview."
        }
    }

    if ([string]::IsNullOrWhiteSpace($SiteCode)) {
        $cmDrives = Get-PSDrive -PSProvider CMSite -ErrorAction SilentlyContinue
        if ($cmDrives) {
            $SiteCode = $cmDrives[0].Name
        } else {
            $regSite = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\SMS\Identification' -Name 'Site Code' -ErrorAction SilentlyContinue).'Site Code'
            if ($regSite) { $SiteCode = $regSite }
        }
    }

    if ([string]::IsNullOrWhiteSpace($SiteCode)) {
        if (-not [Console]::IsInputRedirected) {
            $enteredSite = Read-Host "Enter MECM Site Code (e.g. PS1)"
            if (-not [string]::IsNullOrWhiteSpace($enteredSite)) {
                $SiteCode = $enteredSite.Trim()
            }
        }
    }

    if ([string]::IsNullOrWhiteSpace($SiteCode)) {
        throw "Could not determine MECM Site Code. Specify -SiteCode (e.g. -SiteCode 'PS1')."
    }

    if (-not (Get-PSDrive -Name $SiteCode -PSProvider CMSite -ErrorAction SilentlyContinue)) {
        $server = if ($SiteServer) { $SiteServer } else { 'localhost' }
        New-PSDrive -Name $SiteCode -PSProvider CMSite -Root $server -Description "MECM Site Drive" -Scope Global -ErrorAction Stop | Out-Null
    }

    Set-Location "$($SiteCode):" -ErrorAction Stop
    Write-Host "Connected to MECM Site: $SiteCode" -ForegroundColor Green
    return $true
}


function Get-ManagedObject {
    param([string]$Name,[switch]$Group)
    if ($Name -match '[*?\[\]]') { throw "Wildcards are not allowed in $Name" }
    if ($Group) { $found = @(Get-CMApplicationGroup -Name $Name -ErrorAction Stop) }
    else { $found = @(Get-CMApplication -Name $Name -ErrorAction Stop) }
    if (!$found.Count) { return }
    $item = $found[0]
    if ($found.Count -ne 1 -or $item.LocalizedDisplayName -ne $Name -or !$item.ModelName -or !$item.CI_ID) {
        throw "Ambiguous or incomplete MECM identity for $Name"
    }
    $description = [string]$item.LocalizedDescription
    if (!$description) { $description = [string]$item.Description }
    if ($description -notmatch '^\[WindowsStoreOfflineToolkit:v[\d.]+\]\s+') {
        throw "Refusing to change unmarked MECM object $Name"
    }
    return $item
}

function Assert-GroupOrder {
    param($Group,[string[]]$Models)
    $xml = [xml]$Group.SDMPackageXML
    $members = @($xml.SelectNodes("//*[local-name()='GroupItems']/*[local-name()='GroupItem']") |
        Sort-Object { [int]$_.Order })
    if ($members.Count -ne $Models.Count) { throw 'Group member count differs from the plan.' }
    for ($i=0; $i -lt $Models.Count; $i++) {
        $ref = $members[$i].ObjectId
        if ([int]$members[$i].Order -ne ($i+1) -or "$($ref.AuthoringScopeId)/$($ref.LogicalName)" -ne $Models[$i]) {
            throw "Unexpected application group member at position $($i+1). Review group membership in MECM."
        }
    }
}

function Copy-VerifiedContent {
    param([string]$Folder,$Package,$License,[string]$LicenseHash)
    # Version folders are immutable. Never merge with a previous partial copy.
    $expected = @{$Package.Name = $Package.Hash}
    if ($License) { $expected[$License.Name] = $LicenseHash }
    $newFolder = ![IO.Directory]::Exists($Folder)
    $path = $Folder
    if ($newFolder) {
        $path = "$Folder.pending-$([guid]::NewGuid().ToString('N'))"
        $null = [IO.Directory]::CreateDirectory($path)
    }
    try {
        if ($newFolder) {
            [IO.File]::Copy($Package.File.FullName,[IO.Path]::Combine($path,$Package.Name))
            if ($License) { [IO.File]::Copy($License.FullName,[IO.Path]::Combine($path,$License.Name)) }
        }
        if ([IO.Directory]::GetFileSystemEntries($path).Count -ne $expected.Count) {
            throw "Unexpected staged content in $path. Review the existing release."
        }
        foreach ($name in $expected.Keys) {
            $file = [IO.Path]::Combine($path,$name)
            if ((Get-StoreHash $file) -ne $expected[$name]) { throw "Staged SHA-256 mismatch for $name" }
        }
        if ($newFolder) { [IO.Directory]::Move($path,$Folder) }
    } finally {
        if ($newFolder -and [IO.Directory]::Exists($path)) { [IO.Directory]::Delete($path,$true) }
    }
}

function Assert-AppChange {
    param($Application,$Package,[string]$Name,[bool]$ScriptType)
    if (!$Application) { return }
    if (!$Application.SoftwareVersion) { throw "Missing MECM version for $Name" }
    $published = [version]$Application.SoftwareVersion
    $requested = [version]$Package.Identity.Version
    if (!$published -or $published -gt $requested) { throw "Refusing downgrade or unknown version for $Name" }
    if ($published -lt $requested -and !$UpdateExisting) { throw "Upgrade of $Name requires -UpdateExisting." }
    $types = @(Get-CMDeploymentType -ApplicationName $Name -ErrorAction Stop)
    if ($types.Count -ne 1) { throw "Review the deployment types for $Name manually." }
    $native = $types[0].Technology -eq 'Windows8App'
    if (!$native -and $types[0].LocalizedDisplayName -ne "$Name - Script (version or newer)") {
        throw "Unexpected deployment type for $Name"
    }
    if ($native -and $ScriptType -and !$ConvertDeploymentType) {
        throw "Changing $Name from native to script requires -ConvertDeploymentType."
    }
    if (!$native -and !$ScriptType) { throw "Refusing to replace the existing script deployment type for $Name." }
    if (!$native -and !$Package.IsFramework -and ([string]$Application.SDMPackageXML -notlike "*$($licenseFile.Name)*")) {
        throw "Existing license for $Name does not match the incoming product. Review manually."
    }
}

# Validate the complete input while still on the filesystem drive.
if ($PackagePath) {
    $selected = @((Get-Item -LiteralPath $PackagePath -ErrorAction Stop))
} else {
    $root = Join-Path $PWD 'StoreDownloads'
    $selected = @(Get-ChildItem -LiteralPath $root -Directory | Where-Object Name -match '^[a-z0-9]{12,14}-(x64|x86|arm64)$' |
        ForEach-Object { Get-ChildItem -LiteralPath $_.FullName -Directory | Where-Object Name -match '^\d+\.\d+\.\d+\.\d+$' })
    if (!$All -and $selected.Count -gt 1) {
        if ([Console]::IsInputRedirected) { throw 'Specify one -PackagePath or use -All.' }
        for ($i=0; $i -lt $selected.Count; $i++) { Write-Host "[$($i+1)] $($selected[$i].FullName)" }
        $pick = [int](Read-Host 'Select one release')
        if ($pick -lt 1 -or $pick -gt $selected.Count) { throw 'Invalid release number.' }
        $selected = @($selected[$pick-1])
    }
}
if (!$selected.Count) { throw 'No release selected. Supply a nonempty version folder.' }
if (!$WhatIfPreference -and !$ManifestHash) { throw 'Supply the trusted -ManifestHash recorded on the connected PC.' }
if (!$WhatIfPreference -and (!$ContentShare -or $ContentShare -notmatch '^\\\\[^\\]+\\[^\\]+\\[^\\]+')) {
    throw 'Supply an existing dedicated UNC subfolder using -ContentShare.'
}
if ($ContentShare -and !$WhatIfPreference -and ![IO.Directory]::Exists($ContentShare)) {
    throw 'Content share unavailable. Have the administrator provision and authorize the folder first.'
}
$releases = foreach ($folder in $selected) {
    $hash = Get-StoreHash (Join-Path $folder.FullName 'manifest-sha256.csv')
    if ($ManifestHash -and $ManifestHash -notcontains $hash) { throw "Untrusted manifest in $($folder.FullName)" }
    Test-StoreRelease $folder.FullName $Arch $hash
}
if (!$WhatIfPreference -and !$PSCmdlet.ShouldProcess($ContentShare,'Stage verified packages and publish to MECM')) { return }
Push-Location
try {
    if (!$WhatIfPreference) {
        $null = Connect-MECM -SiteCode $SiteCode -SiteServer $SiteServer
        $SiteCode = (Get-Location).Drive.Name
    }
    foreach ($release in $releases) {
        $main = $release.Packages[-1].Identity
        $licenseFile = $release.License
        $groupName = "$($main.PackageName) $($main.Version) - Application Group"
        if ($AppGroupName -and $selected.Count -eq 1) { $groupName=$AppGroupName }
        Write-Host "Target Application Group: $groupName"
        if ($licenseFile) { Write-Host "Store license: $($licenseFile.Name)" }
        else { Write-Warning 'No offline license requested. Confirm deployment rights before proceeding.' }
        $plans = foreach ($pkg in $release.Packages) {
            $id = $pkg.Identity
            $name = $id.PackageName
            $folders = @($name,"v.$($id.Version)")
            if ($pkg.IsFramework) {
                $name = "$name ($($id.Architecture))"
                $folders = @('_Frameworks',$id.PackageName,"v.$($id.Version).$($id.Architecture)")
            }
            $license = if (!$pkg.IsFramework) { $licenseFile }
            $useScript = [bool]($license -or ($pkg.IsFramework -and !$FrameworkExactVersionOnly))
            $location = [IO.Path]::Combine([string]$ContentShare,($folders -join [IO.Path]::DirectorySeparatorChar))
            if ($license -and [IO.Directory]::Exists("$location.licensed")) { $location += '.licensed' }
            $spec = if ($useScript) {
                Get-FrameworkMinVersionDeploymentTypeSpec -AppName $name -PackageName $id.PackageName -Version $id.Version -Architecture $id.Architecture -PackageFileName $pkg.Name -ContentFolder $location -LicenseFileName $license.Name
            }
            Write-Host "  $name $($id.Version) -> $location"
            $existing = $null
            if (!$WhatIfPreference) {
                $existing = Get-ManagedObject $name
                Assert-AppChange $existing $pkg $name $useScript
                if ($existing -and $license -and $ConvertDeploymentType -and
                    (Get-CMDeploymentType -ApplicationName $name -ErrorAction Stop).Technology -eq 'Windows8App' -and
                    [IO.Directory]::Exists($location) -and $location -notlike '*.licensed') {
                    $location += '.licensed'
                    $spec.ContentLocation = $location
                }
            } elseif ($spec) {
                Write-Host $spec.InstallCommand
                Write-Host $spec.DetectionScript
            }
            [pscustomobject]@{Name=$name; Package=$pkg; App=$existing; Spec=$spec; Location=$location
                Folders=$folders; License=$license; Path=[IO.Path]::Combine($location,$pkg.Name)}
        }
        if ($WhatIfPreference) { Write-Host 'Preview only. No MECM, content or permission changes.'; continue }
        $group = Get-ManagedObject $groupName -Group
        if ($group) {
            if (@($plans | Where-Object { !$_.App }).Count) { throw 'Existing group has missing applications.' }
            Assert-GroupOrder $group @($plans | ForEach-Object { $_.App.ModelName })
        }
        foreach ($p in $plans) {
            Copy-VerifiedContent $p.Location $p.Package $p.License $release.Receipt.LicenseHash
        }
        $models = @()
        $changed = @()
        $groupIcon = $null
        foreach ($p in $plans) {
            $name = $p.Name
            $id = $p.Package.Identity
            $old = Get-ManagedObject $name
            if ($old.ModelName -ne $p.App.ModelName -or $old.CI_ID -ne $p.App.CI_ID) { throw "MECM identity changed for $name" }
            $new = !$old
            if ($new) {
                $kind = if ($p.Package.IsFramework) { '[Framework]' } else { '[Application]' }
                $null = New-CMApplication -Name $name -Publisher $id.Publisher -SoftwareVersion $id.Version -Description "[WindowsStoreOfflineToolkit:v3] $kind Offline Windows Store Package ($($id.Architecture))" -ErrorAction Stop
                $old = Get-ManagedObject $name
                if (!$old) { throw "Could not verify creation of $name." }
            } else {
                Assert-AppChange $old $p.Package $name ([bool]$p.Spec)
            }
            $upgrade = [version]$old.SoftwareVersion -lt [version]$id.Version
            $nativeName = "$name - Native AppX"
            if ($p.Spec) {
                $hasNative = !$new -and (Get-CMDeploymentType -ApplicationName $name -ErrorAction Stop).Technology -eq 'Windows8App'
                if ($new -or $upgrade -or $hasNative) {
                    Set-FrameworkMinVersionDeploymentType -ApplicationName $name -Spec $p.Spec
                    $changed += $name
                }
            } else {
                if ($new) {
                    $null = Add-CMAppxDeploymentType -ApplicationName $name -ContentLocation $p.Path -DeploymentTypeName $nativeName -ErrorAction Stop
                } elseif ($upgrade) {
                    $dt = Get-CMDeploymentType -ApplicationName $name -ErrorAction Stop
                    $null = Set-CMWindowsAppxDeploymentType -ApplicationName $name -DeploymentTypeName $dt.LocalizedDisplayName -ContentLocation $p.Path -Force -ErrorAction Stop
                    $after = Get-CMDeploymentType -ApplicationName $name -ErrorAction Stop
                    if ($after.LocalizedDisplayName -ne $nativeName) {
                        $null = Set-CMWindowsAppxDeploymentType -ApplicationName $name -DeploymentTypeName $after.LocalizedDisplayName -NewDeploymentTypeName $nativeName -ErrorAction Stop
                    }
                    $changed += $name
                }
                if (!(Set-CMAppxProvisionForAllUsers -ApplicationName $name)) { throw "Could not establish device provisioning for $name." }
            }
            if ($upgrade) { Set-CMApplication -Name $name -SoftwareVersion $id.Version -ErrorAction Stop }
            $current = Get-ManagedObject $name
            if (!$current -or $current.ModelName -ne $old.ModelName -or [version]$current.SoftwareVersion -ne [version]$id.Version) {
                throw "Could not verify version or identity for $name"
            }
            $types = @(Get-CMDeploymentType -ApplicationName $name -ErrorAction Stop)
            if ($types.Count -ne 1 -or ($p.Spec -and $types[0].LocalizedDisplayName -ne $p.Spec.DeploymentTypeName) -or
                (!$p.Spec -and $types[0].Technology -ne 'Windows8App')) { throw "Unexpected deployment type for $name." }
            $sources = @(([xml]$current.SDMPackageXML).SelectNodes("//*[local-name()='Location']") |
                ForEach-Object { $_.InnerText.TrimEnd('\') })
            if ($sources -notcontains $p.Location) { throw "MECM source location does not match the verified folder for $name." }
            if ($p.License -and $current.SDMPackageXML -notlike "*-LicensePath*$($p.License.Name)*") {
                throw "License command missing for $name."
            }
            $models += $current.ModelName
            $icon = Get-AppxPackageIcon -PackagePath $p.Package.File.FullName
            if ($icon) {
                Set-CMApplication -Name $name -IconLocationFile $icon -ErrorAction Stop
                if (!$p.Package.IsFramework) { $groupIcon = $icon }
            }
            Set-MECMConsoleFolder -RootType Application -FolderHierarchy (@($ConsoleRootFolder)+$p.Folders) -InputObject $current -SiteCode $SiteCode -SiteServer $SiteServer
        }
        $names = @($plans | ForEach-Object Name)
        if (!$group) {
            $null = New-CMApplicationGroup -Name $groupName -AddApplication $names -SoftwareVersion $main.Version -Description "[WindowsStoreOfflineToolkit:v3] Offline deployment group for $($main.PackageName) and required dependencies" -ErrorAction Stop
        }
        $saved = Get-ManagedObject $groupName -Group
        if (!$saved -or ($group -and $group.ModelName -ne $saved.ModelName)) { throw 'Could not verify application group identity.' }
        Assert-GroupOrder $saved $models
        if ($groupIcon) { Set-CMApplicationGroup -Name $groupName -IconLocationFile $groupIcon -ErrorAction Stop }
        Set-MECMConsoleFolder -RootType ApplicationGroup -FolderHierarchy @($ConsoleRootFolder,$main.PackageName,"v.$($main.Version)") -InputObject $saved -SiteCode $SiteCode -SiteServer $SiteServer
        Write-Host "Verified application group membership and order for $groupName"
        if ($DistributeContent) {
            $target = if ($DPGroupName) { @{DistributionPointGroupName=$DPGroupName} } else { @{DistributionPointName=$SiteServer} }
            foreach ($name in $names) {
                try { Start-CMContentDistribution -ApplicationName $name @target -ErrorAction Stop }
                catch {
                    if ($_.Exception.Message -notmatch 'already been distributed') { throw }
                    if ($changed -contains $name) {
                        $dt = Get-CMDeploymentType -ApplicationName $name -ErrorAction Stop
                        Update-CMDistributionPoint -ApplicationName $name -DeploymentTypeName $dt.LocalizedDisplayName -ErrorAction Stop
                    }
                }
            }
            try { Start-CMContentDistribution -ApplicationGroupName $groupName @target -ErrorAction Stop }
            catch { if ($_.Exception.Message -notmatch 'already been distributed') { throw } }
            Write-Host 'Distribution requested or already configured. Verify Content Status before deployment.'
        } elseif ($changed.Count) { Write-Warning 'Content changed. Update distribution points before deployment.' }
    }
} finally { Pop-Location }
