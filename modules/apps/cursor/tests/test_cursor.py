"""Run the real scripts with a private home and a stand-in session. No application or desktop."""
import configparser
import json
import os
from pathlib import Path
import re
import runpy
import shutil
import socket
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[4]
ROWS = json.loads((ROOT / 'work/rebuild/guest/files.json').read_bytes())
SOURCES = runpy.run_path(str(ROOT / 'work/rebuild/guest/deploy.py'))['source_names'](ROWS)
INSTALLED = {r['path']: ROOT / SOURCES[r['source']] for r in ROWS}
CURSOR = '/usr/local/bin/cursor-desktop-isolated'
DEVIN = '/home/claude/.local/bin/devin-desktop-isolated'
SESSION = '/usr/local/libexec/claude-trial-session'
SHOW = '#!/bin/bash\nprintf "%s\\0" "$DISPLAY" "$HTTPS_PROXY" "${WAYLAND_DISPLAY-unset}" "$@"\n'


class Case(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve() / 'home'
        self.home.mkdir()

    def executable(self, path, text):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding='utf-8')
        path.chmod(0o755)
        return path


class Launch(Case):
    def setUp(self):
        super().setUp()
        self.state = self.home.parent / 'state'
        self.runtime = self.state / 'input-method/trial-desktop'
        self.runtime.mkdir(parents=True)
        (self.state / 'netns-id').write_text(os.readlink('/proc/self/ns/net') + '\n')
        self.cursor = self.home.parent / 'cursor-app'
        self.devin = self.home / '.local/opt/devin-desktop/3.12.32/usr/share/devin-desktop/devin-desktop'
        self.session = self.executable(self.home.parent / 'session', 'read -r _\n')
        for path in (CURSOR, DEVIN):
            script = INSTALLED[path].read_text(encoding='utf-8')
            for old, new in {
                'os.geteuid() == 0': 'False',
                "Path('/run/claude-workspace')": f'Path({str(self.state)!r})',
                "'/usr/share/cursor/cursor'": repr(str(self.cursor)),
                f"b'{SESSION}'": repr(os.fsencode(self.session)),
                "'/usr/local/libexec'": repr(str(INSTALLED['/usr/local/libexec/claude_launch.py'].parent)),
            }.items():
                self.assertIn(old, script)
                script = script.replace(old, new)
            self.executable(self.home.parent / Path(path).name, script)

    def run_app(self, name, *args):
        return subprocess.run(['/usr/bin/python3', '-B', str(self.home.parent / name), *args], text=True,
                              capture_output=True, env={'HOME': str(self.home), 'PATH': '/usr/bin:/bin',
                                                        'WAYLAND_DISPLAY': 'wayland-0'})

    def start_session(self):
        for number in range(109, 89, -1):
            x11 = socket.socket(socket.AF_UNIX)
            self.addCleanup(x11.close)
            try:
                x11.bind(f'\0/tmp/.X11-unix/X{number}')
                break
            except OSError:
                continue
        else:
            self.skipTest('No free display number')
        x11.listen()
        bus = socket.socket(socket.AF_UNIX)
        self.addCleanup(bus.close)
        bus.bind(str(self.runtime / 'bus'))
        bus.listen()
        (self.runtime / 'Xauthority').touch()
        process = subprocess.Popen(['/bin/bash', str(self.session)], stdin=subprocess.PIPE, env={
            'DISPLAY': f':{number}', 'XDG_RUNTIME_DIR': str(self.runtime),
            'XAUTHORITY': str(self.runtime / 'Xauthority'),
            'XDG_CONFIG_HOME': str(self.home / '.config/claude-trial-desktop'),
            'DBUS_SESSION_BUS_ADDRESS': f'unix:path={self.runtime}/bus'})
        self.addCleanup(process.communicate)
        return f':{number}'

    def refused(self, result, code, message):
        self.assertEqual((result.returncode, result.stdout), (code, ''), result.stderr)
        self.assertIn(message, result.stderr)

    def test_missing_application(self):
        for name, label in {'cursor-desktop-isolated': 'Cursor', 'devin-desktop-isolated': 'Devin'}.items():
            self.refused(self.run_app(name, '--new-window'), 1, label + ' 还没有安装')
            self.assertFalse((self.home / '.local/state').exists())
            # The Windows launcher asks for the desktop first and starts it on 20.
            self.refused(self.run_app(name, '--check-desktop'), 20, 'Xfce desktop is not ready')

    def test_refusals(self):
        self.executable(self.cursor, SHOW)
        self.executable(self.devin, SHOW)
        for args in (['--no-proxy-server'], ['--open-url', 'https://example.invalid'], ['--open-url', 'devin://x'],
                     ['--check-desktop', '/tmp']):
            result = self.run_app('cursor-desktop-isolated', *args)
            self.assertEqual((result.returncode, result.stdout), (1, ''))
        self.refused(self.run_app('cursor-desktop-isolated', '--open-url'), 1, 'Missing application link')
        self.refused(self.run_app('devin-desktop-isolated', '--open-url', 'cursor://x'), 1, 'Devin application link')
        self.refused(self.run_app('cursor-desktop-isolated'), 20, 'Xfce desktop is not ready')
        (self.state / 'netns-id').write_text('net:[1]\n')
        self.refused(self.run_app('cursor-desktop-isolated'), 1, 'isolated workspace network')

    def test_two_names(self):
        display = self.start_session()
        for name, label, link, binary in [('cursor-desktop-isolated', 'Cursor', 'cursor://a?b=1', self.cursor),
                                          ('devin-desktop-isolated', 'Devin', 'devin://a?b=1', self.devin)]:
            self.executable(binary, SHOW)
            self.assertEqual(self.run_app(name, '--check-desktop').stdout, f'Xfce desktop ready: {display}\n')
            args = ['--open-url', link, '/tmp/中文 文件']
            result = self.run_app(name, *args)
            self.assertEqual(result.returncode, 0, result.stderr)
            shown = result.stdout.split('\0')[:-1]
            self.assertEqual(shown[:4], [display, 'http://127.0.0.1:3128', 'unset',
                                         f'--user-data-dir={self.home}/.config/{label}-WSLg'])
            self.assertIn('--proxy-server=http://127.0.0.1:3128', shown)
            self.assertEqual(shown[-3:], args)
            record = self.home / f'.local/state/{label.lower()}-xfce/session.json'
            self.assertEqual(record.stat().st_mode & 0o777, 0o600)
            self.assertEqual(json.loads(record.read_text())['display'], display)

    def test_running_outside_xfce(self):
        self.start_session()
        shutil.copy('/bin/sleep', self.cursor)
        running = subprocess.Popen([self.cursor, '60'])
        self.addCleanup(running.wait)
        self.addCleanup(running.kill)
        profile = self.home / '.config/Cursor-WSLg'
        profile.mkdir(parents=True)
        (profile / 'code.lock').write_text(str(running.pid))
        self.refused(self.run_app('cursor-desktop-isolated'), 21, 'normally exit the standalone Linux Cursor')


