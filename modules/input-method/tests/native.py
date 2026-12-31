"""Exercise the real daemon on the private display of test-xfce-desktop."""
from functools import partial
from pathlib import Path
import subprocess
import shutil
import tempfile
from unittest.mock import patch


def load_dialogs(root, linux, module):
    with tempfile.TemporaryDirectory(dir=root) as folder:
        for name in ('claude-native-dialogs', 'claude-clipboard-files'):
            shutil.copyfile(linux / name, Path(folder) / name)
        modules = Path(__file__).resolve().parents[2]
        for helper in (modules / 'input-method/linux/claude-native-input.py',
                       modules / 'native-dialogs/linux/claude_dialog_transfer.py',
                       modules.parent / 'shared/file-transfer/linux/claude_file_transfer.py'):
            shutil.copyfile(helper, Path(folder) / helper.name)
        return module(str(Path(folder) / 'claude-native-dialogs'))


def native_input(root, dialogs):
    from gi.repository import Gio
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
    missing = partial(subprocess.Popen, executable=str(root / 'missing-fcitx'))
    with patch('subprocess.Popen', missing):
        with dialogs.input_method(portal) as module_name:
            assert module_name == 'xim'
