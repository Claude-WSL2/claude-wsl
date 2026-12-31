# Export one project to Windows, or delete earlier imports. Nothing in the workspace runs.
param([Parameter(Mandatory)][ValidateSet('Export','Clean')][string]$Action, [string]$Name, [string]$Destination, [switch]$Yes)
$ErrorActionPreference = 'Stop'
$env:WSL_UTF8 = '1'
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
. (Join-Path $PSScriptRoot '../../../outputs/Native-Process.ps1')
$wsl = Join-Path $env:SystemRoot 'System32/wsl.exe'

$sender = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '../linux/export.py'))
# Lists all batches, or deletes the ones that are named.
$imports = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '../linux/imports.py'))
$list = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '../linux/list.py'))
function Start-Python([string]$Code, [string[]]$Arguments) {
    Start-NativeProcess $wsl (@('-d', 'Claude-WSL', '-u', 'claude', '--exec', '/usr/bin/python3', '-I', '-c', $Code.Replace("`r", '')) + $Arguments)
}
function Invoke-Python([string]$Code, [string[]]$Arguments) {
    $process = Start-Python $Code $Arguments
    $errors = $process.StandardError.ReadToEndAsync()
    $text = $process.StandardOutput.ReadToEnd()
    $process.WaitForExit()
    if ($process.ExitCode -ne 0) { throw $errors.Result.Trim() }
    $text -split "`n" | Where-Object { $_ }
}

$pasteOwned = $false
$pasteLock = $null
try {
    if ($Action -eq 'Clean') {
        $pasteLock = [Threading.Mutex]::new($false, 'Local\ClaudeWSL-FilePaste')
        try { $pasteOwned = $pasteLock.WaitOne(0) }
        catch [Threading.AbandonedMutexException] { $pasteOwned = $true }
        if (!$pasteOwned) { throw '正在粘贴文件或维护环境，请稍后重试。' }
        $batches = @(Invoke-Python $imports @())
        if (!$batches.Count) { Write-Host '没有以前导入的文件。'; exit 0 }
        Write-Host '以前导入的文件（批次、大小、内容）：'
        $batches | ForEach-Object { Write-Host "  $_" }
        Write-Host '会永久删除上面列出的全部内容。projects 里的项目不受影响。' -ForegroundColor Yellow
        if (!$Yes -and (Read-Host '输入 y 确认删除') -ne 'y') { Write-Host '已取消。'; exit 0 }
        $null = Invoke-Python $imports @($batches | ForEach-Object { ($_ -split "`t")[0] })
        Write-Host '已删除。' -ForegroundColor Green
        exit 0
    }

    if (!$Name) {
        $projects = @(Invoke-Python $list @())
        if (!$projects.Count) { throw 'projects 里还没有项目。' }
        for ($i = 0; $i -lt $projects.Count; $i++) { Write-Host "  $($i + 1)  $($projects[$i])" }
        $choice = 0
        if (![int]::TryParse((Read-Host '输入要导出的编号'), [ref]$choice) -or $choice -lt 1 -or $choice -gt $projects.Count) { throw '没有这个编号。' }
        $Name = $projects[$choice - 1]
    }
    if (!$Destination) { $Destination = (New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path }
    $safe = $Name
    foreach ($char in [IO.Path]::GetInvalidFileNameChars()) { $safe = $safe.Replace($char, '_') }
    $target = Join-Path $Destination ("$safe-" + [DateTime]::Now.ToString('yyyyMMdd-HHmmss') + '.zip')
    Write-Host '正在导出……'
    $process = Start-Python $sender @([Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Name)))
    $errors = $process.StandardError.ReadToEndAsync()
    $file = [IO.File]::Create("$target.partial")
    try { $process.StandardOutput.BaseStream.CopyTo($file) } finally { $file.Dispose() }
    $process.WaitForExit()
    if ($process.ExitCode -ne 0) { Remove-Item -LiteralPath "$target.partial"; throw "导出失败：$($errors.Result.Trim())" }
    Move-Item -LiteralPath "$target.partial" -Destination $target
    if ($errors.Result.Trim()) { Write-Host $errors.Result.Trim() -ForegroundColor Yellow }
    Write-Host "已导出到 $target" -ForegroundColor Green
    if ($env:CLAUDE_WSL_HOLD) { Start-Process -FilePath (Join-Path $env:SystemRoot 'explorer.exe') -ArgumentList ('/select,"' + $target + '"') }
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
} finally {
    if ($pasteOwned) { $pasteLock.ReleaseMutex() }
    if ($pasteLock) { $pasteLock.Dispose() }
}
