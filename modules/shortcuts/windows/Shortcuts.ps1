# Only fixed applications in the two current-user shell folders. The links themselves
# are the saved preferences, so opening the panel never restores deleted shortcuts.
param(
    [Parameter(Mandatory)][ValidateSet('list','apply','remove','redirect','refresh')][string]$Action,
    [string]$Changes,
    [string]$Previous
)
$ErrorActionPreference = 'Stop'
# A panel launched from pwsh can pass PowerShell 7 modules to Windows PowerShell.
if ($PSVersionTable.PSEdition -eq 'Desktop') {
    $native = Join-Path $PSHOME 'Modules'
    $env:PSModulePath = (@($native) + @($env:PSModulePath -split ';' | Where-Object { $_ -and $_ -ne $native })) -join ';'
}
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..'))
$desktop = [Environment]::GetFolderPath('Desktop')
$programs = [Environment]::GetFolderPath('Programs')
$menu = if ($programs) { Join-Path $programs 'Claude-WSL' }
if ($menu -and (Test-Path -LiteralPath $menu) -and
    (([IO.File]::GetAttributes($menu) -band 'ReparsePoint') -or ![IO.Directory]::Exists($menu))) { $menu = $null }
# WScript.Shell can replace non-ANSI filename characters with '?' on some Windows locales.
$names = [ordered]@{ panel=''; desktop='Claude Desktop'; code='Claude Code'; browser='Firefox'; files='File Manager'; shell='Linux Terminal'; trial='Xfce Desktop' }
$shell = New-Object -ComObject WScript.Shell
$power = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

function Get-LaunchSpec($Folder, $Id) {
    if ($Id -in 'panel','code','shell') {
        $argument = if ($Id -eq 'panel') { '' } else { $Id }
        return @{ Target=(Join-Path $Folder 'Claude-WSL.cmd'); Arguments=$argument }
    }
    $script = Join-Path $Folder 'outputs\Start-App.ps1'
    return @{ Target=$power; Arguments=('-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $script + '" ' + $Id) }
}
function Get-LinkIcon($Id) {
    if ($Id -ne 'panel') { return (Join-Path $root "panel\icons\$Id.ico") + ',0' }
    $source = Join-Path $root 'panel\logo.ico'
    # Setup can redirect an old shortcut before the new panel has been copied.
    if (!(Test-Path -LiteralPath $source -PathType Leaf)) { return (Join-Path $env:SystemRoot 'System32\wsl.exe') + ',0' }
    # Explorer can keep the old pixels indefinitely when only the file contents change.
    $folder = Join-Path $root 'runtime\window'
    $hash = (Get-FileHash -LiteralPath $source).Hash
    $icon = Join-Path $folder ("logo-" + $hash.Substring(0, 16) + ".ico")
    if (!(Test-Path -LiteralPath $icon -PathType Leaf) -or (Get-FileHash -LiteralPath $icon).Hash -ne $hash) {
        $null = [IO.Directory]::CreateDirectory($folder)
        Copy-Item -LiteralPath $source -Destination $icon -Force
    }
    return "$icon,0"
}
function Update-PanelIcon($Link) {
    $current = $Link.IconLocation
    $folder = Join-Path $root 'runtime\window'
    if ($current -ne "$env:SystemRoot\System32\wsl.exe,0" -and $current -ne "$root\panel\logo.ico,0" -and
        $current -notmatch ('^' + [regex]::Escape($folder) + '\\logo-[0-9a-f]{16}\.ico,0$')) { return }
    if (!(Test-Path -LiteralPath (Join-Path $root 'panel\logo.ico') -PathType Leaf)) { return }
    $icon = Get-LinkIcon panel
    if ($current -ne $icon) { $Link.IconLocation = $icon; $Link.Save() }
}
function Save-AppLink($Path, $Id) {
    $spec = Get-LaunchSpec $root $Id
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    $link = $shell.CreateShortcut($Path)
    $link.TargetPath = $spec.Target
    $link.Arguments = $spec.Arguments
    $link.WorkingDirectory = $root
    $link.WindowStyle = if ($Id -in 'code','shell') { 1 } else { 7 }
    $link.IconLocation = Get-LinkIcon $Id
    $link.Save()
}

if ($Action -eq 'redirect' -and !$Previous) { throw '缺少旧版目录。' }
$owner = if ($Action -eq 'redirect') { $Previous } else { $root }
$wanted = @{}
if ($Action -eq 'apply') {
    foreach ($change in $Changes.Split(',')) {
        if ($change -cnotmatch '^(add|drop)\.(desktop|menu)\.([a-z]+)$' -or !$names.Contains($Matches[3])) { throw '快捷方式选项无效。' }
        $wanted.Add("$($Matches[2]).$($Matches[3])", $Matches[1])
    }
}
$state = @{}
$plan = @()
foreach ($place in 'desktop','menu') {
    $folder = if ($place -eq 'desktop') { $desktop } else { $menu }
    foreach ($id in $names.Keys) {
        $key = "$place.$id"
        if ($Action -eq 'apply' -and !$wanted.ContainsKey($key)) { continue }
        if ($Action -eq 'refresh' -and $id -ne 'panel') { continue }
        $state[$key] = $null
        if ($folder) {
            $name = if ($id -eq 'panel') { 'Claude-WSL.lnk' } else { "Claude-WSL - $($names[$id]).lnk" }
            $path = Join-Path $folder $name
            if (!(Test-Path -LiteralPath $path)) { $state[$key] = $false }
            elseif (!([IO.File]::GetAttributes($path) -band 'ReparsePoint,Directory')) {
                $spec = Get-LaunchSpec $owner $id
                try {
                    $link = $shell.CreateShortcut($path)
                    if ($link.TargetPath -eq $spec.Target) {
                        if ($Action -eq 'refresh') { Update-PanelIcon $link }
                        if ($link.Arguments -eq $spec.Arguments) { $state[$key] = $true }
                    }
                } catch { if ($Action -eq 'refresh') { throw } } # Unreadable links are not ours.
            }
        }
        # Null means unavailable or occupied by a different link. Never replace it
        # via the settings page, during migration or when removing this installation.
        if ($Action -eq 'apply') {
            if ($null -eq $state[$key]) { throw "无法修改 $key，请检查同名文件或文件夹权限。" }
            if (($wanted[$key] -eq 'add') -ne $state[$key]) {
                $plan += @{ Path=$path; Id=$id; Remove=($wanted[$key] -eq 'drop') }
            }
        } elseif ($state[$key] -and $Action -in 'remove','redirect') {
            $plan += @{ Path=$path; Id=$id; Remove=($Action -eq 'remove') }
        }
    }
}
if ($Action -eq 'list') { $state | ConvertTo-Json -Compress; return }
foreach ($item in $plan) {
    if ($item.Remove) { [IO.File]::Delete($item.Path) }
    else { Save-AppLink $item.Path $item.Id }
}
if ($Action -in 'apply','remove' -and $menu -and [IO.Directory]::Exists($menu) -and
    ($plan | Where-Object { $_.Remove -and [IO.Path]::GetDirectoryName($_.Path) -eq $menu })) {
    try { [IO.Directory]::Delete($menu, $false) } catch [IO.IOException] { } # Keep unrelated files.
}
