"""Exercise GTK, launch routing and clipboard pipes on a private virtual display."""
import base64
from contextlib import contextmanager
import json
import os
from pathlib import Path
import re
import secrets
import select
import socket
import subprocess
import sys
import tempfile
import time
import types
from unittest.mock import patch

WORK = Path(__file__).resolve().parents[1]
LINUX = WORK / 'linux'
sys.path.insert(0, str(LINUX))


def module(name):
    file = LINUX / name
    mod = types.ModuleType(name)
    mod.__file__ = str(file)
    exec(compile(file.read_bytes(), str(file), 'exec'), mod.__dict__)
    return mod


def installation(root):
    deploy = module('../rebuild/guest/deploy.py')
    deploy.HOME = root
    deploy.ICONS_PENDING = root / 'pending'
    deploy.TRIAL_LAUNCHER = root / 'launcher'
    deploy.SELECTED = root / 'components.json'
    deploy.GUARD = root / 'guard'
    desktop = ['desktop']
    with patch.object(deploy, 'write', lambda path, data, mode: path.write_bytes(data)):
        deploy.prepare_desktop_icons([], {})
        assert not deploy.ICONS_PENDING.exists()
        for previous in (None, ['base']):
            if previous:
                deploy.SELECTED.write_text(json.dumps(previous))
            deploy.prepare_desktop_icons(desktop, {})
            assert deploy.ICONS_PENDING.exists()
            deploy.SELECTED.write_text(json.dumps(desktop))
            deploy.prepare_desktop_icons(desktop, {})  # interrupted before seeding
            assert deploy.ICONS_PENDING.exists()
            deploy.ICONS_PENDING.unlink()
            for _ in range(2):
                deploy.prepare_desktop_icons(desktop, {})
                assert not deploy.ICONS_PENDING.exists()
        deploy.SELECTED.unlink()
        deploy.prepare_desktop_icons(desktop, {str(root / 'Desktop/trial-files.desktop'): 'old'})
        assert not deploy.ICONS_PENDING.exists()
        deploy.TRIAL_LAUNCHER.touch()
        deploy.prepare_desktop_icons(desktop, {})
        assert not deploy.ICONS_PENDING.exists()


def icons(root):
    from gi.repository import Gtk
    tool = module('claude-restore-icons')
    tool.NETNS = root / 'netns-id'
    tool.DESKTOP = root / 'Desktop'
    tool.TEMPLATES = root / 'defaults'
    tool.TEMPLATES.mkdir()
    rows = json.loads((WORK / 'rebuild/guest/files.json').read_text())
    for row in rows:
        if '/claude-trial/defaults/' in row['path']:
            assert row['owner'] == 'root' and row['mode'] == '644'
            (tool.TEMPLATES / Path(row['path']).name).write_bytes((LINUX / row['source']).read_bytes())
    assert len(tool.missing()) == 4
    with patch.object(sys, 'argv', ['restore', '--initialize']):
        tool.main()
    assert not tool.missing()
    firefox = tool.DESKTOP / 'trial-firefox.desktop'
    claude = tool.DESKTOP / 'trial-claude.desktop'
    other = tool.DESKTOP / 'trial-files.desktop'
    other.write_text('mine')
    firefox.unlink()
    claude.unlink()

    def select_items(dialog):
        items = {b.get_label(): b for b in dialog.get_content_area().get_children() if isinstance(b, Gtk.CheckButton)}
        assert set(items) == {'全选', 'Claude', 'Firefox'}
        confirm = dialog.get_widget_for_response(Gtk.ResponseType.OK)
        assert not confirm.get_sensitive()
        items['全选'].clicked()
        assert all(item.get_active() for item in items.values())
        items['Firefox'].clicked()
        assert items['全选'].get_inconsistent() and confirm.get_sensitive()
        return Gtk.ResponseType.OK

    with patch.object(Gtk.Dialog, 'run', lambda d: Gtk.ResponseType.CANCEL):
        tool.main()
    assert set(tool.missing()) == {'firefox', 'claude'}
    with patch.object(Gtk.Dialog, 'run', select_items):
        tool.main()
    assert tool.missing() == ['firefox'] and os.access(claude, os.X_OK)
    firefox.symlink_to(root / 'absent')
    assert not tool.missing() and tool.restore(['firefox']) == ['Firefox']
    assert firefox.is_symlink()
    firefox.unlink()
    firefox.mkdir()
    assert tool.restore(['firefox']) == ['Firefox'] and firefox.is_dir()
    assert other.read_text() == 'mine'


