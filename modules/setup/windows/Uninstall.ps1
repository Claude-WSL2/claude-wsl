# Removal of Linux for a new installation, or together with the proxy, its settings and the firewall rule.
# Dot-sourced by outputs/Setup.ps1. Uses its paths and Linux functions.
# Everything that can fail or needs an answer happens before the old distribution is deleted.
function Remove-Distribution([bool]$Complete, $Resume) {
    if (!$ExpectedIp) {
        # Keep the configured address. The first releases stored it inside the guard.
        $find = 'cat /etc/claude-workspace/expected-egress-ip 2>/dev/null || grep -m1 ^EXPECTED /usr/local/sbin/claude-egress-guard | tr -dc 0-9.'
        $address = "$(& $wsl -d $name -u root --exec /bin/bash -c $find | Select-Object -Last 1)".Trim()
        if (Test-ExitAddress $address) { $script:ExpectedIp = $address; Write-Host "沿用原来的出口 IP。" }
    }
    Read-ExpectedIp
    if (!$Image) { $script:Image = Get-UbuntuImage }
    $archive = if (!$Complete -and (Test-NoPersonalFiles)) { Write-Host '上次安装没有完成，里面还没有个人文件，不需要备份。' } else { Backup-Personal }
    Write-Host "`n接下来会永久删除旧的 $name，其中没有备份的文件（例如下载目录和数据库）会丢失。" -ForegroundColor Yellow
    Write-Host '还会运行 wsl --shutdown，关闭包括 Docker Desktop 在内的所有 WSL 环境。请先保存工作。' -ForegroundColor Yellow
    if (!$Yes -and (Read-Host '输入 DELETE 确认') -cne 'DELETE') { throw '已取消，旧版没有删除。' }
    Write-Phase '删除旧版'
    & (Join-Path $root 'outputs/Start-Claude-WSL.ps1') -Mode Stop
    # An earlier backup that was never restored holds the real files, so it stays the pending one.
    $new = $archive -and !$Resume
    if ($new) { @{archive=$archive; ip=$ExpectedIp} | ConvertTo-Json | Set-Content -LiteralPath $pending -Encoding UTF8 }
    & $wsl --unregister $name
    if ($LASTEXITCODE -ne 0) { if ($new) { Remove-Item -LiteralPath $pending }; throw '无法删除旧版。' }
    # Older versions leave their firewall rules in the shared WSL network.
    & $wsl --shutdown
}
# Leaves nothing behind except this folder, the backups and what the user made elsewhere.
function Uninstall-Everything([switch]$KeepSettings) {
    $exists = (Get-Distributions) -contains $name
    $archive = $null
    # A backup that was never restored holds the real files, so it stays the pending one.
    $saved = Get-PendingBackup
    if ($exists -and !$NoBackup) {
        $archive = if (!(Test-Installed) -and (Test-NoPersonalFiles)) { Write-Host '里面还没有个人文件，不需要备份。' } else { Backup-Personal }
    }
    if (!$Yes) {
        Write-Host "`n接下来会永久删除 $name、代理设置和防火墙规则。没有备份的文件会丢失。" -ForegroundColor Yellow
        if ((Read-Host '输入 DELETE 确认') -cne 'DELETE') { throw '已取消，没有卸载。' }
    }
    if ($exists) {
        Write-Phase '删除 Linux 环境'
        $null = New-Item -ItemType Directory -Force -Path $proxyDirectory  # The launcher keeps its lock there.
        # A broken distribution must not prevent its removal.
        try { & (Join-Path $root 'outputs/Start-Claude-WSL.ps1') -Mode Stop } catch { Write-Host $_.Exception.Message -ForegroundColor Yellow }
        $new = $archive -and !$saved
        if ($new) { @{archive=$archive; ip=''} | ConvertTo-Json | Set-Content -LiteralPath $pending -Encoding UTF8 }
        & $wsl --unregister $name
        if ($LASTEXITCODE -ne 0) { if ($new) { Remove-Item -LiteralPath $pending }; throw '无法删除 Linux 环境。请重启电脑再试。' }
        # WSL can leave the empty folder behind.
        if ((Test-Path -LiteralPath $InstallDirectory) -and !(Get-ChildItem -LiteralPath $InstallDirectory -Force)) { Remove-Item -LiteralPath $InstallDirectory }
    }
    if ($RemoveOld) {
        # What the panel knows about the distribution. A new installation uses the settings again.
        foreach ($item in $record, (Join-Path $root 'runtime/guest-version')) { if (Test-Path -LiteralPath $item) { Remove-Item -LiteralPath $item -Force } }
        if ($KeepSettings) {
            if ($archive) { Write-Host "个人文件的备份：$archive" }
            return
        }
    } else {
        Write-Phase '删除代理程序和设置'
        foreach ($process in @(Get-Process -Name mihomo -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq [IO.Path]::GetFullPath($proxyExe) })) {
            Stop-Process -InputObject $process -Force
            $null = $process.WaitForExit(5000)
        }
        foreach ($item in $proxyDirectory, $record, (Join-Path $root 'runtime/guest-version'), $downloads) {
            if (Test-Path -LiteralPath $item) { Remove-Item -LiteralPath $item -Recurse -Force }
        }
        if ([Environment]::OSVersion.Platform -eq 'Win32NT') {
            & (Join-Path $root 'outputs/Shortcuts.ps1') remove
        }
    }
    if (Get-NetFirewallRule -Name $firewallRule -ErrorAction SilentlyContinue) {
        Write-Phase '删除防火墙规则'
        Write-Host '请在弹出的窗口中允许管理员权限。'
        if (!(Invoke-Elevated "Remove-NetFirewallRule -Name '$firewallRule' -ErrorAction Stop")) { throw '其他内容都已删除，只剩防火墙规则，因为没有获得管理员权限。请再点一次“卸载”。' }
    }
    if ($archive) { Write-Host "个人文件的备份：$archive" }
}
