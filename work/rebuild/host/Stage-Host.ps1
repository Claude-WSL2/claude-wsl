#requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Destination,
    [switch]$VerifyOnly
)
$ErrorActionPreference = 'Stop'
$workspace = (Get-Item -LiteralPath (Join-Path $PSScriptRoot '../../..')).FullName
$destinationPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
# Only plain files under plain directories may cross the release boundary.
function Assert-Plain($item) {
    if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $item.LinkType) {
        throw "Linked release path: $($item.FullName)"
    }
}
function Assert-Directory($dir) {
    if ($dir.Parent) { Assert-Directory $dir.Parent }
    Assert-Plain (Get-Item -Force -LiteralPath $dir.FullName)
}
function Assert-Relative($path) {
    if ($path -isnot [string] -or $path -cnotmatch '\A[A-Za-z0-9_.+/-]+\z') { throw "Invalid release path: $path" }
    foreach ($part in $path.Split('/')) {
        if (!$part -or $part.EndsWith('.') -or $part -match '^(con|prn|aux|nul|com[0-9]|lpt[0-9])(\.|$)') {
            throw "Invalid release path: $path"
        }
    }
}
function Get-Source($path, [switch]$Directory) {
    Assert-Relative $path
    $full = $workspace
    foreach ($part in $path.Split('/')) {
        $full = Join-Path $full $part
        $item = Get-Item -Force -LiteralPath $full
        Assert-Plain $item
        if ($item.Name -cne $part) { throw "Release path case mismatch: $path" }
    }
    if ($item.PSIsContainer -ne $Directory.IsPresent) { throw "Wrong release file type: $path" }
    $full
}
function Get-Sha256($file) { (Get-FileHash -Algorithm SHA256 -LiteralPath $file).Hash.ToLowerInvariant() }

Assert-Directory ([IO.DirectoryInfo]$workspace)
Assert-Directory ([IO.DirectoryInfo][IO.Path]::GetDirectoryName($destinationPath))
$release = Get-Content -LiteralPath (Get-Source 'work/rebuild/host/release-files.json') -Raw | ConvertFrom-Json
$sources = [ordered]@{}
# Setup sends both guest trees and the panel hashes their direct children.
# The offline builder and host templates live outside the restored workspace.
$program = Get-Content -LiteralPath (Get-Source 'outputs/program-files.list')
$seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
# Keep module boundaries aligned with .gitattributes, including grouped modules.
$moduleRoot = '^(?:modules/(?:(?:apps|access)/|(?!apps/|access/))|shared/)[^/]+/'
foreach ($path in $program) {
    Assert-Relative $path
    if (!$seen.Add($path)) { throw "Duplicate program path: $path" }
    if ($path -cin '.gitattributes','.gitignore','README.md','work/rebuild/README.md','work/rebuild/package.py','work/rebuild/rebuild.py' -or
        $path -cmatch '^work/rebuild/(base|host)/') { continue }
    if ($path -cmatch $moduleRoot) {
        if ($path -match ($moduleRoot + '(README\.md$|tests/)')) { throw "Unexpected program path: $path" }
    }
    elseif ($path -cnotmatch '^(Claude-WSL\.cmd|LICENSE|version\.txt|outputs/.+|panel/.+|runtime/([^/]+\.cjs|vendor/.+)|work/(linux|rebuild/guest)/.+)$' -or
        $path -match '^panel/updates/') { throw "Unexpected program path: $path" }
    $sources.Add("workspace/$path", (Get-Source $path))
}
foreach ($required in 'Claude-WSL.cmd','outputs/program-files.list','panel/server.cjs','panel/updates.json','LICENSE') {
    if (!$sources.Contains("workspace/$required")) { throw "Incomplete program list: $required" }
}
# Match panel/server.cjs noteFile, including its 24-hour timestamp.
$notes = Get-Source 'panel/updates' -Directory
foreach ($item in Get-ChildItem -LiteralPath $notes -Force) {
    if ($item.Name -cmatch '^[0-9]{4}-[0-9]{2}-[0-9]{2}-(?:[01][0-9]|2[0-3])[0-5][0-9][0-5][0-9]-[a-z0-9]+(?:-[a-z0-9]+)*\.json$') {
        $path = 'panel/updates/' + $item.Name
        $sources.Add("workspace/$path", (Get-Source $path))
    }
}
if ($release.host -isnot [array] -or !$release.host.Count) { throw 'Missing host template list.' }
foreach ($path in $release.host) {
    Assert-Relative $path
    if ($path -match '^(workspace|bundle\.json)(/|$)') { throw "Reserved host path: $path" }
    $sources.Add($path, (Get-Source "work/rebuild/host/$path"))
}
$pins = $release.'external-sha256'.PSObject.Properties
if (Compare-Object @('runtime/distro/shortcut.ico','runtime/proxy/mihomo.exe') @($pins.Name) -CaseSensitive) {
    throw 'Unexpected external file list.'
}
foreach ($pin in $pins) {
    $file = Get-Source $pin.Name
    if ($pin.Value -cnotmatch '^[a-f0-9]{64}$' -or (Get-Sha256 $file) -cne $pin.Value) {
        throw "Release hash mismatch: $($pin.Name)"
    }
    $sources.Add(('workspace/' + $pin.Name), $file)
}

