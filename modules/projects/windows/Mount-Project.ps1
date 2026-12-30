param([ValidateSet('Mount','Unmount','Restore')][string]$Action)
$ErrorActionPreference = 'Stop'
$env:WSL_UTF8 = '1'
$base = Split-Path (Split-Path (Split-Path $PSScriptRoot))
. (Join-Path $base 'outputs/Native-Process.ps1')

function Invoke-MountGuest($Operation, $Data = @{}) {
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -Compress $Data)))
    $process = Start-NativeProcess "$env:SystemRoot\System32\wsl.exe" @('-d','Claude-WSL','-u','root','--cd','/','--exec','/usr/bin/python3','-I','-', $Operation, $encoded) -RedirectInput
    try {
        $errors = $process.StandardError.ReadToEndAsync()
        $process.StandardInput.Write([IO.File]::ReadAllText("$PSScriptRoot/../linux/mounts.py"))
        $process.StandardInput.Close()
        $result = $process.StandardOutput.ReadToEnd()
        $process.WaitForExit()
        if ($process.ExitCode) { throw "项目挂载操作失败。$($errors.Result.Trim())" }
        if ($result) { foreach ($row in (ConvertFrom-Json $result)) { $row } }
    } finally { $process.Dispose() }
}

function Open-ProjectDirectory($Entry) {
    $path = $Entry.path
    if ($path -notmatch '^[A-Za-z]:\\[^\\]' -or $path -match '[,;\x00-\x1f]|\\(\.\.?|\.ssh|\.aws|\.azure|\.gnupg|\.claude|\.codex|\.kube|\.git|AppData|Windows|ProgramData|Program Files( \(x86\))?)(\\|$)' -or
        $path -ne [IO.Path]::GetFullPath($path) -or $path -match '^[A-Za-z]:\\Users(\\[^\\]+)?$' -or
        $path -in @($env:USERPROFILE,[Environment]::GetFolderPath('Desktop'),[Environment]::GetFolderPath('MyDocuments')) -or
        $base.StartsWith($path + '\',[StringComparison]::OrdinalIgnoreCase) -or $base -eq $path -or
        $path.StartsWith("$base\",[StringComparison]::OrdinalIgnoreCase)) {
        throw '请选择单独的项目目录。请避开系统、个人资料、程序安装目录和含逗号或分号的路径。'
    }
    if (!('ProjectDirectory' -as [type])) {
        Add-Type -TypeDefinition ([IO.File]::ReadAllText("$PSScriptRoot/ProjectDirectory.cs"))
    }
    $pin = New-Object ProjectDirectory
    try {
        $identity = $pin.Pin($path)
        if ($Entry.id) {
            if ($Entry.identity -ne $identity) { throw '原目录已更换，请取消挂载后重新授权。' }
            Invoke-MountGuest restore $Entry
        } else {
            $Entry.identity = $identity
            Invoke-MountGuest add $Entry
        }
    } finally { $pin.Dispose() }
}

if ($Action -eq 'Mount') {
    Add-Type -AssemblyName System.Windows.Forms
    $picker = New-Object Windows.Forms.FolderBrowserDialog
    $picker.Description = '选择要实时共享的本地项目目录'
    $picker.ShowNewFolderButton = $false
    try {
        if ($picker.ShowDialog() -ne 'OK') { return }
        $path = $picker.SelectedPath
    } finally { $picker.Dispose() }
    Write-Host "共享 $path 下的全部文件给 Linux 应用，包括隐藏文件、密钥和以后新增的文件。只读也能读取敏感内容。"
    Write-Host '读写会直接修改或删除 Windows 原件。请只共享可信、已检查的项目。' -ForegroundColor Yellow
    $write = (Read-Host '输入 RW 开启读写，直接回车默认只读') -ceq 'RW'
    $auto = (Read-Host '每次启动应用时恢复挂载？[y/N]') -eq 'y'
    $access = if ($write) { '读写' } else { '只读' }
    Write-Host "将以$access 模式共享，启动恢复=$auto"
    if ((Read-Host '确认共享？[y/N]') -ne 'y') { return }
    Open-ProjectDirectory @{path=$path; write=$write; auto=$auto}
    Write-Host "已挂载到 ~/projects/$([IO.Path]::GetFileName($path))。请重新打开已运行的应用。"
} elseif ($Action -eq 'Unmount') {
    $entries = @(Invoke-MountGuest list)
    if (!$entries.Count) { Write-Host '没有已授权的项目。'; return }
    for ($i=0; $i -lt $entries.Count; $i++) {
        $item = $entries[$i]
        $mode = if ($item.write) { '读写' } else { '只读' }
        Write-Host "$($i+1)  $($item.path)  $mode  自动恢复=$($item.auto)  已挂载=$($item.active)"
    }
    $index = 0
    if (![int]::TryParse((Read-Host '输入编号取消挂载并移除授权，回车退出'),[ref]$index) -or $index -lt 1 -or $index -gt $entries.Count) { return }
    Invoke-MountGuest remove $entries[$index-1]
    Write-Host '已取消挂载。Windows 原文件保留。'
} elseif ($Action -eq 'Restore') {
    foreach ($entry in (Invoke-MountGuest list)) {
        if ($entry.active) { continue }
        try {
            if ($entry.auto) { Open-ProjectDirectory $entry }
            else { Invoke-MountGuest remove $entry }
        } catch { Write-Warning "无法恢复或清理项目 $($entry.path)。$_" }
    }
}