def conflicts(app, root):
    app.PROC = root / 'proc'
    proc = app.PROC / '123'
    (proc / 'ns').mkdir(parents=True)
    (proc / 'ns/net').symlink_to(os.readlink('/proc/self/ns/net'))
    (proc / 'stat').write_text('123 (test)' + ' 0' * 20)
    (proc / 'exe').symlink_to(app.FIREFOX)
    (proc / 'environ').write_bytes(b'DISPLAY=:0\0')
    argv = proc / 'cmdline'
    firefox = b'firefox\0--profile\0' + os.fsencode(app.PROFILE)
    argv.write_bytes(firefox + b'-other')
    assert not app.conflict(app.BROWSER)
    argv.write_bytes(firefox + b'\0--headless')
    assert not app.conflict(app.BROWSER)
    argv.write_bytes(firefox)
    assert app.conflict(app.BROWSER)
    (proc / 'environ').write_bytes(b'DISPLAY=:99\0')
    assert not app.conflict(app.BROWSER)
    (proc / 'exe').unlink()
    (proc / 'exe').symlink_to(app.CLAUDE)
    argv.write_bytes(b'claude-desktop')
    (proc / 'environ').write_bytes(b'DISPLAY=:0\0')
    assert not app.conflict(app.DESKTOP)
    profile = app.CONFIG / 'Claude'
    profile.mkdir(parents=True)
    (profile / 'SingletonLock').symlink_to('host-123')
    assert app.conflict(app.DESKTOP)
    argv.write_bytes(b'claude-desktop\0--type=renderer')
    assert not app.conflict(app.DESKTOP)


def claude_storage(root):
    # Exercise the standalone and legacy desktop shell routes without starting
    # an app, changing the input method or requiring a live network namespace.
    # Keep the real command builder and shell dispatch. Substitute only the
    # namespace file and final external processes in the temporary helper.
    deploy = module('../rebuild/guest/deploy.py')
    rows = json.loads((WORK / 'rebuild/guest/files.json').read_text())
    sources = deploy.source_names(rows)
    installed = {row['path']: WORK.parent / sources[row['source']] for row in rows}
    helper = root / 'claude_launch.py'
    code = installed['/usr/local/libexec/claude_launch.py'].read_text().replace('/run/claude-workspace/netns-id', str(root / 'netns-id'))
    code = code.replace('/usr/local/bin/claude-input-method', '/bin/true')
    helper.write_text(code.replace('os.execv(command[0], command)', 'print(json.dumps(command))').replace(
        'import sys', 'import sys, json'))
    for name, args in [('claude-desktop', ['claude://test', '/tmp/中文 文件']),
                       ('claude-trial-app', ['claude']), ('codex-desktop-isolated', ['codex://test']),
                       ('claude-chrome', ['about:blank'])]:
        script = installed['/usr/local/bin/' + name].read_text().replace('/run/claude-workspace/netns-id', str(root / 'netns-id'))
        script = script.replace('source /etc/claude-workspace/profile.sh', ':')
        script = script.replace('/usr/local/libexec/claude_launch.py', str(helper))
        script = script.replace('/usr/bin/python3 /usr/local/libexec/claude-local-desktop.py app-check',
                                '(exit 20)')
        def run_shell(*values, **env):
            return subprocess.run(['bash', '-c', script, name, *values], text=True, capture_output=True,
                                  env=dict(HOME=str(root), PATH='/usr/bin:/bin', **env))
        result = run_shell(*args)
        assert result.returncode == 0, result.stderr
        argv = json.loads(result.stdout)
        assert argv.count('--password-store=basic') == int(name in ('claude-desktop', 'claude-trial-app'))
        assert argv.count('--proxy-server=http://127.0.0.1:3128') == 1
        assert argv.count('--proxy-bypass-list=localhost;127.0.0.1;[::1]') == 1
        assert argv.count('--ozone-platform=x11') == 1
        if name != 'claude-trial-app':
            assert argv[-len(args):] == args
        if name in ('claude-desktop', 'codex-desktop-isolated'):
            assert run_shell('--no-proxy-server').returncode != 0
        if name == 'claude-desktop':
            native = json.loads(run_shell(*args, CLAUDE_NATIVE_DIALOGS='1').stdout)
            assert native[:5] == ['/usr/bin/dbus-run-session', '--', '/usr/bin/python3', '-I',
                                  '/usr/local/libexec/claude-native-dialogs']
            assert native[5:] == argv

    local = module('claude-local-desktop.py')
    with patch.object(local, 'application_environment', return_value={}), patch.object(os, 'execve') as run:
        for role in ('claude', 'codex'):
            local.app_exec([role, role + '://test'])
            argv = run.call_args.args[1]
            assert ('--password-store=basic' in argv) == (role == 'claude')
            assert argv[-1] == role + '://test'


