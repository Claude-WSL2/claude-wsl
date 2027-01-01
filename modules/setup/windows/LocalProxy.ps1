# The local mihomo program and its firewall rule. Nothing here downloads.
# Dot-sourced by outputs/Setup.ps1. Uses its paths.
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
