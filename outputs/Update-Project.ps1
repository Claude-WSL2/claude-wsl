# Compare this copy with the published version, or replace its files with that version.
# Settings, passwords and downloads live in runtime/ under names that no archive contains.
param([Parameter(Mandatory)][ValidateSet('Check','Apply')][string]$Action, [string]$Sha,
    [string]$Repository = 'Claude-WSL2/claude-wsl', [string]$Root)
$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSEdition -eq 'Desktop') {
    # A PS7 parent may expose an incompatible Archive module to PowerShell 5.1.
    $native = Join-Path $PSHOME 'Modules'
    $env:PSModulePath = (@($native) + @($env:PSModulePath -split ';' | Where-Object { $_ -and $_ -ne $native })) -join ';'
}
# Windows PowerShell does not know $PSScriptRoot yet while it reads the parameters.
if (!$Root) { $Root = Split-Path -Parent $PSScriptRoot }
$ProgressPreference = 'SilentlyContinue'
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)

# Bound both discovery and transfer. Drain both pipes while the process runs.
function Invoke-UpdateWsl([string]$Arguments, [IO.Stream]$Sink, [int]$Seconds, [string]$Source) {
    $child = New-Object Diagnostics.Process
    $child.StartInfo.FileName = $wsl
    $child.StartInfo.Arguments = $Arguments
    $child.StartInfo.UseShellExecute = $false
    $child.StartInfo.EnvironmentVariables['WSL_UTF8'] = '1'
    $child.StartInfo.CreateNoWindow = $true
    $child.StartInfo.RedirectStandardInput = $true
    $child.StartInfo.RedirectStandardOutput = $true
    $child.StartInfo.RedirectStandardError = $true
    try {
        # As in Native-Process.ps1, prevent .NET Framework from writing a
        # console preamble before we can access StandardInput.BaseStream.
        $previous = [Console]::InputEncoding
        try {
            [Console]::InputEncoding = New-Object Text.UTF8Encoding($false)
            $null = $child.Start()
        } finally { [Console]::InputEncoding = $previous }
        $null = $child.StandardError.ReadToEndAsync()
        $copy = $child.StandardOutput.BaseStream.CopyToAsync($Sink)
        # PowerShell 5.1 can inherit an OEM code page or a UTF-16 console.
        $stdin = $child.StandardInput.BaseStream
        if ($Source) {
            $bytes = [Text.Encoding]::UTF8.GetBytes($Source)
            if (!$stdin.WriteAsync($bytes, 0, $bytes.Length).Wait(3000)) { throw $retry }
        }
        $stdin.Close()
        if (!$child.WaitForExit($Seconds * 1000) -or $child.ExitCode -ne 0 -or !$copy.Wait(2000)) { throw $retry }
    } catch {
        try { if (!$child.HasExited) { $child.Kill(); $null = $child.WaitForExit(1000) } } catch {}
        throw $retry
    } finally { $child.Dispose() }
}