def routing(root):
    app = module('claude_trial_launch.py')
    app.STATE = root
    app.RUNTIME = root / 'run'
    app.CONFIG = root / 'config'
    bus = 'unix:path=' + str(root / 'session-bus')
    with patch.dict(os.environ, CLAUDE_TRIAL_DISPLAY=':99', CLAUDE_TRIAL_RUNTIME=str(app.RUNTIME),
                    CLAUDE_TRIAL_BUS=bus, XAUTHORITY=str(app.RUNTIME / 'Xauthority'),
                    XDG_CONFIG_HOME=str(app.CONFIG), DISPLAY=':0', DBUS_SESSION_BUS_ADDRESS='unix:path=/wrong'):
        app.prepare()
        conflicts(app, root)
        assert os.environ['DISPLAY'] == ':99' and os.environ['DBUS_SESSION_BUS_ADDRESS'] == bus
        assert os.environ['XDG_RUNTIME_DIR'] == str(app.RUNTIME) and os.environ['GTK_IM_MODULE'] == 'fcitx'
        assert app.command(app.FILES, [str(root)])[1] == str(root)
        claude = app.command(app.DESKTOP, ['claude://test'])
        assert claude[-1] == 'claude://test' and claude.count('--password-store=basic') == 1
        assert '--password-store=basic' not in app.command(app.BROWSER, [])
        assert app.command(app.BROWSER, ['about:blank'])[-1] == 'about:blank'
        opened = []
        def start(command):
            opened.append(command)
            return types.SimpleNamespace(wait=lambda: 0)
        commands = [['/usr/bin/mousepad', '/tmp/中文 文件'], [app.BROWSER, 'https://example.org/1'],
                    [app.BROWSER, 'https://example.org/2']]
        for ok in [False, True]:
            opened.clear()
            with patch.object(app, 'conflict', return_value=True), patch.object(app, 'retry', return_value=ok) as retry, \
                    patch.object(subprocess, 'Popen', start):
                try:
                    app.launch(commands)
                except SystemExit as end:
                    assert end.code == int(not ok)
                retry.assert_called_once_with(app.BROWSER)
            assert [cmd[-1] for cmd in opened] == [cmd[-1] for cmd in (commands if ok else commands[:1])]


