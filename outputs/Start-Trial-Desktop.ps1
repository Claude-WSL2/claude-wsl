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
function Initialize-TrialWindow {
    if (-not ('TrialWindow' -as [type])) {
        Add-Type -ReferencedAssemblies System.Windows.Forms,System.Drawing -TypeDefinition @"
using System;
using System.Diagnostics;
using System.Drawing;
using System.Text;
using System.Threading;
using System.Windows.Forms;
using System.Runtime.InteropServices;
public static class TrialWindow {
    delegate bool Callback(IntPtr hwnd, IntPtr arg);
    [DllImport("user32.dll")] static extern bool EnumWindows(Callback callback, IntPtr arg);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr w, StringBuilder text, int count);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr w);
    [DllImport("user32.dll")] static extern bool IsHungAppWindow(IntPtr w);
    [DllImport("user32.dll")] static extern bool ShowWindowAsync(IntPtr w, int command);
    [StructLayout(LayoutKind.Sequential)] struct Bounds { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr w, out Bounds rect);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr w);
    [DllImport("user32.dll")] static extern bool IsZoomed(IntPtr w);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr w, out int pid);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr w, uint msg, IntPtr command, IntPtr arg);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr w);
    [DllImport("user32.dll")] static extern bool FlashWindow(IntPtr w, bool invert);
    public static bool MatchesTitle(string title) {
        const string warning = "[WARN:COPY MODE] ";
        if (title.StartsWith(warning, StringComparison.Ordinal)) title = title.Substring(warning.Length);
        return title.StartsWith("Claude-WSL Desktop (Trial)", StringComparison.Ordinal);
    }
    static Rectangle WorkArea() {
        var point = (Environment.GetEnvironmentVariable("CLAUDE_TRIAL_POINT") ?? "").Split(',');
        int x, y;
        if (point.Length == 2 && Int32.TryParse(point[0], out x) && Int32.TryParse(point[1], out y))
            return Screen.FromPoint(new Point(x, y)).WorkingArea;
        return Screen.PrimaryScreen.WorkingArea;
    }
    public static string SizeFor(int width, int height) {
        return Math.Max(480, Math.Min(1440, width - 40)) + "x" + Math.Max(320, Math.Min(900, height - 88));
    }
    public static string InitialSize() {
        var area = WorkArea();
        return SizeFor(area.Width, area.Height);
    }
    public static bool Matches(string host, string title) {
        return (host == "msrdc" || host == "mstsc" || host == "wslg") &&
            MatchesTitle(title);
    }
    public static bool Reachable(Rectangle box, Rectangle area) {
        var part = Rectangle.Intersect(box, area);
        return part.Width >= Math.Min(240, box.Width) && part.Height >= Math.Min(120, box.Height)
            && box.Top >= area.Top - 10 && box.Top < area.Bottom - 32;
    }
    static bool Visible(Rectangle box) {
        if (box.Width <= 0 || box.Height <= 0) return false;
        foreach (var display in Screen.AllScreens)
            if (Reachable(box, display.WorkingArea)) return true;
        return false;
    }
    static Rectangle ReadBox(IntPtr w) {
        Bounds r;
        return GetWindowRect(w, out r) ? Rectangle.FromLTRB(r.Left, r.Top, r.Right, r.Bottom) : Rectangle.Empty;
    }
    public static bool Restore(bool initial) {
        bool found = false;
        EnumWindows(delegate(IntPtr w, IntPtr unused) {
            var title = new StringBuilder(512);
            GetWindowText(w, title, title.Capacity);
            string name = title.ToString();
            if (!MatchesTitle(name) || IsHungAppWindow(w)) return true;
            int pid;
            if (GetWindowThreadProcessId(w, out pid) == 0) return true;
            try {
                using (var process = Process.GetProcessById(pid))
                    if (!Matches(process.ProcessName.ToLowerInvariant(), name)) return true;
            } catch (ArgumentException) { return true; }
              catch (InvalidOperationException) { return true; }
              catch (System.ComponentModel.Win32Exception) { return true; }
            if (IsIconic(w) || !IsWindowVisible(w)) ShowWindowAsync(w, IsIconic(w) ? 9 : 5);
            for (int i = 0; i < 10 && (IsIconic(w) || !IsWindowVisible(w)); i++) Thread.Sleep(25);
            if (IsIconic(w) || !IsWindowVisible(w)) return true;
            var box = ReadBox(w);
            if (box.IsEmpty) return true;
            // Moving only the Windows RAIL surface leaves WSLg hit testing at
            // the old origin (microsoft/wslg#324). Let WSLg place new windows.
            if (!Visible(box)) {
                if (initial || IsZoomed(w)) return true;
                // Ask the client to maximize through its normal system menu.
                if (!PostMessage(w, 0x0112, new IntPtr(0xF030), IntPtr.Zero)) return true;
                for (int i = 0; i < 20 && !Visible(ReadBox(w)); i++) Thread.Sleep(25);
                if (!Visible(ReadBox(w))) return true;
            }
            if (!SetForegroundWindow(w)) FlashWindow(w, true);
            found = true;
            return false;
        }, IntPtr.Zero);
        return found;
    }
}
"@
    }
}

