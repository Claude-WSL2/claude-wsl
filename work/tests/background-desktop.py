"""Windows entry point. Local Windows network and isolated Linux networking stay separate."""
import argparse
import base64
import ipaddress
import json
import os
from pathlib import Path
import re
import runpy
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[2]
GATEWAY = runpy.run_path(str(Path(__file__).with_name('desktop-gateway.py')))
GUEST = ('tests/background-desktop.py', 'tests/desktop-gateway.py', 'tests/test-xfce-desktop.py',
         'tests/test-xfce-background.py', 'tests/test-xfce-file-paste.py',
         'tests/test-clipboard-files.py', 'linux/claude-clipboard-files',
         'linux/claude-desktop-drop', 'linux/claude-clipboard-target',
         'linux/claude-clipboard-bridge', 'linux/claude-native-dialogs')
MANUAL = ['资源管理器、浏览器、微信和 QQ 的真实跨窗口拖动',
          'Windows 多屏实际命中、遮挡、光标反馈和系统对话框外观',
          '任意用户文件、其他附件类型和宿主剪贴板互通']

# WSL automount is disabled. Stream only test sources and synthetic samples to a
# temporary directory as the unprivileged guest. Never copy the checkout or runtime.
UNPACK_HEADER = """
import base64, json, os, pathlib, runpy, sys, tempfile
if os.geteuid() == 0: sys.exit(1)
with tempfile.TemporaryDirectory(prefix='cw-bg-', dir='/tmp') as tmp:
    os.chdir(tmp)
    os.environ['HOME'] = tmp
    for key in ('DISPLAY', 'WAYLAND_DISPLAY', 'XAUTHORITY', 'DBUS_SESSION_BUS_ADDRESS', 'XDG_RUNTIME_DIR'):
        os.environ.pop(key, None)
    # Credential envelope stays in memory and is never extracted with the source bundle.
    auth = json.loads(sys.stdin.buffer.readline()) if sys.argv[1] == 'live' else None
    for name, data in json.load(sys.stdin.buffer).items():
        path = pathlib.Path(name)
        if path.is_absolute() or '..' in path.parts: sys.exit(1)
        path.parent.mkdir(exist_ok=True, parents=True)
        path.write_bytes(base64.b64decode(data, validate=True))
"""
UNPACK = UNPACK_HEADER + """
    runpy.run_path('work/tests/test-xfce-background.py', init_globals={'AUTH': auth}, run_name='__main__')
"""


class Unavailable(Exception):
    pass


def run(args, data=b'', timeout=30):
    result = subprocess.run(args, input=data, capture_output=True, timeout=timeout,
                            creationflags=subprocess.CREATE_NO_WINDOW,
                            env=dict(os.environ, WSL_UTF8='1'))
    if result.returncode:
        # Avoid forwarding arbitrary application output, profile names or egress details.
        missing = re.search(rb'(?m)^CW_UNAVAILABLE ([a-zA-Z0-9/ -]+)\r?$', result.stdout)
        if missing:
            raise Unavailable('缺少组件 ' + missing[1].decode('ascii'))
        status = re.search(rb'(?m)^CW_GATEWAY_HTTP (\d{3})\r?$', result.stdout)
        if status:
            code = status[1].decode('ascii')
            hint = '，请核对权限或运行 --configure-gateway' if code in ('401', '403') else ''
            raise Unavailable('Gateway 返回 HTTP ' + code + hint)
        ui = re.search(rb'(?m)^CW_WIN_STEP (ready|prepare|send|reply) (\d+)\r?$', result.stdout)
        if ui:
            raise Unavailable('独立窗口控件未就绪，步骤 ' + ui[1].decode() + ' (' + ui[2].decode() + ')')
        for marker, reason in ((b'CW_PROFILE_BUSY', '专用配置正被另一次测试使用'),
                               (b'CW_CREDENTIALS', '请核对 Windows Gateway 及 --configure-gateway 配置'),
                               (b'CW_CHAT_FAILED', '已尝试提交，未确认聊天回复，不自动重发'),
                               (b'CW_CHAT_MISSING', '未收到含本轮测试文字与原始 PNG 的请求，未转发聊天'),
                               (b'CW_NO_PROBE', '未确认客户端的单次 Gateway 连接探测，禁止自动重发'),
                               (b'CW_NO_MODELS', '网关没有返回可识别的 Claude 模型'),
                               (b'CW_NOT_CONNECTED', 'Linux 客户端没有读取 Gateway 模型列表')):
            if marker in result.stdout.splitlines():
                raise Unavailable(reason)
        frames = re.findall(rb'/(test-[a-z-]+\.py|claude-[a-z-]+)", line (\d+), in (\w+)', result.stderr)
        location = ' / '.join('%s:%s %s' % tuple(t.decode('ascii') for t in frame)
                              for frame in frames[:3])
        raise RuntimeError('子进程退出码 %d %s' % (result.returncode, location))
    return result.stdout


def ps(*args):
    powershell = Path(os.environ['SystemRoot']) / 'System32/WindowsPowerShell/v1.0/powershell.exe'
    return run([powershell, '-NoProfile', '-NonInteractive', '-STA', *args])


def windows_exe():
    output = ps('-Command', r"""
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$package = Get-AppxPackage -Name Claude | Where-Object PackageFamilyName -eq 'Claude_pzs8sxrjxfjjc'
if ($package) { Write-Output (Join-Path $package.InstallLocation 'app\Claude.exe') }
""")
    exe = Path(output.decode('utf-8-sig').strip())
    if not exe.is_absolute() or not exe.is_file():
        raise Unavailable('没有找到 Windows Claude MSIX 客户端')
    return str(exe)


def windows_client(mode):
    import importlib.util
    if not importlib.util.find_spec('win32service'):
        raise Unavailable('Windows 测试需要当前 Python 安装 pywin32')
    result = run([sys.executable, '-B', Path(__file__).resolve(), '--private-worker', mode], timeout=185)
    if b'CW_READY windows' not in result.splitlines() or (mode == 'chat' and b'CW_CHAT' not in result.splitlines()):
        raise RuntimeError('未确认 Windows 独立窗口完成测试')


def ole():
    output = ps('-File',
                ROOT / 'work/tests/Test-ClipboardFiles.ps1', '-ExportBackgroundSample')
    sample, = [line[11:] for line in output.splitlines() if line.startswith(b'OLE_SAMPLE ')]
    if b'File paste checks passed.' not in output or set(json.loads(sample)) != {'text', 'wire', 'html'}:
        raise ValueError('OLE 样本不完整')
    return sample


def bundle(sample):
    paths = ['work/' + name for name in GUEST] + ['outputs/Manage-Projects.ps1']
    payload = {name: base64.b64encode((ROOT / name).read_bytes()).decode() for name in paths}
    payload['sample.json'] = base64.b64encode(sample).decode()
    return json.dumps(payload).encode('ascii')


def wsl(*args, data=b'', timeout=20):
    return run(['wsl.exe', '-d', 'Claude-WSL', '-u', 'root', '--cd', '/', '--exec', *args],
               data, timeout)


def verified():
    status = json.loads(wsl('/usr/local/sbin/claude-egress-guard', 'status'))
    expected = status.get('expected_ip')
    probes = status.get('probes', [])
    good = {p['endpoint'] for p in probes if p.get('ok') and p.get('ip') == expected}
    if not (status.get('open') is True and status.get('monitor_alive') is True
            and status.get('reason') == 'verified' and expected and len(good) >= 2
            and 0 <= time.time() - status.get('verified_at', 0) < 12
            and 'expires' in status.get('kernel_lease', '')
            and not any(p.get('ip') and p['ip'] != expected for p in probes)):
        raise Unavailable('固定出口未通过核验，禁止联网测试')
    return str(ipaddress.IPv4Address(status['gateway'])), str(ipaddress.IPv4Address(expected))


def guest(payload, live=False, send=False, chat=False):
    python = ['/usr/bin/python3', '-IB', '-c', UNPACK]
    if live:
        before = verified()
        try:
            auth = GATEWAY['credentials']()
        except (KeyError, TypeError, AttributeError, ValueError, OSError):
            raise Unavailable('请在 Windows Claude 选中 HTTPS Gateway，并检查 --configure-gateway 配置')
        try:
            output = wsl('/usr/local/sbin/claude-workspace', 'run', before[0], *python, 'live',
                         *(['--chat'] if chat else ['--send'] if send else []),
                         data=json.dumps(auth).encode() + b'\n' + payload, timeout=155)
        finally:
            if verified() != before:
                raise RuntimeError('测试期间固定出口或网关发生变化')
    else:
        output = wsl('/usr/bin/unshare', '--net', '/usr/sbin/runuser', '-u', 'claude', '--',
                     '/usr/bin/env', '-i', 'PATH=/usr/bin:/bin', 'LANG=C.UTF-8', *python, 'offline',
                     data=payload, timeout=100)
    if (b'CW_READY live' if live else b'CW_READY offline') not in output.splitlines():
        raise RuntimeError('缺少后台验证结果')
    if chat and b'CW_CHAT' not in output.splitlines():
        raise RuntimeError('未确认测试图片与聊天回复')
    if (send or chat) and b'CW_SENT' not in output.splitlines():
        raise RuntimeError('未确认收到测试消息回复')


def check(live, send=False, chat=False, target='both'):
    passed = []
    stage = 'Windows OLE'
    try:
        if sys.platform != 'win32':
            raise Unavailable('请在 Windows 的项目检出中运行')
        sample = ole()
        passed.append('Windows OLE 格式、批量传输、取消和 DPI 坐标')
        if target != 'windows':
            stage = 'Linux 独立桌面'
            distros = run(['wsl.exe', '--list', '--quiet', '--running']).replace(b'\0', b'')
            if b'Claude-WSL' not in distros.splitlines():
                raise Unavailable('Claude-WSL 未运行，未自动启动发行版')
            payload = bundle(sample)
            guest(payload)
            passed.append('断网独立桌面的 OLE 到 XDND 传输、悬停取消、私有 Ctrl+V、文件对话框协议和截图')
            configured = Path(os.getenv('LOCALAPPDATA', '.')) / 'Claude-WSL-Anode/account.sid'
            if live and not chat and configured.is_file():
                stage = 'Anode WSLg'
                runner = runpy.run_path(str(ROOT / 'work/tests/anode/runner.py'))
                try:
                    runner['run'](send=send, progress=passed.append)
                except runner['BG']['Unavailable'] as exc:
                    raise Unavailable(str(exc)) from None
            elif live:
                stage = 'Linux Claude Desktop'
                guest(payload, True, send, chat)
                passed.append('Linux 独立 Claude、真实模型列表、隔离命名空间及前后固定出口')
                if send or chat:
                    passed.append('Linux Claude 的 Gateway 连接探测')
                if chat:
                    passed.append('Linux 聊天框发送、PNG 内容一致、网关回复已交给客户端')
                else:
                    passed.append('Linux 拖放请求与取消')
        if live and target != 'linux':
            stage = 'Windows Claude Desktop'
            windows_client('chat' if chat else 'send' if send else 'live')
            passed.append('Windows 独立窗口站、专用配置、真实模型列表及本地网络')
            if send or chat:
                passed.append('Windows Claude 的 Gateway 连接探测')
            if chat:
                passed.append('Windows 聊天框发送、PNG 内容一致、聊天页收到回复')
        return 0, passed, ''
    except (FileNotFoundError, Unavailable) as exc:
        return 2, passed, stage + ' 无法后台验证，' + (str(exc) if isinstance(exc, Unavailable) else '缺少测试依赖')
    except (ImportError, OSError, ValueError, TypeError, KeyError, AttributeError, RuntimeError, subprocess.SubprocessError) as exc:
        return 1, passed, stage + ' 验证失败，' + (str(exc) if isinstance(exc, RuntimeError) else type(exc).__name__)


def main():
    parser = argparse.ArgumentParser(description='Claude Desktop 后台验证，无前台回退', allow_abbrev=False)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--live', action='store_true', help='用独立 Gateway 配置验证真实客户端')
    mode.add_argument('--send', action='store_true', help='每个选中客户端允许一次网关探测，可能计费')
    mode.add_argument('--chat', action='store_true', help='每端最多一次探测和一次带 PNG 的真实聊天，可能计费')
    parser.add_argument('--target', choices=['windows', 'linux', 'both'], default='both',
                        help='Windows 使用本机网络，Linux 只用隔离工作区和固定出口')
    mode.add_argument('--configure-gateway', action='store_true', help='在本机终端输入并加密保存专用测试 Key')
    parser.add_argument('--json', action='store_true', help='输出机器可读的验证结果')
    args = parser.parse_args()
    if args.configure_gateway:
        try:
            if sys.platform != 'win32' or args.json:
                raise ValueError()
            GATEWAY['credentials'](configure=True)
        except (OSError, AttributeError, KeyError, ValueError, TypeError, EOFError, KeyboardInterrupt):
            print('未完成配置。请在 Windows 交互终端运行，确认已选中支持的 HTTPS Gateway。')
            return 2
        print('专用测试 Key 已加密保存在当前 Windows 用户目录。未更改 Claude 设置。')
        return 0
    live = args.live or args.send or args.chat
    code, passed, reason = check(live, args.send, args.chat, args.target)
    manual = list(MANUAL)
    if not args.chat:
        manual.append('聊天框发送和 PNG 上传仅在 --chat 中验证')
    if args.live:
        manual.append('--live 阻止推理，客户端可能显示连接错误。使用 --send 允许每端一次可能计费的连接探测。')
    report = dict(status=['passed', 'failed', 'unavailable'][code], passed=passed, reason=reason,
                  manual=manual, live_requested=live, send_requested=args.send or args.chat,
                  chat_requested=args.chat, target=args.target)
    if args.json:
        print(json.dumps(report))
    else:
        for item in passed:
            print('[通过]', item)
        if reason:
            print('[停止]', reason)
        if not live:
            print('[未运行] 真实 Claude Desktop，可用 --live 单独启用')
        for item in manual:
            print('[未验证，需单独安排]', item)
    return code


# Windows-only worker. Import pywin32 only in the disposable process, never in WSL.
def object_name(handle):
    name = C.create_unicode_buffer(256)
    if not user.GetUserObjectInformationW(C.c_void_p(int(handle)), 2, name, C.sizeof(name), None):
        raise C.WinError(C.get_last_error())
    return name.value


class PrivateWindows:
    def __init__(self):
        # NULL selects the logon session's noninteractive station. Never use WinSta0.
        station = user.CreateWindowStationW(None, 0, 0x02000000, None)
        if not station or object_name(station).lower() == 'winsta0':
            raise RuntimeError('No private station')
        self.station = object_name(station)
        if not user.SetProcessWindowStation(C.c_void_p(station)):
            raise C.WinError(C.get_last_error())
        self.name = 'CWTest' + uuid.uuid4().hex
        self.desk = win32service.CreateDesktop(self.name, 0, win32con.GENERIC_ALL, None)
        self.desk.SetThreadDesktop()
        self.verify()
        self.job = win32job.CreateJobObject(None, self.name + '-job')
        kind = win32job.JobObjectExtendedLimitInformation
        info = win32job.QueryInformationJobObject(self.job, kind)
        info['BasicLimitInformation']['LimitFlags'] |= win32job.JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
        win32job.SetInformationJobObject(self.job, kind, info)

    def verify(self, hwnd=None):
        tid = win32api.GetCurrentThreadId()
        if hwnd:
            tid, pid = win32process.GetWindowThreadProcessId(hwnd)
            if pid != self.pid or hwnd not in self.desk.EnumDesktopWindows():
                raise RuntimeError('Unexpected window')
        if (self.station.lower() == 'winsta0' or
                object_name(win32service.GetProcessWindowStation()) != self.station or
                object_name(win32service.GetThreadDesktop(tid)) != self.name):
            raise RuntimeError('Unverified desktop')
        return tid

    def start(self, args, env, cwd, *, client=False):
        self.verify()
        startup = win32process.STARTUPINFO()
        startup.lpDesktop = self.station + '\\' + self.name
        process, thread, pid, _ = win32process.CreateProcess(
            args[0], subprocess.list2cmdline(args), None, None, False,
            win32con.CREATE_SUSPENDED | subprocess.CREATE_NO_WINDOW, env, str(cwd), startup)
        try:
            if client:
                win32job.AssignProcessToJobObject(self.job, process)
                self.pid = pid
            win32process.ResumeThread(thread)
        except BaseException:
            win32process.TerminateProcess(process, 1)
            raise
        return process

    def window(self, process, seen):
        until = time.monotonic() + 35
        while time.monotonic() < until and win32process.GetExitCodeProcess(process) == 259:
            if seen.is_set():
                for hwnd in self.desk.EnumDesktopWindows():
                    if (win32process.GetWindowThreadProcessId(hwnd)[1] == self.pid
                            and win32gui.GetClassName(hwnd) == 'Chrome_WidgetWin_1'
                            and win32gui.GetWindowLong(hwnd, -16) & win32con.WS_VISIBLE):
                        self.verify(hwnd)
                        return hwnd
            time.sleep(.2)
        raise RuntimeError('No private Claude window')

    def ui(self, step, hwnd, env, root):
        self.verify(hwnd)
        exe = Path(os.environ['SystemRoot']) / 'System32/WindowsPowerShell/v1.0/powershell.exe'
        child = self.start([str(exe), '-NoProfile', '-NonInteractive', '-STA', '-File',
                            str(ROOT / 'work/tests/Test-ClipboardFiles.ps1'), '-PrivateClaudeStep', step],
                           dict(env, CW_TARGET=str(int(hwnd)), CW_PID=str(self.pid), CW_DESKTOP=self.name), root)
        if win32event.WaitForSingleObject(child, 22000) != 0:
            win32process.TerminateProcess(child, 1)
            raise TimeoutError(step)
        code = win32process.GetExitCodeProcess(child)
        if code:
            print('CW_WIN_STEP', step, code, flush=True)
            raise RuntimeError('UI Automation')

    def attach(self, hwnd, sample):
        # The station has its own clipboard. Both UI threads are on our private desktop.
        # SetKeyboardState affects only the attached input queue. No physical input is sent.
        me = self.verify()
        tid = self.verify(hwnd)
        data = struct.pack('<IiiII', 20, 0, 0, 0, 1) + (str(sample) + '\0\0').encode('utf-16le')
        win32clipboard.OpenClipboard()
        try:
            win32clipboard.EmptyClipboard()
            for fmt in ('ExcludeClipboardContentFromMonitorProcessing', 'CanIncludeInClipboardHistory',
                        'CanUploadToCloudClipboard'):
                win32clipboard.SetClipboardData(win32clipboard.RegisterClipboardFormat(fmt), bytes(4))
            win32clipboard.SetClipboardData(win32con.CF_HDROP, data)
        finally:
            win32clipboard.CloseClipboard()
        if not user.AttachThreadInput(me, tid, True):
            raise C.WinError(C.get_last_error())
        try:
            self.verify(hwnd)
            user.SetFocus(C.c_void_p(int(hwnd)))
            state = (C.c_ubyte * 256)()
            state[17] = state[162] = 0x80
            if not user.SetKeyboardState(C.byref(state)):
                raise C.WinError(C.get_last_error())
            win32gui.PostMessage(hwnd, win32con.WM_KEYDOWN, ord('V'), 0x002F0001)
            time.sleep(.12)
            win32gui.PostMessage(hwnd, win32con.WM_KEYUP, ord('V'), 0xC02F0001)
            time.sleep(.6)
        finally:
            user.SetKeyboardState(C.byref((C.c_ubyte * 256)()))
            user.AttachThreadInput(me, tid, False)


def environment(root):
    env = {key: value for key, value in os.environ.items() if key.upper() in (
        'SYSTEMROOT', 'WINDIR', 'COMSPEC', 'PROGRAMFILES', 'PROGRAMFILES(X86)', 'PROGRAMDATA',
        'SYSTEMDRIVE', 'NUMBER_OF_PROCESSORS', 'PROCESSOR_ARCHITECTURE', 'USERNAME', 'COMPUTERNAME')}
    env['PATH'] = os.environ['SystemRoot'] + r'\System32;' + os.environ['SystemRoot']
    for key, name in (('LOCALAPPDATA', 'User/AppData/Local'), ('APPDATA', 'User/AppData/Roaming'),
                      ('USERPROFILE', 'User'), ('HOME', 'User'), ('TEMP', 'Temp'), ('TMP', 'Temp')):
        directory = root / name
        directory.mkdir(parents=True, exist_ok=True)
        if directory.resolve() != directory:
            raise ValueError('Unsafe test profile')
        env[key] = str(directory)
    return env


def run_windows(exe, mode):
    root = Path(os.environ['LOCALAPPDATA']).resolve() / 'Claude-WSL-Gateway-Tests/Private'
    env = environment(root)
    local = Path(env['LOCALAPPDATA'])
    with (root / 'session.lock').open('a+b') as lock, tempfile.TemporaryDirectory(dir=root) as tmp:
        try:
            msvcrt.locking(lock.fileno(), msvcrt.LK_NBLCK, 1)
        except OSError:
            print('CW_PROFILE_BUSY', flush=True)
            raise SystemExit(2)
        try:
            auth = GATEWAY['credentials']()
        except (KeyError, ValueError, TypeError, AttributeError, OSError):
            print('CW_CREDENTIALS', flush=True)
            raise SystemExit(2)
        station = PrivateWindows()
        body = GATEWAY['models'](auth, windows=True)
        chat = GATEWAY['Chat']() if mode == 'chat' else None
        marker = Path(tmp) / 'ready'
        with GATEWAY['catalog'](body, marker, None if mode == 'live' else auth,
                                windows=True, chat=chat) as (url, token, seen, sent):
            GATEWAY['configure'](local, url, token, Path(env['APPDATA']) / 'Claude')
            process = station.start([exe, '--user-data-dir=' + str(local / 'Claude'), '--no-first-run',
                                     '--force-renderer-accessibility', '--disable-gpu',
                                     '--disable-renderer-backgrounding', '--disable-backgrounding-occluded-windows',
                                     '--disable-features=CalculateNativeWinOcclusion'], env, root, client=True)
            try:
                hwnd = station.window(process, seen)
                station.ui('ready', hwnd, env, root)
                if mode != 'live' and not sent.wait(25):
                    print('CW_NO_PROBE', flush=True)
                    raise SystemExit(2)
                if chat:
                    sample = Path(tmp) / 'cw-upload.png'
                    sample.write_bytes(chat.image)
                    env['CW_PROMPT'] = chat.prompt
                    station.ui('prepare', hwnd, env, root)
                    station.attach(hwnd, sample)
                    station.ui('send', hwnd, env, root)
                    if not chat.done.wait(40):
                        print('CW_CHAT_FAILED' if chat.attempted.locked() else 'CW_CHAT_MISSING', flush=True)
                        raise SystemExit(2)
                    station.ui('reply', hwnd, env, root)
                    print('CW_CHAT', flush=True)
                print('CW_READY windows', flush=True)
            finally:
                win32job.TerminateJobObject(station.job, 0)
                win32event.WaitForSingleObject(process, 4000)


if __name__ == '__main__':
    if sys.platform == 'win32' and len(sys.argv) == 3 and sys.argv[1] == '--private-worker':
        # Never switch a long-lived process to another window station.
        if sys.argv[2] not in ('live', 'send', 'chat'):
            sys.exit(2)
        import ctypes as C
        import msvcrt
        import struct
        import tempfile
        import uuid
        import win32api
        import win32clipboard
        import win32con
        import win32event
        import win32gui
        import win32job
        import win32process
        import win32service
        user = C.WinDLL('user32', use_last_error=True)
        user.CreateWindowStationW.restype = C.c_void_p
        run_windows(windows_exe(), sys.argv[2])
    else:
        sys.exit(main())