class ExtensionBackup(Case):
    def setUp(self):
        super().setUp()
        self.ext = self.home / 'extensions'
        self.lists = self.ext / 'extensions.json'
        for name in ('a.one-1', 'b.two-1'):
            self.add(name)
        self.write_list('a.one-1', 'b.two-1')

    def add(self, name):
        (self.ext / name).mkdir(parents=True)
        (self.ext / name / 'package.json').write_text(name)

    def write_list(self, *names):
        self.lists.write_text(json.dumps([
            {'identifier': {'id': n.rsplit('-', 1)[0]}, 'relativeLocation': n} for n in names]))

    def listed(self):
        return [e['relativeLocation'] for e in json.loads(self.lists.read_text())]

    def backup(self, code, *args):
        result = subprocess.run(['/usr/bin/python3', '-I', INSTALLED['/home/claude/.local/bin/cursor-ext-backup'],
                                 *args], text=True, capture_output=True, env={
            'HOME': str(self.home), 'PATH': '/usr/bin:/bin', 'CURSOR_EXT_DIR': str(self.ext),
            'CURSOR_USER_DATA': str(self.home / 'user'), 'CURSOR_EXT_BACKUP_ROOT': str(self.home / 'backup')})
        self.assertEqual(result.returncode, code, result.stdout + result.stderr)
        return result.stdout

    def test_restore(self):
        self.backup(2, 'restore')
        self.backup(0)
        self.backup(0, 'check')
        shutil.rmtree(self.ext / 'a.one-1')
        self.write_list('a.one-1')  # b was removed on purpose.
        shutil.rmtree(self.ext / 'b.two-1')
        (self.ext / '.obsolete').write_text('{"a.one-1":true,"other-1":true}')
        self.assertIn('MISSING', self.backup(1, 'check'))
        self.assertIn('REFUSED', self.backup(2))
        before = self.lists.read_bytes()
        self.assertIn('Dry run', self.backup(0, 'restore', '-n'))
        self.assertEqual((self.lists.read_bytes(), (self.ext / 'a.one-1').exists()), (before, False))
        self.backup(0, 'restore')
        self.assertEqual((self.ext / 'a.one-1/package.json').read_text(), 'a.one-1')
        self.assertEqual(json.loads((self.ext / '.obsolete').read_text()), {'other-1': True})
        self.assertEqual((self.listed(), (self.ext / 'b.two-1').exists()), (['a.one-1'], False))
        self.backup(0, 'restore', '--all')
        self.assertEqual((self.listed(), (self.ext / 'b.two-1').exists()), (['a.one-1', 'b.two-1'], True))

    def test_not_in_backup(self):
        self.backup(0)
        self.write_list('a.one-1', 'b.two-1', 'c.three-1')
        self.assertIn('NOT IN BACKUP: [default] c.three-1', self.backup(3, 'restore'))
        self.assertEqual(self.listed(), ['a.one-1', 'b.two-1', 'c.three-1'])


