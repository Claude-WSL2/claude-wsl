"""Guest half of background-desktop.py. Input stays on a dedicated X server."""
import json
import ctypes as C
import os
from pathlib import Path
import runpy
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
CLAUDE = Path('/usr/lib/claude-desktop/claude-desktop')
NS = Path('/run/claude-workspace/netns-id')
suite = runpy.run_path(str(HERE / 'test-xfce-desktop.py'))
gateway = runpy.run_path(str(HERE / 'desktop-gateway.py'))


def network(live):
    if os.geteuid() == 0:
        raise RuntimeError('Unprivileged execution required')
    if live:
        if (os.readlink('/proc/self/ns/net') != NS.read_text().strip()
                or [name for _, name in socket.if_nameindex()] != ['lo']):
            raise RuntimeError('Outside workspace')
    elif any(name != 'lo' for _, name in socket.if_nameindex()):
        raise RuntimeError('Offline network namespace required')


def dependencies(live):
    missing = [n for n in ('Xtigervnc', 'xauth', 'dbus-run-session') if not shutil.which(n)]
    if live and not os.access(CLAUDE, os.X_OK):
        missing.append('Claude-Desktop')
    try:
        import gi
        for name in ('Gtk', 'Gdk', 'GdkX11'):
            gi.require_version(name, '3.0')
    except (ImportError, ValueError):
        missing.append('python3-gi/GTK3')
    if missing:
        print('CW_UNAVAILABLE', *missing, flush=True)
        sys.exit(2)


def submit(drop, root, prompt):
    """Input belongs exclusively to the validated test X server and exact Claude PID."""
    suite['private_display']()
    xt = C.CDLL('libXtst.so.6')

    def key(symbol, state):
        code = drop.x.XKeysymToKeycode(drop.d, symbol)
        if not code or not xt.XTestFakeKeyEvent(drop.d, code, state, 0):
            raise RuntimeError('XTest unavailable')

    def tap(symbol, control=False):
        if control:
            key(0xffe3, 1)
        key(symbol, 1)
        key(symbol, 0)
        if control:
            key(0xffe3, 0)
        drop.x.XSync(drop.d, 0)

    def focus():
        if drop.identify()[0][0] != drop.window:
            raise RuntimeError('Claude window changed')
        drop.x.XSetInputFocus(drop.d, C.c_ulong(drop.window), 2, 0)
        drop.x.XSync(drop.d, 0)

    focus()
    tap(ord('n'), True)
    time.sleep(1.4)
    focus()
    tap(ord('a'), True)
    tap(0xff08)
    with tempfile.TemporaryDirectory(dir=root, prefix='upload-') as folder:
        sample = Path(folder) / 'cw-upload.png'
        sample.write_bytes(gateway['sample_png']())
        drop.point = 59000, 55000
        drop.payload = (sample.as_uri() + '\r\n').encode()
        drop.enter()
        drop.finish()
        time.sleep(1)
        focus()
        for char in prompt:
            tap(ord(char))
        time.sleep(.3)
        tap(0xff0d)
        until = time.monotonic() + 36
        while not (HERE / 'gateway-ready.chat').exists() and time.monotonic() < until:
            time.sleep(.2)
        time.sleep(1.5)


def inspect_window(app, chat=False):
    import gi
    gi.require_version('Gdk', '3.0')
    gi.require_version('GdkX11', '3.0')
    from gi.repository import Gdk, GdkX11
    bridge = runpy.run_path(str(HERE.parent / 'linux/claude-desktop-drop'))
    # Xtigervnc has no RAIL parent. Keep the production XDND source and check
    # the exact PID, binary and namespace instead of targeting by caption.
    bridge['gui']['configure'] = lambda mode: suite['private_display']()

    class Probe(bridge['Drop']):
        requested = False

        def identify(self):
            proc = Path('/proc', str(app.pid))
            if (app.poll() is not None or (proc / 'exe').readlink() != CLAUDE or
                    (proc / 'ns/net').readlink() != Path('/proc/self/ns/net').readlink()):
                raise RuntimeError('Claude instance unavailable')
            while True:
                for window, bounds in self.visible(self.root):
                    if (self.prop(window, '_NET_WM_PID') == app.pid and
                            self.prop(window, 'XdndAware') == 5 and
                            'com.anthropic.claude' in (self.prop(window, 'WM_CLASS') or '').lower()):
                        return (window, app.pid, 'Claude'), bounds, (0, 0, *bounds[2:])
                if time.monotonic() >= deadline or app.poll() is not None:
                    raise TimeoutError('No Claude XDND window')
                time.sleep(.1)

        def reply(self, request):
            super().reply(request)
            if request.target == self.uri:
                self.requested = True

    deadline = time.monotonic() + 38
    with Probe() as drop:
        screen = Gdk.Display.get_default()
        window = GdkX11.X11Window.foreign_new_for_display(screen, drop.window)
        while time.monotonic() < deadline:
            capture = Gdk.pixbuf_get_from_window(window, 0, 0, window.get_width(), window.get_height())
            if capture and len(set(capture.get_pixels()[::capture.get_n_channels()])) > 8:
                break
            time.sleep(.2)
        else:
            raise TimeoutError('No rendered frame')
        if chat:
            until = time.monotonic() + 28
            while not (HERE / 'gateway-ready.probe').exists():
                if (HERE / 'gateway-ready').exists() or time.monotonic() >= until:
                    return
                time.sleep(.2)
            time.sleep(2)
            deadline = time.monotonic() + 45
            submit(drop, Path(os.environ['XDG_CONFIG_HOME']), (HERE / 'chat-prompt').read_text())
            return
        drop.point = 50000, 50000
        drop.uri = drop.atom('text/plain;charset=utf-8')
        drop.payload = b'Claude-WSL synthetic drag'
        drop.enter()
        for _ in range(5):
            drop.move()
            if drop.requested:
                return  # __exit__ sends XdndLeave. Never send XdndDrop or Return.
            time.sleep(.1)
        raise RuntimeError('No selection request')


