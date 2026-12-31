param([switch]$Check,[switch]$Interactive,[switch]$NoTray,[switch]$NoNotify,[switch]$NoAttention,[switch]$NoPaste,[switch]$NoDrop,[switch]$NoWake,[switch]$Xim)
$ErrorActionPreference='Stop'
trap {
    if ($Interactive) {
        Add-Type -AssemblyName System.Windows.Forms
        [void][Windows.Forms.MessageBox]::Show('体验版未能继续运行。请检查原面板固定出口、Linux 环境版本和 Claude 窗口状态。可在终端运行 Preview.cmd -Check 检查。','Claude-WSL')
        exit 1
    }
    break
}
function Get-PreviewGateway($query,$output) {
    if (!$query.WaitForExit(12000)) { $query.Kill(); throw '固定出口检查超时。' }
    if ($query.ExitCode -ne 0) {throw '无法核验固定出口。'}
    $raw=$output.GetAwaiter().GetResult()
    $state=$raw | ConvertFrom-Json
    $age=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()/1000-$state.verified_at
    $good=@($state.probes | Where-Object {$_.ok -and $_.ip -eq $state.expected_ip} | Select-Object -ExpandProperty endpoint -Unique)
    $bad=@($state.probes | Where-Object {$_.ip -and $_.ip -ne $state.expected_ip})
    if (!$state.open -or !$state.monitor_alive -or $state.reason -ne 'verified' -or !$state.expected_ip -or
        $good.Count -lt 2 -or $bad.Count -or $age -lt 0 -or $age -ge 12 -or $state.kernel_lease -notmatch 'expires') {
        throw '固定出口尚未通过核验。请在原面板恢复网络后再试。'
    }
    return ([ipaddress]$state.gateway).ToString()
}

# Compatibility entry. Never bypass the standard guarded launcher.
if ($Check) {
    $env:WSL_UTF8='1'
    if (@(& wsl.exe --list --running --quiet) -notcontains 'Claude-WSL') {throw '请先启动隔离工作区。'}
    $info=[Diagnostics.ProcessStartInfo]::new((Join-Path ([Environment]::SystemDirectory) 'wsl.exe'),'-d Claude-WSL -u root --cd / --exec /usr/local/sbin/claude-egress-guard status')
    $info.UseShellExecute=$false
    $info.CreateNoWindow=$true
    $info.RedirectStandardOutput=$true
    $info.StandardOutputEncoding=[Text.Encoding]::UTF8
    $query=[Diagnostics.Process]::Start($info)
    try { $null=Get-PreviewGateway $query ($query.StandardOutput.ReadToEndAsync()) }
    finally { $query.Dispose() }
    . (Join-Path $PSScriptRoot 'Clipboard-Files.ps1')
    Initialize-FileHost -DesktopDrop -NativeDialogs -DesktopShell
    & wsl.exe -d Claude-WSL -u claude --exec /usr/bin/test -r /usr/local/libexec/preview-notify.py
    if ($LASTEXITCODE) { Write-Warning '请更新 Linux 环境以启用回复提醒。' }
    Write-Output '固定出口与 Windows 桌面组件检查通过。'
    exit 0
}
if ($NoTray) { $env:CLAUDE_NO_DESKTOP_TRAY='1' }
if ($NoNotify) { $env:CLAUDE_NO_DESKTOP_NOTIFY='1' }
if ($NoAttention) { $env:CLAUDE_NO_DESKTOP_ATTENTION='1' }
if ($NoPaste) { $env:CLAUDE_NO_FILE_PASTE='1' }
if ($NoDrop) { $env:CLAUDE_NO_DESKTOP_DROP='1' }
if ($NoWake) { $env:CLAUDE_NO_DESKTOP_WAKE='1' }
if ($Xim) { $env:CLAUDE_DESKTOP_XIM='1' }
& (Join-Path $PSScriptRoot 'Start-App.ps1') desktop
exit $LASTEXITCODE
