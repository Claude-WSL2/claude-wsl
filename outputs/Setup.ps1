# Check this computer, install Claude-WSL, update it, or replace it with a new installation.
# Runs in Windows PowerShell 5.1 and PowerShell 7.
param(
    [string]$Image,              # Ubuntu 24.04 .wsl image. Downloaded when omitted
    [string]$ExpectedIp,         # Public IPv4 that websites must see
    [string]$Components,         # Comma-separated, see work/rebuild/guest/components.json
    [string]$Proxy,              # Explicit fixed exit for apt (HTTP IPv4 endpoint, verified in the guest)
    [string]$Mihomo,             # Trusted local mihomo executable, if not already installed
    [string]$InstallDirectory = (Join-Path $env:LOCALAPPDATA 'Claude-WSL-Distro'),
    [switch]$Reinstall,          # Back up personal files, delete the old installation, install and restore
    [switch]$Yes,                # Ask nothing
    [switch]$ProxyOnly,          # Only check or install local mihomo
    [switch]$Adopt,              # Take over the settings of a copy in another folder
    [switch]$Uninstall,          # Back up personal files, then remove everything
    [switch]$NoBackup,           # With -Uninstall: no backup
    [string]$RemoveOld,          # Remove the copy in this other folder. With -Uninstall also the distribution, but not the settings here
    [switch]$CheckOnly,
    [switch]$Json                # With -CheckOnly: print the result for the control panel
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$env:WSL_UTF8 = '1'
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
. (Join-Path $PSScriptRoot 'Native-Process.ps1')
. (Join-Path $PSScriptRoot 'Download.ps1')
. (Join-Path $PSScriptRoot 'Disk-Space.ps1')
. (Join-Path $PSScriptRoot '../modules/setup/windows/OldVersions.ps1')
$name = 'Claude-WSL'
$firewallRule = 'Claude-WSL-Proxy'
$root = Split-Path -Parent $PSScriptRoot
$customDirectory = $PSBoundParameters.ContainsKey('InstallDirectory')
$proxyDirectory = Join-Path $root 'runtime/proxy'
$proxyExe = Join-Path $proxyDirectory 'mihomo.exe'
$downloads = Join-Path ([IO.Path]::GetTempPath()) 'claude-wsl-setup'
$backups = Join-Path $env:LOCALAPPDATA 'Claude-WSL-Backup'
$pending = Join-Path $backups 'pending.json'  # A backup that still has to be restored
$record = Join-Path $root 'runtime/components.json'  # What is installed, for the panel
$oldFolders = Join-Path $root 'runtime/old-folders.json'  # Copies in other folders, noted by the panel
$personal = 'projects', 'ClipboardFiles', '.claude', '.claude.json', '.gitconfig', '.ssh'
$stage = '/var/lib/claude-workstation-rebuild/source'
$wsl = Join-Path $env:SystemRoot 'System32/wsl.exe'

# The control panel shows these lines as steps.
function Write-Phase([string]$Text) { Write-Host "`n== $Text" }
function Get-Distributions {
    # Windows PowerShell turns redirected stderr into errors when the preference is Stop.
    $ErrorActionPreference = 'Continue'
    if (!(Test-Path -LiteralPath $wsl)) { return @() }
    @(& $wsl --list --quiet 2>$null | ForEach-Object { $_.Replace([string][char]0, '').Trim() } | Where-Object { $_ })
}
function Invoke-Guest([string[]]$Arguments, [string]$Failure) {
    & $wsl -d $name -u root --exec @Arguments
    if ($LASTEXITCODE -ne 0) { throw $Failure }
}
# Read-only: starts no distribution, proxy or service.
function Get-Checks {
    $ErrorActionPreference = 'Continue'
    function New-Check($Name, $Ok, $Detail, [switch]$Later) {
        [pscustomobject]@{Name=$Name; Ok=[bool]$Ok; Detail=$Detail; Later=[bool]$Later}
    }
    New-Check '处理器' ($env:PROCESSOR_ARCHITECTURE -eq 'AMD64' -or $env:PROCESSOR_ARCHITEW6432 -eq 'AMD64') '需要 x64 Windows'
    $wslVersion = if (Test-Path -LiteralPath $wsl) { (& $wsl --version 2>$null | Select-Object -First 1) -replace '[^0-9.]', '' }
    New-Check 'WSL 2' $wslVersion $(if ($wslVersion) { $wslVersion } else { '还没有安装 Windows 的 Linux 支持' })
    $space = Get-SpaceProblem $tightSpace
    if ($space) { New-Check '磁盘空间' $false "$space。请先清理，至少留出 5 GB。如果窗口打不开，清理后再点「全部停止」，然后重新打开" }
    $config = Join-Path $env:USERPROFILE '.wslconfig'
    $mode = if (Test-Path -LiteralPath $config) {
        [regex]::Match((Get-Content -LiteralPath $config -Raw), '(?im)^\s*networkingMode\s*=\s*"?(\w+)').Groups[1].Value
    }
    New-Check 'WSL 网络模式' (!$mode -or $mode -eq 'nat') $(if ($mode) { "当前为 $mode，需要 NAT" } else { 'NAT' })
    $node = Get-Command node.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    $nodeVersion = if ($node) { (& $node.Source --version) -replace '^v', '' }
    New-Check 'Node.js' ($nodeVersion -and [version]$nodeVersion -ge [version]'18.16') $(if ($nodeVersion) { "$nodeVersion（需要 18.16 以上）" } else { '安装 Node.js 18.16 以上版本并加入 PATH' })
    $hasMihomo = Test-Path -LiteralPath $proxyExe -PathType Leaf
    New-Check 'mihomo' $hasMihomo $(if ($hasMihomo) { 'runtime/proxy/mihomo.exe' } else { '请从完整安装包补齐 runtime/proxy/mihomo.exe，或用 -Mihomo 指定可信本机文件' }) -Later
    New-Check '防火墙规则' (Test-FirewallRule) '允许 WSL 访问专用代理' -Later
    New-Check '发行版' ((Get-Distributions) -contains $name) $name -Later
    New-Check '代理配置' (Test-Path -LiteralPath (Join-Path $proxyDirectory 'exit.json')) '在界面里填写' -Later
    $old = Find-OldCopy
    if ($old) { New-Check '旧版设置' $false $old -Later }  # The panel offers to take them over.
    foreach ($folder in Find-OldFolders) { New-Check '旧版文件夹' $false $folder -Later }  # And to remove these.
}
function Write-Checks($Checks) {
    foreach ($check in $Checks) {
        $state = if ($check.Ok) { '[正常]' } elseif ($check.Later) { '[待办]' } else { '[缺少]' }
        $color = if ($check.Ok) { 'Green' } elseif ($check.Later) { 'Yellow' } else { 'Red' }
        Write-Host "$state $($check.Name)：$($check.Detail)" -ForegroundColor $color
    }
}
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
function Test-Mihomo([string]$Path) {
    if (!$Path -or $Path -match '^[\\/]{2}|^[a-z]+://') { return $false }
    $process = $null
    try {
        $file = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
        if ($env:OS -eq 'Windows_NT') {
            if ($file -notmatch '^[A-Za-z]:\\.*\.exe$' -or [IO.DriveInfo]::new($file.Substring(0, 3)).DriveType -eq 'Network') { return $false }
        }
        if (!(Test-Path -LiteralPath $file -PathType Leaf)) { return $false }
        $process = Start-NativeProcess $file @('-v')
        $output = $process.StandardOutput.ReadToEndAsync()
        $null = $process.StandardError.ReadToEndAsync()
        if (!$process.WaitForExit(5000)) { $process.Kill(); return $false }
        return $process.ExitCode -eq 0 -and $output.Wait(1000) -and $output.Result -match '^Mihomo\s'
    } catch { return $false }
    finally { if ($process) { $process.Dispose() } }
}
function Test-ExitAddress([string]$Value) {
    $address = $null
    [Net.IPAddress]::TryParse($Value, [ref]$address) -and $address.AddressFamily -eq 'InterNetwork' -and $address.ToString() -eq $Value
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
function Install-Proxy([string]$Source = $Mihomo) {
    if (Test-Mihomo $proxyExe) { return }
    $hint = '请从可信的完整安装包复制 runtime\proxy\mihomo.exe 到本目录下的相同位置，或在项目根目录用 .\outputs\Setup.ps1 -ProxyOnly -Mihomo "本机可信文件路径\mihomo.exe" 补齐后重试。'
    if (!(Test-Mihomo $Source)) { throw "缺少 mihomo 或版本检查失败，已停止。$hint" }
    try {
        $null = New-Item -ItemType Directory -Force -Path $proxyDirectory
        if (Test-Path -LiteralPath $proxyExe -PathType Container) { throw '目标是目录。' }
        Copy-Item -LiteralPath $Source -Destination $proxyExe -Force
    } catch { throw "无法写入 mihomo，请检查文件占用和目录权限。$hint" }
    Write-Host '已从本机安装 mihomo。'
}
# The rule names the program, so it must be replaced when the project moves.
function Test-FirewallRule {
    $rule = Get-NetFirewallRule -Name $firewallRule -ErrorAction SilentlyContinue
    [bool]($rule -and ($rule | Get-NetFirewallApplicationFilter).Program -eq [IO.Path]::GetFullPath($proxyExe))
}
# WSL reaches the proxy through Windows Firewall. mihomo listens only on the WSL gateway address.
function Install-FirewallRule {
    if (Test-FirewallRule) { return }
    Write-Phase '添加防火墙规则'
    $program = (Get-Item -LiteralPath $proxyExe).FullName.Replace("'", "''")
    # Dismissing the Windows prompt leaves a block rule, which wins over an allow rule.
    $command = @"
`$ErrorActionPreference = 'Stop'
Get-NetFirewallApplicationFilter -Program '$program' -ErrorAction SilentlyContinue | Get-NetFirewallRule |
    Where-Object { `$_.Action -eq 'Block' -and `$_.Direction -eq 'Inbound' } | Remove-NetFirewallRule
Remove-NetFirewallRule -Name '$firewallRule' -ErrorAction SilentlyContinue
`$null = New-NetFirewallRule -Name '$firewallRule' -DisplayName 'Claude-WSL proxy (WSL only)' -Direction Inbound -Action Allow ``
    -Program '$program' -Protocol TCP -LocalPort 17897 -RemoteAddress LocalSubnet -Profile Any
"@
    Write-Host '正在添加防火墙规则，请在弹出的窗口中允许管理员权限。'
    if (!(Invoke-Elevated $command)) { Write-Host '没有添加防火墙规则。如果出口检测无响应，请在界面点“更新”，它会再添加一次。' -ForegroundColor Yellow }
}
function Invoke-Elevated([string]$Command) {
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Command))
    $arguments = @{FilePath=(Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'); Wait=$true; PassThru=$true; WindowStyle='Hidden'
        ArgumentList=@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $encoded)}
    $admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (!$admin) { $arguments.Verb = 'RunAs' }
    try { $result = Start-Process @arguments } catch { $result = $null }
    [bool]($result -and $result.ExitCode -eq 0)
}
# False for an installation that stopped half-way: deploy.py writes wsl.conf last.
function Test-Installed {
    $probe = 'if test -x /usr/local/sbin/claude-egress-guard && grep -q claude-egress-guard /etc/wsl.conf; then echo complete; else echo unfinished; fi'
    $state = "$(& $wsl -d $name -u root --exec /bin/bash -c $probe | Select-Object -Last 1)".Trim()
    if ($state -notin 'complete', 'unfinished') { throw 'WSL 无法启动 Claude-WSL，所以没有改动它。请重启电脑再试。如果仍然这样，而且确定里面没有需要的文件，请在界面点“卸载”，取消备份，再重新安装。' }
    $state -eq 'complete'
}
# Only for an unfinished installation, and only when Linux positively says so. The account
# and its home directory are among the last things an installation creates.
function Test-NoPersonalFiles {
    $probe = 'if test -e /home/claude; then cd /home/claude && ls -A && echo end-of-list; else echo no-home; fi'
    $names = @(& $wsl -d $name -u root --exec /bin/bash -c $probe | ForEach-Object { $_.Trim() })
    if (!$names.Count) { return $false }
    $names[-1] -eq 'no-home' -or ($names[-1] -eq 'end-of-list' -and !($names | Where-Object { $_ -in $personal }))
}
# Personal files of the old installation. The archive holds the Claude sign-in, so it stays
# in the user's own profile.
function Backup-Personal {
    Write-Phase '备份个人文件'
    $null = New-Item -ItemType Directory -Force -Path $backups
    $archive = Join-Path $backups ('personal-' + [DateTime]::Now.ToString('yyyyMMdd-HHmmss') + '.tar.gz')
    & $wsl --terminate $name | Out-Null
    # The distribution has stopped. Exclude dangling project links as well as their external data.
    $list = 'cd /home/claude || exit 1; skip=(); for f in projects/*; do ' +
        'if [[ -L $f && $(readlink -- "$f") == /run/claude-projects/* ]]; then skip+=("--exclude=$f"); fi; done; ' +
        'exec tar -czf - --no-wildcards "${skip[@]}" $(ls -d ' + ($personal -join ' ') + ' 2>/dev/null)'
    $process = Start-NativeProcess $wsl @('-d', $name, '-u', 'claude', '--exec', '/bin/bash', '-c', $list)
    $errors = $process.StandardError.ReadToEndAsync()
    $file = [IO.File]::Create($archive)
    try { $process.StandardOutput.BaseStream.CopyTo($file) } finally { $file.Dispose() }
    $process.WaitForExit()
    if ($process.ExitCode -ne 0) { throw "备份失败，旧版没有改动：$($errors.Result)" }
    # Read it back completely before anything is deleted.
    $file = [IO.File]::OpenRead($archive)
    try {
        $gzip = New-Object IO.Compression.GZipStream($file, [IO.Compression.CompressionMode]::Decompress)
        $buffer = New-Object byte[] 1048576
        $size = 0
        while (($count = $gzip.Read($buffer, 0, $buffer.Length)) -gt 0) { $size += $count }
    } finally { $file.Dispose() }
    if ($size -lt 1024) { throw '备份是空的，旧版没有改动。' }
    Write-Host ('已备份项目、ClipboardFiles、Claude 登录状态和 Git 设置（{0:N1} MB）：{1}' -f ($size / 1MB), $archive)
    $archive
}
function Restore-Personal([string]$Archive) {
    Write-Phase '恢复个人文件'
    $process = Start-NativeProcess $wsl -RedirectInput @('-d', $name, '-u', 'claude', '--exec', '/usr/bin/tar', '-xzf', '-', '-C', '/home/claude')
    $errors = $process.StandardError.ReadToEndAsync()
    $file = [IO.File]::OpenRead($Archive)
    try { $file.CopyTo($process.StandardInput.BaseStream) }
    finally { $process.StandardInput.BaseStream.Dispose(); $file.Dispose() }
    $process.WaitForExit()
    if ($process.ExitCode -ne 0) { throw "恢复失败，备份仍在 ${Archive}：$($errors.Result)" }
    Write-Host '已恢复项目、ClipboardFiles、Claude 登录状态和 Git 设置。'
}
# A backup that a stopped reinstallation still has to restore.
function Get-PendingBackup {
    if (!(Test-Path -LiteralPath $pending)) { return }
    $saved = try { Get-Content -LiteralPath $pending -Raw | ConvertFrom-Json } catch { $null }
    if ($saved.archive -and (Test-Path -LiteralPath $saved.archive)) { return $saved }
    Write-Host "上次重新安装留下的备份找不到了，这次不恢复。其他备份在 $backups。" -ForegroundColor Yellow
    Move-Item -LiteralPath $pending -Destination "$pending.old" -Force
}
function Read-ExpectedIp {
    if (!$ExpectedIp -and $Yes) { throw '缺少固定 IP（网站看到的地址）。请填写后再试。' }
    if (!$ExpectedIp) { $script:ExpectedIp = (Read-Host '网站应看到的公网出口 IPv4（由代理供应商提供）').Trim() }
    if (!(Test-ExitAddress $ExpectedIp)) { throw '公网出口 IP 须为 IPv4 地址。' }
}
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
    & (Join-Path $PSScriptRoot 'Start-Claude-WSL.ps1') -Mode Stop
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
        try { & (Join-Path $PSScriptRoot 'Start-Claude-WSL.ps1') -Mode Stop } catch { Write-Host $_.Exception.Message -ForegroundColor Yellow }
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
            & (Join-Path $PSScriptRoot 'Shortcuts.ps1') remove
        }
    }
    if (Get-NetFirewallRule -Name $firewallRule -ErrorAction SilentlyContinue) {
        Write-Phase '删除防火墙规则'
        Write-Host '请在弹出的窗口中允许管理员权限。'
        if (!(Invoke-Elevated "Remove-NetFirewallRule -Name '$firewallRule' -ErrorAction Stop")) { throw '其他内容都已删除，只剩防火墙规则，因为没有获得管理员权限。请再点一次“卸载”。' }
    }
    if ($archive) { Write-Host "个人文件的备份：$archive" }
}
function Test-GateOpen {
    $status = & $wsl -d $name -u root --exec /usr/local/sbin/claude-egress-guard status
    [bool]($LASTEXITCODE -eq 0 -and ($status | ConvertFrom-Json).open)
}
# Returns once the exit is verified. The user fills in the panel when no working proxy is saved.
function Connect-Workspace {
    if (Test-Path -LiteralPath (Join-Path $proxyDirectory 'exit.json')) {
        Write-Phase '核验固定 IP'
        & (Join-Path $PSScriptRoot 'Start-Claude-WSL.ps1') -Mode Init | Out-Null
        if ($LASTEXITCODE -eq 0) { return $true }
    }
    if ($Yes) { return $false }
    Write-Host "`n已打开控制面板。请填写代理，点“保存并应用”。核验通过后，这里会自动继续。" -ForegroundColor Cyan
    & (Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe') -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Window.ps1') -Detach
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
        Invoke-Guest (@('/bin/bash', "$stage/work/linux/bootstrap.sh") + $options) '安装未完成。请重新打开 Claude-WSL，点“继续安装”。请先检查固定出口、WSL 网络与防火墙。'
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
        & (Join-Path $PSScriptRoot 'Start-Claude-WSL.ps1') -Mode Init
        if ($LASTEXITCODE -ne 0) { throw '固定出口不可用，无法下载新组件。请先在面板中修好代理。' }
        $route = (& $wsl -d $name -u root --exec ip -j route | ConvertFrom-Json) | Where-Object dst -eq 'default' | Select-Object -First 1
        Invoke-Guest (@('/usr/local/sbin/claude-workspace', 'admin', $route.gateway, '/bin/bash', "$stage/work/linux/bootstrap.sh", '--packages-only') + $add) '下载新组件失败。'
    }
    Invoke-Guest (@('/usr/bin/python3', "$stage/work/rebuild/guest/deploy.py", 'install', '--adopt') + $add) '更新失败。旧文件的备份在 /var/backups/claude-wsl。'
}

