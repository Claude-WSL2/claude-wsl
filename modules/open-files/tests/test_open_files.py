"""Exercise the installed entry points without a desktop, WSL or network."""
from contextlib import redirect_stdout, redirect_stderr
from io import StringIO
import json
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch, Mock

ROOT = Path(__file__).resolve().parents[3]
GUEST = ROOT / 'work/rebuild/guest'
ROWS = json.loads((GUEST / 'files.json').read_bytes())
SOURCES = runpy.run_path(str(GUEST / 'deploy.py'))['source_names'](ROWS)
INSTALLED = {r['path']: ROOT / SOURCES[r['source']] for r in ROWS}
BIN = '/usr/local/bin/'
LIB = '/usr/local/libexec/'
ENTRY = INSTALLED[BIN + 'claude-open-file']
sys.path.insert(0, str(INSTALLED[LIB + 'claude_open_files.py'].parent))
sys.path.insert(0, str(INSTALLED[LIB + 'claude_trial_launch.py'].parent))
import claude_open_files as handlers
import claude_trial_launch as trial


class OpenFiles(unittest.TestCase):
    def test_handlers(self):
        self.assertEqual(Path(handlers.__file__), INSTALLED[LIB + 'claude_open_files.py'])
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        folder = Path(tmp.name).resolve()
        item = folder / '中文 文件 #1'
        item.touch()
        previous = Path.cwd()
        os.chdir(folder)
        self.addCleanup(os.chdir, previous)
        self.assertEqual(handlers.choose_handler('.'), [BIN + 'claude-files', str(folder)])
        uri = 'file:' + item.as_uri().rsplit('/', 1)[1]
        for mime, app in [('application/pdf', 'evince'), ('image/png', 'ristretto'),
                          ('audio/ogg', 'mpv'), ('video/mp4', 'mpv'), ('application/json', 'mousepad'),
                          ('text/plain', 'mousepad'), ('text/html', 'claude-browser')]:
            with patch.object(subprocess, 'check_output', return_value=mime) as check:
                expected = ([BIN + app, item.as_uri()] if app == 'claude-browser'
                            else ['/usr/bin/' + app, '--', str(item)])
                self.assertEqual(handlers.choose_handler(uri), expected)
                check.assert_called_once_with(['/usr/bin/file', '--brief', '--mime-type', '--', str(item)], text=True)
        with patch.object(subprocess, 'check_output', return_value='application/octet-stream'), \
                redirect_stderr(StringIO()), self.assertRaises(SystemExit):
            handlers.choose_handler(str(item))

    def test_registrations(self):
        home = '/home/claude/.local/share/'
        service = INSTALLED[home + 'dbus-1/services/org.freedesktop.FileManager1.service']
        self.assertIn('Exec=/usr/local/bin/claude-files --gapplication-service', service.read_text().splitlines())
        defaults = INSTALLED['/home/claude/.config/mimeapps.list'].read_text().splitlines()
        for desktop, command in [('claude-local-viewer', 'claude-open-file'), ('claude-files', 'claude-files'),
                                 ('claude-firefox', 'claude-browser')]:
            name = desktop + '.desktop'
            lines = INSTALLED[home + 'applications/' + name].read_text().splitlines()
            self.assertIn('Exec=' + BIN + command + ' %U', lines)
            types = next(line for line in lines if line.startswith('MimeType=')).split('=')[1]
            for mime in types.rstrip(';').split(';'):
                row = next(line for line in defaults if line.startswith(mime + '='))
                self.assertIn(name, row.split('=')[1].split(';'))

    def entry(self, args, status=0, uid=1000, namespace='expected', xfce=''):
        output = StringIO()
        with patch.object(sys, 'argv', [str(ENTRY), *args]), patch.object(sys, 'path', sys.path.copy()), \
                patch.dict(os.environ, CLAUDE_XFCE_TRIAL=xfce), \
                patch.object(Path, 'read_text', return_value='expected'), \
                patch.object(os, 'geteuid', create=True, return_value=uid), \
                patch.object(os, 'readlink', return_value=namespace), \
                patch.object(handlers, 'open_local', side_effect=AssertionError('unexpected launch')), \
                redirect_stdout(output), redirect_stderr(StringIO()), self.assertRaises(SystemExit) as end:
            exec(compile(ENTRY.read_bytes(), str(ENTRY), 'exec'), {})
        self.assertEqual(end.exception.code, status)
        return output.getvalue()

    def test_allowlist(self):
        links = ['https://example.invalid/中文 文件', 'http://example.invalid', 'claude://test', 'codex://test']
        self.assertEqual(json.loads(self.entry(['--check', *links])), [
            [BIN + app, link] for app, link in zip(
                ['claude-browser', 'claude-browser', 'claude-desktop', 'codex-desktop-isolated'], links)])
        for invalid in ['file://server/tmp/a', 'javascript:alert(1)', 'ftp://example.invalid', 'other://test']:
            self.entry([links[0], invalid], 1)
        self.entry([], 1)
        self.entry(['--check', links[0]], 1, uid=0)
        self.entry(['--check', links[0]], 1, namespace='other')

    def test_xfce(self):
        url = 'https://example.invalid/中文 文件'
        with patch.object(trial, 'prepare') as prepare, patch.object(trial, 'conflict', return_value=False), \
                patch.object(os, 'execv', side_effect=SystemExit(0)) as launch:
            self.entry([url], xfce='1')
            prepare.assert_called_once()
            launch.assert_called_once_with(trial.FIREFOX, [trial.FIREFOX, '--profile', str(trial.PROFILE), url])
        with patch.object(trial, 'prepare', side_effect=SystemExit(1)):
            self.entry([url], 1, xfce='1')

    def test_viewer_failure(self):
        commands = [['/usr/bin/mousepad', '--', '/tmp/中文 文件'], ['/usr/bin/mpv', '--', '/tmp/movie']]
        with patch.dict(os.environ, WAYLAND_DISPLAY='test'), patch.object(subprocess, 'run') as init, \
                patch.object(subprocess, 'Popen', side_effect=[Mock(wait=lambda: 0), Mock(wait=lambda: 1)]) as start:
            with self.assertRaises(SystemExit) as end:
                handlers.open_local(commands)
            self.assertEqual(end.exception.code, 1)
            self.assertNotIn('WAYLAND_DISPLAY', os.environ)
            init.assert_called_once_with([BIN + 'claude-input-method'], check=True)
            self.assertEqual([call.args[0] for call in start.call_args_list], commands)


if __name__ == '__main__':
    unittest.main()
