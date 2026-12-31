"""Load the actual chooser and its sibling from the offline background bundle."""
import base64
from configparser import ConfigParser
import io
import json
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
from unittest.mock import Mock, patch

MODULE = Path(__file__).resolve().parents[1]
ROOT = MODULE.parents[1]


def check_defaults():
    manifest = json.loads((ROOT / 'work/rebuild/guest/files.json').read_bytes())
    for name in ('profile', 'config'):
        row, = [r for r in manifest if r['path'] == '/home/claude/.config/fcitx5/' + name]
        assert row['source'] == 'modules/input-method/linux/fcitx5-' + name
        assert (row['component'], row['owner'], row['group'], row['mode']) == ('gui', 'claude', 'claude', '600')
    config = ConfigParser()
    config.read([MODULE / 'linux/fcitx5-profile', MODULE / 'linux/fcitx5-config'])
    assert config['Groups/0']['DefaultIM'] == 'pinyin'
    assert [config[f'Groups/0/Items/{i}']['Name'] for i in (0, 1)] == ['keyboard-us', 'pinyin']
    assert config['Hotkey/TriggerKeys']['0'] == 'Control+space'
    assert not config.getboolean('Behavior', 'ActiveByDefault')
    assert config['Behavior']['ShareInputState'] == 'No'


def check_launch():
    launch = runpy.run_path(str(ROOT / 'work/linux/claude_launch.py'))['launch']
    with patch.object(os, 'geteuid', return_value=1000, create=True), patch.object(
            os, 'readlink', return_value='isolated'), patch.object(Path, 'read_text', return_value='isolated'), patch(
            'subprocess.run') as init, patch('os.execv') as execute:
        for native in ('0', '1'):
            with patch.dict(os.environ, CLAUDE_NATIVE_DIALOGS=native, WAYLAND_DISPLAY='test'):
                launch('claude', [])
                init.assert_called_with(['/usr/local/bin/claude-input-method'], check=True)
                assert 'WAYLAND_DISPLAY' not in os.environ
                assert os.environ['XDG_RUNTIME_DIR'] == '/run/claude-workspace/input-method'
                command = execute.call_args.args[1]
                assert ('/usr/local/libexec/claude-native-dialogs' in command) == (native == '1')
                assert ('/usr/bin/dbus-run-session' in command) == (native == '1')
        execute.reset_mock()
        init.side_effect = subprocess.CalledProcessError(23, 'init')
        with patch.dict(os.environ, CLAUDE_NATIVE_DIALOGS='1'):
            try:
                launch('claude', [])
            except subprocess.CalledProcessError as error:
                assert error.returncode == 23
            else:
                raise AssertionError('Ignored failed input initialization')
        execute.assert_not_called()


def check_project_selection(dialogs, root):
    mount = '/run/claude-projects/' + 'a' * 32
    info = f'1 0 0:1 / {mount} ro - 9p project\\040folder ro\n'
    with patch.object(Path, 'read_text', return_value=info + info.replace('9p', 'tmpfs')):
        projects = list(dialogs.mounted_projects())
    assert projects == [('project folder', Path(mount))]
    wire = io.BytesIO(b'project 0\n.\nproject 1\n.\n!\n')
    assert dialogs.receive(wire, root, lambda: True, projects) == [Path(mount)]
    try:
        dialogs.receive(wire, root, lambda: True, projects)
    except ValueError:
        assert wire.read() == b'!\n'
    else:
        raise AssertionError('Accepted unknown project')


def check_private(root):
    bundle = runpy.run_path(str(ROOT / 'work/tests/background-desktop.py'))['bundle']
    for name, data in json.loads(bundle(b'')).items():
        path = root / name
        assert root in path.resolve().parents
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(base64.b64decode(data))
    suite = runpy.run_path(str(root / 'work/tests/test-xfce-desktop.py'))
    load = runpy.run_path(str(root / 'modules/input-method/tests/native.py'))['load_dialogs']
    gi = Mock()
    gi.GLib.Error = RuntimeError
    with patch.dict(sys.modules, {'gi.repository': gi}):
        dialogs = load(root, suite['LINUX'], suite['module'])
    config = root / '.config/fcitx5'
    config.mkdir(parents=True)
    (config / 'config').write_bytes(b'custom')
    (config / 'profile').write_bytes(b'profile')
    portal = Mock()
    for owner, expected in [(42, 'fcitx'), (99, 'xim'), (None, 'xim')]:
        portal.dbus.return_value = owner
        daemon = Mock(pid=42)
        daemon.poll.return_value = None
        if owner == 99:
            daemon.wait.side_effect = [subprocess.TimeoutExpired('fcitx5', 3), 0]
        with patch.object(Path, 'home', return_value=root), patch.dict(
                os.environ, DBUS_SESSION_BUS_ADDRESS='unix:path=/mock/private'), patch(
                'subprocess.Popen', return_value=daemon) as popen:
            with dialogs.input_method(portal) as selected:
                assert selected == expected
                if selected == 'fcitx':
                    check_project_selection(dialogs, root)
                    if sys.platform == 'linux':
                        suite['native_dialogs'](root, dialogs)
                portal.dbus.assert_called_with('GetConnectionUnixProcessID', '(s)', ('org.fcitx.Fcitx5',))
                assert popen.call_args.args[0] == ['/usr/bin/fcitx5', '--disable=wayland,cloudpinyin,xim']
                env = popen.call_args.kwargs['env']
                assert env['DBUS_SESSION_BUS_ADDRESS'] == 'unix:path=/mock/private'
                private = Path(env['XDG_CONFIG_HOME']) / 'fcitx5'
                assert private != config and (private / 'profile').read_bytes() == b'profile'
                assert (private / 'config').read_bytes() == b'custom'
                (private / 'config').write_bytes(b'changed')
            daemon.terminate.assert_called_once()
            assert daemon.kill.called == (owner == 99)
            assert not private.parent.exists() and (config / 'config').read_bytes() == b'custom'
    with patch.object(Path, 'home', return_value=root), patch('subprocess.Popen', side_effect=FileNotFoundError):
        with dialogs.input_method(portal) as selected:
            assert selected == 'xim'


if __name__ == '__main__':
    check_defaults()
    check_launch()
    with tempfile.TemporaryDirectory() as temp:
        check_private(Path(temp).resolve())
    print('Input defaults and private session checks passed')