class Files(Case):
    def test_jdtls(self):
        def run(*args):
            return subprocess.run(['bash', INSTALLED['/home/claude/.local/bin/jdtls'], *args], text=True,
                                  capture_output=True, cwd=self.home, env={'HOME': str(self.home), 'PATH': '/usr/bin:/bin'})
        result = run()
        self.assertEqual((result.returncode, result.stdout), (127, ''))
        self.assertIn('redhat.java extension not found', result.stderr)
        for version in ('1.9.0', '1.10.0'):
            ext = self.home / f'.cursor/extensions/redhat.java-{version}-linux-x64'
            self.executable(ext / 'jre/21/bin/java', '')
            self.executable(ext / 'lombok/lombok-1.jar', '')
            self.executable(ext / 'server/bin/jdtls', 'import sys\nprint("\\0".join(sys.argv))\n')
        result = run('--flag', 'a b')
        self.assertEqual(result.returncode, 0, result.stderr)
        values = result.stdout.rstrip('\n').split('\0')
        self.assertEqual((values[0], values[2]), (f'{ext}/server/bin/jdtls', f'{ext}/jre/21/bin/java'))
        self.assertEqual(values[-2:], ['--flag', 'a b'])

    def test_desktop_entries(self):
        self.assertEqual(INSTALLED[CURSOR], INSTALLED[DEVIN])
        apps, icons = '/home/claude/.local/share/applications/', '/home/claude/Desktop/'
        self.assertEqual(INSTALLED[apps + 'cursor-wslg.desktop'], INSTALLED[icons + 'trial-cursor-linux.desktop'])
        self.assertEqual(INSTALLED[apps + 'devin-desktop.desktop'], INSTALLED[icons + 'devin-desktop.desktop'])
        for name, command in {'cursor-wslg': CURSOR + ' --new-window %F', 'cursor-wslg-url': CURSOR + ' --open-url %U',
                              'devin-desktop': DEVIN + ' %F'}.items():
            parser = configparser.RawConfigParser()
            parser.optionxform = str
            parser.read_string(INSTALLED[f'{apps}{name}.desktop'].read_text(encoding='utf-8'))
            self.assertEqual(parser['Desktop Entry']['Exec'], command)

    def test_package_source(self):
        source = INSTALLED['/etc/apt/sources.list.d/cursor.sources'].read_text()
        fields = dict(re.findall(r'^([\w-]+): (.+)$', source, re.M))
        self.assertTrue(fields['URIs'].startswith('https://'))
        self.assertNotIn('Trusted', fields)
        key = INSTALLED[fields['Signed-By']].read_bytes()
        self.assertTrue(key[0] & 0x80, 'apt needs a binary keyring')


if __name__ == '__main__':
    unittest.main()
