# The dedicated mihomo process: generate its configuration, replace it safely and stop it.
# Dot-sourced by outputs/Start-Claude-WSL.ps1, which supplies $taskRuntime and $taskUtf8 and holds the lock.
# Sets $taskWarmUp when a started proxy still has to find a working subscription node.
# Any failure closes the gate and stops the proxy. Remote access pins this file, so it must not load others.
$taskPrivate = Join-Path $taskRuntime 'proxy'
$taskExe = Join-Path $taskPrivate 'mihomo.exe'

# binding.json describes the generated configuration. Only this receipt describes a
# configuration that this launcher actually started and observed listening.
$taskConfig = Join-Path $taskPrivate 'config.yaml'
$taskAppliedFile = Join-Path $taskPrivate 'applied-config.json'

# Another folder can hold an older copy of this program whose proxy still runs. Its proxy is ours to replace.
function Test-ProxyPath([string]$Path) { $Path -eq $taskExe -or $Path -match '[\\/]runtime[\\/]proxy[\\/]mihomo\.exe$' }

function Get-ProxyListener([string]$Gateway) {
    $listeners = @(Get-NetTCPConnection -State Listen -LocalPort 17897 -ErrorAction SilentlyContinue)
    if ($listeners.Count -eq 0) { return }
    $owners = @($listeners.OwningProcess | Sort-Object -Unique)
    if ($owners.Count -ne 1) { throw '端口 17897 同时被多个程序占用。请重启电脑再试。' }
    $process = Get-Process -Id $owners[0]
    if (!(Test-ProxyPath $process.Path)) { throw "端口 17897 被其他程序占用（$($process.ProcessName)）。请关闭它再试。" }
    [pscustomobject]@{
        Process = $process
        CorrectAddress = ($listeners.Count -eq 1 -and $listeners[0].LocalAddress -eq $Gateway)
    }
}

function Stop-DedicatedProxy($Process) {
    if ($Process -and -not $Process.HasExited) {
        if (!(Test-ProxyPath $Process.Path)) { throw '端口 17897 上的不是专用代理，没有关闭它。' }
        Stop-Process -InputObject $Process -ErrorAction Stop
        if (-not $Process.WaitForExit(5000)) { throw '专用代理没有停下来。请重启电脑再试。' }
    }
}

function Open-ProxyLock {
    $lockFile = Join-Path $taskPrivate 'launcher.lock'
    $wait = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        try { return [IO.File]::Open($lockFile, 'OpenOrCreate', 'ReadWrite', 'None') }
        catch [IO.IOException] {
            if (($_.Exception.GetBaseException().HResult -band 0xffff) -ne 32 -or $wait.Elapsed.TotalSeconds -ge 30) { throw }
            Start-Sleep -Milliseconds 100
        }
    }
}

function Initialize-DedicatedProxy([string]$Gateway, [string]$Source, [string]$Interface) {
    $process = $null
    # Before anything is closed or stopped: a new folder without settings cannot replace a working proxy.
    if (!(Test-Path -LiteralPath (Join-Path $taskPrivate 'exit.json'))) { throw '这个文件夹里还没有代理设置。请打开 Claude-WSL 界面填写；如果以前在别的文件夹用过，可以点“沿用旧版设置”。' }
    try {
        $listener = Get-ProxyListener $Gateway
        if ($listener) { $process = $listener.Process }
        $subscription = Get-Item -LiteralPath (Join-Path $taskPrivate 'subscription.json') -ErrorAction SilentlyContinue
        if ($subscription -and $subscription.LastWriteTimeUtc -lt [DateTime]::UtcNow.AddDays(-1)) {
            # Best effort: a failed update keeps yesterday's nodes.
            & node.exe (Join-Path $taskRuntime 'subscription.cjs')
        }
        & node.exe (Join-Path $taskRuntime 'prepare-proxy.cjs') $Gateway $Source $Interface | Out-Null
        if ($LASTEXITCODE -ne 0) { throw '代理设置不完整或不正确。请在 Claude-WSL 界面检查后点“保存并应用”。' }
        $hash = (Get-FileHash -LiteralPath $taskConfig -Algorithm SHA256).Hash
        if ($listener -and $listener.CorrectAddress) {
            $applied = $null
            if (Test-Path -LiteralPath $taskAppliedFile -PathType Leaf) {
                try { $applied = Get-Content -LiteralPath $taskAppliedFile -Raw | ConvertFrom-Json -ErrorAction Stop }
                catch { $applied = $null }
            }
            if ($applied -is [pscustomobject] -and $applied.configSha256 -eq $hash -and
                $applied.processId -eq $process.Id -and
                $applied.startTimeUtcTicks -ceq $process.StartTime.ToUniversalTime().Ticks.ToString([Globalization.CultureInfo]::InvariantCulture)) { return }
        }
        & $taskExe -t -d $taskPrivate -f $taskConfig | Out-Null
        if ($LASTEXITCODE -ne 0) { throw '代理程序不接受现在的设置。请在 Claude-WSL 界面检查节点和固定 IP。' }
        # The guard has verified the old proxy only. Close first, so that nothing uses the new one unverified.
        & wsl.exe -d Claude-WSL -u root --exec /usr/local/sbin/claude-egress-guard close proxy_restarted
        if ($LASTEXITCODE -ne 0) {
            # Without rules there is nothing to close. Loading them denies everything as well.
            & wsl.exe -d Claude-WSL -u root --exec /usr/local/sbin/claude-egress-guard boot $Gateway
            if ($LASTEXITCODE -ne 0) { throw '更换代理前无法断网，所以没有启动新代理。请重启电脑再试。' }
        }
        Stop-DedicatedProxy $process
        $process = Start-Process -FilePath $taskExe -ArgumentList @('-d',('"' + $taskPrivate + '"'),'-f',('"' + $taskConfig + '"')) `
            -WindowStyle Hidden -RedirectStandardOutput (Join-Path $taskPrivate 'stdout.log') `
            -RedirectStandardError (Join-Path $taskPrivate 'stderr.log') -PassThru
        $deadline = [Diagnostics.Stopwatch]::StartNew()
        do {
            if ($process.HasExited) { throw '代理程序一启动就退出了。请在 Claude-WSL 界面生成诊断报告。' }
            $listener = Get-ProxyListener $Gateway
            if ($listener) {
                if ($listener.Process.Id -ne $process.Id -or -not $listener.CorrectAddress) {
                    throw '端口 17897 被其他程序占用。请重启电脑再试。'
                }
                $receipt = @{configSha256=$hash; processId=$process.Id; startTimeUtcTicks=$process.StartTime.ToUniversalTime().Ticks.ToString([Globalization.CultureInfo]::InvariantCulture)}
                $temp = $taskAppliedFile + '.new'
                [IO.File]::WriteAllText($temp, ($receipt | ConvertTo-Json -Compress), $taskUtf8)
                if ([IO.File]::Exists($taskAppliedFile)) {
                    [IO.File]::Replace($temp, $taskAppliedFile, [NullString]::Value)
                } else {
                    [IO.File]::Move($temp, $taskAppliedFile)
                }
                if ($subscription) { $script:taskWarmUp = $true }
                return
            }
            Start-Sleep -Milliseconds 100
        } while ($deadline.Elapsed.TotalSeconds -lt 5)
        throw '代理程序没有按时启动。请再试一次。'
    } catch {
        try { & wsl.exe -d Claude-WSL -u root --exec /usr/local/sbin/claude-egress-guard close invalid_proxy_configuration }
        finally { Stop-DedicatedProxy $process }
        throw
    }
}