function Get-BundleFiles($dir, $prefix = '') {
    foreach ($item in Get-ChildItem -Force -LiteralPath $dir) {
        Assert-Plain $item
        $name = $prefix + $item.Name
        if ($item.PSIsContainer) { Get-BundleFiles $item.FullName "$name/" }
        else { $name }
    }
}
function Test-Bundle($dir) {
    Assert-Directory ([IO.DirectoryInfo]$dir)
    $actualFiles = @(Get-BundleFiles $dir)
    if (Compare-Object (@('bundle.json') + @($sources.Keys)) $actualFiles -CaseSensitive) {
        throw 'Host bundle file list differs from its manifest.'
    }
    $index = Get-Content -Raw -LiteralPath (Join-Path $dir 'bundle.json') | ConvertFrom-Json
    if ($index.format -ne 1 -or $index.files -isnot [array] -or $index.files.Count -ne $sources.Count -or
        (Compare-Object @($sources.Keys) @($index.files.path) -CaseSensitive)) {
        throw 'Host bundle does not describe the release file list.'
    }
    foreach ($entry in $index.files) {
        Assert-Relative $entry.path
        $actual = Get-Sha256 (Join-Path $dir $entry.path)
        # bundle.json travels with the files, so compare with the sources as well.
        if ($entry.sha256 -isnot [string] -or $actual -cne $entry.sha256 -or $actual -ne (Get-Sha256 $sources[$entry.path])) {
            throw "Release hash mismatch: $($entry.path)"
        }
    }
    # Binaries that are not in git are pinned by the release list.
    foreach ($pin in $pins) {
        if ((Get-Sha256 (Join-Path $dir ('workspace/' + $pin.Name))) -ne $pin.Value) { throw "Release hash mismatch: $($pin.Name)" }
    }
    foreach ($script in Get-ChildItem -File -Recurse -LiteralPath $dir -Filter '*.ps1') {
        $errors = $null; $tokens = $null
        $null = [Management.Automation.Language.Parser]::ParseFile($script.FullName, [ref]$tokens, [ref]$errors)
        if ($errors.Count) { throw "PowerShell syntax error in $($script.FullName): $($errors[0])" }
    }
    [pscustomobject]@{stage=$dir; verified=$index.files.Count; mode='offline-host-stage'}
}
if ($VerifyOnly) { Test-Bundle $destinationPath; return }
if (Test-Path -LiteralPath $destinationPath) { throw 'Choose a new destination.' }
$parent = Split-Path -Parent $destinationPath
if (!(Test-Path -LiteralPath $parent -PathType Container)) { throw 'Create the parent directory first.' }
# All writes happen in a new sibling; the requested name is published only after validation.
$stage = Join-Path $parent ('.host-stage-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $stage
foreach ($path in $sources.Keys) {
    $target = Join-Path $stage $path
    $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $target))
    Copy-Item -LiteralPath $sources[$path] -Destination $target
}
$files = foreach ($path in Get-BundleFiles $stage) { [ordered]@{path=$path; sha256=(Get-Sha256 (Join-Path $stage $path))} }
@{format=1; files=@($files)} | ConvertTo-Json -Depth 4 | Set-Content -Encoding utf8 -LiteralPath (Join-Path $stage 'bundle.json')
$null = Test-Bundle $stage
[IO.Directory]::Move($stage, $destinationPath)
Test-Bundle $destinationPath