def clipboard():
    from gi.repository import Gdk, GdkPixbuf, GLib, Gtk
    clip = Gtk.Clipboard.get(Gdk.SELECTION_CLIPBOARD)
    def read(peer):
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            while Gtk.events_pending():
                Gtk.main_iteration()
            if select.select([peer.stdout], [], [], .01)[0]:
                return json.loads(peer.stdout.readline())
        raise AssertionError('Timed out waiting for clipboard data')

    def frame(kind, data, revision, files=True):
        return json.dumps(dict(kind=kind, data=base64.b64encode(data).decode(),
                               revision=revision, files=files)).encode() + b'\n'

    def copy(text):
        clip.set_text(text, -1)
        clip.get_display().flush()

    def file_selection(peer):
        # Like Thunar, offer both files and text. The bridge must never
        # replace our selection, even for an unsupported source.
        folder = Path.home() / 'folder'
        file = Path.home() / '文 #%.txt'
        link = Path.home() / 'link'
        folder.mkdir(exist_ok=True)
        file.touch()
        if not link.is_symlink():
            link.symlink_to(file)
        atom = Gdk.Atom.intern('x-special/gnome-copied-files', False)
        def offer(action, uri, expected, enabled=True):
            owner = Gtk.Invisible()
            owner.realize()
            payload = f'{action}\n{folder.as_uri()}\n{uri}'.encode()
            requested = []
            def provide(widget, selection, info, stamp):
                requested.append(info)
                selection.set(selection.get_target(), 8, payload if info == 0 else b'fallback')
            owner.connect('selection-get', provide)
            Gtk.selection_add_target(owner, Gdk.SELECTION_CLIPBOARD, atom, 0)
            Gtk.selection_add_target(owner, Gdk.SELECTION_CLIPBOARD, Gdk.Atom.intern('UTF8_STRING', False), 1)
            assert Gtk.selection_owner_set(owner, Gdk.SELECTION_CLIPBOARD, Gdk.CURRENT_TIME)
            clip.get_display().sync()
            try:
                if expected:
                    assert read(peer) == dict(kind='files', paths=[folder.name, file.name], base=4)
                else:
                    deadline = time.monotonic() + (2 if enabled else .2)
                    while not requested and time.monotonic() < deadline:
                        while Gtk.events_pending():
                            Gtk.main_iteration()
                        time.sleep(.01)
                    assert not select.select([peer.stdout], [], [], .1)[0]
                assert requested == ([0] if enabled else [])
                assert clip.wait_for_contents(atom).get_data() == payload
            finally:
                owner.destroy()
        for invalid in ('file:///etc/passwd', 'file://server/share', link.as_uri(), 'https://example.org/'):
            offer('copy', invalid, False)
        for action in ('copy', 'cut'):
            offer(action, file.as_uri(), True)
        peer.stdin.write(frame('text', b'disabled', 5, files=False))
        peer.stdin.flush()
        for _ in range(80):
            if clip.wait_for_text() == 'disabled':
                break
            time.sleep(.025)
        assert clip.wait_for_text() == 'disabled'
        offer('copy', file.as_uri(), False, enabled=False)

    for reconnect in (False, True):
        copy('local data')
        binary = LINUX / 'claude-clipboard-bridge'
        # Supply a lifetime socket for the dedicated peer on this test display.
        parent, child = socket.socketpair()
        command = [sys.executable, str(binary)]
        if reconnect:
            command = [sys.executable, '-c', binary.read_text().replace(
                "control = attach(sys.argv[2]) if sys.argv[1:2] == ['--attach'] else None",
                f'control = socket.socket(fileno={child.fileno()})')]
        with parent, child, subprocess.Popen(command, pass_fds=(child.fileno(),),
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as peer:
            try:
                assert read(peer) == {'kind': 'ready'}
                if reconnect:
                    peer.stdin.write(frame('init', b'', 1))
                    peer.stdin.flush()
                    parent.settimeout(2)
                    assert parent.recv(16) == b'ready'
                    time.sleep(.15)
                    assert clip.wait_for_text() == 'local data'
                    assert not select.select([peer.stdout], [], [], .1)[0]
                bad = b'not json\n{}\n' + frame('image', b'bad png', 20) + frame('text', b'\xff', 4)
                next_item = frame('text', '你好'.encode(), 4)
                peer.stdin.write(bad + next_item[:10])
                peer.stdin.flush()
                time.sleep(.05)
                peer.stdin.write(next_item[10:] + frame('text', b'old', 3))
                peer.stdin.flush()
                for _ in range(80):
                    if clip.wait_for_text() == '你好':
                        break
                    time.sleep(.025)
                assert clip.wait_for_text() == '你好'
                copy('回传')
                reply = read(peer)
                assert reply['base'] == 4 and base64.b64decode(reply['data']).decode() == '回传', reply['kind']
                if reconnect:
                    copy('回传')
                    assert read(peer) == reply
                file_selection(peer)
                pix = GdkPixbuf.Pixbuf.new(GdkPixbuf.Colorspace.RGB, True, 8, 3, 2)
                pix.fill(0x885522ff)
                if reconnect:
                    # Exceed the single-property limit. Two consecutive
                    # incremental transfers must preserve all RGBA bytes.
                    pix = GdkPixbuf.Pixbuf.new_from_bytes(GLib.Bytes.new(os.urandom(1600 * 900 * 4)),
                        GdkPixbuf.Colorspace.RGB, True, 8, 1600, 900, 6400)
                clip.set_image(pix)
                clip.get_display().flush()
                image = read(peer)
                assert image['kind'] == 'image'
                png = base64.b64decode(image['data'])
                assert png.startswith(b'\x89PNG')
                if reconnect:
                    loader = GdkPixbuf.PixbufLoader.new_with_type('png')
                    loader.write(png)
                    loader.close()
                    assert loader.get_pixbuf().get_pixels() == pix.get_pixels()
                    clip.set_image(pix)
                    clip.get_display().flush()
                    assert read(peer) == image
                peer.stdin.write(frame('text', b'test', 6) + frame('image', png, 7))
                peer.stdin.flush()
                time.sleep(.6 if reconnect else .15)
                assert clip.wait_for_image().get_width() == pix.get_width()
                assert not select.select([peer.stdout], [], [], .15)[0], 'clipboard echo'
                peer.stdin.close()
                assert peer.wait(timeout=4) == 0
            finally:
                if peer.poll() is None:
                    peer.kill()
                errors = peer.stderr.read()
                assert b'bad png' not in errors
                if b'Traceback' in errors:
                    raise AssertionError(errors)


def native_input(root):
    from gi.repository import Gio
    dialogs = module('claude-native-dialogs')
    portal = dialogs.Portal.__new__(dialogs.Portal)
    portal.bus = Gio.bus_get_sync(Gio.BusType.SESSION)
    service = ('org.fcitx.Fcitx5',)
    assert not portal.dbus('NameHasOwner', '(s)', service)
    config = root / '.config/fcitx5'
    config.mkdir(parents=True, exist_ok=True)
    original = b'[Behavior]\nActiveByDefault=False\n'
    (config / 'config').write_bytes(original)
    with dialogs.input_method(portal) as module_name:
        assert module_name == 'fcitx'
        pid = portal.dbus('GetConnectionUnixProcessID', '(s)', service)
        env = Path(f'/proc/{pid}/environ').read_bytes().split(b'\0')
        private = Path(next(item.split(b'=', 1)[1].decode() for item in env
                            if item.startswith(b'XDG_CONFIG_HOME=')))
        assert private != config.parent and (private / 'fcitx5/config').read_bytes() == original
        assert b'--disable=wayland,cloudpinyin,xim' in Path(f'/proc/{pid}/cmdline').read_bytes().split(b'\0')
    assert not private.exists() and not portal.dbus('NameHasOwner', '(s)', service)
    assert (config / 'config').read_bytes() == original
    with patch.object(dialogs, 'FCITX', str(root / 'missing-fcitx')):
        with dialogs.input_method(portal) as module_name:
            assert module_name == 'xim'


def native_dialogs(root):
    import hashlib
    import io
    dialogs = module('claude-native-dialogs')
    batch = '20261228-123456-' + 'b' * 32
    selection = io.BytesIO(b'project 0\n.\n!\n')
    assert dialogs.receive(selection, root, lambda: True, [('source', root)]) == [root]
    assert selection.read() == b'!\n'
    wire = f'file-paste-1 {batch} copy 2\n'.encode()
    blobs = (b'', bytes(range(256)) * 513)
    for n, data in enumerate(blobs):
        wire += (f'F {n} {len(data)} '.encode() + base64.b64encode('示例.txt'.encode()) +
                 b'\n' + data + b'H ' + hashlib.sha256(data).hexdigest().encode() + b'\n')
    wire += b'E\n'
    lines = b''.join(base64.b64encode(wire[i:i+49152]) + b'\n' for i in range(0, len(wire), 49152))
    source = io.BytesIO(b'\xef\xbb\xbf!\n' + lines + b'!\n' + lines + b'.\n')
    for _ in range(2):
        try:
            dialogs.receive(source, root, lambda: True)
        except dialogs.Cancelled:
            pass
        else:
            raise AssertionError('Expected cancellation')
        assert not (root / 'Downloads/Imports' / batch).exists()
    paths = dialogs.receive(source, root, lambda: True)
    assert [p.name for p in paths] == ['示例.txt', '示例 (2).txt']
    for path, data in zip(paths, blobs):
        output = io.BytesIO()
        dialogs.transmit(path, output)
        *frames, end = output.getvalue().splitlines()
        assert b''.join(map(base64.b64decode, frames)) == data
        assert end == b'end %d %s' % (len(data), base64.b64encode(hashlib.sha256(data).digest()))
    link = root / 'unsafe-link'
    link.symlink_to(paths[0])
    try:
        dialogs.transmit(link, io.BytesIO())
    except OSError:
        pass
    else:
        raise AssertionError('Followed a symlink')


def portal_save():
    from gi.repository import GLib
    import io
    import threading
    dialogs = module('claude-native-dialogs')
    portal = dialogs.Portal.__new__(dialogs.Portal)
    portal.active = lambda: True
    for rename in (False, True):
        def save_as(code, paths):
            assert code == 0
            path, = paths
            assert path.name == '结果.txt'
            if rename:
                tmp = path.with_suffix('.crdownload')
                tmp.write_bytes(b'final')
                path.touch()
                def publish():
                    tmp.replace(path)
                    return False
                GLib.timeout_add(150, publish)
            else:
                path.write_bytes(b'direct')
        portal.reply = save_as
        errors = []
        def worker():
            try:
                portal.save('结果.txt')
            except Exception as exc:
                errors.append(exc)
        output = io.BytesIO()
        with patch.object(dialogs, 'prompt'), patch.object(dialogs, 'sys') as streams:
            streams.stdin.buffer = io.BytesIO(b'save\nsaved\n')
            streams.stdout.buffer = output
            task = threading.Thread(target=worker, daemon=True)
            task.start()
            deadline = time.monotonic() + 5
            while task.is_alive() and time.monotonic() < deadline:
                GLib.MainContext.default().iteration(False)
                time.sleep(.01)
            assert not errors and not task.is_alive(), errors
            assert base64.b64decode(output.getvalue().splitlines()[0]) == (b'final' if rename else b'direct')
            assert not list((Path.home() / 'Downloads/Imports').glob('.save-*'))


def desktop_drop(sample=None):
    """Drive real XDND on the private X server, substituting GTK for Claude."""
    from gi.repository import Gdk, Gtk
    window = Gtk.Window()
    window.set_default_size(500, 400)
    window.add(Gtk.Label(label='Claude-WSL  /  XDND'))
    window.move(0, 0)
    window.drag_dest_set(Gtk.DestDefaults.ALL, [Gtk.TargetEntry.new('text/uri-list', 0, 1),
                                                Gtk.TargetEntry.new('text/html', 0, 3),
                                                Gtk.TargetEntry.new('text/plain;charset=utf-8', 0, 2)],
                         Gdk.DragAction.COPY)
    received = []
    window.connect('drag-data-received', lambda w, ctx, x, y, data, info, stamp:
                   received.append(data.get_uris() if info == 1 else data.get_data()))
    window.show_all()
    if sample:
        # Only inspect this test window. Never capture the desktop or persist pixels.
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline:
            while Gtk.events_pending():
                Gtk.main_iteration_do(False)
            pixels = Gdk.pixbuf_get_from_window(window.get_window(), 0, 0, 500, 400)
            if pixels and len(set(pixels.get_pixels()[::pixels.get_n_channels()])) > 1:
                break
            time.sleep(.02)
        else:
            raise TimeoutError('Missing GTK frame')
    xid = window.get_window().get_xid()
    window.get_display().sync()
    driver = r"""
import base64, os, runpy, sys
from pathlib import Path
src = runpy.run_path(sys.argv[1])
files = runpy.run_path(sys.argv[2])
src['gui']['configure'] = lambda mode: None
Drop = src['Drop']
Drop.identify = lambda self: ((int(sys.argv[3]), os.getpid(), 'Claude'), (0,0,500,400), (0,0,500,400))
with Drop() as drop:
    with os.fdopen(0, 'rb', buffering=0) as stream:
        try:
            if drop.hover(stream, Path.home(), files['line'], files['relative'], files['BATCH']):
                assert sys.argv[4] in ('text', 'rich', 'ole-text', 'ole-html')
                sys.exit(0)
        except ValueError:
            assert sys.argv[4] == 'cancel' and drop.entered and not any(p.exists() for p in drop.paths)
        else:
            if sys.argv[4] == 'ole-files':
                version, batch, action, count = files['line'](stream).split()
                assert (version, batch, action, count) == (files['VERSION'], drop.batch, 'copy', '2')
                paths = files['store'](stream, Path.home(), 'imports', batch, 2, drop.current)
                assert paths[0].read_bytes().startswith(b'\x89PNG\r\n\x1a\n')
                assert paths[1].read_bytes()[:3] == bytes([0, 42, 255])
                drop.deliver(paths)
                sys.exit(0)
            assert sys.argv[4] == 'drop'
            drop.paths[0].parent.mkdir(parents=True)
            (drop.paths[0] / 'empty').mkdir(parents=True)
            (drop.paths[0] / 'nested.txt').write_text('nested')
            for path in drop.paths[1:]:
                path.write_text('sample')
            drop.deliver(drop.paths)
"""
    @contextmanager
    def source(action):
        cmd = [sys.executable, '-B', '-c', driver, str(LINUX / 'claude-desktop-drop'),
               str(LINUX / 'claude-clipboard-files'), str(xid), action]
        with subprocess.Popen(cmd, stdin=subprocess.PIPE) as peer:
            try:
                yield peer
                peer.stdin.close()
                until = time.monotonic() + 8
                while peer.poll() is None and time.monotonic() < until:
                    while Gtk.events_pending():
                        Gtk.main_iteration_do(False)
                    time.sleep(.005)
                assert peer.poll() == 0
            finally:
                if peer.poll() is None:
                    peer.kill()

    batch = '20261227-120000-' + 'a' * 32
    names = ['项目 #1', '中文.txt'] + [f'{n}.txt' for n in range(63)]
    wire = f'hover {batch} {len(names)}\n'.encode() + b''.join(base64.b64encode(n.encode()) + b'\n' for n in names)
    try:
        text = ('拖放中文 abc https://example.invalid/demo\n' * 26000).encode()
        assert len(text) > 1024 * 1024
        rich = '<code>Code</code> <a href="https://example.invalid/">链接</a>'.encode()
        fallback = 'Code 链接'.encode()
        for action in ('cancel', 'drop', 'text', 'rich'):
            with source(action) as peer:
                if action in ('cancel', 'drop'):
                    peer.stdin.write(wire + (b'move' if action == 'cancel' else b'drop') + b' 50000 50000\n')
                else:
                    if action == 'rich':
                        header = f'rich {batch} {len(fallback)} 50000 50000 {len(rich)}\n'
                        peer.stdin.write(header.encode() + fallback + rich)
                    elif action == 'text':
                        peer.stdin.write(f'text {batch} {len(text)} 50000 50000\n'.encode() + text)
            if action == 'cancel':
                assert not received
        imports = Path.home() / 'Downloads/Imports'
        expected = [[(imports / batch / n).as_uri() for n in names], text, rich]
        if sample:
            with source('ole-text') as peer:
                content = sample['text'].encode()
                peer.stdin.write(f'text {batch} {len(content)} 50000 50000\n'.encode() + content)
            with source('ole-html') as peer:
                content = base64.b64decode(sample['html'], validate=True)
                peer.stdin.write(f'rich {batch} 0 50000 50000 {len(content)}\n'.encode() + content)
            copy = base64.b64decode(sample['wire'], validate=True)
            copy_id = copy.split(b'\n', 1)[0].split()[1].decode('ascii')
            leaves = ['image.png', 'test.png']
            with source('ole-files') as peer:
                peer.stdin.write(f'hover {copy_id} 2\n'.encode())
                for leaf in leaves:
                    peer.stdin.write(base64.b64encode(leaf.encode()) + b'\n')
                peer.stdin.write(b'drop 50000 50000\n' + copy)
            expected.extend([b'https://example.invalid/drop', '<b>test 中</b>'.encode(),
                             [(imports / copy_id / n).as_uri() for n in leaves]])
        assert received == expected
    finally:
        window.destroy()


def private_display():
    home = Path.home()
    if not (os.environ.get('GDK_BACKEND') == 'x11' and 'WAYLAND_DISPLAY' not in os.environ
            and re.fullmatch(r':[4-9]\d{3}|:1[0-3]\d{3}', os.environ.get('DISPLAY', ''))
            and os.environ.get('XAUTHORITY') == str(home / 'Xauthority')
            and os.environ.get('XDG_RUNTIME_DIR') == str(home)
            and (home / 'display.sock').is_socket() and (home / 'Xauthority').is_file()):
        raise RuntimeError('Refusing non-test display')


def test(root, sample=None):
    private_display()
    import gi
    gi.require_version('Gtk', '3.0')
    gi.require_version('Gdk', '3.0')
    from gi.repository import Gtk
    assert Gtk.init_check()[0]
    (root / 'netns-id').write_text(os.readlink('/proc/self/ns/net'))
    native_dialogs(root)
    native_input(root)
    portal_save()
    desktop_drop(sample)
    if sample is None:
        installation(root)
        icons(root)
        claude_storage(root)
        routing(root)
    clipboard()
    print('Xfce GTK and clipboard checks passed')


def private_session(command, live=False, config=None):
    if os.geteuid() == 0:
        raise SystemExit('Run as an ordinary user.')
    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder)
        auth = root / 'Xauthority'
        auth.touch(mode=0o600)
        display = ':' + str(4000 + secrets.randbelow(10000))
        env = dict(HOME=folder, PATH='/usr/bin:/bin', XDG_RUNTIME_DIR=folder, DISPLAY=display,
                   LANG='C.UTF-8', XAUTHORITY=str(auth), NO_AT_BRIDGE='1', GDK_BACKEND='x11')
        if live:
            proxy = 'http://127.0.0.1:3128'
            env.update(HTTP_PROXY=proxy, HTTPS_PROXY=proxy, http_proxy=proxy, https_proxy=proxy,
                       XDG_CONFIG_HOME=str(config), NO_PROXY='127.0.0.1,localhost', no_proxy='127.0.0.1,localhost',
                       ELECTRON_OZONE_PLATFORM_HINT='x11', XDG_CURRENT_DESKTOP='GNOME')
        else:
            env['CLAUDE_XFCE_TRIAL'] = '1'
        subprocess.run(['xauth', '-f', str(auth), 'add', display, '.', secrets.token_hex(16)], env=env, check=True)
        sock = root / 'display.sock'
        with subprocess.Popen(['Xtigervnc', display, '-geometry', '1024x768', '-depth', '24',
                               '-rfbport', '-1', '-rfbunixpath', str(sock), '-rfbunixmode', '0600',
                               '-nolisten', 'tcp', '-auth', str(auth), '-AcceptCutText=0', '-SendCutText=0'],
                              env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) as server:
            try:
                for _ in range(100):
                    if sock.is_socket():
                        break
                    assert server.poll() is None
                    time.sleep(.05)
                if not sock.is_socket() or server.poll() is not None:
                    raise RuntimeError('Private X server unavailable')
                subprocess.run(['dbus-run-session', '--', *command], env=env, check=True, timeout=110 if live else 55)
            finally:
                server.terminate()


if __name__ == '__main__':
    if sys.argv[1:] == ['--inside']:
        test(Path.home())
    else:
        private_session([sys.executable, '-B', str(Path(__file__).resolve()), '--inside'])
