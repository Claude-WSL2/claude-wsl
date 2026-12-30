"""Private input daemon for Claude's FileChooser session."""
from contextlib import contextmanager
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

from gi.repository import Gio, GLib

FCITX = '/usr/bin/fcitx5'


@contextmanager
def input_method(portal):
    # dbus-run-session isolates the chooser from the desktop's Fcitx bus.
    # Keep the shared daemon as the only XIM owner and isolate config writes.
    with tempfile.TemporaryDirectory(prefix='claude-ime-') as tmp:
        folder = Path(tmp) / 'fcitx5'
        folder.mkdir(mode=0o700)
        for name in ('config', 'profile'):
            source = Path.home() / '.config/fcitx5' / name
            if source.is_file() and not source.is_symlink():
                shutil.copyfile(source, folder / name)
        try:
            daemon = subprocess.Popen(
                [FCITX, '--disable=wayland,cloudpinyin,xim'],
                env=dict(os.environ, XDG_CONFIG_HOME=tmp), stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except FileNotFoundError:
            yield 'xim'
            return
        try:
            service = ('org.fcitx.Fcitx5',)
            module = 'xim'
            for _ in range(40):
                if daemon.poll() is not None:
                    break
                try:
                    owner = portal.dbus('GetConnectionUnixProcessID', '(s)', service)
                except GLib.Error as error:
                    if not error.matches(Gio.dbus_error_quark(), Gio.DBusError.NAME_HAS_NO_OWNER):
                        raise
                    time.sleep(.05)
                    continue
                if owner == daemon.pid:
                    module = 'fcitx'
                break
            yield module
        finally:
            if daemon.poll() is None:
                daemon.terminate()
                try:
                    daemon.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    daemon.kill()
                    daemon.wait()