function Show-TrialWindow([switch]$Initial) {
    Initialize-TrialWindow
    return [TrialWindow]::Restore($Initial.IsPresent)
}

function Test-TrialWindowClose([string]$Stage, [int]$Code, [string]$Diagnostic) {
    # Xephyr has no WM_DELETE_WINDOW handler. Closing its mapped window
    # disconnects its X client with status 1. Keep the raw status in both logs.
    return $Stage -eq 'Run' -and $Code -eq 74 -and
        ($Diagnostic -split '\r?\n' -ccontains 'Xephyr exited unexpectedly after ready: exit code 1')
}

function Show-TrialMessage([string]$Text, [string]$Title = 'Claude-WSL', [string]$Buttons = 'OK', [string]$Icon = 'Information') {
    Add-Type -AssemblyName System.Windows.Forms
    # This launcher has no window. Without a topmost owner its messages can open behind others.
    $owner = New-Object Windows.Forms.Form -Property @{TopMost=$true}
    # "No" is the default wherever "Yes" closes something.
    $default = if ($Buttons -eq 'YesNo') { 'Button2' } else { 'Button1' }
    try { return [string][Windows.Forms.MessageBox]::Show([Windows.Forms.IWin32Window]$owner, $Text, $Title,
        [Windows.Forms.MessageBoxButtons]$Buttons, [Windows.Forms.MessageBoxIcon]$Icon, [Windows.Forms.MessageBoxDefaultButton]$default) }
    finally { $owner.Dispose() }
}

function Invoke-TrialWsl([string[]]$Arguments, [int]$Seconds = 15) {
    # After the computer slept, wsl.exe can stay silent for ever.
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = "$env:SystemRoot\System32\wsl.exe"
    $info.Arguments = $Arguments -join ' '
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.StandardOutputEncoding = [Text.Encoding]::UTF8
    $run = [Diagnostics.Process]::Start($info)
    try {
        $output = $run.StandardOutput.ReadToEndAsync()
        if (!$run.WaitForExit($Seconds * 1000)) { $run.Kill(); return [pscustomobject]@{Code=$null; Out=''} }
        return [pscustomobject]@{Code=$run.ExitCode; Out=$(if ($output.Wait(1000)) { $output.Result } else { '' })}
    } finally { $run.Dispose() }
}

function Get-TrialToken {
    $result = Invoke-TrialWsl @('-d','Claude-WSL','-u','claude','--exec','/usr/bin/timeout','2','/usr/bin/head','-c','34','/run/claude-workspace/input-method/trial-desktop/ready')
    $token = "$($result.Out)".Trim()
    if ($result.Code -eq 0 -and $token -cmatch '^[a-f0-9]{32}$') { return $token }
}

function Test-TrialStopped {
    # True only when WSL answers that the distribution does not run.
    $result = Invoke-TrialWsl @('--list','--running','--quiet')
    if (@($result.Out -split '\r?\n' | ForEach-Object { $_.Trim() }) -contains 'Claude-WSL') { return $false }
    if ($null -eq $result.Code -or $result.Code -eq 0) { return $result.Code -eq 0 }
    # This list can fail just because nothing runs. The full list tells that from a broken WSL.
    $result = Invoke-TrialWsl @('--list','--quiet')
    return $result.Code -eq 0 -and @($result.Out -split '\r?\n' | ForEach-Object { $_.Trim() }) -contains 'Claude-WSL'
}

function Close-TrialSession([string]$Token) {
    if ((Get-TrialToken) -ne $Token) { return $false }
    $result = Invoke-TrialWsl @('-d','Claude-WSL','-u','claude','--exec','/usr/bin/mkdir',"/run/claude-workspace/input-method/trial-desktop/close-$Token")
    if ($result.Code -ne 0) { throw '无法请求关闭 Xfce。' }
    for ($i=0; $i -lt 40; $i++) {
        Start-Sleep -Milliseconds 500
        if ((Get-TrialToken) -ne $Token) { return $true }
    }
    throw 'Xfce 仍在退出，请稍后重试。'
}

