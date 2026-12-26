# Replace the icon under a hidden Form and a real .lnk in a disposable installation.
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).ProviderPath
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
    $script = [IO.File]::ReadAllText((Join-Path $root 'outputs/Assist.ps1'))
    $stub = $script.Replace("[Environment]::GetFolderPath('Desktop')", '$root')
    if ($stub -eq $script -or $stub.Contains('GetFolderPath')) { throw 'Desktop not redirected' }
    [IO.File]::WriteAllText($assist, $stub, [Text.Encoding]::UTF8)
    & $assist refresh-icon
    if (Test-Path -LiteralPath $link) { throw 'Recreated a deleted shortcut' }

    # Removing the old installation may redirect its shortcut before the new panel exists.
    $shortcut = $shell.CreateShortcut($link)
    $shortcut.TargetPath = Join-Path $copy 'old.cmd'
    $shortcut.Save()
    & $assist shortcut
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
    Write-Output 'Window and desktop icon updates passed.'
} finally {
    if ([IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($copy)) -eq [IO.Path]::GetTempPath().TrimEnd('\') -and
        [IO.Path]::GetFileName($copy) -match '^panel icons [0-9a-f]{32}$' -and (Test-Path -LiteralPath $copy)) {
        Remove-Item -LiteralPath $copy -Recurse -Force
    }
}