$pasteOwned = $false
$pasteLock = $null
try {
    # Only the Windows clipboard listener owns this session mutex. Independent
    # Linux test distributions can run setup concurrently.
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT -and
        !$CheckOnly -and !$Json -and !$ProxyOnly -and !$Adopt) {
        $pasteLock = [Threading.Mutex]::new($false, 'Local\ClaudeWSL-FilePaste')
        try { $pasteOwned = $pasteLock.WaitOne(0) }
        catch [Threading.AbandonedMutexException] { $pasteOwned = $true }
        if (!$pasteOwned) { throw '正在粘贴文件或维护环境，请稍后重试。' }
    }
    if ($ProxyOnly) { Install-Proxy; exit 0 }
    if ($Adopt) { Copy-OldSettings; exit 0 }
    if ($RemoveOld) {
        $RemoveOld = [IO.Path]::GetFullPath($RemoveOld)
        if ($RemoveOld.Length -gt 3) { $RemoveOld = $RemoveOld.TrimEnd('\') }
        Assert-OldFolder $RemoveOld
        $plan = Get-RemovalPlan $RemoveOld
        Assert-OldFolderUnused $RemoveOld $plan
        # Both versions share the one distribution. The settings of this version stay.
        if ($Uninstall) { Uninstall-Everything -KeepSettings:(Test-Path -LiteralPath (Join-Path $proxyDirectory 'exit.json')) }
        Remove-OldFolder $RemoveOld $plan
        exit 0
    }
    if ($Uninstall) { Uninstall-Everything; exit 0 }
    $checks = @(Get-Checks)
    if ($Json) { ConvertTo-Json -InputObject $checks -Compress; exit 0 }
    Write-Checks $checks
    if ($CheckOnly) { exit [int](@($checks | Where-Object { !$_.Ok -and !$_.Later }).Count -gt 0) }
    if ($checks | Where-Object { !$_.Ok -and !$_.Later }) { throw '请先解决标为“缺少”的项目。' }

    $null = New-Item -ItemType Directory -Force -Path $downloads
    $exists = (Get-Distributions) -contains $name
    # An interrupted reinstallation continues here instead of backing up an empty system.
    $resume = Get-PendingBackup
    if ($resume -and !$ExpectedIp) { $ExpectedIp = $resume.ip }
    $complete = $exists -and (Test-Installed)
    $remove = $Reinstall -and $exists -and !($resume -and $complete)
    $installed = $complete -and !$remove
    if (!$PSBoundParameters.ContainsKey('Components') -and !$Yes) {
        $list = Get-Content -LiteralPath (Join-Path $root 'work/rebuild/guest/components.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        Write-Host "`n可选组件："
        foreach ($item in $list.PSObject.Properties) { Write-Host ('  {0,-8} {1}' -f $item.Name, $item.Value.about) }
        $prompt = if ($installed) { '要新增的组件，逗号分隔，直接回车只更新' } else { '要安装的组件，逗号分隔，直接回车安装 gui' }
        $Components = (Read-Host $prompt).Replace('，', ',').Replace(' ', '')
    }
    if (!$Components -and !$installed) { $Components = 'gui' }
    Install-Proxy
    if ($remove) { Remove-Distribution $complete $resume }
    if ($installed) { Update-Distribution } else { Install-Distribution }
    # The panel shows the installed components without starting the distribution.
    $selected = & $wsl -d $name -u root --exec /bin/cat /var/lib/claude-workstation-rebuild/components.json
    if ($LASTEXITCODE -eq 0) { [IO.File]::WriteAllText($record, ($selected -join '')) }
    if ($installed) { & $wsl -d $name -u root --exec /usr/local/sbin/claude-egress-guard remove }
    & $wsl --terminate $name | Out-Null
    if (Test-Path -LiteralPath $pending) {
        Restore-Personal (Get-Content -LiteralPath $pending -Raw | ConvertFrom-Json).archive
        Remove-Item -LiteralPath $pending
    }
    Install-FirewallRule
    if (!(Connect-Workspace)) {
        Write-Host "`n已安装，但还没有可用的代理。请在界面填写代理，点“保存并应用”，成功后点“重新安装应用”。" -ForegroundColor Yellow
        exit 0
    }
    Write-Phase '安装应用'
    & (Join-Path $PSScriptRoot 'Start-Claude-WSL.ps1') -Mode InstallApps
    if ($LASTEXITCODE -ne 0) { throw '有应用没有装完，其他部分已经装好。请稍后在界面点“重新安装应用”。' }
    Write-Host "`n全部完成。可以启动 Claude Code 了。" -ForegroundColor Green
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
} finally {
    if ($pasteOwned) { $pasteLock.ReleaseMutex() }
    if ($pasteLock) { $pasteLock.Dispose() }
}