function Get-SpaceHint {
    $problem = Get-SpaceProblem $tightSpace
    if ($problem) { "`n`n$problem，也可能是这个原因。请先在 Windows 里清理，至少留出 5 GB。" }
}

# Windows can report a visible window that the user cannot see or use, for example after
# sleep. A second click soon after the first one is how that shows.
function Confirm-TrialReopen {
    if (!$trialStamp) { return $false }
    $age = $null
    if (Test-Path -LiteralPath $trialStamp) { $age = ([DateTime]::UtcNow - (Get-Item -LiteralPath $trialStamp).LastWriteTimeUtc).TotalSeconds }
    [IO.File]::WriteAllText($trialStamp, '')
    # Less than three seconds is a double click.
    if ($null -eq $age -or $age -lt 3 -or $age -gt 60) { return $false }
    $token = Get-TrialToken
    if (!$token) { return $false }
    $answer = Show-TrialMessage ("Xfce 窗口已经打开，刚才也切换到了最前面。能正常使用就选「否」。`n`n" +
        "如果只看到任务栏图标，或者窗口空白、点不动，选「是」关闭这个桌面并重新打开。桌面内未保存的工作可能丢失。`n`n" +
        "重新打开后还是这样，请在 Claude-WSL 界面点「全部停止」，再打开 Xfce。" + (Get-SpaceHint)) 'Claude-WSL' 'YesNo' 'Question'
    return $answer -eq 'Yes' -and (Close-TrialSession $token)
}

function Resolve-TrialSession {
    # Give a simultaneous first click time to map its window.
    for ($i=0; $i -lt 12; $i++) {
        if (Show-TrialWindow) { return (Confirm-TrialReopen) }
        Start-Sleep -Milliseconds 500
    }
    $token = Get-TrialToken
    if (!$token) {
        $null = Show-TrialMessage '桌面正在启动或退出，第一次打开可能需要一两分钟。如果一直没有窗口，请在 Claude-WSL 界面点「全部停止」，再打开 Xfce。'
        return $false
    }
    if (Show-TrialWindow) { return $false }
    $answer = Show-TrialMessage "Xfce 正在运行，但没有找到可用的窗口。是否关闭这个桌面并重新打开？`n`n桌面内未保存的工作可能丢失。选择「否」会保留当前会话。" 'Claude-WSL' 'YesNo' 'Warning'
    return $answer -eq 'Yes' -and (Close-TrialSession $token)
}

# What the user has to know from the error stream of a stage. PowerShell appends the
# position in the script, in the language of Windows.
function Get-StageReason([string]$Text) {
    $lines = foreach ($line in $Text -split '\r?\n') {
        if ($line -match '^\s*\+ |^\s*(At |所在位置|位於|位置 ).*:\d+|:\d+ (char|字符|字元):') { break }
        # WSL warns about a local proxy at every start. That is never the reason.
        if ($line.Trim() -and $line -notmatch '^\s*wsl: ') { $line.Trim() }
    }
    $reason = @($lines | Select-Object -Last 8) -join "`n"
    if ($reason.Length -gt 700) { $reason = $reason.Substring(0, 700) + '……' }
    return $reason
}

# The numbers come from claude-trial-desktop.
function Get-TrialFailure([int]$Code) {
    switch ($Code) {
        75 { return "Windows 里负责显示 Linux 窗口的组件（WSLg）没有运行，所以桌面打不开。`n`n1. 在 Claude-WSL 界面点「全部停止」，再打开 Xfce。`n2. 还是不行，就在 PowerShell 里运行 wsl --update，然后重启电脑。`n3. 如果你的 .wslconfig 里有 guiApplications=false，请删掉这一行。" }
        76 { return "Windows 里负责显示 Linux 窗口的组件（WSLg）没有响应，所以桌面打不开。`n`n1. 在 Claude-WSL 界面点「全部停止」，再打开 Xfce。`n2. 还是不行，就重启电脑。" }
        77 { return "Windows 里负责显示 Linux 窗口的组件（WSLg）中途退出了，Xfce 随之关闭。请重新打开 Xfce。`n`n如果反复出现，请在 PowerShell 里运行 wsl --update，然后重启电脑。" }
        78 { return 'Xfce 桌面没有装完整。请在 Claude-WSL 界面勾选「Xfce 桌面」，重新安装这个组件。' }
        79 { return '另一个桌面正在运行，例如远程桌面。请先保存工作并关闭它，再打开 Xfce。' }
        80 { return Get-ReadOnlyMessage }
    }
}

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
