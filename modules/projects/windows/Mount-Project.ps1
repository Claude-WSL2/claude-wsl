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

# Return why a directory must not be shared, or nothing if it is acceptable.
function Get-ProjectPathProblem([string]$Path) {
    $personal = @($env:USERPROFILE,[Environment]::GetFolderPath('Desktop'),[Environment]::GetFolderPath('MyDocuments'))
    if ($Path -match '[,;\x00-\x1f]') {
        '路径里有逗号或分号，挂载工具无法处理。请先给文件夹改名。'
    } elseif ($Path -notmatch '^[A-Za-z]:\\[^\\]') {
        '不能共享整个磁盘或网络位置。请选择本机磁盘里的一个项目文件夹。'
    } elseif ($Path -match '\\\.\.?(\\|$)' -or $Path -ne [IO.Path]::GetFullPath($Path)) {
        '路径写法不规范。请重新选择实际的文件夹。'
    } elseif ($base -eq $Path -or $base.StartsWith("$Path\",[StringComparison]::OrdinalIgnoreCase)) {
        "它包含 Claude-WSL 程序本身（$base），共享后 Linux 应用能读取或改动程序，隔离会失效。请另选或新建一个项目文件夹。"
    } elseif ($Path.StartsWith("$base\",[StringComparison]::OrdinalIgnoreCase)) {
        "它在 Claude-WSL 程序目录（$base）里面。请把项目放到程序目录外面再共享。"
    } elseif ($Path -match '^[A-Za-z]:\\Users(\\[^\\]+)?$' -or $Path -in $personal) {
        '不能共享整个用户目录、桌面或文档。请选择其中单独的项目文件夹，或新建一个。'
    } elseif ($Path -match '^[A-Za-z]:\\(Windows)(\\|$)' -or
        $Path -match '\\(\.ssh|\.aws|\.azure|\.gnupg|\.claude|\.codex|\.kube|\.git|AppData|ProgramData|Program Files(?: \(x86\))?)(\\|$)') {
        "路径中的 $($Matches[1]) 用于存放系统、程序或凭据数据，不能共享。请选择单独的项目文件夹。"
    }
}

function Open-ProjectDirectory($Entry, [switch]$CheckOnly) {
    $path = $Entry.path
    $problem = Get-ProjectPathProblem $path
    if ($problem) { throw $problem }
    if (!('ProjectDirectory' -as [type])) {
        Add-Type -TypeDefinition ([IO.File]::ReadAllText("$PSScriptRoot/ProjectDirectory.cs"))
    }
    $pin = New-Object ProjectDirectory
    try {
        $identity = $pin.Pin($path)
        if ($Entry.identity -and $Entry.identity -ne $identity) { throw '原目录已更换，请取消挂载后重新授权。' }
        if ($Entry.id) {
            Invoke-MountGuest restore $Entry
        } else {
            $Entry.identity = $identity
            Invoke-MountGuest $(if ($CheckOnly) { 'check' } else { 'add' }) $Entry
        }
    } finally { $pin.Dispose() }
}

# Return a checked entry, or nothing if the user gives up.
function Select-ProjectDirectory {
    Add-Type -AssemblyName System.Windows.Forms
    $picker = New-Object Windows.Forms.FolderBrowserDialog
    $picker.Description = '选择要实时共享的本地项目目录，也可以新建一个'
    $picker.ShowNewFolderButton = $true
    try {
        while ($picker.ShowDialog() -eq 'OK') {
            $entry = @{path=$picker.SelectedPath; write=$false; auto=$false}
            Write-Host "正在检查 $($entry.path)"
            try {
                Open-ProjectDirectory $entry -CheckOnly
                return $entry
            } catch { Write-Host "不能共享这个目录。$($_.Exception.Message)" -ForegroundColor Red }
            if ((Read-Host '按回车重新选择，输入 Q 退出') -eq 'q') { return }
        }
    } finally { $picker.Dispose() }
}

function Mount-Project {
    $entry = Select-ProjectDirectory
    if (!$entry) { Write-Host '已取消，没有共享任何目录。'; return }
    $path = $entry.path
    Write-Host "共享 $path 下的全部文件给 Linux 应用，包括隐藏文件、密钥和以后新增的文件。只读也能读取敏感内容。"
    Write-Host '读写会直接修改或删除 Windows 原件。请只共享可信、已检查的项目。' -ForegroundColor Yellow
    $entry.write = (Read-Host '输入 RW 开启读写，直接回车默认只读') -ceq 'RW'
    $entry.auto = (Read-Host '每次启动应用时恢复挂载？[y/N]') -eq 'y'
    $access = if ($entry.write) { '读写' } else { '只读' }
    $restore = if ($entry.auto) { '是' } else { '否' }
    Write-Host "将以${access}模式共享，启动时恢复：$restore"
    if ((Read-Host '确认共享？[y/N]') -ne 'y') { Write-Host '已取消，没有共享任何目录。'; return }
    Open-ProjectDirectory $entry
    Write-Host "已挂载到 ~/projects/$([IO.Path]::GetFileName($path))。请重新打开已运行的应用。" -ForegroundColor Green
}

function Dismount-Project {
    $entries = @(Invoke-MountGuest list)
    if (!$entries.Count) { Write-Host '没有已授权的项目。'; return }
    for ($i=0; $i -lt $entries.Count; $i++) {
        $item = $entries[$i]
        $mode = if ($item.write) { '读写' } else { '只读' }
        $restore = if ($item.auto) { '是' } else { '否' }
        $active = if ($item.active) { '是' } else { '否' }
        Write-Host "$($i+1)  $($item.path)  $mode  启动时恢复：$restore  已挂载：$active"
    }
    $index = 0
    if (![int]::TryParse((Read-Host '输入编号取消挂载并移除授权，回车退出'),[ref]$index) -or $index -lt 1 -or $index -gt $entries.Count) { return }
    Invoke-MountGuest remove $entries[$index-1]
    Write-Host '已取消挂载。Windows 原文件保留。'
}

if ($Action -in 'Mount','Unmount') {
    try { if ($Action -eq 'Mount') { Mount-Project } else { Dismount-Project } }
    catch {
        Write-Host $_.Exception.Message -ForegroundColor Red
        exit 1
    }
} elseif ($Action -eq 'Restore') {
    foreach ($entry in (Invoke-MountGuest list)) {
        if ($entry.active) { continue }
        try {
            if ($entry.auto) { Open-ProjectDirectory $entry }
            else { Invoke-MountGuest remove $entry }
        } catch { Write-Warning "无法恢复或清理项目 $($entry.path)。$_" }
    }
}
