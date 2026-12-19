# No network, real WinGet, registry changes, or site connections.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. "$root/StorePackage.ps1"
$temp = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
$script:count = 0
function Assert-Check($ok,$message) {
    if (!$ok) { throw "Assertion failed - $message" }
    $script:count++
    Write-Host "PASS $message"
}
function Assert-Rejected([scriptblock]$Operation,$Pattern) {
    try { $null = & $Operation }
    catch {
        if ($_.Exception.Message -notmatch $Pattern) { throw }
        Assert-Check $true "Rejected $Pattern"
        return
    }
    throw "Expected rejection matching $Pattern"
}
function New-TestPackage($Path,$Name,$IsFramework,$Dependency) {
    $dir = Join-Path $temp ([guid]::NewGuid().ToString('N'))
    $null = [IO.Directory]::CreateDirectory($dir)
    $xml = '<Package><Identity Publisher="CN=Fixture" Name="'+$Name+'" Version="1.2.3.4" ProcessorArchitecture="x64"/><Properties><Framework>'+$IsFramework+'</Framework></Properties><Dependencies>'+$Dependency+'</Dependencies></Package>'
    [IO.File]::WriteAllText((Join-Path $dir 'AppxManifest.xml'),$xml)
    [IO.Compression.ZipFile]::CreateFromDirectory($dir,$Path)
}
function Get-AuthenticodeSignature {
    param($LiteralPath)
    [pscustomobject]@{Status=$(if ($mode -eq 'unsigned') {'UnknownError'} else {'Valid'}); SignerCertificate='fixture'}
}
function winget {
    $global:LASTEXITCODE = 0
    if ($args -contains '--accept-package-agreements' -or $args -notcontains 'msstore') { throw 'Unexpected WinGet arguments' }
    $dir = $args[[array]::IndexOf($args,'--download-directory')+1]
    $null = [IO.Directory]::CreateDirectory((Join-Path $dir 'Dependencies'))
    if ($mode -eq 'failed') { $global:LASTEXITCODE=1; return }
    if ($args -notcontains '--skip-license' -and $mode -ne 'missingLicense') {
        $xmlName = if ($mode -eq 'wrongLicense') { 'AAAAAAAAAAAA' } else { '9N318R854RHH' }
        [IO.File]::WriteAllText((Join-Path $dir "$($xmlName)_License.xml"),'<license/>')
    }
    if ($mode -ne 'missingDependency') {
        New-TestPackage "$dir/Dependencies/Library.appx" Example.Library true ''
    }
    if ($mode -ne 'missingApp') {
        New-TestPackage "$dir/Journal.msix" Example.App false '<PackageDependency Name="Example.Library" Publisher="CN=Fixture" MinVersion="1.0.0.0"/>'
    }
    if ($mode -eq 'mixed') { New-TestPackage "$dir/Another.msix" Second.App false '' }
    if ($mode -eq 'short') { [IO.File]::WriteAllText("$dir/Journal.msix",'abc') }
}
function Get-CMApplication { $mockApp }
function Get-CMDeploymentType { [pscustomobject]@{Technology='Windows8App'} }
try {
    $mode = 'ok'
    $id = '9N318R854RHH'
    $download = "$root/Download-StoreApp.ps1"
    $publish = "$root/Publish-MECMStoreApp.ps1"
    $r = & $download -Id $id -OutDir $temp
    $d = $r.Directory
    $release = Test-StoreRelease $d x64 $r.ManifestHash
    Assert-Check ($release.Packages.Count -eq 2 -and $release.Packages[0].Identity.PackageName -eq 'Example.Library') 'Dependency ordered before app'
    $preview = & $publish -PackagePath $d -ManifestHash $r.ManifestHash -WhatIf *>&1 | Out-String
    Assert-Check ($preview -match 'Preview only' -and $preview -match 'LicensePath' -and $preview -notmatch 'successfully') 'Licensed preview'
    Assert-Rejected { & $publish -PackagePath $d -ManifestHash ('0'*64) -WhatIf } 'Untrusted manifest'
    Assert-Rejected { & $publish -PackagePath $d } 'trusted -ManifestHash'
    Assert-Rejected { & $publish -PackagePath $temp -WhatIf } 'manifest-sha256.csv'
    Assert-Rejected { & "$root/Remove-MECMStoreApp.ps1" -All -RemoveStagedContent -WhatIf } 'Bulk staged cleanup'
    foreach ($case in @(
        @('failed','WinGet download failed'), @('missingLicense','Expected one .*License'),
        @('wrongLicense','Expected one .*License'), @('missingApp','Expected one main'),
        @('missingDependency','Missing or incompatible'), @('mixed','Expected one main'),
        @('short','OpenRead|archive|directory record'), @('unsigned','Unverified signature')
    )) {
        $mode=$case[0]
        Assert-Rejected { & $download -Id $id -Force -OutDir $temp } $case[1]
        $null = Test-StoreRelease $d x64 $r.ManifestHash
    }
    Assert-Check $true 'Last verified release survives failed refreshes'
    $mode='ok'
    $unlicensed = & $download -Id $id -OutDir "$temp/other" -SkipLicense
    $preview = & $publish -PackagePath $unlicensed.Directory -WhatIf *>&1 | Out-String
    Assert-Check ($preview -match 'No offline license requested' -and $preview -notmatch 'LicensePath') 'Explicit package-only mode'
    $ast = [Management.Automation.Language.Parser]::ParseFile($publish,[ref]$null,[ref]$null)
    foreach ($fn in $ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst]},$true)) {
        if ($fn.Name -in 'Get-ManagedObject','Assert-GroupOrder','Assert-AppChange','Copy-VerifiedContent') {
            . ([scriptblock]::Create($fn.Extent.Text))
        }
    }
    $pkg = $release.Packages[-1]
    Copy-VerifiedContent "$temp/stage" $pkg $null ''
    Copy-VerifiedContent "$temp/stage" $pkg $null ''
    [IO.File]::WriteAllBytes("$temp/stage/Journal.msix",[byte[]]::new($pkg.File.Length))
    Assert-Rejected { Copy-VerifiedContent "$temp/stage" $pkg $null '' } 'Staged SHA-256 mismatch'
    $mockApp = [pscustomobject]@{LocalizedDisplayName='Example.App';CI_ID=7;ModelName='Scope/Test';SoftwareVersion='2.0.0.0';LocalizedDescription='Other tool'}
    Assert-Rejected { Get-ManagedObject 'Example.App' } 'unmarked'
    $mockApp.LocalizedDescription='[WindowsStoreOfflineToolkit:v3] package'
    $UpdateExisting=$true
    Assert-Rejected { Assert-AppChange $mockApp $pkg 'Example.App' $true } 'downgrade'
    $mockApp.SoftwareVersion='1.2.3.4'
    Assert-Rejected { Assert-AppChange $mockApp $pkg 'Example.App' $true } 'ConvertDeploymentType'
    $group = [pscustomobject]@{SDMPackageXML='<GroupItems><GroupItem Order="1"><ObjectId AuthoringScopeId="Scope" LogicalName="Test"/></GroupItem></GroupItems>'}
    Assert-GroupOrder $group @('Scope/Test')
    Assert-Rejected { Assert-GroupOrder $group @('Scope/Other') } 'Unexpected application group member'
    Assert-Rejected { Assert-GroupOrder $group @('Scope/Test','Scope/Other') } 'member count'
    # Run the publisher against a filesystem fixture with only the site boundary replaced.
    # Restrict the simulation to a throwaway Linux host without a ConfigurationManager provider.
    if ($IsLinux) {
        $site = "$temp/site"
        $null = [IO.Directory]::CreateDirectory("$site/docs/video-guides")
        Copy-Item "$root/StorePackage.ps1" $site
        Copy-Item "$root/docs/video-guides/PackageManifest.ps1" "$site/docs/video-guides"
        $src = $ast.Extent.Text
        foreach ($fn in $ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst]},$true)) {
            if ($fn.Name -in 'Connect-MECM','Get-AppxPackageIcon','Set-MECMConsoleFolder') {
                $src=$src.Replace($fn.Extent.Text,('function '+$fn.Name+' {}'))
            }
        }
        $src=$src.Replace('$ContentShare -notmatch ''^\\',' $false -and $ContentShare -notmatch ''^\\')
        [IO.File]::WriteAllText("$site/Test.ps1",$src)
        $share = "$temp/share"
        $null = [IO.Directory]::CreateDirectory($share)
        function Get-CMApplication {
            param($Name)
            $lib = $Name -eq 'Example.Library (x64)'
            $loc = if ($lib) { "$share/_Frameworks/Example.Library/v.1.2.3.4.x64" } else { "$share/Example.App/v.1.2.3.4" }
            $key = if ($lib) { 'Library' } else { 'App' }
            [pscustomobject]@{LocalizedDisplayName=$Name;CI_ID=7;ModelName="Scope/$key";SoftwareVersion='1.2.3.4'
                LocalizedDescription='[WindowsStoreOfflineToolkit:v3] example'
                SDMPackageXML="<Content><Location>$loc</Location><Command>-LicensePath 9N318R854RHH_License.xml</Command></Content>"}
        }
        function Get-CMDeploymentType {
            param($ApplicationName)
            [pscustomobject]@{Technology='Script';LocalizedDisplayName="$ApplicationName - Script (version or newer)"}
        }
        function Get-CMApplicationGroup {
            param($Name)
            [pscustomobject]@{LocalizedDisplayName=$Name;CI_ID=9;ModelName='Scope/Group'
                LocalizedDescription='[WindowsStoreOfflineToolkit:v3] example'
                SDMPackageXML='<GroupItems><GroupItem Order="1"><ObjectId AuthoringScopeId="Scope" LogicalName="Library"/></GroupItem><GroupItem Order="2"><ObjectId AuthoringScopeId="Scope" LogicalName="App"/></GroupItem></GroupItems>'}
        }
        function Start-CMContentDistribution { throw 'mock distribution failure' }
        $params = @{PackagePath=$d;ManifestHash=$r.ManifestHash;ContentShare=$share}
        & "$site/Test.ps1" @params
        Assert-Check ([IO.File]::Exists("$share/Example.App/v.1.2.3.4/Journal.msix")) 'Verified simulated MECM publication and order'
        Assert-Rejected { & "$site/Test.ps1" @params -DistributeContent } 'mock distribution failure'
        # Exercise the exact file allowlist against the simulated publisher output.
        $remove = Get-Content "$root/Remove-MECMStoreApp.ps1" -Raw
        $remove = $remove.Replace('$connectedSite = Connect-MECM -SiteCode $SiteCode -SiteServer $SiteServer','$connectedSite = "TEST"')
        $remove = $remove.Replace('$ContentShare -notmatch ''^\\','$false -and $ContentShare -notmatch ''^\\')
        [IO.File]::WriteAllText("$site/Cleanup.ps1",$remove)
        $sourcePath = "$share/Example.App/v.1.2.3.4"
        $unrelated = "$share/IndependentProject"
        $null = [IO.Directory]::CreateDirectory($unrelated)
        $state = @{ Removed=$false; Fail=$true; Shared=$false }
        function Get-CMApplicationGroup {}
        function Get-CMApplicationDeployment {}
        function Get-CMApplication {
            if (!$state.Removed) {
                [pscustomobject]@{LocalizedDisplayName='Example.App';CI_ID=7;ModelName='Scope/App';SoftwareVersion='1.2.3.4'
                    LocalizedDescription='[WindowsStoreOfflineToolkit:v3] [Application]'
                    SDMPackageXML="<Content><Location>$sourcePath</Location></Content>"}
            }
            if ($state.Shared) {
                [pscustomobject]@{LocalizedDisplayName='Other';ModelName='Scope/Other'
                    SDMPackageXML="<Content><Location>$sourcePath</Location></Content>"}
            }
        }
        function Remove-CMApplication {
            if ($state.Fail) { throw 'mock removal failure' }
            $state.Removed=$true
        }
        $clean = @{AppName='Example.App';RemoveStagedContent=$true;Force=$true;KeepFolders=$true;Confirm=$false}
        Assert-Rejected { & "$site/Cleanup.ps1" @params @clean } 'mock removal failure'
        Assert-Check ([IO.File]::Exists("$sourcePath/Journal.msix")) 'Failed deletion retained content'
        $state.Fail=$false
        $state.Shared=$true
        Assert-Rejected { & "$site/Cleanup.ps1" @params @clean } 'content still referenced'
        $state.Removed=$false
        $state.Shared=$false
        & "$site/Cleanup.ps1" @params @clean
        Assert-Check (![IO.Directory]::Exists($sourcePath) -and [IO.Directory]::Exists($unrelated) -and
            [IO.Directory]::Exists("$share/_Frameworks")) 'Scoped cleanup preserves unrelated folders and frameworks'
    }
    [IO.File]::WriteAllText("$d/9N318R854RHH_License.xml",'<changed/>')
    Assert-Rejected { Test-StoreRelease $d x64 $r.ManifestHash } 'Package verification failed'
    Write-Host "$script:count offline checks passed."
} finally {
    if ([IO.Directory]::Exists($temp)) { [IO.Directory]::Delete($temp,$true) }
}
