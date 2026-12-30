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
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$headers = @{'User-Agent'='claude-wsl-setup'}
$work = $null
try {
    if ($Action -eq 'Check') {
        $commit = Invoke-RestMethod -UseBasicParsing -TimeoutSec 20 -Headers $headers -Uri "https://api.github.com/repos/$Repository/commits/main"
        # Windows PowerShell keeps the text, newer versions return a date.
        Write-Output ($commit.sha + ' ' + ([DateTime]$commit.commit.committer.date).ToUniversalTime().ToString('yyyy-MM-dd'))
        exit 0
    }
    if ($Sha -cnotmatch '^[0-9a-f]{40}$') { throw '版本号不正确。' }
    if (Test-Path -LiteralPath (Join-Path $Root '.git')) { throw '这份程序是用 Git 克隆的，请运行 git pull 更新。' }
    $work = Join-Path ([IO.Path]::GetTempPath()) ('claude-wsl-update-' + [Guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $work
    $archive = Join-Path $work 'new.zip'
    try { Invoke-WebRequest -UseBasicParsing -TimeoutSec 300 -Headers $headers -Uri "https://codeload.github.com/$Repository/zip/$Sha" -OutFile $archive }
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
    $moduleRoot = '\A(?:modules/(?:(?:apps|access)/|(?!apps/|access/))|shared/)[a-z0-9]+(?:-[a-z0-9]+)*/'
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
    foreach ($row in $manifest) {
        $name = $row.source
        if ($name -isnot [string] -or 'source' -cnotin $row.PSObject.Properties.Name) {
            $issues += 'work/rebuild/guest/files.json 缺少有效的 source'
            continue
        }
        if ($name -cmatch ('\A' + $leaf)) {
            $name = "work/linux/$name"
        } elseif ($name -cnotmatch ($moduleRoot + 'linux/' + $leaf)) {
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
