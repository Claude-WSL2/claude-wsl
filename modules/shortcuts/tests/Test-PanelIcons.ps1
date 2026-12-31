# Replace the icon under a hidden Form and a real .lnk in a disposable installation.
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).ProviderPath
$copy = Join-Path ([IO.Path]::GetTempPath()) ('panel icons ' + [Guid]::NewGuid().ToString('N'))
$source = Join-Path $copy 'panel\logo.ico'
$link = Join-Path $copy 'Claude-WSL.lnk'
$assist = Join-Path $copy 'outputs\Assist.ps1'
$shell = New-Object -ComObject WScript.Shell
try {
    $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $source))
    $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $assist))
    [IO.File]::WriteAllText((Join-Path $copy 'Claude-WSL.cmd'), '')
    Copy-Item -LiteralPath (Join-Path $root 'outputs/Download.ps1') -Destination (Join-Path $copy 'outputs')
    Copy-Item -LiteralPath (Join-Path $root 'outputs/Assist.ps1') -Destination $assist
    $links = Join-Path $copy 'outputs\Shortcuts.ps1'
    $module = 'modules\shortcuts\windows'
    $target = Join-Path $copy $module
    $null = [IO.Directory]::CreateDirectory($target)
    Copy-Item -LiteralPath (Join-Path $root 'outputs/Shortcuts.ps1') -Destination $links
    if ([IO.File]::ReadAllText($links).Contains('GetFolderPath')) { throw 'Unexpected shell lookup in entry point' }
    $script = [IO.File]::ReadAllText((Join-Path $root "$module\Shortcuts.ps1"))
    $stub = $script.Replace("[Environment]::GetFolderPath('Desktop')", '$root').Replace("[Environment]::GetFolderPath('Programs')", '(Join-Path $root "Programs")')
    if ($stub -eq $script -or $stub.Contains('GetFolderPath')) { throw 'Desktop not redirected' }
    [IO.File]::WriteAllText((Join-Path $target "Shortcuts.ps1"), $stub, [Text.Encoding]::UTF8)
    & $assist refresh-icon
    if (Test-Path -LiteralPath $link) { throw 'Recreated a deleted shortcut' }

    # Removing the old installation may redirect its shortcut before the new panel exists.
    $shortcut = $shell.CreateShortcut($link)
    $oldFolder = Join-Path $copy 'old version'
    $shortcut.TargetPath = Join-Path $oldFolder 'Claude-WSL.cmd'
    $shortcut.Save()
    & $links redirect -Previous $oldFolder
    & $assist refresh-icon
    $shortcut = $shell.CreateShortcut($link)
    $fallback = (Join-Path $env:SystemRoot 'System32\wsl.exe') + ',0'
    if ($shortcut.TargetPath -ne (Join-Path $copy 'Claude-WSL.cmd') -or $shortcut.IconLocation -ne $fallback) {
        throw 'Failed to redirect the shortcut without a panel icon'
    }

    $dlls = 'Core','WinForms' | ForEach-Object { Join-Path $root "panel/webview2/Microsoft.Web.WebView2.$_.dll" }
    foreach ($dll in $dlls) { $null = [Reflection.Assembly]::LoadFrom($dll) }
    Add-Type -Path (Join-Path $root 'outputs/Window.cs') -ReferencedAssemblies (@('System.Core','System.Drawing','System.Windows.Forms') + $dlls)
    $stream = [IO.File]::Create($source)
    try { [Drawing.SystemIcons]::Information.Save($stream) } finally { $stream.Dispose() }
    & $assist refresh-icon
    $shortcut = $shell.CreateShortcut($link)
    $first = $shortcut.IconLocation
    if ($first -eq $fallback) { throw 'Fallback icon not upgraded' }
    Remove-Item -LiteralPath $link
    & $assist shortcut
    $shortcut = $shell.CreateShortcut($link)
    if ($shortcut.IconLocation -ne $first) { throw 'Shortcut icon differs on creation' }
    $shortcut.Arguments = 'keep'
    $shortcut.IconLocation = "$source,0"
    $shortcut.Save()
    & $assist refresh-icon
    if ($shell.CreateShortcut($link).IconLocation -ne $first -or $first -eq "$source,0") { throw 'Legacy path not upgraded' }

    $flags = [Reflection.BindingFlags]'Instance,NonPublic'
    $form = [ClaudeWsl.PanelWindow].GetConstructors($flags)[0].Invoke(@([string]$copy,'',$false))
    $refresh = [ClaudeWsl.PanelWindow].GetMethod('RefreshIcon', $flags)
    try {
        $old = $form.Icon
        $refresh.Invoke($form,@())
        if ($form.Icon -ne $old) { throw 'Reloaded an unchanged icon' }
        [IO.File]::WriteAllText($source, 'incomplete')
        $refresh.Invoke($form,@())
        if ($form.Icon -ne $old) { throw 'Lost the previous icon during an update' }
        Copy-Item -LiteralPath (Join-Path $root 'panel/logo.ico') -Destination $source -Force
        $refresh.Invoke($form,@())
        if ($form.Icon -eq $old -or $form.Visible) { throw 'Window icon did not refresh in place' }
        $actual = [IO.MemoryStream]::new()
        try {
            $form.Icon.Save($actual)
            if (![Linq.Enumerable]::SequenceEqual($actual.ToArray(), [IO.File]::ReadAllBytes($source))) { throw 'Wrong window icon' }
        } finally { $actual.Dispose() }
        [IO.File]::Open($source,'Open','ReadWrite','None').Dispose()
    } finally { $form.Dispose() }

    & $assist refresh-icon
    $shortcut = $shell.CreateShortcut($link)
    $next = $shortcut.IconLocation
    if ($first -eq $next -or $shortcut.Arguments -ne 'keep') { throw 'Shortcut refresh' }
    if ((Get-FileHash -LiteralPath ($next -replace ',0$','')).Hash -ne (Get-FileHash -LiteralPath $source).Hash) { throw 'Stale icon' }
    $shortcut.IconLocation = "$source,1"
    $shortcut.Save()
    & $assist refresh-icon
    if ($shell.CreateShortcut($link).IconLocation -ne "$source,1") { throw 'Custom icon overwritten' }
    $shortcut.TargetPath = Join-Path $copy 'other.cmd'
    $shortcut.IconLocation = "$source,0"
    $shortcut.Save()
    & $assist refresh-icon
    if ($shell.CreateShortcut($link).IconLocation -ne "$source,0") { throw 'Changed another installation' }
    # Keep the foreign panel shortcut in place throughout. All fourteen slots
    # live under $copy, including the simulated current user's Programs folder.
    Copy-Item -LiteralPath (Join-Path $root 'panel/icons') -Destination (Join-Path $copy 'panel') -Recurse
    $state = & $links list | ConvertFrom-Json
    if ($null -ne $state.'desktop.panel' -or $false -ne $state.'menu.code') { throw 'Unexpected initial state' }
    $failed = $false
    try { & $links apply -Changes 'add.menu.code,add.desktop.panel' } catch { $failed = $true }
    if (!$failed -or (Test-Path -LiteralPath (Join-Path $copy 'Programs'))) { throw 'Name collision not caught before changes' }
    $ids = 'desktop','code','browser','files','shell','trial'
    foreach ($invalid in 'add.desktop.code,drop.desktop.code','add.other.shell','add.menu.unknown','drop.menu.code --help') {
        $failed = $false
        try { & $links apply -Changes $invalid } catch { $failed = $true }
        if (!$failed -or (Test-Path -LiteralPath (Join-Path $copy 'Programs'))) { throw "Accepted $invalid" }
    }
    $edits = @('add.menu.panel') + @($ids | ForEach-Object { "add.desktop.$_", "add.menu.$_" })
    & $links apply -Changes ($edits -join ',')
    $state = & $links list | ConvertFrom-Json
    $menu = Join-Path $copy 'Programs\Claude-WSL'
    $icons = @()
    foreach ($id in $ids) {
        if (!$state."menu.$id" -or !$state."desktop.$id") { throw "Missing $id" }
        $file = Get-ChildItem -LiteralPath $menu -Filter '*.lnk' | Where-Object { $shell.CreateShortcut($_.FullName).IconLocation -like "*\$id.ico,0" }
        if (@($file).Count -ne 1) { throw "Missing icon for $id" }
        if ($file.Name -match '[^\x20-\x7e]') { throw "Shortcut name depends on the system code page: $id" }
        $entry = $shell.CreateShortcut($file.FullName)
        $ico = $entry.IconLocation -replace ',0$',''
        $image = New-Object Drawing.Icon($ico)
        $image.Dispose()
        $icons += (Get-FileHash -LiteralPath $ico).Hash
        if ($id -in 'shell','code') {
            if ($entry.TargetPath -ne (Join-Path $copy 'Claude-WSL.cmd') -or $entry.Arguments -ne $id -or $entry.WindowStyle -ne 1) { throw "Terminal shortcut $id" }
        } elseif ($entry.TargetPath -notlike '*\powershell.exe' -or $entry.Arguments -notlike "*-WindowStyle Hidden*Start-App.ps1* $id") {
            throw "GUI shortcut $id"
        }
    }
    if (($icons | Sort-Object -Unique).Count -ne 6) { throw 'Expected six distinct app icons' }
    # Run the exact app dispatch against stubs, without touching WSL or the user's desktop.
    $start = Join-Path $copy 'outputs\Start-App.ps1'
    Copy-Item -LiteralPath (Join-Path $root "$module\Start-App.ps1") -Destination $target
    Copy-Item -LiteralPath (Join-Path $root 'outputs/Start-App.ps1') -Destination $start
    [IO.File]::WriteAllText((Join-Path $copy 'outputs\Start-Claude-WSL.ps1'), 'param($Mode,$Command) "$Mode $Command".Trim(); exit 0')
    [IO.File]::WriteAllText((Join-Path $copy 'outputs\Start-Trial-Desktop.ps1'), 'param([switch]$Detach) "trial $Detach"; exit 0')
    $expected = @{ desktop='Run /usr/local/bin/claude-desktop'; files='Run /usr/local/bin/claude-files'; browser='Browser'; trial='trial True' }
    foreach ($id in $expected.Keys) {
        if ((& $start $id) -ne $expected[$id]) { throw "Wrong launcher for $id" }
    }
    # Capture the detached child before Process.Start. It must re-enter the stable script.
    $dispatch = Join-Path $target 'Start-App.ps1'
    $code = [IO.File]::ReadAllText($dispatch)
    $capture = $code.Replace('[Diagnostics.Process]::Start($info).Dispose()', 'Write-Output $info')
    if ($capture -eq $code -or $capture.Contains('Process]::Start')) { throw 'Dispatcher was not isolated' }
    [IO.File]::WriteAllText($dispatch, $capture, [Text.Encoding]::UTF8)
    $child = & $start desktop -Detach
    if (!$child.CreateNoWindow -or $child.UseShellExecute -or
        $child.FileName -ne (Join-Path $PSHOME 'powershell.exe') -or
        $child.Arguments -ne ('-NoProfile -NonInteractive -STA -ExecutionPolicy Bypass -File "' + $start + '" desktop')) {
        throw 'Wrong detached launcher'
    }
    & $links apply -Changes 'drop.desktop.code'
    & $assist refresh-icon
    $state = & $links list | ConvertFrom-Json
    if ($state.'desktop.code' -ne $false -or !$state.'menu.code') { throw 'Independent removal or refresh failed' }
    $file = Join-Path $menu 'Claude-WSL - Claude Code.lnk'
    $entry = $shell.CreateShortcut($file)
    $entry.TargetPath = Join-Path $oldFolder 'Claude-WSL.cmd'
    $entry.Save()
    & $links redirect -Previous $oldFolder
    if (!(& $links list | ConvertFrom-Json).'menu.code') { throw 'Old shortcut was not redirected' }
    $entry = $shell.CreateShortcut($file)
    $entry.Arguments = 'code personal'
    $entry.Save()
    & $links remove
    if (!(Test-Path -LiteralPath $link) -or !(Test-Path -LiteralPath $file) -or
        @(Get-ChildItem -LiteralPath $copy -Recurse -Filter '*.lnk').Count -ne 2) { throw 'Removed unrelated links or left owned links' }
    Write-Output 'Window and desktop icon updates passed.'
} finally {
    if ([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($copy)) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($copy) -match '^panel icons [0-9a-f]{32}$' -and (Test-Path -LiteralPath $copy)) {
        Remove-Item -LiteralPath $copy -Recurse -Force
    }
}
