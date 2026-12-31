param([switch]$Detach)
if ($Detach) {
    $ErrorActionPreference = 'Stop'
    # As in Window.ps1, create the child without a console from the outset.
    $info = New-Object Diagnostics.ProcessStartInfo (Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'),
        ('-NoProfile -ExecutionPolicy Bypass -File "' + $PSCommandPath + '"')
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $null = [Diagnostics.Process]::Start($info)
    exit 0
}
# Prefer this engine's modules even when started from a PowerShell 7 terminal.
if ($PSVersionTable.PSEdition -eq 'Desktop') {
    $native = Join-Path $PSHOME 'Modules'
    $env:PSModulePath = (@($native) + @($env:PSModulePath -split ';' | Where-Object { $_ -and $_ -ne $native })) -join ';'
}
. (Join-Path $PSScriptRoot '../modules/xfce/windows/Trial-Session.ps1')
function Enter-TrialMutex([int]$Timeout) {
    try { return $desktopMutex.WaitOne($Timeout) }
    catch [Threading.AbandonedMutexException] { return $true }
}
. (Join-Path $PSScriptRoot 'Disk-Space.ps1')
$failureTitle = '桌面启动失败'
$trialStamp = Join-Path $PSScriptRoot 'trial-desktop-restored.txt'
$desktopMutex = [Threading.Mutex]::new($false, 'Local\ClaudeWSL-TrialDesktop-Launcher')
$desktopMutexOwned = $false
$env:WSL_UTF8 = '1'
$ErrorActionPreference='Stop'
$runId=(Get-Date -Format 'yyyyMMdd-HHmmss-fff')+'-'+$PID+'-'+[Guid]::NewGuid().ToString('N').Substring(0,8)
$launchLog=Join-Path $PSScriptRoot ('trial-desktop-launch-'+$runId+'.log')
try {
    $desktopMutexOwned = Enter-TrialMutex 0
    # Older launchers can leave a live window without a Windows mutex.
    if ($desktopMutexOwned) {
        $found = $false
        try { $found = Show-TrialWindow }
        catch { 'Window discovery unavailable.' | Add-Content -LiteralPath $launchLog -Encoding utf8 }
        # A window can outlast its desktop. Finding it again and again would never open a new one.
        if ($found -and (Get-TrialToken)) { if (!(Confirm-TrialReopen)) { exit 0 } }
        elseif ($found) { 'Found a window without a session.' | Add-Content -LiteralPath $launchLog -Encoding utf8 }
    } else {
        if (-not (Resolve-TrialSession)) { exit 0 }
        $desktopMutexOwned = Enter-TrialMutex 15000
        if (-not $desktopMutexOwned) { throw '上一个桌面启动器仍在退出，请稍后重试。' }
    }
    # A window that is already open was found above and stays usable.
    $space = Get-SpaceProblem
    if ($space) { throw (Get-SpaceMessage $space) }
    # Only the launcher that owns the session should replace the log pointer.
    $launchLog|Set-Content -LiteralPath (Join-Path $PSScriptRoot 'trial-desktop-last-log.txt') -Encoding utf8
    $launcher=Join-Path $PSScriptRoot 'Start-Claude-WSL.ps1'
    try {
        Initialize-TrialWindow
        $env:CLAUDE_TRIAL_SIZE = [TrialWindow]::InitialSize()
    } catch { 'Working area unavailable, using default size.' | Add-Content -LiteralPath $launchLog -Encoding utf8 }
    # Windows PowerShell 5.1 can turn native stderr into a terminating
    # error under *>> and Stop. Keep both pipes outside its error stream.
    function Invoke-DesktopStage([string]$Stage) {
        $info = New-Object Diagnostics.ProcessStartInfo
        $info.FileName = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
        $info.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $launcher + '" -Mode ' + $Stage
        if ($Stage -eq 'Run') { $info.Arguments += ' -Command /usr/local/bin/claude-trial-desktop' }
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $info.StandardOutputEncoding = [Text.Encoding]::UTF8
        $info.StandardErrorEncoding = [Text.Encoding]::UTF8
        "Starting $Stage" | Add-Content -LiteralPath $launchLog -Encoding utf8
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $child = [Diagnostics.Process]::Start($info)
        try {
            $stdout = $child.StandardOutput.ReadToEndAsync()
            $stderr = $child.StandardError.ReadToEndAsync()
            $script:stageErrors = ''
            if ($Stage -eq 'Run') {
                # WSLg may map the first window behind the panel, off-screen, late or not at all.
                $check = 60
                try {
                    while (!$child.WaitForExit(500)) {
                        if (Show-TrialWindow -Initial) {
                            $script:windowShown = $true
                            "Window visible in $($clock.ElapsedMilliseconds) ms" | Add-Content -LiteralPath $launchLog -Encoding utf8
                            break
                        }
                        if ($clock.Elapsed.TotalSeconds -lt $check) { continue }
                        $check += 15
                        if (!(Get-TrialToken) -or (Show-TrialWindow -Initial)) { continue }
                        'The desktop runs in Linux, but Windows shows no window.' | Add-Content -LiteralPath $launchLog -Encoding utf8
                        if ($script:wslRestarted) {
                            $null = Show-TrialMessage '重启 Claude-WSL 后，Windows 仍然没有显示 Xfce 的窗口。请保存工作并重启电脑。如果还是这样，请在 Claude-WSL 界面点「生成诊断报告」。' 'Claude-WSL' 'OK' 'Warning'
                        } elseif ((Show-TrialMessage ("Xfce 已经在 Linux 里启动，但 Windows 没有显示它的窗口。可能是负责显示的组件（WSLg）出了问题，电脑睡眠后较容易出现。$(Get-SpaceHint)`n`n" +
                            "是否重启 Claude-WSL，再打开一次？里面所有程序都会关闭，包括终端、浏览器和 Claude Code，请先保存工作。选择「否」会保留现状。") 'Claude-WSL' 'YesNo' 'Warning') -eq 'Yes') {
                            $script:wslRestarted = $true
                            $script:startAgain = (Invoke-DesktopStage Stop) -eq 0
                        }
                        break
                    }
                } catch { 'Window activation unavailable.' | Add-Content -LiteralPath $launchLog -Encoding utf8 }
            }
            if ($Stage -ne 'Run' -and !$child.WaitForExit(180000)) {
                "$Stage did not end." | Add-Content -LiteralPath $launchLog -Encoding utf8
                $child.Kill()
                throw 'WSL 三分钟没有响应，桌面没有启动。请重启电脑再试。'
            }
            $child.WaitForExit()
            if ($Stage -eq 'Init') { "Network check in $($clock.ElapsedMilliseconds) ms" | Add-Content -LiteralPath $launchLog -Encoding utf8 }
            # A background proxy can retain inherited pipe handles after Init exits.
            foreach ($stream in @($stderr, $stdout)) {
                if ($stream.Wait(1000)) {
                    if ($stream -eq $stderr) { $script:stageErrors = $stream.Result }
                    if ($stream.Result) { $stream.Result.Trim() | Add-Content -LiteralPath $launchLog -Encoding utf8 }
                } else {
                    'Output pipe still open after child exit.' | Add-Content -LiteralPath $launchLog -Encoding utf8
                }
            }
            "$Stage exit code $($child.ExitCode)" | Add-Content -LiteralPath $launchLog -Encoding utf8
            if ($stderr.IsCompleted -and (Test-TrialWindowClose $Stage $child.ExitCode $stderr.Result)) {
                'Xephyr window disconnected after ready. Closing without a dialog.' | Add-Content -LiteralPath $launchLog -Encoding utf8
                return 0
            }
            return $child.ExitCode
        } finally { $child.Dispose() }
    }
    $windowShown = $wslRestarted = $false
    do {
        $startAgain = $false
        # A transient IP-check timeout closes the existing guard. Retry through the
        # normal launcher, preserving the pinned-exit and isolation checks.
        for($attempt=1;$attempt -le 3;$attempt++){
            ('Network initialization attempt '+$attempt) | Add-Content -LiteralPath $launchLog -Encoding utf8
            $stageExit = Invoke-DesktopStage Init
            if($stageExit -eq 0){break}
            if($attempt -lt 3){Start-Sleep -Seconds 2}
        }
        if($stageExit -ne 0){
            $reason = Get-StageReason $stageErrors
            if (!$reason) { $reason = '没有读到原因，请看下面的记录。' }
            throw "联网检查没有通过，所以没有打开桌面。`n`n$reason"
        }
        # Read-only check: log degraded graphics without blocking a hidden launcher.
        try {
            & { $ErrorActionPreference = 'Continue'; & (Join-Path $PSScriptRoot 'Check-WSLg-Display.ps1') } *>&1 | Add-Content -LiteralPath $launchLog -Encoding utf8
        } catch {
            ('Display health check unavailable: '+$_.Exception.Message) | Add-Content -LiteralPath $launchLog -Encoding utf8
        }
        $stageExit = Invoke-DesktopStage Run
        # Linux can outlive its Windows launcher. Never treat this as remote mode.
        if ($stageExit -eq 73) {
            if (-not (Resolve-TrialSession)) { exit 0 }
            $stageExit = Invoke-DesktopStage Run
        }
    } while ($startAgain)
    if($stageExit -ne 0){
        # "Stop all" and "wsl --shutdown" close the desktop too. That is no failure.
        if ($windowShown -and (Test-TrialStopped)) {
            'Claude-WSL was stopped while the desktop was open.' | Add-Content -LiteralPath $launchLog -Encoding utf8
            exit 0
        }
        if ($stageExit -in 74, 77) { $failureTitle = 'Xfce 桌面运行中意外退出' }
        $reason = Get-TrialFailure $stageExit
        if (!$reason) { $reason = (Get-Content -LiteralPath $launchLog -Tail 12 -ErrorAction SilentlyContinue)-join [Environment]::NewLine }
        throw $reason
    }
} catch {
    $failureMessage=$_.Exception.Message
    # The drive can also have filled up since the check.
    $space = Get-SpaceProblem
    if ($space -and !$failureMessage.Contains($space)) { $failureMessage = "$space，这很可能就是原因。`n`n$spaceSteps`n`n$failureMessage" }
    $failureMessage | Add-Content -LiteralPath $launchLog -Encoding utf8 -ErrorAction SilentlyContinue
    $failureMessage | Set-Content -LiteralPath (Join-Path $PSScriptRoot 'trial-desktop-error.txt') -Encoding utf8 -ErrorAction SilentlyContinue
    try {
        $null = Show-TrialMessage "$failureMessage`n`n详细记录：$launchLog" "Claude-WSL $failureTitle" 'OK' 'Error'
    } catch {
        # Keep the original failure and log even if a dialog cannot be shown.
    }
    exit 1
} finally {
    if ($desktopMutexOwned) { $desktopMutex.ReleaseMutex() }
    $desktopMutex.Dispose()
}
