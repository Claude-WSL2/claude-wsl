"""Shared Chromium arguments and X11 settings for isolated desktop apps."""
import os
from pathlib import Path
import subprocess
import sys

CLAUDE = '/usr/lib/claude-desktop/claude-desktop'
CODEX = '/usr/bin/chatgpt'
PROXY = 'http://127.0.0.1:3128'


def chromium_args():
    return ['--ozone-platform=x11', '--proxy-server=' + PROXY,
            '--proxy-bypass-list=localhost;127.0.0.1;[::1]']


def desktop_command(role, args):
    binary = {'claude': CLAUDE, 'codex': CODEX}[role]
    if any(not value.startswith((role + '://', 'file://', '/')) for value in args):
        raise SystemExit('Only local paths and application links are accepted.')
    storage = ['--password-store=basic'] if role == 'claude' else []
    return [binary, *storage, *chromium_args(), *args]


def x11(env):
    env.update(GDK_BACKEND='x11', ELECTRON_OZONE_PLATFORM_HINT='x11')
    env.pop('WAYLAND_DISPLAY', None)


def launch(mode, args):
    if os.geteuid() == 0 or os.readlink('/proc/self/ns/net') != Path(
            '/run/claude-workspace/netns-id').read_text().strip():
        raise SystemExit('Use the isolated workspace launcher.')
    if mode == 'chrome':
        flags = chromium_args()
        flags.insert(1, '--user-data-dir=' + str(Path.home() / '.config/google-chrome-claude-workspace'))
        command = ['/usr/bin/google-chrome-stable', *flags, *args]
    elif mode == 'trial':
        command = desktop_command('claude', args)
    else:
        command = desktop_command(mode, args)
        x11(os.environ)
        os.environ['XDG_RUNTIME_DIR'] = '/run/claude-workspace/input-method'
        if mode == 'claude':
            os.environ['XDG_CURRENT_DESKTOP'] = 'GNOME'
        subprocess.run(['/usr/local/bin/claude-input-method'], check=True)
        if mode == 'claude' and os.environ.get('CLAUDE_NATIVE_DIALOGS') == '1':
            command = ['/usr/bin/dbus-run-session', '--', '/usr/bin/python3', '-I',
                       '/usr/local/libexec/claude-native-dialogs', *command]
    os.execv(command[0], command)


if __name__ == '__main__':
    launch(sys.argv[1], sys.argv[2:])
