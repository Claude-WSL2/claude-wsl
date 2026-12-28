"""Windows entry point. No interactive UI, host clipboard or direct network access."""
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
          'Windows 独立客户端启动及实际网络路由、聊天区发送、附件上传和宿主剪贴板互通']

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
    # Credential envelope stays in memory and is never extracted with the source bundle.
    auth = json.loads(sys.stdin.buffer.readline()) if sys.argv[1] == 'live' else None
    for name, data in json.load(sys.stdin.buffer).items():
        path = pathlib.Path(name)
        if path.is_absolute() or '..' in path.parts: sys.exit(1)
        path.parent.mkdir(exist_ok=True, parents=True)
        path.write_bytes(base64.b64decode(data, validate=True))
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
        for marker, reason in ((b'CW_PROFILE_BUSY', '专用配置正被另一次测试使用'),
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


def windows_client():
    # Read-only UI Automation, no title, content, focus change or input injection.
    output = ps('-Command', r"""
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
$proc = @(Get-Process -Name Claude -ErrorAction SilentlyContinue | Where-Object {
    $_.MainWindowHandle -ne 0 -and $_.Responding -and $_.Path -match '\\WindowsApps\\Claude_[^\\]+\\app\\Claude\.exe$'
})
if ($proc.Count -ne 1) { return }
$ui = [System.Windows.Automation.AutomationElement]
$window = $ui::FromHandle($proc[0].MainWindowHandle)
if ($window.Current.ProcessId -ne $proc[0].Id) { return }
foreach ($kind in 'Edit','Document','Button') {
    $type = [System.Windows.Automation.ControlType]::$kind
    $condition = [System.Windows.Automation.PropertyCondition]::new($ui::ControlTypeProperty, $type)
    $element = $window.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $condition)
    if (!$element -or ($kind -eq 'Edit' -and !$element.Current.IsEnabled)) { return }
}
Write-Output 'CW_WINDOWS_UI'
""")
    return b'CW_WINDOWS_UI' in output.splitlines()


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


def guest(payload, live=False, send=False):
    python = ['/usr/bin/python3', '-IB', '-c', UNPACK]
    if live:
        before = verified()
        try:
            auth = GATEWAY['credentials']()
        except (KeyError, TypeError, AttributeError, ValueError, OSError):
            raise Unavailable('请在 Windows Claude 选中 HTTPS Gateway，并检查 --configure-gateway 配置')
        try:
            output = wsl('/usr/local/sbin/claude-workspace', 'run', before[0], *python, 'live',
                         *(['--send'] if send else []), data=json.dumps(auth).encode() + b'\n' + payload, timeout=125)
        finally:
            if verified() != before:
                raise RuntimeError('测试期间固定出口或网关发生变化')
    else:
        output = wsl('/usr/bin/unshare', '--net', '/usr/sbin/runuser', '-u', 'claude', '--',
                     '/usr/bin/env', '-i', 'PATH=/usr/bin:/bin', 'LANG=C.UTF-8', *python, 'offline',
                     data=payload, timeout=100)
    if (b'CW_READY live' if live else b'CW_READY offline') not in output.splitlines():
        raise RuntimeError('缺少后台验证结果')
    if send and b'CW_SENT' not in output.splitlines():
        raise RuntimeError('未确认收到测试消息回复')


def check(live, send=False):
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
            stage = 'Windows Claude Desktop'
            windows = windows_client()
            if windows:
                passed.append('Windows 现有 Claude 窗口响应，检测到文档、编辑框和按钮（只读）')
            elif send:
                raise Unavailable('Windows 窗口未就绪，未发送消息')
            stage = '真实 Claude Desktop'
            guest(payload, True, send)
            passed.append('Windows Gateway 配置、真实模型列表、Linux Claude 独立窗口、XDND 请求与取消及前后固定出口')
            if send:
                passed.append('Linux Claude Desktop 自带的单条 Gateway 探测收到有效 Messages API 回复')
            if not windows:
                raise Unavailable('没有唯一且可访问的 Windows Claude 窗口，未自动启动或切换前台')
        return 0, passed, ''
    except (FileNotFoundError, Unavailable) as exc:
        return 2, passed, stage + ' 无法后台验证，' + (str(exc) if isinstance(exc, Unavailable) else '缺少测试依赖')
    except (OSError, ValueError, TypeError, KeyError, AttributeError, RuntimeError, subprocess.SubprocessError) as exc:
        return 1, passed, stage + ' 验证失败，' + (str(exc) if isinstance(exc, RuntimeError) else type(exc).__name__)


def main():
    parser = argparse.ArgumentParser(description='Claude Desktop 后台验证，无前台回退', allow_abbrev=False)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--live', action='store_true', help='用独立 Gateway 配置验证真实客户端')
    mode.add_argument('--send', action='store_true', help='包含 --live，允许客户端发送一次 1 token 的网关探测，可能计费')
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
    live = args.live or args.send
    code, passed, reason = check(live, args.send)
    manual = list(MANUAL)
    if live and not args.send:
        manual.append('--live 阻止推理，客户端可能显示连接错误。使用 --send 允许一次可能计费的连接探测。')
    report = dict(status=['passed', 'failed', 'unavailable'][code], passed=passed, reason=reason,
                  manual=manual, live_requested=live, send_requested=args.send)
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


if __name__ == '__main__':
    sys.exit(main())
