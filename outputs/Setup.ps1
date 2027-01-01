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
. (Join-Path $PSScriptRoot '../modules/setup/windows/Checks.ps1')
. (Join-Path $PSScriptRoot '../modules/setup/windows/LocalProxy.ps1')
. (Join-Path $PSScriptRoot '../modules/setup/windows/Install.ps1')
. (Join-Path $PSScriptRoot '../modules/setup/windows/OldVersions.ps1')
. (Join-Path $PSScriptRoot '../modules/setup/windows/Backup.ps1')
. (Join-Path $PSScriptRoot '../modules/setup/windows/Uninstall.ps1')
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
function Test-ExitAddress([string]$Value) {
    $address = $null
    [Net.IPAddress]::TryParse($Value, [ref]$address) -and $address.AddressFamily -eq 'InterNetwork' -and $address.ToString() -eq $Value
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