function Receive-UpdateFile([string]$Url, [string]$Destination, [int]$Seconds) {
    $wsl = Join-Path $env:SystemRoot 'System32\wsl.exe'
    $retry = '请启动 Claude-WSL，确认固定 IP 验证通过后重试。'
    # Listing running distributions does not boot a stopped guest.
    if (!(Test-Path -LiteralPath $wsl)) { throw $retry }
    $names = New-Object IO.MemoryStream
    try {
        Invoke-UpdateWsl '--list --running --quiet' $names 5
        $running = [Text.Encoding]::UTF8.GetString($names.ToArray()).Replace([string][char]0, '')
        if ($running -csplit '\r?\n' -cnotcontains 'Claude-WSL') { throw $retry }
    } finally { $names.Dispose() }

    # One guest process for both checks and the transfer. Never initialize a
    # workspace, renew the lease, or consult Windows proxy settings here.
    $guest = @'
import ipaddress, json, re, subprocess, sys, time
from pathlib import Path

def read(*args):
    return json.loads(subprocess.check_output(args, timeout=3))

def valid_lease(text, gateway):
    # nft omits the per-element timeout when it matches the set default.
    match = re.fullmatch(
        r'\s*table inet claude_egress\s*\{\s*set application_lease\s*\{\s*'
        r'type ipv4_addr\s+(?:flags timeout\s+)?(?:(timeout 12s)\s+)?'
        r'elements\s*=\s*\{\s*' + re.escape(gateway) +
        r'(?: (timeout 12s))? expires (?:(\d{1,2})s)?(?:(\d{1,3})ms)?\s*\}\s*\}\s*\}\s*',
        text, re.ASCII)
    if not match or not (match[1] or match[2]):
        return False
    seconds, millis = (int(part or 0) for part in match.group(3, 4))
    return 0 < seconds * 1000 + millis <= 12000

def verified():
    routes = read('/usr/sbin/ip', '-j', 'route')
    gateway = next(r['gateway'] for r in routes if r.get('dst') == 'default' and r.get('gateway'))
    gateway = str(ipaddress.IPv4Address(gateway))
    pin = str(ipaddress.IPv4Address(Path('/etc/claude-workspace/expected-egress-ip').read_text().strip()))
    relay = Path('/run/claude-workspace/gateway').read_text().strip()
    status = read('/usr/local/sbin/claude-egress-guard', 'status')
    probes = status['probes']
    sites = {'https://api.ipify.org', 'https://ipv4.icanhazip.com', 'https://checkip.amazonaws.com'}
    good = {p['endpoint'] for p in probes if p.get('endpoint') in sites and p.get('ok') is True and p.get('ip') == pin}
    if not (status['open'] is True and status['monitor_alive'] is True and status['reason'] == 'verified'
            and status['gateway'] == gateway == relay and status['expected_ip'] == pin
            and 0 <= time.time() - status['verified_at'] < 12 and len(good) >= 2
            and not any(p.get('ip') and p['ip'] != pin for p in probes)
            and valid_lease(status['kernel_lease'], gateway)):
        raise SystemExit(1)
    return gateway, pin

before = verified()
result = subprocess.run([
    '/usr/sbin/ip', 'netns', 'exec', 'claude-work', '/usr/sbin/runuser', '-u', 'claude', '--',
    '/usr/bin/env', '-i', '/usr/bin/curl', '-q', '--fail', '--silent', '--proto', '=https',
    '--proxy', 'http://127.0.0.1:3128', '--noproxy', '', '--max-time', sys.argv[2],
    '--user-agent', 'claude-wsl-setup', '--write-out', '%{stderr}%{http_code}', '--url', sys.argv[1]],
    stderr=subprocess.PIPE, timeout=int(sys.argv[2]) + 2)
# curl --fail accepts redirects. Never follow one or consume its response.
if verified() != before or result.returncode or result.stderr != b'200':
    raise SystemExit(1)
'@

    # Keep ZIP bytes out of PowerShell's text pipeline. Only consume the
    # temporary file after the guest confirms the second guard check.
    $file = [IO.File]::Create($Destination)
    try {
        Invoke-UpdateWsl "-d Claude-WSL -u root --exec /usr/bin/python3 -IB - $Url $Seconds" $file ($Seconds + 15) $guest
    } finally { $file.Dispose() }
}
$work = $null
try {
    if ($Repository -cnotmatch '\A[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+\z') { throw '仓库名称不正确。' }
    $work = Join-Path ([IO.Path]::GetTempPath()) ('claude-wsl-update-' + [Guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $work
    if ($Action -eq 'Check') {
        $info = Join-Path $work 'commit.json'
        Receive-UpdateFile "https://api.github.com/repos/$Repository/commits/main" $info 20
        $commit = [IO.File]::ReadAllText($info) | ConvertFrom-Json
        if ($commit.sha -cnotmatch '\A[0-9a-f]{40}\z') { throw '无法识别 GitHub 版本。' }
        # Windows PowerShell keeps the text, newer versions return a date.
        Write-Output ($commit.sha + ' ' + ([DateTime]$commit.commit.committer.date).ToUniversalTime().ToString('yyyy-MM-dd'))
        exit 0
    }
    if ($Sha -cnotmatch '\A[0-9a-f]{40}\z') { throw '版本号不正确。' }
    if (Test-Path -LiteralPath (Join-Path $Root '.git')) { throw '这份程序是用 Git 克隆的，请运行 git pull 更新。' }
    $archive = Join-Path $work 'new.zip'
    try { Receive-UpdateFile "https://codeload.github.com/$Repository/zip/$Sha" $archive 300 }
    catch { throw "下载新版失败，程序没有改动：$($_.Exception.Message)" }
    Expand-Archive -LiteralPath $archive -DestinationPath (Join-Path $work 'new')
    $source = (Get-ChildItem -LiteralPath (Join-Path $work 'new') -Directory | Select-Object -First 1).FullName
    # Everything is complete before the first file is replaced.
    foreach ($name in 'Claude-WSL.cmd', 'panel/server.cjs', 'outputs/Setup.ps1') {
        if (!(Test-Path -LiteralPath (Join-Path $source $name) -PathType Leaf)) { throw '下载的新版不完整，程序没有改动。' }
    }
    if (!([IO.File]::ReadAllText((Join-Path $source 'version.txt'))).StartsWith($Sha)) { throw '下载的版本与预期不符，程序没有改动。' }
    # Check the archive itself, never leftover files in the destination.
    $features = [ordered]@{
        '启动设置' = [ordered]@{
            'outputs/Launch.ps1' = 'Get-WorkspaceArguments'
            'panel/launch.cjs' = 'launch.json'
        }
        '剪贴板会话复用' = [ordered]@{
            'outputs/Clipboard-Bridge.cs' = 'CLAUDE_CLIPBOARD_MODE=attach-v1'
            'work/linux/claude-clipboard-bridge' = '--attach'
        }
        '窗口尺寸调整' = @{'outputs/Start-Trial-Desktop.ps1' = 'CLAUDE_TRIAL_SIZE'}
        '桌面图标管理' = @{'work/rebuild/guest/deploy.py' = 'prepare_desktop_icons'}
        'Xfce 会话保护' = [ordered]@{
            'work/linux/claude-trial-desktop' = 'xfce-status'
            'work/linux/claude-trial-session' = 'CLAUDE_XFCE_TRIAL'
            'work/linux/claude-browser' = 'CLAUDE_XFCE_TRIAL'
            'work/linux/claude-open-file' = 'CLAUDE_XFCE_TRIAL'
            'work/linux/claude-desktop-isolated' = 'CLAUDE_XFCE_TRIAL'
            'work/linux/claude-files' = 'CLAUDE_XFCE_TRIAL'
        }
        '文件粘贴' = [ordered]@{
            'outputs/Start-Claude-WSL.ps1' = 'Clipboard-Files.ps1'
            'outputs/Clipboard-Files.ps1' = 'Clipboard-Files.cs'
            'outputs/Clipboard-Files.cs' = 'claude-clipboard-files'
            'outputs/Desktop-Drop.cs' = 'class DesktopDrop'
            'outputs/Native-Dialogs.cs' = 'class NativeDialogs'
            'work/linux/claude-native-dialogs' = 'org.freedesktop.portal.FileChooser'
            'work/linux/claude-clipboard-files' = 'claude-desktop-drop'
        }
    }
    $issues = @()
    foreach ($feature in $features.Keys) {
        foreach ($name in $features[$feature].Keys) {
            $file = Join-Path $source $name
            if (!(Test-Path -LiteralPath $file -PathType Leaf)) {
                $issues += "$feature 缺少文件 $name"
            } elseif (![IO.File]::ReadAllText($file).Contains($features[$feature][$name])) {
                $issues += "$feature 不兼容（$name）"
            }
        }
    }
    foreach ($name in 'work/rebuild/guest/files.json','outputs/program-files.list') {
        if (!(Test-Path -LiteralPath (Join-Path $source $name) -PathType Leaf)) {
            $issues += "缺少安装清单 $name"
        }
    }
    $cancel = "已取消更新至 $($Sha.Substring(0,7))，现有版本保持不变。"
    if ($issues.Count) { throw "$cancel$($issues -join '；')。请等待兼容版本。" }
    try {
        $manifest = [IO.File]::ReadAllText((Join-Path $source 'work/rebuild/guest/files.json')) | ConvertFrom-Json
    } catch { throw "${cancel}无法解析安装清单 work/rebuild/guest/files.json。" }
    $program = [IO.File]::ReadAllLines((Join-Path $source 'outputs/program-files.list'))
    foreach ($name in 'outputs/Launch.ps1','panel/launch.cjs','outputs/Clipboard-Files.cs','outputs/Clipboard-Files.ps1','outputs/Desktop-Drop.cs','outputs/Native-Dialogs.cs') {
        if ($name -cnotin $program) { $issues += "程序清单缺少 $name" }
    }
    foreach ($name in 'workspace-launch','claude_launch.py','claude-clipboard-files','claude-clipboard-target','claude-clipboard-terminal','claude-desktop-drop','claude-native-dialogs',
            'claude-trial-desktop','claude-trial-session','claude-clipboard-bridge','claude_trial_launch.py',
            'claude-trial-app','claude-browser','claude-desktop-isolated','claude-open-file','claude-files',
            'claude-restore-icons','claude-restore-icons.desktop','icon-trial-terminal.desktop','icon-trial-files.desktop',
            'icon-trial-claude.desktop','icon-trial-firefox.desktop') {
        $rows = @($manifest | Where-Object { $_.source -ceq $name })
        if ($rows.Count -ne 1 -or "work/linux/$name" -cnotin $program -or
            !(Test-Path -LiteralPath (Join-Path $source "work/linux/$name") -PathType Leaf) -or
            ($name.StartsWith('icon-trial-') -and !$rows[0].path.StartsWith('/usr/local/share/claude-trial/defaults/'))) {
            $issues += "安装清单或文件不匹配（work/linux/$name）"
        }
    }
    if ($issues.Count) { throw "$cancel$($issues -join '；')。请等待兼容版本。" }
    # The version comes last, so an interrupted update is offered again.
    $files = @(Get-ChildItem -LiteralPath $source -Recurse -File -Force | Sort-Object { $_.Name -eq 'version.txt' })
    foreach ($file in $files) {
        $target = Join-Path $Root $file.FullName.Substring($source.Length + 1)
        $null = New-Item -ItemType Directory -Force -Path (Split-Path -Parent $target)
        Copy-Item -LiteralPath $file.FullName -Destination $target -Force
    }
    Write-Output "已更新 $($files.Count) 个文件。"
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
} finally { if ($work) { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue } }
