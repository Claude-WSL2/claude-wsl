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
    # Inspect ZIP metadata before extraction. Windows PowerShell 5.1 can also
    # produce ZIP names with backslashes. Never pass raw names to the filesystem.
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $source = Join-Path $work 'new'
    $files = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $paths = @{}
    $explicit = @{}
    $zip = [IO.Compression.ZipFile]::OpenRead($archive)
    try {
        $prefix = $null
        foreach ($entry in $zip.Entries) {
            $path = $entry.FullName.Replace('\','/')
            $directory = $path.EndsWith('/')
            $mode = ($entry.ExternalAttributes -shr 16) -band 0xf000
            # Unix type (if supplied), DOS volume/device/reparse and directory bits.
            if (($entry.ExternalAttributes -band 0x448) -or
                ($directory -and ($entry.Length -or $mode -notin 0,0x4000)) -or
                (!$directory -and (($entry.ExternalAttributes -band 16) -or $mode -notin 0,0x8000))) {
                throw "更新包包含链接或异常条目：$path"
            }
            if ($directory) { $path = $path.Substring(0, $path.Length - 1) }
            $parts = $path.Split('/')
            if (!$prefix) { $prefix = $parts[0] }
            if ($parts[0] -cne $prefix -or (!$directory -and $parts.Length -lt 2) -or $explicit.ContainsKey($path)) {
                throw "更新包根目录或重复路径异常：$path"
            }
            $explicit[$path] = $true
            $key = ''
            foreach ($part in $parts) {
                if ($part -cnotmatch '\A[A-Za-z0-9_.+-]+\z' -or $part.EndsWith('.') -or
                    $part -match '^(con|prn|aux|nul|com[0-9]|lpt[0-9])(?:\.|$)') {
                    throw "更新包路径不安全：$path"
                }
                $key += $part
                $kind = if ($directory -or $key -cne $path) { "$key/" } else { $key }
                if ($paths.ContainsKey($key) -and $paths[$key] -cne $kind) { throw "更新包路径冲突：$path" }
                $paths[$key] = $kind
                $key += '/'
            }
            if ($directory) { continue }
            $name = $path.Substring($prefix.Length + 1)
            [void]$files.Add($name)
            $dest = Join-Path $source $name
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dest))
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $dest)
            if ([IO.FileInfo]::new($dest).Length -ne $entry.Length) { throw "更新包文件不完整：$name" }
        }
    } finally { $zip.Dispose() }
    # Everything is complete before the first file is replaced.
    $required = 'Claude-WSL.cmd','panel/server.cjs','outputs/Setup.ps1','version.txt'
    foreach ($name in $required) {
        if (!(Test-Path -LiteralPath (Join-Path $source $name) -PathType Leaf)) { throw "下载的新版不完整，程序没有改动。缺少 $name" }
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
    # Exact two-way comparison. An untrusted list cannot grant itself write
    # access to private state. Keep runtime limited to its shipped code.
    $listed = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $note = '\Apanel/updates/\d{4}-\d\d-\d\d-(?:[01]\d|2[0-3])[0-5]\d[0-5]\d-[a-z0-9]+(?:-[a-z0-9]+)*\.json\z'
    $runtimeFiles = 'runtime/clash-groups.cjs','runtime/prepare-proxy.cjs','runtime/subscription.cjs',
        'runtime/vendor/js-yaml.LICENSE','runtime/vendor/js-yaml.min.js'
    $programPath = '\A(?:(?:outputs|panel|work/linux|work/rebuild)/.+|Claude-WSL\.cmd|LICENSE|README\.md|version\.txt|\.gitignore|\.gitattributes)\z'
    # apps and access are namespaces. A module itself can be named tests.
    $modulePrefix = '\A(?:modules/(?:(?:apps|access)/|(?!apps/|access/))|shared/)'
    $moduleRoot = $modulePrefix + '[^/]+/'
    foreach ($name in $program) {
        if (!$listed.Add($name)) { $issues += "程序清单重复：$name" }
        if (!$files.Contains($name)) { $issues += "更新包缺少文件：$name" }
        if ($name -cmatch $moduleRoot) {
            if ($name -match ($moduleRoot + '(?:README\.md\z|tests/)')) { $issues += "程序清单包含开发文件：$name" }
        } elseif (($name -cnotin $runtimeFiles -and $name -cnotmatch $programPath) -or $name -match '^panel/updates/') { $issues += "程序清单路径不允许：$name" }
    }
    foreach ($name in $files) {
        if (!$listed.Contains($name) -and $name -cnotmatch $note) { $issues += "程序清单缺少 $name" }
    }
    foreach ($name in $required + @('outputs/program-files.list','outputs/Update-Project.ps1','work/rebuild/guest/files.json')) {
        if (!$listed.Contains($name)) { $issues += "程序清单缺少 $name" }
    }
    # A source can disappear from both the ZIP and program list together.
    # Resolve only portable bare names and direct linux children, never package code.
    $leaf = '[A-Za-z0-9_.+-]+\z'
    $linuxSource = $modulePrefix + '[a-z0-9]+(?:-[a-z0-9]+)*/linux/' + $leaf
    foreach ($row in $manifest) {
        $name = $row.source
        if ($name -isnot [string] -or 'source' -cnotin $row.PSObject.Properties.Name) {
            $issues += 'work/rebuild/guest/files.json 缺少有效的 source'
            continue
        }
        if ($name -cmatch ('\A' + $leaf)) {
            $name = "work/linux/$name"
        } elseif ($name -cnotmatch $linuxSource) {
            $issues += "安装清单来源不允许：$name"
            continue
        }
        if (!$listed.Contains($name) -or !$files.Contains($name)) { $issues += "安装清单缺少来源文件：$name" }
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
    # Check every existing destination component before the first replacement.
    $checked = @{}
    function Assert-UpdateTarget([string]$Path, [bool]$Directory) {
        if ($checked.ContainsKey($Path)) { return }
        $parent = [IO.Path]::GetDirectoryName($Path)
        if ($parent) { Assert-UpdateTarget $parent $true }
        $checked[$Path] = $true
        try { $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop }
        catch [Management.Automation.ItemNotFoundException] { return }
        if ($item.LinkType -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
            $item.PSIsContainer -ne $Directory) { throw "更新目标不是普通文件或目录：$Path" }
    }
    $Root = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Root)
    foreach ($name in $files) { Assert-UpdateTarget (Join-Path $Root $name) $false }
    # The version comes last, so an interrupted update is offered again.
    foreach ($name in ($files | Sort-Object { $_ -ceq 'version.txt' })) {
        $target = Join-Path $Root $name
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
        Copy-Item -LiteralPath (Join-Path $source $name) -Destination $target -Force
    }
    Write-Output "已更新 $($files.Count) 个文件。"
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    exit 1
} finally { if ($work) { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue } }
