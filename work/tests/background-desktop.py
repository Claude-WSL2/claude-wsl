"""Windows entry point. No interactive UI, host clipboard or direct network access."""
import argparse
import base64
import ipaddress
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[2]
GUEST = ('tests/background-desktop.py', 'tests/test-xfce-desktop.py',
         'tests/test-xfce-background.py', 'tests/test-xfce-file-paste.py',
         'tests/test-clipboard-files.py', 'linux/claude-clipboard-files',
         'linux/claude-desktop-drop', 'linux/claude-clipboard-target',
         'linux/claude-clipboard-bridge', 'linux/claude-native-dialogs')
MANUAL = ['资源管理器、浏览器、微信和 QQ 的真实跨窗口拖动',
          'Windows 多屏实际命中、遮挡、光标反馈和系统对话框外观',
          '已登录聊天区、真实附件上传和 Windows 系统剪贴板互通']

# WSL automount is disabled. Stream only test sources and synthetic samples to a
# temporary directory as the unprivileged guest. Never copy the checkout or runtime.
UNPACK = """
import base64, json, os, pathlib, runpy, sys, tempfile
if os.geteuid() == 0: sys.exit(1)
with tempfile.TemporaryDirectory(prefix='cw-bg-', dir='/tmp') as tmp:
    os.chdir(tmp)
    os.environ['HOME'] = tmp
    for key in ('DISPLAY', 'WAYLAND_DISPLAY', 'XAUTHORITY', 'DBUS_SESSION_BUS_ADDRESS', 'XDG_RUNTIME_DIR'):
        os.environ.pop(key, None)
    for name, data in json.load(sys.stdin.buffer).items():
        path = pathlib.Path(name)
        if path.is_absolute() or '..' in path.parts: sys.exit(1)
        path.parent.mkdir(exist_ok=True, parents=True)
        path.write_bytes(base64.b64decode(data, validate=True))
    runpy.run_path('work/tests/test-xfce-background.py', run_name='__main__')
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
        frames = re.findall(rb'/(test-[a-z-]+\.py|claude-[a-z-]+)", line (\d+), in (\w+)', result.stderr)
        location = ' / '.join('%s:%s %s' % tuple(t.decode('ascii') for t in frame)
                              for frame in frames[:3])
        raise RuntimeError('子进程退出码 %d %s' % (result.returncode, location))
    return result.stdout


def ole():
    powershell = Path(os.environ['SystemRoot']) / 'System32/WindowsPowerShell/v1.0/powershell.exe'
    output = run([powershell, '-NoProfile', '-NonInteractive', '-STA', '-File',
                  ROOT / 'work/tests/Test-ClipboardFiles.ps1', '-ExportBackgroundSample'])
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


def guest(payload, live=False):
    python = ['/usr/bin/python3', '-IB', '-c', UNPACK]
    if live:
        before = verified()
        try:
            output = wsl('/usr/local/sbin/claude-workspace', 'run', before[0], *python, 'live',
                         data=payload, timeout=100)
        finally:
            if verified() != before:
                raise RuntimeError('测试期间固定出口或网关发生变化')
    else:
        output = wsl('/usr/bin/unshare', '--net', '/usr/sbin/runuser', '-u', 'claude', '--',
                     '/usr/bin/env', '-i', 'PATH=/usr/bin:/bin', 'LANG=C.UTF-8', *python, 'offline',
                     data=payload, timeout=100)
    if (b'CW_READY live' if live else b'CW_READY offline') not in output.splitlines():
        raise RuntimeError('缺少后台验证结果')


def check(live):
    passed = []
    stage = 'Windows OLE'
    try:
        if sys.platform != 'win32':
            raise Unavailable('请在 Windows 的项目检出中运行')
        sample = ole()
        passed.append('Windows OLE 格式、批量传输、取消和 DPI 坐标')
        stage = 'Linux 独立桌面'
        distros = run(['wsl.exe', '--list', '--quiet', '--running']).replace(b'\0', b'')
        if b'Claude-WSL' not in distros.splitlines():
            raise Unavailable('Claude-WSL 未运行，未自动启动发行版')
        payload = bundle(sample)
        guest(payload)
        passed.append('断网独立桌面的 OLE 到 XDND 传输、悬停取消、私有 Ctrl+V、文件对话框协议和截图')
        if live:
            stage = '真实 Claude Desktop'
            guest(payload, True)
            passed.append('真实 Claude 独立窗口、XDND 请求与取消、截图、隔离命名空间及前后固定出口')
        return 0, passed, ''
    except (FileNotFoundError, Unavailable) as exc:
        return 2, passed, stage + ' 无法后台验证，' + (str(exc) if isinstance(exc, Unavailable) else '缺少测试依赖')
    except (OSError, ValueError, TypeError, KeyError, AttributeError, RuntimeError, subprocess.SubprocessError) as exc:
        return 1, passed, stage + ' 验证失败，' + (str(exc) if isinstance(exc, RuntimeError) else type(exc).__name__)


def main():
    parser = argparse.ArgumentParser(description='Claude Desktop 后台验证，无前台回退', allow_abbrev=False)
    parser.add_argument('--live', action='store_true', help='额外启动隔离的真实 Claude，使用临时空配置')
    parser.add_argument('--json', action='store_true', help='输出机器可读的验证结果')
    args = parser.parse_args()
    code, passed, reason = check(args.live)
    report = dict(status=['passed', 'failed', 'unavailable'][code], passed=passed, reason=reason,
                  manual=MANUAL, live_requested=args.live)
    if args.json:
        print(json.dumps(report))
    else:
        for item in passed:
            print('[通过]', item)
        if reason:
            print('[停止]', reason)
        if not args.live:
            print('[未运行] 真实 Claude Desktop，可用 --live 单独启用')
        for item in MANUAL:
            print('[未验证，需单独安排]', item)
    return code


if __name__ == '__main__':
    sys.exit(main())
