"""Run the real entry points with private paths. No application, desktop or network."""
import configparser
import json
import os
from pathlib import Path
import re
import runpy
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[4]
ROWS = json.loads((ROOT / 'work/rebuild/guest/files.json').read_bytes())
SOURCES = runpy.run_path(str(ROOT / 'work/rebuild/guest/deploy.py'))['source_names'](ROWS)
INSTALLED = {r['path']: ROOT / SOURCES[r['source']] for r in ROWS}
ENTRY = '/usr/local/bin/codex-desktop-isolated'
MCP = '/home/claude/.local/bin/computer-use-linux-mcp'


def desktop(path):
    parser = configparser.RawConfigParser(strict=False)
    parser.optionxform = str
    parser.read_string(INSTALLED[path].read_text(encoding='utf-8'))
    return parser['Desktop Entry']


class OpenAI(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.tmp = Path(tmp.name)
        self.app = self.tmp / 'chatgpt'
        self.app.write_text('#!/bin/sh\n')
        self.app.chmod(0o755)
        (self.tmp / 'profile.sh').write_text('export DISPLAY=:0\n')
        self.netns = self.tmp / 'netns-id'
        self.netns.write_text(os.readlink('/proc/self/ns/net') + '\n')

    def launch(self, *args, uid=1000, **env):
        script = INSTALLED[ENTRY].read_text(encoding='utf-8')
        for old, new in {
            '"$EUID"': str(uid),
            '/run/claude-workspace/netns-id': str(self.netns),
            '/etc/claude-workspace/profile.sh': str(self.tmp / 'profile.sh'),
            '/usr/bin/chatgpt': str(self.app),
            'exec /usr/bin/python3': "exec printf '%s\\0' \"$DISPLAY\" /usr/bin/python3",
        }.items():
            self.assertIn(old, script)
            script = script.replace(old, new)
        return subprocess.run(['bash', '-c', script, ENTRY, *args], text=True, capture_output=True,
                              env={'PATH': '/usr/bin:/bin', **env})

    def refused(self, result, message):
        self.assertEqual((result.returncode, result.stdout), (1, ''))
        self.assertIn(message, result.stderr)

    def test_launch(self):
        args = ['codex://open?a=1&b=2', 'file:///tmp/a%20b', '/tmp/中文 文件', '/tmp/*']
        command = ['/usr/bin/python3', '-I', '/usr/local/libexec/claude_launch.py', 'codex', *args]
        for trial, display in {'': ':0', ':91': ':91', 'evil:0': ':0'}.items():
            result = self.launch(*args, CLAUDE_TRIAL_DISPLAY=trial)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.split('\0')[:-1], [display, *command])

    def test_refusals(self):
        self.refused(self.launch(uid=0), 'PowerShell launcher')
        for value in ['--no-proxy-server', 'https://example.invalid', 'relative', '']:
            self.refused(self.launch('/tmp/ok', value), 'Only application links')
        self.app.unlink()
        self.refused(self.launch(), 'ChatGPT 还没有安装')
        self.netns.write_text('net:[1]\n')
        self.refused(self.launch(), 'PowerShell launcher')

    def test_package_source(self):
        source = INSTALLED['/etc/apt/sources.list.d/chatgpt.sources'].read_text()
        fields = dict(re.findall(r'^([\w-]+): (.+)$', source, re.M))
        self.assertTrue(fields['URIs'].startswith('https://'))
        self.assertNotIn('Trusted', fields)
        key = INSTALLED[fields['Signed-By']].read_bytes()
        self.assertTrue(key[0] & 0x80, 'apt needs a binary keyring')

    def test_desktop_entries(self):
        app = desktop('/home/claude/.local/share/applications/chatgpt.desktop')
        self.assertEqual(app['Exec'], ENTRY + ' %U')
        self.assertEqual(app['MimeType'], 'x-scheme-handler/codex;')
        actions = INSTALLED['/usr/local/bin/claude-trial-app'].read_text()
        for name, action in {'trial-codex': 'codex-desktop', 'trial-codex-cli': 'codex-cli'}.items():
            self.assertEqual(desktop(f'/home/claude/Desktop/{name}.desktop')['Exec'],
                             '/usr/local/bin/claude-trial-app ' + action)
            self.assertIn(f'\n    {action}) exec ', actions)

    def test_computer_use(self):
        tool = self.tmp / 'computer use'
        tool.write_text('#!/bin/bash\nprintf "%s\\0" "$DISPLAY" "$WAYLAND_DISPLAY" "$DBUS_SESSION_BUS_ADDRESS" "$@"\n')
        tool.chmod(0o755)
        # A private pgrep points at one process whose environment stands for the session.
        session = subprocess.Popen(['/bin/sleep', '60'], env={
            'DISPLAY': ':97', 'DBUS_SESSION_BUS_ADDRESS': 'unix:path=/tmp/a=b'})
        self.addCleanup(session.wait)
        self.addCleanup(session.kill)
        pgrep = self.tmp / 'pgrep'
        pgrep.write_text(f'#!/bin/sh\necho {session.pid}\n')
        pgrep.chmod(0o755)

        def run(display, *args):
            result = subprocess.run(['bash', INSTALLED[MCP], *args], text=True, capture_output=True, env={
                'PATH': f'{self.tmp}:/usr/bin:/bin', 'COMPUTER_USE_LINUX_BIN': str(tool),
                'CLAUDE_TRIAL_DISPLAY': display, 'WAYLAND_DISPLAY': 'wayland-0',
                'DBUS_SESSION_BUS_ADDRESS': 'inherited'})
            self.assertEqual(result.returncode, 0, result.stderr)
            return result.stdout.split('\0')[:-1], result.stderr

        self.assertEqual(run(':97'), ([':97', '', 'unix:path=/tmp/a=b', 'mcp'], ''))
        values, error = run(':98', 'doctor', 'a b')
        self.assertEqual(values, [':98', '', 'inherited', 'doctor', 'a b'])
        self.assertIn(':98', error)


if __name__ == '__main__':
    unittest.main()
