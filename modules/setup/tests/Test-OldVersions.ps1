# Windows PowerShell 5.1, offline. Loads only the cleanup functions and works on disposable folders.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../windows/OldVersions.ps1')
$Uninstall = $false
$name = 'cw-removal-test'
function Write-Phase { }
function Stop-OldProxy { param($Folder) if ($Folder -ne $old) { throw 'Wrong folder' } }
function Expect-Rejection([scriptblock]$Action, [string]$Pattern) {
    try { & $Action | Out-Null } catch {
        if ($_.Exception.Message -notmatch $Pattern) { throw }
        return
    }
    throw "Expected refusal: $Pattern"
}
function Write-Fixture($Base, $Name, $Text) {
    $file = Join-Path $Base $Name
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file))
    [IO.File]::WriteAllText($file, $Text)
}
$tmp = (Resolve-Path -LiteralPath ([IO.Path]::GetTempPath())).Path
$work = Join-Path $tmp ('cw-removal-' + [guid]::NewGuid().ToString('N'))
$root = Join-Path $work 'current'
$old = Join-Path $work 'old copy'
$entry = 'modules/apps/demo/linux/start'
$note = 'panel/updates/2026-01-01-010203-module.json'
$owned = @('Claude-WSL.cmd','outputs/Start-Claude-WSL.ps1','modules/launch/panel/view.js',
    $entry,'modules/access/demo/linux/shell','shared/file-transfer/windows/Bridge.cs','outputs/program-files.list')
# Files that an update left behind: removed only with a published content, whatever its line endings.
$retired = @('runtime/retired.cjs','modules/gone/windows/helper.ps1','outputs/旧说明.md')
$edited = @('runtime/edited.cjs','work/gone/only-here.py')
$unknown = $edited + @('modules/apps/demo/linux/personal','shared/file-transfer/README.md','runtime/proxy/private.txt',
    'panel/updates/2026-01-01-010203-mine.json','README.md','work/linux/retired-entry','modules/launch/tests/test.js')
try {
    foreach ($file in $owned + $unknown + @($note, 'runtime/proxy/exit.json')) { Write-Fixture $old $file 'mine' }
    Write-Fixture $old 'outputs/program-files.list' ($unknown -join [char]10)
    Write-Fixture $root 'outputs/program-files.list' (($owned + 'README.md') -join [char]10)
    Write-Fixture $root 'README.md' 'official'
    Write-Fixture $old $retired[0] "first`nversion`n"
    Write-Fixture $old $retired[1] "second`r`nversion`r`n"
    Write-Fixture $old $retired[2] "second`nversion`n"
    $hashes = foreach ($text in "first`nversion`n", "second`nversion`n") {
        Write-Fixture $work 'hash' $text
        (Get-FileHash -LiteralPath (Join-Path $work 'hash') -Algorithm SHA256).Hash.ToLowerInvariant()
    }
    $list = 'modules/setup/windows/retired-files.list'
    Write-Fixture $root $list ((($retired + $edited + 'runtime/absent.cjs') | ForEach-Object { foreach ($hash in $hashes) { "$hash $_" } }) -join [char]10)
    Write-Fixture $root $note '{}'
    $plan = Get-RemovalPlan $old
    $paths = @($plan.Files | ForEach-Object { $_.Path.Substring($old.Length + 1).Replace('\','/') })
    if (Compare-Object ($owned + $retired + @($note, 'runtime/proxy/exit.json')) $paths) { throw 'Wrong removal plan' }
    $private = @($plan.Files | Where-Object Private)
    if ($private.Count -ne 1 -or $private[0].Path -ne (Join-Path $old 'runtime\proxy\exit.json')) { throw 'Wrong private files' }
    $file = [IO.File]::Open((Join-Path $old $entry), 'Open', 'Read', 'None')
    try { Expect-Rejection { Assert-OldFolderUnused $old $plan } '正在使用' } finally { $file.Dispose() }
    Assert-OldFolderUnused $old $plan
    Write-Fixture $old '.git' 'gitdir: elsewhere'
    Expect-Rejection { Assert-OldFolder $old } 'Git'
    $outside = Join-Path $work 'external'
    Write-Fixture $outside 'helper.js' 'user data'
    $link = Join-Path $old 'modules/demo'
    $null = New-Item -ItemType Junction -Path $link -Target $outside
    try {
        Write-Fixture $root 'outputs/program-files.list' 'modules/demo/helper.js'
        Expect-Rejection { Get-RemovalPlan $old } '链接|联接|长路径'
    } finally { [IO.Directory]::Delete($link, $false) }
    if ([IO.File]::ReadAllText((Join-Path $outside 'helper.js')) -ne 'user data') { throw 'Changed external data' }
    foreach ($file in $unknown) {
        if ([IO.File]::ReadAllText((Join-Path $old $file)) -ne 'mine') { throw "Changed $file" }
    }

    # Remove for real. An interrupted removal keeps the entry points and can be repeated.
    Write-Fixture $root 'outputs/program-files.list' (($owned + 'README.md') -join [char]10)
    Write-Fixture $root 'outputs/Shortcuts.ps1' 'param($Action, $Previous)'
    [IO.File]::Delete((Join-Path $old '.git'))
    $plan = Get-RemovalPlan $old
    $blocked = Join-Path $old $entry
    $guard = ${function:Assert-PlainPath}
    function Assert-PlainPath([string]$Path) { if ($Path -eq $blocked) { throw 'interrupted' }; & $guard $Path }
    Expect-Rejection { Remove-OldFolder $old $plan } 'interrupted'
    if (!(Test-ProgramFolder $old)) { throw 'An interrupted removal cannot be repeated' }
    Set-Item function:Assert-PlainPath $guard
    Remove-OldFolder $old (Get-RemovalPlan $old)
    $left = @(Get-ChildItem -LiteralPath $old -Recurse -File -Force | ForEach-Object { $_.FullName.Substring($old.Length + 1).Replace('\','/') })
    if (Compare-Object $unknown $left) { throw "Wrong files left: $left" }
    foreach ($file in $unknown) { if ([IO.File]::ReadAllText((Join-Path $old $file)) -ne 'mine') { throw "Changed $file" } }
    if (Test-Path -LiteralPath (Join-Path $old 'modules/gone')) { throw 'An empty folder was left' }
    foreach ($bad in "$($hashes[0]) ../outside", "$($hashes[0]) a/../../b", "$($hashes[0]) /etc/x", 'nothash a') {
        Write-Fixture $root $list $bad
        Expect-Rejection { Get-RemovalPlan $old } '清单无效'
    }
    # The list of this release must be readable by this PowerShell.
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot '../windows/retired-files.list') -Destination (Join-Path $root $list)
    $null = Get-RemovalPlan $old
    'Module cleanup preflight passed: managed set, foreign manifest, personal files, lock, Git, junction, retired files, interrupted removal.'
} finally {
    if ((Test-Path -LiteralPath $work) -and (Split-Path -Parent (Resolve-Path -LiteralPath $work).Path).TrimEnd('\') -eq $tmp.TrimEnd('\') -and
        (Split-Path -Leaf $work) -match '^cw-removal-[0-9a-f]{32}$' -and
        !((Get-Item -LiteralPath $work).Attributes -band [IO.FileAttributes]::ReparsePoint) -and
        (!$link -or !(Test-Path -LiteralPath $link))) {
        Remove-Item -LiteralPath $work -Recurse -Force
    }
}
