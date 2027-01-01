# What this computer has and lacks, for the command line and the control panel.
# Dot-sourced by outputs/Setup.ps1. Uses its paths and the other files of this module.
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
