"""Exercise the panel and PowerShell launchers with a private, offline RAIL window fixture."""
import ctypes as C
import os
from pathlib import Path
import runpy
import shutil
import tempfile
import time
import uuid

import win32api
import win32con
import win32gui
import win32job
import win32process
import win32service

ROOT = Path(__file__).resolve().parents[2]
user = C.WinDLL('user32', use_last_error=True)
user.CreateWindowStationW.restype = C.c_void_p
PrivateWindows = runpy.run_path(str(Path(__file__).with_name('background-desktop.py')),
                               init_globals=globals())['PrivateWindows']


def exercise(folder, seat):
    out = folder / 'outputs'
    out.mkdir()
    for name in ('Start-App.ps1', 'Clipboard-Files.ps1', 'Clipboard-Files.cs', 'Native-Dialogs.cs', 'Preview-Shell.cs'):
        shutil.copyfile(ROOT / 'outputs' / name, out / name)
    # Only our Python process can stand in for the WSLg window owner on this desktop.
    drop = (ROOT / 'outputs/Desktop-Drop.cs').read_text(encoding='utf-8')
    drop = drop.replace('AppWindow(Shell.Owner(w),', 'AppWindow(Shell.Owner(w) == "python" ? "msrdc" : "",')
    drop = drop.replace('ClaudeWSL-Desktop-Starting', seat.name)
    # IsWindowVisible is always false on the noninteractive station.
    drop = drop.replace('if (!IsWindowVisible(w) || TextOf(w, true)',
                        'if ((Style(w, -16) & 0x10000000) == 0 || TextOf(w, true)')
    drop = drop.replace('static IntPtr FindApp()', '[DllImport("user32.dll", EntryPoint="GetWindowLongW")] '
                        'static extern int Style(IntPtr w, int i); static IntPtr FindApp()')
    (out / 'Desktop-Drop.cs').write_text(drop, encoding='utf-8')
    (out / 'Wslg-Pointer.ps1').write_text('function Get-LaunchPointerSize { 24 }')
    original = (ROOT / 'outputs/Start-Claude-WSL.ps1').read_text(encoding='utf-8-sig')
    start = original[:original.index('$taskLock = Open-ProxyLock')] + r"""
$taskGateway = '127.0.0.1'
function Invoke-FakeGuest {
    if ($args -contains 'ensure') {
        [IO.File]::AppendAllText("$PSScriptRoot\events", 'G')
        $global:LASTEXITCODE = [int][IO.File]::Exists("$PSScriptRoot\deny")
    } elseif ($args -contains '/usr/local/bin/claude-desktop' -and $args -contains 'run') {
        [IO.File]::WriteAllText("$PSScriptRoot\active", "$PID")
        [IO.File]::AppendAllText("$PSScriptRoot\events", 'R')
        while (![IO.File]::Exists("$PSScriptRoot\quit")) { Start-Sleep -Milliseconds 100 }
        $global:LASTEXITCODE = 0
    } else { throw 'Unexpected guest command' }
}
""" + original[original.index('$taskAction = switch'):]
    (out / 'Start-Claude-WSL.ps1').write_text(start.replace('& wsl.exe', '& Invoke-FakeGuest'), encoding='utf-8-sig')
    env = dict(os.environ, CLAUDE_NO_NATIVE_DIALOGS='1', CLAUDE_NO_FILE_PASTE='1', CLAUDE_NO_DESKTOP_TRAY='1')
    node = shutil.which('node.exe')
    panel = [node, '-e', "require(process.argv[1]).open(process.cwd(), 'desktop')", str(ROOT / 'panel/system.cjs')]
    ps = str(Path(os.environ['SystemRoot']) / 'System32/WindowsPowerShell/v1.0/powershell.exe')
    direct = [ps, '-NoProfile', '-File', str(out / 'Start-Claude-WSL.ps1'), '-Mode', 'Run',
              '-Command', '/usr/local/bin/claude-desktop']
    events = out / 'events'
    events.touch()

    def wait(condition):
        end = time.monotonic() + 25
        while time.monotonic() < end:
            seat.verify()
            win32gui.PumpWaitingMessages()
            for hwnd in seat.desk.EnumDesktopWindows():
                if (win32gui.GetWindowLong(hwnd, -16) & win32con.WS_VISIBLE
                        and win32gui.GetClassName(hwnd) in ('ConsoleWindowClass', '#32770')):
                    raise RuntimeError('Unexpected console or error dialog')
            if condition():
                return
            time.sleep(.05)
        raise TimeoutError((events.read_text(), jobs()))

    def finished(p):
        return win32process.GetExitCodeProcess(p) != 259

    def jobs():
        return win32job.QueryInformationJobObject(seat.job, win32job.JobObjectBasicAccountingInformation)['ActiveProcesses']

    cls = win32gui.WNDCLASS()
    cls.lpszClassName = 'RAIL_WINDOW'
    cls.lpfnWndProc = win32gui.DefWindowProc
    atom = win32gui.RegisterClass(cls)
    hwnd = win32gui.CreateWindow(atom, 'Claude (Claude-WSL)', win32con.WS_OVERLAPPEDWINDOW,
                                 0, 0, 640, 480, 0, 0, 0, None)
    (out / 'deny').touch()
    denied = seat.start(direct, env, folder, client=True)
    wait(lambda: finished(denied))
    assert win32process.GetExitCodeProcess(denied) != 0 and events.read_text() == 'G'
    (out / 'deny').unlink()
    first = seat.start(panel, env, folder, client=True)
    wait(lambda: finished(first) and events.read_text() == 'GGR')
    active = win32api.OpenProcess(win32con.PROCESS_QUERY_INFORMATION, False, int((out / 'active').read_text()))
    baseline = jobs()
    second = seat.start(panel, env, folder, client=True)
    wait(lambda: finished(second) and events.read_text() == 'GGRG' and jobs() == baseline)
    assert not finished(active)
    try:
        win32gui.ShowWindow(hwnd, win32con.SW_SHOWMINIMIZED)
        wait(lambda: win32gui.IsIconic(hwnd))
        assert win32gui.GetWindowLong(hwnd, -16) & win32con.WS_VISIBLE
        third = seat.start(panel, env, folder, client=True)
        wait(lambda: finished(third) and not win32gui.IsIconic(hwnd) and jobs() == baseline)
        assert not finished(active) and events.read_text() == 'GGRGG'
    finally:
        (out / 'quit').touch()
    wait(lambda: jobs() == 0)
    win32gui.DestroyWindow(hwnd)
    assert win32process.GetExitCodeProcess(active) == 0 and events.read_text() == 'GGRGG'
    print('Private desktop: guard rejection, hidden launch, double click, restore and exit passed')


if __name__ == '__main__':
    with tempfile.TemporaryDirectory(prefix='cw lifecycle ') as temp:
        seat = PrivateWindows()
        try:
            exercise(Path(temp), seat)
        finally:
            win32job.TerminateJobObject(seat.job, 1)
            time.sleep(.5)