def smoke():
    network(True)
    suite['private_display']()
    root = Path(os.environ['XDG_CONFIG_HOME'])
    if root != Path('/home/claude/.local/state/claude-wsl-gateway-tests') or root.resolve() != root:
        raise RuntimeError('Missing isolated profile')
    with subprocess.Popen([CLAUDE,
                           '--password-store=basic', '--ozone-platform=x11', '--disable-quic',
                           '--proxy-server=http://127.0.0.1:3128', '--proxy-bypass-list=localhost;127.0.0.1;[::1]'],
                          start_new_session=True, stdin=subprocess.DEVNULL,
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) as app:
        try:
            inspect_window(app, (HERE / 'chat-prompt').is_file())
            # Wait for the parent catalog to observe this Electron instance.
            deadline = time.monotonic() + 20
            while not (HERE / 'gateway-ready').is_file() and time.monotonic() < deadline and app.poll() is None:
                time.sleep(.2)
            time.sleep(.5)
        finally:
            try:
                os.killpg(app.pid, signal.SIGTERM)
                app.wait(timeout=5)
            except subprocess.TimeoutExpired:
                os.killpg(app.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass


def main(mode, inside):
    if mode not in ('live', 'offline') or not __debug__:
        raise ValueError('Invalid test mode')
    live = mode == 'live'
    network(live)
    if inside:
        if live:
            smoke()
        else:
            suite['test'](Path.home(), json.loads((HERE.parents[1] / 'sample.json').read_bytes()))
            # The existing GTK receiver verifies Ctrl+V and URI delivery on this X server.
            suite['private_display']()
            runpy.run_path(str(HERE.parents[1] / 'modules/file-paste/tests/test-xfce-file-paste.py'))['attachment']()
        return
    dependencies(live)
    if not live:
        for script in (HERE / 'test-clipboard-files.py', HERE.parents[1] / 'modules/drag-drop/tests/test-drop.py'):
            subprocess.run([sys.executable, '-IB', script], check=True, timeout=20)
    command = [sys.executable, '-IB', str(Path(__file__).resolve()), mode, '--inside']
    if live:
        os.umask(0o077)
        body = gateway['models'](AUTH)
        chat = gateway['Chat']() if sys.argv[2:] == ['--chat'] else None
        send = bool(chat) or sys.argv[2:] == ['--send']
        if chat:
            (HERE / 'chat-prompt').write_text(chat.prompt)
        with gateway['catalog'](body, HERE / 'gateway-ready', AUTH if send else None, chat=chat) as (url, token, seen, sent):
            with gateway['profile'](url, token) as root:
                suite['private_session'](command, live=True, config=root)
                if not seen.is_set():
                    print('CW_NOT_CONNECTED', flush=True)
                    sys.exit(2)
        if send:
            if not sent.is_set():
                print('CW_NO_PROBE', flush=True)
                sys.exit(2)
            print('CW_SENT', flush=True)
        if chat:
            if not chat.done.is_set():
                print('CW_CHAT_FAILED' if chat.attempted.locked() else 'CW_CHAT_MISSING', flush=True)
                sys.exit(2)
            print('CW_CHAT', flush=True)
    else:
        suite['private_session'](command)
    print('CW_READY', mode, flush=True)


if __name__ == '__main__':
    main(sys.argv[1], sys.argv[2:] == ['--inside'])
