# Small jobs for the control panel and the launcher, so that nobody has to type commands.
param([Parameter(Mandatory)][ValidateSet('node','webview2','wsl','nat','shortcut','refresh-icon')][string]$Task)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$env:WSL_UTF8 = '1'
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
$root = Split-Path -Parent $PSScriptRoot
$wsl = Join-Path $env:SystemRoot 'System32/wsl.exe'

function Install-Node {
    throw '没有找到 Node.js。请重新解压已核验的完整包，或从可信介质安装 Node.js 22 x64 并加入 PATH。'
}

# Keep the verified file read-only until the installer exits, including during UAC.
function Install-Media([string]$Name) {
    $lock = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'bootstrap.json')) | ConvertFrom-Json
    $item = $lock.$Name
    if ($item.file -notmatch '^[a-z0-9_-][a-z0-9_.-]*\.(exe|msi)$') { throw '安装介质名称无效。' }
    $dir = Join-Path $root 'runtime/bootstrap'
    $file = Join-Path $dir $item.file
    if (!(Test-Path -LiteralPath $file -PathType Leaf)) { throw "缺少 $($item.file)，请从对应版本的完整包补齐本地安装介质。" }
    foreach ($path in (Join-Path $root 'runtime'), $dir, $file) {
        if ((Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw '安装介质不能使用链接。' }
    }
    $stream = [IO.File]::OpenRead($file)
    try {
        if ((Get-FileHash -InputStream $stream -Algorithm SHA256).Hash -ne $item.sha256) { throw "$Name 安装介质校验失败，请重新解压完整包。" }
        $signature = Get-AuthenticodeSignature -LiteralPath $file
        if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(^|, )O=Microsoft Corporation(,|$)') {
            throw "$Name 无法验证微软签名，已停止安装。"
        }
        if ($Name -eq 'webview2') {
            $process = Start-Process -FilePath $file -ArgumentList '/silent', '/install' -Wait -PassThru
        } else {
            # Enable only the WSL 2 prerequisite from the local component store.
            $system = Join-Path $env:SystemRoot 'System32'
            $feature = Start-Process -FilePath (Join-Path $system 'dism.exe') -Verb RunAs -Wait -PassThru `
                -ArgumentList '/Online /Enable-Feature /FeatureName:VirtualMachinePlatform /All /LimitAccess /NoRestart'
            if ($feature.ExitCode -notin 0,3010) { throw "无法启用虚拟机平台（$($feature.ExitCode)），请检查管理员授权和 Windows 本地组件。" }
            $process = Start-Process -FilePath (Join-Path $system 'msiexec.exe') -Verb RunAs -Wait -PassThru `
                -ArgumentList ('/i "' + $file + '" /passive /norestart')
            if ($process.ExitCode -in 0,3010) { Write-Host 'WSL 安装完成，请重启电脑后重新打开 Claude-WSL。'; return }
        }
        if ($process.ExitCode -eq 3010) { throw '请重启电脑后重新打开 Claude-WSL。' }
        if ($process.ExitCode -ne 0) { throw "$Name 没有装好（$($process.ExitCode)），请检查系统版本和安装权限。" }
    } finally { $stream.Dispose() }
}
function Set-NatMode {
    $file = Join-Path $env:USERPROFILE '.wslconfig'
    $text = [IO.File]::ReadAllText($file)
    Copy-Item -LiteralPath $file -Destination ($file + '.claude-wsl-backup') -Force
    $text = [regex]::Replace($text, '(?im)^(\s*networkingMode\s*=)', '# $1')
    [IO.File]::WriteAllText($file, $text, (New-Object Text.UTF8Encoding($false)))
    & $wsl --shutdown
}
try {
    switch ($Task) {
        'node' { Install-Node }
        'webview2' { Install-Media 'webview2' }
        'wsl' { Install-Media 'wsl' }
        'nat' { Set-NatMode }
        'shortcut' { & (Join-Path $PSScriptRoot 'Shortcuts.ps1') apply -Changes 'add.desktop.panel' }
        'refresh-icon' { & (Join-Path $PSScriptRoot 'Shortcuts.ps1') refresh }
    }
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
}
