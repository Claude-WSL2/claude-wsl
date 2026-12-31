"""Local file and link handlers for the isolated workspace."""
import os
from pathlib import Path
import subprocess
import sys
from urllib.parse import unquote, urlsplit


def fail(message):
    print(message, file=sys.stderr)
    raise SystemExit(1)


def choose_handler(value):
    parsed = urlsplit(value)
    if parsed.scheme in ('http', 'https'):
        return ['/usr/local/bin/claude-browser', value]
    if parsed.scheme == 'claude':
        return ['/usr/local/bin/claude-desktop', value]
    if parsed.scheme == 'codex':
        return ['/usr/local/bin/codex-desktop-isolated', value]
    if parsed.scheme == 'file':
        if parsed.netloc not in ('', 'localhost'):
            fail('Remote file URLs are not supported by this local viewer.')
        value = unquote(parsed.path)
    elif parsed.scheme:
        fail('No local handler is configured for this URL scheme.')
    path = Path(value).expanduser().resolve(strict=True)
    if path.is_dir():
        return ['/usr/local/bin/claude-files', str(path)]
    if not path.is_file():
        fail('This path is not a regular file or directory.')
    mime = subprocess.check_output(
        ['/usr/bin/file', '--brief', '--mime-type', '--', str(path)],
        text=True,
    ).strip()
    if mime == 'application/pdf':
        return ['/usr/bin/evince', '--', str(path)]
    if mime in ('text/html', 'application/xhtml+xml'):
        return ['/usr/local/bin/claude-browser', path.as_uri()]
    if mime.startswith('image/'):
        return ['/usr/bin/ristretto', '--', str(path)]
    if mime.startswith(('audio/', 'video/')) or mime == 'application/ogg':
        return ['/usr/bin/mpv', '--', str(path)]
    if mime.startswith('text/') or mime in (
        'application/json', 'application/xml', 'application/javascript',
        'application/x-shellscript', 'application/x-empty', 'inode/x-empty',
    ):
        return ['/usr/bin/mousepad', '--', str(path)]
    fail('No local viewer is configured for file type: ' + mime)


def open_local(commands):
    os.environ.update({
        'DBUS_SESSION_BUS_ADDRESS': 'unix:path=/run/claude-workspace/input-method/bus',
        'XDG_RUNTIME_DIR': '/run/claude-workspace/input-method',
        'GDK_BACKEND': 'x11',
        'GALLIUM_DRIVER': 'd3d12',
        'QT_QPA_PLATFORM': 'xcb',
        'GTK_IM_MODULE': 'fcitx',
        'QT_IM_MODULE': 'fcitx',
        'XMODIFIERS': '@im=fcitx',
        'MOZ_ENABLE_WAYLAND': '0',
    })
    os.environ.pop('WAYLAND_DISPLAY', None)
    subprocess.run(['/usr/local/bin/claude-input-method'], check=True)
    if len(commands) == 1:
        os.execv(commands[0][0], commands[0])
    processes = [subprocess.Popen(command) for command in commands]
    statuses = [process.wait() for process in processes]
    raise SystemExit(0 if all(status == 0 for status in statuses) else 1)
