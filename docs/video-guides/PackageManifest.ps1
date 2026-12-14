# For one flat app version directory. Create on the trusted staging computer.
# Keep a trusted copy of the manifest or authenticate it separately.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('Create','Verify')][string]$Mode,
    [Parameter(Mandatory)][string]$Directory
)
$ErrorActionPreference = 'Stop'
$folder = Get-Item -LiteralPath $Directory -Force
if (!$folder.PSIsContainer -or $folder.PSProvider.Name -ne 'FileSystem') { throw 'Expected a filesystem folder.' }
$csv = Join-Path $folder.FullName 'manifest-sha256.csv'
$files = @(Get-ChildItem -LiteralPath $folder.FullName -Force)
if ($files | Where-Object { $_.PSIsContainer -or ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) }) {
    throw 'Use a flat package directory without links or subdirectories.'
}
$actual = @(foreach ($file in $files) {
    if ($file.Name -ceq 'manifest-sha256.csv') { continue }
    $result = Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256
    if (!$result.Hash) { throw "Cannot hash $($file.Name)" }
    [pscustomobject]@{File=$file.Name; Hash=$result.Hash}
})
if (!$actual.Count) { throw 'No package files found.' }
if ($Mode -eq 'Create') {
    $actual | Sort-Object File | Export-Csv -LiteralPath $csv -Encoding UTF8 -NoTypeInformation
    "Recorded $($actual.Count) files in $csv"
    return
}
$expected = @(Import-Csv -LiteralPath $csv -Encoding UTF8)
if (!$expected.Count) { throw 'Empty manifest.' }
$seen = @{}
foreach ($row in $expected) {
    if (!$row.File -or $row.Hash -notmatch '^[A-Fa-f0-9]{64}$' -or $seen.ContainsKey($row.File)) {
        throw 'Invalid or duplicate manifest row.'
    }
    $seen[$row.File] = $true
    $row.Hash = $row.Hash.ToUpperInvariant()
}
$diff = @(Compare-Object -ReferenceObject $expected -DifferenceObject $actual -Property File,Hash -CaseSensitive)
if ($diff.Count) {
    foreach ($entry in $diff) {
        $side = if ($entry.SideIndicator -eq '<=') { 'Expected' } else { 'Found' }
        Write-Warning "$side $($entry.File)  $($entry.Hash)"
    }
    throw 'Package verification failed. Check missing, unexpected, renamed or changed files.'
}
"Verified all $($actual.Count) filenames and SHA-256 hashes."
