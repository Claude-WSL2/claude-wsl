# First installation, its continuation, and updates with further components.
# Dot-sourced by outputs/Setup.ps1. Uses its paths and the other files of this module.
function Get-UbuntuImage {
    Write-Phase '下载 Ubuntu'
    try {
        Start-DownloadProxy -ForImage
        Save-UbuntuImage
    } finally { Stop-DownloadProxy }
}
function Save-UbuntuImage {
    $base = 'https://releases.ubuntu.com/noble/'
    $entry = [regex]::Matches((Get-ImageManifest ($base + 'SHA256SUMS') $ExpectedIp), '(?m)^([0-9a-f]{64})\s+\*?(ubuntu-24\.04[0-9.]*-wsl-amd64\.wsl)\s*$') | Select-Object -Last 1
    if (!$entry) { throw "没有在 $base 找到 WSL 镜像。请稍后再试。" }
    $target = Join-Path $downloads $entry.Groups[2].Value
    if (!(Test-Path -LiteralPath $target) -or (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash -ne $entry.Groups[1].Value) {
        Save-ImageDownload ($base + $entry.Groups[2].Value) $target $entry.Groups[1].Value $ExpectedIp
    }
    $target
}
# The installed distribution mounts no Windows drive, so sources always travel through stdin.
function Copy-GuestSources {
    # Complete validation before touching the guest. Only portable ASCII names go to tar.
    $files = @(& node.exe (Join-Path $root 'work/rebuild/guest/sources.cjs') $root)
    if ($LASTEXITCODE -ne 0 -or !$files.Count) { throw 'Linux 安装文件校验失败。' }
    Invoke-Guest @('/bin/rm', '-rf', '--', $stage) '无法清理旧的安装文件。'
    Invoke-Guest @('/usr/bin/install', '-d', '-m', '0700', $stage) '无法创建安装目录。'
    $receiver = Start-NativeProcess $wsl -RedirectInput @('-d', $name, '-u', 'root', '--exec', '/usr/bin/tar', '--no-same-owner', '-xf', '-', '-C', $stage)
    $receiverError = $receiver.StandardError.ReadToEndAsync()
    $sender = Start-NativeProcess (Join-Path $env:SystemRoot 'System32/tar.exe') -WorkingDirectory $root (@('--no-recursion', '-cf', '-') + $files)
    # tar.exe cannot open a path outside the system code page, but it can start inside one.
    $senderError = $sender.StandardError.ReadToEndAsync()
    try { $sender.StandardOutput.BaseStream.CopyTo($receiver.StandardInput.BaseStream) }
    finally { $receiver.StandardInput.BaseStream.Dispose() }
    $sender.WaitForExit()
    $receiver.WaitForExit()
    if ($sender.ExitCode -ne 0) { throw "读取安装文件失败：$($senderError.Result)" }
    if ($receiver.ExitCode -ne 0) { throw "复制安装文件失败：$($receiverError.Result)" }
}
# False for an installation that stopped half-way: deploy.py writes wsl.conf last.
function Test-Installed {
    $probe = 'if test -x /usr/local/sbin/claude-egress-guard && grep -q claude-egress-guard /etc/wsl.conf; then echo complete; else echo unfinished; fi'
    $state = "$(& $wsl -d $name -u root --exec /bin/bash -c $probe | Select-Object -Last 1)".Trim()
    if ($state -notin 'complete', 'unfinished') { throw 'WSL 无法启动 Claude-WSL，所以没有改动它。请重启电脑再试。如果仍然这样，而且确定里面没有需要的文件，请在界面点“卸载”，取消备份，再重新安装。' }
    $state -eq 'complete'
}
function Read-ExpectedIp {
    if (!$ExpectedIp -and $Yes) { throw '缺少固定 IP（网站看到的地址）。请填写后再试。' }
    if (!$ExpectedIp) { $script:ExpectedIp = (Read-Host '网站应看到的公网出口 IPv4（由代理供应商提供）').Trim() }
    if (!(Test-ExitAddress $ExpectedIp)) { throw '公网出口 IP 须为 IPv4 地址。' }
}
function Test-GateOpen {
    $status = & $wsl -d $name -u root --exec /usr/local/sbin/claude-egress-guard status
    [bool]($LASTEXITCODE -eq 0 -and ($status | ConvertFrom-Json).open)
}
# Returns once the exit is verified. The user fills in the panel when no working proxy is saved.
function Connect-Workspace {
    if (Test-Path -LiteralPath (Join-Path $proxyDirectory 'exit.json')) {
        Write-Phase '核验固定 IP'
        & (Join-Path $root 'outputs/Start-Claude-WSL.ps1') -Mode Init | Out-Null
        if ($LASTEXITCODE -eq 0) { return $true }
    }
    if ($Yes) { return $false }
    Write-Host "`n已打开控制面板。请填写代理，点“保存并应用”。核验通过后，这里会自动继续。" -ForegroundColor Cyan
    & (Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe') -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root 'outputs/Window.ps1') -Detach
    while (!(Test-GateOpen)) { Start-Sleep -Seconds 3 }
    $true
}
# 127.0.0.1 in WSL is not the one in Windows, so apt reaches the proxy at the WSL gateway, where the
# firewall rule of the dedicated proxy applies. Only during a first installation, before the workspace can run.
function Start-PackageProxy {
    Install-FirewallRule
    $routes = @((& $wsl -d $name -u root --exec ip -j route | ConvertFrom-Json) | ForEach-Object { $_ })
    if ($LASTEXITCODE -ne 0) { throw '读取 WSL 网络失败。请修复后继续安装。' }
    $default = $routes | Where-Object dst -eq 'default' | Select-Object -First 1
    $connected = $routes | Where-Object { $_.prefsrc -and $_.dev -eq $default.dev } | Select-Object -First 1
    if (!(Test-ExitAddress $default.gateway) -or !(Test-ExitAddress $connected.prefsrc)) {
        throw '缺少 WSL 网关或源地址。请修复后继续安装。'
    }
    Start-DownloadProxy $default.gateway 17897 $connected.prefsrc
    if (!$script:downloadProxy) { throw '固定出口代理不可用。请检查配置和端口后继续安装。' }
    $script:downloadProxy
}
function Install-Distribution {
    Read-ExpectedIp
    [IO.File]::WriteAllText($record, (@{unfinished=@($Components -split ',')} | ConvertTo-Json -Compress))
    if (!((Get-Distributions) -contains $name)) {
        if (!$Image) { $script:Image = Get-UbuntuImage }
        # Removing a distribution can leave its empty directory behind, and an interrupted import its disk.
        if (Get-ChildItem -LiteralPath $InstallDirectory -Force -ErrorAction SilentlyContinue | Select-Object -First 1) {
            if ($customDirectory) { throw "安装目录不是空的：$InstallDirectory" }
            Write-Host "$InstallDirectory 里有以前留下的文件，没有改动它们。这次装到旁边的新目录。" -ForegroundColor Yellow
            $script:InstallDirectory += '-' + [DateTime]::Now.ToString('yyyyMMdd-HHmmss')
        }
        & $wsl --import $name $InstallDirectory $Image --version 2
        if ($LASTEXITCODE -ne 0) { throw '导入 Ubuntu 失败。' }
    } else {
        Write-Host '上次安装没有完成，现在接着装。'
        # Ends a package manager that still runs, and lets WSL write its DNS settings again.
        & $wsl --terminate $name | Out-Null
    }
    try {
        if ($Proxy -and ($Proxy -cnotmatch '^http://([0-9.]+):([1-9][0-9]{0,4})\z' -or
            !(Test-ExitAddress $Matches[1]) -or [int]$Matches[2] -gt 65535)) {
            throw '软件包代理须为完整固定出口的 http://IPv4:端口 地址。'
        }
        $endpoint = if ($Proxy) { $Proxy } else { Start-PackageProxy }
        Write-Phase '安装 Linux 环境'
        Copy-GuestSources
        $options = @('--ip', $ExpectedIp, '--with', $Components, '--proxy', $endpoint)
        Invoke-Guest (@('/bin/bash', "$stage/modules/setup/linux/bootstrap.sh") + $options) '安装未完成。请重新打开 Claude-WSL，点“继续安装”。请先检查固定出口、WSL 网络与防火墙。'
    } finally { Stop-DownloadProxy }
}
function Update-Distribution {
    Write-Host '更新会重启 Claude-WSL，其中正在运行的程序会被结束。主目录里你改过的配置会保留，被替换的文件会先备份。'
    if (!$Yes -and (Read-Host '继续？输入 y 确认') -ne 'y') { throw '已取消。' }
    Write-Phase '更新 Linux 环境'
    Copy-GuestSources
    $add = if ($Components) { @('--with', $Components) } else { @() }
    if ($Components) {
        # The installed distribution reaches the package mirror only through its verified exit.
        # A first installation can have stopped before these two.
        Install-FirewallRule
        & (Join-Path $root 'outputs/Start-Claude-WSL.ps1') -Mode Init
        if ($LASTEXITCODE -ne 0) { throw '固定出口不可用，无法下载新组件。请先在面板中修好代理。' }
        $route = (& $wsl -d $name -u root --exec ip -j route | ConvertFrom-Json) | Where-Object dst -eq 'default' | Select-Object -First 1
        Invoke-Guest (@('/usr/local/sbin/claude-workspace', 'admin', $route.gateway, '/bin/bash', "$stage/modules/setup/linux/bootstrap.sh", '--packages-only') + $add) '下载新组件失败。'
    }
    Invoke-Guest (@('/usr/bin/python3', "$stage/work/rebuild/guest/deploy.py", 'install', '--adopt') + $add) '更新失败。旧文件的备份在 /var/backups/claude-wsl。'
}
