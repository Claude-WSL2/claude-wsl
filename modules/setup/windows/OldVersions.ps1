# Settings and files of copies in other folders: find them, take over their settings, remove what is ours.
# Dot-sourced by outputs/Setup.ps1. Uses its $root, $name, $Uninstall and proxy functions.
# The settings live in the program folder, so a new version in a new folder starts without them.
# The firewall rule, a running proxy and the desktop shortcut all tell where the previous one is. The panel
# notes what they told, because all three point here once this folder is in use.
function Find-OldFolders {
    $programs = @(Get-NetFirewallRule -Name $firewallRule -ErrorAction SilentlyContinue | Get-NetFirewallApplicationFilter | ForEach-Object { $_.Program }) +
        @(Get-Process -Name mihomo -ErrorAction SilentlyContinue | ForEach-Object { $_.Path })
    $folders = @($programs | Where-Object { $_ -match '^(.+)[\\/]runtime[\\/]proxy[\\/]mihomo\.exe$' } | ForEach-Object { $_ -replace '[\\/]runtime[\\/]proxy[\\/]mihomo\.exe$' })
    $target = Get-ShortcutTarget
    if ($target) { $folders += Split-Path -Parent $target }
    if (Test-Path -LiteralPath $oldFolders) { $folders += @(try { [IO.File]::ReadAllText($oldFolders) | ConvertFrom-Json | ForEach-Object { $_ } } catch { }) }
    @($folders | Where-Object { $_ -and $_ -ne $root -and (Test-ProgramFolder $_) } | Sort-Object -Unique)
}
function Test-ProgramFolder([string]$Folder) {
    # The first versions had no Claude-WSL.cmd.
    [bool]('Claude-WSL.cmd', 'Start-Claude-WSL.cmd' | Where-Object { Test-Path -LiteralPath (Join-Path $Folder $_) -PathType Leaf }) -and (Test-Path -LiteralPath (Join-Path $Folder 'outputs/Start-Claude-WSL.ps1') -PathType Leaf)
}
function Find-OldCopy {
    if (Test-Path -LiteralPath (Join-Path $proxyDirectory 'exit.json')) { return }
    Find-OldFolders | Where-Object { Test-Path -LiteralPath (Join-Path $_ 'runtime/proxy/exit.json') } | Select-Object -First 1
}
function Get-ShortcutPath {
    $desktop = [Environment]::GetFolderPath('Desktop')
    if ($desktop) { Join-Path $desktop 'Claude-WSL.lnk' }
}
function Get-ShortcutTarget {
    $path = Get-ShortcutPath
    if ($path -and (Test-Path -LiteralPath $path)) { try { (New-Object -ComObject WScript.Shell).CreateShortcut($path).TargetPath } catch { } }
}
function Copy-OldSettings {
    $old = Find-OldCopy
    if (!$old) { throw '没有找到旧版的设置。请直接填写。' }
    $source = Join-Path $old 'runtime/proxy'
    & node.exe (Join-Path $root 'runtime/prepare-proxy.cjs') --check-inputs $source
    if ($LASTEXITCODE -ne 0) { throw '旧版的代理设置不完整，没有沿用。请直接填写。' }
    $media = if ($Mihomo) { $Mihomo } else { Join-Path $source 'mihomo.exe' }
    Install-Proxy $media
    Write-Host "正在沿用 $old 的设置"
    $null = New-Item -ItemType Directory -Force -Path $proxyDirectory
    $settings = 'subscription.json', 'subscription-*.yaml', 'upstreams.json', 'node.json', 'approved-exit.pin'
    foreach ($item in $settings) {
        Remove-Item -Path (Join-Path $proxyDirectory $item) -Force -ErrorAction SilentlyContinue
        Get-ChildItem -LiteralPath $source -File -Filter $item | Copy-Item -Destination $proxyDirectory -Force
    }
    foreach ($item in 'components.json', 'guest-version') {
        $from = Join-Path $old "runtime/$item"
        if (Test-Path -LiteralPath $from) { Copy-Item -LiteralPath $from -Destination (Join-Path $root 'runtime') -Force }
    }
    Install-FirewallRule
    if (!(Test-FirewallRule)) { throw '没有获得管理员权限，所以没有沿用。请再试一次，在弹出的窗口中点“是”。' }
    # Last, because this file means that the folder has settings.
    Copy-Item -LiteralPath (Join-Path $source 'exit.json') -Destination $proxyDirectory
}
# Everything that can refuse comes first, so that -Uninstall does not start before it.
function Assert-PlainPath([string]$Path) {
    # GetFullPath alone leaves junctions, symbolic links and short aliases intact.
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($Path.TrimEnd('\') -ne $item.FullName.TrimEnd('\') -or $Path -match '~[0-9]') {
        throw "请使用完整的长路径：$Path"
    }
    while ($item) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "不能通过链接或联接点卸载：$Path" }
        $item = if ($item -is [IO.DirectoryInfo]) { $item.Parent } else { $item.Directory }
    }
}
function Assert-OldFolder([string]$Folder) {
    Assert-PlainPath $Folder
    Assert-PlainPath $root
    if (![IO.Directory]::GetParent($Folder)) { throw '不能卸载磁盘根目录。' }
    if (!(Test-Path -LiteralPath $Folder -PathType Container) -or !(Test-ProgramFolder $Folder)) { throw '这个文件夹里没有 Claude-WSL，没有删除任何东西。请选择直接包含 Claude-WSL.cmd 或 Start-Claude-WSL.cmd 的那个文件夹。' }
    $inside = { param($Path, $Parent) ($Path.TrimEnd('\', '/') + '\').Replace('/', '\').StartsWith(($Parent.TrimEnd('\', '/') + '\').Replace('/', '\'), [StringComparison]::OrdinalIgnoreCase) }
    if ((& $inside $root $Folder) -and (& $inside $Folder $root)) { throw '这是正在使用的新版。要删除它，请点“卸载”。' }
    if ((& $inside $root $Folder) -or (& $inside $Folder $root)) { throw '新版和旧版的文件夹一个套着另一个。请先关掉界面，把新版移到别处再打开。' }
    if (Test-Path -LiteralPath (Join-Path $Folder '.git')) { throw '这份旧版是用 Git 克隆的，里面可能有你自己的修改。请自己删除这个文件夹。' }
    # A disk of WSL inside the folder holds a whole Linux system. Only Claude-WSL may go, and only when asked.
    foreach ($entry in Get-ChildItem -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss' -ErrorAction SilentlyContinue | Get-ItemProperty) {
        if ($entry.BasePath -and (& $inside $entry.BasePath.Replace('\\?\', '') $Folder) -and !($Uninstall -and $entry.DistributionName -eq $name)) {
            throw "WSL 系统 $($entry.DistributionName) 的文件放在这个文件夹里，所以没有删除它。"
        }
    }
}
function Stop-OldProxy([string]$Folder) {
    $program = Join-Path $Folder 'runtime\proxy\mihomo.exe'
    foreach ($process in @(Get-Process -Name mihomo -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $program })) {
        Stop-Process -InputObject $process -Force
        $null = $process.WaitForExit(5000)
    }
}
# Text has LF line endings in the list. Archives and older versions can have CRLF.
function Get-ReleaseHash([string]$Path) {
    $latin = [Text.Encoding]::GetEncoding(28591)  # Keeps every byte.
    $bytes = $latin.GetBytes($latin.GetString([IO.File]::ReadAllBytes($Path)).Replace("`r`n", "`n"))
    $sha = [Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '').ToLowerInvariant() } finally { $sha.Dispose() }
}
# Files that earlier versions had and this one does not, with the hash of every published content.
# An update leaves them behind. Anything else at such a path belongs to the user.
function Get-RetiredFiles([string]$Folder) {
    $known = @{}
    foreach ($line in Get-Content -LiteralPath (Join-Path $root 'modules/setup/windows/retired-files.list') -Encoding UTF8) {
        if ($line -cnotmatch '^([0-9a-f]{64}) ([\p{L}\p{N}_.+-]+(?:/[\p{L}\p{N}_.+-]+)*)$' -or $Matches[2].Split('/') -contains '..') { throw '旧版文件清单无效。' }
        $known[$Matches[2]] += @($Matches[1])
    }
    foreach ($relative in $known.Keys) {
        $path = Join-Path $Folder ($relative.Replace('/', '\'))
        if (!(Test-Path -LiteralPath $path -PathType Leaf)) { continue }
        Assert-PlainPath $path
        if ($known[$relative] -ccontains (Get-ReleaseHash $path)) { $relative }
    }
}
# Only the running copy supplies the list. Never trust a manifest in the target.
function Get-RemovalPlan([string]$Folder) {
    $files = @()
    $dirs = @{}
    $private = 'applied-config.json','approved-exit.pin','binding.json','cache.db','config.yaml','exit.json',
        'launcher.lock','mihomo.exe','stderr.log','stdout.log','subscription.json','upstreams.json','node.json'
    $names = @(Get-Content -LiteralPath (Join-Path $root 'outputs/program-files.list') -Encoding UTF8)
    # The running copy supplies the append-only announcement filenames.
    $notes = Join-Path $root 'panel\updates'
    if (Test-Path -LiteralPath $notes -PathType Container) {
        Assert-PlainPath $notes
        $names += @(Get-ChildItem -LiteralPath $notes -File | Where-Object {
            $_.Name -cmatch '^\d{4}-\d\d-\d\d-\d{6}-[a-z0-9]+(-[a-z0-9]+)*\.json$'
        } | ForEach-Object { 'panel/updates/' + $_.Name })
    }
    $names += 'Start-Claude-WSL.cmd','runtime/components.json','runtime/guest-version','runtime/launch.json','runtime/old-folders.json','runtime/panel-jobs.json','runtime/update-notes-read'
    $names += 'Microsoft.Web.WebView2.Core.dll','Microsoft.Web.WebView2.WinForms.dll','WebView2Loader.dll' | ForEach-Object { "runtime/window/$_" }
    $window = Join-Path $Folder 'runtime\window'
    if (Test-Path -LiteralPath $window -PathType Container) {
        Assert-PlainPath $window
        $names += @(Get-ChildItem -LiteralPath $window -File | Where-Object {
            $_.Name -match '^logo-[0-9a-f]{16}\.ico$'
        } | ForEach-Object { 'runtime/window/' + $_.Name })
    }
    $proxy = Join-Path $Folder 'runtime\proxy'
    if (Test-Path -LiteralPath $proxy -PathType Container) {
        Assert-PlainPath $proxy
        $names += @(Get-ChildItem -LiteralPath $proxy -Force -File | Where-Object {
            $_.Name -in $private -or $_.Name -match '^subscription-[0-9a-f]{16}\.yaml$'
        } | ForEach-Object { 'runtime/proxy/' + $_.Name })
    }
    foreach ($relative in $names) {
        if ($relative -notmatch '^[a-z0-9_.+/-]+$' -or $relative.StartsWith('/') -or $relative.Split('/') -contains '..') { throw '程序文件清单无效。' }
    }
    foreach ($relative in @($names + @(Get-RetiredFiles $Folder) | Select-Object -Unique)) {
        $path = Join-Path $Folder ($relative.Replace('/', '\'))
        if (!(Test-Path -LiteralPath $path -PathType Leaf)) { continue }
        Assert-PlainPath $path
        # Common top-level names can belong to an unrelated project.
        if ($relative -in 'README.md','LICENSE','.gitignore','.gitattributes') {
            $ours = Join-Path $root $relative
            if (!(Test-Path -LiteralPath $ours -PathType Leaf) -or (Get-FileHash -LiteralPath $ours).Hash -ne (Get-FileHash -LiteralPath $path).Hash) { continue }
        }
        $files += [pscustomobject]@{ Path=$path; Private=$relative.StartsWith('runtime/proxy/') }
        for ($dir = [IO.Path]::GetDirectoryName($path); $dir -and $dir -ne $Folder; $dir = [IO.Path]::GetDirectoryName($dir)) {
            $dirs[$dir] = $true
        }
    }
    [pscustomobject]@{ Files=$files; Directories=@($dirs.Keys | Sort-Object Length -Descending) }
}
function Assert-OldFolderUnused([string]$Folder, $Plan) {
    Stop-OldProxy $Folder
    foreach ($file in $Plan.Files) {
        try { [IO.File]::Open($file.Path, 'Open', 'Read', 'None').Dispose() }
        catch { throw '旧版文件正在使用，请关掉旧版后再试。' }
    }
}
function Remove-OldFolder([string]$Folder, $Plan) {
    Write-Phase '删除旧版文件夹'
    Add-Type -AssemblyName Microsoft.VisualBasic
    # Test-ProgramFolder needs these, so an interrupted removal can be repeated.
    $last = 'Claude-WSL.cmd','Start-Claude-WSL.cmd','outputs\Start-Claude-WSL.ps1' | ForEach-Object { Join-Path $Folder $_ }
    foreach ($file in @($Plan.Files | Where-Object { $_.Path -notin $last }) + @($Plan.Files | Where-Object { $_.Path -in $last })) {
        Assert-PlainPath $file.Path
        if ($file.Private) { [IO.File]::Delete($file.Path) }
        else { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($file.Path, 'OnlyErrorDialogs', 'SendToRecycleBin') }
    }
    # Non-recursive deletion also protects files created after the preflight.
    foreach ($dir in ($Plan.Directories + @($Folder))) {
        Assert-PlainPath $dir
        if (!(Get-ChildItem -LiteralPath $dir -Force | Select-Object -First 1)) {
            try { [IO.Directory]::Delete($dir, $false) } catch { Write-Host "保留了 $dir" }
        }
    }
    if (Test-Path -LiteralPath $Folder) { Write-Host "旧版中还有其他文件，已保留在 $Folder。" }
    & (Join-Path $root 'outputs/Shortcuts.ps1') redirect -Previous $Folder
}
